context: subagent
model: fable
# Preship verification: Issue-7

## 1. Acceptance criteria executed: PASS (4 PASS, 0 FAIL)

### AC1. The reader takes a plain entry
PASS.
tests: tests/a.bats::reads a plain entry; tests/test_views.py::TestRead::test_plain[lf-1]

### AC2. The reader takes a carried entry
carried from 89abcdef0123456789abcdef0123456789abcdef
````
### AC2. The reader takes a carried entry
tests: tests/a.bats::reads a carried entry
````

### AC3. A carried entry whose test file changed
carried from 89abcdef0123456789abcdef0123456789abcdef
````
### AC3. A carried entry whose test file changed
PASS.
tests: tests/b.bats::reads a changed file
````

### AC4. Shown by hand, with no evidence line
- ran the command and read its output

## 2. Findings applied and committed: PASS

### F1. MAJOR: the tool read a stale listing
Located in `scripts/tool.sh:12-14`; the listing is now read once.
fix files: scripts/tool.sh

## 3. Push preview: PASS
Clean.

## 4. Evidence cross-check: PASS
Green.

## 5. Spec-touch: PASS
Matches.

Pinned head: 0123456789abcdef0123456789abcdef01234567
Tree at end: clean
Verdict: PASS
