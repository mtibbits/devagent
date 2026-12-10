context: subagent
model: fable
# Preship verification: Issue-1

## 1. Acceptance criteria executed: PASS (2 PASS, 0 FAIL)

### AC1. Parser cases
- ran the fixtures
- every leg green
tests: tests/lib_preship_report.bats::#1240 parse: colon headings, all PASS, give pass; tests/x.bats::a name with ; inside

### AC2. Recording
- the pytest leg
tests: tests/test_mod.py::TestThing::test_case[param-1]

## 2. Findings incorporated: PASS

### F1. BLOCKING: the parser dies inside a subshell
- fixed by returning a status
fix files: scripts/lib/preship-report.sh, tests/lib_preship_report.bats

### F2. MAJOR: the digest hides a failed cat
fix files: scripts/lib/preship-report.sh

## 3. Push preview: PASS
Clean.

## 4. Suite: PASS
Green.

## 5. MR body: PASS
Matches.

Pinned head: 0123456789abcdef0123456789abcdef01234567
Tree at end: clean
Verdict: PASS
