#!/usr/bin/env bash
# scripts/capture/crrf-run.sh — what crrf's follow-up mode (#928) reads from
# disk, so that nothing it decides rests on a session's memory.
#
#   crrf-run.sh <project> status --capture <slug>
#   crrf-run.sh <project> save --capture <slug>
#   crrf-run.sh <project> file --capture <slug>
#
# `status` reads only. It prints these lines, always all, in this order, `-`
# for none; of a filed capture only dir, number, state and next are read:
#   dir=       the capture's directory
#   runs=      N of the last revisions/r<N>/redteam.md
#   allowed=   3 + the operator's grants (grants.log)
#   verdict=   ship | revise | split | none, of the last saved run
#   reviewed=  current | stale: that run read this draft, or an earlier text
#   answer=    <NN> <option> r<run> new|acted, the newest done answer; the
#              option is (none) for a text, the run `-` for a question with none
#   settled=   the cases that go-on, more or fixed settled at the last saved
#              run, comma-separated; else no. An answer to no-option settles the
#              case of the question that was answered in words
#   target=    origin | fork | none
#   number=    issue_num of filed.toml
#   record=    the waiting question's path, else the newest answer's
#   cause=     the denylist-* cause that the waiting question names, or that one
#              answered in words named and nothing has settled since
#   case=      with next=hold, why
#   state=     filed | dropped | held | due, for the caller
#   next=      the first of these rows that applies:
#     filed      filed.toml has a number
#     (exit 3)   something that decides cannot be read, or a run is missing
#     wait       a question is open, or its answer is unfinished; then stderr
#                has the line that finishes it
#     dropped    the newest answer is `drop`, acted on or not
#     by-hand    the newest answer is `by-hand`, acted on or not
#     stop       the newest answer is `stop`, not acted on
#     save       redteam.md is stamped and is not the last saved run, and a run
#                is left
#     hold       filing-unknown: .pending and no filed.toml
#     hold       no-target: no tracker to file to
#     hold       no-option: an answer in words, or an option not the mode's
#     hold       epic: the draft's title starts `Epic: `
#     hold       no-ship-verdict: a run past the allowed ones, saved or not. A
#                run that nobody granted never counts, and never files
#     write      no run yet, and the template's Blocked by: line is still there
#     review     no run yet; or the draft changed since the last run, or that
#                run has no readable verdict, and a run is left
#     revise     the verdict is revise, a run is left; or split, a run is left,
#                settled by go-on or more; or ship, answered by `more`
#     hold       split-verdict: split, not settled or no run left
#     hold       no-ship-verdict: anything but ship on this text, no run left
#     file       ship, on this very text
#
# `save` copies a finished run to the next revisions/r<N>/redteam.md, marks a
# go-on, more or fixed not acted on yet as acted (it led to this run), and
# prints r<N>. Called again it prints the same r<N> and writes nothing. A report
# that is not saved is counted only when next is `save`; else exit 5.
#
# `file` works `next` out again and, unless it is `file`, makes no call. Else it
# marks the newest answer as acted on, calls file.sh once, never with --yes, and
# prints what the call left on disk:
#   result=    filed; refused; or unknown: the issue may exist (.pending is
#              left, or file.sh reported success and filed nothing)
#   number=    issue_num of filed.toml, or -
#   exit=      file.sh's exit
#   causes=    the leak gate's causes, comma-separated, from file.sh's
#              leak-held line, or -
# The backend, the repo and the push_mr gate are the project's configured ones,
# not those that the session exports. Two exports still count, as for file.sh:
# DEVAGENT_ISSUE_BACKEND_DIR, where the backend scripts are, and the JIRA
# project key (spec section 6.5 names it). file.sh's output goes to stderr.
#
# Exits: 0 done (`file`: filed) · 2 usage · 3 cannot tell, or cannot write (the
# reason on stderr, nothing on stdout) · 5 `save`: no run to count now; `file`: not
# to be filed now · 6 `file`: not filed · 9, 10 the trust entry check of `save`
# and `file`. `status` makes no such check. Two runs on one capture at a time
# are the caller's to prevent.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# post-gate.sh brings paths, io, config, trust and permission with it, and the
# hash and the report reader that the leak gate itself uses.
# shellcheck source=scripts/lib/post-gate.sh
source "${SCRIPT_DIR}/../lib/post-gate.sh"
# shellcheck source=scripts/lib/issue-source.sh
source "${SCRIPT_DIR}/../lib/issue-source.sh"
# shellcheck source=scripts/lib/checklist.sh
source "${SCRIPT_DIR}/../lib/checklist.sh"
# shellcheck source=scripts/lib/question-actions.sh
source "${SCRIPT_DIR}/../lib/question-actions.sh"
# shellcheck source=scripts/capture/lib/draft.sh
source "${SCRIPT_DIR}/lib/draft.sh"

RUN_CAP=3

usage() {
  echo 'usage: crrf-run.sh <project> <status|save|file> --capture <slug>' >&2
  exit 2
}
# stop <reason>: cannot tell, or cannot write.
stop() { printf 'crrf-run.sh: %s\n' "$1" >&2; exit 3; }

# Every function below sets globals: call it bare, never inside $( … ).

# filed_number: NUMBER, from filed.toml; 1 when none can be read there.
filed_number() {
  NUMBER="$(_config_toml get "${dir}/filed.toml" issue_num 2>/dev/null)" || NUMBER=""
  NUMBER="${NUMBER//$'\r'/}"
  [[ -n "${NUMBER}" ]]
}

# read_questions: WAITING, the record that waits on the operator, with CAUSE;
# and what read_answer sets, of the newest done answer. read_runs comes first;
# decide has set what they are with no question.
read_questions() {
  local list row held
  question_present "${dir}" || return 0
  list="$(question_list "${dir}")" || stop "cannot list the questions of ${dir}"
  # A STUCK that is no question, or a record that cannot be read, is never
  # "waiting": no answer would clear it.
  ! _question_stray_stuck "${dir}" "${list}" || stop "${dir}/STUCK is no question that can be read"
  while IFS= read -r row; do
    [[ -n "${row}" ]] || continue
    _question_row_in "${row}"
    if [[ "${_QF_ROW[0]}" != "done" ]]; then
      question_state "${_QF_ROW[4]}" >/dev/null || stop "cannot read ${_QF_ROW[4]}"
      [[ -z "${WAITING}" ]] || continue
      WAITING="${_QF_ROW[4]}"
      [[ "${_QF_ROW[0]}" != unfinished ]] || printf 'crrf-run.sh: an answer is unfinished; finish it: %s\n' \
        "$(question_finish_line "${project}" "--capture ${slug}" "${_QF_ROW[1]}")" >&2
    elif [[ "${_QF_ROW[2]}" == crrf && "${_QF_ROW[4]##*/}" != STUCK ]]; then
      read_answer "${_QF_ROW[1]}" "${_QF_ROW[4]}"
    fi
  done <<<"${list}"
  held="${IN_WORDS}"
  [[ -z "${WAITING}" ]] || { case_of "${WAITING}"; held="${CASE_OF}"; }
  [[ "${held}" != denylist-* ]] || CAUSE="${held}"
}

# case_of <record>: CASE_OF, the case that its reason ends in, or "". The
# no-option question stands for the one that was answered in words.
case_of() {
  CASE_OF="$(question_reason "$1")"
  if [[ "${CASE_OF}" =~ :\ ([a-z-]+)$ ]]; then CASE_OF="${BASH_REMATCH[1]}"; else CASE_OF=""; fi
  [[ "${CASE_OF}" != no-option ]] || CASE_OF="${IN_WORDS:-no-option}"
}

# read_answer <NN> <record>: one done answer, oldest first: ANS_NN, ANS_PATH,
# ANS_OPT, ANS_RUN (r<N> or -), ANS_ACTED (new|acted) and ANS_GOES=1 for one that
# lets the mode go on. SETTLED grows by the case it settles at the last saved
# run; IN_WORDS is the case it leaves open, answered by no option of the mode.
read_answer() {
  local row
  ANS_NN="$1" ANS_PATH="$2" ANS_RUN="-" ANS_ACTED=new ANS_GOES=0
  ANS_OPT="$(question_answer_value "${ANS_PATH}" Option)"
  ANS_OPT="${ANS_OPT:-(none)}"
  [[ "${ANS_OPT}" == "(none)" || "${ANS_OPT}" =~ ^[a-z0-9][a-z0-9-]{0,31}$ ]] \
    || stop "the answer in ${ANS_PATH} names no option id"
  row="$(question_step_row "${ANS_PATH}")" || row=""
  [[ ! "${row}" =~ [[:space:]](r[0-9]+)$ ]] || ANS_RUN="${BASH_REMATCH[1]}"
  [[ -z "$(question_answer_value "${ANS_PATH}" Acted)" ]] || ANS_ACTED=acted
  case_of "$2"
  IN_WORDS=""
  case "${ANS_OPT}" in
    go-on | more | fixed) ANS_GOES=1 ;;
    drop | by-hand | stop) return 0 ;;
    *) IN_WORDS="${CASE_OF}"; return 0 ;;
  esac
  [[ "${ANS_RUN}" == "r${RUNS}" && -n "${CASE_OF}" && ",${SETTLED}," != *",${CASE_OF},"* ]] || return 0
  SETTLED="${SETTLED:+${SETTLED},}${CASE_OF}"
}

# read_verdict <report>: VERDICT. `none` is every report that gives no single
# one: no such line, two that differ, no one plain Blocking count, or ship
# beside a count that is not 0. After the word the line ends, or goes on with a
# full stop, a bracket or a dash: `ship/revise` and `ship or revise` give none.
read_verdict() {
  local LC_ALL=C line seen="" re='^(\*\*)?Verdict:(\*\*)? *(ship|revise|split)(.*)$'
  VERDICT=none
  _pg_review_read "$1" || return 0
  while IFS= read -r line || [[ -n "${line}" ]]; do
    line="${line%$'\r'}"
    [[ "${line}" =~ ${re} ]] || continue
    [[ -z "${seen}" || "${seen}" == "${BASH_REMATCH[3]}" ]] || return 0
    seen="${BASH_REMATCH[3]}"
    line="${BASH_REMATCH[4]#\*\*}"
    case "${line}" in
      .* | " ("* | " - "* | " – "* | " — "*) ;;
      *) [[ -z "${line//[[:space:]]/}" ]] || return 0 ;;
    esac
  done < "$1"
  [[ "${seen}" != ship || "${PG_REVIEW_N}" == 0 ]] || return 0
  VERDICT="${seen:-none}"
}

# read_runs: RUNS, VERDICT and REVIEWED of the last saved report, and UNSAVED=1
# when redteam.md is a finished run that is not saved.
read_runs() {
  local f n count=0 root="${dir}/redteam.md" last="" hash
  RUNS=0
  for f in "${dir}/revisions"/r*/redteam.md; do
    [[ -e "${f}" || -L "${f}" ]] || continue
    n="${f%/redteam.md}" n="${n##*/r}"
    [[ "${n}" =~ ^[1-9][0-9]{0,8}$ ]] || continue
    [[ -f "${f}" && -r "${f}" ]] || stop "cannot read ${f}"
    count=$((count + 1))
    if (( n > RUNS )); then RUNS="${n}" last="${f}"; fi
  done
  (( count == RUNS )) || stop "${dir}/revisions has a run missing: ${count} saved, the last is r${RUNS}"
  if [[ -e "${root}" || -L "${root}" ]]; then
    [[ -f "${root}" && -r "${root}" ]] || stop "cannot read ${root}"
    if _pg_review_read "${root}" && ! { [[ -n "${last}" ]] && cmp -s -- "${root}" "${last}"; }; then UNSAVED=1; fi
  fi
  [[ -n "${last}" ]] || return 0
  hash="$(post_gate_hash --draft "${dir}/draft.md")" || stop "cannot read ${dir}/draft.md"
  read_verdict "${last}"
  REVIEWED=stale
  [[ "${PG_REVIEW_SHA}" != "${hash}" ]] || REVIEWED=current
}

# read_target: TARGET. A fork project files to its fork or nowhere; any other
# by #1099's rule, to a tracker that is configured.
read_target() {
  local fork_first rc=0
  TARGET=none
  # In a subshell: a fork_only project with no code fork ends it.
  fork_first="$(config_code_target_repo "${project}" && printf '%s' "${CODE_FORK_FIRST}")" \
    || stop "cannot tell where ${project} files"
  if [[ "${fork_first}" == true ]]; then
    ISRC_DEFAULT=fork
  else
    issue_source_default "${project}" || rc=$?
    if (( rc )); then
      (( rc == 1 )) || stop "${ISRC_ERR}"
      printf 'crrf-run.sh: %s\n' "${ISRC_ERR}" >&2
      return 0
    fi
  fi
  issue_source_configured "${project}" "${ISRC_DEFAULT}" || rc=$?
  (( rc <= 1 )) || stop "cannot read the trackers of ${project} in config.toml"
  (( rc )) || TARGET="${ISRC_DEFAULT}"
}

# decide: NEXT and CASE, by the rows of the header.
decide() {
  local grants here="" left=0
  NEXT="" CASE="-" SETTLED="" IN_WORDS="" TARGET="-" NUMBER="" RUNS="-" ALLOWED="-" VERDICT="-" REVIEWED="-" UNSAVED=0
  WAITING="" CAUSE="" ANS_NN="" ANS_OPT="" ANS_RUN="-" ANS_ACTED="" ANS_GOES=0 ANS_PATH=""
  if [[ -e "${dir}/filed.toml" || -L "${dir}/filed.toml" ]]; then
    filed_number || stop "no issue_num can be read from ${dir}/filed.toml"
    NEXT=filed
    return 0
  fi
  [[ -f "${dir}/draft.md" && -r "${dir}/draft.md" ]] || stop "cannot read ${dir}/draft.md"
  read_runs
  read_questions
  grants="$(question_grant_total "${dir}" crrf)" || stop "cannot read ${dir}/grants.log"
  ALLOWED=$((RUN_CAP + grants))
  (( RUNS >= ALLOWED )) || left=1
  read_target
  [[ "${ANS_RUN}" != "r${RUNS}" ]] || here="${ANS_OPT}"

  if [[ -n "${WAITING}" ]]; then NEXT="wait"
  elif [[ "${ANS_OPT}" == drop ]]; then NEXT=dropped
  elif [[ "${ANS_OPT}" == by-hand ]]; then NEXT=by-hand
  elif [[ "${ANS_OPT} ${ANS_ACTED}" == "stop new" ]]; then NEXT=stop
  elif (( UNSAVED && left )); then NEXT=save
  elif [[ -e "${dir}/.pending" ]]; then NEXT=hold CASE=filing-unknown
  elif [[ "${TARGET}" == none ]]; then NEXT=hold CASE=no-target
  elif [[ "${ANS_ACTED} ${ANS_GOES}" == "new 0" ]]; then NEXT=hold CASE=no-option
  elif [[ "$(devagent_draft_h1 "${dir}/draft.md")" == "Epic: "* ]]; then NEXT=hold CASE=epic
  elif (( UNSAVED || RUNS > ALLOWED )); then NEXT=hold CASE=no-ship-verdict
  elif (( RUNS == 0 )); then
    NEXT=review
    ! LC_ALL=C grep -q '^Blocked by: <none, or a list' "${dir}/draft.md" || NEXT="write"
  elif [[ "${REVIEWED} ${VERDICT}" == "current ship" ]]; then
    NEXT="file"
    [[ "${here}" != more ]] || NEXT=revise
  elif [[ "${REVIEWED} ${VERDICT}" == "current split" ]]; then
    if (( left )) && [[ "${here}" == go-on || "${here}" == more ]]; then NEXT=revise; else NEXT=hold CASE=split-verdict; fi
  elif (( ! left )); then NEXT=hold CASE=no-ship-verdict
  elif [[ "${REVIEWED} ${VERDICT}" == "current revise" ]]; then NEXT=revise
  else NEXT=review
  fi
}

print_status() {
  local answer="-" state=due
  [[ -z "${ANS_NN}" ]] || answer="${ANS_NN} ${ANS_OPT} ${ANS_RUN} ${ANS_ACTED}"
  case "${NEXT}" in
    filed | dropped) state="${NEXT}" ;;
    wait | by-hand | stop) state=held ;;
  esac
  printf '%s\n' "dir=${dir}" "runs=${RUNS}" "allowed=${ALLOWED}" "verdict=${VERDICT}" "reviewed=${REVIEWED}" \
    "answer=${answer}" "settled=${SETTLED:-no}" "target=${TARGET}" "number=${NUMBER:--}" \
    "record=${WAITING:-${ANS_PATH:--}}" "cause=${CAUSE:--}" "case=${CASE}" "state=${state}" "next=${NEXT}"
}

# mark_acted: the newest answer is acted on, unless it already is.
mark_acted() {
  [[ "${ANS_ACTED}" == new ]] || return 0
  answer_acted --capture "${dir}" "${ANS_NN}" || stop "cannot record that question ${ANS_NN} was acted on: ${ANS_PATH}"
}

# save_run: RUNS grows by one. The answer is marked first: a run that ends
# between the two still finds the report unsaved.
save_run() {
  local to="${dir}/revisions/r$((RUNS + 1))"
  (( ! ANS_GOES )) || mark_acted
  mkdir -p -- "${to}" || stop "cannot write ${to}"
  pg_tmp "${to}/redteam.md.XXXXXX" || stop "cannot write ${to}"
  cp -p -- "${dir}/redteam.md" "${PG_TMP}" || stop "cannot write ${to}"
  mv -f -- "${PG_TMP}" "${to}/redteam.md" || stop "cannot write ${to}/redteam.md"
  RUNS=$((RUNS + 1))
}

# ---- argv --------------------------------------------------------------------
[[ $# -eq 4 && "$3" == --capture ]] || usage
project="$1" verb="$2" slug="$4"
case "${verb}" in status | save | file) ;; *) usage ;; esac
if ! config_is_project "${project}"; then
  cfg="$(config_path)"
  [[ ! -e "${cfg}" ]] || _config_toml validate "${cfg}" >/dev/null 2>&1 || stop "cannot read ${cfg}; run /devagent:doctor"
  usage
fi
rc=0
dir="$(question_capture_dir "${project}" "${slug}")" || rc=$?
(( rc != 2 )) || usage
(( rc == 0 )) || stop "cannot resolve the devDoc of ${project}"

if [[ "${verb}" == status ]]; then
  decide
  print_status
  exit 0
fi

trust_entry_check "capture/crrf-run" "${project}"
trap pg_cleanup EXIT
decide

if [[ "${verb}" == save ]]; then
  if (( UNSAVED )); then
    if [[ "${NEXT}" != save ]]; then
      echo "crrf-run.sh: redteam.md is not counted: next=${NEXT}, ${RUNS} saved, ${ALLOWED} allowed" >&2
      exit 5
    fi
    save_run
  fi
  if [[ "${NEXT}" == filed ]] || (( RUNS == 0 )); then
    echo "crrf-run.sh: no finished red-team run to save in ${dir}" >&2
    exit 5
  fi
  echo "r${RUNS}"
  exit 0
fi

# ---- file --------------------------------------------------------------------
if [[ "${NEXT}" != file ]]; then
  echo "crrf-run.sh: ${slug} is not to be filed now: next=${NEXT}, case=${CASE}" >&2
  exit 5
fi
mark_acted
pg_tmp "${TMPDIR:-/tmp}/devagent-crrf.XXXXXX" || stop "no temporary file; nothing was filed"
err="${PG_TMP}"
# file.sh reads its gate and its tracker from the environment first, so both are
# set from the config here. A trust policy's own gate still replaces this one.
rc=0
env -u DEVAGENT_ISSUE_BACKEND -u DEVAGENT_REPO_ORIGIN -u DEVAGENT_REPO_FORK \
  DEVAGENT_DEVDOC_DIR="${dir%/Captures/*}" DEVAGENT_PROJECT="${project}" \
  DEVAGENT_PERMISSION_PUSH_MR="$(permission_value "${project}" push_mr)" \
  bash "${SCRIPT_DIR}/file.sh" --slug "${slug}" --target "${TARGET}" >&2 2>"${err}" || rc=$?
cat -- "${err}" >&2

causes="-"
if (( rc == $(trust_exit_code leak-held) )); then
  line="$(LC_ALL=C sed -n "s/^file\.sh: leak-held: capture .* was not filed: //p" "${err}")"
  causes="${line//, /,}"
fi
# Disk decides, not the exit: a filing that wrote its number is done, and one
# that left .pending may have made the issue.
result=refused
if [[ -e "${dir}/filed.toml" ]] && filed_number; then
  result=filed
elif [[ -e "${dir}/.pending" || -e "${dir}/filed.toml" || "${rc}" -eq 0 ]]; then
  result=unknown
fi
printf '%s\n' "result=${result}" "number=${NUMBER:--}" "exit=${rc}" "causes=${causes:--}"
[[ "${result}" == filed ]] || exit 6
