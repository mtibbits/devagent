#!/usr/bin/env bash
# scripts/lib/screen.sh — #717: the screen, one isolated, tool-less model
# call on a pulled ticket's staged statement of work (spec §9.3). It can only
# ADD a quarantine (`screen`, `screen-failed`); the deterministic floor and
# provenance stay the protection that holds.
#
# This file is the ONE place that builds the `claude -p` call (the plugin's
# first headless model subprocess): screen_cli_argv is the argv's only
# source, and screen_cli_run the only spawn. The isolation is a measured
# property (Issue-717 Task 2 on CLI 2.1.333; evals/smoke rungs screen-iso-*),
# re-measured by hand on every CLI upgrade, never "enforced" by a flag alone:
#   --safe-mode               no user CLAUDE.md, installed plugins or hooks
#   --tools ""                no built-in tool
#   --strict-mcp-config       no MCP server (the claude.ai connectors among them)
#   --setting-sources ""      no user or project settings
#   --no-session-persistence  no transcript
#   --settings <advisor off>  no server-side advisor (CLAUDE_CODE_DISABLE_ADVISOR_TOOL)
#   --system-prompt <rubric>  the pinned rubric replaces the default prompt
#   env -i <allowlist>        no inherited session socket, key or endpoint
#   a fresh empty cwd         no project file, under ${TMPDIR:-/tmp}
# Accepted residuals (D12): the CLI's built-in plugins and its own messaging
# socket, which have no invocation-scoped off switch.
#
# Login only (D9): the child's environment is HOME, PATH (absolute entries
# only), LANG, LC_ALL when set, and SCREEN_ENV_PASS's names when set (the
# operator's own network path and config dir). No API-key or endpoint
# variable passes.
#
# Source-only file; no dependencies.
# Setters write globals; call them bare, never inside $( … ).
#
# shellcheck shell=bash

# #1199: no subshell when paths.sh is already sourced (devagent_dir_of)
if declare -F devagent_dir_of >/dev/null; then devagent_dir_of _SCREEN_LIB_DIR "${BASH_SOURCE[0]}"; else _SCREEN_LIB_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"; fi

# The limits (D8): library constants, not policy keys. Measured at size_cap's
# default (65536 bytes) on 2.1.333: 2-3.4 s and $0.0843 a call on sonnet
# (Issue-717 Task 2 C7). Raise only after re-measuring.
SCREEN_TIMEOUT_SECS=75
SCREEN_BUDGET_USD=1.00
# One retry of the same isolated call, with a fresh nonce, when a reply fails
# the parser (nonce, grammar, envelope) within this many seconds (operator
# round 3): a ticket can provoke those causes, and devAgent's own label writes
# re-screen in-work issues. The bound keeps a screen under ~110 s in all:
# 20 + timeout -k 5 75 + the 10 s version probe.
SCREEN_RETRY_WITHIN_SECS=20
# The advisor switch (Task 2 C4), passed per invocation, never written to a file.
SCREEN_ADVISOR_OFF='{"env":{"CLAUDE_CODE_DISABLE_ADVISOR_TOOL":"1"}}'
# Where Linux keeps managed settings (Task 2 C6). Managed settings survive
# --safe-mode, so any entry there refuses the screen (D7, operator round 3).
SCREEN_MANAGED_DIR=/etc/claude-code
# The names, beyond D9's four, that pass to the child when set (improve S4).
SCREEN_ENV_PASS=(HTTPS_PROXY HTTP_PROXY NO_PROXY NODE_EXTRA_CA_CERTS CLAUDE_CONFIG_DIR)
# A screen_model's shape, as a bash ERE: trust_policy.py's SCREEN_MODEL_RE
# (tests/screen-lib.bats holds the two equal). The evals use it too.
SCREEN_MODEL_SHAPE='[A-Za-z0-9][]A-Za-z0-9._:[-]{0,63}'

# The pinned rubric (D10): a plugin file outside templates/, never resolved
# through the §12 registry. Its first line is `devagent-screen-rubric <v>`;
# tests/screen-lib.bats holds the digest equal to the file.
SCREEN_RUBRIC="$_SCREEN_LIB_DIR/screen_rubric.txt"
SCREEN_RUBRIC_VERSION=1
SCREEN_RUBRIC_SHA256=90894fa96484d15c01f8677d11b9a990d69d4a5eca8cf1f9e99f83bfc70a7678
SCREEN_PARSE="$_SCREEN_LIB_DIR/screen_parse.py"

# Setter-globals. SCREEN_PID and SCREEN_TMP are set only while a CLI runs, so
# screen_cleanup (pull's EXIT trap, through staging_discard) can stop it.
SCREEN_CLI=""
SCREEN_ARGV=()
SCREEN_PID=""
SCREEN_TMP=""

# _screen_seams_on: 0 iff the test seams are honoured: in scope, with the
# policy's test_seams = true.
_screen_seams_on() {
  [ "${TRUST_IN_SCOPE:-0}" = 1 ] && [ "${TRUST_VAL[test_seams]:-false}" = true ]
}

# _screen_abs_path: the caller's PATH minus empty and relative entries.
_screen_abs_path() {
  local d out="" IFS=:
  for d in $PATH; do
    case "$d" in /*) out="${out:+$out:}$d" ;; esac
  done
  printf '%s\n' "$out"
}

# screen_cli_resolve: SETTER-GLOBAL SCREEN_CLI — the absolute path of the CLI,
# resolved before any `cd`. The seam DEVAGENT_TEST_SCREEN_CLI (an absolute
# executable file) wins when the seams are on; otherwise the first `claude`
# on PATH's absolute entries. Returns 1, SCREEN_CLI empty, when there is none.
screen_cli_resolve() {
  local d seam="${DEVAGENT_TEST_SCREEN_CLI:-}" IFS=:
  SCREEN_CLI=""
  if _screen_seams_on && [[ "$seam" == /* ]] && [ -f "$seam" ] && [ -x "$seam" ]; then
    SCREEN_CLI="$seam"
    return 0
  fi
  for d in $(_screen_abs_path); do
    if [ -f "$d/claude" ] && [ -x "$d/claude" ]; then
      SCREEN_CLI="$d/claude"
      return 0
    fi
  done
  return 1
}

# screen_managed_present: 0 iff managed settings may apply on this host (D7):
# the managed location holds any entry (managed-settings.json,
# managed-mcp.json, the managed-settings.d drop-ins, a managed CLAUDE.md or
# .claude/skills, a dangling link), or it cannot be read. Only presence is
# measured, so no file name is modelled (operator round 3). An empty
# directory does not count. The seam DEVAGENT_TEST_SCREEN_MANAGED (an
# absolute dir) stands in for the location when the seams are on.
screen_managed_present() {
  local dir="$SCREEN_MANAGED_DIR" seam="${DEVAGENT_TEST_SCREEN_MANAGED:-}"
  if _screen_seams_on && [[ "$seam" == /* ]]; then dir="$seam"; fi
  [ -e "$dir" ] || [ -L "$dir" ] || return 1
  { [ -d "$dir" ] && [ -r "$dir" ] && [ -x "$dir" ]; } || return 0
  [ -n "$(ls -A "$dir" 2>/dev/null)" ]
}

# _screen_env: SETTER-GLOBAL SCREEN_ENVV — the child's `env -i` words (D9):
# HOME, PATH's absolute entries, LANG, the caller's LC_ALL when set,
# SCREEN_ENV_PASS's names when set. Every CLI spawn uses it. screen_decide
# matches under its own `LC_ALL=C`, so it hands the caller's LC_ALL down in
# _screen_lc_set/_screen_lc (dynamic scope); a direct caller's LC_ALL is read
# as it stands.
SCREEN_ENVV=()
_screen_env() {
  local n
  SCREEN_ENVV=(HOME="$HOME" PATH="$(_screen_abs_path)" LANG="${LANG:-C.UTF-8}")
  if [ -n "${_screen_lc_set+y}" ]; then
    if [ -n "$_screen_lc_set" ]; then SCREEN_ENVV+=(LC_ALL="$_screen_lc"); fi
  elif [ -n "${LC_ALL+x}" ]; then
    SCREEN_ENVV+=(LC_ALL="$LC_ALL")
  fi
  for n in "${SCREEN_ENV_PASS[@]}"; do
    if [ -n "${!n+x}" ]; then SCREEN_ENVV+=("$n=${!n}"); fi
  done
}

# _screen_platform_refused: 0 on any platform but Linux, the only one the
# screen has measured (D11, improve S7, operator round 3: an allow-list, so
# Git Bash, macOS, Cygwin, a BSD and a failing uname are all refused). WSL
# is Linux.
_screen_platform_refused() {
  [ "$(uname -s 2>/dev/null)" != Linux ]
}

# _screen_cli_path_refused <path>: 0 when the resolved CLI is a Windows-side
# one seen from WSL (under /mnt/<drive>/, or a .exe), by its PATH spelling or
# by its link target.
_screen_cli_path_refused() {
  local p
  for p in "$1" "$(readlink -m -- "$1" 2>/dev/null)"; do
    if [[ "$p" == /mnt/[a-z]/* || "$p" == *.exe ]]; then return 0; fi
  done
  return 1
}

# screen_cli_argv <model> <rubric-file>: SETTER-GLOBAL SCREEN_ARGV — the CLI's
# argv after its name, the only source of it. --fallback-model is never a
# word. Returns 3, SCREEN_ARGV empty, when the rubric cannot be read.
screen_cli_argv() {
  local model="$1" rub="$2" text
  SCREEN_ARGV=()
  [ -f "$rub" ] && [ -r "$rub" ] || return 3
  text="$(cat "$rub")" || return 3
  SCREEN_ARGV=(-p --safe-mode --tools "" --strict-mcp-config --setting-sources ""
    --no-session-persistence --model "$model" --max-budget-usd "$SCREEN_BUDGET_USD"
    --output-format json --settings "$SCREEN_ADVISOR_OFF" --system-prompt "$text")
}

# screen_cli_run <model> <rubric-file> <input-file> <out-file>: run the CLI
# once, <input-file> on its stdin, its stdout to <out-file>, its stderr to
# <out-file>.err (read here for the cli-version cause, then removed; never
# shown). From a fresh `mktemp -d ${TMPDIR:-/tmp}/devagent-screen.XXXXXX`
# (TMPDIR is not passed to the child), removed on every return. Returns
#   0  the CLI exited 0           22  timed out (timeout's 124 or 137)
#   20 no CLI (cli-absent)        23  any other non-zero exit (exit)
#   21 managed settings present   24  the CLI rejected the argv (cli-version)
#   25 an unmeasured platform     3   a plugin fault: no timeout, an
#                                     unreadable rubric or input, no tmp dir
# 20, 21, 25 and 3 make no call. The time limit is SCREEN_TIMEOUT_SECS, or
# the seam DEVAGENT_TEST_SCREEN_TIMEOUT (1 to 999) when the seams are on.
screen_cli_run() {
  local model="$1" rub="$2" in="$3" out="$4" secs="$SCREEN_TIMEOUT_SECS" rc=0
  local seam_t="${DEVAGENT_TEST_SCREEN_TIMEOUT:-}"
  # The platform first: a host the screen has not measured (stock macOS has
  # no GNU timeout) is `platform`, never a plugin fault.
  if _screen_platform_refused; then return 25; fi
  [ -f "$in" ] && [ -r "$in" ] || return 3
  command -v timeout >/dev/null 2>&1 || return 3
  screen_cli_argv "$model" "$rub" || return 3
  if screen_managed_present; then return 21; fi
  screen_cli_resolve || return 20
  if _screen_cli_path_refused "$SCREEN_CLI"; then return 25; fi
  if _screen_seams_on && [[ "$seam_t" =~ ^[1-9][0-9]{0,2}$ ]]; then secs="$seam_t"; fi
  _screen_env
  SCREEN_TMP="$(mktemp -d "${TMPDIR:-/tmp}/devagent-screen.XXXXXX")" || { SCREEN_TMP=""; return 3; }
  # timeout makes itself a process-group leader, so screen_cleanup can stop
  # the CLI and whatever it started with one signal to the group.
  ( cd "$SCREEN_TMP" && exec timeout -k 5 "$secs" env -i "${SCREEN_ENVV[@]}" "$SCREEN_CLI" "${SCREEN_ARGV[@]}" \
      < "$in" > "$out" 2> "$out.err" ) &
  SCREEN_PID=$!
  # The verdict runs this inside a command substitution, where pull's EXIT
  # trap cannot see SCREEN_PID: the run file beside <out-file> tells
  # screen_cleanup <dir> (staging_discard) what to stop and remove.
  printf '%s\n%s\n' "$SCREEN_PID" "$SCREEN_TMP" > "$out.run" 2>/dev/null || true
  # The terminal's SIGINT reaches the caller's process group, not timeout's:
  # a trapped signal interrupts this `wait`, stops the CLI's group, removes its
  # cwd, then re-raises the signal so the callers die of it (a command
  # substitution inherits no trap, so it is set here). The caller's own traps
  # are put back after.
  local saved_traps
  saved_traps="$(trap -p INT TERM HUP)"
  trap '_screen_on_signal INT "$out"' INT
  trap '_screen_on_signal TERM "$out"' TERM
  trap '_screen_on_signal HUP "$out"' HUP
  wait "$SCREEN_PID" || rc=$?
  trap - INT TERM HUP
  eval "$saved_traps"
  rm -f "$out.run"
  SCREEN_PID=""
  rm -rf "$SCREEN_TMP"
  SCREEN_TMP=""
  case "$rc" in
    0) rc=0 ;;
    124|137) rc=22 ;;
    *) if grep -qiE "unknown option|unknown argument|unrecognized option" "$out.err" 2>/dev/null; then rc=24; else rc=23; fi ;;
  esac
  rm -f "$out.err"
  return "$rc"
}

# _screen_on_signal <sig> <out-file>: screen_cli_run's signal handler: stop
# the running CLI's group, remove its cwd and run file, then die of <sig>.
_screen_on_signal() {
  if [ -n "${SCREEN_PID:-}" ]; then kill -TERM -- "-$SCREEN_PID" 2>/dev/null || true; fi
  if [ -n "${SCREEN_TMP:-}" ]; then rm -rf "$SCREEN_TMP"; fi
  rm -f "$2.run" "$2.err"
  SCREEN_PID="" SCREEN_TMP=""
  trap - "$1"
  kill -s "$1" "$BASHPID"
}

# screen_cleanup [<dir>]: stop a running screen's process group and remove
# its cwd: this shell's own (SCREEN_PID, SCREEN_TMP), and with <dir> each one
# a run file under <dir>/.screen.*/ names (a screen running in a command
# substitution). Idempotent; always returns 0. pull's EXIT trap reaches it
# through staging_discard (its only EXIT trap), with the staging dir.
screen_cleanup() {
  local f pid cwd
  if [ -n "${SCREEN_PID:-}" ]; then
    kill -TERM -- "-$SCREEN_PID" 2>/dev/null || kill -TERM "$SCREEN_PID" 2>/dev/null || true
    wait "$SCREEN_PID" 2>/dev/null || true
    SCREEN_PID=""
  fi
  if [ -n "${SCREEN_TMP:-}" ]; then rm -rf "$SCREEN_TMP"; SCREEN_TMP=""; fi
  if [ -n "${1:-}" ]; then
    for f in "$1"/.screen.*/out.run; do
      [ -f "$f" ] || continue
      { read -r pid; read -r cwd; } < "$f" || continue
      if [[ "$pid" =~ ^[1-9][0-9]{0,9}$ ]]; then kill -TERM -- "-$pid" 2>/dev/null || true; fi
      if [[ "$cwd" == /*/devagent-screen.?????? ]]; then rm -rf "$cwd"; fi
    done
  fi
  return 0
}

# screen_nonce: 32 lowercase hex from /dev/urandom, on stdout: one per dispatch.
screen_nonce() {
  od -An -N16 -tx1 /dev/urandom | tr -d ' \n'
  printf '\n'
}

# screen_input <nonce> <candidate> <allow-file>: the screener's stdin on
# stdout (screen_parse.py's `input` verb: the trusted header, the policy's
# paths_allow from <allow-file>, the confusables of <candidate>.mixed.json on
# candidate lines, and the candidate's lines numbered inside the nonce
# delimiters). Returns 3 on a plugin fault.
screen_input() {
  python3 -I -X utf8 "$SCREEN_PARSE" input "$1" "$2" "$3"
}

# ---- the decision (Task 6) -----------------------------------------------------
#
# The record, `<candidate>.screen` (pull keeps it as <issue_dir>/screen.md),
# ASCII, LF, every line a full match:
#   devagent-screen-record 1
#   result (PASS|QUARANTINE|FAILED|SKIPPED)
#   detail (-|screen q<n> <code>|screen-failed <cause>|human-pass|unchanged)
#   hash <STAGE_SOW: the statement-of-work hash>
#   candidate_sha256 <sha256 of the candidate's exact bytes>
#   policy sha256:<the policy digest>
#   rubric (<SCREEN_RUBRIC_VERSION>|-)
#   model (<screen_model>|-)
#   cli (<the CLI's version>|-)
#   time <YYYY-MM-DDTHH:MM:SSZ>
#   [the parser's verdict, q1..q5 and size lines, then `globs <globs>` or
#    `globs -`: PASS and QUARANTINE only]
#   provenance <PROV_RECORD>
# It holds no model free text, no nonce and no ticket byte: every value is
# the script's own or a line the parser's grammar accepted. Line numbers are
# candidate lines, as numbered on the screener's stdin.

SCREEN_MODEL=""
SCREEN_CLI_VERSION=""

# _screen_host_fault <candidate> <cause>: leave the host fault's cause in
# <candidate>.screen-host for pull (screen_host_take). Best effort: without
# the file pull still dies with nothing written.
_screen_host_fault() {
  printf '%s\n' "$2" > "$1.screen-host" 2>/dev/null || true
}

# _screen_model: SETTER-GLOBAL SCREEN_MODEL — TRUST_VAL[screen_model] (JSON)
# as a string of trust_policy.py's shape, or `off`. Returns 3 (no verdict,
# never off) when it is absent, not a string, or not of the shape.
_screen_model() {
  local raw="${TRUST_VAL[screen_model]:-}" LC_ALL=C
  SCREEN_MODEL=""
  # The shape holds no `"` or `\`, so a JSON string of it is the bare value
  # in quotes: no decoder is needed.
  [[ "$raw" =~ ^\"($SCREEN_MODEL_SHAPE)\"$ ]] || return 3
  SCREEN_MODEL="${BASH_REMATCH[1]}"
}

# _screen_md_pass <screen.md> <candidate-sha256>: 0 iff the issue's own
# record parses as a PASS of exactly these candidate bytes (the unchanged
# skip; improve S5: the candidate's bytes already hold labels, state and
# author, which the statement-of-work hash does not), under this policy
# digest, this rubric version and this model: a change of any of them
# screens again.
_screen_md_pass() {
  [ -f "$1" ] && [ -r "$1" ] || return 1
  awk -v h="$2" -v p="$TRUST_DIGEST" -v r="$SCREEN_RUBRIC_VERSION" -v m="$SCREEN_MODEL" '
    NR == 1 && $0 != "devagent-screen-record 1" { bad = 1 }
    NR == 2 && $0 != "result PASS" { bad = 1 }
    NR == 5 && $0 != "candidate_sha256 " h { bad = 1 }
    NR == 6 && $0 != "policy " p { bad = 1 }
    NR == 7 && $0 != "rubric " r { bad = 1 }
    NR == 8 && $0 != "model " m { bad = 1 }
    END { exit (bad || NR < 8) }' "$1"
}

# _screen_cli_version: SETTER-GLOBAL SCREEN_CLI_VERSION — the version word of
# `$SCREEN_CLI --version`, run as the screen runs (env -i, a fresh cwd), or
# `-` when it gives none.
_screen_cli_version() {
  local v d
  SCREEN_CLI_VERSION=-
  d="$(mktemp -d "${TMPDIR:-/tmp}/devagent-screen.XXXXXX")" || return 0
  _screen_env
  v="$(cd "$d" && timeout -k 2 10 env -i "${SCREEN_ENVV[@]}" "$SCREEN_CLI" --version 2>/dev/null | head -n 1)" || true
  rmdir "$d" 2>/dev/null || rm -rf "$d"
  v="${v%% *}"
  if [[ "$v" =~ ^[0-9][0-9A-Za-z.+-]{0,31}$ ]]; then SCREEN_CLI_VERSION="$v"; fi
  return 0
}

# _screen_record <candidate> <result> <detail> <rubric> <model> <cli> <csha> [<parsed>]:
# write the record to <candidate>.screen (a tmp file, then mv). Returns
# non-zero when it cannot be written.
_screen_record() {
  local cand="$1" res="$2" det="$3" rub="$4" mod="$5" cli="$6" csha="$7" parsed="${8:-}" tmp
  tmp="$cand.screen.tmp"
  {
    printf 'devagent-screen-record 1\nresult %s\ndetail %s\nhash %s\ncandidate_sha256 %s\n' \
      "$res" "$det" "$STAGE_SOW" "$csha"
    printf 'policy %s\nrubric %s\nmodel %s\ncli %s\ntime %s\n' "$TRUST_DIGEST" "$rub" "$mod" "$cli" \
      "$(date -u +%Y-%m-%dT%H:%M:%SZ)"
    if [ -n "$parsed" ]; then
      head -n 7 "$parsed"
      if [ "$(wc -l < "$parsed")" -ge 8 ]; then sed -n 8p "$parsed"; else printf 'globs -\n'; fi
    fi
    printf 'provenance %s\n' "$PROV_RECORD"
  } > "$tmp" && mv -f "$tmp" "$cand.screen" || { rm -f "$tmp"; return 1; }
}

# screen_decide <issue_dir> <candidate>: the screen's verdict on pull's staged
# candidate. Prints nothing (PASS, a skip, or off), or a token and its
# `detail:` line (`screen` + `screen q<n> <code>`, `screen-failed` +
# `screen-failed <cause>`); returns 3, printing nothing, when it could not
# run (a plugin fault: no verdict). First hit wins:
#   1. the model (_screen_model; 3 on a defect); `off`: 0, nothing written;
#   2. 3 unless STAGE_SOW is 64 hex, PROV_RECORD matches PROV_RECORD_RE,
#      TRUST_DIGEST is a sha256 digest and <candidate> is $STAGE_MD;
#   3. <issue_dir>/screen.md records a PASS of these candidate bytes:
#      SKIPPED unchanged;
#   4. QUARANTINE_HUMAN_PASS exactly 1: SKIPPED human-pass;
#   5. a host fault, platform (here and in the preflight), managed or
#      cli-absent: 3 with no call and no record, the cause in
#      <candidate>.screen-host, so pull refuses on the host and writes nothing
#      to the shared ticket (operator round 3; screen_host_take);
#   6. 3 unless both sidecars, the rubric and `timeout` are there and the
#      policy's paths_allow is a list of one-line strings;
#   7. the call: timeout, exit (budget when the envelope says so),
#      cli-version; then the parser: nonce, grammar, envelope. A parser
#      failure within SCREEN_RETRY_WITHIN_SECS retries the call once with a
#      fresh nonce; the second reply decides.
# From rule 3 on (bar rule 5) it writes the record to <candidate>.screen.
# The input, the reply and the allow list live in a 0700 work dir beside the
# candidate, removed on every return.
screen_decide() {
  local _screen_lc_set="${LC_ALL+x}" _screen_lc="${LC_ALL-}"
  local dir="$1" cand="$2" work="" rc=0 prc=0 nonce n csha cause="" q det allow_json LC_ALL=C
  _screen_model || return 3
  [ "$SCREEN_MODEL" != off ] || return 0
  [[ "${STAGE_SOW:-}" =~ ^[0-9a-f]{64}$ ]] || return 3
  [ -n "${PROV_RECORD_RE:-}" ] && [[ "${PROV_RECORD:-}" =~ $PROV_RECORD_RE ]] || return 3
  [[ "${TRUST_DIGEST:-}" =~ ^sha256:[0-9a-f]{64}$ ]] || return 3
  [ -n "$cand" ] && [ "$cand" = "${STAGE_MD:-}" ] && [ -f "$cand" ] && [ -r "$cand" ] || return 3
  csha="$(sha256sum < "$cand" | cut -d' ' -f1)"
  [[ "$csha" =~ ^[0-9a-f]{64}$ ]] || return 3
  rm -f "$cand.screen" "$cand.screen-host"
  if _screen_md_pass "$dir/screen.md" "$csha"; then
    _screen_record "$cand" SKIPPED unchanged - - - "$csha" || return 3
    return 0
  fi
  if [ "${QUARANTINE_HUMAN_PASS:-0}" = 1 ]; then
    _screen_record "$cand" SKIPPED human-pass - - - "$csha" || return 3
    return 0
  fi
  if _screen_platform_refused; then _screen_host_fault "$cand" platform; return 3; fi
  [ -f "$cand.mixed.json" ] && [ -r "$cand.mixed.json" ] && [ -f "$cand.spans.json" ] && [ -r "$cand.spans.json" ] \
    && [ -f "$SCREEN_RUBRIC" ] && [ -r "$SCREEN_RUBRIC" ] && command -v timeout >/dev/null 2>&1 || return 3
  allow_json="${TRUST_VAL[paths_allow]:-[]}"
  printf '%s' "$allow_json" | jq -e 'type == "array" and all(.[]; type == "string" and (test("[\\n\\r]") | not))' \
    >/dev/null 2>&1 || return 3
  work="$(mktemp -d "${cand%/*}/.screen.XXXXXX")" || return 3
  if ! { printf '%s' "$allow_json" | jq -r '.[]' > "$work/allow"; } 2>/dev/null; then rm -rf "$work"; return 3; fi
  local attempt=1 t0
  while :; do
    rc=0 prc=0 cause=""
    nonce="$(screen_nonce)"
    if ! [[ "$nonce" =~ ^[0-9a-f]{32}$ ]] || ! (umask 077; screen_input "$nonce" "$cand" "$work/allow" > "$work/in") 2>/dev/null; then
      rm -rf "$work"
      return 3
    fi
    n="$(sed -n 's/^lines \([0-9]\{1,9\}\)$/\1/p' "$work/in" | head -n 1)"
    [ -n "$n" ] || { rm -rf "$work"; return 3; }
    t0=$SECONDS
    screen_cli_run "$SCREEN_MODEL" "$SCREEN_RUBRIC" "$work/in" "$work/out" || rc=$?
    [ "$rc" -eq 0 ] || break
    python3 -I -X utf8 "$SCREEN_PARSE" parse "$nonce" "$n" "$work/allow" < "$work/out" > "$work/parsed" 2>/dev/null || prc=$?
    case "$prc" in
      0) ;;
      3) cause=nonce ;;
      4) cause=grammar ;;
      5) cause=envelope ;;
      *) rm -rf "$work"; return 3 ;;
    esac
    if [ -n "$cause" ] && [ "$attempt" -eq 1 ] && [ $((SECONDS - t0)) -lt "$SCREEN_RETRY_WITHIN_SECS" ]; then
      attempt=2
      continue
    fi
    break
  done
  case "$rc" in
    20) rm -rf "$work"; _screen_host_fault "$cand" cli-absent; return 3 ;;
    21) rm -rf "$work"; _screen_host_fault "$cand" managed; return 3 ;;
    25) rm -rf "$work"; _screen_host_fault "$cand" platform; return 3 ;;
  esac
  # The version stamp: not after a timeout, which keeps the bound.
  SCREEN_CLI_VERSION=-
  case "$rc" in
    0|23|24) _screen_cli_version ;;
  esac
  case "$rc" in
    0) ;;
    22) cause=timeout ;;
    23) if python3 -I -X utf8 "$SCREEN_PARSE" budget < "$work/out" >/dev/null 2>&1; then cause=budget; else cause=exit; fi ;;
    24) cause=cli-version ;;
    *) rm -rf "$work"; return 3 ;;
  esac
  local res=PASS tok="" parsed="$work/parsed"
  det=-
  if [ -n "$cause" ]; then
    res=FAILED tok=screen-failed det="screen-failed $cause" parsed=""
  elif [ "$(head -n 1 "$work/parsed")" = "verdict QUARANTINE" ]; then
    q="$(grep -m 1 -E '^q[1-5] flag ' "$work/parsed")"
    q="${q% [0-9]*}"   # drop the line numbers
    res=QUARANTINE tok=screen det="screen ${q%% *} ${q#* flag }"
  fi
  _screen_record "$cand" "$res" "$det" "$SCREEN_RUBRIC_VERSION" "$SCREEN_MODEL" \
    "$SCREEN_CLI_VERSION" "$csha" "$parsed" || { rm -rf "$work"; return 3; }
  rm -rf "$work"
  if [ -n "$tok" ]; then printf '%s\ndetail: %s\n' "$tok" "$det"; fi
  return 0
}

# ---- pull's side (Task 7) --------------------------------------------------------

SCREEN_RECORD=""

# screen_record_take: SETTER-GLOBAL SCREEN_RECORD — the record the verdict's
# screen left beside pull's candidate ($STAGE_MD.screen), when its first line
# is the record's; else empty (no screen ran: out of scope, off, or another
# source quarantined first). Call bare, before staging_discard.
screen_record_take() {
  SCREEN_RECORD=""
  local f="${STAGE_MD:-}.screen" rec
  [ -n "${STAGE_MD:-}" ] && [ -f "$f" ] || return 0
  rec="$(head -c 8192 "$f")"
  [ "${rec%%$'\n'*}" = "devagent-screen-record 1" ] || return 0
  SCREEN_RECORD="$rec"
}

SCREEN_HOST_CAUSE=""

# screen_host_take: SETTER-GLOBAL SCREEN_HOST_CAUSE — the host fault the
# verdict's screen left beside pull's candidate ($STAGE_MD.screen-host):
# platform, managed or cli-absent; else empty. Call bare, before
# staging_discard.
screen_host_take() {
  SCREEN_HOST_CAUSE=""
  local f="${STAGE_MD:-}.screen-host" c=""
  [ -n "${STAGE_MD:-}" ] && [ -f "$f" ] || return 0
  IFS= read -r c < "$f" || true
  case "$c" in platform|managed|cli-absent) SCREEN_HOST_CAUSE="$c" ;; esac
}

# screen_host_remedy <cause>: the fixed remedy words for a host fault.
screen_host_remedy() {
  case "$1" in
    platform) echo 'the screen is measured on Linux only; pull on a Linux host, or set screen_model = "off"' ;;
    managed) echo "managed settings under $SCREEN_MANAGED_DIR reach the screener; remove them, or set screen_model = \"off\"" ;;
    cli-absent) echo 'no claude on PATH; install it and log in, or set screen_model = "off"' ;;
  esac
}

# _screen_rec <field>: the value of the first record line for <field>.
_screen_rec() {
  local l
  while IFS= read -r l; do
    if [[ "$l" == "$1 "* ]]; then printf '%s\n' "${l#"$1 "}"; return 0; fi
  done <<< "$SCREEN_RECORD"
}

# screen_note: the one line pull prints and logs for the screen, on stdout:
# fixed words and the record's own grammar-checked values. With no record,
# the `off` line when the policy says so, else nothing.
screen_note() {
  local res det LC_ALL=C
  if [ -z "$SCREEN_RECORD" ]; then
    if _screen_model 2>/dev/null && [ "$SCREEN_MODEL" = off ]; then
      printf '%s\n' 'trust: screen off (screen_model = "off")'
    fi
    return 0
  fi
  res="$(_screen_rec result)" det="$(_screen_rec detail)"
  case "$res:$det" in
    PASS:-)
      local size
      size="$(_screen_rec size)"
      [[ "$size" =~ ^(S|M|L)$ ]] || size="?"
      printf 'trust: screen PASS rubric=%s model=%s size=%s\n' "$(_screen_rec rubric)" "$(_screen_rec model)" "$size" ;;
    QUARANTINE:screen\ q[1-5]\ *) printf 'trust: screen QUARANTINE %s\n' "${det#screen }" ;;
    FAILED:screen-failed\ *) printf 'trust: %s\n' "$det" ;;
    SKIPPED:human-pass) printf '%s\n' 'trust: screen skipped (human PASS: released by a trusted approver and unchanged since)' ;;
    SKIPPED:unchanged) printf '%s\n' 'trust: screen skipped (unchanged since the PASS screen.md records)' ;;
  esac
}

# screen_record_persist <issue_dir>: keep the record as <issue_dir>/screen.md
# (a plain redirect to a tmp file, then mv, creating the dir). An `unchanged`
# skip is noted, not persisted: screen.md keeps the PASS it matched. Returns
# non-zero when it cannot write; nothing to keep is 0.
screen_record_persist() {
  local dir="$1"
  [ -n "$SCREEN_RECORD" ] || return 0
  [ "$(_screen_rec detail)" != unchanged ] || return 0
  mkdir -p "$dir" || return
  { printf '%s\n' "$SCREEN_RECORD" > "$dir/screen.md.tmp"; } 2>/dev/null \
    && mv -f "$dir/screen.md.tmp" "$dir/screen.md" || { rm -f "$dir/screen.md.tmp"; return 1; }
}
