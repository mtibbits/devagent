#!/usr/bin/env python3
"""provenance.py -- did a trusted approver approve this statement of work?
(#716; spec section 8.2).

A pure fold over one post-fetch read of an issue's tracker history: no model,
no backend call, no clock. The same files give the same line. Who is trusted
is not decided here: the caller (scripts/lib/provenance.sh) asks the trust
predicate about each id `actors` prints and hands back the ids it granted.

Callables:

  actors(records) -> [(id, atype)]
  decide(params, records, kinds, comments, approvers, reporters) -> str

CLI (bytes; run as `python3 -I -X utf8 provenance.py ...`):

  provenance.py actors <events.jsonl>
        `<id> TAB <atype>` LF for each distinct actor of a `created`,
        `labeled` or `transitioned` record, ordered by id
  provenance.py decide <params.json> <events.jsonl> <kinds.tsv>
                       <comments.json> <approvers> <reporters>
        the record line, LF
  provenance.py grammar
        RECORD_RE, LF

<events.jsonl> holds the parsed event records, one JSON object per
LF-terminated line; <kinds.tsv> is the `events --kinds` table;
<comments.json> is `sow.py classify`'s document; <approvers> and <reporters>
hold one granted account id per line. Each is read by sow.py's strict
readers, and "unedited since" is sow.py's fold: that module is loaded by path
from this file's directory, and nothing of it is copied here.

`actors` follows sow.sh's _sow_accounts: an actor that is `?`, the literal
`whoami`, not a string or outside [A-Za-z0-9:._-]+ is left out (it is never
asked about, so never granted); an atype outside user, bot, app, customer
prints as `?`; an id's first record gives its atype. Neither field is ever
empty.

<params.json> is one JSON object (other keys are ignored):

  {"approval": {"kind": "label"|"status", "id": <tracker id>},
   "revoking": [<status id>...],
   "approver_not_author": bool, "require_trusted_reporter": bool,
   "mode": "required"|"optional",
   "read": "ok"|"partial"|"kinds-failed"|"none",
   "release": null | {"time": <time>, "actor": <id>}}

`release` is the quarantine release of this read, already granted by the
caller. `read` says how far the post-fetch read got, and so what decide may
open:

  ok            every file; every rule is judged
  partial       the comment records failed: <comments.json> is not opened,
                and the comment rows of `unedited` are unknown
  kinds-failed  the kinds table failed: <kinds.tsv> and <comments.json> are
                not opened. What the events show is still judged: the
                effective approval is named, every fail a record shows is
                a fail, and the reporter rule runs with no coverage check.
                Whatever needs coverage is unknown: `approval` always, and
                the three rules that start at it where no record fails them
  none          the events failed: only <params.json> is opened; `approval`
                is unknown, `reporter` is unknown when it is on, and the
                three rules that start at an approval are `na`

The effective approval. Records are ordered by time, then seq (`?` lowest),
then file order. A candidate is a `labeled` record (kind `label`) or a
`transitioned` record (kind `status`) whose id is the approval id and whose
actor is in <approvers>; the release is one more, after every record of its
own second. Ids are compared, never names. A candidate is revoked by an
`unlabeled` of the approval id (kind `label`) or a `transitioned` into a
revoking id, at or after it: times compare with >=, so a same-second
revocation counts whatever its seq, and a record never revokes itself. A
release is also void when the latest `transitioned` strictly before it went
into a revoking id. The effective approval is the latest candidate left;
`via`, `at` and `by` name it. An actor `?` is never a candidate.

The rules, in the order the record names them:

  approval      unknown when the history cannot be judged (see `cause`): the
                kinds that must be `full` are `labeled` and `unlabeled` for
                kind `label`, and `transitioned` for kind `status` or a
                non-empty `revoking`. Else pass with an effective approval;
                else unknown when an unrevoked approval record, or the
                release, carries the actor `?`; else fail.
  unedited      sow.py's fold at `at`: no row is pass, its `kinds` row is
                unknown, any other row is fail:<row>. Under `partial` the
                fold runs with no comments: `title` and `body` still fail,
                `kinds` is unknown, and anything else is unknown. Under
                `kinds-failed` it also runs with a stand-in kinds table
                that lists only the two edit kinds, to the same effect.
  independence  off unless `approver_not_author`. fail when `by` is the
                actor of a `created` record or of an `edited-title` or
                `edited-body` record before `at`. Else unknown when the
                history has no `created` record, when `created`,
                `edited-title` or `edited-body` is not `full`, or when a
                creator or such an editor is `?`. Else pass. Under
                `kinds-failed` whatever does not fail is unknown.
  reporter      off unless `require_trusted_reporter`, or the fallback
                below runs. unknown when the history has no `created`
                record, `created` is not `full`, or a creator is `?`. Else
                pass when every `created` actor is in <reporters>, else
                fail. Under `kinds-failed` the `full` check is left out:
                the rule is judged from the events alone.
  steering      fail when a `labeled` record at or after `at` has a name
                starting `tier:`. Else unknown when `labeled` is not `full`
                (under `kinds-failed`: always). Else pass.

unedited, independence and steering are `na` without an effective approval
and under `read` `none`; an independence that is off stays `off`.

The result is fail if any rule fails, else unknown if any is unknown, else
pass. pass is PASS and fail is QUARANTINE. unknown is QUARANTINE under mode
`required`. Under `optional` it runs the reporter rule whatever
`require_trusted_reporter` says, appends ` fallback=reporter`, and is PASS
only when `reporter=pass`; the result word stays `unknown`. A fail is never
rescued.

`cause` is `-` unless the result is unknown. Then it is the cause of the
first rule, in the order above, whose value is unknown. Within one rule the
first of these that applies:

  read      a post-fetch read failed: `read` is `none`; or it is
            `kinds-failed` and the rule needs coverage; or, for the comment
            rows of `unedited`, it is `partial`
  history   the history holds no record
  created   the history holds records, but no `created` one
  coverage  a kind the rule needs is missing from the kinds table, or is
            not `full` (for `unedited`: the fold's `kinds` row)
  actor     a record the rule turns on carries the actor `?`

The record line matches RECORD_RE and holds only fixed words, a tracker
time and an account id of [A-Za-z0-9:._-]+, with no length limit; an
effective approver whose id is outside that set is written `by=?`. decide
refuses (ValueError) to return a line outside the grammar.

Exit 0 ran - 2 usage - 3 could not run (an unreadable or malformed file,
sow.py missing). Never 1 on purpose: that is a traceback's code. The syntax
stays valid on Python 3.8.
"""

import collections
import importlib.util
import os
import re
import sys
from collections.abc import Mapping

try:
    _spec = importlib.util.spec_from_file_location(
        "_provenance_sow", os.path.join(os.path.dirname(os.path.abspath(__file__)), "sow.py"))
    _sow = importlib.util.module_from_spec(_spec)
    _spec.loader.exec_module(_sow)
except Exception:  # noqa: BLE001 - main() reports exit 3
    _sow = None

# The record grammar. scripts/lib/provenance.sh keeps a copy of these bytes
# and compares it with the `grammar` verb's output.
RECORD_RE = (
    r"^(PASS|QUARANTINE) (pass|fail|unknown)"
    r" approval=(pass|fail|unknown)"
    r" unedited=(pass|fail:(title|body|comment-edit|comment-new|comment-deleted)|unknown|na)"
    r" independence=(pass|fail|unknown|off|na)"
    r" reporter=(pass|fail|unknown|off)"
    r" steering=(pass|fail|unknown|na)"
    r" via=(label|status|release|-)"
    r" at=([0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z|-)"
    r" by=([A-Za-z0-9:._-]+|\?|-)"
    r" cause=(read|coverage|actor|history|created|-)"
    r" mode=(required|optional)( fallback=reporter)?$"
)

_RECORD = re.compile(RECORD_RE)
_ACTOR = re.compile(r"[A-Za-z0-9:._-]+")
_SEQ = re.compile(r"[0-9]+")
_ATYPES = ("user", "bot", "app", "customer", "?")
_ASKED = ("created", "labeled", "transitioned")
_EDITS = ("edited-title", "edited-body")
_STEERING = "tier:"
# The fold's input when the comment records could not be read: its kinds,
# title and body rows still run.
_NO_COMMENTS = {"total": 0, "granted": [], "meta": []}
# The fold's input when the kinds table could not be read: with both edit
# kinds listed, no deletion kind and no comments, only its title and body
# rows can answer.
_NO_KINDS = dict.fromkeys(_EDITS, "unread")

_Params = collections.namedtuple("_Params", "kind id revoking not_author reporter mode read release")
# One event record; the field order is the sort order (n: its place in the file).
_Rec = collections.namedtuple("_Rec", "time seq n kind actor id rest")
# One unrevoked candidate; the field order picks the latest (late: the release).
_Approval = collections.namedtuple("_Approval", "time late seq n via actor")


# ---- the checked inputs -----------------------------------------------------------

def _tracker_id(v, what):
    """A label or status id: one run of non-blank characters, never `?`
    (the records' word for an id the tracker did not give)."""
    if not isinstance(v, str) or not _sow._ID.fullmatch(v) or v == "?":
        raise ValueError("%s must be a tracker id" % what)
    return v


def _params(params):
    if not isinstance(params, Mapping):
        raise ValueError("params must be a mapping")
    approval = params.get("approval")
    kind = _sow._str(approval, "kind")
    if kind not in ("label", "status"):
        raise ValueError("approval kind must be label or status")
    aid = _tracker_id(approval.get("id"), "the approval id")
    revoking = params.get("revoking")
    if not isinstance(revoking, list):
        raise ValueError("revoking must be an array")
    revoking = frozenset(_tracker_id(r, "a revoking id") for r in revoking)
    not_author, reporter = params.get("approver_not_author"), params.get("require_trusted_reporter")
    if not isinstance(not_author, bool) or not isinstance(reporter, bool):
        raise ValueError("approver_not_author and require_trusted_reporter must be booleans")
    mode, read = params.get("mode"), params.get("read")
    if not isinstance(mode, str) or mode not in ("required", "optional"):
        raise ValueError("mode must be required or optional")
    if not isinstance(read, str) or read not in ("ok", "partial", "kinds-failed", "none"):
        raise ValueError("read must be ok, partial, kinds-failed or none")
    if "release" not in params:
        raise ValueError("release must be null or a mapping")
    release = params["release"]
    if release is not None:
        if not isinstance(release, Mapping):
            raise ValueError("release must be null or a mapping")
        release = (_sow._time(release.get("time"), "the release time"),
                   _sow._str(release, "actor", _sow._ID))
    return _Params(kind, aid, revoking, not_author, reporter, mode, read, release)


def _seq(v):
    if isinstance(v, str):
        if v == "?":
            return -1
        if _SEQ.fullmatch(v):
            return int(v)
    elif isinstance(v, int) and not isinstance(v, bool) and v >= 0:
        return v
    raise ValueError("seq must be a non-negative integer or ?")


def _optional(r, key):
    v = r.get(key)
    if v is not None and not isinstance(v, str):
        raise ValueError("%s must be a string or null" % key)
    return v


def _records(records):
    """The records, checked, in time, seq (`?` lowest), file order."""
    if not isinstance(records, list):
        raise ValueError("records must be a list")
    return sorted(
        _Rec(_sow._str(r, "time", _sow._TIME), _seq(r.get("seq")), n, _sow._str(r, "kind"),
             _sow._str(r, "actor"), _optional(r, "id"), _optional(r, "rest"))
        for n, r in enumerate(records))


def _ids(ids, what):
    if not isinstance(ids, (list, tuple, set, frozenset)) or not all(isinstance(i, str) for i in ids):
        raise ValueError("%s must be a list of strings" % what)
    return frozenset(ids)


# ---- actors -----------------------------------------------------------------------

def actors(records):
    """[(id, atype)] ordered by id: each distinct actor the caller must ask
    the trust predicate about (see the module docstring). ValueError on
    records that are not a list of mappings with a string kind."""
    if not isinstance(records, list):
        raise ValueError("records must be a list")
    found = {}
    for r in records:
        if _sow._str(r, "kind") not in _ASKED:
            continue
        actor, atype = r.get("actor"), r.get("atype")
        # `?` is outside the charset too: an unknown actor is never asked about.
        if not isinstance(actor, str) or actor == "whoami" or not _ACTOR.fullmatch(actor):
            continue
        if actor not in found:
            found[actor] = atype if isinstance(atype, str) and atype in _ATYPES else "?"
    return sorted(found.items())


# ---- the effective approval -------------------------------------------------------

def _effective(p, recs, approvers):
    """(the effective approval or None, whether an unrevoked approval record
    or the release carries the actor `?`)."""
    kind = "labeled" if p.kind == "label" else "transitioned"
    unlabels = [r.time for r in recs if r.kind == "unlabeled" and r.id == p.id] if p.kind == "label" else []
    revokes = [r for r in recs if r.kind == "transitioned" and r.id in p.revoking]

    def revoked(when, me=None):
        return (any(u >= when for u in unlabels)
                or any(r.time >= when and r is not me for r in revokes))

    found, unknown = [], False
    for r in recs:
        if r.kind != kind or r.id != p.id or revoked(r.time, r):
            continue
        if r.actor == "?":
            unknown = True
        elif r.actor in approvers:
            found.append(_Approval(r.time, 0, r.seq, r.n, p.kind, r.actor))
    if p.release is not None:
        when, actor = p.release
        moves = [r for r in recs if r.kind == "transitioned" and r.time < when]
        if not (moves and moves[-1].id in p.revoking) and not revoked(when):
            if actor == "?":
                unknown = True
            else:
                found.append(_Approval(when, 1, 0, 0, "release", actor))
    return (max(found) if found else None), unknown


# ---- the rules: each gives (value, the cause of an unknown) -----------------------

def _gap(p, recs, creators, kinds, need):
    """Why a rule cannot be judged before any record is weighed, or None: a
    failed read, an empty history, no `created` record, then a kind of
    `need` that the kinds table does not list as `full`. A failed kinds
    read is a failed read only for a rule that needs a kind."""
    if p.read == "none" or (need and p.read == "kinds-failed"):
        return "read"
    if not recs:
        return "history"
    if not creators:
        return "created"
    if any(kinds.get(k) != "full" for k in need):
        return "coverage"
    return None


def _approval(p, recs, creators, kinds, eff, unknown):
    need = ["labeled", "unlabeled"] if p.kind == "label" else []
    if p.kind == "status" or p.revoking:
        need.append("transitioned")
    gap = _gap(p, recs, creators, kinds, need)
    if gap:
        return "unknown", gap
    if eff is not None:
        return "pass", None
    if unknown:
        return "unknown", "actor"
    return "fail", None


def _unedited(p, records, kinds, comments, eff):
    if eff is None:
        return "na", None
    row = _sow.fold(records, _NO_KINDS if p.read == "kinds-failed" else kinds,
                    comments if p.read == "ok" else _NO_COMMENTS, eff.time)
    if row == "kinds":
        return "unknown", "coverage"
    if row in ("title", "body"):
        return "fail:" + row, None
    if p.read != "ok":
        return "unknown", "read"
    if row is None:
        return "pass", None
    return "fail:%s" % (row,), None


def _independence(p, recs, creators, kinds, eff):
    if not p.not_author:
        return "off", None
    if eff is None:
        return "na", None
    editors = [r.actor for r in recs if r.kind in _EDITS and r.time < eff.time]
    if eff.actor in creators or eff.actor in editors:
        return "fail", None
    gap = _gap(p, recs, creators, kinds, ("created",) + _EDITS)
    if gap:
        return "unknown", gap
    if "?" in creators or "?" in editors:
        return "unknown", "actor"
    return "pass", None


def _reporter(p, recs, creators, kinds, reporters):
    # Without a kinds table the creator is judged from the events alone.
    gap = _gap(p, recs, creators, kinds, () if p.read == "kinds-failed" else ("created",))
    if gap:
        return "unknown", gap
    if "?" in creators:
        return "unknown", "actor"
    return ("pass" if all(c in reporters for c in creators) else "fail"), None


def _steering(p, recs, kinds, eff):
    if eff is None:
        return "na", None
    if any(r.kind == "labeled" and r.time >= eff.time and (r.rest or "").startswith(_STEERING)
           for r in recs):
        return "fail", None
    if p.read == "kinds-failed":
        return "unknown", "read"
    if kinds.get("labeled") != "full":
        return "unknown", "coverage"
    return "pass", None


def decide(params, records, kinds, comments, approvers, reporters):
    """The record line of one post-fetch read (see the module docstring).

    params     the params.json object;
    records    the parsed event records (a list of mappings);
    kinds      {kind: coverage} of the kinds table;
    comments   sow.py classify's document over the same read;
    approvers, reporters
               the account ids the trust predicate granted for each role.
    What `read` says was not read is ignored, whatever is passed for it:
    everything but params under `none`, kinds and comments under
    `kinds-failed`, comments under `partial`. ValueError on malformed
    input, never KeyError or TypeError.
    """
    p = _params(params)
    recs, creators, eff, unknown = [], [], None, False
    if p.read != "none":
        recs = _records(records)
        approvers, reporters = _ids(approvers, "approvers"), _ids(reporters, "reporters")
        creators = [r.actor for r in recs if r.kind == "created"]
        eff, unknown = _effective(p, recs, approvers)
    if p.read in ("ok", "partial") and not isinstance(kinds, Mapping):
        raise ValueError("kinds must be a mapping")
    if p.read == "ok":
        _sow._fold_meta(comments)   # checked even when no approval calls the fold

    rules = [
        _approval(p, recs, creators, kinds, eff, unknown),
        _unedited(p, records, kinds, comments, eff),
        _independence(p, recs, creators, kinds, eff),
        _reporter(p, recs, creators, kinds, reporters) if p.reporter else ("off", None),
        _steering(p, recs, kinds, eff),
    ]
    if any(v.startswith("fail") for v, _ in rules):
        result = "fail"
    elif any(v == "unknown" for v, _ in rules):
        result = "unknown"
    else:
        result = "pass"
    fallback = result == "unknown" and p.mode == "optional"
    if fallback:
        rules[3] = _reporter(p, recs, creators, kinds, reporters)
    passed = result == "pass" or (fallback and rules[3][0] == "pass")
    cause = "-"
    if result == "unknown":
        cause = next(c for v, c in rules if v == "unknown")

    by = "-"
    if eff is not None:
        by = eff.actor if _ACTOR.fullmatch(eff.actor) else "?"
    line = ("%s %s approval=%s unedited=%s independence=%s reporter=%s steering=%s"
            " via=%s at=%s by=%s cause=%s mode=%s%s") % (
                "PASS" if passed else "QUARANTINE", result,
                rules[0][0], rules[1][0], rules[2][0], rules[3][0], rules[4][0],
                eff.via if eff is not None else "-", eff.time if eff is not None else "-", by,
                cause, p.mode, " fallback=reporter" if fallback else "")
    if not _RECORD.fullmatch(line):
        raise ValueError("the record is outside its grammar")
    return line


# ---- the CLI ----------------------------------------------------------------------

def _actors_args(args):
    return b"".join(("%s\t%s\n" % pair).encode("ascii") for pair in actors(_sow._jsonl(args[0])))


def _decide_args(args):
    params_path, events, kinds_path, comments_path, approvers_path, reporters_path = args
    params = _sow._load_object(params_path)
    read = _params(params).read
    records = kinds = comments = approvers = reporters = None
    if read != "none":
        records = _sow._jsonl(events)
        approvers = _sow._lines(_sow._read(approvers_path))
        reporters = _sow._lines(_sow._read(reporters_path))
    if read in ("ok", "partial"):
        kinds = _sow._kinds(kinds_path)
    if read == "ok":
        comments = _sow._load_object(comments_path)
    return decide(params, records, kinds, comments, approvers, reporters).encode("ascii") + b"\n"


# verb -> (the number of its arguments, run(args) -> the bytes it writes)
VERBS = {
    "actors": (1, _actors_args),
    "decide": (6, _decide_args),
    "grammar": (0, lambda args: RECORD_RE.encode("ascii") + b"\n"),
}


def main(argv):
    if not argv or argv[0] not in VERBS or len(argv) - 1 != VERBS[argv[0]][0]:
        sys.stderr.buffer.write(b"usage: provenance.py " + "|".join(VERBS).encode("ascii")
                                + b" ... (see the module docstring)\n")
        return 2
    try:
        if _sow is None and argv[0] != "grammar":
            raise ValueError("sow.py could not be loaded")
        try:
            out = VERBS[argv[0]][1](argv[1:])
        except (KeyError, TypeError) as e:   # never a traceback's exit 1
            raise ValueError("malformed input") from e
        sys.stdout.buffer.write(out)   # only a whole answer is written
    except (OSError, ValueError, RecursionError):
        sys.stderr.buffer.write(b"provenance: could not run\n")
        return 3
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
