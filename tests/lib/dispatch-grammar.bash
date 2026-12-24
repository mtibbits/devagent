# tests/lib/dispatch-grammar.bash — #1228: the skill-backed dispatch grammar the
# 17 step commands' lead keys on. Its one home (tests/next-dispatch-guard.bats and
# tests/evals-structure.bats load it); both patterns parse the same in bash ERE
# and Python `re`. Held in variables, so `[[ =~ ]]` matches the em dash byte for
# byte.

. "$(dirname "${BASH_SOURCE[0]}")/hermetic-env.bash"   # idempotent (#322)

DISPATCH_RE='^dispatch: ([A-Za-z0-9_.-]+)/([A-Za-z0-9_-]+) — step ([0-9]+) \(([a-z]+)\), skill-backed$'
RUN_RE='^→ Run /devagent:([a-z]+) ([A-Za-z0-9_.-]+) ([A-Za-z0-9_-]+)$'
export DISPATCH_RE RUN_RE
