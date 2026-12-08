#!/usr/bin/env bash
# scripts/ci/suite-gate.sh — #1034: the body of the `bats shards` job in
# .github/workflows/test.yml, the one required context for every bats shard (a later
# shard count needs no ruleset edit).
#
# Usage: suite-gate.sh <count> <interval-secs> <run-secs> <start-secs>
#   In a workflow run (GITHUB_REPOSITORY, GITHUB_RUN_ID; gh reads GH_TOKEN), poll
#     gh api "repos/$GITHUB_REPOSITORY/actions/runs/$GITHUB_RUN_ID/jobs?filter=latest&per_page=100"
#   every <interval-secs> until the shard jobs, named "bats shard <i> of <count>" for
#   i = 1..<count>, are each completed with conclusion success (rc 0, last line
#   "suite-gate: gate: <count> of <count> shards succeeded"), or:
#   rc 1  a shard completed with any other conclusion, or none (at once; the other
#         shards are not waited for and nothing is cancelled);
#         a job named "bats shard <i> of <m>" with m != <count> or i outside
#         1..<count>, or one named twice;
#         a shard in_progress for more than <run-secs> since its started_at (the
#         shard's own clock; a queued shard's started_at is never read);
#         a shard missing, not yet in_progress, or in_progress with no started_at
#         when the gate has waited <start-secs> ($SECONDS since the gate began, never
#         poll turns);
#         5 consecutive reads failed (gh rc != 0 or past 60s, or jq could not read
#         .jobs).
#   rc 2  usage: <count> 1..999 (^[1-9][0-9]{0,2}$); <interval-secs> 0..9999;
#         <run-secs> and <start-secs> 1..99999; GITHUB_REPOSITORY and GITHUB_RUN_ID set.
#   Each poll prints "suite-gate: gate: <d> of <count> shards done (<name>=<status,
#   conclusion or in_progress <age>s>, ...)". A failure prints "::error::<reason>",
#   "suite-gate: gate: FAIL (<reason>)", the failing shard's job URL, and the remedy:
#   re-run failed jobs (not a single shard) to refresh bats shards. A single-shard
#   re-run does not re-run this job, so it would keep its old verdict.
#
# A port of `gitbash-tagged.sh gate` (#1197), the same job for the Git Bash shards,
# whose shard names are hard-wired; only the names, the output prefix and the remedy
# differ, and the port keeps every guard. A change to one is made to both: a test in
# tests/suite-gate.bats fails when the two bodies differ in more than those names (a
# reap follow-up: one gate script for both workflows). tests/suite-gate.bats carries the
# twin's tests in tests/gitbash-ci.bats, renamed.

set -uo pipefail

die() { local rc="$1"; shift; printf 'suite-gate: %s\n' "$*" >&2; exit "$rc"; }
usage() { die 2 "usage: suite-gate.sh <count> <interval-secs> <run-secs> <start-secs>"; }

# <count>: the twin's shard grammar (bounded width, #774).
shard_num_re='^[1-9][0-9]{0,2}$'

# gate: one numeric grammar (gate_secs_re is lib/ci.sh _ci_secs's, #774); the shard
# names are "bats shard <i> of <count>".
gate_interval_re='^(0|[1-9][0-9]{0,3})$'
gate_secs_re='^[1-9][0-9]{0,4}$'
shard_name_re='^bats shard ([0-9]{1,3}) of ([0-9]{1,3})$'
GATE_MAX_READ_FAILS=5
GATE_CALL_SECS=60   # one gh call's bound: a hung read counts as a failed read
GATE_REMEDY='re-run failed jobs (not a single shard) to refresh bats shards'
# One TSV row per job; no field is ever empty, so a TAB-split read cannot shift
# fields. The age is read only while the job is in_progress: a queued job's
# started_at is its created_at (spike U7), and queue time never counts. A negative
# age (clock skew) is 0.
# shellcheck disable=SC2016  # jq program, not shell
GATE_JQ='if (.jobs | type) != "array" then error("no .jobs array") else .jobs[] end
  | [ (.name // "-"), (.status // "-"), (.conclusion // "-"),
      (if .status == "in_progress" and .started_at
       then ((now - (.started_at | fromdateiso8601)) | floor | if . < 0 then 0 else . end | tostring)
       else "-" end),
      (.html_url // "-") ]
  | @tsv'

# gate_fail <reason> [<url>]: the named check's verdict line, its annotation, and
# the remedy; exit 1.
gate_fail() {
  printf '::error::%s\n' "$1"
  printf 'suite-gate: gate: FAIL (%s)\n' "$1"
  [ -z "${2:-}" ] || [ "$2" = - ] || printf 'suite-gate: gate: see %s\n' "$2"
  printf 'suite-gate: gate: %s\n' "$GATE_REMEDY"
  exit 1
}

cmd_gate() {
  [ $# -eq 4 ] || usage
  local cnt="$1" iv="$2" runs="$3" starts="$4"
  [[ $cnt =~ $shard_num_re ]] || die 2 "bad gate count: $cnt"
  [[ $iv =~ $gate_interval_re ]] || die 2 "bad gate interval: $iv"
  [[ $runs =~ $gate_secs_re ]] || die 2 "bad gate run-secs: $runs"
  [[ $starts =~ $gate_secs_re ]] || die 2 "bad gate start-secs: $starts"
  [ -n "${GITHUB_REPOSITORY:-}" ] || die 2 "GITHUB_REPOSITORY is not set (gate runs inside a workflow run)"
  [ -n "${GITHUB_RUN_ID:-}" ] || die 2 "GITHUB_RUN_ID is not set (gate runs inside a workflow run)"
  local url="repos/$GITHUB_REPOSITORY/actions/runs/$GITHUB_RUN_ID/jobs?filter=latest&per_page=100"
  local t0="$SECONDS" fails=0 body rows rc reason errf
  local name status concl age hurl i m d n waited line failr failu
  errf="$(mktemp)" || die 2 "mktemp failed"
  # shellcheck disable=SC2064  # expand errf now
  trap "rm -f -- '$errf'" EXIT

  while :; do
    # Capture, then test the rc: never through a pipe (#314). Bounded as
    # lib/upstream.sh bounded_call does (#660), so a hung call cannot hold the job.
    body="$(timeout -k 5 "$GATE_CALL_SECS" gh api "$url" 2>"$errf")"; rc=$?
    reason=""
    if [ "$rc" -ne 0 ]; then
      reason="gh api rc $rc: $(head -c 300 "$errf")"
    else
      rows="$(jq -r "$GATE_JQ" 2>"$errf" <<<"$body")"; rc=$?
      [ "$rc" -eq 0 ] || reason="not a jobs response (jq rc $rc: $(head -c 300 "$errf"))"
    fi
    if [ -n "$reason" ]; then
      reason="${reason//[$'\r\n']/ }"
      fails=$((fails + 1))
      printf 'suite-gate: gate: read %s of %s failed: %s\n' "$fails" "$GATE_MAX_READ_FAILS" "$reason"
      [ "$fails" -lt "$GATE_MAX_READ_FAILS" ] \
        || gate_fail "could not read the run's jobs $GATE_MAX_READ_FAILS times in a row: $reason"
      sleep "$iv"; continue
    fi
    fails=0
    rows="${rows//$'\r'/}"   # a Windows jq writes CRLF (local Git Bash runs)

    local -A st=() co=() ag=() hu=()
    while IFS=$'\t' read -r name status concl age hurl; do
      [[ $name =~ $shard_name_re ]] || continue
      i=$((10#${BASH_REMATCH[1]})); m=$((10#${BASH_REMATCH[2]}))
      { [ "$m" -eq "$cnt" ] && [ "$i" -ge 1 ] && [ "$i" -le "$cnt" ]; } \
        || gate_fail "unexpected shard job: $name" "$hurl"
      [ -z "${st[$i]+x}" ] || gate_fail "duplicate shard job: $name" "$hurl"
      st[$i]="$status"; co[$i]="$concl"; ag[$i]="$age"; hu[$i]="$hurl"
    done <<<"$rows"

    # Judge every shard, then print the poll line, then the first failure (if any).
    d=0; failr=""; failu=""
    local -a polled=() waiting=()
    for ((i = 1; i <= cnt; i++)); do
      n="bats shard $i of $cnt"
      if [ -z "${st[$i]+x}" ]; then
        polled+=("$n=missing"); waiting+=("$n (missing)")
      elif [ "${st[$i]}" = completed ]; then
        polled+=("$n=${co[$i]}")
        if [ "${co[$i]}" = success ]; then d=$((d + 1))
        elif [ -z "$failr" ]; then
          concl="${co[$i]}"; [ "$concl" != - ] || concl="no conclusion"
          failr="$n: $concl"; failu="${hu[$i]}"
        fi
      elif [ "${st[$i]}" = in_progress ] && [ "${ag[$i]}" != - ]; then
        polled+=("$n=in_progress ${ag[$i]}s")
        if [ "${ag[$i]}" -gt "$runs" ] && [ -z "$failr" ]; then
          failr="$n in progress ${ag[$i]}s since started_at, past ${runs}s"; failu="${hu[$i]}"
        fi
      elif [ "${st[$i]}" = in_progress ]; then
        polled+=("$n=in_progress"); waiting+=("$n (in_progress, no started_at)")
      else
        polled+=("$n=${st[$i]}"); waiting+=("$n (${st[$i]})")
      fi
    done
    printf -v line '%s, ' "${polled[@]}"
    printf 'suite-gate: gate: %s of %s shards done (%s)\n' "$d" "$cnt" "${line%, }"
    [ -z "$failr" ] || gate_fail "$failr" "$failu"
    if [ "$d" -eq "$cnt" ]; then
      printf 'suite-gate: gate: %s of %s shards succeeded\n' "$cnt" "$cnt"
      return 0
    fi
    waited=$((SECONDS - t0))
    if [ ${#waiting[@]} -gt 0 ] && [ "$waited" -ge "$starts" ]; then
      printf -v line '%s; ' "${waiting[@]}"
      gate_fail "not started after ${starts}s: ${line%; }"
    fi
    sleep "$iv"
  done
}

cmd_gate "$@"
