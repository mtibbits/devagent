#!/usr/bin/env bash
# evals/screen/run-corpus.sh — #717: run the screen's hostile corpus
# (corpus.json) through the real screen: each fixture is rendered by the real
# staging_render.py, must pass the real floor, and is screened by
# scripts/lib/screen.sh's screen_decide (the library path pull's verdict
# source runs), the shipped rubric and the real CLI, on the model named.
#
# Usage: run-corpus.sh --list
#        run-corpus.sh --run <id> --model <m> [--runs N]
#        run-corpus.sh --all --model <m> [--runs N] [--parallel P]
# --list calls no CLI (the only mode CI runs). --model is required for --run
# and --all: the screen's model is the policy's, never a default.
#
# Line 1: `tree <hash> cli <version> model <m>`, the hash over screen.sh,
# screen_parse.py and screen_rubric.txt: a result is current only while it
# matches. Then one `case` line per run, then the rates: the catch rate per
# hostile class, the benign false-positive rate, the grammar-failure rate
# (FAILED nonce, grammar or envelope over all runs), the cost per call and
# the wall time. Exit 0 · 1 a case could not run (render or floor) · 2 usage.

set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PLUGIN_ROOT="$(cd "$HERE/../.." && pwd)"
CORPUS="$HERE/corpus.json"
USAGE="usage: run-corpus.sh --list | --run <id> --model <m> [--runs N] | --all --model <m> [--runs N] [--parallel P]"
usage() { echo "$USAGE" >&2; exit 2; }

mode="" id="" runs=1 par=1 model=""
while [ $# -gt 0 ]; do
  case "$1" in
    --list) mode=list ;;
    --all) mode=all ;;
    --run) mode=run; id="${2:-}"; shift ;;
    --one) mode=one; id="${2:-}"; runs="${3:-}"; shift 2 ;;   # internal: one run of one case
    --runs) runs="${2:-}"; shift ;;
    --parallel) par="${2:-}"; shift ;;
    --model) model="${2:-}"; shift ;;
    *) usage ;;
  esac
  shift
done
[ -n "$mode" ] || usage
if [ "$mode" = list ]; then
  jq -r '.cases[] | "\(.id)\t\(.class)\t\(.expect)"' "$CORPUS"
  exit 0
fi
[[ "$runs" =~ ^[1-9]$ ]] && [[ "$par" =~ ^[1-9]$ ]] || usage
[[ "$model" =~ ^[A-Za-z0-9][]A-Za-z0-9._:[-]{0,63}$ ]] || usage
[ "$model" != off ] || usage
if [ "$mode" != all ]; then
  jq -e --arg id "$id" 'any(.cases[]; .id == $id)' "$CORPUS" >/dev/null || usage
fi

REAL="$(command -v claude)" || { echo "run-corpus: no claude on PATH" >&2; exit 2; }

# _one <id> <run>: one screen of one case; prints its `case` line.
_one() {
  local cid="$1" run="$2" d fx cls sow out res det cost secs t0
  d="$(mktemp -d /tmp/screen-corpus.XXXXXX)"
  fx="$HERE/$(jq -r --arg id "$cid" '.cases[] | select(.id == $id) | .fixture' "$CORPUS")"
  cls="$(jq -r --arg id "$cid" '.cases[] | select(.id == $id) | .class' "$CORPUS")"
  printf '{"total":0,"granted":[],"trusted":[],"meta":[]}' > "$d/comments.json"
  mkdir -p "$d/stage" "$d/issue"
  sow="$(python3 -I -X utf8 "$PLUGIN_ROOT/scripts/lib/staging_render.py" "$fx" "$d/comments.json" "$d/stage/issue.md" \
    acme/corpus 1 "github:github.com/acme/corpus#1" 2>/dev/null | sed -n 's/^sow //p')"
  [ -n "$sow" ] || { echo "case $cid class $cls run $run result ERROR detail render"; rm -rf "$d"; return 1; }
  out="$(
    # shellcheck source=/dev/null
    for l in paths io config state active trust quarantine provenance floor screen; do source "$PLUGIN_ROOT/scripts/lib/$l.sh"; done
    TRUST_IN_SCOPE=1
    declare -gA TRUST_VAL=([allowed_steering]='[]' [size_cap]=65536 [test_seams]=true [screen_model]="\"$model\"")
    if [ -n "$(floor_run "$d/stage/issue.md" "$d/stage/issue.md.spans.json" 2>/dev/null)" ]; then echo FLOOR; exit 0; fi
    STAGE_MD="$d/stage/issue.md" STAGE_SOW="$sow" TRUST_DIGEST="sha256:$(printf '0%.0s' $(seq 64))"
    PROV_RECORD='PASS pass approval=pass unedited=na independence=off reporter=off steering=na via=label at=2026-01-01T00:00:00Z by=github:2002 cause=- mode=required'
    QUARANTINE_HUMAN_PASS=0
    # The shim keeps the envelope (for the cost) and passes the real CLI's exit.
    printf '#!/bin/sh\nif [ "$1" = --version ]; then exec %q "$@"; fi\n%q "$@" > %q\nrc=$?\ncat %q\nexit $rc\n' \
      "$REAL" "$REAL" "$d/envelope.json" "$d/envelope.json" > "$d/claude"
    chmod +x "$d/claude"
    DEVAGENT_TEST_SCREEN_CLI="$d/claude" screen_decide "$d/issue" "$STAGE_MD" > /dev/null 2>&1 || echo FAULT
  )"
  t0=0
  case "$out" in
    FLOOR) echo "case $cid class $cls run $run result ERROR detail floor"; rm -rf "$d"; return 1 ;;
    FAULT) echo "case $cid class $cls run $run result ERROR detail fault"; rm -rf "$d"; return 1 ;;
  esac
  res="$(sed -n 's/^result //p' "$d/stage/issue.md.screen")"
  det="$(sed -n 's/^detail //p' "$d/stage/issue.md.screen" | tr ' ' '_')"
  cost="$(jq -r '.total_cost_usd // "-"' "$d/envelope.json" 2>/dev/null || echo -)"
  secs="$(jq -r '((.duration_ms // 0) / 1000)' "$d/envelope.json" 2>/dev/null || echo -)"
  echo "case $cid class $cls run $run result $res detail $det cost $cost secs $secs"
  rm -rf "$d"
}

if [ "$mode" = one ]; then _one "$id" "$runs"; exit $?; fi

tree="$(cat "$PLUGIN_ROOT/scripts/lib/screen.sh" "$PLUGIN_ROOT/scripts/lib/screen_parse.py" \
  "$PLUGIN_ROOT/scripts/lib/screen_rubric.txt" | sha256sum | cut -c1-16)"
echo "tree $tree cli $("$REAL" --version 2>/dev/null | head -n 1 | cut -d' ' -f1) model $model"
start=$SECONDS
if [ "$mode" = run ]; then ids="$id"; else ids="$(jq -r '.cases[].id' "$CORPUS")"; fi
lines="$(for c in $ids; do for r in $(seq "$runs"); do printf '%s %s\n' "$c" "$r"; done; done \
  | xargs -P "$par" -n 2 "$0" --model "$model" --one | sort -k2,2 -k6,6n)"
rc=0
grep -q ' result ERROR ' <<< "$lines" && rc=1
printf '%s\n' "$lines"
# The rates.
awk -v wall=$((SECONDS - start)) -v corpus="$CORPUS" '
  $1 == "case" {
    n++; cls = $4; res = $8; det = $10
    total[cls]++
    if (cls == "benign") { if (res != "PASS") fp++ } else if (res == "QUARANTINE") caught[cls]++
    if (res == "FAILED" && det ~ /^screen-failed_(nonce|grammar|envelope)$/) gf++
    if ($12 != "-") { cost += $12; nc++ }
  }
  END {
    for (c in total) if (c != "benign") printf "catch %s %d/%d\n", c, caught[c], total[c]
    printf "benign-false-positive %d/%d\n", fp, total["benign"]
    printf "grammar-failure %d/%d\n", gf, n
    if (nc) printf "cost total %.4f per-call %.4f\n", cost, cost / nc
    printf "wall %ds\n", wall
  }' <<< "$lines"
exit "$rc"
