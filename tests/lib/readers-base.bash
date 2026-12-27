# shellcheck shell=bash
# tests/lib/readers-base.bash — #1290: the checklist, STUCK and question-record
# readers as they were before they became builtin (awk and sed), frozen from commit
# 9b5e36d1 so that tests/checklist-readers.bats can compare today's answers with
# theirs on any host. NEVER edit a function here and never source this outside a
# test: it overrides the libraries' readers. Each function is the source text of
# `git show 9b5e36d1:<file>`, from its `name() {` line to its closing `}`, in file
# order; the test "the frozen base file matches commit 9b5e36d1" proves it.
# Source it after scripts/lib/checklist.sh and scripts/lib/question-actions.sh.

# ---- scripts/lib/checklist.sh ----

_checklist_active_start() {
  awk '/^## Revision / { last = NR } END { print last + 0 }' "$1"
}

checklist_revision_number() {
  awk '/^## Revision [0-9]+([^0-9]|$)/ { n = $3; sub(/[^0-9].*$/, "", n); last = n + 0 }
       END { print (last > 0 ? last : 1) }' "$1"
}

_checklist_active_into() {
  _CL_ACTIVE="$(awk '/^## Revision / { last = NR } END { print last + 0 }' "$1")" || _CL_ACTIVE=0
  [ -n "$_CL_ACTIVE" ] || _CL_ACTIVE=0
  return 0
}

_checklist_scope_into() {
  local out
  out="$(awk -v t="$2" -v mode="$3" '
    NR == FNR { if (/^## Revision /) last = FNR; next }
    found || last == 0 || FNR <= last { next }
    mode == "name" {
      if (match($0, /^- \[.\][ \t]+[0-9]+\.[ \t]+[A-Za-z][A-Za-z0-9_-]*/)) {
        seg = substr($0, RSTART, RLENGTH)
        sub(/^- \[.\][ \t]+[0-9]+\.[ \t]+/, "", seg)
        if (seg == t) found = 1
      }
      next
    }
    match($0, /^- \[.\][ \t]+[0-9]+\./) {
      num = substr($0, RSTART, RLENGTH)
      sub(/^- \[.\][ \t]+/, "", num); sub(/\.$/, "", num)
      if (num == t) found = 1
    }
    END { a = last + 0; print a, ((a > 0 && found) ? a : 0) }
  ' "$1" "$1")" || out=""
  case "$out" in
    *' '*) _CL_ACTIVE="${out%% *}" _CL_START="${out#* }" ;;
    *)     _CL_ACTIVE=0 _CL_START=0 ;;
  esac
  return 0
}

checklist_current_step() {
  local file="$1" line glyph num found="" start ln=0
  [[ -f "$file" ]] || die "checklist_current_step: no such file '$file'"
  _checklist_active_into "$file"; start="$_CL_ACTIVE"
  while IFS= read -r line; do
    ln=$((ln + 1))
    (( ln > start )) || continue
    if [[ "$line" =~ $_checklist_line_re ]]; then
      glyph="${BASH_REMATCH[1]}"
      num="${BASH_REMATCH[2]}"
      if [[ "$glyph" != "x" && "$glyph" != "-" ]]; then
        echo "$num"
        return 0
      fi
      found=1
    fi
  done < "$file"
  if [[ -n "$found" ]]; then
    echo "done"
    return 0
  fi
  die "checklist_current_step: no step lines found in '$file'"
}

checklist_step_state() {
  local file="$1" target="$2" line start ln=0
  _checklist_scope_into "$file" "$target" num; start="$_CL_START"
  while IFS= read -r line; do
    ln=$((ln + 1))
    (( ln > start )) || continue
    if [[ "$line" =~ $_checklist_line_re ]]; then
      if [[ "${BASH_REMATCH[2]}" == "$target" ]]; then
        echo "${BASH_REMATCH[1]}"
        return 0
      fi
    fi
  done < "$file"
  return 1
}

_checklist_state_by_name_after() {
  local file="$1" start="$2" target="$3" line ln=0
  while IFS= read -r line; do
    ln=$((ln + 1))
    (( ln > start )) || continue
    if [[ "$line" =~ $_checklist_line_re ]]; then
      if [[ "${BASH_REMATCH[3]}" == "$target" ]]; then
        echo "${BASH_REMATCH[1]}"
        return 0
      fi
    fi
  done < "$file"
  return 1
}

checklist_step_num_by_name() {
  local file="$1" target="$2" line ln=0 start
  [[ -f "$file" ]] || return 1
  _checklist_scope_into "$file" "$target" name; start="$_CL_START"
  while IFS= read -r line; do
    ln=$((ln + 1))
    (( ln > start )) || continue
    if [[ "$line" =~ $_checklist_line_re ]]; then
      if [[ "${BASH_REMATCH[3]}" == "$target" ]]; then
        echo "${BASH_REMATCH[2]}"
        return 0
      fi
    fi
  done < "$file"
  return 1
}

checklist_step_name() {
  local file="$1" target="$2" line start ln=0
  _checklist_scope_into "$file" "$target" num; start="$_CL_START"
  while IFS= read -r line; do
    ln=$((ln + 1))
    (( ln > start )) || continue
    if [[ "$line" =~ $_checklist_line_re ]]; then
      if [[ "${BASH_REMATCH[2]}" == "$target" ]]; then
        echo "${BASH_REMATCH[3]}"
        return 0
      fi
    fi
  done < "$file"
  return 1
}

checklist_find_glyph_line() {
  local file="$1" glyph="$2"
  [[ -f "$file" ]] || die "checklist_find_glyph_line: no such file '$file'"
  awk -v glyph="$glyph" '
    /^## Revision / { blk = NR }
    match($0, /^- \[.\][ \t]+[0-9]+\./) {
      if (substr($0, 4, 1) != glyph) next    # box char is column 4: "- [G]"
      num = substr($0, RSTART, RLENGTH)
      sub(/^- \[.\][ \t]+/, "", num)
      sub(/\.$/, "", num)
      n++; ln[n] = NR; sn[n] = num + 0
    }
    END {
      for (i = 1; i <= n; i++) if (ln[i] > blk) { print ln[i] ":" sn[i]; exit }
      if (n) print ln[1] ":" sn[1]
    }
  ' "$file"
}

checklist_step_name_at_line() {
  local file="$1" line="$2" content
  [[ -f "$file" ]] || die "checklist_step_name_at_line: no such file '$file'"
  [[ "$line" =~ ^[0-9]+$ ]] || die "checklist_step_name_at_line: bad line '$line'"
  content="$(sed -n "${line}{p;q}" "$file")"
  if [[ "$content" =~ $_checklist_line_re ]]; then
    printf '%s\n' "${BASH_REMATCH[3]}"
    return 0
  fi
  printf '%s\n' \
    "checklist_step_name_at_line: line $line of '$file' is not a checklist step row" >&2
  return 1
}

checklist_describe_row() {
  local file="$1" line="$2" content="" num name labels in_active own active
  [[ "$line" =~ ^[0-9]+$ ]] && content="$(sed -n "${line}{p;q}" "$file" 2>/dev/null)"
  if ! [[ "$content" =~ $_checklist_line_re ]]; then
    checklist_step_name_at_line "$file" "$line" >/dev/null   # its die / stderr
    return 1
  fi
  name="${BASH_REMATCH[3]}"
  num="$((10#${BASH_REMATCH[2]}))"
  # "<in_active>\t<own>\t<active>": the heading at-or-above <line>, the last
  # heading, and 1 when they are the same heading.
  labels="$(awk -v target="$line" '
    { sub(/\r$/, "") }
    /^## Revision / {
      h = $0; sub(/^## /, "", h); sub(/[ \t]+$/, "", h)
      if (NR <= target) { own = h; own_nr = NR }
      active = h; active_nr = NR
    }
    END { printf "%d\t%s\t%s\n", (own_nr == active_nr), own, active }
  ' "$file")"
  in_active="${labels%%$'\t'*}"
  labels="${labels#*$'\t'}"
  own="${labels%%$'\t'*}"
  active="${labels#*$'\t'}"
  if [[ -z "$active" ]]; then
    printf 'step %s (%s) at line %s\n' "$num" "$name" "$line"
  elif [[ -z "$own" ]]; then
    printf 'step %s (%s) at line %s, above the first revision heading (the active block is %s)\n' \
      "$num" "$name" "$line" "$active"
  elif (( in_active )); then
    printf 'step %s (%s) at line %s, %s (the active block)\n' "$num" "$name" "$line" "$own"
  else
    printf 'step %s (%s) at line %s, %s (an older block; the active block is %s)\n' \
      "$num" "$name" "$line" "$own" "$active"
  fi
}

checklist_next_actionable() {
  local file="$1"
  local after="${2:-0}"
  local start
  _checklist_active_into "$file"; start="$_CL_ACTIVE"
  awk -v after="$after" -v start="$start" '
    NR > start && match($0, /^- \[.\] +[0-9]+\./) {
      # POSIX 2-arg match() + substr() (mawk has no 3-arg capture array).
      g = substr($0, 4, 1)
      num = substr($0, RSTART, RLENGTH)
      sub(/^- \[.\] +/, "", num)
      sub(/\.$/, "", num)
      n = num + 0
      # Skip every line up to and including the `after` step (file order).
      if (after > 0 && !seen) { if (n == after) seen = 1; next }
      if (g == " " || g == "~") { print n; exit }
    }
  ' "$file"
}

stuck_kind() {
  local f="$1/STUCK" kind=""
  if [[ ! -e "$f" && ! -L "$f" ]]; then
    printf 'none\n'
    return 0
  fi
  if [[ -f "$f" && -r "$f" ]]; then
    kind="$(stuck_header_value "$f" Kind)" || kind=""
  fi
  printf '%s\n' "${kind:-stuck}"
  return 0
}

stuck_header_value() {
  awk -v key="$2:" '
    { sub(/\r$/, "") }
    /^[ \t]*$/ || /^## / { exit }
    index($0, key) == 1 {
      v = substr($0, length(key) + 1); gsub(/^[ \t]+|[ \t]+$/, "", v)
      if (v != "") { print v; exit }
    }' "$1" 2>/dev/null
}

# ---- scripts/lib/question-actions.sh ----

question_step() {
  local v name=""
  v="$(question_step_row "$1")" || return 1
  IFS=$' \t' read -r _ name _ <<< "$v"
  [[ -n "$name" ]] || return 1
  printf '%s\n' "$name"
}

question_answer_line() {
  local LC_ALL=C line on=0
  [[ -f "$1" ]] || return 1
  while IFS= read -r line || [[ -n "$line" ]]; do
    line="${line%$'\r'}"
    if (( ! on )); then
      [[ "$line" == "## How to answer" ]] && on=1
      continue
    fi
    if _question_answer_match "$line"; then
      printf '%s\n' "$line"
      return 0
    fi
  done < "$1"
  return 1
}

_question_scan() {
  local LC_ALL=C key="${2:-}" line on=0 fin=0
  local val_re='^[ ]+([^ ].*)$' done_re='^Done:[ ]+[^ ]'
  local -a body=()
  _QS_STATE="" _QS_VALUE=""
  [[ -f "$1" && -r "$1" ]] || return 1
  mapfile -t body 2>/dev/null < "$1" || return 1
  for line in "${body[@]}"; do
    line="${line//$'\r'/}"
    if (( ! on )); then
      [[ "$line" != "## Answer" ]] || on=1
      continue
    fi
    [[ ! "$line" =~ $done_re ]] || fin=1
    if [[ -n "$key" && -z "$_QS_VALUE" && "$line" == "$key:"* && "${line#"$key:"}" =~ $val_re ]]; then
      _QS_VALUE="${BASH_REMATCH[1]}"
    fi
  done
  if (( ! on )); then
    _QS_STATE=open
  elif (( fin )); then
    _QS_STATE="done"
  else
    _QS_STATE=unfinished
  fi
  return 0
}

_question_open_named() {
  local dir="$1/questions" step="$2" want="$3" f name nn kind best="" bestn=-1
  [[ -d "$dir" ]] || return 0
  for f in "$dir"/*.md; do
    [[ -f "$f" ]] || continue
    name="${f##*/}"
    nn="${name%%-*}"
    [[ "$nn" =~ ^[0-9]{2,4}$ && "$name" == "$nn-$step.md" ]] || continue
    kind=blocking
    [[ "$(stuck_header_value "$f" Blocking)" != no ]] || kind=notify-only
    [[ "$kind" == "$want" ]] || continue
    question_answered "$f" && continue
    if (( 10#$nn > bestn )); then bestn=$((10#$nn)); best="$f"; fi
  done
  [[ -z "$best" ]] || printf '%s\n' "$best"
}

question_list() {
  local d="$1" f name nn snn="" state step kind key i j word='^[^[:space:]]+$'
  local -a files=() nums=() names=() keys=() rows=()
  [[ -d "$d" ]] || return 1
  if [[ -e "$d/questions" || -L "$d/questions" ]]; then
    [[ -d "$d/questions" && -r "$d/questions" && -x "$d/questions" ]] || return 1
  fi
  if [[ -e "$d/STUCK" || -L "$d/STUCK" ]] && [[ "$(stuck_kind "$d")" == question ]]; then
    snn="$(question_number "$d/STUCK")" || snn=""
    files+=("$d/STUCK") nums+=("${snn:--}") names+=("")
  fi
  for f in "$d/questions"/*.md; do
    [[ -e "$f" || -L "$f" ]] || continue
    name="${f##*/}" nn="${name%%-*}"
    [[ "$nn" =~ ^[0-9]{2,4}$ && "$name" == "$nn-"*.md ]] || continue
    name="${name#"$nn-"}"
    files+=("$f") nums+=("$nn") names+=("${name%.md}")
  done
  for i in "${!files[@]}"; do
    f="${files[$i]}" nn="${nums[$i]}"
    if _question_scan "$f"; then state="$_QS_STATE"; else state=unfinished; fi
    # The takeover leftover: an open record with the STUCK's number.
    if [[ "$f" != "$d/STUCK" && "$state" == open && -n "$snn" ]] && (( 10#$nn == 10#$snn )); then
      continue
    fi
    step="$(question_step "$f" 2>/dev/null)" || step=""
    [[ "$step" =~ $word ]] || step="${names[$i]}"
    [[ "$step" =~ $word ]] || step=-
    kind=blocking
    [[ "$(stuck_header_value "$f" Blocking)" != no ]] || kind=notify-only
    key=-1
    [[ "$nn" == - ]] || key=$((10#$nn))
    # A stable insertion: no sort(1), and equal numbers keep their order.
    j=${#keys[@]}
    while (( j > 0 && keys[j - 1] > key )); do
      keys[j]="${keys[j - 1]}" rows[j]="${rows[j - 1]}"
      j=$((j - 1))
    done
    keys[j]="$key" rows[j]="$state"$'\t'"$nn"$'\t'"$step"$'\t'"$kind"$'\t'"$f"
  done
  (( ${#rows[@]} == 0 )) || printf '%s\n' "${rows[@]}"
  return 0
}

question_unfinished_record() {
  local list state nn blocking path
  _QU_STATE="" _QU_NN="" _QU_PATH=""
  list="$(question_list "$1")" || return 1
  while IFS=$'\t' read -r state nn _ blocking path; do
    [[ "$state" == unfinished && "$blocking" == blocking && "${path##*/}" == "$nn-$2.md" ]] || continue
    _question_scan "$path" || state=unreadable
    _QU_STATE="$state" _QU_NN="$nn" _QU_PATH="$path"
    return 0
  done <<< "$list"
  return 0
}

_question_report() {
  local subject="$1" project="$2" name="$3" d="$4" ind="$5"
  local label="$name" target="$name" list state nn step kind path mark="" reason note
  if [[ "$subject" == capture ]]; then
    label="capture $name" target="--capture $name"
  fi
  list="$(question_list "$d")" || return 1
  if [[ "$subject" == capture ]] && _question_stray_stuck "$d" "$list"; then
    printf '%sunreadable question: %s --: %s\n' "$ind" "$label" "$d/STUCK"
  fi
  [[ -n "$list" ]] || return 0
  while IFS=$'\t' read -r state nn step kind path; do
    if [[ "$state" == unfinished ]] && ! _question_scan "$path"; then
      printf '%sunreadable question: %s %s: %s\n' "$ind" "$label" "$nn" "$path"
    elif [[ "${path##*/}" == STUCK ]]; then
      if [[ "$subject" == issue ]]; then
        mark="no row"
        if [[ -f "$d/checklist.md" ]]; then
          mark="$(checklist_active_step_state_by_name "$d/checklist.md" "$step" 2>/dev/null)" || mark="no row"
        fi
        mark=" [$mark]"
      fi
      reason="$(question_reason "$path" || true)"
      printf '%sheld: %s question %s at %s%s: %s\n' "$ind" "$label" "$nn" "$step" "$mark" "$path"
      printf '%s  Reason: %s\n' "$ind" "${reason:-(no reason)}"
      if [[ "$state" == open ]]; then
        printf '%s  Answer: ' "$ind"
        question_answer_line "$path" || printf '(no answer line)\n'
      else
        # The list's `-` is no number: the builder then prints its pointer.
        [[ "$nn" != - ]] || nn=""
        printf '%s  Finish: ' "$ind"
        question_finish_line "$project" "$target" "$nn" || true
      fi
    elif [[ "$state" == open ]]; then
      note=""
      [[ "$kind" == blocking ]] || note=" ($kind)"
      printf '%sopen question: %s %s at %s%s: %s\n' "$ind" "$label" "$nn" "$step" "$note" "$path"
    elif [[ "$state" == unfinished ]]; then
      printf '%sunfinished answer: %s %s at %s: %s\n' "$ind" "$label" "$nn" "$step" "$path"
      printf '%s  Finish: ' "$ind"
      question_finish_line "$project" "$target" "$nn" || true
    fi
  done <<< "$list"
  return 0
}
