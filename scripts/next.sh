#!/usr/bin/env bash
# scripts/next.sh — execute the next actionable step on the active issue.
# Spec §6.5, §7 (chaining), §8 (gates).
# Usage: next.sh [project] [issue [--origin|--fork]] [--auto] [--through <step-name>] [--no-breaks] [-- <note...>]
#   (--chained is appended by next.sh itself to every CHAIN: line; see phase breaks)
#
# Authority is the issue's own checklist.md, not a hardcoded step table.
# Each issue's checklist may include or omit steps (e.g. a planning-only
# issue may have no "implement"/"analyze"); next.sh just looks at the
# first unchecked step in *this* checklist.
#
# Dispatch: every step is preceded by a "dispatch: <project>/<issue> — step N
# (<name>), <backing>" header. A skill-backed dispatch that follows an in-process
# script step is preceded by a fresh trust and quarantine check (#1228). If
# scripts/<step-name>.sh exists and is executable and is not a step-named helper
# (#812), exec it.
# Otherwise print "→ Run /devagent:<step-name> <project> <issue>"
# so the calling model invokes the slash command (skill-backed steps), then
# re-invokes "/devagent:next <project> <issue> ..." from the emitted CHAIN: line
# when the skill is done. Every command printed here carries the resolved project
# (#578) and issue (#884), in that order and before any flag.
#
# Phase breaks: a chain stops before each step named in `phase_breaks` (project
# field, else [defaults]; "" disables) so the next phase starts in a fresh
# session. One session per issue re-reads its whole history on every call:
# Issue-660's main context grew 49K→845K tokens over 386 calls, and fresh
# sessions at implement, quality and updatewbs cut its cost ~56%. An explicit
# value is honoured as written; the built-in default skips its updatewbs break
# once the active revision's PR is done (merged_closeout, #933), so a merged
# chain runs steps 21-24 in the mergemr session. A break fires only for a
# CONTINUED chain — a CHAIN: re-invocation (--chained) or a script step already
# dispatched in this process — so the operator's first command in the fresh
# session runs the boundary step.

set -euo pipefail

PLUGIN_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=/dev/null
source "$PLUGIN_ROOT/scripts/lib/paths.sh"
# shellcheck source=/dev/null
source "$PLUGIN_ROOT/scripts/lib/io.sh"
# shellcheck source=/dev/null
source "$PLUGIN_ROOT/scripts/lib/config.sh"
# shellcheck source=/dev/null
source "$PLUGIN_ROOT/scripts/lib/state.sh"
# shellcheck source=/dev/null
source "$PLUGIN_ROOT/scripts/lib/checklist.sh"
# shellcheck source=/dev/null
source "$PLUGIN_ROOT/scripts/lib/log.sh"
# shellcheck source=/dev/null
source "$PLUGIN_ROOT/scripts/lib/active.sh"
# shellcheck source=/dev/null
source "$PLUGIN_ROOT/scripts/lib/ci.sh"
# shellcheck source=/dev/null
source "$PLUGIN_ROOT/scripts/lib/trust.sh"
# shellcheck source=/dev/null
source "$PLUGIN_ROOT/scripts/lib/quarantine.sh"
# shellcheck source=/dev/null
source "$PLUGIN_ROOT/scripts/lib/issue-resolve.sh"
# shellcheck source=/dev/null
source "$PLUGIN_ROOT/scripts/lib/question-actions.sh"
# shellcheck source=/dev/null
source "$PLUGIN_ROOT/scripts/lib/heartbeat.sh"
# shellcheck source=/dev/null
source "$PLUGIN_ROOT/scripts/lib/watchdog-limits.sh"

# phase_breaks_resolve <project> — sets PHASE_BREAKS, the step names a continued
# chain stops before (one space-separated line; "" is a legal "no breaks"), and
# PHASE_BREAKS_BUILTIN=1 when neither the project nor [defaults] sets it.
phase_breaks_resolve() {
  PHASE_BREAKS_BUILTIN=0
  if PHASE_BREAKS="$(config_get_project_field "$1" phase_breaks 2>/dev/null)"; then :
  elif PHASE_BREAKS="$(config_get_default phase_breaks 2>/dev/null)"; then :
  else PHASE_BREAKS="implement quality updatewbs"; PHASE_BREAKS_BUILTIN=1
  fi
}

# phase_break_at <breaks> <name> <checklist> — true when a continued chain stops
# before <name>. Judged per iteration: an in-process mergemr flips its row
# mid-loop, and only the built-in updatewbs break yields to it (#933).
phase_break_at() {
  [[ "$1" == *" $2 "* ]] || return 1
  if [[ "$2" == updatewbs && "${PHASE_BREAKS_BUILTIN:-0}" == 1 ]] && merged_closeout "$3"; then
    return 1
  fi
}

# merged_closeout <checklist> — true when the active revision's PR is done: its
# mergemr row is [x], or mergemr and ship are both [-] (zero-diff, no PR; mergemr
# rule 1). No mergemr row (pre-#899), a pending mergemr, or [-] after a real ship
# (abandoned PR) is false. Rows are read from the active revision block only
# (#1029's strict read): the file-wide fallback would let an older revision's
# merge pass a block that has no mergemr row of its own.
merged_closeout() {
  local mm
  mm="$(checklist_active_step_state_by_name "$1" mergemr 2>/dev/null || true)"
  [[ "$mm" == x ]] || [[ "$mm" == - && \
    "$(checklist_active_step_state_by_name "$1" ship 2>/dev/null || true)" == - ]]
}

# dispatch_wrap_line <project> — #932: in an unattended session whose launcher
# also opted in with DEVAGENT_WATCHDOG_WRAP (it grants the wrapper's rule), the
# one line after the dispatch header that tells the session how to run a long
# command so that its output counts as progress (libexec/long-run.sh). Prints
# nothing otherwise: without the launcher's rule the wrapped form is denied, and
# models stop there rather than run the command unwrapped.
# The sentence has this ONE home. This wording passed the wrapping-line eval
# (Issue-932 Task 6, 2026-11-20, Claude Code 2.1.329: haiku 14/15 and opus 15/15
# long commands wrapped, no service wrapped, --silent passed 3/3, none through
# PowerShell); a rewording needs that eval again. tests/watchdog-dispatch.bats
# pins its facts, not the sentence: one line, right after the header; the
# wrapper's path; the interval; the Bash tool; commands that finish; the
# declared-window flag.
# The interval is the project's watchdog_telemetry_secs. A malformed or
# unreadable one warns and prints the shipped constant: the line never fails a
# dispatch. The root is printed in the form Claude Code expands on Windows
# (`cygpath -m`, C:/...). The wrapper lives outside scripts/ on purpose: the
# skills' `scripts/*` grants must not reach a run-any-command wrapper.
dispatch_wrap_line() {
  devagent_unattended || return 0
  [[ -n "${DEVAGENT_WATCHDOG_WRAP:-}" ]] || return 0
  local rc=0 secs shown="$PLUGIN_ROOT" converted wrapper
  watchdog_limit watchdog_telemetry_secs "$1" || rc=$?
  secs="${WATCHDOG_LIMIT:-}"
  if (( rc != 0 )) || [[ -z "$secs" ]]; then
    secs="$WATCHDOG_DEFAULT_TELEMETRY_SECS"
    warn "watchdog_telemetry_secs could not be read for $1 (doctor names the value); the wrapping line says ${secs} s"
  fi
  if command -v cygpath >/dev/null 2>&1; then
    converted="$(cygpath -m -- "$shown" 2>/dev/null)" || converted=""
    [[ -z "$converted" ]] || shown="$converted"
  fi
  wrapper="bash \"$shown/libexec/long-run.sh\""
  echo "long-run: this session is watched for progress; with the Bash tool (not PowerShell), run any command that finishes (not servers, watchers or \`tail -f\`) and may take longer than ${secs} s, in the foreground or the background, as: ${wrapper} <command> [args]   (for a pipeline, a \`cd … &&\` chain or a loop: ${wrapper} bash -c '<the whole line>'; if the plan's \`## Declared silent windows\` names this command, put \`--silent <window>\` before it)"
}

# dispatch_reguard <project> <issue> — #1228: main's trust and quarantine entry guards,
# re-run right before a skill-backed dispatch line once an in-process script step
# has run in this call, so the line always follows a fresh check; a step command
# loaded straight from it skips its own quarantine-check.sh (the 17 commands' lead).
# Call it BARE: a refusal exits (11 quarantine, 9/10 trust). The scope guard is not
# re-run: its inputs (the resolved project and how, $PWD, config) cannot change
# within one call, and FR-94 warns once. tests/next-dispatch-guard.bats pins this
# call list against main's entry block. main also calls it once before the loop
# when the slot moved between its guard and its read of the slot (#884).
dispatch_reguard() {
  quarantine_events_forget
  trust_entry_check "next" "$1"
  quarantine_guard "next" "$1" "$2"
}

# #812: scripts that carry a workflow step's NAME but are helpers its slash
# command calls with their own verbs (`spike.sh create|teardown`), not the
# step's entry point; spec §6.3 types those steps `command`/`skill`.
# tests/next-backing.bats fails when a new helper collides with a step name;
# add such a helper HERE.
STEP_NAMED_HELPERS=" spike "

# step_backing <step-name> <script-path>: prints `script-backed` or
# `skill-backed`. The ONE backing decision: the dispatch header and the exec
# branch both read it.
step_backing() {
  if [[ "$STEP_NAMED_HELPERS" != *" $1 "* && -x "$2" ]]; then
    echo script-backed
  else
    echo skill-backed
  fi
}

# through_target_state <step> <checklist> <scope> <flag>: print the chain
# target's glyph from its own row in the active revision block, by exact name
# (#1029): an older block's glyph would stop the chain early or let it run past
# the target. Dies on a name in no row (a typo) or only in an older block, where
# re-running is offered only for a row still pending there. <flag> is how the
# operator asked for the target, for the refusal.
through_target_state() {
  local step="$1" file="$2" scope="$3" flag="$4" old
  checklist_active_step_state_by_name "$file" "$step" && return 0
  old="$(checklist_step_state_by_name "$file" "$step")" \
    || die "unknown step '$step' (not present in $file)"
  if [[ "$old" == x || "$old" == - ]]; then
    die "$flag: that step is only in an older revision block of $file, where it is already done. Choose a --through step from the active revision."
  fi
  die "$flag: that step is only in an older revision block of $file, not the active one. Run /devagent:$step $scope directly, or choose a --through step from the active revision."
}

# _oq_code: set the caller's `code` to the `operator-question` exit code.
_oq_code() {
  code="$(trust_exit_code operator-question || true)"
  [[ "$code" =~ ^[0-9]+$ ]] || die "the exit table has no numeric operator-question code"
}

# unfinished_answer <path> <NN-or-empty> (#1244): the two lines that stop on an
# answer the operator has not finished. Reads main's project and active.
unfinished_answer() {
  echo "UNFINISHED ANSWER: $1"
  echo "  Finish:   $(question_finish_line "$project" "$active" "$2" || true)"
}

# question_stop <step-name-or-empty> [<step-status>] (#962, #1244): the
# operator-question stop. Reads main's project, active, issue_dir, scope and
# resume_flags (dynamic scope). <step-status> is the status of the script step
# that has just run (0 when none has).
# Rule 1, a question STUCK. Answered (question_answered): print the UNFINISHED
# ANSWER lines for it and exit `operator-question`; no hold is run. Otherwise:
# when its hold line is not logged, one `hold.sh --no-ask` finishes the hold (a
# failure only warns); then print the three hold lines and exit
# `operator-question`. Nothing is dispatched.
# Rule 2, <step>'s blocking in-session records, named `<NN>-<step>.md`. The
# lowest-numbered one that cannot be read, or whose answer is unfinished, is
# never asked again: print `UNREADABLE QUESTION: <path>` or the UNFINISHED
# ANSWER lines; then exit <step-status> when it is not 0, exit
# `operator-question` in an unattended session, else return 1 (main returns 0).
# With none, an open record: interactive, print the ASK block and return 1
# (main returns 0); unattended, hold it with `--no-ask`, then rule 1, or exit
# with the hold's failing status.
question_stop() {
  local step="$1" after="${2:-0}" code row qstep nn rc err rec
  local stuck="$issue_dir/STUCK"
  # Runs on every dispatch: with no STUCK and no questions/ to read, no forks.
  if ! [[ -e "$stuck" || -L "$stuck" ]]; then
    [[ -n "$step" ]] && question_present "$issue_dir" || return 0
  fi
  if [[ "$(stuck_kind "$issue_dir")" == question ]]; then
    _oq_code
    row="$(question_step_row "$stuck" || true)"
    qstep="${row##* }"
    nn="$(question_number "$stuck" || true)"
    if question_answered "$stuck"; then
      unfinished_answer "$stuck" "$nn"
      exit "$code"
    fi
    if [[ -n "$qstep" ]] && ! question_line_logged "$issue_dir" "$qstep" "${nn:-none}"; then
      rc=0
      err="$("$PLUGIN_ROOT/scripts/hold.sh" "$project" "$active" --step "$qstep" --no-ask 2>&1 >/dev/null)" || rc=$?
      if (( rc != 0 )); then
        echo "next.sh: WARNING: hold not completed (hold.sh exit $rc)" >&2
        [[ -z "$err" ]] || printf '%s\n' "$err" >&2
      fi
    fi
    echo "OPERATOR QUESTION: $project/$active is held at step ${row%% *} ($qstep); nothing further is run."
    echo "  Question: $stuck"
    echo "  Answer:   $(question_answer_line "$stuck" || true)"
    exit "$code"
  fi
  [[ -n "$step" ]] || return 0
  question_unfinished_record "$issue_dir" "$step" || die "cannot list the questions of $issue_dir"
  if [[ -n "$_QU_STATE" ]]; then
    if [[ "$_QU_STATE" == unfinished ]]; then
      unfinished_answer "$_QU_PATH" "$_QU_NN"
    else
      echo "UNREADABLE QUESTION: $_QU_PATH"
    fi
    # A script step that failed keeps its own status.
    (( after == 0 )) || exit "$after"
    devagent_unattended || return 1
    _oq_code
    exit "$code"
  fi
  rec="$(question_open_record "$issue_dir" "$step")"
  [[ -n "$rec" ]] || return 0
  if ! devagent_unattended; then
    echo "ASK: $rec"
    echo "  After the reply is recorded, continue: /devagent:next $scope$resume_flags"
    echo "  No answer in the session: hold.sh $project $active --step $step --no-ask"
    return 1
  fi
  rc=0
  "$PLUGIN_ROOT/scripts/hold.sh" "$project" "$active" --step "$step" --no-ask >/dev/null || rc=$?
  (( rc == 0 )) || exit "$rc"
  question_stop ""
}

# _stuck_current_step (#880): prints the active block's current step when its row
# is [!] (gate (a)'s condition in main), else nothing. Reads main's checklist.
_stuck_current_step() {
  local c
  c="$(checklist_current_step "$checklist")"
  if [[ "$c" != "done" && "$(checklist_step_state "$checklist" "$c")" == "!" ]]; then
    printf '%s\n' "$c"
  fi
  return 0
}

# stuck_line <row>: the one STUCK halt line, shared by gates (a) and (b).
# unstuck takes no issue: it acts on the session's (the pin, else the slot). For
# an issue that was passed in and is not that one, a second line says what to run
# (#884): resume when the issue is parked, which is all resume accepts, else a
# pinned session. Reads main's project, issue_arg and scope.
stuck_line() {
  echo "STUCK: $1 is marked [!]. Run /devagent:unstuck to clear." >&2
  [[ -n "$issue_arg" ]] || return 0
  ! _is_session_issue || return 0
  local other="/devagent:unstuck acts on ${SESSION_ISSUE:+$project/}${SESSION_ISSUE:-no issue} here, not on $project/$issue_arg: run"
  if [[ -z "${DEVAGENT_ACTIVE_ISSUE:-}" ]] && _is_parked; then
    echo "$other /devagent:resume $scope first, then /devagent:unstuck $project to clear it." >&2
  else
    echo "$other it with DEVAGENT_ACTIVE_ISSUE=$issue_arg set for the session." >&2
  fi
}

# _is_session_issue (#884): the issue passed in is the one a command given no
# issue acts on. Leaves that one in SESSION_ISSUE.
_is_session_issue() {
  active_session_issue "$project"
  [[ "$SESSION_ISSUE" == "$issue_arg" ]]
}

# _is_parked (#884): the issue passed in was parked by `park` or `switch`. One
# that another session's pull or resume displaced is in [parked] too, with a
# [displaced] entry beside it, and is not.
_is_parked() {
  state_is_parked "$project" "$issue_arg" && ! state_is_displaced "$project" "$issue_arg"
}

# stall_stop (#880): gate (b), "is this issue stuck anywhere?". Reads main's
# issue_dir, checklist and stall_warned (dynamic scope).
# A stall (checklist_sentinel_stall: a regular non-question STUCK plus a [!] row in
# ANY revision block) prints the STUCK line and the STUCK body and returns 1, so a
# complete --through target or a done active block cannot return 0 first. When
# gate (a) would fire, the line is gate (a)'s own text. Otherwise it names the
# row's line and block. The two shapes /devagent:unstuck cannot clear (a STUCK
# with no [!] row; a [!] row with no regular STUCK) are checked on the first pass
# only, warn at most once and return 0, so dispatch continues from the active
# block as before.
stall_stop() {
  local found="" o c n why stuck="$issue_dir/STUCK"
  # The -f test spares the predicate's fork on the common no-STUCK path.
  [[ -f "$stuck" ]] && found="$(checklist_sentinel_stall "$issue_dir")"
  if [[ -n "$found" ]]; then
    c="$(_stuck_current_step)"
    if [[ -n "$c" ]]; then
      n="$(checklist_step_name "$checklist" "$c")" || n="?"
      stuck_line "step $c ($n)"
    else
      stuck_line "$(checklist_describe_row "$checklist" "${found%%:*}")"
    fi
    sed 's/^/  /' "$stuck" >&2
    return 1
  fi
  (( stall_warned == 0 )) || return 0
  stall_warned=1
  if [[ -f "$stuck" ]]; then
    warn "$stuck is present but no row in $checklist is marked [!], so /devagent:unstuck refuses it; continuing from the active block."
    return 0
  fi
  o="$(checklist_find_glyph_line "$checklist" '!')"
  [[ -n "$o" ]] || return 0
  [[ -z "$(_stuck_current_step)" ]] || return 0
  why="there is no STUCK file at $stuck"
  if [[ -e "$stuck" || -L "$stuck" ]]; then
    why="$stuck is not a regular file"
  fi
  warn "$(checklist_describe_row "$checklist" "${o%%:*}") is marked [!] but $why, so /devagent:unstuck will not clear it; continuing from the active block."
  return 0
}

# not_an_issue <token>: refuse a positional that names no issue (#884).
not_an_issue() {
  echo "next: '$1' is not an issue (a note goes after --)" >&2
  exit 2
}

main() {
  local project="" auto=0 through="" note="" chained=0 breaks_on=1
  local -a rest=()
  while (( $# > 0 )); do
    case "$1" in
      --auto)      auto=1; shift ;;
      --through)   through="${2:?--through requires a step name}"; shift 2 ;;
      --chained)   chained=1; shift ;;
      --no-breaks) breaks_on=0; shift ;;
      --)          shift; note="$*"; break ;;
      *)           rest+=("$1"); shift ;;
    esac
  done
  if (( ${#rest[@]} > 0 )); then
    set -- "${rest[@]}"
  else
    set --
  fi

  # #884: `next <issue>`. A first token that names no project is the issue when
  # the pin or the pointer gives a project and the token reads as an issue there;
  # otherwise it stays the project, for the refusal below.
  local project_tok="${1:-}"
  if [[ -n "$project_tok" ]] && ! config_is_project "$project_tok" \
      && active_resolve_project_try "" 2>/dev/null \
      && issue_token_class "$ACTIVE_RESOLVED_PROJECT" "$project_tok" \
      && [[ "$IRES_CLASS" == digits || "$IRES_CLASS" == full ]]; then
    project_tok=""
  elif (( $# > 0 )); then
    shift
  fi
  active_resolve_project_src "$project_tok"
  project="$ACTIVE_RESOLVED_PROJECT"
  config_is_project "$project" || die "unknown project '$project'"
trust_entry_check "next" "$project"
  # A note goes after `--`, so any other token here is a mistyped issue. Refuse
  # it: ignoring it would drive the slot's issue through commit, ship and merge.
  issue_token_class "$project" "${1:-}" || { echo "next: $IRES_ERR" >&2; exit 2; }
  [[ "$IRES_CLASS" != flag ]] || { echo "next: --origin and --fork need a bare issue number before them" >&2; exit 2; }
  [[ "$IRES_CLASS" != other || -z "${1:-}" ]] || not_an_issue "$1"
issue_resolve_or_exit "next" "$project" "" "${1:-}" "${2:-}" dir strict
  local issue_arg="$IRES_ID"
  (( $# == 0 )) || shift $(( 1 + IRES_TOOK_FLAG ))
  (( $# == 0 )) || not_an_issue "$1"
quarantine_guard "next" "$project" "$issue_arg"
  # #572: refuse a wrong-scope chain BEFORE the pointer refresh below — a
  # mismatched bare invocation must neither dispatch nor move the pointer.
  active_guard_scope next "$issue_arg"
  # #282: only pointer/fallback-resolved runs refresh the pointer (rationale
  # at active_resolve_project_src).
  case "$ACTIVE_RESOLVED_FROM" in pointer|fallback) active_set_project "$project" ;; esac

  # The operator's own chain flags, for a phase break's resume line. --auto's
  # implied target (cleanup, which every CHAIN: line spells out) is left implied.
  local resume_flags=""
  (( auto == 1 )) && resume_flags+=" --auto"
  if [[ -n "$through" ]] && { (( auto == 0 )) || [[ "$through" != cleanup ]]; }; then
    resume_flags+=" --through $through"
  fi
  (( breaks_on == 0 )) && resume_flags+=" --no-breaks"

  local through_flag="--through '$through'"
  if (( auto == 1 )) && [[ -z "$through" ]]; then
    through="cleanup"
    through_flag="--auto (implies --through 'cleanup')"
  fi
  local chaining=0 breaks=""
  if (( auto == 1 )) || [[ -n "$through" ]]; then
    chaining=1
    if (( breaks_on == 1 )); then
      phase_breaks_resolve "$project"
      breaks=" $PHASE_BREAKS "
    fi
  fi

  # #240: session view — an env-pinned session's bare `next` drives ITS issue.
  # #884: an issue given as an argument is the issue for the whole call.
  local active issue_dir
  active_resolve_issue_try "$project" "$issue_arg" noscan \
    || die "No active issue for project '$project'"
  active="$ACTIVE_RESOLVED_ISSUE"
  # The entry guard and the read above are separate reads of the slot; when it
  # moved between them, the issue about to be driven has not been judged yet.
  [[ "$active" == "${QG_ISSUE:-}" ]] || dispatch_reguard "$project" "$active"
  issue_dir="$(issue_context_dir "$project" "$issue_arg")"
  issue_scope_words "$project" "$active"
  local scope="$IRES_SCOPE"
  local checklist="$issue_dir/checklist.md"
  [[ -f "$checklist" ]] || die "checklist.md missing at $checklist"

  # #782: at most one CI read per invocation (see the window block below).
  local ci_done=0
  # #1228: an in-process script step ran in this call (re-guard the next skill line).
  local reguard=0
  # #880: gate (b) checks the two undecidable shapes on the first pass only.
  local stall_warned=0

  # Dispatch loop. Each iteration re-reads the checklist so script steps
  # that mark themselves complete cause the next iteration to advance.
  while :; do
    # #962 rule 1: a question STUCK stops every call, before anything else.
    question_stop ""
    # #880 gate (b): a STUCK [!] in ANY revision block stops the call, before
    # the --through and done checks below can return 0. Gate (a) further down
    # still halts on a current [!] that has no STUCK file.
    stall_stop || return 1
    # Before identifying the current step, check whether the chain target
    # is already complete. This guards skill-backed targets: after the
    # skill marks itself [x], the model re-invokes next.sh and we must
    # not advance into the next step. Script-backed targets stop below
    # via the post-exec check, so this branch is mainly for skills.
    # #1029: the first iteration is also the --through validation (nothing has
    # dispatched yet). Later ones fail closed: a step that starts a revision
    # without the target ends the chain with the refusal.
    if [[ -n "$through" ]]; then
      local _ts
      _ts="$(through_target_state "$through" "$checklist" "$scope" "$through_flag")"
      if [[ "$_ts" == "x" || "$_ts" == "-" ]]; then
        echo "Chain target '$through' is complete; stopping."
        return 0
      fi
    fi

    local cur
    cur="$(checklist_current_step "$checklist")"
    if [[ "$cur" == "done" ]]; then
      echo "All steps complete on $active."
      return 0
    fi

    local name
    name="$(checklist_step_name "$checklist" "$cur")" \
      || die "could not read step name for $cur in $checklist"

    local cur_state
    cur_state="$(checklist_step_state "$checklist" "$cur")"
    if [[ "$cur_state" == "!" ]]; then
      stuck_line "step $cur ($name)"
      [[ -f "$issue_dir/STUCK" ]] && sed 's/^/  /' "$issue_dir/STUCK" >&2
      return 1
    fi
    # #884: a session that still holds a parked issue's chain must not drive it
    # on. State decides, not the [P] row: a step that was running when the issue
    # was parked marks its own row over it, and a re-pull leaves the row behind.
    # The session's own issue (its pin, else the slot) is never stopped here; the
    # pin is compared first, since that costs no state read.
    if [[ -n "$issue_arg" && "$issue_arg" != "${DEVAGENT_ACTIVE_ISSUE:-}" ]] && _is_parked && ! _is_session_issue; then
      echo "$project/$active is parked. Run /devagent:resume $scope to continue it." >&2
      return 1
    fi
    # #962 rule 2: an open in-session question for this step is asked (or, in
    # an unattended session, held) before anything is dispatched. #1244: an
    # unfinished answer or an unreadable record for it stops the call instead.
    question_stop "$name" || return 0
    # #885: a [?] mergemr row is a wait on the PR, resumed by re-running the step
    # (it re-reads and marks itself); every other [?] keeps the park hint.
    if [[ "$cur_state" == "?" && "$name" != mergemr ]]; then
      warn "Step $cur ($name) is [?] blocked-on-external. Consider /devagent:park $scope to set it aside."
      return 0
    fi

    # #782: the MR's CI status. Window: ship is [x] in the active block, the current
    # step is past ship's row, and an mr_url is recorded. One bounded read per
    # invocation (ci_done), printed before any PHASE BREAK. Report mode (default)
    # never marks, halts or changes the exit status; `ci_gate = "block"` marks a red
    # step [!] and holds a pending/unknown one (exit 0, no dispatch). On the
    # iteration that dispatches mergetoall the read is ITS (it gates on green), so
    # this one is skipped (D1). Nothing here waits for CI. mergemr (#885) reads and
    # prints CI itself and must write its own [?], so it skips this read too. #1086:
    # a phase break before either one dispatches nothing, so the read is made here
    # after all. The block gate never judges these two (ci_now stays 0): each applies
    # its own verdict when it runs.
    local ci_now=0 breaking=0 reads_ci=0
    if (( chained == 1 )) && phase_break_at "$breaks" "$name" "$checklist"; then breaking=1; fi
    [[ "$name" != mergetoall && "$name" != mergemr ]] || reads_ci=1
    if (( ci_done == 0 )) && (( reads_ci == 0 || breaking == 1 )); then
      local _ship_st _ship_row _mr_url
      _ship_st="$(checklist_step_state_by_name "$checklist" ship 2>/dev/null || true)"
      if [[ "$_ship_st" == x ]]; then
        _mr_url="$(state_ctx_get "$project" mr_url "$active" 2>/dev/null || true)"
        [[ -n "$_mr_url" ]] || ci_done=1   # shipped with no MR recorded: no CI to read
        # The name boundary matches _checklist_line_re's (a hand-annotated `18. ship:` row
        # is still ship), and `|| true` keeps a no-match from exiting next under pipefail.
        _ship_row="$(grep -E "^- \[.\][[:space:]]+[0-9]+\.[[:space:]]+ship([^A-Za-z0-9_-]|$)" "$checklist" \
            | sed -E 's/^- \[.\][[:space:]]+([0-9]+)\..*/\1/' | tail -n1 || true)"
        if [[ -n "$_ship_row" && -n "$_mr_url" ]] && (( 10#$cur > 10#$_ship_row )); then
          ci_gate_resolve "$project"
          ci_done=1
          if [[ "$CI_GATE" != off ]]; then
            ci_read "$project" "$active" "$_mr_url"
            ci_report "$issue_dir"
            (( reads_ci == 1 )) || ci_now=1
          fi
        fi
      fi
    fi
    if (( ci_now == 1 )) && [[ "$CI_GATE" == block ]]; then
      ci_verdict
      if [[ "$CI_VERDICT" == red ]]; then
        # checklist-stuck marks the CURRENT step, which here is the one about to run.
        bash "$PLUGIN_ROOT/scripts/checklist-stuck.sh" "$issue_dir" "$CI_LINE" || true
        [[ "$(checklist_step_state "$checklist" "$cur")" == "!" ]] \
          || die "CI gate: could not mark step $cur ($name) [!] for $CI_LINE"
        continue
      elif [[ "$CI_VERDICT" == hold ]]; then
        echo "CI gate: holding step $cur ($name) until CI finishes; nothing was marked"
        echo "  Resume once CI has finished: run /clear, then /devagent:next $scope$resume_flags"
        return 0
      fi
    fi

    if (( breaking == 1 )); then
      echo "PHASE BREAK before step $cur ($name): the chain stops so the next phase starts in a fresh session; state is on disk."
      echo "  Resume: run /clear, then /devagent:next $scope$resume_flags"
      echo "  (or /devagent:next $scope$resume_flags --no-breaks to keep going in this session)"
      return 0
    fi

    # Plan budget (draft's item 4): scope is the first of the ~9 steps that
    # re-read imPlan.md, so an oversized plan is flagged before it is paid for.
    if [[ "$name" == scope && -f "$issue_dir/imPlan.md" ]]; then
      local _plan_bytes
      _plan_bytes="$(wc -c < "$issue_dir/imPlan.md")"
      if (( _plan_bytes > 40960 )); then
        warn "imPlan.md is $(( _plan_bytes / 1024 )) KB, over draft's 40 KB Plan budget; every later step re-reads it. Cut task code bodies and restated potholes first."
      fi
    fi

    local script_path="$PLUGIN_ROOT/scripts/$name.sh"
    # #578: name the scope for EVERY dispatch, not just the skill-backed one — a
    # misresolution (stale pointer, concurrent session) is otherwise invisible
    # until a downstream prerequisite gate fires, and the script-backed steps
    # that mutate the repo hardest were the silent ones.
    local _backing
    _backing="$(step_backing "$name" "$script_path")"
    if [[ "$_backing" == skill-backed ]] && (( reguard == 1 )); then dispatch_reguard "$project" "$active"; fi

    # #150: advisory model-tier hint for the dispatched step. Prints only when the
    # optional [project.<name>.step_models] table resolves a tier; absent ⇒ silent.
    # #291: issue_dir passed so the hint agrees with the per-issue marker the
    # dispatch will actually resolve. #561: the marker's KEYED form covers the
    # thinking class too, so this hint now surfaces marker tiers for thinking
    # steps as well — and for the inline ones (9/10/11/14) the hint is the ONLY
    # place the tier appears, since a session cannot swap its own model.
    # DECISION (#561 review F5): a MALFORMED marker stays LOUD here. The `if`
    # swallows the rc but not the stderr, so step_models_tier's die message
    # prints on every next/catchup while the flow continues. That is wanted:
    # silencing it would hide a broken marker at exactly the moment the operator
    # is looking at the step list, and pull.sh's write-time validation means a
    # malformed marker can only arrive by hand-edit.
    local _tier
    if _tier="$(step_models_tier "$project" "$cur" "$issue_dir")"; then
      echo "step $cur ($name) wants tier: $_tier"
    fi

    # Header, not a trailing parenthetical: it now precedes BOTH branches, so it
    # must read as a label for what follows rather than dangle above it.
    # #932: the step goes on the session's heartbeat record first (a no-op in an
    # attended session, and never a failure), so a launcher that sees the header
    # can already read which step it is; the wrapping line follows the header.
    heartbeat_note dispatch "v1 $project $active $cur $name"
    echo "dispatch: $project/$active — step $cur ($name), $_backing"
    dispatch_wrap_line "$project"
    if [[ "$_backing" == script-backed ]]; then
      # Script-backed step: exec it. The script marks the checkbox and logs.
      # When chaining (and not at the target), suppress the script's
      # "Would you like to continue on to /devagent:X?" question so the
      # dispatcher's loop can run the next step without operator input.
      local chain_intends_continue=0
      if (( auto == 1 )) || [[ -n "$through" ]]; then
        if [[ -z "$through" || "$name" != "$through" ]]; then
          chain_intends_continue=1
        fi
      fi
      # Notes travel via the NOTE env var — the protocol the dispatched
      # workflow scripts already read (${NOTE:+...}). Passing the note
      # positionally as `-- "$note"` would land in the script's $2, which
      # every script parses as the issue arg (#123). NOTE="$note" is one
      # token regardless of spaces; empty when no note (downstream-safe).
      # #962: the step's status is captured, not left to set -e, so a step that
      # asked or held stops here first; a failing step otherwise still returns
      # its own status, as before. #1244: it also keeps that status when the
      # stop is for an unfinished answer or an unreadable record.
      # #884: the step gets the issue this loop drives, or a slot that moved since
      # would send it to another one. An id no script reads back stays out.
      local step_rc=0
      local -a step_args
      read -r -a step_args <<<"$scope"
      if (( chain_intends_continue == 1 )); then
        DEVAGENT_CHAIN_ACTIVE=1 NOTE="$note" "$script_path" "${step_args[@]}" || step_rc=$?
      else
        NOTE="$note" "$script_path" "${step_args[@]}" || step_rc=$?
      fi
      reguard=1
      # #884: from here a bare run is held to its issue as a named one is, since
      # another session may have parked it while the step ran.
      issue_arg="$active"
      question_stop "$name" "$step_rc" || return 0
      (( step_rc == 0 )) || return "$step_rc"
      # #782 (D1): a mergetoall that merged ([x]) passed its own CI gate, which read
      # and printed the line; an auto-skip ([-]) read nothing, so the next step reads.
      if [[ "$name" == mergetoall ]] && (( ci_done == 0 )) \
         && [[ "$(checklist_step_state_by_name "$checklist" mergetoall 2>/dev/null || true)" == x ]]; then
        ci_done=1
      fi
      # #885: mergemr read the PR (and printed its CI line), so this invocation reads
      # no more. It exits 0 on [x], [-] or [?]: [?] is a wait, so the chain stops
      # cleanly here, before the target check and the #558 advance guard (the row
      # did not move, by design). Re-running next re-dispatches it.
      if [[ "$name" == mergemr ]]; then
        ci_done=1
        if [[ "$(checklist_step_state_by_name "$checklist" mergemr 2>/dev/null || true)" == "?" ]]; then
          echo "WAITING at step $cur (mergemr): the PR is not merged yet; state is on disk. Re-check later: /devagent:next $scope$resume_flags"
          return 0
        fi
      fi
      # If chaining and we've reached the target, stop.
      if [[ -n "$through" && "$name" == "$through" ]]; then
        return 0
      fi
      # #558: ADVANCE GUARD. The loop assumes a script step marks its own row,
      # so a step that exits 0 WITHOUT marking makes the next iteration
      # re-dispatch the same row — an unbounded loop with no cap (observed:
      # commit.sh marking a renumbered row on an older checklist re-ran
      # thousands of times, writing a log line each pass). Re-read the current
      # step; if the dispatched script left it unchanged, stop loudly instead
      # of spinning. Failing here is always better than a runaway: the step
      # either genuinely did nothing, or marked the WRONG row.
      local after
      after="$(checklist_current_step "$checklist" 2>/dev/null || true)"
      if [[ "$after" == "$cur" ]]; then
        die "step $cur ($name) exited 0 but did not mark itself — refusing to re-dispatch (would loop). Its script may have marked a different row: on a checklist predating the #558 renumber, migrate with scripts/migrate-checklist-numbering.sh or run /devagent:revise $scope to start a fresh revision."
      fi
      # Loop: re-read checklist and advance. The chain is now a continued one.
      (( chaining == 1 )) && chained=1
      continue
    else
      # Skill-backed step: hand back to the model.
      # #578, #884: both emissions carry the RESOLVED project and issue, on the
      # [project] [issue] positionals the step commands accept. A command emitted
      # without its scope re-resolves GLOBAL state at fire time (pothole
      # Issue-559). CANNOT ENFORCE: nothing here can tell whether the model
      # actually invoked the tokens — a dropped token silently restores the old
      # behavior, and the identification line above is the only trace.
      echo "→ Run /devagent:$name $scope"
      # If chaining is in effect, emit a CHAIN: marker (Plan 6 convention)
      # so the model knows to re-invoke /devagent:next after the skill
      # completes, continuing the chain until the through-target or a
      # checkpoint (stuck/blocked/permission gate). The skill itself is
      # responsible for marking the step done on success; this script's
      # next invocation re-reads the checklist and advances.
      if (( auto == 1 )) || [[ -n "$through" ]]; then
        local chain_cmd="/devagent:next $scope"
        (( auto == 1 )) && chain_cmd+=" --auto"
        [[ -n "$through" ]] && chain_cmd+=" --through $through"
        (( breaks_on == 0 )) && chain_cmd+=" --no-breaks"
        echo "CHAIN: $chain_cmd --chained"
      fi
      return 0
    fi
  done
}

main "$@"
