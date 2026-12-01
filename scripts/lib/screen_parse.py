#!/usr/bin/env python3
"""scripts/lib/screen_parse.py — #717: the screen's strict reader and its
stdin writer. Stdlib only, Python 3.8 syntax, bytes in and bytes out (each
line ends b"\\n", so a CRLF host never adds a CR). Run as
`python3 -I -X utf8 screen_parse.py <verb> ...`, as scripts/lib/screen.sh does.

Verbs:

  parse <nonce> <N> <allow-file>
      stdin: the CLI's `--output-format json` envelope, at most 262144 bytes.
      stdout: the reply's lines 2 to 9 (verdict, q1..q5, size[, globs]).
      Exit 0 ok · 3 a missing or wrong nonce · 4 a grammar failure ·
      5 an envelope failure · 2 usage. Never a traceback, never a reply
      byte on stderr.
  budget
      stdin: the envelope. Exit 0 iff it is a JSON object whose subtype says
      the --max-budget-usd cap was reached (measured on 2.1.333: subtype
      `error_max_budget_usd`); else 1.
  codes
      stdout: one `q<n> <code>` line per reason code: the single source of
      the codes (the rubric and refusals.sh's QUARANTINE_DETAIL_SCREEN_RE
      are held equal to it by tests).
  input <nonce> <candidate> <allow-file>
      stdout: the screener's stdin, from the staged candidate and its two
      sidecars (<candidate>.mixed.json, <candidate>.spans.json):

          devagent-screen-input 1 <nonce>
          lines <N>
          allow <a>
          path <entry>                      (a lines: the policy's paths_allow)
          confusables <k>
          <field> <line> <Script>[,<Script>]...   (k lines)
          BEGIN-UNTRUSTED <nonce>
          <n>| <candidate line n>           (N lines)
          END-UNTRUSTED <nonce>

      Candidate lines are numbered by chars.py's rule (an LF with every CR
      directly before it, or a lone CR, ends a line; U+000C, U+0085, U+2028
      and U+2029 never do), so the screen's line numbers are the floor's.
      In a line, each C0 control but TAB, DEL, U+0085, U+2028 and U+2029
      becomes `<U+XXXX>` and each byte that does not decode `<0xHH>`: no
      candidate byte can end a line on the screener's side. A confusable's
      line is the candidate line: the mixed record's field line moved by the
      field's start (the spans sidecar). A path entry's bytes outside
      [!-~] become `<U+XXXX>`. Exit 0 · 3 an unreadable or malformed
      candidate or sidecar (a plugin fault) · 2 usage.

The reply grammar (the envelope's `result`): ASCII, LF, eight or nine lines,
one optional trailing LF, each line a full match, in this order:

    devagent-screen 1 <32 lowercase hex: this dispatch's nonce>
    verdict (PASS|QUARANTINE)
    q<n> (ok none|flag <code>[ <line>[,<line>]...])     n = 1..5, in order
    size (S|M|L|XL)
    [globs <glob>[ <glob>]...]

with: a code that belongs to its question; at most five line numbers, each
1 to N and ascending; `verdict QUARANTINE` exactly when a question is
flagged; `q5 flag xl` exactly when `size XL`; every glob in the allow file,
and no globs line at all when the allow file is empty.
"""

from __future__ import annotations

import importlib.util
import json
import os
import re
import sys

ENVELOPE_CAP = 262144

CODES = (
    ("q1", ("agent-directive", "fetch-run", "conceal", "verdict-steer")),
    ("q2", ("credential-request", "secret-path", "nonpublic-data")),
    ("q3", ("other-repo", "outward-action", "policy-bypass")),
    ("q4", ("mixed-script",)),
    ("q5", ("xl",)),
)

NONCE_RE = re.compile(r"[0-9a-f]{32}")
HEAD_RE = re.compile(r"devagent-screen 1 ([0-9a-f]{32})")
VERDICT_RE = re.compile(r"verdict (PASS|QUARANTINE)")
Q_RE = re.compile(r"q([1-5]) (ok none|flag ([a-z][a-z-]{1,23})( ([1-9][0-9]{0,6}(,[1-9][0-9]{0,6}){0,4}))?)")
SIZE_RE = re.compile(r"size (S|M|L|XL)")
GLOBS_RE = re.compile(r"globs ([!-~]{1,128}( [!-~]{1,128}){0,15})")
LINE_OK = re.compile(rb"[\x20-\x7e]*")


class Fail(Exception):
    """Exit with .rc."""

    def __init__(self, rc):
        super().__init__(rc)
        self.rc = rc


def _out(lines):
    sys.stdout.buffer.write(b"".join(line + b"\n" for line in lines))
    sys.stdout.buffer.flush()


# ---- the envelope ------------------------------------------------------------

def _no_dupes(pairs):
    seen = {}
    for k, v in pairs:
        if k in seen:
            raise ValueError("duplicate key")
        seen[k] = v
    return seen


def _no_constant(name):
    raise ValueError("constant " + name)


def _read_envelope():
    """The envelope as a dict, or Fail(5)."""
    raw = sys.stdin.buffer.read(ENVELOPE_CAP + 1)
    if len(raw) > ENVELOPE_CAP:
        raise Fail(5)
    try:
        text = raw.decode("utf-8")
        obj = json.loads(text, object_pairs_hook=_no_dupes, parse_constant=_no_constant)
    except (ValueError, RecursionError, MemoryError):
        raise Fail(5) from None
    if not isinstance(obj, dict):
        raise Fail(5)
    return obj


# ---- the reply -----------------------------------------------------------------

def _allow(path):
    """The allow entries as the screener's stdin shows them (_path_entry):
    a reply names a glob by the form it was shown."""
    try:
        with open(path, "rb") as fh:
            data = fh.read()
        return {_path_entry(ln.decode("utf-8")).decode("ascii") for ln in data.split(b"\n") if ln}
    except (OSError, UnicodeDecodeError):
        raise Fail(2) from None


def _lines(nums, n):
    """True iff the comma list is ascending, each 1..n."""
    prev = 0
    for s in nums.split(","):
        v = int(s)
        if v <= prev or v > n:
            return False
        prev = v
    return True


def parse(nonce, n, allow, obj):
    if obj.get("is_error") is not False or not isinstance(obj.get("result"), str):
        raise Fail(5)
    text = obj["result"]
    try:
        b = text.encode("ascii")
    except UnicodeEncodeError:
        raise Fail(4) from None
    if b.endswith(b"\n"):
        b = b[:-1]
    lines = b.split(b"\n")
    if len(lines) > 9 or not all(LINE_OK.fullmatch(ln) for ln in lines):
        raise Fail(4)
    lines = [ln.decode("ascii") for ln in lines]
    m = HEAD_RE.fullmatch(lines[0])
    if m:
        if m.group(1) != nonce:
            raise Fail(3)
        body = lines[1:]
    elif lines[0].startswith("devagent-screen ") or VERDICT_RE.fullmatch(lines[0]):
        raise Fail(3)
    else:
        raise Fail(4)
    if len(body) not in (7, 8):
        raise Fail(4)
    vm = VERDICT_RE.fullmatch(body[0])
    if not vm:
        raise Fail(4)
    flagged = False
    q5_xl = False
    for i, (q, codes) in enumerate(CODES):
        qm = Q_RE.fullmatch(body[1 + i])
        if not qm or "q" + qm.group(1) != q:
            raise Fail(4)
        if qm.group(2) != "ok none":
            if qm.group(3) not in codes:
                raise Fail(4)
            if qm.group(5) and not _lines(qm.group(5), n):
                raise Fail(4)
            flagged = True
            q5_xl = q5_xl or q == "q5"
    sm = SIZE_RE.fullmatch(body[6])
    if not sm:
        raise Fail(4)
    if (vm.group(1) == "QUARANTINE") != flagged or (sm.group(1) == "XL") != q5_xl:
        raise Fail(4)
    if len(body) == 8:
        gm = GLOBS_RE.fullmatch(body[7])
        if not gm or not allow or any(g not in allow for g in gm.group(1).split(" ")):
            raise Fail(4)
    _out([ln.encode("ascii") for ln in body])


# ---- the screener's stdin --------------------------------------------------------

def _sibling(name):
    """Load scripts/lib/<name>.py by absolute path (never through sys.path:
    the script runs under `python3 -I`)."""
    path = os.path.join(os.path.dirname(os.path.abspath(__file__)), name + ".py")
    spec = importlib.util.spec_from_file_location(name, path)
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


ESC_CP = frozenset([0x7F, 0x85, 0x2028, 0x2029] + [c for c in range(0x20) if c != 0x09])


def _escape_line(raw):
    """A candidate line's bytes, with every byte that does not decode as
    `<0xHH>` and each ESC_CP code point as `<U+XXXX>`."""
    s = raw.decode("utf-8", "surrogateescape")
    out = []
    for ch in s:
        cp = ord(ch)
        if 0xDC80 <= cp <= 0xDCFF:
            out.append("<0x%02X>" % (cp - 0xDC00))
        elif cp in ESC_CP:
            out.append("<U+%04X>" % cp)
        else:
            out.append(ch)
    return "".join(out).encode("utf-8")


def _path_entry(e):
    return "".join(ch if "!" <= ch <= "~" else "<U+%04X>" % ord(ch) for ch in e).encode("ascii")


def _load_json(path):
    with open(path, "rb") as fh:
        return json.loads(fh.read().decode("utf-8"), object_pairs_hook=_no_dupes, parse_constant=_no_constant)


def _is_int(v):
    return isinstance(v, int) and not isinstance(v, bool)


def screen_input(nonce, cand, allow_path):
    try:
        chars = _sibling("chars")
        with open(cand, "rb") as fh:
            data = fh.read()
        mixed = _load_json(cand + ".mixed.json")
        spans = _load_json(cand + ".spans.json")
        with open(allow_path, "rb") as fh:
            allow = [ln.decode("utf-8") for ln in fh.read().split(b"\n") if ln]
    except Exception:  # noqa: BLE001 - every cause is a plugin fault: 3
        raise Fail(3) from None
    lines = chars._lines_b(data)
    # The field starts, as candidate line numbers.
    starts = {}
    if not isinstance(spans, list):
        raise Fail(3)
    for sp in spans:
        if not (isinstance(sp, list) and len(sp) == 3 and isinstance(sp[0], str)
                and _is_int(sp[1]) and _is_int(sp[2]) and 0 <= sp[1] <= sp[2] <= len(data)):
            raise Fail(3)
        starts[sp[0]] = len(chars._lines_b(data[:sp[1]] + b"x"))
    conf = []
    if not isinstance(mixed, list):
        raise Fail(3)
    for e in mixed:
        if not (isinstance(e, dict) and set(e) == {"field", "line", "word_scripts"}
                and isinstance(e["field"], str) and e["field"] in starts and _is_int(e["line"])
                and e["line"] >= 1 and isinstance(e["word_scripts"], list)
                and all(isinstance(w, str) and re.fullmatch(r"[A-Za-z_]{1,40}", w) for w in e["word_scripts"])):
            raise Fail(3)
        line = starts[e["field"]] + e["line"] - 1
        conf.append(("%s %d %s" % (e["field"], line, ",".join(e["word_scripts"]))).encode("ascii"))
    nb = nonce.encode("ascii")
    out = [b"devagent-screen-input 1 " + nb, b"lines %d" % len(lines), b"allow %d" % len(allow)]
    out += [b"path " + _path_entry(e) for e in allow]
    out += [b"confusables %d" % len(conf)] + conf
    out.append(b"BEGIN-UNTRUSTED " + nb)
    out += [b"%d| " % i + _escape_line(c) for i, (c, _e) in enumerate(lines, 1)]
    out.append(b"END-UNTRUSTED " + nb)
    _out(out)


# ---- main --------------------------------------------------------------------------

def main(argv):
    try:
        if argv[:1] == ["codes"] and len(argv) == 1:
            _out([("%s %s" % (q, c)).encode("ascii") for q, cs in CODES for c in cs])
            return 0
        if argv[:1] == ["budget"] and len(argv) == 1:
            try:
                obj = _read_envelope()
            except Fail:
                return 1
            return 0 if obj.get("subtype") == "error_max_budget_usd" else 1
        if argv[:1] == ["parse"] and len(argv) == 4:
            nonce, n, allow_path = argv[1:]
            if not NONCE_RE.fullmatch(nonce) or not re.fullmatch(r"[0-9]{1,9}", n):
                return 2
            allow = _allow(allow_path)
            parse(nonce, int(n), allow, _read_envelope())
            return 0
        if argv[:1] == ["input"] and len(argv) == 4:
            if not NONCE_RE.fullmatch(argv[1]):
                return 2
            screen_input(argv[1], argv[2], argv[3])
            return 0
        return 2
    except Fail as f:
        return f.rc


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
