#!/usr/bin/env python3
"""staging_render.py — the trust render of a staged ticket (#715, #953).

Run as `python3 -I -X utf8 staging_render.py <fields.json> <comments.json>
<out> <repo> <num> <key> [<allow-file>]` (scripts/lib/staging.sh
staging_render). It composes the candidate issue.md from structured input and
parses no markdown:

  <fields.json>    one JSON object, `issue-fields`' output (scripts/issue/
                   github.sh cmd_issue_fields): string `title` (raw: it may
                   hold CR or LF), `body`, `state`, `author`, `url`,
                   `createdAt` (display values: `open`, `@alice`,
                   `YYYY-MM-DD`) and `labels`, an array of name strings.
                   These seven keys are required with these types; any other
                   key is ignored, so a backend that adds one breaks nothing.
  <comments.json>  sow.py classify's output (sow.sh sow_classify): `total`,
                   the comment count, or null after a failed post-fetch read;
                   `trusted`, the trusted comments in record order, each with
                   string `id` (unique), `author`, `created`
                   (`YYYY-MM-DDThh:mm:ssZ`) and `body`. Other keys (`granted`,
                   `meta`) are ignored here. A null total holds no trusted
                   comment, and no total is below the trusted count.
  <key>            the canonical key (trust_policy.canonical_key), for the
                   statement-of-work hash.
  <allow-file>     the trust policy's allowed_chars as a JSON array
                   (chars.load_allowlist); six arguments mean the empty
                   allowlist.

Both inputs are read strictly (sow.py's reader): invalid UTF-8, a repeated
object key, a wrong type or a lone surrogate is malformed.

It writes <out>, the candidate that pull's floor checks and staging_promote
installs byte for byte, in fetch's layout (so flags_get, issue_labels and
catchup read it unchanged), with LF line ends:

    # <repo>#<num> — <title>
    <blank>
    - State: <state>
    - Author: <author>
    - Labels: <names joined ", ">
    - URL: <url>
    - Created: <createdAt>
    <blank>
    ---
    <blank>
    <body>
    <blank>
    ---
    <blank>
    ## Comments (<total, or ? after a failed read>)
    [<blank>
    ### @<author id> · <created date> · comment <id>
    <blank>
    <comment body>]...                       (each trusted comment, record order)
    [<blank>
    <k> comments not rendered (untrusted, edited, widening or signature)]

k = total - the trusted count, and the count line is printed only for k > 0;
after a failed read it is `comments not rendered (the events or
comment-records read failed)`. With no comment and k = 0 the file ends at the
heading line.

Escapes (#923's and #715's, unchanged):
- A CR or LF in the title is a space (as fetch writes it), so a title cannot
  forge the header below it.
- chars.chars_escape_bytes on the title, the State, Author and Labels values
  (CHARS_KEYS), the body and each trusted comment body: an allowlisted set
  character whose run is at most two long becomes `<U+XXXX>`; every other
  character is left for the floor's `chars` check.
- Then each byte 0x00-0x1F or 0x7F in the title and in every header value
  (URL and Created included) becomes `<U+00HH>` (uppercase hex).
- The body and the comment bodies are otherwise byte for byte: their own CR,
  CRLF and control bytes stay. A body that holds the full trailer, or a
  comments section of its own, is rendered whole and gated as body text; the
  spans sidecar, not the layout, says where it ends.
- The comment heading's author id and comment id pass chars.py's id filter
  (a byte outside [A-Za-z0-9_.-] becomes `_`, 64 at most); its date is the
  validated created time's date.

Sidecars, compact ASCII JSON plus LF, written after <out>:
- <out>.mixed.json: chars.mixed_record_bytes over the unescaped title (CR and
  LF as spaces), then the body, then each trusted comment body
  (`comment:<id>`) in record order; `[]` when no word is mixed (#923).
- <out>.spans.json: `[["title",s,e],["body",s,e],["label",s,e],["state",s,e],
  ["author",s,e],["comment:<id>",s,e]...]`, byte offsets into <out> such that
  <out>[s:e] is that field's escaped bytes (label: the whole Labels value);
  the comments ordered by id compared as strings (code point order). The
  floor's `chars` check scans by these bounds (#953 Task 7).
Both live and die with the candidate (staging.sh).

Stdout: `sow <64 lowercase hex>`, sow.py's sow_hash over <key>, the RAW title
and body and the trusted comments' {id, body} (sow.py normalizes them once;
nothing is normalized here). State, labels, author, URL, created and the
comments that are not rendered are outside it.

Exit 0 ok · 2 usage (an argument count, or an empty or non-UTF-8 key) ·
3 malformed input, whose stderr is exactly `fields` or `comments` and never a
ticket byte · 4 a malformed allow file, or chars.py, its tables or sow.py
cannot load. On any exit but 0 nothing is written. Both streams are written
as bytes with b"\\n" (trust_policy.py's rule), so a CRLF host never adds a CR.
"""

from __future__ import annotations

import importlib.util
import os
import re
import sys


def _sibling(name: str):
    """Load scripts/lib/<name>.py by absolute path (never through sys.path:
    the script runs under `python3 -I`)."""
    path = os.path.join(os.path.dirname(os.path.abspath(__file__)), name + ".py")
    spec = importlib.util.spec_from_file_location(name, path)
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


try:
    _chars = _sibling("chars")
except Exception:  # noqa: BLE001 - main() reports exit 4
    _chars = None
try:
    _sow = _sibling("sow")
except Exception:  # noqa: BLE001 - main() reports exit 4
    _sow = None

CONTROL = re.compile(rb"[\x00-\x1f\x7f]")
# The header keys whose values take the chars escape (and are scanned, as
# label, state and author); URL and Created take the control escape only.
CHARS_KEYS = (b"State", b"Author", b"Labels")
FIELD_TYPES = (("title", str), ("body", str), ("state", str), ("author", str),
               ("labels", list), ("url", str), ("createdAt", str))
SEP = " — ".encode("utf-8")
NOT_RENDERED = b" comments not rendered (untrusted, edited, widening or signature)"
READ_FAILED = b"comments not rendered (the events or comment-records read failed)"


class Malformed(Exception):
    """The input is not what its producer writes; rc 3, str(e) the fixed word."""


def _escape(b: bytes) -> bytes:
    return CONTROL.sub(lambda m: b"<U+%04X>" % m.group(0)[0], b)


def _utf8(s: str, word: str) -> bytes:
    try:
        return s.encode("utf-8")
    except UnicodeEncodeError as e:  # a lone surrogate
        raise Malformed(word) from e


def _load(path: str, word: str) -> dict:
    try:
        return _sow._load_object(path)
    except (OSError, ValueError, RecursionError) as e:  # UnicodeDecodeError, JSONDecodeError, deep nesting
        raise Malformed(word) from e


def read_fields(path: str) -> dict:
    """{key: value} of the seven required keys, type-checked; others ignored."""
    obj = _load(path, "fields")
    out = {}
    for k, t in FIELD_TYPES:
        v = obj.get(k)
        if not isinstance(v, t):
            raise Malformed("fields")
        out[k] = v
    if not all(isinstance(n, str) for n in out["labels"]):
        raise Malformed("fields")
    return out


def read_comments(path: str) -> tuple:
    """(total or None, [{"id", "author", "created", "body"}] in record order)."""
    obj = _load(path, "comments")
    total, trusted = obj.get("total"), obj.get("trusted")
    if "total" not in obj or (total is not None and (type(total) is not int or total < 0)):
        raise Malformed("comments")
    if not isinstance(trusted, list):
        raise Malformed("comments")
    seen = set()
    out = []
    for c in trusted:
        if not isinstance(c, dict):
            raise Malformed("comments")
        cid, author, created, body = (c.get(k) for k in ("id", "author", "created", "body"))
        if not (isinstance(cid, str) and _sow._ID.fullmatch(cid)
                and isinstance(author, str) and _sow._ID.fullmatch(author)
                and isinstance(created, str) and _sow._TIME.fullmatch(created)
                and isinstance(body, str)) or cid in seen:
            raise Malformed("comments")
        seen.add(cid)
        out.append({"id": cid, "author": author, "created": created, "body": body})
    if (total is None and out) or (total is not None and len(out) > total):
        raise Malformed("comments")
    return total, out


def _id(s: str) -> bytes:
    """s through chars.py's id filter (the one comment field names take)."""
    return _chars._field("comment:" + s)[len("comment:"):].encode("ascii")


def render(fields: dict, total, trusted: list, repo: bytes, num: bytes, allow=frozenset()) -> tuple:
    """(candidate bytes, spans, mixed-script record entries)."""
    esc = _chars.chars_escape_bytes
    title = _utf8(fields["title"], "fields").replace(b"\r", b" ").replace(b"\n", b" ")
    body = _utf8(fields["body"], "fields")
    header = (
        (b"State", "state", _utf8(fields["state"], "fields")),
        (b"Author", "author", _utf8(fields["author"], "fields")),
        (b"Labels", "label", _utf8(", ".join(fields["labels"]), "fields")),
        (b"URL", None, _utf8(fields["url"], "fields")),
        (b"Created", None, _utf8(fields["createdAt"], "fields")),
    )
    comments = [(c, _utf8(c["body"], "comments")) for c in trusted]

    out = bytearray()
    at = {}

    def put(b: bytes, name=None):
        start = len(out)
        out.extend(b)
        if name is not None:
            at[name] = [name, start, len(out)]

    put(b"# " + repo + b"#" + num + SEP)
    put(_escape(esc(title, allow)), "title")
    put(b"\n\n")
    for key, name, value in header:
        put(b"- " + key + b": ")
        put(_escape(esc(value, allow) if key in CHARS_KEYS else value), name)
        put(b"\n")
    put(b"\n---\n\n")
    put(esc(body, allow), "body")
    put(b"\n\n---\n\n## Comments (" + (b"?" if total is None else b"%d" % total) + b")\n")
    for c, raw in comments:
        put(b"\n### @" + _id(c["author"]) + " · ".encode("utf-8") + c["created"][:10].encode("ascii")
            + " · comment ".encode("utf-8") + _id(c["id"]) + b"\n\n")
        put(esc(raw, allow), "comment:" + c["id"])
        put(b"\n")
    if total is None:
        put(b"\n" + READ_FAILED + b"\n")
    elif total > len(comments):
        put(b"\n%d" % (total - len(comments)) + NOT_RENDERED + b"\n")

    spans = [at[n] for n in ("title", "body", "label", "state", "author")]
    spans += [[_chars._field(n)] + at[n][1:] for n in sorted(k for k in at if k.startswith("comment:"))]
    record = _chars.mixed_record_bytes("title", title) + _chars.mixed_record_bytes("body", body)
    for c, raw in comments:
        record += _chars.mixed_record_bytes("comment:" + c["id"], raw)
    return bytes(out), spans, record


def main(argv: list) -> int:
    if len(argv) not in (6, 7):
        sys.stderr.buffer.write(
            b"usage: staging_render.py <fields.json> <comments.json> <out> <repo> <num> <key> [<allow-file>]\n")
        return 2
    fields_path, comments_path, out, repo, num, key = argv[:6]
    try:
        key.encode("utf-8")
    except UnicodeEncodeError:
        key = ""
    if not key:
        sys.stderr.buffer.write(b"staging_render.py: the key must be a non-empty UTF-8 string\n")
        return 2
    if _chars is None or _chars.LOAD_ERROR is not None or _sow is None:
        return 4
    try:
        allow = _chars.load_allowlist(argv[6] if len(argv) == 7 else None)
    except ValueError:
        return 4
    try:
        fields = read_fields(fields_path)
        total, trusted = read_comments(comments_path)
        text, spans, record = render(fields, total, trusted, os.fsencode(repo), os.fsencode(num), allow)
        token = _sow.sow_hash(key, fields["title"], fields["body"],
                              [{"id": c["id"], "body": c["body"]} for c in trusted])
    except Malformed as e:
        sys.stderr.buffer.write(str(e).encode("ascii") + b"\n")
        return 3
    with open(out, "wb") as fh:
        fh.write(text)
    with open(out + ".mixed.json", "wb") as fh:
        fh.write(_chars.record_json(record))
    with open(out + ".spans.json", "wb") as fh:
        fh.write(_chars.record_json(spans))
    sys.stdout.buffer.write(b"sow " + token.encode("ascii") + b"\n")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
