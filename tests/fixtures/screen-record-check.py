"""tests/fixtures/screen-record-check.py <record> <provenance-record> — #717:
exit 0 iff every line of a screen record (scripts/lib/screen.sh's
`<candidate>.screen`, pull's `screen.md`) matches its rule, in order, and
its provenance line is the given record. An assertion names the line."""
import re
import sys

lines = open(sys.argv[1], "rb").read().decode("ascii").split("\n")
assert lines[-1] == "", "no final LF"
lines = lines[:-1]
MODEL = r"[A-Za-z0-9][A-Za-z0-9._:\[\]-]{0,63}"
HEAD = [r"devagent-screen-record 1", r"result (PASS|QUARANTINE|FAILED|SKIPPED)",
        r"detail (-|human-pass|unchanged|screen q[1-5] [a-z][a-z-]{1,23}|screen-failed [a-z-]+)",
        r"hash [0-9a-f]{64}", r"candidate_sha256 [0-9a-f]{64}", r"policy sha256:[0-9a-f]{64}",
        r"rubric ([1-9][0-9]{0,3}|-)", r"model (" + MODEL + r"|-)", r"cli ([0-9][0-9A-Za-z.+-]{0,31}|-)",
        r"time [0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z"]
for rx, line in zip(HEAD, lines):
    assert re.fullmatch(rx, line), (rx, line)
assert len(lines) > len(HEAD), "short record"
rest = lines[len(HEAD):]
if lines[1] in ("result PASS", "result QUARANTINE"):
    body = ([r"verdict (PASS|QUARANTINE)"]
            + [r"q%d (ok none|flag [a-z][a-z-]{1,23}( [0-9,]+)?)" % i for i in range(1, 6)]
            + [r"size (S|M|L|XL)", r"globs (-|[!-~]{1,128}( [!-~]{1,128}){0,15})"])
    for rx, line in zip(body, rest):
        assert re.fullmatch(rx, line), (rx, line)
    rest = rest[len(body):]
assert rest == ["provenance " + sys.argv[2]], rest
