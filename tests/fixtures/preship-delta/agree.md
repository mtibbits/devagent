context: subagent
model: fable
# Preship verification: Issue-7

## 1. Acceptance criteria executed: PASS (1 PASS, 0 FAIL)

### AC1. The post-check runs before the verdict
PASS.
tests: tests/a.bats::the post-check runs before the verdict

## 2. Findings applied and committed: PASS

### F1. MAJOR: the command skipped the post-check
Located in `commands/preship.md`: the post-check step now runs before the verdict is written.
fix files: commands/preship.md

### F2. MAJOR: the report was read before it was written
Located: `preship.md` is read only after the artifact is in place.
fix files: scripts/tool.sh

### F3. MINOR: the tool printed a stale count
Located in `scripts/tool.sh`.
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
