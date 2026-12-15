#!/usr/bin/env bats
# #1169: scripts/efficiency.sh <project> --due <Issue-N> — cleanup's review nudge. It records the
# close in this host's [efficiency_closed_here] list of the project's state file, then prints one
# "efficiency review due for <q>: ..." line per project whose uncovered, still-closed entries reach
# efficiency_review_every (default 10) or include one closed 21 or more days ago.

bats_require_minimum_version 1.5.0   # run --separate-stderr wherever stdout or stderr is pinned

. "$(dirname "$BATS_TEST_FILENAME")/lib/hermetic-env.bash"
load 'lib/bats-helpers'
load 'helpers/common'
. "$(dirname "$BATS_TEST_FILENAME")/lib/trust-fixture.bash"

REPO="$(cd "$(dirname "$BATS_TEST_FILENAME")/.." && pwd)"
TOML_PY="$REPO/scripts/lib/_toml.py"

setup() {
  TMPROOT="$(mktemp -d)"
  export HOME="$TMPROOT/home"
  export DA_HOME="$HOME/.claude/devagent"
  CFG="$DA_HOME/config.toml"
  _home
  _state p
  _state a
  _state b
}

teardown() {
  # the concurrency test's lock holder and blocked writers, if an assertion stopped it before the release
  if [ -f "$TMPROOT/pids" ]; then
    touch "$TMPROOT/release"
    # shellcheck disable=SC2046  # one pid per word
    kill $(cat "$TMPROOT/pids") 2>/dev/null || true
  fi
  rm -rf "$TMPROOT"
}

# _home: projects p, a, b and c, each over $TMPROOT/devdoc-<name> (created except for c), host h
_home() {
  mkdir -p "$DA_HOME/state" "$TMPROOT/src"
  local n
  : > "$CFG"
  for n in p a b c; do
    [ "$n" = c ] || mkdir -p "$TMPROOT/devdoc-$n"
    cat >> "$CFG" <<EOF
[project.$n]
source_dir = "$TMPROOT/src"
devdoc_dir = "$TMPROOT/devdoc-$n"

[project.$n.issue_source]
backend = "github"
repo    = "acme/$n"

EOF
  done
  printf '[archive]\nhost_id = "h"\n' >> "$CFG"
}

# Git Bash on NTFS has no flock (as tests/disk-issue.bats skips it).
skip_on_git_bash() {
  case "$(uname -s)" in
    MINGW*|MSYS*|CYGWIN*) skip "$1 (Git Bash: no flock)" ;;
  esac
}

_state() { printf 'active_issue = ""\n' > "$DA_HOME/state/$1.toml"; }
_sfile() { printf '%s\n' "$DA_HOME/state/$1.toml"; }
_every() { devagent_config_set_int "$CFG" "project.$1.efficiency_review_every" "$2"; }

# _logline <n> <Issue-N> <step> <days ago>: append one ## Log line to the issue's checklist
_logline() {
  printf -- '- %s  %s: x\n' "$(date -u -d "$4 days ago" '+%Y-%m-%d %H:%M')" "$3" \
    >> "$TMPROOT/devdoc-$1/$2/checklist.md"
}

# _closed <n> <Issue-N> <days ago>: an issue dir that cleanup closed that many days ago
_closed() {
  mkdir -p "$TMPROOT/devdoc-$1/$2"
  printf '# %s\n\n## Log\n' "$2" > "$TMPROOT/devdoc-$1/$2/checklist.md"
  _logline "$1" "$2" cleanup "$3"
}

# _reopened <n> <Issue-N>: a cleanup_open after the issue's close
_reopened() { _logline "$1" "$2" cleanup_open 0; }

# _review <n> <host> <file> <status> <issues>: a review file (header and a stub body)
_review() {
  local f="$TMPROOT/devdoc-$1/EfficiencyReviews/$2/$3"
  mkdir -p "${f%/*}"
  printf -- '---\nhost: %s\nwritten: 2026-11-01T10:00:00+00:00\nissues: %s\nprevious: (none)\nstatus: %s\n---\n\n# stub\n' \
    "$2" "$5" "$4" > "$f"
}

# _list <n>: the project's listed ids, space-separated (empty when the table is absent)
_list() {
  local keys
  keys="$(python3 "$TOML_PY" list-keys "$(_sfile "$1")" efficiency_closed_here || true)"
  echo $keys
}

# _seed <n> <Issue-N>: put an id on the project's list without a --due run
_seed() { python3 "$TOML_PY" set-bool "$(_sfile "$1")" "efficiency_closed_here.$2" true; }

_due() { run --separate-stderr bash "$REPO/scripts/efficiency.sh" "$1" --due "$2"; }

# _line <q> <n> <days> [tail]: the exact due line
_line() {
  printf 'efficiency review due for %s: %s issue(s) closed on this host are not yet reviewed, the oldest %s day(s) ago; run /devagent:efficiency %s%s' \
    "$1" "$2" "$3" "$1" "${4:-}"
}

# _close_due <n> <Issue-N> <days>: close an issue and run --due for it
_close_due() { _closed "$1" "$2" "$3"; _due "$1" "$2"; }

# ---- Count ----------------------------------------------------------------------

@test "due: below the setting and under 21 days prints nothing on stdout or stderr, and records" {
  _every p 3
  _close_due p Issue-1 0
  [ "$status" -eq 0 ] && [ "$output" = "" ] && [ "$stderr" = "" ]
  _close_due p Issue-2 0
  [ "$status" -eq 0 ] && [ "$output" = "" ] && [ "$stderr" = "" ]
  [ "$(_list p)" = "Issue-1 Issue-2" ]
  [ ! -e "$(_sfile c)" ]                           # c: no state file and no devdoc, no warning
}

@test "due: reaching the setting prints one line naming the closing issue's project, with no --last" {
  _every p 3
  _close_due p Issue-1 0
  _close_due p Issue-2 0
  _close_due p Issue-3 0
  [ "$status" -eq 0 ] && [ "$stderr" = "" ]
  [ "$output" = "$(_line p 3 0)" ]
}

@test "due: a fourth close prints the line again with 4" {
  _every p 3
  local i
  for i in 1 2 3 4; do _close_due p "Issue-$i" 0; done
  [ "$status" -eq 0 ]
  [ "$output" = "$(_line p 4 0)" ]
}

@test "due: an issue a closed review covers is not counted" {
  _every p 3
  _review p h-2 2026-12-01.md closed Issue-1
  local i
  for i in 1 2 3; do _close_due p "Issue-$i" 0; done
  [ "$status" -eq 0 ] && [ "$output" = "" ]
  _close_due p Issue-4 0
  [ "$output" = "$(_line p 3 0)" ]
}

@test "due: an issue whose last cleanup is followed by cleanup_open is not counted, and is pruned at the next close" {
  _every p 5
  _close_due p Issue-1 0
  [ "$(_list p)" = "Issue-1" ]
  _reopened p Issue-1
  _every p 1
  _close_due p Issue-2 0
  [ "$status" -eq 0 ]
  [ "$output" = "$(_line p 1 0)" ]
  [ "$(_list p)" = "Issue-2" ]
}

@test "due: an issue closed only on another host is not counted" {
  _every p 1
  _closed p Issue-7 0                              # closed, never recorded on this host
  _close_due p Issue-1 0
  [ "$output" = "$(_line p 1 0)" ]
  [ "$(_list p)" = "Issue-1" ]
}

@test "due: a re-closed issue counts once and ages from its newer close" {
  _every p 1
  _closed p Issue-1 25
  _logline p Issue-1 cleanup_open 24
  _logline p Issue-1 cleanup 2
  _due p Issue-1
  [ "$status" -eq 0 ]
  [ "$output" = "$(_line p 1 2)" ]
}

# ---- Uncapped -------------------------------------------------------------------

@test "due: uncapped, 15 waiting with every 12 names 15 and ends --last 15" {
  _every p 12
  local i
  for i in $(seq 1 15); do _close_due p "Issue-$i" 0; done
  [ "$status" -eq 0 ]
  [ "$output" = "$(_line p 15 0 ' --last 15')" ]
  # the printed command passes efficiency.sh's own parser (register L140)
  local tail="${output##*run /devagent:efficiency }"
  local stub="$TMPROOT/stub-cost-report"
  printf '%s\n' '#!/usr/bin/env bash' 'echo "cost-report: no calls attributed to project p" >&2' 'exit 1' > "$stub"
  chmod +x "$stub"
  # shellcheck disable=SC2086  # the printed tail, split as a shell splits it
  DEVAGENT_COST_REPORT="$stub" run --separate-stderr bash "$REPO/scripts/efficiency.sh" $tail
  [ "$status" -eq 0 ]
  [[ "$output" == *"no review written"* ]]
}

# ---- Age ------------------------------------------------------------------------

@test "due: age, two waiting with the older 22 days ago prints with every 3 and names 22 days" {
  _every p 3
  _close_due p Issue-1 22
  _close_due p Issue-2 0
  [ "$status" -eq 0 ]
  [ "$output" = "$(_line p 2 22)" ]
}

@test "due: an entry 31 days old is not counted and is pruned at its project's next close" {
  _every p 1
  _close_due p Issue-1 31
  [ "$status" -eq 0 ] && [ "$output" = "" ]
  [ "$(_list p)" = "Issue-1" ]                     # the closing issue itself is never unset
  _close_due p Issue-2 0
  [ "$output" = "$(_line p 1 0)" ]
  [ "$(_list p)" = "Issue-2" ]
}

@test "due: one entry one day old with every 1 reads \"1 issue(s)\" and \"1 day(s)\"" {
  _every p 1
  _close_due p Issue-1 1
  [ "$status" -eq 0 ] && [ "$stderr" = "" ]
  [ "$output" = "efficiency review due for p: 1 issue(s) closed on this host are not yet reviewed, the oldest 1 day(s) ago; run /devagent:efficiency p" ]
}

# ---- Quiet project and trust scope ------------------------------------------------

@test "due: quiet project, no policy: a close of b prints a's line and leaves a's state file byte-identical" {
  _closed a Issue-1 22
  _seed a Issue-1
  cp "$(_sfile a)" "$TMPROOT/a.before"
  _close_due b Issue-5 0
  [ "$status" -eq 0 ] && [ "$stderr" = "" ]
  [ "$output" = "$(_line a 1 22)" ]
  cmp "$(_sfile a)" "$TMPROOT/a.before"
  [ "$(_list b)" = "Issue-5" ]
}

@test "due: under a trust policy scoping another repo, a close of b prints b's line and not a's" {
  trust_fixture_home
  trust_fixture_policy "$HOME/.config/devagent/trust"
  _closed a Issue-1 22
  _seed a Issue-1
  _closed b Issue-2 22
  _seed b Issue-2
  _close_due b Issue-5 0
  [ "$status" -eq 0 ]
  [ "$output" = "$(_line b 2 22)" ]
}

# ---- Off --------------------------------------------------------------------------

@test "due: every 0 prints nothing but records; set to 3, the next close prints" {
  _every p 0
  local i
  for i in 1 2 3; do
    _close_due p "Issue-$i" 0
    [ "$status" -eq 0 ] && [ "$output" = "" ] && [ "$stderr" = "" ]
  done
  [ "$(_list p)" = "Issue-1 Issue-2 Issue-3" ]
  _every p 3
  _close_due p Issue-4 0
  [ "$output" = "$(_line p 4 0)" ]
}

# ---- Bad input --------------------------------------------------------------------

@test "due: --due Issue-1.x exits 2 naming the id rule and records nothing" {
  cp "$(_sfile p)" "$TMPROOT/p.before"
  _due p Issue-1.x
  [ "$status" -eq 2 ]
  [[ "$stderr" == *"--due needs an issue id of letters, digits, _ and -: 'Issue-1.x'"* ]]
  cmp "$(_sfile p)" "$TMPROOT/p.before"
}

@test "due: an id that is not Issue-N is neither recorded nor counted, silently" {
  _every p 1
  _closed p Foo-1 0
  _due p Foo-1
  [ "$status" -eq 0 ] && [ "$output" = "" ] && [ "$stderr" = "" ]
  [ "$(_list p)" = "" ]
}

@test "due: usage, --due with --last or --close, or without a value, exits 2" {
  run --separate-stderr bash "$REPO/scripts/efficiency.sh" p --due Issue-1 --last 3
  [ "$status" -eq 2 ]
  [[ "$stderr" == *"--due does not go with --last or --close"* ]]
  run --separate-stderr bash "$REPO/scripts/efficiency.sh" p --close f --due Issue-1
  [ "$status" -eq 2 ]
  [[ "$stderr" == *"--due does not go with --last or --close"* ]]
  run --separate-stderr bash "$REPO/scripts/efficiency.sh" p --due
  [ "$status" -eq 2 ]
  [[ "$stderr" == *"--due needs an issue id"* ]]
  [ "$(_list p)" = "" ]
}

@test "due: every \"x\" and every true warn naming the project, record the close and exit 0" {
  devagent_config_set "$CFG" project.p.efficiency_review_every x
  _close_due p Issue-1 0
  [ "$status" -eq 0 ] && [ "$output" = "" ]
  [[ "$stderr" == *'efficiency: --due: p not counted: efficiency_review_every must be a whole number'*'not "x"'* ]]
  devagent_config_set_bool "$CFG" project.p.efficiency_review_every true
  _close_due p Issue-2 0
  [ "$status" -eq 0 ]
  [[ "$stderr" == *'efficiency: --due: p not counted: efficiency_review_every must be a whole number'*'not true'* ]]
  [ "$(_list p)" = "Issue-1 Issue-2" ]
}

@test "due: every \"3\" acts as 3" {
  devagent_config_set "$CFG" project.p.efficiency_review_every 3
  _close_due p Issue-1 0
  _close_due p Issue-2 0
  [ "$status" -eq 0 ] && [ "$output" = "" ] && [ "$stderr" = "" ]
  _close_due p Issue-3 0
  [ "$output" = "$(_line p 3 0)" ]
}

@test "due: an unparseable state file of a is named in a warning; b's line still prints; exit 0" {
  printf 'active_issue = \n' > "$(_sfile a)"
  _every b 1
  _close_due b Issue-1 0
  [ "$status" -eq 0 ]
  [[ "$stderr" == *"efficiency: --due: a not counted: "* ]]
  [ "$output" = "$(_line b 1 0)" ]
}

@test "due: a project holding entries whose devdoc folder is missing is skipped with a warning naming it" {
  _state c
  _seed c Issue-1
  _every p 1
  _close_due p Issue-1 0
  [ "$status" -eq 0 ]
  [[ "$stderr" == *"efficiency: --due: c not counted: devdoc_dir $TMPROOT/devdoc-c is not a directory"* ]]
  [ "$output" = "$(_line p 1 0)" ]
}

# ---- Comments ---------------------------------------------------------------------

@test "due: a commented state file is not rewritten and the refusal is warned" {
  printf '# note\nactive_issue = ""\n' > "$(_sfile p)"
  cp "$(_sfile p)" "$TMPROOT/p.before"
  _close_due p Issue-1 0
  [ "$status" -eq 1 ]
  cmp "$(_sfile p)" "$TMPROOT/p.before"
  [[ "$stderr" == *"_toml: refusing to mutate comment-bearing file"* ]]
  [[ "$stderr" == *"not recorded for p"* ]]
}

# ---- Concurrency ------------------------------------------------------------------

@test "due: with the state lock held, two --due calls and a state_set wait; on release all three land" {
  skip_on_git_bash "flock"
  local f; f="$(_sfile p)"
  _closed p Issue-1 0
  _closed p Issue-2 0
  cp "$f" "$TMPROOT/p.before"
  python3 -c '
import fcntl, os, sys, time
fh = open(sys.argv[1], "a"); fcntl.flock(fh.fileno(), fcntl.LOCK_EX)
open(sys.argv[2], "w").close()
while not os.path.exists(sys.argv[3]):
    time.sleep(0.05)' "$f.lock" "$TMPROOT/holding" "$TMPROOT/release" 3>&- &
  local holder=$! n=0
  echo "$holder" > "$TMPROOT/pids"
  until [ -e "$TMPROOT/holding" ]; do
    n=$((n + 1)); [ "$n" -lt 200 ] || false
    sleep 0.05
  done
  bash "$REPO/scripts/efficiency.sh" p --due Issue-1 > "$TMPROOT/d1.out" 2>&1 3>&- &
  local d1=$!
  bash "$REPO/scripts/efficiency.sh" p --due Issue-2 > "$TMPROOT/d2.out" 2>&1 3>&- &
  local d2=$!
  bash -c '. "$1/scripts/lib/paths.sh"; . "$1/scripts/lib/io.sh"; . "$1/scripts/lib/state.sh"; state_set p other_key v2' \
    _ "$REPO" > "$TMPROOT/s.out" 2>&1 3>&- &
  local s=$!
  echo "$d1 $d2 $s" >> "$TMPROOT/pids"
  sleep 2
  cmp "$f" "$TMPROOT/p.before"
  kill -0 "$d1"
  kill -0 "$d2"
  touch "$TMPROOT/release"
  rm -f "$TMPROOT/pids"                            # released: nothing is left blocked for teardown to stop
  wait "$holder"
  local rc
  rc=0; wait "$d1" || rc=$?; [ "$rc" -eq 0 ] || { cat "$TMPROOT/d1.out"; false; }
  rc=0; wait "$d2" || rc=$?; [ "$rc" -eq 0 ] || { cat "$TMPROOT/d2.out"; false; }
  rc=0; wait "$s" || rc=$?; [ "$rc" -eq 0 ] || { cat "$TMPROOT/s.out"; false; }
  [ "$(python3 "$TOML_PY" list-keys "$f" efficiency_closed_here | sort | tr '\n' ' ')" = "Issue-1 Issue-2 " ]
  [ "$(python3 "$TOML_PY" get "$f" other_key)" = "v2" ]
}
