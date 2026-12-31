#!/usr/bin/env bats
# #1168: scripts/efficiency.sh — /devagent:efficiency [project] [--last N] writes a review of the
# recently closed issues from one cost-report run; --close <file> checks, closes and commits it.
# cost-report is a stub (DEVAGENT_COST_REPORT) except in the one leg that runs the real script.

. "$(dirname "$BATS_TEST_FILENAME")/lib/hermetic-env.bash"
load 'helpers/common'
load 'helpers/devdoc-repo'

REPO="$(cd "$(dirname "$BATS_TEST_FILENAME")/.." && pwd)"
LIB="$REPO/scripts/lib/efficiency.py"

setup() {
  TMPROOT="$(mktemp -d)"
  DEV="$TMPROOT/devdoc"
  SRC="$TMPROOT/src"
  mkdir -p "$DEV" "$SRC"
  export HOME="$TMPROOT/home"
  export DA_HOME="$HOME/.claude/devagent"
  _home "$DA_HOME" h
  STUB="$TMPROOT/stub-cost-report"
  export STUB_LOG="$TMPROOT/stub.log" STUB_OUT="$TMPROOT/stub.jsonl"
  : > "$STUB_LOG"
  : > "$STUB_OUT"
  cat > "$STUB" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$STUB_LOG"
if [ -n "${STUB_HOOK:-}" ]; then eval "$STUB_HOOK"; fi
if [ -n "${STUB_ERR:-}" ]; then printf '%s\n' "$STUB_ERR" >&2; fi
cat "$STUB_OUT"
exit "${STUB_RC:-0}"
EOF
  chmod +x "$STUB"
  export DEVAGENT_COST_REPORT="$STUB"
  TODAY="$(date -u +%Y-%m-%d)"
}

teardown() {
  rm -rf "$TMPROOT"
}

# _home <da_home> <host_id> [commit_devdoc]: a devagent home naming project p over the shared
# devdoc, its host by [archive].host_id (no transcripts_dir: no archive); commit_devdoc false
# unless given.
_home() {
  mkdir -p "$1/state"
  cat > "$1/config.toml" <<EOF
[project.p]
source_dir = "$SRC"
devdoc_dir = "$DEV"

[project.p.issue_source]
backend = "github"
repo    = "acme/p"

[project.p.permissions]
commit_devdoc = ${3:-false}

[archive]
host_id = "$2"
EOF
}

# _closed <Issue-N> <days ago>: an issue dir that cleanup closed that many days ago
_closed() {
  mkdir -p "$DEV/$1"
  printf '# %s\n\n## Log\n- %s  cleanup: closed\n' "$1" "$(date -u -d "$2 days ago" '+%Y-%m-%d %H:%M')" \
    > "$DEV/$1/checklist.md"
}

# _review <host> <name> <status> <issues> [written]: a review file (header and a stub body)
_review() {
  local f="$DEV/EfficiencyReviews/$1/$2"
  mkdir -p "${f%/*}"
  printf -- '---\nhost: %s\nwritten: %s\nissues: %s\nprevious: (none)\nstatus: %s\n---\n\n# stub\n' \
    "$1" "${5:-2026-11-01T10:00:00+00:00}" "$4" "$3" > "$f"
  printf '%s\n' "$f"
}

# _figs <Issue-N>...: the stub's JSON Lines, the fixture's first object under each issue; an id
# written <Issue-N>:tiny gets a one-second object
_figs() {
  python3 - "$REPO/tests/fixtures/efficiency/figures.jsonl" "$@" > "$STUB_OUT" <<'PY'
import json, sys
base = json.loads(open(sys.argv[1], encoding="utf-8").readline())
for arg in sys.argv[2:]:
    issue, _, tiny = arg.partition(":")
    o = dict(base, issue=issue)
    if tiny:
        k = {w: {x: 0 for x in ("model", "tests", "ci", "devagent", "git", "agents", "other")}
             for w in ("main", "subagents")}
        k["main"]["model"] = 1
        o["steps"] = {"draftmr": {"agent_busy_s": 1, "busy_by_kind_s": k, "calls": 1, "main": 1,
                                  "subagents": 0, "total": 1}}
    print(json.dumps(o))
PY
}

_eff() { run bash -c 'cd "$1" && shift && bash "$0" "$@"' "$REPO/scripts/efficiency.sh" "$SRC" "$@"; }
_files() { find "$DEV/EfficiencyReviews" -type f 2>/dev/null | sort; }
_wrote() { printf '%s\n' "$output" | sed -n 's/^wrote: //p'; }
_header_field() { sed -n "s/^$2: //p" "$1" | head -n 1; }

# _answer <file>: fill the four Findings answers so the review can close
_answer() {
  python3 - "$1" <<'PY'
import sys
p = sys.argv[1]
text = open(p, encoding="utf-8", newline="").read()
for a in ("`tests` took most, in draftmr.", "draftmr; warranted.", "This is the first review.",
          "- No proposal: nothing stood out"):
    text = text.replace("(answer here)", a, 1)
open(p, "w", encoding="utf-8", newline="").write(text)
PY
}

# ---- write: the window -------------------------------------------------------

@test "write: window is the uncovered measured closed issues, newest first, at most --last" {
  _closed Issue-1 1; _closed Issue-2 2; _closed Issue-3 3; _closed Issue-4 4
  _review h-2 2026-11-01.md closed Issue-2 >/dev/null
  _figs Issue-1 Issue-2:tiny Issue-4
  _eff p --last 1
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  [[ "$output" == *"1 issue(s) in the window: Issue-1; 1 not measured on this host; 1 waiting past --last"* ]]
  f="$(_wrote)"
  [ "$(_header_field "$f" issues)" = "Issue-1" ]
  grep -qxF 'Not measured on this host: Issue-3' "$f"
  [ "$(wc -l < "$STUB_LOG")" -eq 1 ]
  grep -qxF -- '--project p --time --json' "$STUB_LOG"
}

@test "write: an open review covers nothing" {
  _closed Issue-1 1
  _review h-2 2026-11-01.md open Issue-1 >/dev/null
  _figs Issue-1
  _eff p
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  [ "$(_header_field "$(_wrote)" issues)" = "Issue-1" ]
}

@test "write: --last refused [0|-1|x|01|\"\"|1234567890]" {
  _closed Issue-1 1
  _figs Issue-1
  local v n=0
  for v in 0 -1 x 01 "" 1234567890; do
    _eff p --last "$v"
    [ "$status" -eq 2 ] || { echo "--last '$v': rc=$status $output"; false; }
    [[ "$output" == *"--last needs a whole number of 1 or more: '$v'"* ]] || { echo "$output"; false; }
    n=$((n + 1))
  done
  [ "$n" -eq 6 ]
  [ -z "$(_files)" ]
  [ ! -s "$STUB_LOG" ]
}

@test "write: usage errors exit 2 [unknown flag|missing value|second positional|--last with --close]" {
  local n=0
  _eff p --frob;                 [ "$status" -eq 2 ]; [[ "$output" == *"usage:"* ]]; n=$((n + 1))
  _eff p --last;                 [ "$status" -eq 2 ]; [[ "$output" == *"usage:"* ]]; n=$((n + 1))
  _eff p q;                      [ "$status" -eq 2 ]; [[ "$output" == *"usage:"* ]]; n=$((n + 1))
  _eff p --last 2 --close x.md;  [ "$status" -eq 2 ]; [[ "$output" == *"usage:"* ]]; n=$((n + 1))
  _eff p --close;                [ "$status" -eq 2 ]; [[ "$output" == *"usage:"* ]]; n=$((n + 1))
  [ "$n" -eq 5 ]
  [ ! -s "$STUB_LOG" ]
}

@test "write: no uncovered closed issue exits 0 without scanning" {
  _closed Issue-1 1
  _review h-2 2026-11-01.md closed Issue-1 >/dev/null
  _closed Issue-5 40
  _eff p
  [ "$status" -eq 0 ]
  [[ "$output" == *"efficiency: p: no review written - no issue closed in the last 30 days is uncovered"* ]]
  [ ! -s "$STUB_LOG" ]
}

@test "write: every measured issue covered exits 0 and writes no file" {
  _closed Issue-1 1; _closed Issue-2 2
  _review h-2 2026-11-01.md closed Issue-1 >/dev/null
  _figs Issue-1
  before="$(_files)"
  _eff p
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  [[ "$output" == *"no review written - none of the 1 uncovered closed issue(s) has figures on this host (not measured: Issue-2)"* ]]
  [ "$(_files)" = "$before" ]
}

@test "write: cost-report failure writes nothing" {
  _closed Issue-1 1
  _figs Issue-1
  STUB_RC=3 _eff p
  [ "$status" -eq 1 ]
  [[ "$output" == *"cost-report exited 3; no review written"* ]]
  [ -z "$(_files)" ]
}

@test "write: cost-report's no-calls exit is an empty measured set (exit 0, no file)" {
  _closed Issue-1 1
  STUB_RC=1 STUB_ERR="cost-report: no calls attributed to project p" _eff p
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  [[ "$output" == *"no review written - none of the 1 uncovered closed issue(s) has figures on this host (not measured: Issue-1)"* ]]
  [[ "$output" == *"WARNING: using DEVAGENT_COST_REPORT="*" instead of cost-report"* ]]
  [ -z "$(_files)" ]
}

@test "write: any other cost-report rc 1 refuses" {
  _closed Issue-1 1
  STUB_RC=1 STUB_ERR="cost-report: no calls attributed to project q" _eff p
  [ "$status" -eq 1 ]
  [[ "$output" == *"cost-report exited 1; no review written"* ]]
  [ -z "$(_files)" ]
}

@test "write: the real cost-report runs when the seam is unset (empty transcript store: the no-calls path)" {
  _closed Issue-1 1
  mkdir -p "$TMPROOT/claude/projects/x"
  : > "$TMPROOT/claude/projects/x/s.jsonl"
  CLAUDE_CONFIG_DIR="$TMPROOT/claude" DEVAGENT_COST_REPORT= _eff p
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  [[ "$output" == *"cost-report: no calls attributed to project p"* ]]
  [[ "$output" == *"(not measured: Issue-1)"* ]]
  [[ "$output" != *"using DEVAGENT_COST_REPORT"* ]]
  [ ! -s "$STUB_LOG" ]
  [ -z "$(_files)" ]
}

@test "write: output without steps names #1167 and writes nothing" {
  _closed Issue-1 1
  python3 -c 'import json; print(json.dumps({"project": "p", "issue": "Issue-1", "calls": 1, "time_rule": {}}))' \
    > "$STUB_OUT"
  _eff p
  [ "$status" -eq 1 ]
  [[ "$output" == *"no per-step figures (steps)"*"#1167"* ]]
  [ -z "$(_files)" ]
}

# ---- two hosts -------------------------------------------------------------

@test "two hosts: a review closed under h leaves X out of h-2's window" {
  _closed Issue-1 1; _closed Issue-2 2
  _figs Issue-1
  _eff p
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  f="$(_wrote)"
  [ "$(_header_field "$f" issues)" = "Issue-1" ]
  _answer "$f"
  python3 "$LIB" close --devdoc "$DEV" --file "$f"
  [ "$(_header_field "$f" status)" = "closed" ]
  H2="$TMPROOT/home2"; _home "$H2" h-2
  _figs Issue-1 Issue-2
  DA_HOME="$H2" _eff p
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  g="$(_wrote)"
  [[ "$g" == "$DEV/EfficiencyReviews/h-2/"* ]]
  [ "$(_header_field "$g" issues)" = "Issue-2" ]   # Issue-2, h's not-measured issue, stayed uncovered
  grep -qxF 'Not measured on this host: (none)' "$g"
}

@test "two hosts: same-day reviews land at different paths" {
  _closed Issue-1 1
  _review h "$TODAY.md" closed Issue-9 >/dev/null
  _figs Issue-1
  _eff p
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  [ "$(_wrote)" = "$DEV/EfficiencyReviews/h/$TODAY-2.md" ]
  H2="$TMPROOT/home2"; _home "$H2" h-2
  DA_HOME="$H2" _eff p
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  [ "$(_wrote)" = "$DEV/EfficiencyReviews/h-2/$TODAY.md" ]
  [ -f "$DEV/EfficiencyReviews/h/$TODAY.md" ]
  [ -f "$DEV/EfficiencyReviews/h/$TODAY-2.md" ]
}

@test "two hosts: DEVAGENT_HOST_ID overrides [archive].host_id" {
  _closed Issue-1 1
  _figs Issue-1
  DEVAGENT_HOST_ID=other _eff p
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  [[ "$(_wrote)" == "$DEV/EfficiencyReviews/other/"* ]]
}

@test "two hosts: host .. is refused" {
  _closed Issue-1 1
  _figs Issue-1
  DEVAGENT_HOST_ID=.. _eff p
  [ "$status" -eq 1 ]
  [[ "$output" == *'host id must match [A-Za-z0-9._-]+, without ".."'* ]]
  [ ! -e "$DEV/EfficiencyReviews" ]
  [ ! -s "$STUB_LOG" ]
}

@test "two hosts: a CRLF closed review under h covers X for h-2 and is its previous" {
  _closed Issue-1 1; _closed Issue-2 2
  f="$(_review h 2026-11-20.md closed Issue-1 2026-11-20T10:00:00+00:00)"
  sed -i 's/$/\r/' "$f"
  H2="$TMPROOT/home2"; _home "$H2" h-2
  _figs Issue-1 Issue-2
  DA_HOME="$H2" _eff p
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  g="$(_wrote)"
  [ "$(_header_field "$g" issues)" = "Issue-2" ]
  grep -qxF 'Previous review: EfficiencyReviews/h/2026-11-20.md' "$g"
}

# ---- one open review per host ----------------------------------------------

@test "one open: an open review of h refuses before the scan" {
  _closed Issue-1 1
  f="$(_review h 2026-11-02.md open Issue-7)"
  _figs Issue-1
  _eff p
  [ "$status" -eq 1 ]
  [[ "$output" == *"an open review of this host exists: $f - close it with /devagent:efficiency p --close $f, or delete it"* ]]
  [ ! -s "$STUB_LOG" ]
}

@test "one open: a review opened during the scan wins" {
  _closed Issue-1 1
  _figs Issue-1
  STUB_HOOK="printf -- '---\nhost: h\nwritten: 2026-11-01T10:00:00+00:00\nissues: Issue-7\nprevious: (none)\nstatus: open\n---\n' > '$DEV/EfficiencyReviews/h/$TODAY.md'"
  mkdir -p "$DEV/EfficiencyReviews/h"
  STUB_HOOK="$STUB_HOOK" _eff p
  [ "$status" -eq 1 ]
  [[ "$output" == *"an open review of this host exists: $DEV/EfficiencyReviews/h/$TODAY.md"* ]]
  [ "$(_files)" = "$DEV/EfficiencyReviews/h/$TODAY.md" ]
}

# ---- the file ----------------------------------------------------------------

@test "file: layout" {
  _closed Issue-1 1; _closed Issue-2 2
  _figs Issue-1 Issue-2
  _eff p
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  f="$(_wrote)"
  [ "$f" = "$DEV/EfficiencyReviews/h/$TODAY.md" ]
  [[ "$output" == *"project: p"* ]]
  [ "$(sed -n 1p "$f")" = "---" ]
  [ "$(sed -n 7p "$f")" = "---" ]
  [ "$(_header_field "$f" host)" = "h" ]
  [ "$(_header_field "$f" issues)" = "Issue-1 Issue-2" ]
  [ "$(_header_field "$f" status)" = "open" ]
  grep -qxF 'Time rule: idle_gap 5 min, tool_gap 60 min, attention_cap 15 min' "$f"
  grep -qxF '## Per step' "$f"
  grep -qxF '## Totals by kind' "$f"
  grep -qxF '### 4. Proposals' "$f"
  [ "$(grep -c '^### [1-4]\. ' "$f")" -eq 4 ]
  [ "$(grep -cxF '(answer here)' "$f")" -eq 4 ]
}

@test "previous: an earlier closed review under h-2 is named; an open one is not; none says first" {
  _closed Issue-1 1
  _figs Issue-1
  _review h-2 2026-11-03.md open Issue-8 2026-11-03T10:00:00+00:00 >/dev/null
  _eff p
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  f="$(_wrote)"
  grep -qxF 'This is the first review.' "$f"
  [ "$(_header_field "$f" previous)" = "(none)" ]
  rm "$f"
  _review h-2 2026-11-01.md closed Issue-9 2026-11-01T10:00:00+00:00 >/dev/null
  _eff p
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  f="$(_wrote)"
  grep -qxF 'Previous review: EfficiencyReviews/h-2/2026-11-01.md' "$f"
  [ "$(_header_field "$f" previous)" = "EfficiencyReviews/h-2/2026-11-01.md" ]
}

# ---- close -------------------------------------------------------------------

# _git_devdoc: make the devdoc its own git repository with one seed commit
_git_devdoc() {
  git -C "$DEV" -c init.defaultBranch=main init -q
  git -C "$DEV" config user.email t@example.com
  git -C "$DEV" config user.name Test
  printf 'seed\n' > "$DEV/seed.md"
  git -C "$DEV" add -A && git -C "$DEV" commit -q -m seed
}

# _answered: write a review under h, answer it and print its path
_answered() {
  _closed Issue-1 1
  _figs Issue-1
  _eff p
  [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  local f; f="$(_wrote)"
  _answer "$f"
  printf '%s\n' "$f"
}

# _edit <file> <case>: one Close-refusal edit of an answered review (heading 4 holds the
# `- No proposal:` line _answer wrote; the table's steps are draftmr and implement)
_edit() {
  python3 - "$1" "$2" <<'PY2'
import sys
p, case = sys.argv[1], sys.argv[2]
t = open(p, encoding="utf-8", newline="").read()
NP = "- No proposal: nothing stood out"
def h4(lines):
    return t.replace(NP, "\n".join(lines))
H3 = "### 3. What moved since the previous review, and did its proposals help?\n"
edits = {
    "header": lambda: t.replace("host: h\n", "host: h!\n", 1),
    "missing-h3": lambda: t.replace(H3, ""),
    "placeholder": lambda: t.replace("`tests` took most, in draftmr.", "(answer here)"),
    "empty-answer": lambda: t.replace("draftmr; warranted.", ""),
    "prose-h4": lambda: h4(["Nothing to propose."]),
    "empty-title": lambda: h4(["- Proposal: (row: draftmr, tests)"]),
    "column-speed": lambda: h4(["- Proposal: cut it (row: draftmr, speed)"]),
    "no-proposal-beside": lambda: h4([NP, "- Proposal: cut it (row: draftmr, tests)"]),
    "four-proposals": lambda: h4(["- Proposal: cut %d (row: draftmr, tests)" % i for i in range(4)]),
    "step-not-in-table": lambda: h4(["- Proposal: cut it (row: nosuch, tests)"]),
    "tokens": lambda: h4(["- Proposal: trim the prompt (row: draftmr, tokens)"]),
    "model": lambda: h4(["- Proposal: a smaller model (row: implement, model)"]),
}
u = edits[case]()
assert u != t, case
open(p, "w", encoding="utf-8", newline="").write(u)
PY2
}

_head() { git -C "$DEV" rev-parse HEAD; }

@test "close: each refusal commits nothing" {
  _home "$DA_HOME" h true
  _git_devdoc
  f="$(_answered)"
  good="$TMPROOT/good.md"; cp "$f" "$good"
  head0="$(_head)"
  local n=0 c target
  # two path cases
  mkdir -p "$DEV/EfficiencyReviews/h-2" "$DEV/elsewhere"
  for target in "$DEV/elsewhere/${f##*/}" "$DEV/EfficiencyReviews/h-2/${f##*/}"; do
    cp "$good" "$target"
    _eff p --close "$target"
    [ "$status" -eq 1 ] || { echo "$target: rc=$status $output"; false; }
    [[ "$output" == *"is not a review of this host"* ]] || { echo "$output"; false; }
    [ "$(_header_field "$target" status)" = "open" ]
    rm "$target"
    n=$((n + 1))
  done
  # one header case and nine Findings cases
  for c in header missing-h3 placeholder empty-answer prose-h4 empty-title column-speed \
           no-proposal-beside four-proposals step-not-in-table; do
    cp "$good" "$f"
    _edit "$f" "$c"
    _eff p --close "$f"
    [ "$status" -eq 1 ] || { echo "$c: rc=$status $output"; false; }
    [[ "$output" == *"efficiency: "* ]] || { echo "$c: $output"; false; }
    [ "$(_head)" = "$head0" ] || { echo "$c committed"; false; }
    grep -qx 'status: open' "$f" || { echo "$c: not open"; false; }
    n=$((n + 1))
  done
  [ "$n" -eq 12 ]
  [ "$(_head)" = "$head0" ]
}

@test "close: No proposal alone closes, and so do tokens and model proposals" {
  f="$(_answered)"
  good="$TMPROOT/good.md"; cp "$f" "$good"
  local n=0 c
  for c in none tokens model; do
    cp "$good" "$f"
    [ "$c" = none ] || _edit "$f" "$c"
    _eff p --close "$f"
    [ "$status" -eq 0 ] || { echo "$c: rc=$status $output"; false; }
    [ "$(_header_field "$f" status)" = "closed" ] || { echo "$c: not closed"; false; }
    n=$((n + 1))
  done
  [ "$n" -eq 3 ]
}

@test "close: commit_devdoc true commits only that file" {
  _home "$DA_HOME" h true
  _git_devdoc
  f="$(_answered)"
  rel="${f#"$DEV/"}"
  printf 'x\n' > "$DEV/x.md"; git -C "$DEV" add x.md
  _eff p --close "$f"
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  [[ "$output" == *"committed: $rel"* ]]
  [[ "$output" != *"already committed"* ]]
  [ "$(git -C "$DEV" show --name-only --format= HEAD)" = "$rel" ]
  [ "$(git -C "$DEV" log -1 --format=%s)" = "efficiency(p): h/$(basename "$f" .md)" ]
  git -C "$DEV" log -1 --format=%B | grep -q '^Signed-off-by: '
  [ "$(git -C "$DEV" diff --cached --name-only)" = "x.md" ]
  git -C "$DEV" show "HEAD:$rel" | grep -qx 'status: closed'
}

@test "close: a review path that devDoc's git ignores is refused and left open (red-team)" {
  _home "$DA_HOME" h true
  _git_devdoc
  head0="$(_head)"
  f="$(_answered)"
  printf 'EfficiencyReviews/\n' > "$DEV/.gitignore"
  _eff p --close "$f"
  [ "$status" -eq 1 ] || { echo "rc=$status $output"; false; }
  [[ "$output" == *"is ignored by git in devDoc; nothing committed, review left open"* ]]
  [[ "$output" != *"committed: "* ]]
  [ "$(_header_field "$f" status)" = "open" ]
  [ "$(_head)" = "$head0" ]
}

@test "close: commit_devdoc false closes and commits nothing" {
  _git_devdoc
  head0="$(_head)"
  f="$(_answered)"
  _eff p --close "$f"
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  [[ "$output" == *"closed: $f"* ]]
  [[ "$output" == *"not committed: commit_devdoc is false"* ]]
  [ "$(_header_field "$f" status)" = "closed" ]
  [ "$(_head)" = "$head0" ]
}

@test "close: devDoc outside git warns and exits 0, closed" {
  _home "$DA_HOME" h true
  f="$(_answered)"
  _eff p --close "$f"
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  [[ "$output" == *"commit_devdoc is true but devdoc is not a git repository; the review is closed and not committed"* ]]
  [ "$(_header_field "$f" status)" = "closed" ]
}

# _git_stub <body>: a DEVAGENT_GIT that runs <body> on `commit` and is real git otherwise
_git_stub() {
  cat > "$TMPROOT/git-stub" <<EOF
#!/usr/bin/env bash
for a in "\$@"; do
  if [ "\$a" = commit ]; then $1; fi
done
exec git "\$@"
EOF
  chmod +x "$TMPROOT/git-stub"
}

@test "close: a failing commit leaves the header open" {
  _home "$DA_HOME" h true
  _git_devdoc
  head0="$(_head)"
  f="$(_answered)"; rel="${f#"$DEV/"}"
  _git_stub 'exit 1'
  DEVAGENT_GIT="$TMPROOT/git-stub" _eff p --close "$f"
  [ "$status" -eq 1 ] || { echo "rc=$status $output"; false; }
  [[ "$output" == *"git commit failed"* ]]
  [ "$(_header_field "$f" status)" = "open" ]
  [ "$(_head)" = "$head0" ]
  git -C "$DEV" diff --cached --quiet -- "$rel"
  [ ! -e "$(git -C "$DEV" rev-parse --absolute-git-dir)/devagent-devdoc.lock" ]
}

@test "close: TERM before the commit completes leaves the header open" {
  _home "$DA_HOME" h true
  _git_devdoc
  head0="$(_head)"
  f="$(_answered)"; rel="${f#"$DEV/"}"
  _git_stub 'kill -TERM $PPID; exit 1'
  DEVAGENT_GIT="$TMPROOT/git-stub" _eff p --close "$f"
  [ "$status" -eq 143 ] || { echo "rc=$status $output"; false; }
  [ "$(_header_field "$f" status)" = "open" ]
  [ "$(_head)" = "$head0" ]
  git -C "$DEV" diff --cached --quiet -- "$rel"
  [ ! -e "$(git -C "$DEV" rev-parse --absolute-git-dir)/devagent-devdoc.lock" ]
}

@test "close: TERM during a commit that lands keeps the review closed (red-team)" {
  _home "$DA_HOME" h true
  _git_devdoc
  head0="$(_head)"
  f="$(_answered)"; rel="${f#"$DEV/"}"
  _git_stub 'kill -TERM $PPID'   # signal, then the real commit runs to completion
  DEVAGENT_GIT="$TMPROOT/git-stub" _eff p --close "$f"
  [ "$status" -eq 143 ] || { echo "rc=$status $output"; false; }
  [ "$(_head)" != "$head0" ]
  git -C "$DEV" show "HEAD:$rel" | grep -qx 'status: closed'
  [ "$(_header_field "$f" status)" = "closed" ]
  git -C "$DEV" diff --quiet HEAD -- "$rel"
  [ ! -e "$(git -C "$DEV" rev-parse --absolute-git-dir)/devagent-devdoc.lock" ]
}

# _sub_devdoc: devdoc as a subfolder of the git repository (the operator layout: devDoc/<project>/)
_sub_devdoc() {
  TOP="$TMPROOT/top"; DEV="$TOP/devdoc"; mkdir -p "$DEV"
  _home "$DA_HOME" h true
  git -C "$TOP" -c init.defaultBranch=main init -q
  git -C "$TOP" config user.email t@example.com
  git -C "$TOP" config user.name Test
  printf 'seed\n' > "$TOP/seed.md"
  git -C "$TOP" add -A && git -C "$TOP" commit -q -m seed
}

@test "close: devdoc in a subfolder of the repository commits the review (review)" {
  _sub_devdoc
  f="$(_answered)"; rel="${f#"$DEV/"}"
  _eff p --close "$f"
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  [ "$(git -C "$TOP" show --name-only --format= HEAD)" = "devdoc/$rel" ]
  git -C "$TOP" show "HEAD:devdoc/$rel" | grep -qx 'status: closed'
  git -C "$TOP" diff --cached --quiet
}

@test "close: a failing commit of a review already tracked open, devdoc in a subfolder, stages nothing (review)" {
  _sub_devdoc
  f="$(_answered)"; rel="${f#"$DEV/"}"
  git -C "$TOP" add -- "devdoc/$rel" && git -C "$TOP" commit -q -m "open review"
  head0="$(git -C "$TOP" rev-parse HEAD)"
  _git_stub 'exit 1'
  DEVAGENT_GIT="$TMPROOT/git-stub" _eff p --close "$f"
  [ "$status" -eq 1 ] || { echo "rc=$status $output"; false; }
  [ "$(_header_field "$f" status)" = "open" ]
  [ "$(git -C "$TOP" rev-parse HEAD)" = "$head0" ]
  git -C "$TOP" diff --cached --quiet || { git -C "$TOP" status --short; false; }
  git -C "$TOP" ls-files --error-unmatch -- "devdoc/$rel" >/dev/null
}

@test "close: a held devDoc lock times out, commits nothing and never marks the review closed (red-team)" {
  _home "$DA_HOME" h true
  _git_devdoc
  head0="$(_head)"
  f="$(_answered)"
  ln "$f" "$TMPROOT/keep"   # same inode while the file is never rewritten (set_status replaces it)
  mkdir "$(git -C "$DEV" rev-parse --absolute-git-dir)/devagent-devdoc.lock"
  DEVAGENT_DEVDOC_LOCK_TIMEOUT=0 _eff p --close "$f"
  [ "$status" -eq 1 ] || { echo "rc=$status $output"; false; }
  [[ "$output" == *"devDoc lock timed out; nothing committed, review left open"* ]]
  [ "$f" -ef "$TMPROOT/keep" ] || { echo "the review was rewritten while the lock was not held"; false; }
  [ "$(_header_field "$f" status)" = "open" ]
  [ "$(_head)" = "$head0" ]
}

@test "close: a CRLF review closes and reads closed" {
  f="$(_answered)"
  sed -i 's/$/\r/' "$f"
  _eff p --close "$f"
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  [ "$(sed -n 6p "$f")" = $'status: closed\r' ]
}

# ---- the command doc's remedies, run as printed -----------------------------------

@test "doc: the forced-kill hand commit, run exactly as commands/efficiency.md prints it" {
  _home "$DA_HOME" h true
  _git_devdoc
  f="$(_answered)"
  python3 "$LIB" close --devdoc "$DEV" --file "$f" >/dev/null   # closed, as a killed --close leaves it
  name="$(basename "$f" .md)"
  local n=0 line
  while IFS= read -r line; do
    line="${line//<devdoc_dir>/$DEV}"; line="${line//<host>/h}"
    line="${line//<name>/$name}"; line="${line//<project>/p}"
    eval "$line"
    n=$((n + 1))
  done < <(grep -E '^git -C <devdoc_dir> (add|commit) ' "$REPO/commands/efficiency.md")
  [ "$n" -eq 2 ]
  [ "$(git -C "$DEV" show --name-only --format= HEAD)" = "EfficiencyReviews/h/$name.md" ]
  [ "$(git -C "$DEV" log -1 --format=%s)" = "efficiency(p): h/$name" ]
  git -C "$DEV" show "HEAD:EfficiencyReviews/h/$name.md" | grep -qx 'status: closed'
}

@test "doc: resume an open review - the one-open refusal's file is answered and closed" {
  _closed Issue-1 1
  f="$(_review h 2026-11-02.md open Issue-7)"
  _figs Issue-1
  _eff p
  [ "$status" -eq 1 ]
  # the command takes the file and the --close call from the refusal
  open="$(printf '%s\n' "$output" | sed -n 's/.*an open review of this host exists: \(.*\) - close it with .*/\1/p')"
  [ "$open" = "$f" ]
  cmd="$(printf '%s\n' "$output" | sed -n 's/.* - close it with \/devagent:efficiency \(.*\), or delete it$/\1/p')"
  [ "$cmd" = "p --close $f" ]
  # a real review in place of the stub body: written fresh, then moved onto the open file
  rm "$f"
  _eff p
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  mv "$(_wrote)" "$f"
  _answer "$f"
  read -r -a argv <<< "$cmd"
  _eff "${argv[@]}"
  [ "$status" -eq 0 ] || { echo "$output"; false; }
  [ "$(_header_field "$f" status)" = "closed" ]
}

# ---- final review fixes ------------------------------------------------------------

# _git_stub_on <verb> <body>: a DEVAGENT_GIT that runs <body> on <verb> and is real git otherwise
_git_stub_on() {
  cat > "$TMPROOT/git-stub" <<EOF2
#!/usr/bin/env bash
for a in "\$@"; do
  if [ "\$a" = $1 ]; then $2; fi
done
exec git "\$@"
EOF2
  chmod +x "$TMPROOT/git-stub"
}

@test "close: a failing git status commits nothing, reopens and exits 1 (final review)" {
  _home "$DA_HOME" h true
  _git_devdoc
  head0="$(_head)"
  f="$(_answered)"
  _git_stub_on status 'exit 128'
  DEVAGENT_GIT="$TMPROOT/git-stub" _eff p --close "$f"
  [ "$status" -eq 1 ] || { echo "rc=$status $output"; false; }
  [[ "$output" == *"git status failed; nothing committed, review reopened"* ]]
  [[ "$output" != *"committed: "* ]]
  [ "$(_header_field "$f" status)" = "open" ]
  [ "$(_head)" = "$head0" ]
}

@test "close: a devDoc mid-rebase or on a detached HEAD commits nothing and leaves the review untouched (final review)" {
  _home "$DA_HOME" h true
  _git_devdoc
  f="$(_answered)"
  local n=0 c head0
  for c in rebase detached; do
    head0="$(_head)"
    rm -f "$TMPROOT/keep"; ln "$f" "$TMPROOT/keep"
    case "$c" in
      rebase)   mkdir "$DEV/.git/rebase-merge" ;;
      detached) rmdir "$DEV/.git/rebase-merge"; git -C "$DEV" checkout -q --detach ;;
    esac
    _eff p --close "$f"
    [ "$status" -eq 1 ] || { echo "$c: rc=$status $output"; false; }
    case "$c" in
      rebase)   [[ "$output" == *"devDoc is mid-rebase; nothing committed, review left open"* ]] || { echo "$output"; false; } ;;
      detached) [[ "$output" == *"devDoc HEAD is detached; nothing committed, review left open"* ]] || { echo "$output"; false; } ;;
    esac
    [ "$f" -ef "$TMPROOT/keep" ] || { echo "$c: the review was rewritten"; false; }
    [ "$(_header_field "$f" status)" = "open" ]
    [ "$(_head)" = "$head0" ]
    n=$((n + 1))
  done
  [ "$n" -eq 2 ]
}

# ---- #1056: the shared devDoc commit --------------------------------------------------

# _gate_eff <sub> <n>: $W, a git that finds index.lock held for the first <n> <sub> calls
_gate_eff() {
  W="$(devdoc_git_gate_wrapper "$TMPROOT/gate" "$1" "$2")"
  export DEVAGENT_DEVDOC_INDEX_POLL_MS=10
}

@test "#1056 close waits out a held index.lock" {
  _home "$DA_HOME" h true
  _git_devdoc
  head0="$(_head)"
  f="$(_answered)"; rel="${f#"$DEV/"}"
  _gate_eff add 2
  DEVAGENT_DEVDOC_INDEX_WAIT_MS=30000 DEVAGENT_GIT="$W" _eff p --close "$f"
  [ "$status" -eq 0 ] || { echo "rc=$status $output"; false; }
  [ "$(_header_field "$f" status)" = "closed" ]
  [ "$(git -C "$DEV" rev-list --count "$head0..HEAD")" -eq 1 ]
  [ "$(git -C "$DEV" show --name-only --format= HEAD)" = "$rel" ]
  git -C "$DEV" log -1 --format=%B | grep -q '^Signed-off-by: Test <t@example.com>'
}

@test "#1056 close with a lock held past the bound reopens the review" {
  _home "$DA_HOME" h true
  _git_devdoc
  head0="$(_head)"
  f="$(_answered)"; rel="${f#"$DEV/"}"
  _gate_eff any 999
  DEVAGENT_DEVDOC_INDEX_WAIT_MS=50 DEVAGENT_GIT="$W" _eff p --close "$f"
  [ "$status" -eq 1 ] || { echo "rc=$status $output"; false; }
  [[ "$output" == *"git add failed; nothing committed, review reopened"* ]]
  [[ "$output" == *".git/index.lock after 50 ms; do not remove it while a git process is running"* ]]
  [ "$(grep -c '^add'$'\t' "$TMPROOT/gate/git.log")" -ge 2 ]
  [ "$(_header_field "$f" status)" = "open" ]
  [ "$(_head)" = "$head0" ]
  rm -f "$DEV/.git/index.lock"
  git -C "$DEV" diff --cached --quiet -- "$rel"
}

@test "#1056 close reopens the review when a merge starts after its guard" {
  _home "$DA_HOME" h true
  _git_devdoc
  head0="$(_head)"
  f="$(_answered)"; rel="${f#"$DEV/"}"
  _git_stub_on status "git -C '$DEV' rev-parse HEAD > '$DEV/.git/MERGE_HEAD'"
  DEVAGENT_GIT="$TMPROOT/git-stub" _eff p --close "$f"
  [ "$status" -eq 1 ] || { echo "rc=$status $output"; false; }
  [[ "$output" == *"devDoc is mid-merge; nothing committed, review reopened"* ]]
  [ "$(_header_field "$f" status)" = "open" ]
  [ "$(_head)" = "$head0" ]
  git -C "$DEV" diff --cached --quiet -- "$rel"
}

@test "#1056 TERM while waiting for index.lock reopens the review" {
  _home "$DA_HOME" h true
  _git_devdoc
  head0="$(_head)"
  f="$(_answered)"
  mkdir "$TMPROOT/tmp"
  # one temp file is there while git runs (its stderr); none may be left
  _git_stub_on add "ls '$TMPROOT/tmp' | wc -l > '$TMPROOT/seen'; kill -TERM \$PPID; echo \"fatal: Unable to create '/r/.git/index.lock': File exists.\" >&2; exit 128"
  DEVAGENT_DEVDOC_INDEX_WAIT_MS=30000 TMPDIR="$TMPROOT/tmp" DEVAGENT_GIT="$TMPROOT/git-stub" _eff p --close "$f"
  [ "$status" -eq 143 ] || { echo "rc=$status $output"; false; }
  [ "$(cat "$TMPROOT/seen")" -eq 1 ]
  [ "$(_header_field "$f" status)" = "open" ]
  [ "$(_head)" = "$head0" ]
  [ ! -e "$(git -C "$DEV" rev-parse --absolute-git-dir)/devagent-devdoc.lock" ]
  [ -z "$(ls -A "$TMPROOT/tmp")" ]
}

@test "#1056 close of a review HEAD already holds says already committed" {
  _home "$DA_HOME" h true
  _git_devdoc
  f="$(_answered)"; rel="${f#"$DEV/"}"
  python3 "$LIB" close --devdoc "$DEV" --file "$f" >/dev/null
  git -C "$DEV" add -- "$rel" && git -C "$DEV" commit -q -m closed
  python3 "$LIB" reopen --devdoc "$DEV" --file "$f"
  head0="$(_head)"
  _eff p --close "$f"
  [ "$status" -eq 0 ] || { echo "rc=$status $output"; false; }
  [[ "$output" == *"already committed: $rel"* ]]
  [ "$(_header_field "$f" status)" = "closed" ]
  [ "$(_head)" = "$head0" ]
}
