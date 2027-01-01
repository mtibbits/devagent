#!/usr/bin/env python3
"""trust_policy.py — load, validate and key the #711 trust policy (#713).

Run as `python3 -I -X utf8 trust_policy.py <verb> …` (scripts/lib/trust.sh).

    load <dir> [--forbid <dir>]…   validate <dir>/policy.toml; print its facts
    get  <dir> <key>               one key's normalised value, as JSON
    key  <backend> <repo> [<num>] [--host <h>]
                                   the canonical repo key, or issue key with <num>
    keys                           every legal key and its type (the spec §3.8
                                   table is held equal to it)

Exit 0 ok · 1 `get` of a key the policy does not set · 2 usage · 3 policy
defect. A defect prints a one-line reason on
stderr and nothing on stdout, so a caller can never read a half-validated
policy. `load` prints `<kind>\\t<name>\\t<value>` lines, no field empty:

    digest  -      sha256:<hex>
    file    -      <path>
    scope   -      <repo-key>
    id      <set>  <backend>:<id>
    val     <key>  <json>

Every machine-read byte goes through sys.stdout.buffer with b"\\n": text-mode
stdout on Windows writes CRLF, and a CR reaching bash would corrupt a key
(trust.sh refuses any CR as a second guard).
"""

from __future__ import annotations

import hashlib
import json
import os
import re
import sys

try:
    import tomllib          # stdlib, Python >= 3.11
except ModuleNotFoundError:  # Python 3.8-3.10: the same parser, packaged
    import tomli as tomllib  # apt install python3-tomli / pip install tomli


class Defect(Exception):
    """The policy is unusable; rc 3."""


class Usage(Exception):
    """Bad arguments; rc 2."""


BACKENDS = ("github", "gitlab", "jira")
ID_SETS = ("trusted_approvers", "trusted_reporters", "trusted_reviewers",
           "worker_identities", "code_host_workers")
TRUSTED_SETS = ("trusted_approvers", "trusted_reporters", "trusted_reviewers")
GATES = ("push_mr", "commit_devdoc", "merge_to_all_prs", "merge_mr", "file")
HARDENINGS = ("signatures", "separate_identity", "system_policy")

# KEYS is the single key list: name -> type. Siblings (#714-#721) amend only
# this table; an unknown key or a wrong type is a defect.
KEYS = {
    **{k: "idlist" for k in ID_SETS},
    "scopes": "repolist",
    "authorized_repos": "repolist",
    "trackers": "trackers",
    **{k: "str" for k in ("in_progress", "claim", "quarantine", "devdoc_remote",
                          "screen_model", "keyring", "ssh_keygen")},
    "provenance": "provenance",
    **{k: "strlist" for k in ("later_stages", "revoking",
                              "paths_deny", "paths_allow", "fixture_paths",
                              "outward_actions", "attested_keys")},
    "allowed_steering": "steering",
    "allowed_chars": "charlist",
    "approval": "approval",
    "size_classes": "size_classes",
    "size_cap": "int",
    **{k: "bool" for k in ("approver_not_author", "require_trusted_reporter",
                           "require_user_verification", "test_seams",
                           "single_identity") + GATES},
    "required_hardening": "hardening",
}

DEFAULTS = {
    "provenance": "required",   # #716: a history that cannot be decided quarantines
    "approver_not_author": True,        # #716
    "require_trusted_reporter": False,  # #716
    "revoking": [],
    "allowed_steering": [],     # #715: nothing allowed; a listed entry steers
    "size_cap": 65536,          # #715: bytes of the staged issue.md
    "require_user_verification": True,
    "test_seams": False,
    "single_identity": False,
    "required_hardening": [],
    **{g: False for g in GATES},
}

# #715: the largest `int` value (size_cap today). Every int reaches bash
# arithmetic, which a larger value could overflow on a 32-bit int.
INT_MAX = 2147483647

# #715: the `steering` type's closed vocabulary is built from flags.sh's two
# allowlists, read from the one column-0 single-line literal of each (the #890
# reader's shape, wbs-parser.py MODEL_TOKENS_RE), so a value the scaffold would
# reject can never be listed. tests/lib_flags.bats pins both lines' shape.
_FLAGS_SH = os.path.join(os.path.dirname(os.path.abspath(__file__)), "flags.sh")
_TIER_LINE = re.compile(r"^tier_allowlist\(\) \{ printf '([A-Za-z0-9._ -]+)'; \}$", re.MULTILINE)
_MODEL_LINE = re.compile(r"^model_token_allowlist\(\) \{ printf '([A-Za-z0-9._ -]+)'; \}$", re.MULTILINE)

TRACKER_KEYS = {
    "github": ("host",),
    "gitlab": ("api_url",),
    "jira": ("base_url", "project_key"),
}

ID_SHAPES = {
    "github": re.compile(r"[1-9][0-9]{0,19}"),
    "gitlab": re.compile(r"[1-9][0-9]{0,19}"),
    "jira": re.compile(r"([0-9a-f]{24}|[0-9]{1,10}:[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12})"),
}

JIRA_KEY = re.compile(r"[A-Z][A-Z0-9_]*")

# #716: a tracker's own id for a label or a status, as `approval.id` and each
# `revoking` member hold it: one run of non-blank characters, and never `?`,
# which the event records write for a value the tracker did not give.
TRACKER_ID = re.compile(r"[^ \t\r\n]+")
# #717: the screen's model, a model name (`haiku`, `claude-x-1`, `sonnet[1m]`)
# or the literal `off`. A full match; scripts/lib/screen.sh re-checks it.
SCREEN_MODEL_RE = re.compile(r"[A-Za-z0-9][A-Za-z0-9._:\[\]-]{0,63}")
# The one spelling of `approval`'s shape, for both of its messages.
APPROVAL_SHAPE = '{kind = "label"|"status", id = "<tracker id>"}'


# ---------------------------------------------------------------- steering


def steering_vocabulary() -> frozenset:
    """Every legal `allowed_steering` entry: one exact string per steering
    value the scaffold would apply (T = tier_allowlist, M = model_token_allowlist):

        tier: <T>                 the checklist template
        tier: <M>-checking        the #561 shim
        research: required, spike: required
        implementation-model: <M>, checking-model: <M>
        tier:impl-<M>, tier:check-<M>, tier:<M>-checking   (forge labels)

    Read only for a non-empty list, so a policy that lists nothing never
    depends on flags.sh's layout.
    """
    try:
        with open(_FLAGS_SH, encoding="utf-8") as fh:
            text = fh.read()
    except OSError as e:
        raise Defect(f"cannot read the steering vocabulary from flags.sh ({e.strerror})") from None
    tiers, models = _TIER_LINE.findall(text), _MODEL_LINE.findall(text)
    if len(tiers) != 1 or len(models) != 1 or not tiers[0].split() or not models[0].split():
        raise Defect(f"cannot read the steering vocabulary from flags.sh ({len(tiers)} tier_allowlist "
                     f"lines, {len(models)} model_token_allowlist lines)")
    v = {f"tier: {t}" for t in tiers[0].split()}
    v |= {"research: required", "spike: required"}
    for m in models[0].split():
        v |= {f"tier: {m}-checking", f"implementation-model: {m}", f"checking-model: {m}",
              f"tier:impl-{m}", f"tier:check-{m}", f"tier:{m}-checking"}
    return frozenset(v)


# ---------------------------------------------------------------- keys


def _strip_scheme(h: str) -> str:
    h = re.sub(r"^[a-z][a-z0-9+.-]*://", "", h.strip().lower())
    return h.rstrip("/")


def _issue_suffix(backend: str, num: str | None) -> str:
    if num is None:
        return ""
    if not re.fullmatch(r"[0-9]+", num) or int(num) == 0:
        raise Usage(f"issue number '{num}' is not a positive integer")
    return ("-" if backend == "jira" else "#") + str(int(num))


def canonical_key(backend: str, repo: str, num: str | None = None,
                  host: str | None = None) -> str:
    """`<backend>:<host>/<path>` plus `#<n>` (github/gitlab) or `-<n>` (jira).

    The host never comes from GH_HOST: a bare repo takes the --host given
    (trackers.github.host / gitlab.api_url / jira.base_url) or the public
    default, so the key cannot follow an ambient variable.
    """
    if backend == "jira":
        if not host:
            raise Usage("a jira key needs --host (trackers.jira.base_url)")
        key = repo.strip().upper()
        if not JIRA_KEY.fullmatch(key):
            raise Usage(f"jira project key '{repo}' is not a project KEY")
        return f"jira:{_strip_scheme(host)}/{key}" + _issue_suffix(backend, num)
    if backend not in ("github", "gitlab"):
        raise Usage(f"backend '{backend}' has no canonical key")
    r = repo.strip().lower()
    url_host = None
    m = re.fullmatch(r"[a-z][a-z0-9+.-]*://([^/]+)/(.*)", r)
    if m:
        url_host, r = m.group(1), m.group(2)
    else:
        m = re.fullmatch(r"[^@/]+@([^:/]+):(.*)", r)
        if m:
            url_host, r = m.group(1), m.group(2)
    r = r.rstrip("/")
    if r.endswith(".git"):
        r = r[:-4]
    parts = [p for p in r.split("/") if p]
    if backend == "github":
        if url_host is None and len(parts) == 3:
            url_host, parts = parts[0], parts[1:]
        if len(parts) != 2:
            raise Usage(f"repo '{repo}' is not OWNER/REPO")
        h = url_host or (_strip_scheme(host) if host else "github.com")
    else:
        if len(parts) < 2:
            raise Usage(f"repo '{repo}' is not GROUP/PROJECT")
        h = url_host or (re.sub(r"/api/v4$", "", _strip_scheme(host)) if host else "gitlab.com")
    return f"{backend}:{h}/{'/'.join(parts)}" + _issue_suffix(backend, num)


def canonical_scope(s: str) -> str:
    """Normalise a policy repo key; owner-level prefixes are not legal."""
    m = re.fullmatch(r"(github|gitlab|jira):([^/]+)/(.+)", s.strip()) if isinstance(s, str) else None
    if not m:
        raise Defect(f"scope '{s}' is not an exact repo key (<backend>:<host>/<path>)")
    backend, host, path = m.groups()
    try:
        if backend == "jira":
            *base, key = path.split("/")
            return canonical_key("jira", key, host="/".join([host] + base))
        return canonical_key(backend, f"https://{host}/{path}")
    except Usage:
        raise Defect(f"scope '{s}' is not an exact repo key (owner-level scopes are not legal)") from None


# ---------------------------------------------------------------- load


def _realpath(p: str) -> str:
    return os.path.normcase(os.path.realpath(p))


def _under(path: str, root: str) -> bool:
    try:
        return os.path.commonpath([_realpath(path), _realpath(root)]) == _realpath(root)
    except ValueError:      # different drives on Windows
        return False


def _tracker_id(v) -> bool:
    return isinstance(v, str) and v != "?" and TRACKER_ID.fullmatch(v) is not None


def _type_check(key: str, kind: str, v):
    def need(cond, what):
        if not cond:
            raise Defect(f"key '{key}' must be {what}")

    def str_list(x):
        return isinstance(x, list) and all(isinstance(e, str) for e in x)

    if kind == "bool":
        need(isinstance(v, bool), "a boolean")
    elif kind == "str":
        need(isinstance(v, str), "a string")
    elif kind == "int":
        need(isinstance(v, int) and not isinstance(v, bool) and v >= 0, "a non-negative integer")
        if v > INT_MAX:
            raise Defect(f"{key} must be at most {INT_MAX}")
    elif kind in ("strlist", "idlist", "repolist", "steering"):
        need(str_list(v), "a list of strings")
        if kind == "steering" and v:
            vocab = steering_vocabulary()
            for e in v:
                if e not in vocab:
                    raise Defect(f"allowed_steering entry '{e}' is not a legal steering value")
    elif kind == "charlist":
        need(str_list(v) and all(len(e) == 1 for e in v), "a list of single characters")
    elif kind == "provenance":
        need(v in ("required", "optional"), "'required' or 'optional'")
    elif kind == "hardening":
        need(str_list(v), "a list of strings")
        for e in v:
            if e not in HARDENINGS:
                raise Defect(f"required_hardening member '{e}' is not one of {', '.join(HARDENINGS)}")
    elif kind == "approval":
        need(isinstance(v, dict) and set(v) == {"kind", "id"}
             and v.get("kind") in ("label", "status") and _tracker_id(v.get("id")),
             APPROVAL_SHAPE)
    elif kind == "size_classes":
        need(isinstance(v, dict) and all(isinstance(n, int) and not isinstance(n, bool) and n >= 0
                                         for n in v.values()),
             "a table of non-negative integers")
    elif kind == "trackers":
        need(isinstance(v, dict), "a table")
        for b, sub in v.items():
            if b not in TRACKER_KEYS:
                raise Defect(f"unknown key 'trackers.{b}'")
            need(isinstance(sub, dict), "a table of tables")
            for k, s in sub.items():
                if k not in TRACKER_KEYS[b]:
                    raise Defect(f"unknown key 'trackers.{b}.{k}'")
                if not isinstance(s, str):
                    raise Defect(f"key 'trackers.{b}.{k}' must be a string")


def _identity(e: str) -> str:
    b, sep, ident = e.partition(":")
    if not sep or b not in BACKENDS:
        raise Defect(f"identity entry '{e}' names no backend of {', '.join(BACKENDS)}")
    if not ID_SHAPES[b].fullmatch(ident):
        raise Defect(f"identity entry '{e}' is not an immutable {b} id")
    return e


def _approval_rules(pol: dict) -> None:
    """#716: `approval` and `revoking`, which pull's provenance check reads.
    One `approval` governs every scope, so each rule is judged on the scopes
    as a whole and fails closed."""
    if "approval" not in pol:
        raise Defect(f"approval must be set ({APPROVAL_SHAPE})")
    kind, ident = pol["approval"]["kind"], pol["approval"]["id"]
    scopes, revoking = pol["scopes"], pol["revoking"]
    github = [s for s in scopes if s.startswith("github:")]
    # A label's id belongs to one repo, so a label approval cannot span scopes.
    if kind == "label" and len(scopes) > 1:
        raise Defect(f'approval kind "label" takes one scope; this policy has {len(scopes)}')
    # GitHub has no status ids: its transitions carry `?`.
    if kind == "status" and github:
        raise Defect(f'approval kind "status" is not available on GitHub (scope {github[0]}): '
                     'use kind = "label"')
    # A GitHub label id is its node id; a label name loads as a string but
    # matches no record, so every pull would quarantine `fail approval`.
    if kind == "label" and github and not ident.startswith("LA_"):
        raise Defect(f"approval id '{ident}' is not a GitHub label node id (LA_...): "
                     f"read it with gh label list -R <repo> --json id,name")
    for e in revoking:
        if not _tracker_id(e):
            raise Defect(f"revoking entry '{e}' is not a status id")
    # A transition into the approval status approves; it cannot also revoke.
    if kind == "status" and ident in revoking:
        raise Defect(f"revoking lists the approval status '{ident}'")
    # On GitHub nothing could match, so a list there would read as a safeguard
    # and be none.
    if revoking and len(github) == len(scopes):
        raise Defect("revoking needs a tracker with status ids; every scope is github")


def _claim_rules(pol: dict) -> None:
    """#719: pull writes the `claim` label and reads its history, so the name
    must be the claim's alone. Names are compared as the readers compare them:
    an ASCII case fold, never a Unicode one."""
    claim = pol.get("claim")
    if claim is None:
        return

    def same(other: str) -> bool:
        return claim.encode().lower() == other.encode().lower()

    if "," in claim:
        raise Defect(f"claim '{claim}' contains a comma, which gh splits into two labels")
    if "quarantine" in pol and same(pol["quarantine"]):
        raise Defect(f"claim '{claim}' is also the quarantine label")
    if "in_progress" in pol and same(pol["in_progress"]):
        raise Defect(f"claim '{claim}' is also in_progress")
    if any(same(e) for e in pol.get("later_stages", [])):
        raise Defect(f"claim '{claim}' is also in later_stages")


def normalise(raw: dict) -> dict:
    """Validate a parsed policy and return it with defaults applied."""
    for k in raw:
        if k not in KEYS:
            raise Defect(f"unknown key '{k}'")
    for k, v in raw.items():
        _type_check(k, KEYS[k], v)
    pol = {**DEFAULTS, **raw}
    for k, kind in KEYS.items():
        if k not in pol:
            continue
        if kind == "idlist":
            pol[k] = sorted({_identity(e) for e in pol[k]})
        elif kind == "repolist":
            pol[k] = sorted({canonical_scope(e) for e in pol[k]})
        elif kind in ("strlist", "charlist", "hardening", "steering"):
            pol[k] = sorted(set(pol[k]))
    if not pol.get("worker_identities"):
        raise Defect("worker_identities must be non-empty")
    if not pol.get("scopes"):
        raise Defect("scopes must be non-empty")
    # a jira source is keyed on trackers.jira.base_url; without it no jira
    # project could ever match, and the scope would silently mean "trust off".
    if any(s.startswith("jira:") for s in pol["scopes"]) \
            and not pol.get("trackers", {}).get("jira", {}).get("base_url"):
        raise Defect("a jira scope needs trackers.jira.base_url")
    if not pol["single_identity"]:
        workers = set(pol["worker_identities"])
        for s in TRUSTED_SETS:
            for e in sorted(workers & set(pol.get(s, []))):
                raise Defect(f"{e} is in worker_identities and {s}; "
                             "set single_identity = true only if one account is both")
        for e in sorted(set(pol.get("code_host_workers", [])) & set(pol.get("trusted_reviewers", []))):
            raise Defect(f"{e} is in code_host_workers and trusted_reviewers; "
                         "set single_identity = true only if one account is both")
    _approval_rules(pol)
    # #717: the screen's model has no default (`"off"` is the stated opt-out),
    # reported after approval so a policy missing both names approval first.
    if "screen_model" not in pol:
        raise Defect('screen_model must be set (a model name, or "off")')
    if not SCREEN_MODEL_RE.fullmatch(pol["screen_model"]):
        raise Defect(f"screen_model '{pol['screen_model']}' is not a model name")
    _claim_rules(pol)
    return pol


def load(d: str, forbid: list[str]) -> tuple[str, dict]:
    f = d.rstrip("/\\") + "/policy.toml"   # "/" on every platform: the path is shown to bash
    for root in forbid:
        if _under(d, root) or _under(f, root):
            raise Defect(f"{f} is under a forbidden root ({root}): a policy must not live where the agent writes")
    if os.path.islink(f) and not os.path.exists(f):
        raise Defect(f"{f} is a dangling link")
    try:
        others = sorted(n for n in os.listdir(d) if n.endswith(".toml") and n != "policy.toml")
    except OSError as e:
        raise Defect(f"cannot read {d}: {e.strerror}") from None
    if others:
        raise Defect(f"another policy file {others[0]} beside policy.toml")
    try:
        with open(f, "rb") as fh:
            raw = fh.read()
    except OSError as e:
        raise Defect(f"cannot read {f}: {e.strerror}") from None
    try:
        parsed = tomllib.loads(raw.decode("utf-8"))
    except (UnicodeDecodeError, tomllib.TOMLDecodeError) as e:
        raise Defect(f"invalid TOML: {e}".splitlines()[0]) from None
    return f, normalise(parsed)


def _json(v) -> str:
    return json.dumps(v, sort_keys=True, separators=(",", ":"), ensure_ascii=False)


def digest(pol: dict) -> str:
    return "sha256:" + hashlib.sha256(_json(pol).encode("utf-8")).hexdigest()


def _emit(lines: list[str]) -> None:
    out = sys.stdout.buffer
    for ln in lines:
        out.write(ln.encode("utf-8") + b"\n")
    out.flush()


def load_lines(f: str, pol: dict) -> list[str]:
    lines = [f"digest\t-\t{digest(pol)}", f"file\t-\t{f}"]
    lines += [f"scope\t-\t{s}" for s in pol["scopes"]]
    for s in ID_SETS:
        lines += [f"id\t{s}\t{e}" for e in pol.get(s, [])]
    for k in sorted(pol):
        if KEYS[k] not in ("idlist",) and k != "scopes":
            lines.append(f"val\t{k}\t{_json(pol[k])}")
    return lines


# ---------------------------------------------------------------- CLI


def main(argv: list[str]) -> int:
    if not argv:
        raise Usage("usage: trust_policy.py load|get|key|key-each …")
    verb, args = argv[0], argv[1:]
    if verb == "load":
        forbid, rest = [], []
        while args:
            a = args.pop(0)
            if a == "--forbid":
                if not args:
                    raise Usage("--forbid needs a directory")
                forbid.append(args.pop(0))
            else:
                rest.append(a)
        if len(rest) != 1:
            raise Usage("usage: trust_policy.py load <dir> [--forbid <dir>]…")
        f, pol = load(rest[0], forbid)
        _emit(load_lines(f, pol))
        return 0
    if verb == "get":
        if len(args) != 2:
            raise Usage("usage: trust_policy.py get <dir> <key>")
        if args[1] not in KEYS:
            raise Usage(f"unknown key '{args[1]}'")
        _f, pol = load(args[0], [])
        if args[1] not in pol:
            return 1
        _emit([_json(pol[args[1]])])
        return 0
    if verb == "key":
        host = None
        if "--host" in args:
            i = args.index("--host")
            if i + 1 >= len(args):
                raise Usage("--host needs a value")
            host = args[i + 1]
            args = args[:i] + args[i + 2:]
        if len(args) not in (2, 3):
            raise Usage("usage: trust_policy.py key <backend> <repo> [<num>] [--host <h>]")
        _emit([canonical_key(args[0], args[1], args[2] if len(args) == 3 else None, host)])
        return 0
    if verb == "key-each":
        # #1046: `key <backend> <repo> [--host <host>]` for many triples in one
        # start (trust.sh's _trust_keys_prime). An empty <host> means no --host.
        # One line per triple, in order: 0<TAB><key> (what `key` prints) or
        # 2<TAB> (`key` would exit 2). Exit 0; 2 when the argument count is 0
        # or not a multiple of 3.
        if not args or len(args) % 3:
            raise Usage("usage: trust_policy.py key-each <backend> <repo> <host> [<backend> <repo> <host>]…")
        lines = []
        for i in range(0, len(args), 3):
            try:
                lines.append("0\t" + canonical_key(args[i], args[i + 1], None, args[i + 2] or None))
            except Usage:
                lines.append("2\t")
        _emit(lines)
        return 0
    if verb == "keys":
        _emit([f"{k}	{t}" for k, t in KEYS.items()])
        return 0
    raise Usage(f"unknown verb '{verb}'")


if __name__ == "__main__":
    try:
        sys.exit(main(sys.argv[1:]))
    except Defect as e:
        sys.stderr.write(f"{e}\n")
        sys.exit(3)
    except Usage as e:
        sys.stderr.write(f"{e}\n")
        sys.exit(2)
