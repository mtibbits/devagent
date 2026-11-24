#!/usr/bin/env python3
"""sow.py -- the statement of work of an issue (#953; spec section 8.2).

The statement of work is an issue's title, its body and its trusted comments.
Its canonical hash is stored in `<issue-dir>/sow_hash` and compared across
pulls, so the bytes below are a contract: changing any rule moves every
stored hash.

Callables (str in; the `_bytes` and `canonical` forms give bytes):

  normalize(text, title=False) -> str
  normalize_bytes(raw, title=False) -> bytes
  comment_kind(body) -> "widening" | "signature" | "plain"
  canonical(key, title, body, comments) -> bytes
  sow_hash(key, title, body, comments) -> 64 lowercase hex
  classify(comments, records, kinds, granted) -> dict (the trusted set)
  fold(records, kinds, comments, anchor, comment_anchor=None)
                                      -> None (holds) or the voiding row

Normalization (phase-2 signatures, #720 and #939, reuse it):
- one leading U+FEFF is dropped;
- CRLF, then every lone CR, becomes LF (so CR CR LF is two LFs);
- trailing U+0020 and U+0009 are stripped from every line (lines split on
  LF only: U+000C, U+0085, U+2028 and U+2029 are not line ends here, and no
  other whitespace is stripped);
- trailing LFs at the end of the text are dropped;
- a title is then also stripped of leading and trailing U+0020, U+0009, LF.
It is not idempotent on purpose-built input (two leading BOMs lose one per
pass), so every caller hands it RAW text exactly once; canonical() does.

Recognizers, on the normalized body, prefix match only (the issue's
decision; #718 and #720 own what follows the prefix):
- widening: the first non-empty line starts at column 1 with the exact,
  case-sensitive bytes `devagent-scope:`;
- signature: the first non-empty line is exactly ``` or exactly {noformat},
  and the line directly after it starts at column 1 with `devagent-sig v1`
  or `devagent-release v1`;
- else plain. Normalization makes a line of only SP and TAB empty, so
  "non-empty" here is the issue's "non-blank".
Widening and signature comments are never rendered or hashed (Task 5's
classify keeps them out of the trusted set); canonical() hashes what it is
given.

The canonical document, UTF-8, no insignificant whitespace, keys sorted:

  {"body":<b>,"comments":[{"id":<id>,"sha256":<hex>}...],"key":<k>,"title":<t>}

- key: the canonical key (trust_policy.canonical_key), not normalized;
- title, body: the normalized raw title and body;
- comments: one object per trusted comment, ordered by id compared as
  strings (code point order: "100" before "20"); sha256 is the lowercase hex
  of the UTF-8 bytes of the normalized body. Ids are strings; a repeated id
  is malformed (ValueError).
- string escaping (RFC 8785): `"` and `\\` as `\\"` and `\\\\`; U+0008,
  U+0009, U+000A, U+000C, U+000D as \\b \\t \\n \\f \\r; every other code
  point below U+0020 as \\u00xx, lowercase hex; everything else, `/`, U+007F
  and all non-ASCII included, as its literal UTF-8 bytes. This is exactly
  json.dumps(ensure_ascii=False, separators=(",", ":"), sort_keys=True) for
  this document (plan unknown U2; the known-answer test in tests/test_sow.py
  is the probe on any other Python).
- a lone surrogate cannot be UTF-8 encoded: ValueError.

CLI (bytes; run as `python3 -I -X utf8 sow.py ...`):

  sow.py normalize [--title] <file>   the normalized bytes, no LF added
  sow.py kind <file>                  `widening`, `signature` or `plain`, LF
  sow.py canon <key> <fields.json> <comments.json>
                                      the canonical bytes, no LF added
  sow.py hash  <key> <fields.json> <comments.json>
                                      the sha256 as 64 lowercase hex, LF
  sow.py classify <crecs.jsonl> <events.jsonl> <kinds.tsv> <granted>
                                      comments.json (see classify()), one
                                      line of UTF-8 JSON, LF
  sow.py fold --anchor <time> [--comment-anchor <time>]
              <events.jsonl> <kinds.tsv> <comments.json>
                                      `holds` or `void <row>`, LF (see
                                      fold()); the options may come in
                                      either order, before the files

<file> is raw UTF-8 text. <fields.json> is one JSON object holding string
`title` and `body` (issue-fields' output; other keys are ignored).
<comments.json> is one JSON object whose `trusted` array holds objects with
string `id` and `body` (Task 5's classify output; other keys are ignored).
Both are read strictly: invalid UTF-8, a repeated object key, a wrong type
or a lone surrogate is malformed. classify's inputs are sow.sh's staged
files: <crecs.jsonl> bc_crec_parse's objects and <events.jsonl>
bc_rec_parse's, one per LF-terminated line; <kinds.tsv> the `events --kinds`
table; <granted> one granted account id per line. Each is read as strictly;
an empty line, a repeated comment id or a malformed time is malformed.
fold's <comments.json> is classify's output, read as strictly (a failed
read's form, `"total":null`, is malformed: no fold runs on it). The
comment text never travels in argv or the environment.

Exit 0 ran - 2 usage - 3 could not run (an unreadable file, invalid UTF-8,
malformed JSON or records, a lone surrogate, a repeated comment id). Never 1
on purpose: that is a traceback's code.
"""

import hashlib
import json
import re
import sys
from collections.abc import Mapping

_BOM = "\ufeff"
_WIDENING = "devagent-scope:"
_FENCES = ("```", "{noformat}")
_STATEMENTS = ("devagent-sig v1", "devagent-release v1")


# ---- normalization and the recognizers ----------------------------------------

def normalize(text, title=False):
    """The normalized form of raw text (see the module docstring)."""
    if text.startswith(_BOM):
        text = text[1:]
    text = text.replace("\r\n", "\n").replace("\r", "\n")
    text = "\n".join(line.rstrip(" \t") for line in text.split("\n"))
    text = text.rstrip("\n")
    if title:
        text = text.strip(" \t\n")
    return text


def _decode(raw):
    """str of strict UTF-8 bytes; ValueError otherwise (a surrogate's bytes
    included: Python's strict codec refuses them)."""
    return raw.decode("utf-8")


def _encode(text):
    """UTF-8 bytes of text; ValueError on a lone surrogate."""
    return text.encode("utf-8")


def normalize_bytes(raw, title=False):
    """normalize on strict UTF-8 bytes, giving bytes."""
    return _encode(normalize(_decode(raw), title))


def comment_kind(body):
    """`widening`, `signature` or `plain` for a RAW comment body."""
    lines = normalize(body).split("\n")
    for i, line in enumerate(lines):
        if not line:
            continue
        if line.startswith(_WIDENING):
            return "widening"
        if line in _FENCES and i + 1 < len(lines) and lines[i + 1].startswith(_STATEMENTS):
            return "signature"
        return "plain"
    return "plain"


# ---- the canonical document -----------------------------------------------------

def _comment_entries(comments):
    """[{"id", "sha256"}] ordered by id; ValueError on a non-string field or a
    repeated id."""
    out = {}
    for c in comments:
        if not isinstance(c, Mapping):
            raise ValueError("a comment must be a mapping")
        cid, body = c.get("id"), c.get("body")
        if not isinstance(cid, str) or not isinstance(body, str):
            raise ValueError("comment id and body must be strings")
        if cid in out:
            raise ValueError("repeated comment id")
        out[cid] = hashlib.sha256(_encode(normalize(body))).hexdigest()
    return [{"id": cid, "sha256": out[cid]} for cid in sorted(out)]


def _dumps(doc):
    return _encode(json.dumps(doc, ensure_ascii=False, separators=(",", ":"), sort_keys=True))


def canonical(key, title, body, comments):
    """The canonical document's UTF-8 bytes. title, body and each comment's
    body are RAW (normalized here, once); comments is an iterable of mappings
    with string "id" and "body" (other keys ignored)."""
    for v in (key, title, body):
        if not isinstance(v, str):
            raise ValueError("key, title and body must be strings")
    return _dumps({
        "body": normalize(body),
        "comments": _comment_entries(comments),
        "key": key,
        "title": normalize(title, title=True),
    })


def sow_hash(key, title, body, comments):
    """sha256 of canonical(...), lowercase hex."""
    return hashlib.sha256(canonical(key, title, body, comments)).hexdigest()


# ---- classify: the trusted set ----------------------------------------------------

_TIME = re.compile(r"[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z")
_ID = re.compile(r"[^ \t\r\n]+")


def _str(obj, key, pattern=None, empty_ok=False):
    """obj[key] as a str, checked; ValueError otherwise."""
    v = obj.get(key) if isinstance(obj, Mapping) else None
    if not isinstance(v, str):
        raise ValueError("%s must be a string" % key)
    if not (empty_ok and v == "") and pattern is not None and not pattern.fullmatch(v):
        raise ValueError("%s is malformed" % key)
    return v


def classify(comments, records, kinds, granted):
    """The trusted set of one post-fetch read (#953; spec section 8.2).

    comments  the comment records, in record order: mappings with string id,
              author, atype, created, last_edited ("" when never edited) and
              body (bc_crec_parse's objects);
    records   the event records (bc_rec_parse's objects); only edited-comment
              records are read: their id (the comment id), actor and time;
    kinds     {kind: coverage} from `events --kinds`;
    granted   the account ids the trust predicate granted (sow_classify asks
              trust_grants once per author, editor and deleted author).

    A comment is trusted iff, in this order: its kind is plain (widening and
    signature statement comments are outside the statement of work); its
    author is granted; and either its last-edited is empty, or ALL of
      - edited-comment coverage is `full`,
      - at least one edited-comment record names the comment, and every such
        record's actor is granted,
      - its last-edited is not later than the newest such record's time.
    U3, disposed of by design: comment-records and events are two separate
    reads, so last-edited is not required to EQUAL the newest record's time.
    The GitHub collector refuses a comment whose lastEditedAt is later than
    its newest edit (scripts/issue/github.sh:634 at 831352c, the `cross`
    check), so an earlier last-edited keeps the comment (an edit recorded by
    the later read), and a later one -- an edit no record shows, so no editor
    was checked -- drops it. That fails closed in the one direction that
    matters, with no live probe.

    Returns {"total", "granted", "trusted", "meta"} (that key order): total
    the number of comments; granted the sorted granted ids; trusted
    [{"id", "author", "created", "body"}] in record order; meta one
    {"id", "granted", "created", "last_edited", "kind", "trusted"} per
    comment in record order (granted: the author's). ValueError on malformed
    input, a repeated comment id included, so every id out is a unique
    string.
    """
    granted = set(granted)
    for g in granted:
        if not isinstance(g, str) or not _ID.fullmatch(g):
            raise ValueError("granted ids must be strings")
    if not isinstance(kinds, Mapping):
        raise ValueError("kinds must be a mapping")
    edits = {}
    for r in records:
        if _str(r, "kind") != "edited-comment":
            continue
        edits.setdefault(_str(r, "id"), []).append((_str(r, "time", _TIME), _str(r, "actor")))
    full = kinds.get("edited-comment") == "full"
    seen = set()
    trusted, meta = [], []
    for c in comments:
        cid = _str(c, "id", _ID)
        author = _str(c, "author", _ID)
        _str(c, "atype")
        created = _str(c, "created", _TIME)
        last = _str(c, "last_edited", _TIME, empty_ok=True)
        body = _str(c, "body")
        if cid in seen:
            raise ValueError("repeated comment id")
        seen.add(cid)
        kind = comment_kind(body)
        ok = kind == "plain" and author in granted
        if ok and last:
            recs = edits.get(cid, [])
            ok = (full and bool(recs) and all(actor in granted for _, actor in recs)
                  and last <= max(t for t, _ in recs))
        if ok:
            trusted.append({"id": cid, "author": author, "created": created, "body": body})
        meta.append({"id": cid, "granted": author in granted, "created": created,
                     "last_edited": last, "kind": kind, "trusted": ok})
    return {"total": len(meta), "granted": sorted(granted), "trusted": trusted, "meta": meta}


# ---- fold: unedited since the anchor ----------------------------------------------

_KINDS = ("plain", "widening", "signature")
# The rows of the fold, in the order they are judged (the first that shows a
# change names the void).
FOLD_ROWS = ("kinds", "title", "body", "comment-edit", "comment-new", "comment-deleted")


def _time(v, what):
    if not isinstance(v, str) or not _TIME.fullmatch(v):
        raise ValueError("%s must be a YYYY-MM-DDThh:mm:ssZ time" % what)
    return v


def _fold_meta(comments):
    """(granted ids, meta rows) of a comments.json document, checked;
    ValueError otherwise, the failed read's `"total": null` form included."""
    if not isinstance(comments, Mapping):
        raise ValueError("comments must be a mapping")
    granted, meta, total = comments.get("granted"), comments.get("meta"), comments.get("total")
    if not isinstance(granted, list) or not all(isinstance(g, str) for g in granted):
        raise ValueError("granted must be an array of strings")
    if not isinstance(meta, list):
        raise ValueError("meta must be an array")
    if isinstance(total, bool) or not isinstance(total, int) or total != len(meta):
        raise ValueError("total must count meta (a failed read has no fold)")
    rows = []
    for m in meta:
        _str(m, "id", _ID)
        if not isinstance(m.get("granted"), bool):
            raise ValueError("meta granted must be a boolean")
        kind = _str(m, "kind")
        if kind not in _KINDS:
            raise ValueError("meta kind is malformed")
        rows.append((m["granted"], kind, _str(m, "created", _TIME),
                     _str(m, "last_edited", _TIME, empty_ok=True)))
    return set(granted), rows


def fold(records, kinds, comments, anchor, comment_anchor=None):
    """The "unedited since" fold of one post-fetch read (#953; #716 reuses it).

    records   the event records (bc_rec_parse's objects);
    kinds     {kind: coverage} from `events --kinds`;
    comments  classify's document over the same read ("granted", "meta");
    anchor    the time the title and body rows start at (the release's);
    comment_anchor
              the time the comment rows start at; None means anchor. It is
              a separate input so #977 can start the comment rows earlier
              without a signature change.

    A change AT or after its row's anchor voids (a same-second change counts
    as after): times are fixed-width UTC, compared as strings. The rows, in
    this order; the first that shows a change is returned:
      kinds            `events --kinds` lists no edited-title or no
                       edited-body (any coverage is enough: every record
                       carries its time, and no editor is needed);
      title, body      an edited-title / edited-body record;
      comment-edit     a meta row whose author is granted, of kind plain,
                       with a last-edited;
      comment-new      such a row (author granted, plain) created;
      comment-deleted  only when `events --kinds` lists deleted-comment: a
                       deleted-comment record whose deleted author (its
                       detail's second part) is granted, is `?`, or is
                       missing or empty. A deletion record names no comment, so no
                       kind is skipped here.
    Widening and signature statement comments are outside the statement of
    work: skipped in the edit and new rows. Returns None when every row
    holds, else the row's name. ValueError on malformed input, never
    KeyError or TypeError.
    """
    anchor = _time(anchor, "anchor")
    canchor = anchor if comment_anchor is None else _time(comment_anchor, "comment anchor")
    if not isinstance(kinds, Mapping):
        raise ValueError("kinds must be a mapping")
    if not isinstance(records, list):
        raise ValueError("records must be a list")
    granted, meta = _fold_meta(comments)
    title = body = deleted = False
    for r in records:
        kind = _str(r, "kind")
        if kind not in ("edited-title", "edited-body", "deleted-comment"):
            continue
        t = _str(r, "time", _TIME)
        if kind == "edited-title":
            title = title or t >= anchor
        elif kind == "edited-body":
            body = body or t >= anchor
        else:
            who = r.get("rest")
            if who is not None and not isinstance(who, str):
                raise ValueError("a deleted-comment detail must be a string")
            if t >= canchor and (not who or who == "?" or who in granted):
                deleted = True
    if "edited-title" not in kinds or "edited-body" not in kinds:
        return "kinds"
    if title:
        return "title"
    if body:
        return "body"
    plain = [(created, last) for g, k, created, last in meta if g and k == "plain"]
    if any(last and last >= canchor for _, last in plain):
        return "comment-edit"
    if any(created >= canchor for created, _ in plain):
        return "comment-new"
    if deleted and "deleted-comment" in kinds:
        return "comment-deleted"
    return None


# ---- the CLI ----------------------------------------------------------------------

class _Usage(Exception):
    pass


def _read(path):
    with open(path, "rb") as fh:
        return fh.read()


def _out(b):
    sys.stdout.buffer.write(b)


def _no_repeats(pairs):
    obj = {}
    for k, v in pairs:
        if k in obj:
            raise ValueError("repeated key")
        obj[k] = v
    return obj


def _load_object(path):
    """The one JSON object in path, read strictly; ValueError otherwise."""
    data = json.loads(_decode(_read(path)), object_pairs_hook=_no_repeats)
    if not isinstance(data, dict):
        raise ValueError("not a JSON object")
    return data


def _fields(path):
    f = _load_object(path)
    title, body = f.get("title"), f.get("body")
    if not isinstance(title, str) or not isinstance(body, str):
        raise ValueError("fields: title and body must be strings")
    return title, body


def _trusted(path):
    trusted = _load_object(path).get("trusted")
    if not isinstance(trusted, list) or not all(
            isinstance(c, dict) and isinstance(c.get("id"), str) and isinstance(c.get("body"), str)
            for c in trusted):
        raise ValueError("comments: trusted must be an array of {id, body} strings")
    return trusted


def _lines(raw):
    """The LF-terminated lines of raw bytes, decoded; ValueError on an empty
    line or a missing final LF (never str.splitlines: U+2028 is not a line
    end here)."""
    if not raw:
        return []
    if not raw.endswith(b"\n"):
        raise ValueError("missing final LF")
    lines = _decode(raw).split("\n")[:-1]
    if any(line == "" for line in lines):
        raise ValueError("an empty line")
    return lines


def _jsonl(path):
    """One JSON object per line, read strictly."""
    out = []
    for line in _lines(_read(path)):
        obj = json.loads(line, object_pairs_hook=_no_repeats)
        if not isinstance(obj, dict):
            raise ValueError("not a JSON object")
        out.append(obj)
    return out


def _kinds(path):
    """{kind: coverage} of an `events --kinds` table (the backend's own
    bytes: its last line may lack the LF); a repeated kind or a line that is
    not two TAB-separated fields is malformed."""
    raw = _read(path)
    if raw and not raw.endswith(b"\n"):
        raw += b"\n"
    out = {}
    for line in _lines(raw):
        parts = line.split("\t")
        if len(parts) != 2 or parts[0] in out:
            raise ValueError("malformed --kinds line")
        out[parts[0]] = parts[1]
    return out


def _classify_args(args):
    crecs, events, kinds, granted = args
    doc = classify(_jsonl(crecs), _jsonl(events), _kinds(kinds), _lines(_read(granted)))
    return _encode(json.dumps(doc, ensure_ascii=False, separators=(",", ":"))) + b"\n"


def _fold_args(opts, files):
    events, kinds, comments = files
    try:
        row = fold(_jsonl(events), _kinds(kinds), _load_object(comments),
                   opts["--anchor"], opts.get("--comment-anchor"))
    except (KeyError, TypeError) as e:   # never a traceback's exit 1
        raise ValueError("malformed fold input") from e
    return b"holds\n" if row is None else b"void " + row.encode("ascii") + b"\n"


def _canon_args(args):
    key, fields, comments = args
    title, body = _fields(fields)
    return canonical(key, title, body, _trusted(comments))


def _parse_normalize(args):
    title = False
    pos = []
    for a in args:
        if a == "--title" and not title:
            title = True
        elif a.startswith("--"):
            raise _Usage()
        else:
            pos.append(a)
    if len(pos) != 1:
        raise _Usage()
    return lambda: _out(normalize_bytes(_read(pos[0]), title))


def _parse_kind(args):
    if len(args) != 1:
        raise _Usage()
    return lambda: _out(comment_kind(_decode(_read(args[0]))).encode("ascii") + b"\n")


def _parse_canon(args):
    if len(args) != 3:
        raise _Usage()
    return lambda: _out(_canon_args(args))


def _parse_hash(args):
    if len(args) != 3:
        raise _Usage()
    return lambda: _out(hashlib.sha256(_canon_args(args)).hexdigest().encode("ascii") + b"\n")


def _parse_classify(args):
    if len(args) != 4:
        raise _Usage()
    return lambda: _out(_classify_args(args))


def _parse_fold(args):
    opts, files, i = {}, [], 0
    while i < len(args):
        a = args[i]
        if a in ("--anchor", "--comment-anchor"):
            if files or a in opts or i + 1 >= len(args):
                raise _Usage()
            opts[a] = args[i + 1]
            i += 2
        elif a.startswith("--"):
            raise _Usage()
        else:
            files.append(a)
            i += 1
    if "--anchor" not in opts or len(files) != 3:
        raise _Usage()
    return lambda: _out(_fold_args(opts, files))


# verb -> parser(args) -> a no-argument runner; a parser raises _Usage.
VERBS = {
    "normalize": _parse_normalize,
    "kind": _parse_kind,
    "canon": _parse_canon,
    "hash": _parse_hash,
    "classify": _parse_classify,
    "fold": _parse_fold,
}


def main(argv):
    try:
        if not argv or argv[0] not in VERBS:
            raise _Usage()
        run = VERBS[argv[0]](argv[1:])
    except _Usage:
        sys.stderr.buffer.write(b"usage: sow.py " + "|".join(VERBS).encode("ascii")
                                + b" ... (see the module docstring)\n")
        return 2
    try:
        run()
    except (OSError, ValueError, RecursionError):
        sys.stderr.buffer.write(b"sow: could not run\n")
        return 3
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
