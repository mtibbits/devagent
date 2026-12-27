#!/usr/bin/env bash
# hooks/lib/rehydrate.sh — #1279: the SessionStart hook's in-process renderer.
# rehydrate_render reproduces `bash scripts/where.sh <project>`'s stdout with bash
# builtins and ONE python3 start (`_toml.py where-read`, every TOML read the report
# needs), so a session starts within its budget on Git Bash. Any input it does not
# fully understand makes it DEFER: the hook then runs where.sh exactly as before.
# Nothing is kept between runs.
#
#   rehydrate_render <project> <plugin-root>   (sourced; a setter; never exits,
#                                               never writes stdout)
#     rc 0  RH_OUT = where.sh's stdout, trailing LFs stripped
#     rc 1  defer: the caller runs where.sh
#     rc 2  own error (python3 rc not 0/4, a record set that is not the six
#           records in order): the caller prints nothing
#
# Processes: the one $(python3 … where-read …); no other external program, no other
# $( … ), no pipe, no here-string.
#
# The readers are the library's (#1290): it sources <root>/scripts/lib/checklist.sh and
# question-actions.sh and calls the cores where.sh's functions print from, on lines
# _rh_load read, so each file is opened once per render. Only where.sh's layout and
# the devdoc_dir expansion (project_devdoc_dir, expand_tilde) are repeated here: change
# those with where.sh. tests/session-rehydrate-equiv.bats compares the two at run time.
#
# DEFER (rc 1), the full list: D1 DEVAGENT_TEST_DEVDOC set. D2 DEVAGENT_ACTIVE_ISSUE
# holds a character outside [A-Za-z0-9_-]. D3 where-read rc 4, or another project
# echoed. D4 devdoc_dir needed but absent, empty or ~user. D5 an active issue with
# no issue dir, or checklist.md not a regular file. D6 a file _rh_load refuses (the
# active checklist, a STUCK, a question record, a parked checklist read for a held:
# mark): not readable, no LF at its end, a NUL, or, in a UTF-8 locale, a line that
# ends inside a UTF-8 character (a bash whose `read` takes the LF for the rest of it).
# D7 a `questions` entry that is not a readable, searchable directory; a STUCK that
# exists or dangles and is not a regular file; a questions/*.md entry that is not a
# readable regular file or whose name holds TAB or LF. D8 where.sh's exit sites (B9):
# config_require_project (D3), no issue dir or checklist.md (D5), no step rows, the
# current row's state or name not found, the next row's name not found, _report_stall's
# sed (an unreadable STUCK, D6). Errexit is off where where.sh calls
# _next_stops (under `if !`), question_report_parked (under `||`) and
# checklist_describe_row (an argument's $( … )): no exit there.
# Also a missing borrowed name or bash < 4.4 (B4). D9 and D10, a long step number and
# a non-ASCII glyph, deferred while there were two readers to disagree on them.

_rh_line() { RH_OUT+="$1"$'\n'; }

# _rh_load <file>: the library's loader (_lines_loader's contract: _LN_RAW, _LN_TEXT)
# over one open of <file>; 2 = defer (D6). The lines stay under the file's path for the
# rest of the render, so a second request opens nothing.
_rh_load() {
  local _f="$1" _i _l _wide=0 _x=$'\xc3\xa9'
  for _i in "${!_RH_PATHS[@]}"; do
    [[ ${_RH_PATHS[_i]} == "$_f" ]] || continue
    _rh_names "$_i"
    return 0
  done
  (( ${#_x} != 1 )) || _wide=1
  local LC_ALL=C
  [[ -f $_f && -r $_f ]] || return 2
  _i=${#_RH_PATHS[@]}
  mapfile "_RH_R$_i" 2>/dev/null < "$_f" || return 2
  local -n _a="_RH_R$_i"
  for _l in "${_a[@]}"; do
    [[ $_l == *$'\n' ]] || return 2      # no final LF, or a NUL cut the line
    (( _wide )) || continue
    case $_l in
      *[$'\xc2'-$'\xf4']$'\n' | *[$'\xe0'-$'\xf4'][$'\x80'-$'\xbf']$'\n' \
        | *[$'\xf0'-$'\xf4'][$'\x80'-$'\xbf'][$'\x80'-$'\xbf']$'\n') return 2 ;;
    esac
  done
  _a=("${_a[@]%$'\n'}")
  (( ! _LINES_TEXT_MODE )) || _lines_text_into "_RH_R$_i" "_RH_T$_i"
  _RH_PATHS[_i]=$_f
  _rh_names "$_i"
}
_rh_names() {
  _LN_RAW=_RH_R$1 _LN_TEXT=_RH_R$1
  (( ! _LINES_TEXT_MODE )) || _LN_TEXT=_RH_T$1
}

# _rh_step_field <n>: _CL_GLYPH and _CL_NAME of step <n>'s row in the active checklist
# (_RH_CK); 1 = not found (where.sh exits).
_rh_step_field() {
  _checklist_scope_in "$_RH_CK" "$1" num
  _checklist_find_in "$_RH_CK" "$_CL_START" num "$1"
}

# _rh_question_report <project> <issue> <dir>: _QR_OUT, question_report's lines indented
# by two; 1 = defer (D6, D7: the list itself refuses a `questions` it cannot read).
_rh_question_report() {
  local _d="$3" _f
  if [[ -e $_d/STUCK || -L $_d/STUCK ]]; then
    [[ -f $_d/STUCK && -r $_d/STUCK ]] || return 1
  fi
  for _f in "$_d/questions"/*.md; do
    [[ -e $_f || -L $_f ]] || continue
    [[ -f $_f && -r $_f ]] || return 1
    case ${_f##*/} in *$'\t'*|*$'\n'*) return 1 ;; esac
  done
  _question_report_into issue "$1" "$2" "$_d" "  " _rh_load || return 1
}

# _rh_report_questions <project> <issue> <dir>: `Questions:` and the report,
# trailing LFs stripped as $(question_report …) strips them; 1 = defer.
_rh_report_questions() {
  local _rep
  question_present "$3" || return 0
  _rh_question_report "$1" "$2" "$3" || return 1
  _rep=$_QR_OUT
  while [[ $_rep == *$'\n' ]]; do _rep=${_rep%$'\n'}; done
  [[ -z $_rep ]] || RH_OUT+="Questions:"$'\n'"$_rep"$'\n'
  return 0
}

# _rh_next_stops <dir> <step>: 0 stop, 1 go on. <dir> is the active issue's, whose
# questions _rh_report_questions has just listed (_QL_ROWS) and whose STUCK's kind is
# _rh_report_active's _RH_ASQ.
_rh_next_stops() {
  question_present "$1" || return 1
  (( ! _RH_ASQ )) || return 0
  _question_unfinished_in _QL_ROWS "$2"
  [[ -n $_QU_STATE ]]
}

# _rh_report_stall [<row>]: where.sh's STUCK: section for the active issue's STUCK; its
# lines are _RH_AS's, the text view, because where.sh prints them through sed.
_rh_report_stall() {
  local _l
  local -n _s="$_RH_AS"
  _rh_line ""
  _rh_line "STUCK:"
  [[ -z ${1:-} ]] || _rh_line "  [!] $1"
  for _l in "${_s[@]}"; do _rh_line "  $_l"; done
  _rh_line ""
  _rh_line "Run /devagent:unstuck to clear."
}

# _rh_devdoc: _RH_DEVDOC = the devdoc_dir record, `~`/`~/` expanded with $HOME
# and trailing LFs stripped; 1 when where.sh cannot resolve it or ~user (D4).
_rh_devdoc() {
  local _v
  _RH_DEVDOC=''
  (( _RH_DD_RC == 0 )) || return 1
  _v=$_RH_DD_TXT
  # shellcheck disable=SC2088  # a case pattern matching a literal leading ~
  case $_v in
    "~"|"~/"*) [[ -n ${HOME+x} ]] || return 1; _v="${_v/#\~/$HOME}" ;;
    "~"*) return 1 ;;
  esac
  while [[ $_v == *$'\n' ]]; do _v=${_v%$'\n'}; done
  [[ -n $_v ]] || return 1
  _RH_DEVDOC=$_v
}

# _rh_report_parked <project>: `Parked: a,b` and each parked issue's report; 1 = defer.
_rh_report_parked() {
  local _joined _is _d
  (( ${#_RH_PARKED[@]} )) || return 0
  printf -v _joined '%s,' "${_RH_PARKED[@]}"
  _rh_line "Parked: ${_joined%,}"
  _rh_devdoc || return 1
  for _is in "${_RH_PARKED[@]}"; do
    _d="${_RH_DEVDOC%/}/$_is"
    question_present "$_d" || continue
    _rh_question_report "$1" "$_is" "$_d" || return 1
    RH_OUT+=$_QR_OUT
  done
  return 0
}

# _rh_text_rec <field>: `1` or `0<TAB><text>` → _RH_TRC, _RH_TTXT; 1 = malformed.
_rh_text_rec() {
  case $1 in
    1) _RH_TRC=1 _RH_TTXT='' ;;
    0$'\t'*) _RH_TRC=0 _RH_TTXT=${1#0$'\t'} ;;
    *) return 1 ;;
  esac
}

rehydrate_render() {
  local project="${1:-}" root="${2:-}" pin="${DEVAGENT_ACTIVE_ISSUE:-}"
  local st recs rc=0 l rest sstate a_rc a_txt i_rc i_txt active='' idir=''
  local -a recl=()
  RH_OUT='' _RH_PATHS=()
  (( ${BASH_VERSINFO[0]:-0} * 100 + ${BASH_VERSINFO[1]:-0} >= 404 )) || return 1   # local -n
  [[ -n $project && -n $root ]] || return 2
  [[ -z ${DEVAGENT_TEST_DEVDOC:-} ]] || return 1                 # D1
  case $pin in *[!A-Za-z0-9_-]*) return 1 ;; esac                # D2
  # shellcheck source=/dev/null
  source "$root/scripts/lib/checklist.sh" 2>/dev/null || return 1
  # shellcheck source=/dev/null
  source "$root/scripts/lib/question-actions.sh" 2>/dev/null || return 1
  declare -F _lines_text_into _checklist_active_in _checklist_scope_in _checklist_find_in \
    _checklist_next_in _checklist_glyph_in _checklist_describe_in _stuck_kind_into \
    _question_scan _question_unfinished_in _question_report_into question_present \
    _hook_home_set > /dev/null || return 1
  [[ -n ${_LINES_TEXT_MODE:-} ]] || return 1

  _hook_home_set
  st="$HOOK_HOME/state/$project.toml"
  [[ -f $st ]] || st=-
  recs=$(python3 "$root/scripts/lib/_toml.py" where-read "$HOOK_HOME/config.toml" "$project" "$st" 2>/dev/null) || rc=$?
  case $rc in 0) ;; 4) return 1 ;; *) return 2 ;; esac           # D3: rc 4

  while [[ -n $recs ]]; do
    l=${recs%%$'\n'*}
    if [[ $recs == *$'\n'* ]]; then recs=${recs#*$'\n'}; else recs=''; fi
    recl+=("$l")
  done
  (( ${#recl[@]} == 6 )) || return 2
  [[ ${recl[0]} == project$'\t'* && ${recl[1]} == devdoc$'\t'* && ${recl[2]} == state$'\t'* \
    && ${recl[3]} == active$'\t'* && ${recl[4]} == issue_dir$'\t'* ]] || return 2
  [[ ${recl[5]} == parked || ${recl[5]} == parked$'\t'* ]] || return 2
  [[ ${recl[0]#*$'\t'} == "$project" ]] || return 1              # D3: U7
  _rh_text_rec "${recl[1]#*$'\t'}" || return 2
  _RH_DD_RC=$_RH_TRC _RH_DD_TXT=$_RH_TTXT
  sstate=${recl[2]#*$'\t'}
  case $sstate in none|ok|bad) ;; *) return 2 ;; esac
  _rh_text_rec "${recl[3]#*$'\t'}" || return 2
  a_rc=$_RH_TRC a_txt=$_RH_TTXT
  _rh_text_rec "${recl[4]#*$'\t'}" || return 2
  i_rc=$_RH_TRC i_txt=$_RH_TTXT
  _RH_PARKED=()
  rest=${recl[5]}
  while [[ $rest == *$'\t'* ]]; do
    rest=${rest#*$'\t'}
    l=${rest%%$'\t'*}
    [[ -n $l ]] || return 2
    _RH_PARKED+=("$l")
  done

  # The active issue and its directory: the pin and issue_dir_for, else the state
  # records (state bad/none: empty; a pinned session keeps its pin).
  if [[ -n $pin ]]; then
    active=$pin
    if _rh_devdoc; then idir="${_RH_DEVDOC%/}/$active"; fi
  elif [[ $sstate == ok ]]; then
    (( a_rc != 0 )) || active=$a_txt
    (( i_rc != 0 )) || idir=$i_txt
  fi

  _rh_line "Project: $project"
  if [[ -z $active || $active == null ]]; then
    _rh_line "Active issue: (none)"
    _rh_line "No active issue. Use /devagent:resume <issue> or /devagent:pull to begin."
  else
    _rh_report_active "$project" "$active" "$idir" || return 1
  fi
  _rh_report_parked "$project" || return 1
  while [[ $RH_OUT == *$'\n' ]]; do RH_OUT=${RH_OUT%$'\n'}; done
  return 0
}

# _rh_report_active <project> <issue> <dir>: where.sh's report on the active
# issue, from `Active issue:` to before `Parked:`; 1 = defer.
_rh_report_active() {
  local project="$1" active="$2" idir="$3" stall='' cur cur_state cur_name
  _rh_line "Active issue: $active"
  [[ -n $idir ]] || return 1                                     # D5
  [[ -f $idir/checklist.md ]] || return 1                        # D5
  _rh_load "$idir/checklist.md" || return 1                      # D6
  _RH_CK=$_LN_RAW _RH_CT=$_LN_TEXT _RH_AS='' _RH_ASQ=0
  if [[ -e $idir/STUCK || -L $idir/STUCK ]]; then
    [[ -f $idir/STUCK ]] || return 1                             # D7
    _rh_load "$idir/STUCK" || return 1                           # D6
    _RH_AS=$_LN_TEXT
    _stuck_kind_into "$idir" _rh_load || return 1
    if [[ $_CL_KIND == question ]]; then
      _RH_ASQ=1
    else                                                         # checklist_sentinel_stall
      _checklist_glyph_in "$_RH_CK" '!'
      stall=$_CL_FOUND
    fi
  fi

  _checklist_active_in "$_RH_CK"
  if ! _checklist_find_in "$_RH_CK" "$_CL_ACTIVE" open; then
    (( _CL_ROWS )) || return 1                                   # D8: no step rows
    _rh_line "All steps complete."
    _rh_report_questions "$project" "$active" "$idir" || return 1
    [[ -z $stall ]] || _rh_report_stall_row "${stall%%:*}"
    return 0
  fi
  cur=$_CL_NUM
  _rh_step_field "$cur" || return 1                              # D8
  cur_state=$_CL_GLYPH cur_name=$_CL_NAME
  _rh_line "Current step: $cur ($cur_name) [$cur_state]"
  _rh_report_questions "$project" "$active" "$idir" || return 1

  if [[ $cur_state == '!' && -f $idir/STUCK ]]; then
    _rh_report_stall
  elif [[ -n $stall ]]; then
    _rh_report_stall_row "${stall%%:*}"
  else
    _checklist_next_in "$_RH_CK" "$cur"
    if [[ -n $_CL_NEXT ]]; then
      _rh_step_field "$_CL_NEXT" || return 1                     # D8
      _rh_line "Next step: $_CL_NEXT ($_CL_NAME)"
    fi
    if ! _rh_next_stops "$idir" "$cur_name"; then
      _rh_line ""
      _rh_line "Run /devagent:next to execute the next step."
    fi
  fi
  return 0
}

# _rh_report_stall_row <line>: _rh_report_stall with checklist_describe_row's text.
_rh_report_stall_row() {
  _checklist_describe_in "$_RH_CK" "$_RH_CT" "$1" || _CL_ROW=''
  _rh_report_stall "$_CL_ROW"
}
