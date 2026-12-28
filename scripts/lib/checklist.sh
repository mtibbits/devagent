#!/usr/bin/env bash
# scripts/lib/checklist.sh — parse/mark the per-issue checklist.md.
# Format defined in spec §5.2. Requires paths.sh + io.sh sourced.
# #1290: the readers' cores (`_checklist_*_in`, `_stuck_*`) are called by the functions
# here and by the SessionStart renderer, hooks/lib/rehydrate.sh: one reader for both.
#
# Lines look like:
#   - [ ]  0. pull
#   - [x]  9. implement
# A single-space step number is allowed for steps 0-9.

# _checklist_template_path <template> [project] — #120: §12 registry with
# plugin-default fallback. checklist.sh's contract is "paths.sh + io.sh
# sourced" and MANY minimal sourcers honor exactly that, so the registry
# helper is touched ONLY when a project is passed (project-passing callers —
# pull.sh, checklist-init.sh — source artifact.sh; the guard keeps a missing
# helper from killing minimal sourcers, and the pull-path override test pins
# that the production path really resolves).
_checklist_template_path() {
  local template="$1" project="${2:-}"
  if [[ -n "$project" ]]; then
    # #78 fail-loud: a project-passing caller that forgot to source
    # artifact.sh is a bug — dying beats silently ignoring the override.
    command -v artifact_resolve_or >/dev/null 2>&1       || die "_checklist_template_path: caller passed a project but artifact.sh is not sourced (#120)"
    artifact_resolve_or "$project" "checklist-${template}"
  else
    echo "$(plugin_root)/templates/checklist-${template}.md"
  fi
}

checklist_init() {
  local issue_dir="$1" template="${2:-standard}" project="${3:-}" tpl
  [[ -n "$issue_dir" ]] || die "checklist_init: issue-dir required"
  tpl="$(_checklist_template_path "$template" "$project")"
  [[ -f "$tpl" ]] || die "checklist_init: unknown template '$template' (no $tpl)"
  mkdir -p "$issue_dir"
  local issue_id="${ISSUE_ID:-$(basename "$issue_dir")}"
  local created
  created="$(date -Iseconds)"
  sed -e "s|{{ISSUE_ID}}|${issue_id}|g" \
      -e "s|{{CREATED_AT}}|${created}|g" \
      "$tpl" | checklist_filter_mergetoall "$project" > "$issue_dir/checklist.md"
}

# checklist_filter_mergetoall [project] — stdin→stdout. Templates ship the
# mergetoall row pre-skipped `[-]`; a project that configures all_prs_branch
# opts the step back in, so its row flips to pending here at scaffold time
# (mergetoall.sh keeps its runtime unconfigured-guard as backstop). Keyed by
# NAME, not number (#558). No project, or no all_prs_branch → passthrough.
checklist_filter_mergetoall() {
  local project="${1:-}" all_prs=""
  if [[ -n "$project" ]]; then
    # Same fail-loud contract as _checklist_template_path (#120): a
    # project-passing caller that forgot to source config.sh is a bug —
    # a silent passthrough would leave the step skipped on a configured
    # project, and next.sh never dispatches a `[-]` row.
    command -v config_get_project_field >/dev/null 2>&1       || die "checklist_filter_mergetoall: caller passed a project but config.sh is not sourced"
    all_prs="$(config_get_project_field "$project" all_prs_branch 2>/dev/null || true)"
  fi
  if [[ -n "$all_prs" ]]; then
    # Trailing [[:space:]]* tolerates CR / trailing blanks in devdoc override
    # templates (a $-anchored match silently no-ops on CRLF under GNU sed).
    sed 's/^- \[-\]\([[:space:]]\{1,\}[0-9]\{1,\}\. mergetoall[[:space:]]*\)$/- [ ]\1/'
  else
    cat
  fi
}

# ---- the readers (#1290) ------------------------------------------------------
# Every reader of a checklist, a STUCK and a question record is bash builtins: no
# awk, sed or $( … ), save the one awk by which Git Bash loads a long checklist
# (_checklist_load). A core takes the file's lines as an array NAME and answers in a
# global, and the functions below that take a file load it and print the core's
# answer. hooks/lib/rehydrate.sh calls the same cores on lines it loaded itself.
#
# Git Bash's awk and sed drop the one CR before each LF as they read (text mode), and
# bash does not. The answers that show a line's end (a header value, a heading label)
# are kept as awk gave them: they are read from the TEXT VIEW, _lines_text_into's
# copy, which drops that CR on Git Bash and nothing elsewhere. A CR on a last line
# with no LF stays, as awk keeps it.
case "${OSTYPE:-}" in cygwin*|msys*) _LINES_TEXT_MODE=1 ;; *) _LINES_TEXT_MODE=0 ;; esac
# Git Bash's bash reads the inside of `x=( … )` again as script text and drops every CR
# in it, so a pattern $'\r' written there is empty and strips nothing. Name this instead.
_LN_CR=$'\r'

# _lines_load <file> <array>: every line of <file>, with no LF. _LN_OPEN is 1 when the
# last line has none and the text view must know it (text mode only), else 0. Returns
# 1, with an empty array and nothing printed, when the file cannot be read. A
# directory reads as empty, as gawk has it. (Copy lines with `x=("${y[@]}")` on its own,
# never as an argument of `local -a` or `declare -a`: there Git Bash's bash drops each
# element's trailing CR.)
_lines_load() {
  local -n _ln_dst="$2"
  _ln_dst=()
  _LN_OPEN=0
  [[ ! -d "$1" ]] || return 0
  if (( ! _LINES_TEXT_MODE )); then
    mapfile -t "$2" 2>/dev/null < "$1" || return 1
    return 0
  fi
  mapfile "$2" 2>/dev/null < "$1" || return 1
  (( ${#_ln_dst[@]} == 0 )) || [[ "${_ln_dst[${#_ln_dst[@]}-1]}" == *$'\n' ]] || _LN_OPEN=1
  _ln_dst=("${_ln_dst[@]%$'\n'}")
}

# _lines_text_into <src> <dst> [<unterminated>]: <dst> = the text view of the lines in
# <src>; <unterminated> is 1 when the last of them had no LF. Text mode only: elsewhere
# the lines are their own text view.
_lines_text_into() {
  local -n _ln_src="$1" _ln_out="$2"
  local _ln_n=${#_ln_src[@]}
  _ln_out=("${_ln_src[@]%"$_LN_CR"}")
  if (( ${3:-0} && _ln_n > 0 )); then _ln_out[_ln_n-1]="${_ln_src[_ln_n-1]}"; fi
}

# _lines_loader <file>: the default LOADER, a function that sets _LN_RAW and _LN_TEXT
# to the names of the arrays holding the file's lines and their text view, and returns
# 0, 1 (unreadable) or 2 (it refuses the file; never this one). Both arrays are good
# only until the next loader call.
_lines_loader() {
  _LN_RAW=_LN_A _LN_TEXT=_LN_A
  _lines_load "$1" _LN_A || return 1
  if (( _LINES_TEXT_MODE )); then
    _LN_TEXT=_LN_B
    _lines_text_into _LN_A _LN_B "$_LN_OPEN"
  fi
}

# _checklist_load <file>: _CL_L = the checklist's lines that can matter; 1 when it
# cannot be read. A long checklist is mostly log, and an array of 10,000 lines costs
# more than the awk it replaced. So the first _CL_WINDOW lines are taken as lines and
# the rest as one string: with no line in it that starts `## Revision ` or `- [`, it
# holds no heading and no row, and is dropped. Else, or when a NUL cuts the string, the
# whole file is read again. What is no regular file cannot be, so it is read whole.
# On Git Bash bash reads a file one byte per system call, a second for 10,000 lines, so
# there _checklist_load_long takes over after the window. A NUL cuts a mapfile element, so
# a file with one is read by _checklist_load_nul, which drops it as `read` always has.
# It also sets _CL_FILE, the file (empty when it cannot be read, and once
# _checklist_find_loaded has used the lines); _CL_OPEN, 1 when the
# last line of _CL_L is the file's last and has no LF; and _CL_TEXT, 1 when awk has
# already made the lines their own text view.
# Call it with 2>/dev/null: when LC_ALL names a locale that is not installed, bash warns
# as the function returns and the caller's value comes back.
_CL_WINDOW=128
_CL_PRIMED=""   # the file whose lines _CL_L holds for the next loads (_checklist_prime)
_CL_LONG=""     # the file last seen to be longer than the window (Git Bash only)
_CL_FILE=""
_checklist_load() {
  local LC_ALL=C _cl_n _cl_l _cl_nul=0 _cl_look=$_CL_WINDOW
  local -a _ln_rest=()
  [[ -z "$_CL_PRIMED" || "$_CL_PRIMED" != "$1" ]] || return 0
  _CL_PRIMED="" _CL_FILE="" _CL_OPEN=0 _CL_TEXT=0
  _CL_L=()
  if [[ -d "$1" ]]; then
    _CL_FILE="$1"
    return 0
  elif [[ ! -f "$1" ]]; then
    mapfile _CL_L 2>/dev/null < "$1" || return 1
    _cl_look=0   # a pipe cannot be read twice, so here a NUL cuts its line
  elif (( _LINES_TEXT_MODE )); then
    if [[ "$_CL_LONG" != "$1" ]]; then
      mapfile -n "$_CL_WINDOW" _CL_L 2>/dev/null < "$1" || return 1
      (( ${#_CL_L[@]} < _CL_WINDOW )) || _CL_LONG="$1"
    fi
    if [[ "$_CL_LONG" == "$1" ]]; then
      if _checklist_load_long "$1"; then
        _CL_FILE="$1"
        return 0
      fi
      mapfile _CL_L 2>/dev/null < "$1" || return 1
      _cl_look=${#_CL_L[@]}
    fi
  else
    { mapfile -n "$_CL_WINDOW" _CL_L && mapfile -d '' _ln_rest; } 2>/dev/null < "$1" || return 1
    # `case` on the bare variable: [[ == ]], ${v//…}, quotes and a $'\n' put before it
    # are all slow on a long string. The first two patterns are its first line.
    case ${#_ln_rest[@]} in
      0) ;;
      1) case ${_ln_rest[0]} in
           '## Revision '* | '- ['* | *$'\n## Revision '* | *$'\n- ['*) mapfile _CL_L 2>/dev/null < "$1" ;;
         esac ;;
      *) _cl_nul=1 ;;
    esac
  fi
  # A line with no LF is the file's last, or a NUL cut it.
  _cl_n=${#_CL_L[@]}
  if (( _cl_n > 0 )); then
    for _cl_l in "${_CL_L[@]:0:_cl_look}"; do
      [[ "$_cl_l" == *$'\n' ]] || { _cl_nul=1; break; }
    done
    [[ "${_CL_L[_cl_n-1]}" == *$'\n' ]] || _CL_OPEN=1
  fi
  if (( _cl_nul )); then
    _checklist_load_nul "$1" || return 1
  else
    _CL_L=("${_CL_L[@]%$'\n'}")
  fi
  _CL_FILE="$1"
}

# _checklist_load_long <file>: _checklist_load by one awk, which reads in blocks. Headings
# and rows are kept at their line numbers and every line between them is empty; the last
# line awk prints says how the file ended. 1, and the caller loads the file itself, when
# awk failed, the file is empty by now, or awk has no RT (only gawk has it, and not under
# POSIXLY_CORRECT), without which it cannot tell whether the last line has its LF.
_checklist_load_long() {
  local _cl_n
  mapfile -t _CL_L < <(LC_ALL=C awk '
    NR == 1 && RT != "\n" { bad = 1; exit }
    { gsub(/\000/, "") }
    /^(## Revision |- \[)/ { while (++n < NR) print ""; print }
    END { if (NR && !bad) print (RT == "" && n == NR ? "open" : "end") }
  ' "$1" 2>/dev/null)
  _cl_n=${#_CL_L[@]}
  (( _cl_n > 0 )) || return 1
  case "${_CL_L[_cl_n-1]}" in open) _CL_OPEN=1 ;; end) ;; *) return 1 ;; esac
  unset "_CL_L[_cl_n-1]"
  _CL_TEXT=1
}

# _checklist_load_nul <file>: _checklist_load for a file that holds a NUL, or is short and
# has no final LF, which looks the same.
_checklist_load_nul() {
  local _cl_l
  _CL_L=() _CL_OPEN=0
  while IFS= read -r _cl_l; do _CL_L+=("$_cl_l"); done 2>/dev/null < "$1" || return 1
  [[ -z "$_cl_l" ]] || { _CL_L+=("$_cl_l"); _CL_OPEN=1; }
}

# _checklist_prime <file>: load <file> once for the lookups that follow, subshells
# included, until _checklist_unprime or a load of another file. Only for a stretch in
# which nothing writes the file: the writers below unprime, but a write by another
# process is not seen.
_checklist_prime() {
  _CL_PRIMED=""
  _checklist_load "$1" 2>/dev/null || return 0
  _CL_PRIMED="$1"
}
_checklist_unprime() { _CL_PRIMED="" _CL_FILE=""; }

# _checklist_load_or_say <file>: _checklist_load for a reader that prints; 2, naming
# the file on stderr, when it cannot be read.
_checklist_load_or_say() {
  _checklist_load "$1" 2>/dev/null && return 0
  printf 'checklist.sh: cannot read %s\n' "$1" >&2
  return 2
}

# Matches valid step lines into BASH_REMATCH: glyph=1 num=2 name=3
_checklist_line_re='^- \[(.)\][[:space:]]+([0-9]+)\.[[:space:]]+([A-Za-z][A-Za-z0-9_-]*)'
# The looser rows the scope, glyph and next-actionable lookups take: a number with no
# name still counts, and the blanks are the ones awk's programs allowed.
_checklist_num_re=$'^- \\[.\\][ \t]+([0-9]+)\\.'
_checklist_name_re=$'^- \\[.\\][ \t]+[0-9]+\\.[ \t]+([A-Za-z][A-Za-z0-9_-]*)'
_checklist_next_re='^- \[.\] +([0-9]+)\.'

# _checklist_row <line>: 0 iff a step row; sets _CL_GLYPH, _CL_NUM and _CL_NAME.
_checklist_row() {
  [[ "$1" =~ $_checklist_line_re ]] || return 1
  _CL_GLYPH="${BASH_REMATCH[1]}" _CL_NUM="${BASH_REMATCH[2]}" _CL_NAME="${BASH_REMATCH[3]}"
}

# #74: revision blocks (templates/revision_block.md, appended by revise.sh) reuse
# step numbers 2,4..24 (#558). The ACTIVE revision is the LAST `## Revision N` block in the
# file; mark/read must be scoped to it or revision-2 work corrupts revision-1's
# recorded glyphs (and status/where/next read the stale block).
#
# _checklist_active_in <array> [<n>]: _CL_ACTIVE = the line number of the last
# `## Revision ` heading (at or above line <n>, when given), or 0 when there is none
# (legacy → operate file-wide). It scans back from the end, so a long log above the last
# block costs nothing.
_checklist_active_in() {
  local -n _cl_a="$1"
  local _cl_i
  _CL_ACTIVE=0
  for ((_cl_i = ${2:-${#_cl_a[@]}} - 1; _cl_i >= 0; _cl_i--)); do
    [[ "${_cl_a[_cl_i]}" == '## Revision '* ]] || continue
    _CL_ACTIVE=$((_cl_i + 1))
    return 0
  done
}

# _checklist_trim_in <array>: drops the lines below the last heading or row, which no
# lookup needs (_checklist_load's rule). For a caller that loads the lines itself and
# looks up several times: each lookup would walk a long log at the end again.
_checklist_trim_in() {
  local -n _cl_a="$1"
  local _cl_i
  for ((_cl_i = ${#_cl_a[@]}; _cl_i > 0; _cl_i--)); do
    case ${_cl_a[_cl_i-1]} in '## Revision '* | '- ['*) break ;; esac
  done
  _cl_a=("${_cl_a[@]:0:_cl_i}")
}

# _checklist_active_start <file>: prints _checklist_active_in's answer.
_checklist_active_start() {
  _checklist_load_or_say "$1" || return 2
  _checklist_active_in _CL_L
  printf '%s\n' "$_CL_ACTIVE"
}

# checklist_revision_number <file>: N, the number of the last `## Revision N`
# heading (anything after the number allowed: a suffix, a CR), or 1 when the
# file has none (#953: the current revision of the in-work release, which
# the state's `revision` key cannot be: an operator-parked re-pull resets it).
checklist_revision_number() {
  _checklist_load_or_say "$1" || return 2
  local i rev=1
  for ((i = ${#_CL_L[@]} - 1; i >= 0; i--)); do
    [[ "${_CL_L[i]}" =~ ^'## Revision '([0-9]+) ]] || continue
    (( 10#${BASH_REMATCH[1]} <= 0 )) || rev=$((10#${BASH_REMATCH[1]}))   # 010 is not octal
    break
  done
  printf '%s\n' "$rev"
}

# _checklist_scope_start: the active-block start line IF the target step NUMBER
# appears in that block, else 0 (whole file). Resolution is membership-based:
# step 0 (pull) is unique to revision 1 and resolves file-wide, while the
# closeout steps 19-24 ARE reused in every revision block (#76) and therefore
# resolve to the active block once a revision is present. (The by-NAME analog
# used by the #149/#242 gates is _checklist_scope_start_by_name, below.)
# #589: checklist_mark REFUSES a name-less write on the absent-from-active-block
# fall-through while readers keep relying on it; changing the 0 contract must
# update that guard.
_checklist_scope_start() {
  _checklist_scope_into "$1" "$2" num
  printf '%s\n' "$_CL_START"
}

# #1199: the SETTERS every reader and writer below calls bare, so a lookup forks
# nothing. Copy the globals into locals on the next line: a nested lookup overwrites
# them. Both always return 0, and answer 0 for a file they cannot read, silently: the
# next read of the file reports it. So a set -e caller does not exit at the lookup.
#
# _checklist_active_into <file>: _CL_ACTIVE = _checklist_active_start's answer.
_checklist_active_into() {
  _checklist_load "$1" 2>/dev/null || true
  _checklist_active_in _CL_L
}

# _checklist_scope_in <array> <target> num|name: _CL_ACTIVE = _checklist_active_in's
# answer, and _CL_START = the same line when <target> is the number (compared as text)
# or the name of a row below it, else 0.
_checklist_scope_in() {
  local -n _cl_a="$1"
  local _cl_i _cl_n=${#_cl_a[@]} _cl_re="$_checklist_num_re"
  _checklist_active_in "$1"
  _CL_START=0
  (( _CL_ACTIVE > 0 )) || return 0
  [[ "$3" != name ]] || _cl_re="$_checklist_name_re"
  for ((_cl_i = _CL_ACTIVE; _cl_i < _cl_n; _cl_i++)); do
    [[ "${_cl_a[_cl_i]}" == '- ['* && "${_cl_a[_cl_i]}" =~ $_cl_re && "${BASH_REMATCH[1]}" == "$2" ]] || continue
    _CL_START=$_CL_ACTIVE
    return 0
  done
}

# _checklist_scope_into <file> <target> num|name: _checklist_scope_in over a file.
_checklist_scope_into() {
  _checklist_load "$1" 2>/dev/null || true
  _checklist_scope_in _CL_L "$2" "$3"
}

# _checklist_scope_start_by_name: the active-block start line IF the target step
# NAME appears in that block, else 0 (whole file). The name-keyed analog of
# _checklist_scope_start (#76): revision blocks now reuse the closeout step
# names 19-24, so the by-name gates (#149 preship, #242 closeout) must scope to
# the active revision like the number-keyed reads do — else they read revision
# 1's stale glyph and a revised cleanup sticks (gate reads rev1's pending copy;
# marks land in rev2; no CLI escape). start=0 (no revision headings, or the name is
# absent from the active block) preserves the legacy file-wide first-match.
_checklist_scope_start_by_name() {
  _checklist_scope_into "$1" "$2" name
  printf '%s\n' "$_CL_START"
}

# _checklist_find_loaded <file> <start> open|num|name [<target>]: the first step row after
# line <start> that is not [x] or [-] (open), or whose number or name is <target>. 0 with
# _checklist_row's globals set, or 1; _CL_ROWS is 1 when any row was seen. A last line with
# no LF is not a row here. For a caller that has just asked one of the setters above about
# <file>: it searches the lines they loaded, once. Asked again, or with no lines of <file>
# there, it loads: a write may have come between.
_checklist_find_loaded() {
  _CL_ROWS=0
  [[ -n "$_CL_FILE" && "$_CL_FILE" == "$1" ]] || _checklist_load_or_say "$1" || return 1
  _CL_FILE=""
  _checklist_find_in _CL_L "$2" "$3" "${4:-}" $(( ${#_CL_L[@]} - _CL_OPEN ))
}

# _checklist_find <file> <start> open|num|name [<target>]: the same over the file as it is
# now. Below a small <start> it reads line by line and stops at the row, which is cheaper
# than a load; a row far down a long file is not worth that.
_checklist_find() {
  local file="$1" start="$2" mode="$3" target="${4:-}" line
  local -a MAPFILE
  if (( start >= _CL_WINDOW )); then
    _checklist_load "$file" 2>/dev/null || true
    _checklist_find_loaded "$file" "$start" "$mode" "$target"
    return
  fi
  _CL_ROWS=0
  {
    (( start <= 0 )) || mapfile -n "$start"
    # In the C locale: bash 5.1's `read` takes the LF after a cut-off UTF-8 character as
    # part of it, and the next line is lost.
    while LC_ALL=C IFS= read -r line; do
      [[ "$line" == '- ['* ]] || continue
      _checklist_row "$line" || continue
      _CL_ROWS=1
      _checklist_row_is "$mode" "$target" || continue
      return 0
    done
  } < "$file" 2>/dev/null
  return 1
}

# _checklist_find_in <array> <start> open|num|name [<target> [<end>]]: that search over the
# lines in <array>, up to line <end>.
_checklist_find_in() {
  local -n _cl_a="$1"
  local _cl_i _cl_n="${5:-${#_cl_a[@]}}"
  _CL_ROWS=0
  for ((_cl_i = $2; _cl_i < _cl_n; _cl_i++)); do
    [[ "${_cl_a[_cl_i]}" == '- ['* ]] || continue
    _checklist_row "${_cl_a[_cl_i]}" || continue
    _CL_ROWS=1
    _checklist_row_is "$3" "${4:-}" || continue
    return 0
  done
  return 1
}

# _checklist_row_is open|num|name [<target>]: the test _checklist_find makes on the row
# in _checklist_row's globals.
_checklist_row_is() {
  case "$1" in
    open) [[ "$_CL_GLYPH" != x && "$_CL_GLYPH" != - ]] ;;
    num)  [[ "$_CL_NUM" == "$2" ]] ;;
    name) [[ "$_CL_NAME" == "$2" ]] ;;
  esac
}

checklist_current_step() {
  local file="$1"
  [[ -f "$file" ]] || die "checklist_current_step: no such file '$file'"
  _checklist_active_into "$file"
  if _checklist_find_loaded "$file" "$_CL_ACTIVE" open; then
    echo "$_CL_NUM"
  elif (( _CL_ROWS )); then
    echo "done"
  else
    die "checklist_current_step: no step lines found in '$file'"
  fi
}

checklist_step_state() {
  _checklist_scope_into "$1" "$2" num
  _checklist_find_loaded "$1" "$_CL_START" num "$2" || return 1
  echo "$_CL_GLYPH"
}

# checklist_step_state_by_name <file> <name>
# Prints the glyph of the step whose NAME matches <name> (returns 0), or
# returns 1 if no such step exists. Resolves by name, not number, so callers
# survive cross-template step renumbering. Revision-scoped (#76): the by-name
# callers (cleanup's closeout gate #231/#242, ship's preship gate #149) target
# steps 19-24, which revision blocks now REUSE — so the lookup scopes to the
# active revision block when the name is present there, else falls back
# file-wide (legacy checklists / names unique to revision 1).
checklist_step_state_by_name() {
  local start
  _checklist_scope_into "$1" "$2" name; start="$_CL_START"
  _checklist_state_by_name_after "$1" "$start" "$2"
}

# checklist_active_step_state_by_name <file> <name>
# Like checklist_step_state_by_name, minus the fallback to an older revision
# block (#1029): a name absent from the active block returns 1. The sibling keeps
# that fallback because the #149/#242 gates and the #589 mark guard rely on it.
checklist_active_step_state_by_name() {
  local start
  _checklist_active_into "$1"; start="$_CL_ACTIVE"
  _checklist_state_by_name_after "$1" "$start" "$2"
}

# _checklist_state_by_name_after <file> <start> <name>: the glyph of the first
# row after line <start> named <name> (returns 0), else returns 1. The caller has just
# loaded <file>.
_checklist_state_by_name_after() {
  _checklist_find_loaded "$1" "$2" name "$3" || return 1
  echo "$_CL_GLYPH"
}

# checklist_step_num_by_name <file> <name>
# Prints the step NUMBER of the row whose NAME matches <name> (returns 0), or
# returns 1 with no output when no such row exists. Same resolution as
# checklist_step_state_by_name (active revision block when the name is there,
# else file-wide), so the number names the row checklist_mark_by_name flips.
# #885: a script that needs its own row number (last_step, a STUCK file) asks
# here instead of hard-coding it, so a renumber moves no script.
checklist_step_num_by_name() {
  [[ -f "$1" ]] || return 1
  _checklist_scope_into "$1" "$2" name
  _checklist_find_loaded "$1" "$_CL_START" name "$2" || return 1
  echo "$_CL_NUM"
}

# checklist_nonterminal_by_names <file> [name ...]
# #242: prints one "name:[glyph]" line per named step that exists in the
# checklist and is NOT terminal ([x] done / [-] skipped). Absent names print
# nothing (absent step => no gate, the #231 pattern). Always returns 0; the
# caller decides what a non-empty result means. Resolution is BY NAME
# (step numbers vary across the four templates).
checklist_nonterminal_by_names() {
  local file="$1"; shift
  local name glyph
  for name in "$@"; do
    glyph="$(checklist_step_state_by_name "$file" "$name" 2>/dev/null || true)"
    [ -n "$glyph" ] || continue
    case "$glyph" in
      x|-) : ;;
      *) printf '%s:[%s]\n' "$name" "$glyph" ;;
    esac
  done
  return 0
}

checklist_step_name() {
  _checklist_scope_into "$1" "$2" num
  _checklist_find_loaded "$1" "$_CL_START" num "$2" || return 1
  echo "$_CL_NAME"
}

# checklist_next_command <file> [<project> <issue>]
# Composes current-step + step-name to return the slash command the
# operator should run next — e.g. "/devagent:scope", or with a project and an
# issue "/devagent:scope <project> <issue>" (#884: issue_scope_words' words, so
# the caller sources issue-resolve.sh). Prints "done" when all steps are
# checked. The checklist itself is the authority for what comes next; no central
# STEP_NAMES table is consulted.
checklist_next_command() {
  local file="$1" cur name
  cur="$(checklist_current_step "$file")" || return 1
  if [[ "$cur" == "done" ]]; then
    echo "done"
    return 0
  fi
  name="$(checklist_step_name "$file" "$cur")" || return 1
  if [[ $# -ge 3 ]]; then
    issue_scope_words "$2" "$3"
    name+=" $IRES_SCOPE"
  fi
  printf '/devagent:%s\n' "$name"
}

# checklist_print_next_hint <file> <project> <issue>
# Convenience for script-backed steps: prints a "Would you like to
# continue on to /devagent:X <project> <issue>?" question on stderr after marking
# themselves complete, so the operator can answer yes/no without
# consulting the checklist by hand.
#
# Stderr keeps stdout clean for scripts that produce a result (branch
# name, MR url).
#
# Suppressed when DEVAGENT_CHAIN_ACTIVE=1 (set by next.sh's dispatch
# loop when it intends to run the next step immediately). Asking
# inside an active chain would defeat the chain.
#
# Silent on missing checklist or helper error.
checklist_print_next_hint() {
  local next
  next="$(checklist_next_command "$@" 2>/dev/null || true)"
  if [[ -z "$next" ]]; then
    return 0
  fi
  if [[ "$next" == "done" ]]; then
    echo "" >&2
    echo "Workflow complete on this issue." >&2
    return 0
  fi
  if [[ -n "${DEVAGENT_CHAIN_ACTIVE:-}" ]]; then
    # Chain dispatcher will run the next step immediately; asking would
    # break the autonomous flow. Caller sees chain progress in next.sh's
    # output instead.
    return 0
  fi
  echo "" >&2
  echo "Would you like to continue on to ${next}?" >&2
}

_checklist_valid_glyph() {
  case "$1" in
    ' '|x|-|'!'|'~'|'?'|P) return 0 ;;
    *) return 1 ;;
  esac
}

# checklist_find_glyph_line <file> <glyph>
# Prints "<line>:<step-number>" for the row the RECOVERY callers (unstuck.sh,
# checklist-unstuck.sh, resume.sh) must act on: the first row carrying <glyph>
# inside the ACTIVE revision block if one is there, else the first such row
# file-wide (the #76 legacy fallback). Prints nothing (rc 0) when no row carries
# the glyph; the caller decides whether that is fatal.
#
# #587: the LINE is the answer, not the step number. Closeout numbers are REUSED
# across revision blocks (#76), so a caller that carries the NUMBER out of this
# scan and marks it with checklist_mark re-resolves it through
# _checklist_scope_start into the ACTIVE block, flipping the wrong block's twin
# while the real [!]/[P] survives (#558 r3 BLOCKING-2, re-found at two more
# sites in #587). Pair this with checklist_mark_line, never with checklist_mark.
# _checklist_scope_start is NOT the bug and is deliberately unchanged: its
# active-block re-scoping is correct for callers that mean the active block.
#
# The glyph is compared as the COLUMN-4 character of "- [G]" and is never part of a
# pattern: '?' and '.' are legal glyphs and would be metacharacters.
# checklist_mark_line and checklist_next_actionable read the box the same way, on
# purpose: one question, one matcher (Issue-585).
checklist_find_glyph_line() {
  [[ -f "$1" ]] || die "checklist_find_glyph_line: no such file '$1'"
  _checklist_load_or_say "$1" || return 2
  _checklist_glyph_in _CL_L "$2"
  [[ -z "$_CL_FOUND" ]] || printf '%s\n' "$_CL_FOUND"
}

# _checklist_glyph_in <array> <glyph>: _CL_FOUND = checklist_find_glyph_line's answer,
# or empty.
_checklist_glyph_in() {
  local -n _cl_a="$1"
  local _cl_i _cl_from _cl_end=${#_cl_a[@]} _cl_l
  _checklist_active_in "$1"
  _CL_FOUND=""
  # The active block first: its row wins, and a long log above it is then not walked.
  # Then the older blocks, from the top.
  for _cl_from in "$_CL_ACTIVE" 0; do
    for ((_cl_i = _cl_from; _cl_i < _cl_end; _cl_i++)); do
      _cl_l="${_cl_a[_cl_i]}"
      [[ "$_cl_l" == '- ['* && "${_cl_l:3:1}" == "$2" && "$_cl_l" =~ $_checklist_num_re ]] || continue
      _CL_FOUND="$((_cl_i + 1)):$((10#${BASH_REMATCH[1]}))"
      return 0
    done
    _cl_end=$_CL_ACTIVE
  done
}

# checklist_step_name_at_line <file> <line>
# Prints the step NAME on <line>, whatever glyph the row carries. Returns 1 with
# no STDOUT when that line is not a step row, and names the reason on STDERR
# with the token "not a checklist step row" — a diagnostic printed to stdout
# inside $( ... ) is swallowed by the caller's capture (Issue-583), and a bare
# rc that pins no message is indistinguishable from an unrelated failure or from
# a missing function's 127 (Issue-Fork-132 / Issue-572). NOT die(): the callers
# (unstuck.sh, checklist-unstuck.sh) add their own context.
# The row grammar (glyph, number, name charset) comes from _checklist_line_re —
# this file's single source of what a step row looks like — so a future grammar
# change cannot silently miss this reader.
checklist_step_name_at_line() {
  local file="$1" line="$2"
  [[ -f "$file" ]] || die "checklist_step_name_at_line: no such file '$file'"
  [[ "$line" =~ ^[0-9]+$ ]] || die "checklist_step_name_at_line: bad line '$line'"
  _checklist_load_or_say "$file" || return 2
  if (( 10#$line > 0 )) && _checklist_row "${_CL_L[10#$line-1]:-}"; then
    printf '%s\n' "$_CL_NAME"
    return 0
  fi
  printf '%s\n' \
    "checklist_step_name_at_line: line $line of '$file' is not a checklist step row" >&2
  return 1
}

# checklist_describe_row <file> <line> — #880: names a step row for an operator:
# its step number and name, its line, and which revision block holds it.
#   step 15 (review) at line 5, Revision 1 (an older block; the active block is Revision 2)
#   step 15 (review) at line 12, Revision 2 (the active block)
#   step 2 (draft) at line 2, above the first revision heading (the active block is Revision 2)
#   step 2 (draft) at line 2                      (the file has no `## Revision` heading)
# The block is the nearest `## Revision ` heading at or above <line>; the active
# block is the last one (_checklist_active_start's rule). Returns 1 with
# checklist_step_name_at_line's stderr when <line> is not a step row. Read-only.
checklist_describe_row() {
  local text=_CL_L
  if [[ "$2" =~ ^[0-9]+$ ]] && _checklist_load "$1" 2>/dev/null; then
    if (( _LINES_TEXT_MODE && ! _CL_TEXT )); then
      text=_LN_B
      _lines_text_into _CL_L _LN_B "$_CL_OPEN"
    fi
    if _checklist_describe_in _CL_L "$text" "$2"; then
      printf '%s\n' "$_CL_ROW"
      return 0
    fi
  fi
  checklist_step_name_at_line "$1" "$2" >/dev/null   # its die / stderr
  return 1
}

# _checklist_describe_in <array> <text-array> <line>: _CL_ROW = checklist_describe_row's
# answer for the lines in <array>, the labels taken from their text view; 1 when <line>
# (decimal, a leading 0 allowed) is not a step row.
_checklist_describe_in() {
  local -n _cl_a="$1" _cl_t="$2"
  local _cl_n="$((10#$3))" _cl_h _cl_own="" _cl_active="" _cl_ownnr _cl_num _cl_name
  (( _cl_n > 0 )) && _checklist_row "${_cl_a[_cl_n-1]:-}" || return 1
  _cl_num="$((10#$_CL_NUM))" _cl_name="$_CL_NAME"
  _checklist_active_in "$1" "$_cl_n"
  _cl_ownnr=$_CL_ACTIVE
  _checklist_active_in "$1"
  if (( _cl_ownnr > 0 )); then _checklist_label_into "${_cl_t[_cl_ownnr-1]}"; _cl_own="$_CL_LABEL"; fi
  if (( _CL_ACTIVE > 0 )); then _checklist_label_into "${_cl_t[_CL_ACTIVE-1]}"; _cl_active="$_CL_LABEL"; fi
  # The two labels were one TAB-separated record: a TAB inside the first ends it there,
  # and the rest reads as the start of the second.
  _cl_h="$_cl_own"$'\t'"$_cl_active"
  _cl_own="${_cl_h%%$'\t'*}" _cl_active="${_cl_h#*$'\t'}"
  # The record came through $( … ), where Git Bash's bash drops a CR at the end too.
  (( ! _LINES_TEXT_MODE )) || _cl_active="${_cl_active%$'\r'}"
  _CL_ROW="step $_cl_num ($_cl_name) at line $3"
  if [[ -z "$_cl_active" ]]; then
    :
  elif [[ -z "$_cl_own" ]]; then
    _CL_ROW+=", above the first revision heading (the active block is $_cl_active)"
  elif (( _cl_ownnr == _CL_ACTIVE )); then
    _CL_ROW+=", $_cl_own (the active block)"
  else
    _CL_ROW+=", $_cl_own (an older block; the active block is $_cl_active)"
  fi
}

# _checklist_label_into <heading line>: _CL_LABEL = the heading without its `## `, one
# trailing CR and the blanks before that.
_checklist_label_into() {
  _CL_LABEL="${1#'## '}"
  _CL_LABEL="${_CL_LABEL%$'\r'}"
  _CL_LABEL="${_CL_LABEL%"${_CL_LABEL##*[!$' \t']}"}"
}

# checklist_sentinel_stall <issue-dir> — #880: the ONE predicate for "a stall
# /devagent:unstuck clears", shared by next.sh, where.sh and revise.sh. Prints
# checklist_find_glyph_line's `<line>:<step>` answer for `[!]` when ALL hold:
#   - <issue-dir>/STUCK is a regular file (`-f`, the same test as unstuck.sh),
#   - its kind is not `question` (a #962 question STUCK is a hold: routing it
#     to /devagent:unstuck is wrong, since unstuck refuses a held issue (#963)
#     and must never delete the held question; every other kind,
#     spec §5.3's `stuck`, `watchdog`, ..., is one unstuck.sh clears),
#   - <issue-dir>/checklist.md exists and a row in ANY revision block is `[!]`.
# Otherwise prints nothing. Always returns 0, so it is safe in `$( ... )` under
# errexit; a missing checklist prints nothing rather than dying.
# unstuck.sh and checklist-unstuck.sh keep their own inline checks (the shared
# checklist_unstick helper is deferred in #587).
checklist_sentinel_stall() {
  local dir="$1"
  [[ -f "$dir/STUCK" ]] || return 0
  [[ "$(stuck_kind "$dir")" != question ]] || return 0
  [[ -f "$dir/checklist.md" ]] || return 0
  checklist_find_glyph_line "$dir/checklist.md" '!'
  return 0
}

# checklist_mark_line <file> <line> <glyph>
# Sets the glyph of the step row at <line>. No number resolution, no revision
# re-scoping (#587): the caller has already located the row.
#
# Fail-CLOSED: dies unless the row afterwards really carries <glyph>, so a caller
# that removes a STUCK sentinel after marking cannot remove it over a row that
# did not flip. The refusal lives in the shipped code path, not only in the suite
# (lawFirm Issue-14). Same-dir atomic write + mode preserve (#329).
checklist_mark_line() {
  local file="$1" line="$2" glyph="$3" tmp now
  _checklist_unprime
  [[ -f "$file" ]] || die "checklist_mark_line: no such file '$file'"
  [[ "$line" =~ ^[0-9]+$ ]] || die "checklist_mark_line: bad line '$line'"
  _checklist_valid_glyph "$glyph" || die "checklist_mark_line: bad glyph '$glyph'"
  awk -v ln="$line" '
    NR == ln && match($0, /^- \[.\][ \t]+[0-9]+\./) { found = 1 }
    END { exit (found ? 0 : 1) }
  ' "$file" || die "checklist_mark_line: line $line of '$file' is not a checklist step row"
  devagent_parent_into tmp "$file"   # #1199: the same directory, no dirname fork
  tmp="$(mktemp "$tmp/.tmp.XXXXXX")"
  if awk -v ln="$line" -v glyph="$glyph" '
      NR == ln && match($0, /^- \[.\][ \t]+[0-9]+\./) { sub(/^- \[.\]/, "- [" glyph "]") }
      { print }
    ' "$file" > "$tmp"; then
    [ -e "$file" ] && chmod --reference="$file" "$tmp"
    mv "$tmp" "$file"
  else
    rm -f "$tmp"
    die "checklist_mark_line: awk failed processing '$file' (file left intact)"
  fi
  now="$(awk -v ln="$line" 'NR == ln { print substr($0, 4, 1); exit }' "$file")"
  [[ "$now" == "$glyph" ]] \
    || die "checklist_mark_line: line $line of '$file' did not take glyph '$glyph' (reads '[$now]') - do NOT treat the step as cleared"
}

# checklist_mark <file> <step-num> <glyph> [expected-name]
# #558: pass the CALLER'S OWN step name as the 4th argument. Step numbers are
# positions, so the same number means different steps on checklists scaffolded
# either side of a renumber — a step script marking its own number against an
# older checklist silently flips a DIFFERENT row: post-#558 commit.sh marking
# 12 on a pre-#558 checklist hit `12. draftmr`, left `10. commit` pending, and  #558-old-scheme
# `next.sh --auto` then re-dispatched commit forever). The check turns that
# silent wrong-row write into a loud stop naming the remedy. #589: omitting the
# argument gains exactly one NEW refusal — a checklist with `## Revision`
# headings where the number is absent from the ACTIVE block (the write would fall
# through to an older block's row); a number absent everywhere still dies the
# older `not found`. Legacy checklists and active-block numbers
# are unaffected; callers marking `$cur` from checklist_current_step are
# active-block scoped by construction.
checklist_mark() {
  local file="$1" target="$2" glyph="$3" expect_name="${4:-}"
  _checklist_unprime
  [[ -f "$file" ]] || die "checklist_mark: no such file '$file'"
  _checklist_valid_glyph "$glyph" || die "checklist_mark: bad glyph '$glyph'"
  _checklist_prime "$file"   # one load for the lookups before the write
  if [[ -n "$expect_name" ]]; then
    # Resolved through the SAME scope logic that the write below uses, so this
    # names precisely the row that would be marked.
    local actual_name
    actual_name="$(checklist_step_name "$file" "$target" 2>/dev/null || true)"
    if [[ -n "$actual_name" && "$actual_name" != "$expect_name" ]]; then
      die "checklist_mark: refusing to mark step $target as '$expect_name' — that row is '$actual_name' in $file. This checklist predates the #558 renumber (numbers are positions, not IDs). Migrate it with scripts/migrate-checklist-numbering.sh, or start a fresh revision with /devagent:revise."
    fi
  fi
  local tmp start active
  _checklist_scope_into "$file" "$target" num; start="$_CL_START"
  # #589: name-less, fell through file-wide, the file HAS revision blocks, and the
  # number exists somewhere => it lives only in an OLDER block and the write would
  # flip that row silently. A number absent everywhere is left to the post-write
  # `not found` die below (a diagnostic must not assert a row that does not exist).
  # The resolver keeps its 0=file-wide return (readers depend on it); a
  # name-passing caller was already row-confirmed by the #558 guard above.
  # The setter returns 0 even when it cannot read the file, so under an errexit caller the
  # failure falls through to the write's own `awk failed` die below, not a bare rc.
  if [[ -z "$expect_name" && "$start" == "0" ]]; then
    _checklist_active_into "$file"; active="$_CL_ACTIVE"
    if (( active > 0 )) && checklist_step_state "$file" "$target" >/dev/null; then
      die "checklist_mark: refusing a name-less mark of step $target in '$file': that number is absent from the active revision block, so the write would flip an OLDER revision's row (#589). Pass the step name as the 4th argument, or use scripts/checklist-mark.sh --by-name <issue-dir> <name> '$glyph'."
    fi
  fi
  _checklist_unprime
  # #329: same-dir temp → mv is an atomic rename on one filesystem (a bare
  # tmpfs mktemp + cross-fs mv can leave a TRUNCATED checklist on a mid-mv crash).
  devagent_parent_into tmp "$file"   # #1199: the same directory, no dirname fork
  tmp="$(mktemp "$tmp/.tmp.XXXXXX")"
  if awk -v target="$target" -v glyph="$glyph" -v start="$start" '
    {
      # POSIX 2-arg match() (gawk 3-arg capture array is non-portable: mawk
      # parse-errors on it). Extract the step number with substr()/sub().
      # #74: only act inside the active revision block (NR > start).
      if (NR > start && match($0, /^- \[.\][ \t]+[0-9]+\./)) {
        num = substr($0, RSTART, RLENGTH)
        sub(/^- \[.\][ \t]+/, "", num)
        sub(/\.$/, "", num)
        if (num == target) {
          sub(/^- \[.\]/, "- [" glyph "]")
        }
      }
      print
    }
  ' "$file" > "$tmp"; then
    # #329: preserve the target's mode (mktemp is 0600) before replacing it.
    [ -e "$file" ] && chmod --reference="$file" "$tmp"
    mv "$tmp" "$file"
  else
    rm -f "$tmp"
    die "checklist_mark: awk failed processing '$file' (file left intact)"
  fi
  # Sanity: did we actually find the step? The write moved no line, so the row is looked
  # for from the same start.
  _checklist_find "$file" "$start" num "$target" \
    || die "checklist_mark: step $target not found in '$file'"
  # The readers drop a NUL and the awk above does not, so it can miss a row they see.
  [[ "$_CL_GLYPH" == "$glyph" ]] \
    || die "checklist_mark: step $target in '$file' did not take the glyph '$glyph'"
}

# checklist_mark_by_name <file> <name> <glyph> — set the glyph of the step whose
# NAME matches, scoped to the ACTIVE revision block when the name is there, else
# file-wide (#76; revision-1-only names like pull/research/spike). The name-keyed
# WRITER (#363): the existing by-name funcs are readers, and checklist_mark is
# keyed by NUMBER; sync needs to flip closeout steps by name (numbers vary by
# template). Fail-CLOSED since #589: an absent name leaves the bytes unchanged
# and DIES (was: returned 0 silently, so its consumer _sync_closeout_unblock in
# scripts/sync.sh got no signal when the flip never landed). The read-back
# checks the RESOLVED row (the first the resolver finds) and dies the same way
# when it does not carry the glyph. Same-dir atomic write + mode-preserve (#329).
checklist_mark_by_name() {
  local file="$1" target="$2" glyph="$3" tmp start now
  _checklist_unprime
  [[ -f "$file" ]] || die "checklist_mark_by_name: no such file '$file'"
  _checklist_valid_glyph "$glyph" || die "checklist_mark_by_name: bad glyph '$glyph'"
  _checklist_scope_into "$file" "$target" name; start="$_CL_START"
  devagent_parent_into tmp "$file"   # #1199: the same directory, no dirname fork
  tmp="$(mktemp "$tmp/.tmp.XXXXXX")"
  if awk -v target="$target" -v glyph="$glyph" -v start="$start" '
    {
      if (NR > start && match($0, /^- \[.\][ \t]+[0-9]+\.[ \t]+[A-Za-z][A-Za-z0-9_-]*/)) {
        name = substr($0, RSTART, RLENGTH)
        sub(/^- \[.\][ \t]+[0-9]+\.[ \t]+/, "", name)
        if (name == target) sub(/^- \[.\]/, "- [" glyph "]")
      }
      print
    }
  ' "$file" > "$tmp"; then
    [ -e "$file" ] && chmod --reference="$file" "$tmp"
    mv "$tmp" "$file"
  else
    rm -f "$tmp"
    die "checklist_mark_by_name: awk failed processing '$file' (file left intact)"
  fi
  # #589: fail closed. Read back through the resolver the write used, so a
  # file-wide resolution (legacy checklist, rev-1-only name) reads the row that
  # was flipped; an absent name reads empty and dies.
  now="$(checklist_step_state_by_name "$file" "$target" || true)"
  [[ "$now" == "$glyph" ]] \
    || die "checklist_mark_by_name: no step named '$target' carries glyph '$glyph' in '$file' after the write (reads '[$now]'; empty means no row has that name) - do NOT treat the step as marked"
}

checklist_advance() {
  local file="$1" cur
  cur="$(checklist_current_step "$file")"
  if [[ "$cur" == "done" ]]; then
    echo "done"
    return 0
  fi
  checklist_mark "$file" "$cur" x
  checklist_current_step "$file"
}

# Returns the next step number whose state is one of [ ] [~], in FILE ORDER,
# on a line after the `after` step's line. Skips [x] [-] [?] [P] [!]. Empty if
# none. #77: the checklist's authority is file order, not the step number — a
# `n > after` comparison silently skips a step under any out-of-file-order
# numbering (e.g. the pre-#116 11-before-10 layout, or a pre-#558 checklist —
# both still live in checklists cut before those reorders).
# `after=0` (default) returns the first pending step.
checklist_next_actionable() {
  _checklist_load_or_say "$1" || return 2
  _checklist_next_in _CL_L "${2:-0}"
  [[ -z "$_CL_NEXT" ]] || printf '%s\n' "$_CL_NEXT"
}

# _checklist_next_in <array> <after>: _CL_NEXT = checklist_next_actionable's answer, or
# empty. An <after> that is no number matches no row, so nothing follows it.
_checklist_next_in() {
  local -n _cl_a="$1"
  local _cl_i _cl_n=${#_cl_a[@]} _cl_l _cl_num _cl_after=0
  _CL_NEXT=""
  [[ "$2" =~ ^-?[0-9]+$ ]] || return 0
  [[ "$2" == -* ]] || _cl_after=$((10#$2))
  _checklist_active_in "$1"
  for ((_cl_i = _CL_ACTIVE; _cl_i < _cl_n; _cl_i++)); do
    _cl_l="${_cl_a[_cl_i]}"
    [[ "$_cl_l" == '- ['* && "$_cl_l" =~ $_checklist_next_re ]] || continue
    _cl_num=$((10#${BASH_REMATCH[1]}))
    # Skip every row up to and including the `after` step (file order).
    if (( _cl_after > 0 )); then
      (( _cl_num != _cl_after )) || _cl_after=0
      continue
    fi
    [[ "${_cl_l:3:1}" == [' ~'] ]] || continue
    _CL_NEXT=$_cl_num
    return 0
  done
}

# #595: the ONE reader of a checklist's `Template:` header. revise.sh held the
# only parse (an inline sed); this change adds two more consumers (the oneshot
# boundary checker and cleanup.sh's guard clause), and two spellings of one
# question is the defect (register Issue-565: grep for the QUESTION a probe
# decides, not the name you would give it).
# Echoes the template name, or nothing when the file is unreadable or has no
# header. ALWAYS returns 0 — callers branch on emptiness, so this is safe inside
# `$(...)` (the Issue-120 non-fatal-resolve shape). ONE process, no pipeline:
# `q` stops sed at the first header, so there is no early-closing reader to
# SIGPIPE the writer under pipefail — `sed | head -1` did, and `|| out=""` then
# threw away a correctly-read `oneshot` and silently DISABLED the #595 gate
# (step-15 review I1, reproduced on a 200k-line file). First header wins.
checklist_template_name() {
  local checklist="$1" out
  [ -r "$checklist" ] || return 0
  out="$(sed -n '/^Template: /{s///p;q;}' "$checklist")" || out=""
  printf '%s\n' "$out"
  return 0
}

# stuck_kind <issue-dir> — #962: the ONE reader of a STUCK's `Kind:` header.
# Prints `none` when <issue-dir>/STUCK neither exists nor is a dangling link;
# otherwise reads the header (lines up to the first blank line or `## `
# heading), strips CR and surrounding blanks, and prints the first non-empty
# `Kind:` value, else `stuck` (every STUCK written before #962 has no Kind line).
# A STUCK it cannot read (a directory, a dangling link, no permission) prints
# `stuck`, never `none`: "cannot tell" is not "absent" (register S:243).
# Always returns 0, so it is safe inside `$( ... )` under errexit.
stuck_kind() {
  _stuck_kind_into "$1"
  printf '%s\n' "$_CL_KIND"
}

# _stuck_kind_into <issue-dir> [<loader>]: _CL_KIND = stuck_kind's answer; 2 when the
# loader refused the file.
_stuck_kind_into() {
  local _cl_f="$1/STUCK" _cl_rc=0
  _CL_KIND=none
  [[ -e "$_cl_f" || -L "$_cl_f" ]] || return 0
  _CL_KIND=stuck
  [[ -f "$_cl_f" && -r "$_cl_f" ]] || return 0
  "${2:-_lines_loader}" "$_cl_f" || _cl_rc=$?
  (( _cl_rc != 2 )) || return 2
  (( _cl_rc == 0 )) || return 0
  _stuck_header_in "$_LN_TEXT" Kind
  _CL_KIND="${_CL_VALUE:-stuck}"
}

# stuck_header_value <file> <key> — #962: the shared reader of a STUCK-shaped
# header (a STUCK or a question record; preship-verified-head.sh and
# portfolio.py still read theirs by hand): the first non-empty `<key>:` value in
# the lines before the first blank line or `## ` heading, CR and surrounding
# blanks stripped. Prints nothing when there is none; 2, silently, when the
# file cannot be read.
stuck_header_value() {
  _lines_loader "$1" || return 2
  _stuck_header_in "$_LN_TEXT" "$2"
  [[ -z "$_CL_VALUE" ]] || printf '%s\n' "$_CL_VALUE"
}

# _stuck_header_in <text-array> <key>: _CL_VALUE = stuck_header_value's answer, or empty.
_stuck_header_in() {
  local -n _cl_t="$1"
  local _cl_l _cl_v
  _CL_VALUE=""
  for _cl_l in "${_cl_t[@]}"; do
    _cl_l="${_cl_l%$'\r'}"
    [[ "$_cl_l" == *[!$' \t']* && "$_cl_l" != '## '* ]] || return 0
    [[ "$_cl_l" == "$2:"* ]] || continue
    _cl_v="${_cl_l#"$2:"}"
    _cl_v="${_cl_v#"${_cl_v%%[!$' \t']*}"}"
    _cl_v="${_cl_v%"${_cl_v##*[!$' \t']}"}"
    [[ -n "$_cl_v" ]] || continue
    _CL_VALUE="$_cl_v"
    return 0
  done
}

# ---- the STUCK writer (#909, #972) -------------------------------------------
# One header for every STUCK writer; question_render prints its header through
# stuck_render too (#972; tests/stuck-format.bats pins the bytes). The header has
# no blank line, so stuck_header_value and stuck_kind read all of it. An optional
# kind leads it (`Kind:`), and an optional body follows it after exactly one blank
# line, where those readers stop. `Created:` is the last line, where Gantry's
# read_stuck looks for it, only when there is no kind and no body.

# stuck_last_good <checklist> <N>: the nearest earlier [x] row as `<M> <name>`,
# or `(none)`; per number, active block first, else the first row in the whole
# file (checklist_step_state). 0, or 1 when a row's name cannot be read.
stuck_last_good() {
  local file="$1" cur="$2" i st name
  for ((i = cur - 1; i >= 0; i--)); do
    st="$(checklist_step_state "$file" "$i" 2>/dev/null)" || continue
    if [[ "$st" == "x" ]]; then
      name="$(checklist_step_name "$file" "$i")" || return 1
      printf '%s %s\n' "$i" "$name"
      return 0
    fi
  done
  printf '(none)\n'
}

# stuck_render <N> <name> <reason> <last-good> <created> [<kind>]: the four
# header lines; with <kind>, `Kind:        <kind>` comes first.
stuck_render() {
  [[ -z "${6:-}" ]] || printf 'Kind:        %s\n' "$6"
  printf 'Step:        %s %s\nReason:      %s\nLast good:   %s\nCreated:     %s\n' \
    "$1" "$2" "$3" "$4" "$5"
}

# stuck_umask_mode: the mode a new file gets under the current umask, in octal
# (what a plain `>` gives STUCK; mktemp's own 0600 is not it).
stuck_umask_mode() { printf '%o\n' "$(( 0666 & ~8#$(umask) ))"; }

# stuck_write <issue-dir> <N> <name> <reason> <last-good> [<kind> [<body-file>]]:
# <issue-dir>/STUCK = stuck_render … "$(date -Iseconds)" [<kind>], then, with a
# body file, one empty line and the file's bytes (#972). The text is rendered
# into a temp beside STUCK, given the umask mode and renamed over STUCK (5 tries
# 0.2 s apart: a Windows rename can fail while a reader holds the target open,
# W:d-749); when every rename fails it is written with a plain `>`. A symlinked
# or non-regular STUCK is refused, never written through. The temp is always
# removed; a writer killed before the rename can leave a `.tmp.*` beside STUCK.
# 0, or 1 with `stuck_write: cannot write <issue-dir>/STUCK` on stderr.
stuck_write() {
  local dir="$1" kind="${6:-}" body="${7:-}" s="$1/STUCK" created tmp="" try rc=1
  if created="$(date -Iseconds)" && tmp="$(mktemp "$dir/.tmp.XXXXXX" 2>/dev/null)" \
     && { stuck_render "$2" "$3" "$4" "$5" "$created" "$kind" \
            && { [[ -z "$body" ]] || { printf '\n' && cat -- "$body"; }; }; } > "$tmp" \
     && chmod "$(stuck_umask_mode)" "$tmp" \
     && ! [[ -L "$s" || ( -e "$s" && ! -f "$s" ) ]]; then
    for try in 1 2 3 4 5; do
      mv -f -- "$tmp" "$s" 2>/dev/null && return 0
      [[ "$try" == 5 ]] || sleep 0.2
    done
    cat -- "$tmp" > "$s" && rc=0
  fi
  [[ -z "$tmp" ]] || rm -f -- "$tmp"
  (( rc == 0 )) || printf 'stuck_write: cannot write %s\n' "$s" >&2
  return "$rc"
}

# hold_guard <caller> <issue-dir> — #963: returns 0 unless the issue is held on
# an operator question (a question-kind STUCK), in which case hold_refuse.
hold_guard() {
  [[ "$(stuck_kind "$2")" != question ]] || hold_refuse "$1" "$2"
}

# hold_refuse <caller> <issue-dir> — #963: the one refusal for a command that
# would undo an operator-question hold; hold_guard is the usual entry point.
# Prints three lines on stderr (nothing on stdout) — the STUCK path and the
# answer line: for an answered STUCK (question_answered) question_finish_line's
# `--finish` form of the STUCK's answer line, else STUCK's own `## How to
# answer` line, else a pointer to that section — and exits `operator-question`.
# Never returns. Sources refusals.sh and question-actions.sh on demand, so
# checklist.sh's own contract (paths.sh + io.sh) stands.
hold_refuse() {
  local caller="$1" d="${2%"${2##*[!/]}"}" lib="${BASH_SOURCE[0]%/*}" line code stuck
  local -a f=()
  stuck="$d/STUCK"
  # shellcheck source=/dev/null
  declare -F trust_exit_code >/dev/null || source "$lib/refusals.sh"
  # shellcheck source=/dev/null
  declare -F question_answer_line >/dev/null || source "$lib/question-actions.sh"
  if line="$(question_answer_line "$stuck")"; then
    # The answer line's fields: `/devagent:answer <project> <issue> <NN> <id>`.
    IFS=' ' read -r -a f <<< "$line"
    question_answered "$stuck" && line="$(question_finish_line "${f[1]-}" "${f[2]-}" "${f[3]-}" || true)"
  else
    line="$(question_finish_line || true)"
  fi
  {
    printf '%s: %s is held on an operator question; nothing was changed.\n' "$caller" "${d##*/}"
    printf '  Question: %s\n' "$stuck"
    printf '  Answer:   %s\n' "$line"
  } >&2
  code="$(trust_exit_code operator-question || true)"
  [[ "$code" =~ ^[0-9]+$ ]] || die "the exit table has no numeric operator-question code"
  exit "$code"
}
