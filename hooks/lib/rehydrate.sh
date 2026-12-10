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
# $( … ), no pipe, no here-string. It sources <root>/scripts/lib/checklist.sh and
# question-actions.sh for _checklist_line_re, QUESTION_ANSWER_RE, _question_scan and
# question_present (builtins only) and calls no other library function.
#
# TWINS: each _rh_ setter below re-spells a where.sh reader. Change both together;
# tests/session-rehydrate-equiv.bats compares them at run time.
#   _rh_load               (the read guard: regular, readable, NUL-free, LF-ended,
#                          and `while IFS= read -r` agrees with `mapfile -t`)
#   _rh_active_start       _checklist_active_into / _checklist_active_start (checklist.sh)
#   _rh_scope_start        _checklist_scope_into <file> <n> num (checklist.sh)
#   _rh_current_step       checklist_current_step (checklist.sh)
#   _rh_step_field         checklist_step_state + checklist_step_name (checklist.sh)
#   _rh_next_actionable    checklist_next_actionable (checklist.sh)
#   _rh_find_bang          checklist_find_glyph_line <file> '!' (checklist.sh)
#   _rh_stall (inline in   checklist_sentinel_stall (checklist.sh)
#    _rh_report_active)
#   _rh_describe_row       checklist_describe_row (checklist.sh)
#   _rh_header             stuck_header_value, question_reason, question_step_row,
#                          question_step (checklist.sh, question-actions.sh)
#   (Kind in _rh_stall, _rh_question_list, _rh_next_stops)  stuck_kind (checklist.sh)
#   _rh_answer_line        question_answer_line, question_number (question-actions.sh)
#   _rh_question_list      question_list (question-actions.sh)
#   _rh_question_report    question_report, question_finish_line (question-actions.sh)
#   _rh_mark               checklist_active_step_state_by_name +
#                          _checklist_state_by_name_after (checklist.sh)
#   _rh_next_stops         where.sh _next_stops + question_unfinished_record
#   _rh_report_questions   where.sh _report_questions
#   _rh_report_stall       where.sh _report_stall
#   _rh_report_parked      where.sh _report_parked + question_report_parked
#   _rh_devdoc             project_devdoc_dir + config_get_project_field's
#                          expand_tilde (config.sh, paths.sh)
#   rehydrate_render,      where.sh main, with
#   _rh_report_active      config_require_project/config_is_project
#                          (config.sh), active_resolve_issue (active.sh), state_get,
#                          state_list_parked (state.sh), issue_context_dir (active.sh)
#                          and issue_dir_for (config.sh) answered by where-read
#
# DEFER (rc 1), the full list: D1 DEVAGENT_TEST_DEVDOC set. D2 DEVAGENT_ACTIVE_ISSUE
# holds a character outside [A-Za-z0-9_-]. D3 where-read rc 4, or another project
# echoed. D4 devdoc_dir needed but absent, empty or ~user. D5 an active issue with
# no issue dir, or checklist.md not a regular file. D6 a file _rh_load refuses (the
# active checklist, a STUCK, a question record, a parked checklist read for a held:
# mark). D7 a `questions` entry that is not a readable, searchable directory; a STUCK
# that exists or dangles and is not a regular file; a question entry that is not a
# regular file or whose name holds TAB or LF. D9 a step number of 10 or more digits
# (mawk prints 2^31 and up as 2.14748e+09; gawk is exact to 2^53, but which awk
# where.sh gets is the host's). D10 a checklist line starting `- [` with a byte
# >= 0x80. D8 where.sh's exit sites (B9): config_require_project (D3), :103 and
# :105 (D5), :110 (no step rows), :120 and :121 (the current row's state or name not
# found), :140 (the next row's name not found), _report_stall's sed (an unreadable
# STUCK, D6). Errexit is off where
# where.sh calls _next_stops (under `if !`), question_report_parked (under `||`) and
# checklist_describe_row (an argument's $( … )): no exit there.
# Also a missing borrowed name or bash < 4 (B4).

# Row patterns, TAB spelled $'\t' in the bracket (the awk readers' [ \t]).
_RH_RE_ROW=$'^- \\[.\\][ \t]+([0-9]+)\\.'     # find_glyph_line, scope_into num
_RH_RE_SPROW='^- \[.\] +([0-9]+)\.'           # next_actionable: spaces only
_RH_RE_LONG='^- \[.\][[:space:]]+[0-9]{10}'   # D9 guard (any separator either reader takes)

# Git Bash's awk and sed (OSTYPE cygwin or msys) read in text mode: each drops the
# one CR before each LF; Linux and macOS keep it (measured 2026-12-09: sed turns
# `c\r\r\n` into `  c\r\n`; `printf 'ab\r\r\n' | awk '{print length}'` prints 3).
# The twins of awk and sed readers drop that CR too when this is 1; an awk reader's
# own `sub(/\r$/, "")` is then a second strip.
# (Measured on Git Bash only; Cygwin is assumed to read the same way, unverified.)
case ${OSTYPE:-} in cygwin*|msys*) _RH_TEXT_MODE=1 ;; *) _RH_TEXT_MODE=0 ;; esac

_rh_line() { RH_OUT+="$1"$'\n'; }

# _rh_load <path> <array>: the file's lines in <array>; 1 = defer (D6).
_rh_load() {
  local _f="$1" _x _l _i=0 _ref="$2[@]"
  [[ -f $_f && -r $_f ]] || return 1
  if IFS= read -r -d '' _x < "$_f"; then return 1; fi   # rc 0: a NUL ended the read
  [[ -z $_x || $_x == *$'\n' ]] || return 1
  mapfile -t "$2" < "$_f" || return 1
  # Declare, then assign: Git Bash's (Cygwin) bash drops each element's trailing CR
  # from a compound assignment given as a `local -a`/`declare -a` argument.
  local -a _m
  _m=("${!_ref}")
  while IFS= read -r _l; do
    (( _i < ${#_m[@]} )) || return 1
    [[ $_l == "${_m[_i]}" ]] || return 1
    _i=$((_i + 1))
  done < "$_f"
  (( _i == ${#_m[@]} ))
}

# _rh_rows_ok <array>: 1 (defer) on a `- [` line with a byte >= 0x80 (D10) or a
# step number of 10+ digits (D9).
_rh_rows_ok() {
  local LC_ALL=C _ref="$1[@]" _l
  for _l in "${!_ref}"; do
    [[ $_l == '- ['* ]] || continue
    [[ $_l != *[$'\x80'-$'\xff']* ]] || return 1
    [[ ! $_l =~ $_RH_RE_LONG ]] || return 1
  done
  return 0
}

# _rh_active_start <array>: _RH_ACT = the last `## Revision ` line, else 0.
_rh_active_start() {
  local _ref="$1[@]" _l _n=0
  _RH_ACT=0
  for _l in "${!_ref}"; do
    _n=$((_n + 1))
    [[ $_l != '## Revision '* ]] || _RH_ACT=$_n
  done
  return 0
}

# The readers below take the active checklist from _RH_C and its _RH_ACT.

# _rh_scope_start <n>: _RH_START = _RH_ACT when a row after it numbers <n> (string
# equality), else 0.
_rh_scope_start() {
  local _t="$1" _i _n=${#_RH_C[@]}
  _RH_START=0
  (( _RH_ACT > 0 )) || return 0
  for ((_i = _RH_ACT; _i < _n; _i++)); do
    if [[ ${_RH_C[_i]} =~ $_RH_RE_ROW ]] && [[ ${BASH_REMATCH[1]} == "$_t" ]]; then
      _RH_START=$_RH_ACT
      return 0
    fi
  done
  return 0
}

# _rh_current_step: _RH_CUR = the first row after _RH_ACT not x/-, or `done`;
# 1 = no rows (where.sh :110).
_rh_current_step() {
  local _i _n=${#_RH_C[@]} _found=0
  for ((_i = _RH_ACT; _i < _n; _i++)); do
    if [[ ${_RH_C[_i]} =~ $_checklist_line_re ]]; then
      if [[ ${BASH_REMATCH[1]} != x && ${BASH_REMATCH[1]} != - ]]; then
        _RH_CUR=${BASH_REMATCH[2]}
        return 0
      fi
      _found=1
    fi
  done
  (( _found )) || return 1
  _RH_CUR="done"
}

# _rh_step_field <n>: _RH_FSTATE, _RH_FNAME of step <n>'s row; 1 = not found
# (where.sh exits).
_rh_step_field() {
  local _t="$1" _i _n=${#_RH_C[@]}
  _rh_scope_start "$_t"
  for ((_i = _RH_START; _i < _n; _i++)); do
    if [[ ${_RH_C[_i]} =~ $_checklist_line_re ]] && [[ ${BASH_REMATCH[2]} == "$_t" ]]; then
      _RH_FSTATE=${BASH_REMATCH[1]} _RH_FNAME=${BASH_REMATCH[3]}
      return 0
    fi
  done
  return 1
}

# _rh_next_actionable <after>: _RH_NEXT = the first ` `/`~` row after the <after>
# row (file order, numeric compare), as a number; empty when none.
_rh_next_actionable() {
  local _after=$((10#$1)) _i _n=${#_RH_C[@]} _l _v _seen=0
  _RH_NEXT=''
  for ((_i = _RH_ACT; _i < _n; _i++)); do
    _l=${_RH_C[_i]}
    [[ $_l =~ $_RH_RE_SPROW ]] || continue
    _v=$((10#${BASH_REMATCH[1]}))
    if (( _after > 0 && ! _seen )); then
      (( _v != _after )) || _seen=1
      continue
    fi
    if [[ ${_l:3:1} == ' ' || ${_l:3:1} == '~' ]]; then
      _RH_NEXT=$_v
      return 0
    fi
  done
  return 0
}

# _rh_find_bang: _RH_BANG = `<line>:<n>` of the first [!] row after the last
# heading, else of the first [!] row; empty when none.
_rh_find_bang() {
  local _i _n=${#_RH_C[@]} _l _v _first=''
  _RH_BANG=''
  for ((_i = 0; _i < _n; _i++)); do
    _l=${_RH_C[_i]}
    [[ $_l =~ $_RH_RE_ROW ]] || continue
    [[ ${_l:3:1} == '!' ]] || continue
    _v="$((_i + 1)):$((10#${BASH_REMATCH[1]}))"
    [[ -n $_first ]] || _first=$_v
    if (( _i + 1 > _RH_ACT )); then
      _RH_BANG=$_v
      return 0
    fi
  done
  _RH_BANG=$_first
}

# _rh_describe_row <line>: _RH_ROW, checklist_describe_row's text; empty when the
# line is not a step row.
_rh_describe_row() {
  local _t="$1" _c _name _num _l _h _n=0 _own='' _ownnr='' _act='' _actnr='' _in _lab
  _RH_ROW=''
  _c=${_RH_C[_t - 1]}
  [[ $_c =~ $_checklist_line_re ]] || return 0
  _name=${BASH_REMATCH[3]}
  _num=$((10#${BASH_REMATCH[2]}))
  for _l in "${_RH_C[@]}"; do
    _n=$((_n + 1))
    (( ! _RH_TEXT_MODE )) || _l=${_l%$'\r'}
    _l=${_l%$'\r'}
    [[ $_l == '## Revision '* ]] || continue
    _h=${_l#'## '}
    while [[ $_h == *[$' \t'] ]]; do _h=${_h%?}; done
    if (( _n <= _t )); then _own=$_h _ownnr=$_n; fi
    _act=$_h _actnr=$_n
  done
  if [[ $_ownnr == "$_actnr" ]]; then _in=1; else _in=0; fi
  # The "<in_active>\t<own>\t<active>" record and its split, as where.sh reads it.
  _lab=$_in$'\t'$_own$'\t'$_act
  _in=${_lab%%$'\t'*}
  _lab=${_lab#*$'\t'}
  _own=${_lab%%$'\t'*}
  _act=${_lab#*$'\t'}
  if [[ -z $_act ]]; then
    _RH_ROW="step $_num ($_name) at line $_t"
  elif [[ -z $_own ]]; then
    _RH_ROW="step $_num ($_name) at line $_t, above the first revision heading (the active block is $_act)"
  elif (( _in )); then
    _RH_ROW="step $_num ($_name) at line $_t, $_own (the active block)"
  else
    _RH_ROW="step $_num ($_name) at line $_t, $_own (an older block; the active block is $_act)"
  fi
}

# _rh_header <array> <Key>: _RH_HV = the first non-empty `<Key>:` value before the
# first blank (spaces/TABs only) or `## ` line, one trailing CR (two under
# _RH_TEXT_MODE) and the surrounding spaces/TABs stripped; empty when none.
_rh_header() {
  local _ref="$1[@]" _k="$2:" _l _v
  _RH_HV=''
  for _l in "${!_ref}"; do
    (( ! _RH_TEXT_MODE )) || _l=${_l%$'\r'}
    _l=${_l%$'\r'}
    [[ $_l == *[!$' \t']* ]] || return 0
    [[ $_l != '## '* ]] || return 0
    [[ $_l == "$_k"* ]] || continue
    _v=${_l#"$_k"}
    _v=${_v#"${_v%%[!$' \t']*}"}
    _v=${_v%"${_v##*[!$' \t']}"}
    if [[ -n $_v ]]; then
      _RH_HV=$_v
      return 0
    fi
  done
  return 0
}

# _rh_answer_line <array>: _RH_ANS = the first QUESTION_ANSWER_RE line after
# `## How to answer` (one trailing CR stripped), _RH_ANSNN its number; 1 = none.
_rh_answer_line() {
  local LC_ALL=C _ref="$1[@]" _l _on=0
  _RH_ANS='' _RH_ANSNN=''
  for _l in "${!_ref}"; do
    _l=${_l%$'\r'}
    if (( ! _on )); then
      [[ $_l != "## How to answer" ]] || _on=1
      continue
    fi
    if [[ $_l =~ $QUESTION_ANSWER_RE ]]; then
      _RH_ANS=$_l _RH_ANSNN=${BASH_REMATCH[1]}
      return 0
    fi
  done
  return 1
}

# _rh_question_list <dir>: _RH_QROWS, question_list's lines
# (<state>\t<NN>\t<step>\t<kind>\t<path>); _RH_S holds <dir>'s STUCK when listed.
# 1 = defer (D6, D7, or a list where.sh cannot make). The last directory listed
# (_RH_QDIR) is not listed again: the active issue's is wanted twice.
_rh_question_list() {
  local _d="$1" _f _name _nn _snn='' _st _step _kind _key _i _j _word='^[^[:space:]]+$'
  local -a _files=() _nums=() _names=() _keys=()
  [[ $_d != "$_RH_QDIR" ]] || return 0
  _RH_QDIR='' _RH_QROWS=()
  [[ -d $_d ]] || return 1
  if [[ -e $_d/questions || -L $_d/questions ]]; then
    [[ -d $_d/questions && -r $_d/questions && -x $_d/questions ]] || return 1
  fi
  if [[ -e $_d/STUCK || -L $_d/STUCK ]]; then
    [[ -f $_d/STUCK ]] || return 1
    _rh_load "$_d/STUCK" _RH_S || return 1
    _rh_header _RH_S Kind
    if [[ ${_RH_HV:-stuck} == question ]]; then
      if _rh_answer_line _RH_S; then _snn=$_RH_ANSNN; fi
      _files+=("$_d/STUCK") _nums+=("${_snn:--}") _names+=("")
    fi
  fi
  for _f in "$_d/questions"/*.md; do
    [[ -e $_f || -L $_f ]] || continue
    _name=${_f##*/} _nn=${_name%%-*}
    [[ $_nn =~ ^[0-9]{2,4}$ && $_name == "$_nn-"*.md ]] || continue
    case $_name in *$'\t'*|*$'\n'*) return 1 ;; esac
    [[ -f $_f ]] || return 1
    _name=${_name#"$_nn-"}
    _files+=("$_f") _nums+=("$_nn") _names+=("${_name%.md}")
  done
  for _i in "${!_files[@]}"; do
    _f=${_files[_i]} _nn=${_nums[_i]}
    if _question_scan "$_f"; then _st=$_QS_STATE; else _st=unfinished; fi
    if [[ $_f != "$_d/STUCK" && $_st == open && -n $_snn ]] && (( 10#$_nn == 10#$_snn )); then
      continue
    fi
    if [[ $_f == "$_d/STUCK" ]]; then
      _RH_H=("${_RH_S[@]}")
    else
      _rh_load "$_f" _RH_H || return 1
    fi
    _step=''
    _rh_header _RH_H Step
    [[ -z $_RH_HV ]] || _step=${_RH_HV##* }
    [[ $_step =~ $_word ]] || _step=${_names[_i]}
    [[ $_step =~ $_word ]] || _step=-
    _kind=blocking
    _rh_header _RH_H Blocking
    [[ $_RH_HV != no ]] || _kind=notify-only
    _key=-1
    [[ $_nn == - ]] || _key=$((10#$_nn))
    # A stable insertion by number, as question_list makes it.
    _j=${#_keys[@]}
    while (( _j > 0 && _keys[_j - 1] > _key )); do
      _keys[_j]=${_keys[_j - 1]} _RH_QROWS[_j]=${_RH_QROWS[_j - 1]}
      _j=$((_j - 1))
    done
    _keys[_j]=$_key _RH_QROWS[_j]=$_st$'\t'$_nn$'\t'$_step$'\t'$_kind$'\t'$_f
  done
  _RH_QDIR=$_d
  return 0
}

# _rh_split <row>: _RH_F1.._RH_F5, the row's five fields (no field holds a TAB).
_rh_split() {
  local _r="$1"
  _RH_F1=${_r%%$'\t'*}; _r=${_r#*$'\t'}
  _RH_F2=${_r%%$'\t'*}; _r=${_r#*$'\t'}
  _RH_F3=${_r%%$'\t'*}; _r=${_r#*$'\t'}
  _RH_F4=${_r%%$'\t'*}; _RH_F5=${_r#*$'\t'}
}

# _rh_mark <checklist> <step>: _RH_MARK = the glyph of the first row named <step>
# after the active start, else `no row`; 1 = defer (D6, D9, D10).
_rh_mark() {
  local _i _n _save=$_RH_ACT
  _RH_MARK='no row'
  _rh_load "$1" _RH_M || return 1
  _rh_rows_ok _RH_M || return 1
  _rh_active_start _RH_M
  _n=${#_RH_M[@]}
  for ((_i = _RH_ACT; _i < _n; _i++)); do
    if [[ ${_RH_M[_i]} =~ $_checklist_line_re ]] && [[ ${BASH_REMATCH[3]} == "$2" ]]; then
      _RH_MARK=${BASH_REMATCH[1]}
      break
    fi
  done
  _RH_ACT=$_save   # the active checklist's start, for the readers after
  return 0
}

# _rh_finish <project> <issue> <NN>: question_finish_line's line, appended to _RH_REP.
_rh_finish() {
  if [[ -z $3 ]]; then
    _RH_REP+="(no answer line; read the STUCK's ## How to answer section)"$'\n'
  else
    _RH_REP+="/devagent:answer $1 $2 $3 --finish"$'\n'
  fi
}

# _rh_question_report <project> <issue> <dir> <indent>: _RH_REP, question_report's
# lines; 1 = defer.
_rh_question_report() {
  local _p="$1" _is="$2" _d="$3" _ind="$4" _row _st _nn _step _kind _path _reason _note
  _RH_REP=''
  _rh_question_list "$_d" || return 1
  (( ${#_RH_QROWS[@]} )) || return 0
  for _row in "${_RH_QROWS[@]}"; do
    _rh_split "$_row"
    _st=$_RH_F1 _nn=$_RH_F2 _step=$_RH_F3 _kind=$_RH_F4 _path=$_RH_F5
    if [[ $_st == unfinished ]] && ! _question_scan "$_path"; then
      _RH_REP+="${_ind}unreadable question: $_is $_nn: $_path"$'\n'
    elif [[ ${_path##*/} == STUCK ]]; then
      _RH_MARK='no row'
      if [[ -f $_d/checklist.md ]]; then
        _rh_mark "$_d/checklist.md" "$_step" || return 1
      fi
      _rh_header _RH_S Reason
      _reason=$_RH_HV
      _RH_REP+="${_ind}held: $_is question $_nn at $_step [$_RH_MARK]: $_path"$'\n'
      _RH_REP+="$_ind  Reason: ${_reason:-(no reason)}"$'\n'
      if [[ $_st == open ]]; then
        if _rh_answer_line _RH_S; then
          _RH_REP+="$_ind  Answer: $_RH_ANS"$'\n'
        else
          _RH_REP+="$_ind  Answer: (no answer line)"$'\n'
        fi
      else
        [[ $_nn != - ]] || _nn=''
        _RH_REP+="$_ind  Finish: "
        _rh_finish "$_p" "$_is" "$_nn"
      fi
    elif [[ $_st == open ]]; then
      _note=''
      [[ $_kind == blocking ]] || _note=" ($_kind)"
      _RH_REP+="${_ind}open question: $_is $_nn at $_step$_note: $_path"$'\n'
    elif [[ $_st == unfinished ]]; then
      _RH_REP+="${_ind}unfinished answer: $_is $_nn at $_step: $_path"$'\n'
      _RH_REP+="$_ind  Finish: "
      _rh_finish "$_p" "$_is" "$_nn"
    fi
  done
  return 0
}

# _rh_report_questions <project> <issue> <dir>: `Questions:` and the report,
# trailing LFs stripped as $(question_report …) strips them; 1 = defer.
_rh_report_questions() {
  local _rep
  question_present "$3" || return 0
  _rh_question_report "$1" "$2" "$3" "  " || return 1
  _rep=$_RH_REP
  while [[ $_rep == *$'\n' ]]; do _rep=${_rep%$'\n'}; done
  [[ -z $_rep ]] || RH_OUT+="Questions:"$'\n'"$_rep"$'\n'
  return 0
}

# _rh_next_stops <dir> <step>: 0 stop, 1 go on, 2 defer. <dir> is the active
# issue's: its STUCK's kind is rehydrate_render's _RH_ASQ.
_rh_next_stops() {
  question_present "$1" || return 1
  (( ! _RH_ASQ )) || return 0
  _rh_question_list "$1" || return 2
  local _row
  for _row in "${_RH_QROWS[@]}"; do
    _rh_split "$_row"
    [[ $_RH_F1 == unfinished && $_RH_F4 == blocking && ${_RH_F5##*/} == "$_RH_F2-$2.md" ]] || continue
    return 0
  done
  return 1
}

# where.sh prints the STUCK through `sed 's/^/  /'` (text mode under _RH_TEXT_MODE).
# _rh_report_stall [<row>]: where.sh's STUCK: section for the active STUCK (_RH_AS).
_rh_report_stall() {
  local _l
  _rh_line ""
  _rh_line "STUCK:"
  [[ -z ${1:-} ]] || _rh_line "  [!] $1"
  for _l in "${_RH_AS[@]}"; do
    (( ! _RH_TEXT_MODE )) || _l=${_l%$'\r'}
    _rh_line "  $_l"
  done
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
    _rh_question_report "$1" "$_is" "$_d" "  " || return 1
    RH_OUT+=$_RH_REP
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
  RH_OUT='' _RH_QDIR=''
  (( ${BASH_VERSINFO[0]:-0} >= 4 )) || return 1
  [[ -n $project && -n $root ]] || return 2
  [[ -z ${DEVAGENT_TEST_DEVDOC:-} ]] || return 1                 # D1
  case $pin in *[!A-Za-z0-9_-]*) return 1 ;; esac                # D2
  # shellcheck source=/dev/null
  source "$root/scripts/lib/checklist.sh" 2>/dev/null || return 1
  # shellcheck source=/dev/null
  source "$root/scripts/lib/question-actions.sh" 2>/dev/null || return 1
  declare -F _question_scan question_present _hook_home_set > /dev/null || return 1
  [[ -n ${_checklist_line_re:-} && -n ${QUESTION_ANSWER_RE:-} ]] || return 1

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
  local project="$1" active="$2" idir="$3" stall='' cur cur_state cur_name rc
  _rh_line "Active issue: $active"
  [[ -n $idir ]] || return 1                                     # :103 (D5)
  [[ -f $idir/checklist.md ]] || return 1                        # :105 (D5)
  _rh_load "$idir/checklist.md" _RH_C || return 1                # D6
  _rh_rows_ok _RH_C || return 1                                  # D9, D10
  _rh_active_start _RH_C
  _RH_AS=() _RH_ASQ=0
  if [[ -e $idir/STUCK || -L $idir/STUCK ]]; then
    [[ -f $idir/STUCK ]] || return 1                             # D7
    _rh_load "$idir/STUCK" _RH_AS || return 1                    # D6
    # _rh_stall: checklist_sentinel_stall (a STUCK whose kind is not question)
    _rh_header _RH_AS Kind
    if [[ ${_RH_HV:-stuck} == question ]]; then
      _RH_ASQ=1
    else
      _rh_find_bang
      stall=$_RH_BANG
    fi
  fi

  _rh_current_step || return 1                                   # :110
  if [[ $_RH_CUR == "done" ]]; then
    _rh_line "All steps complete."
    _rh_report_questions "$project" "$active" "$idir" || return 1
    if [[ -n $stall ]]; then
      _rh_describe_row "${stall%%:*}"
      _rh_report_stall "$_RH_ROW"
    fi
    return 0
  fi
  cur=$_RH_CUR
  _rh_step_field "$cur" || return 1                              # :120, :121
  cur_state=$_RH_FSTATE cur_name=$_RH_FNAME
  _rh_line "Current step: $cur ($cur_name) [$cur_state]"
  _rh_report_questions "$project" "$active" "$idir" || return 1

  if [[ $cur_state == '!' && -f $idir/STUCK ]]; then
    _rh_report_stall
  elif [[ -n $stall ]]; then
    _rh_describe_row "${stall%%:*}"
    _rh_report_stall "$_RH_ROW"
  else
    _rh_next_actionable "$cur"
    if [[ -n $_RH_NEXT ]]; then
      _rh_step_field "$_RH_NEXT" || return 1                     # :140
      _rh_line "Next step: $_RH_NEXT ($_RH_FNAME)"
    fi
    rc=0
    _rh_next_stops "$idir" "$cur_name" || rc=$?
    case $rc in
      0) ;;
      1) _rh_line ""; _rh_line "Run /devagent:next to execute the next step." ;;
      *) return 1 ;;
    esac
  fi
  return 0
}
