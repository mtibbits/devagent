#!/usr/bin/env bats
# bats file_tags=gitbash
# #1279: the SessionStart hook prints what `bash scripts/where.sh <project>` prints,
# byte for byte, whichever path makes it: the in-process renderer
# (hooks/lib/rehydrate.sh, one `_toml.py where-read` start) or, for any input the
# renderer does not fully understand, where.sh itself (a DEFER). Nothing is kept
# between runs, so every input change shows at the next run.
#
# _equiv runs where.sh and then the hook over the same fixture and compares bytes;
# no frozen output is checked in. Each run's python3 starts are logged by a PATH
# shim, and PATH_TAKEN names the path the hook took:
#   native  exactly one start, `_toml.py where-read`
#   defer   where.sh's starts (the first is its config `dump`), with or without ONE
#           where-read before them
#   none    no python3 start
#   other   anything else
# PATH_WR counts the where-read lines. D1/D2 and a missing or unsourceable renderer
# defer before the read (PATH_WR 0); every other defer reads first (PATH_WR 1).
#
# Fixtures are fx_<name> functions; the W1 leg replays them against a base tree's
# where.sh when WHERE_BASE_TREE is set. The B5 differential runs on Linux only.
# Git Bash wall time and the shard row: scripts/ci/gitbash-times.txt.

REPO="${BATS_TEST_DIRNAME}/.."
# #585: bare-setup file (no `load`), so the #322 guard is sourced directly.
. "${BATS_TEST_DIRNAME}/lib/hermetic-env.bash"
. "${BATS_TEST_DIRNAME}/lib/python3-spawn-log.bash"
# The production writers (stuck_render, question_render) for STUCK files and
# question records.
. "$REPO/scripts/lib/paths.sh"
. "$REPO/scripts/lib/io.sh"
. "$REPO/scripts/lib/checklist.sh"
. "$REPO/scripts/lib/question-actions.sh"

HDR='devAgent — session rehydration (/devagent:catchup for the deep view):'
CREATED=2026-12-08T10:00:00+00:00

# Every where.sh fixture W1 replays (the E10 cases are added per locale).
W1_FX=(e1a e1b e2 e2p e3 e4 e5 e6 e6a e7 e8 e9 b6 pinbad
  d1 d2 d3_unconf d3_tab d3_empty d4_absent d4_empty d4_user
  d5_noissuedir d5_pinnodevdoc d5_ckdir s4
  d6_nofinal d6_nul d6_stuck d6_rec d6_heldck d7_qfile d7_stuckdir
  d9 d10 x110 x140pad x140noname)
E10_CASES=(crlf tab vt lz ooo headnorows utf8lead crlfstuck tab2 tabbang stucktab headtab bst glyph crcrq crcrhead)
E10_NATIVE=" crlf tab lz ooo crlfstuck tab2 tabbang stucktab headtab bst crcrq crcrhead glyph "

setup() {
  ORIG_HOME="$HOME"
  QF="$BATS_TEST_TMPDIR/q.md"
  cat > "$QF" <<'Q'
## Question

Proceed with round 4?

## Impediment

improve found 14 bugs after round 3 of 3.

## Options

- `a` (recommended) Run round 4.
- `b` Stop and prune.

## Evidence

analysis/2026-11-20-improve.md
Q
  _reset
}

# _reset: a fresh fixture home T (DA_HOME under it), no pins, the default tree.
_reset() {
  T="$(mktemp -d "$BATS_TEST_TMPDIR/c.XXXXXX")"
  DA="$T/da"; mkdir -p "$DA/state"
  export DA_HOME="$DA"
  unset DEVAGENT_ACTIVE_PROJECT DEVAGENT_ACTIVE_ISSUE DEVAGENT_TEST_DEVDOC
  export HOME="$ORIG_HOME" LC_ALL=C.UTF-8
  ROOT="$REPO" SHIM_MODE="" P="" WIT_RC=- WIT_NOT=""
  WITS=()
}

# ---- fixture writers --------------------------------------------------------

_dd() { printf '%s\n' "$T/dd-$1"; }

# _mk_project <name> [<toml line>...]: a [project.<name>] table (the gate on in
# [defaults] when the file is new). devdoc_dir defaults to $T/dd-<name>; a
# `devdoc_dir…` line replaces it and `--no-devdoc` leaves it out.
_mk_project() {
  local name="$1" l dd=1
  shift
  [ -f "$DA/config.toml" ] || printf '[defaults]\nsession_rehydrate = true\n' > "$DA/config.toml"
  for l in "$@"; do case $l in devdoc_dir*|--no-devdoc) dd=0 ;; esac; done
  {
    printf '\n[project.%s]\nsource_dir = "%s"\n' "$name" "$T/src-$name"
    if (( dd )); then printf 'devdoc_dir = "%s"\n' "$T/dd-$name"; fi
    for l in "$@"; do [ "$l" = --no-devdoc ] || printf '%s\n' "$l"; done
  } >> "$DA/config.toml"
}

_pointer() { printf 'active_project = "%s"\n' "$1" > "$DA/state/_active.toml"; }

# _cfg: projects acme and beta, the pointer at acme.
_cfg() { _mk_project acme; _mk_project beta; _pointer acme; }

# _mk_state <project> <active|-> <issue_dir|-> [<parked key>...]: `-` leaves the
# key out.
_mk_state() {
  local p="$1" a="$2" d="$3" k
  shift 3
  {
    if [ "$a" != - ]; then printf 'active_issue = "%s"\n' "$a"; fi
    if [ "$d" != - ]; then printf 'issue_dir = "%s"\n' "$d"; fi
    if (( $# )); then
      printf '\n[parked]\n'
      for k in "$@"; do printf '%s = true\n' "$k"; done
    fi
  } > "$DA/state/$p.toml"
}

# _mk_issue <devdoc> <issue> <done-through> [<glyph>]: <devdoc>/<issue>/checklist.md
# from templates/checklist-standard.md, every pending row up to <done-through>
# marked [x] and the next pending row given <glyph>. Sets CK.
_mk_issue() {
  local d="$1/$2"
  mkdir -p "$d"
  sed -e "s/{{ISSUE_ID}}/$2/" -e "s/{{CREATED_AT}}/$CREATED/" "$REPO/templates/checklist-standard.md" \
    | awk -v done="$3" -v g="${4:-}" '
        match($0, /^- \[.\] +[0-9]+\./) {
          n = substr($0, RSTART, RLENGTH); sub(/^- \[.\] +/, "", n); sub(/\.$/, "", n)
          c = substr($0, 4, 1)
          if (n + 0 <= done + 0 && c == " ") $0 = substr($0, 1, 3) "x" substr($0, 5)
          else if (g != "" && !set && c == " ") { $0 = substr($0, 1, 3) g substr($0, 5); set = 1 }
        }
        { print }' > "$d/checklist.md"
  CK="$d/checklist.md"
}

# _mark_last <file> <num> <glyph>: the glyph of the LAST row numbered <num>.
_mark_last() {
  awk -v n="$2" -v g="$3" '
    NR == FNR {
      if (match($0, /^- \[.\][ \t]+[0-9]+\./)) {
        s = substr($0, RSTART, RLENGTH); sub(/^- \[.\][ \t]+/, "", s); sub(/\.$/, "", s)
        if (s + 0 == n + 0) last = FNR
      }
      next
    }
    FNR == last { $0 = substr($0, 1, 3) g substr($0, 5) }
    { print }' "$1" "$1" > "$1.tmp" && mv "$1.tmp" "$1"
}

# _rev2 <checklist>: append a Revision 2 block as revise.sh does (at the end), with
# its rows 2 and 4 done and 5 in progress.
_rev2() {
  sed 's/{{N}}/2/' "$REPO/templates/revision_block.md" >> "$1"
  _mark_last "$1" 2 x; _mark_last "$1" 4 x; _mark_last "$1" 5 '~'
}

_tabs() { sed -i -E 's/^(- \[.\]) +([0-9]+\.) /\1\t\2\t/' "$1"; }
_crlf() { sed -i 's/$/\r/' "$1"; }
# CR CR LF: what a text-mode writer makes of CRLF text. Git Bash's awk and sed read
# in text mode and drop one CR before each LF; Linux's keep it.
_crcr() { sed -i 's/$/\r\r/' "$1"; }
_strip_final_lf() { local c; c="$(cat "$1")"; printf '%s' "$c" > "$1"; }

# _stuck <issue-dir> <N> <name> [<kind>]: a STUCK by the production writer.
_stuck() { stuck_render "$2" "$3" "tests fail after the change" "8 branch" "$CREATED" ${4:+"$4"} > "$1/STUCK"; }

# _qstuck <project> <issue-dir> <NN> <step> <N>: a question STUCK (question_render).
_qstuck() {
  question_render "$QF" "$1" "${2##*/}" "$4" "$5" "$4: needs a decision" "4 scope" "$3" "$CREATED" > "$2/STUCK"
}

# _qrec <project> <issue-dir> <NN> <step> open|notify|unfinished|done: a question
# record questions/<NN>-<step>.md (question_render; notify-only adds the header
# line hold.sh adds; unfinished/done append the answer block).
_qrec() {
  local f="$2/questions/$3-$4.md"
  mkdir -p "$2/questions"
  if [ "$5" = notify ]; then
    question_render "$QF" "$1" "${2##*/}" "$4" 9 "$4: fyi" "4 scope" "$3" "$CREATED" | sed '1a Blocking:    no' > "$f"
  else
    question_render "$QF" "$1" "${2##*/}" "$4" 9 "$4: needs a decision" "4 scope" "$3" "$CREATED" > "$f"
  fi
  case $5 in
    unfinished) _answer "$f" ;;
    done) _answer "$f" "$CREATED" ;;
  esac
  REC="$f"
}

# _answer <file> [<done>]: the `## Answer` block (#964's format), Done: when given.
_answer() {
  printf '\n## Answer\n\nOption:      a\nText:        (none)\n' >> "$1"
  if [ -n "${2:-}" ]; then printf 'Done:        %s\n' "$2" >> "$1"; fi
}

# ---- the runner -------------------------------------------------------------

# _shim_fake <bindir> <log> <mode>: python3_spawn_log_install's log line, then a
# where-read call answered per <mode> (every other call runs the real python3):
#   fail       exit 1, nothing printed
#   five       the real records minus the last
#   reorder    the real records with devdoc and state swapped
#   mistag     the real records with the parked tag misspelled
#   otherproj  the real records with another project echoed
_shim_fake() {
  local real
  real="$(command -v python3)"
  case $real in /*) ;; *) echo "_shim_fake: python3 is '$real'" >&2; return 1 ;; esac
  mkdir -p "$1"; : >> "$2"
  {
    printf '#!/usr/bin/env bash\n'
    printf 'LOG=%q REAL=%q MODE=%q\n' "$2" "$real" "$3"
    cat <<'EOF'
{ printf 'py'; for _a in "$@"; do printf '\t%s' "$_a"; done; printf '\n'; } >> "$LOG"
[ "${2:-}" = where-read ] || exec "$REAL" "$@"
[ "$MODE" != fail ] || exit 1
out="$("$REAL" "$@")" || exit $?
mapfile -t R <<< "$out"
case $MODE in
  five)      printf '%s\n' "${R[@]:0:5}" ;;
  reorder)   printf '%s\n' "${R[0]}" "${R[2]}" "${R[1]}" "${R[@]:3}" ;;
  mistag)    R[5]="parkd${R[5]#parked}"; printf '%s\n' "${R[@]}" ;;
  otherproj) R[0]=$'project\tzzz'; printf '%s\n' "${R[@]}" ;;
esac
EOF
  } > "$1/python3"
  chmod +x "$1/python3"
}

# _path_of <log>: PATH_TAKEN and PATH_WR (see the header).
_path_of() {
  local -a L=()
  local i wr=0 pos=-1
  [ ! -f "$1" ] || mapfile -t L < "$1"
  for i in "${!L[@]}"; do
    case ${L[i]} in *$'\t'where-read$'\t'*|*$'\t'where-read) wr=$((wr + 1)); pos=$i ;; esac
  done
  PATH_WR=$wr
  if (( ${#L[@]} == 0 )); then PATH_TAKEN=none
  elif (( ${#L[@]} == 1 && wr == 1 )); then PATH_TAKEN=native
  elif (( (wr == 0 || (wr == 1 && pos == 0)) && ${#L[@]} > wr )) \
       && [[ ${L[wr]} == *$'\t'dump$'\t'* || ${L[wr]} == *$'\t'dump ]]; then PATH_TAKEN=defer
  else PATH_TAKEN=other
  fi
}

# _hook_run: the hook from $ROOT as an executable, stdin `{}`, the shim first on
# PATH. Sets EQ_DIR (h.out, h.err, py.log), HOOK_RC, PATH_TAKEN, PATH_WR.
_hook_run() {
  EQ_DIR="$(mktemp -d "$BATS_TEST_TMPDIR/eq.XXXXXX")"
  if [ -z "$SHIM_MODE" ]; then
    python3_spawn_log_install "$EQ_DIR/bin" "$EQ_DIR/py.log" || return 1
  else
    _shim_fake "$EQ_DIR/bin" "$EQ_DIR/py.log" "$SHIM_MODE" || return 1
  fi
  HOOK_RC=0
  printf '{}' | PATH="$EQ_DIR/bin:$PATH" "$ROOT/hooks/session-rehydrate.sh" \
    > "$EQ_DIR/h.out" 2> "$EQ_DIR/h.err" || HOOK_RC=$?
  _path_of "$EQ_DIR/py.log"
}

# _equiv <project>: where.sh's stdout/stderr/rc (EQ_WRC), then the hook. The hook
# exits 0 with empty stderr; when where.sh exits 0 with non-empty stdout (trailing
# LFs stripped) the hook prints the header, LF, that stdout and LF, else nothing.
_equiv() {
  local w wd
  wd="$(mktemp -d "$BATS_TEST_TMPDIR/w.XXXXXX")"
  EQ_WRC=0
  (cd "$ROOT" && bash scripts/where.sh "$1") > "$wd/w.out" 2> "$wd/w.err" || EQ_WRC=$?
  _hook_run || { echo "_equiv: shim not installed" >&2; return 1; }
  cp "$wd/w.out" "$wd/w.err" "$EQ_DIR/"
  [ "$HOOK_RC" -eq 0 ] || { echo "_equiv: hook rc $HOOK_RC" >&2; return 1; }
  if [ -s "$EQ_DIR/h.err" ]; then echo "_equiv: hook stderr:" >&2; cat "$EQ_DIR/h.err" >&2; return 1; fi
  w="$(cat "$EQ_DIR/w.out")"
  if [ "$EQ_WRC" -eq 0 ] && [ -n "$w" ]; then
    printf '%s\n%s\n' "$HDR" "$w" > "$EQ_DIR/exp"
  else
    : > "$EQ_DIR/exp"
  fi
  if ! cmp -s "$EQ_DIR/exp" "$EQ_DIR/h.out"; then
    echo "_equiv: hook stdout is not where.sh's (where rc $EQ_WRC):" >&2
    diff "$EQ_DIR/exp" "$EQ_DIR/h.out" >&2
    return 1
  fi
}

# _check <path|-> <where-read count|->: _equiv "$P", the fixture's witnesses
# (WIT_RC 0|nz|-, every WITS line in where.sh's stdout, WIT_NOT absent), then the
# path. VERDICT is `ok` or the first failure; a path failure starts `path:`.
_check() {
  local w
  VERDICT=ok
  if ! _equiv "$P"; then VERDICT="equiv: the hook's output is not where.sh's"; return 1; fi
  case $WIT_RC in
    0) [ "$EQ_WRC" -eq 0 ] || { VERDICT="witness: where.sh rc $EQ_WRC, want 0"; return 1; } ;;
    nz) [ "$EQ_WRC" -ne 0 ] || { VERDICT="witness: where.sh rc 0, want non-zero"; return 1; } ;;
  esac
  for w in "${WITS[@]}"; do
    grep -qF -- "$w" "$EQ_DIR/w.out" || { VERDICT="witness: '$w' not in where.sh's stdout"; return 1; }
  done
  if [ -n "$WIT_NOT" ] && grep -qF -- "$WIT_NOT" "$EQ_DIR/w.out"; then
    VERDICT="witness: '$WIT_NOT' in where.sh's stdout"; return 1
  fi
  if [ "$1" != - ] && [ "$PATH_TAKEN" != "$1" ]; then
    VERDICT="path: PATH_TAKEN=$PATH_TAKEN, want $1 ($(wc -l < "$EQ_DIR/py.log") python3 start(s), $PATH_WR where-read)"
    return 1
  fi
  if [ "$2" != - ] && [ "$PATH_WR" != "$2" ]; then
    VERDICT="path: $PATH_WR where-read line(s), want $2 (PATH_TAKEN=$PATH_TAKEN)"
    return 1
  fi
}

# _leg <fx> <path> <wr>: one fixture in this shell (errexit applies to the build).
_leg() {
  _reset
  "fx_$1"
  _check "$2" "$3" || { echo "leg $1: $VERDICT" >&2; return 1; }
}

# _one <fx> <path> <wr>: one fixture in a subshell; prints its VERDICT.
_one() {
  (
    _reset
    "fx_$1" > /dev/null || { echo "build: fx_$1 failed"; exit 0; }
    _check "$2" "$3"
    printf '%s\n' "$VERDICT"
  )
}

# _cases <path> <wr> <fx>...: every fixture, then: no equivalence or witness
# failure, every case executed, no path failure (reported last, as RED).
_cases() {
  local want="$1" wr="$2" fx v n=0
  local -a bad=() red=()
  shift 2
  for fx in "$@"; do
    v="$(_one "$fx" "$want" "$wr")"
    n=$((n + 1))
    case $v in ok) ;; path:*) red+=("$fx: $v") ;; *) bad+=("$fx: $v") ;; esac
  done
  if (( ${#bad[@]} )); then printf 'FAIL %s\n' "${bad[@]}" >&2; return 1; fi
  [ "$n" -eq "$#" ] || { echo "executed $n of $# cases" >&2; return 1; }
  if (( ${#red[@]} )); then printf 'RED %s\n' "${red[@]}" >&2; return 1; fi
}

# _silent: the hook printed nothing, exited 0, wrote no stderr.
_silent() {
  [ "$HOOK_RC" -eq 0 ] || { echo "hook rc $HOOK_RC" >&2; return 1; }
  if [ -s "$EQ_DIR/h.out" ]; then echo "hook printed:" >&2; cat "$EQ_DIR/h.out" >&2; return 1; fi
  if [ -s "$EQ_DIR/h.err" ]; then echo "hook stderr:" >&2; cat "$EQ_DIR/h.err" >&2; return 1; fi
}

# _one_read: the log holds exactly one start, the where-read (where.sh never ran).
_one_read() {
  local n
  n="$(wc -l < "$EQ_DIR/py.log")"
  [ "$n" -eq 1 ] && [ "$PATH_WR" -eq 1 ] || {
    echo "path: $n python3 start(s), $PATH_WR where-read; want only the where-read" >&2
    return 1
  }
}

# ---- fixtures: native -------------------------------------------------------

fx_e1a() { _cfg; _mk_state acme "" ""; P=acme; WIT_RC=0; WITS=("Active issue: (none)"); WIT_NOT="Parked:"; }
fx_e1b() { _cfg; P=acme; WIT_RC=0; WITS=("Active issue: (none)"); WIT_NOT="Parked:"; }

# The working state: step 9 in progress, two parked, one with an unfinished answer.
fx_e2() {
  local dd; dd="$(_dd acme)"
  _cfg
  _mk_issue "$dd" Issue-1 8 '~'
  _mk_issue "$dd" Issue-2 4 '~'
  _qrec acme "$dd/Issue-2" 01 improve unfinished
  _mk_issue "$dd" Issue-3 2 '~'
  _mk_state acme Issue-1 "$dd/Issue-1" Issue-2 Issue-3
  CK_E2="$dd/Issue-1/checklist.md" P=acme WIT_RC=0
  WITS=("Current step: 9 (implement) [~]" "Next step: 10 (quality)" "Parked: Issue-2,Issue-3"
    "unfinished answer: Issue-2 01 at improve" "Run /devagent:next to execute the next step.")
}
fx_e2p() { fx_e2; export DEVAGENT_ACTIVE_PROJECT=acme DEVAGENT_ACTIVE_ISSUE=Issue-1; }

fx_e3() {
  local dd; dd="$(_dd acme)"
  _cfg; _mk_issue "$dd" Issue-1 24; _mk_state acme Issue-1 "$dd/Issue-1"
  P=acme WIT_RC=0; WITS=("All steps complete.")
}

fx_e4() {
  local dd; dd="$(_dd acme)"
  _cfg; _mk_issue "$dd" Issue-1 8 '!'; _stuck "$dd/Issue-1" 9 implement
  _mk_state acme Issue-1 "$dd/Issue-1"
  P=acme WIT_RC=0; WITS=("Current step: 9 (implement) [!]" "Run /devagent:unstuck to clear.")
}

# #880: the [!] row is in Revision 1; the active block is Revision 2.
fx_e5() {
  local dd; dd="$(_dd acme)"
  _cfg; _mk_issue "$dd" Issue-1 14 '!'; _rev2 "$CK"; _stuck "$dd/Issue-1" 15 review
  _mk_state acme Issue-1 "$dd/Issue-1"
  P=acme WIT_RC=0
  WITS=("Current step: 5 (improve) [~]" "[!] step 15 (review) at line" "an older block; the active block is Revision 2")
}

# #1244: parked issues with an open record, a notify-only record, an unfinished
# answer, a done record, a question STUCK, and none.
fx_e6() {
  local dd; dd="$(_dd acme)"
  _cfg
  _mk_issue "$dd" Issue-1 8 '~'
  _mk_issue "$dd" Issue-2 4 '~'; _qrec acme "$dd/Issue-2" 01 improve open
  _mk_issue "$dd" Issue-3 3 '~'; _qrec acme "$dd/Issue-3" 01 scope notify
  _mk_issue "$dd" Issue-4 1 '~'; _qrec acme "$dd/Issue-4" 02 draft unfinished
  _mk_issue "$dd" Issue-5 6 '~'; _qrec acme "$dd/Issue-5" 01 prune "done"
  _mk_issue "$dd" Issue-6 4 '!'; _qstuck acme "$dd/Issue-6" 03 improve 5
  _mk_issue "$dd" Issue-7 2 '~'
  _mk_state acme Issue-1 "$dd/Issue-1" Issue-2 Issue-3 Issue-4 Issue-5 Issue-6 Issue-7
  P=acme WIT_RC=0
  WITS=("open question: Issue-2 01 at improve" "open question: Issue-3 01 at scope (notify-only)"
    "unfinished answer: Issue-4 02 at draft" "held: Issue-6 question 03 at improve [!]")
  WIT_NOT="Issue-5 01"
}

# The active issue held by a question STUCK: no "Run /devagent:next" line.
fx_e6a() {
  local dd; dd="$(_dd acme)"
  _cfg; _mk_issue "$dd" Issue-1 8 '~'; _qstuck acme "$dd/Issue-1" 02 implement 9
  _mk_state acme Issue-1 "$dd/Issue-1"
  P=acme WIT_RC=0
  WITS=("held: Issue-1 question 02 at implement [~]" "Answer: /devagent:answer acme Issue-1 02 a")
  WIT_NOT="Run /devagent:next"
}

# Pinned to beta/Issue-7 while the pointer names acme and beta's state Issue-8.
fx_e7() {
  local dd; dd="$(_dd beta)"
  _cfg
  _mk_issue "$(_dd acme)" Issue-1 8 '~'; _mk_state acme Issue-1 "$(_dd acme)/Issue-1"
  _mk_issue "$dd" Issue-7 11 '~'; _mk_issue "$dd" Issue-8 3 '~'
  _mk_state beta Issue-8 "$dd/Issue-8"
  export DEVAGENT_ACTIVE_PROJECT=beta DEVAGENT_ACTIVE_ISSUE=Issue-7
  P=beta WIT_RC=0; WITS=("Project: beta" "Active issue: Issue-7" "Current step: 12 (commit) [~]")
}

# No pin, no pointer, exactly one [project.x].
fx_e8() {
  local dd; dd="$(_dd solo)"
  _mk_project solo; _mk_issue "$dd" Issue-1 8 '~'; _mk_state solo Issue-1 "$dd/Issue-1"
  P=solo WIT_RC=0; WITS=("Project: solo" "Current step: 9 (implement) [~]")
}

fx_e9() {
  _cfg; printf 'active_issue = = "x\n[parked\n' > "$DA/state/acme.toml"
  P=acme WIT_RC=0; WITS=("Active issue: (none)" "No active issue."); WIT_NOT="Parked:"
}

# B6: pinned, devdoc_dir = "~/…".
fx_b6() {
  export HOME="$T/home"; mkdir -p "$HOME"
  _mk_project acme 'devdoc_dir = "~/dd"'; _mk_project beta; _pointer acme
  _mk_issue "$HOME/dd" Issue-1 8 '~'
  export DEVAGENT_ACTIVE_PROJECT=acme DEVAGENT_ACTIVE_ISSUE=Issue-1
  P=acme WIT_RC=0; WITS=("Active issue: Issue-1" "Current step: 9 (implement) [~]")
}

# Pinned, state file unparseable: the pin keeps its issue; no Parked line.
fx_pinbad() {
  _cfg; _mk_issue "$(_dd acme)" Issue-1 8 '~'
  printf 'active_issue = = "x\n' > "$DA/state/acme.toml"
  export DEVAGENT_ACTIVE_PROJECT=acme DEVAGENT_ACTIVE_ISSUE=Issue-1
  P=acme WIT_RC=0; WITS=("Active issue: Issue-1" "Next step: 10 (quality)"); WIT_NOT="Parked:"
}

# ---- fixtures: E10 row matrix (LC_ALL from E10_LC) --------------------------

_e10_base() {
  local dd g="${2-}"; dd="$(_dd acme)"
  [ -n "$g" ] || g='~'
  _cfg; _mk_issue "$dd" Issue-1 "${1:-8}" "$g"; _mk_state acme Issue-1 "$dd/Issue-1"
  ID="$dd/Issue-1" P=acme WIT_RC=0
}
_e10_lc() { export LC_ALL="${E10_LC:-C.UTF-8}"; }
fx_e10_crlf() { _e10_base; _crlf "$CK"; WITS=("Current step: 9 (implement) [~]" "Next step: 10 (quality)"); _e10_lc; }
# checklist_next_actionable matches spaces only: TAB rows have no Next step line.
fx_e10_tab() { _e10_base; _tabs "$CK"; WITS=("Current step: 9 (implement) [~]"); WIT_NOT="Next step:"; _e10_lc; }
fx_e10_vt() { _e10_base; sed -i -E "s/^(- \[.\]) +(9\.) /\1"$'\v'"\2"$'\v'"/" "$CK"; WITS=("Active issue: Issue-1"); _e10_lc; }
# B9: a padded current row, an unpadded next row.
fx_e10_lz() { _e10_base; sed -i 's/^- \[~\]  9\. /- [~] 09. /' "$CK"; WITS=("Current step: 09 (implement) [~]" "Next step: 10 (quality)"); _e10_lc; }
fx_e10_ooo() {
  _e10_base
  awk '/^- \[.\] 10\. /{ h = $0; next } /^- \[.\] 11\. /{ print; print h; next } { print }' "$CK" > "$CK.tmp" && mv "$CK.tmp" "$CK"
  WITS=("Next step: 11 (document)"); _e10_lc
}
fx_e10_headnorows() { _e10_base; printf '\n## Revision 2\n' >> "$CK"; WIT_RC=nz; _e10_lc; }
fx_e10_utf8lead() { _e10_base; LC_ALL=C sed -i "s/^- \[-\]  3\. spike\$/&"$'\xe2'"/" "$CK"; WITS=("Current step: 9 (implement) [~]"); _e10_lc; }
fx_e10_crlfstuck() { _e10_base 8 '!'; _stuck "$ID" 9 implement; _crlf "$ID/STUCK"; WITS=("Run /devagent:unstuck to clear."); _e10_lc; }
fx_e10_tab2() { _e10_base 24; _rev2 "$CK"; _tabs "$CK"; WITS=("Current step: 5 (improve) [~]"); WIT_NOT="Next step:"; _e10_lc; }
fx_e10_tabbang() {
  _e10_base 14 '!'; _rev2 "$CK"; _tabs "$CK"; _stuck "$ID" 15 review
  WITS=("an older block; the active block is Revision 2"); _e10_lc
}
fx_e10_stucktab() {
  _e10_base 8 '!'
  { stuck_render 9 implement "tests fail after the change" "8 branch" "$CREATED"
    printf '\t\nDetail after a TAB-only line.\n'; } > "$ID/STUCK"
  WITS=("Detail after a TAB-only line."); _e10_lc
}
fx_e10_headtab() {
  _e10_base 14 '!'; _rev2 "$CK"; sed -i 's/^## Revision 2$/&\t/' "$CK"; _stuck "$ID" 15 review
  WITS=("Revision 1 (an older block; the active block is Revision 2)"); _e10_lc
}
# A question STUCK, its record and the checklist, every line ending CR CR LF.
fx_e10_crcrq() {
  _e10_base 14 '!'; _rev2 "$CK"; _qstuck acme "$ID" 02 review 15; _qrec acme "$ID" 02 review open
  _crcr "$CK"; _crcr "$ID/STUCK"; _crcr "$ID/questions/02-review.md"
  WITS=("Active issue: Issue-1"); _e10_lc
}
# `## Revision` headings ending CR CR LF, read for the [!] row's label.
fx_e10_crcrhead() {
  _e10_base 14 '!'; _rev2 "$CK"; sed -i 's/^## Revision .*$/&\r\r/' "$CK"; _stuck "$ID" 15 review
  WITS=("the active block is Revision 2"); _e10_lc
}
fx_e10_bst() {
  _e10_base
  sed -i 's/^- \[~\]  9\. implement$/- [ ]\\9. implement\n- [ ]t9. implement\n&/' "$CK"
  WITS=("Current step: 9 (implement) [~]" "Next step: 10 (quality)"); _e10_lc
}
fx_e10_glyph() { _e10_base; sed -i 's/^- \[x\]  8\. branch$/- [✓]  8. branch/' "$CK"; WITS=("Active issue: Issue-1"); _e10_lc; }

# B5's generated row (GEN_G glyph, GEN_S separator, GEN_N number, GEN_H heading).
fx_gen() {
  local dd i; dd="$(_dd acme)"
  _cfg; mkdir -p "$dd/Issue-1"
  {
    printf '# Issue-1\n\n'
    if [ "$GEN_H" = 1 ]; then printf '## Revision 1\n\n'; fi
    for i in 0 1 2 3 4 5 6 7 8; do printf -- '- [x] %2d. s%s\n' "$i" "$i"; done
    printf -- '- [%s]%s%s. implement\n' "$GEN_G" "$GEN_S" "$GEN_N"
    printf -- '- [ ] 12. commit\n\n## Log\n'
  } > "$dd/Issue-1/checklist.md"
  _mk_state acme Issue-1 "$dd/Issue-1"
  P=acme WITS=("Active issue: Issue-1")
}

# ---- fixtures: defer triggers (D1-D8), D9 and D10 (native since #1290) and where.sh's exit sites (B9) ------

fx_d1() { fx_e2; DEVAGENT_TEST_DEVDOC="$(_dd acme)"; export DEVAGENT_TEST_DEVDOC; }
# where.sh dies inside $(active_resolve_issue …) (exit is not caught by || true): rc 1.
fx_d2() { fx_e2; export DEVAGENT_ACTIVE_ISSUE=a.b; WIT_RC=nz; WITS=("Project: acme"); }
# D3 (verb rc 4) and B9's config_require_project: a pin to an unconfigured project.
fx_d3_unconf() { fx_e2; export DEVAGENT_ACTIVE_PROJECT=ghost; P=ghost WIT_RC=nz; WITS=(); }
# B2: a TAB in devdoc_dir.
fx_d3_tab() {
  local dd; dd="$(_dd acme)"
  _mk_project acme "devdoc_dir = \"$dd\\tx\""; _mk_project beta; _pointer acme
  _mk_issue "$dd" Issue-1 8 '~'; _mk_issue "$dd" Issue-2 4 '~'; _qrec acme "$dd/Issue-2" 01 improve open
  _mk_state acme Issue-1 "$dd/Issue-1" Issue-2
  P=acme WIT_RC=0; WITS=("Current step: 9 (implement) [~]" "Parked: Issue-2"); WIT_NOT="open question"
}
# B2: `"" = true` under [parked].
fx_d3_empty() {
  local dd; dd="$(_dd acme)"
  _cfg; _mk_issue "$dd" Issue-1 8 '~'; _mk_state acme Issue-1 "$dd/Issue-1" '""' Issue-2
  P=acme WIT_RC=0; WITS=("Parked: ,Issue-2")
}
# D4: devdoc_dir needed (parked issues) but absent, empty or ~user: where.sh prints
# `Parked:` without questions and exits 0.
_d4() {
  local dd="$T/dd-acme"
  _mk_project acme "$1"; _mk_project beta; _pointer acme
  _mk_issue "$dd" Issue-2 4 '~'; _qrec acme "$dd/Issue-2" 01 improve open
  _mk_state acme "" "" Issue-2 Issue-3
  P=acme WIT_RC=0; WITS=("Active issue: (none)" "Parked: Issue-2,Issue-3"); WIT_NOT="open question"
}
fx_d4_absent() { _d4 --no-devdoc; }
fx_d4_empty() { _d4 'devdoc_dir = ""'; }
fx_d4_user() { _d4 'devdoc_dir = "~nosuchuser1279/dd"'; }
# D5 and B9's no issue dir / no checklist.md.
fx_d5_noissuedir() {
  _cfg; _mk_issue "$(_dd acme)" Issue-1 8 '~'; _mk_state acme Issue-1 -
  P=acme WIT_RC=nz; WITS=("Active issue: Issue-1")
}
fx_d5_pinnodevdoc() {
  _mk_project acme --no-devdoc; _mk_project beta; _pointer acme
  _mk_issue "$T/dd-acme" Issue-1 8 '~'; _mk_state acme Issue-1 "$T/dd-acme/Issue-1"
  export DEVAGENT_ACTIVE_PROJECT=acme DEVAGENT_ACTIVE_ISSUE=Issue-1
  P=acme WIT_RC=nz; WITS=("Active issue: Issue-1")
}
fx_d5_ckdir() {
  local dd; dd="$(_dd acme)"
  _cfg; mkdir -p "$dd/Issue-1/checklist.md"; _mk_state acme Issue-1 "$dd/Issue-1"
  P=acme WIT_RC=nz; WITS=("Active issue: Issue-1")
}
fx_s4() {
  local dd; dd="$(_dd acme)"
  _cfg; mkdir -p "$dd/Issue-1"; _mk_state acme Issue-1 "$dd/Issue-1"
  P=acme WIT_RC=nz; WITS=("Active issue: Issue-1")
}
# D6: what _rh_load refuses.
fx_d6_nofinal() { fx_e2; _strip_final_lf "$CK_E2"; }
fx_d6_nul() { fx_e2; printf -- '- 2026-12-08 10:00  log: a \0 byte\n' >> "$CK_E2"; }
fx_d6_stuck() {
  local dd; dd="$(_dd acme)"
  _cfg; _mk_issue "$dd" Issue-1 8 '!'; _stuck "$dd/Issue-1" 9 implement; _strip_final_lf "$dd/Issue-1/STUCK"
  _mk_state acme Issue-1 "$dd/Issue-1"
  P=acme WIT_RC=0; WITS=("Run /devagent:unstuck to clear.")
}
fx_d6_rec() {
  local dd; dd="$(_dd acme)"
  _cfg; _mk_issue "$dd" Issue-1 8 '~'; _qrec acme "$dd/Issue-1" 01 implement open; _strip_final_lf "$REC"
  _mk_state acme Issue-1 "$dd/Issue-1"
  P=acme WIT_RC=0; WITS=("open question: Issue-1 01 at implement")
}
fx_d6_heldck() {
  local dd; dd="$(_dd acme)"
  _cfg; _mk_issue "$dd" Issue-1 8 '~'
  _mk_issue "$dd" Issue-6 4 '!'; _qstuck acme "$dd/Issue-6" 03 improve 5
  printf -- '- 2026-12-08 10:00  log: a \0 byte\n' >> "$dd/Issue-6/checklist.md"
  _mk_state acme Issue-1 "$dd/Issue-1" Issue-6
  P=acme WIT_RC=0; WITS=("held: Issue-6 question 03 at improve")
}
# E14: a parked question STUCK with no final LF. The loader refuses it, and a list that
# took the refusal for "no question" would drop the held: lines.
fx_d6_heldstuck() {
  local dd; dd="$(_dd acme)"
  _cfg; _mk_issue "$dd" Issue-1 8 '~'
  _mk_issue "$dd" Issue-6 4 '!'; _qstuck acme "$dd/Issue-6" 03 improve 5; _strip_final_lf "$dd/Issue-6/STUCK"
  _mk_state acme Issue-1 "$dd/Issue-1" Issue-6
  P=acme WIT_RC=0; WITS=("held: Issue-6 question 03 at improve [!]" "Answer: /devagent:answer acme Issue-6 03 a")
}
# E12: `Step:` headers of one word (no step: the file's name, or `-`) and of three (the
# second word), in records and in a question STUCK.
fx_e12() {
  local dd; dd="$(_dd acme)"
  _cfg
  _mk_issue "$dd" Issue-1 8 '~'
  _mk_issue "$dd" Issue-2 4 '~'
  _qrec acme "$dd/Issue-2" 01 improve open; sed -i 's/^Step: .*/Step:        implement/' "$REC"
  _qrec acme "$dd/Issue-2" 02 scope open; sed -i 's/^Step: .*/Step:        4 scope again/' "$REC"
  _mk_issue "$dd" Issue-3 4 '~'; _qstuck acme "$dd/Issue-3" 03 improve 5
  sed -i 's/^Step: .*/Step:        improve/' "$dd/Issue-3/STUCK"
  _mk_state acme Issue-1 "$dd/Issue-1" Issue-2 Issue-3
  P=acme WIT_RC=0
  WITS=("open question: Issue-2 01 at improve:" "open question: Issue-2 02 at scope:" "held: Issue-3 question 03 at - [no row]")
}
# D7.
fx_d7_qfile() {
  local dd; dd="$(_dd acme)"
  _cfg; _mk_issue "$dd" Issue-1 8 '~'; : > "$dd/Issue-1/questions"; _mk_state acme Issue-1 "$dd/Issue-1"
  P=acme WIT_RC=0; WITS=("Current step: 9 (implement) [~]"); WIT_NOT="Run /devagent:next"
}
fx_d7_stuckdir() {
  local dd; dd="$(_dd acme)"
  _cfg; _mk_issue "$dd" Issue-1 8 '~'; mkdir "$dd/Issue-1/STUCK"; _mk_state acme Issue-1 "$dd/Issue-1"
  P=acme WIT_RC=0; WITS=("Run /devagent:next to execute the next step.")
}
# D9: a step number of 10 digits, 2^31 (mawk prints it as 2.14748e+09).
fx_d9() {
  _e10_base; sed -i 's/^- \[~\]  9\. /- [~] 2147483648. /' "$CK"
  WITS=("Current step: 2147483648 (implement) [~]")
}
# D10 (B5): a byte >= 0x80 in a `- [` line.
fx_d10() { _e10_base; sed -i 's/^- \[x\]  8\. branch$/- [✓]  8. branch/' "$CK"; WITS=("Active issue: Issue-1"); }
# B9 no step rows, and the next row's name cannot be read.
fx_x110() {
  local dd; dd="$(_dd acme)"
  _cfg; mkdir -p "$dd/Issue-1"
  printf '# Issue-1\n\n## Revision 1\n\nno rows here\n\n## Log\n' > "$dd/Issue-1/checklist.md"
  _mk_state acme Issue-1 "$dd/Issue-1"
  P=acme WIT_RC=nz; WITS=("Active issue: Issue-1")
}
fx_x140pad() { _e10_base; sed -i 's/^- \[ \] 10\. quality$/- [ ] 010. quality/' "$CK"; WIT_RC=nz; WITS=("Current step: 9 (implement) [~]"); }
fx_x140noname() { _e10_base; sed -i 's/^- \[ \] 10\. quality$/- [ ] 10./' "$CK"; WIT_RC=nz; WITS=("Current step: 9 (implement) [~]"); }
# B9 _report_stall's sed on an unreadable STUCK.
fx_xsed() {
  local dd; dd="$(_dd acme)"
  _cfg; _mk_issue "$dd" Issue-1 8 '!'; _stuck "$dd/Issue-1" 9 implement; chmod 000 "$dd/Issue-1/STUCK"
  _mk_state acme Issue-1 "$dd/Issue-1"
  P=acme WIT_RC=nz
}
# A copied plugin root (hooks/, scripts/where.sh, scripts/lib/) as ROOT.
_copy_root() {
  local r="$T/root"
  mkdir -p "$r/scripts"
  cp -r "$REPO/hooks" "$r/"
  cp "$REPO/scripts/where.sh" "$r/scripts/"
  cp -r "$REPO/scripts/lib" "$r/scripts/"
  rm -rf "$r/scripts/lib/__pycache__"
  ROOT="$r"
}
fx_noroot_absent() { fx_e2; _copy_root; rm -f "$ROOT/hooks/lib/rehydrate.sh"; }
fx_noroot_broken() { fx_e2; _copy_root; printf 'if then (\n' > "$ROOT/hooks/lib/rehydrate.sh"; }

# ---- AC 1: equivalence --------------------------------------------------------

@test "E1 no active issue (idle, no parked): where.sh's output, native" {
  _cases native - e1a e1b
}

@test "E2 active issue at step 9 with a next step, two parked, one with an unfinished record: native" {
  _leg e2 native -
}

@test "E2p the working state pinned (DEVAGENT_ACTIVE_PROJECT + DEVAGENT_ACTIVE_ISSUE): native" {
  _leg e2p native -
}

@test "E3 all steps complete: native" {
  _leg e3 native -
}

@test "E4 [!] current step with a STUCK file: native" {
  _leg e4 native -
}

@test "E5 STUCK outside the active revision block (#880): native" {
  _leg e5 native -
}

@test "E6 parked issues with and without question records (#1244): native" {
  _leg e6 native -
}

@test "E6a active issue held by a question STUCK (no Run /devagent:next line): native" {
  _leg e6a native -
}

@test "E7 pinned session whose pin differs from the pointer: native" {
  _leg e7 native -
}

@test "E8 single-project fallback (no pin, no pointer, one [project.x]): native" {
  _leg e8 native -
}

@test "E9 unparseable state file: (none) and the hint, no Parked line, native" {
  _leg e9 native -
}

@test "B6 pinned with devdoc_dir = \"~/…\": native" {
  _leg b6 native -
}

@test "pinned + unparseable state keeps the pinned issue: native" {
  _leg pinbad native -
}

@test "E10 row matrix under LC_ALL=C and C.UTF-8 (CRLF, CR CR LF, TAB, VT, padding, order, headings, bytes, STUCK)" {
  local lc c want v n=0
  local -a bad=() red=()
  [ "${#E10_CASES[@]}" -eq 16 ]
  for lc in C C.UTF-8; do
    for c in "${E10_CASES[@]}"; do
      want=-
      case $E10_NATIVE in *" $c "*) want=native ;; esac
      # A line that ends inside a UTF-8 character defers, where the locale has them (D6).
      case $lc:$c in C:utf8lead) want=native ;; *:utf8lead) want=defer ;; esac
      v="$(E10_LC=$lc _one "e10_$c" "$want" -)"
      n=$((n + 1))
      case $v in ok) ;; path:*) red+=("$lc $c: $v") ;; *) bad+=("$lc $c: $v") ;; esac
    done
  done
  if (( ${#bad[@]} )); then printf 'FAIL %s\n' "${bad[@]}" >&2; false; fi
  [ "$n" -eq 32 ] || { echo "executed $n of 32 cases" >&2; false; }
  if (( ${#red[@]} )); then printf 'RED %s\n' "${red[@]}" >&2; false; fi
}

@test "B5 generated-alphabet differential: glyph x separator x number x heading (Linux only)" {
  case "$(uname -s)" in
    MINGW*|MSYS*|CYGWIN*) skip "Linux-only (B5): 168 cases x 2 runs take many minutes under Git Bash; the Linux suite runs it" ;;
  esac
  local g s n h v count=0
  local -a bad=()
  for g in ' ' x - '!' '~' '?' P; do
    for s in ' ' $'\t' $'\v'; do
      for n in 9 09 10 11; do
        for h in 1 0; do
          v="$(GEN_G=$g GEN_S=$s GEN_N=$n GEN_H=$h _one gen - -)"
          count=$((count + 1))
          [ "$v" = ok ] || bad+=("glyph='$g' sep=$(printf '%q' "$s") num=$n heading=$h: $v")
        done
      done
    done
  done
  if (( ${#bad[@]} )); then printf 'FAIL %s\n' "${bad[@]}" >&2; false; fi
  [ "$count" -eq 168 ]
}

# B10: the hook's process ceilings in each benchmark state, counted as
# tests/bench/command-starts.sh counts them (strace -ff, one file per process:
# forks = files - 1, programs = execve lines returning 0). The ceilings are the
# head values Task 7 measured (WSL, 2026-12-09); a rise fails here, on Linux CI.
# Run through its shebang, the hook's programs are env, bash, the gate awk, the
# pointer awk (unpinned only) and the one python3.
@test "E12 a Step: header of one word or of three words names the same step as where.sh" {
  _leg e12 native -
}

@test "E13 each devdoc file is opened at most once per render" {
  [ "$(uname -s)" = Linux ] || skip "strace leg is Linux-only"
  command -v strace >/dev/null || skip "strace not installed"
  strace -qq -e trace=openat -o /dev/null true 2>/dev/null || skip "strace cannot trace here"
  local fx got n=0
  local -a bad=()
  for fx in e2:2 e6:7 e6a:2 e4:2; do
    got="$(
      _reset; "fx_${fx%%:*}" > /dev/null
      printf '{}' | strace -f -qq -e trace=openat -o "$T/st" "$ROOT/hooks/session-rehydrate.sh" > "$T/out" 2>/dev/null
      [ -s "$T/out" ] || { echo "no output"; exit 0; }
      grep -oE "\"$T/dd-[^\"]*(\.md|/STUCK)\".*= [0-9]+\$" "$T/st" | sed -E 's/^"([^"]*)".*/\1/' | sort | uniq -c \
        | awk -v t="$T/" '{ n++; sub(t, "", $2); if ($1 > 1) twice = twice " " $2 "x" $1 } END { print n + 0 ":" twice }'
    )"
    n=$((n + 1))
    [ "$got" = "${fx#*:}:" ] || bad+=("${fx%%:*}: files:opened twice $got, want ${fx#*:} and none")
  done
  if (( ${#bad[@]} )); then printf 'FAIL %s\n' "${bad[@]}" >&2; false; fi
  [ "$n" -eq 4 ]
}

@test "B10 the hook's fork and program ceilings in each benchmark state (Linux strace)" {
  [ "$(uname -s)" = Linux ] || skip "strace leg is Linux-only"
  command -v strace >/dev/null || skip "strace not installed"
  strace -qq -e trace=execve -o /dev/null true 2>/dev/null || skip "strace cannot trace here"
  local fx want got n=0
  local -a bad=()
  for fx in e2:5:5 e2p:3:4 e1a:5:5; do
    want="${fx#*:}"
    got="$(
      _reset; "fx_${fx%%:*}" > /dev/null
      d="$(mktemp -d "$BATS_TEST_TMPDIR/st.XXXXXX")"
      printf '{}' | strace -ff -qq -e trace=execve,clone,clone3,fork,vfork -o "$d/p" \
        "$ROOT/hooks/session-rehydrate.sh" > "$d/out" 2>/dev/null
      [ -s "$d/out" ] || { echo "no output"; exit 0; }
      nfiles=$(find "$d" -name 'p.*' | wc -l)
      progs=$(cat "$d"/p.* | grep -cE '^execve\(.*\) = 0$')
      echo "$((nfiles - 1)):$progs"
    )"
    n=$((n + 1))
    case $got in
      *:*) (( ${got%%:*} <= ${want%%:*} && ${got#*:} <= ${want#*:} )) \
             || bad+=("${fx%%:*}: forks:programs $got over $want") ;;
      *) bad+=("${fx%%:*}: $got") ;;
    esac
    echo "# ${fx%%:*} forks:programs=$got ceiling=$want" >&3
  done
  if (( ${#bad[@]} )); then printf 'FAIL %s\n' "${bad[@]}" >&2; false; fi
  [ "$n" -eq 3 ]
}

# ---- AC 1: defer triggers keep the output (E11, B3, B9) ----------------------

@test "D1 (E11) DEVAGENT_TEST_DEVDOC set: defer, no where-read" {
  _leg d1 defer 0
}

@test "D2 (E11) invalid DEVAGENT_ACTIVE_ISSUE (a.b): defer, no where-read" {
  _leg d2 defer 0
}

@test "D3 where-read rc 4: unconfigured pin (config_require_project), TAB in devdoc_dir, \"\" = true under [parked]: defer" {
  _cases defer 1 d3_unconf d3_tab d3_empty
}

@test "D3 where-read echoes another project: defer" {
  _reset; fx_e2; SHIM_MODE=otherproj
  _check defer 1 || { echo "$VERDICT" >&2; false; }
}

@test "D4 devdoc_dir needed but absent, empty or ~user: defer; where.sh prints Parked: without questions, rc 0" {
  _cases defer 1 d4_absent d4_empty d4_user
}

@test "D5 issue dir empty, pinned without devdoc_dir, checklist.md not a regular file: defer" {
  _cases defer 1 d5_noissuedir d5_pinnodevdoc d5_ckdir
}

@test "D6 (E11) unloadable files: checklist without final LF, NUL in checklist, STUCK and record without final LF, held parked checklist with NUL: defer" {
  _cases defer 1 d6_nofinal d6_nul d6_stuck d6_rec d6_heldck
}

@test "E14 a parked question STUCK with no final LF defers and prints where.sh's held lines" {
  _leg d6_heldstuck defer 1
}

@test "D7 (E11) questions not a directory, STUCK a directory: defer" {
  _cases defer 1 d7_qfile d7_stuckdir
}

@test "D9 a step number of 10 or more digits: native, by where.sh's own reader" {
  _leg d9 native 1
}

@test "D10 (B5) a non-ASCII glyph in a step row: native, by where.sh's own reader" {
  _leg d10 native 1
}

@test "B9 where.sh's exit sites, no rows and a padded or nameless next row: defer" {
  _cases defer 1 x110 x140pad x140noname
}

@test "B9 _report_stall's sed on an unreadable STUCK: defer" {
  _reset; fx_xsed
  if [ -r "$(_dd acme)/Issue-1/STUCK" ]; then
    skip "chmod 000 leaves the STUCK readable here (Git Bash noacl, or root)"
  fi
  _check defer 1 || { echo "$VERDICT" >&2; false; }
}

@test "a missing or unsourceable hooks/lib/rehydrate.sh defers to where.sh: no where-read" {
  _cases defer 0 noroot_absent noroot_broken
}

# B4: the renderer checks every borrowed name before it starts python3. Called
# directly (a sabotaged library would break where.sh too), against a copied root
# whose question-actions.sh drops _question_scan; an intact copy is the control.
_rh_direct() {
  (
    PATH="$EQ_DIR/bin:$PATH"
    source "$REPO/hooks/lib/hook-common.sh"
    source "$REPO/hooks/lib/rehydrate.sh"
    rehydrate_render acme "$ROOT" 2>/dev/null
    echo "rc=$?"
  )
}

@test "B4 a borrowed name missing: rehydrate_render defers (rc 1) before python3" {
  local got
  _reset; fx_e2; _copy_root
  EQ_DIR="$(mktemp -d "$BATS_TEST_TMPDIR/b4.XXXXXX")"
  python3_spawn_log_install "$EQ_DIR/bin" "$EQ_DIR/py.log"
  got="$(_rh_direct)"
  [ "$got" = rc=0 ] || { echo "control: $got, want rc=0" >&2; false; }
  [ "$(wc -l < "$EQ_DIR/py.log")" -eq 1 ] || { echo "control: want one python3 start" >&2; false; }
  : > "$EQ_DIR/py.log"
  printf '\nunset -f _question_scan\n' >> "$ROOT/scripts/lib/question-actions.sh"
  got="$(_rh_direct)"
  [ "$got" = rc=1 ] || { echo "B4: $got, want rc=1" >&2; false; }
  [ ! -s "$EQ_DIR/py.log" ] || { echo "B4: python3 started:" >&2; cat "$EQ_DIR/py.log" >&2; false; }
}

# ---- AC 2: silent legs --------------------------------------------------------

@test "S1 session_rehydrate off: silent, no python3" {
  _reset; fx_e2; python3 "$REPO/scripts/lib/_toml.py" unset "$DA/config.toml" defaults.session_rehydrate
  _hook_run
  _silent
  [ "$PATH_TAKEN" = none ] || { echo "path: PATH_TAKEN=$PATH_TAKEN, want none" >&2; false; }
}

@test "S2 no resolvable project: silent, no python3" {
  _reset; printf '[defaults]\nsession_rehydrate = true\n' > "$DA/config.toml"
  _hook_run
  _silent
  [ "$PATH_TAKEN" = none ] || { echo "path: PATH_TAKEN=$PATH_TAKEN, want none" >&2; false; }
}

@test "S3 two projects, no pointer: silent, no python3" {
  _reset; _mk_project acme; _mk_project beta
  _hook_run
  _silent
  [ "$PATH_TAKEN" = none ] || { echo "path: PATH_TAKEN=$PATH_TAKEN, want none" >&2; false; }
}

@test "S4 missing checklist: silent (where.sh dies), defer" {
  _leg s4 defer 1
  _silent
}

@test "S5 own read error is silent: where-read exits 1, where.sh not run" {
  _reset; fx_e2; SHIM_MODE=fail
  _hook_run
  _one_read
  _silent
}

@test "S6 malformed where-read output is silent: five records, reordered, mis-tagged" {
  local m n=0
  for m in five reorder mistag; do
    _reset; fx_e2; SHIM_MODE=$m
    _hook_run
    _one_read || { echo "($m)" >&2; false; }
    _silent || { echo "($m)" >&2; false; }
    n=$((n + 1))
  done
  [ "$n" -eq 3 ]
}

# ---- AC 3: nothing is kept ------------------------------------------------------

_tree_snap() {
  find "$T" "$ROOT/hooks" "$ROOT/scripts" -printf '%p %s %T@\n' | LC_ALL=C sort
  find "$T" "$ROOT/hooks" "$ROOT/scripts" -type f -print0 | LC_ALL=C sort -z | xargs -0 md5sum
}

@test "N1 a run writes nothing" {
  _reset; fx_e2
  _tree_snap > "$BATS_TEST_TMPDIR/before"
  _hook_run
  _tree_snap > "$BATS_TEST_TMPDIR/after"
  diff "$BATS_TEST_TMPDIR/before" "$BATS_TEST_TMPDIR/after"
  [ -s "$EQ_DIR/h.out" ]
  [ "$PATH_TAKEN" = native ] || { echo "path: PATH_TAKEN=$PATH_TAKEN, want native" >&2; false; }
}

# _keep_mtime <file> <cmd>...: run <cmd>, then give <file> its old mtime back.
_keep_mtime() {
  local f="$1"
  shift
  touch -r "$f" "$T/mtime.ref"
  "$@"
  touch -r "$T/mtime.ref" "$f"
}

# _n2 <project> <line>: _equiv holds and <line> is in the hook's output.
_n2() {
  _equiv "$1" || { echo "N2: not where.sh's output at: $2" >&2; return 1; }
  grep -qF -- "$2" "$EQ_DIR/h.out" || { echo "N2: '$2' not in the hook's output:" >&2; cat "$EQ_DIR/h.out" >&2; return 1; }
  N2_N=$((N2_N + 1))
  [ "$PATH_TAKEN" = native ] || N2_RED+=("$2: PATH_TAKEN=$PATH_TAKEN")
}
_n2_ck() { _mark_last "$1" 4 x; _mark_last "$1" 5 '~'; }
_n2_cfg() { python3 "$REPO/scripts/lib/_toml.py" set "$DA/config.toml" project.acme.devdoc_dir "$T/dd-acme2"; }

@test "N2 each input change shows at the next run (inputs keep their old mtimes)" {
  local dd dd2
  N2_N=0 N2_RED=()
  _reset; fx_e2
  dd="$(_dd acme)" dd2="$T/dd-acme2"
  _mk_issue "$dd" Issue-3 3 '~'
  _mk_state beta "" ""
  _n2 acme "Active issue: Issue-1"
  # the state file
  _keep_mtime "$DA/state/acme.toml" _mk_state acme Issue-3 "$dd/Issue-3" Issue-2
  _n2 acme "Active issue: Issue-3"
  # the checklist
  _keep_mtime "$dd/Issue-3/checklist.md" _n2_ck "$dd/Issue-3/checklist.md"
  _n2 acme "Current step: 5 (improve) [~]"
  # the pointer
  _keep_mtime "$DA/state/_active.toml" _pointer beta
  _n2 beta "Project: beta"
  # the env pin
  export DEVAGENT_ACTIVE_PROJECT=acme DEVAGENT_ACTIVE_ISSUE=Issue-1
  _n2 acme "Active issue: Issue-1"
  # config.toml: the devdoc_dir of the parked issue's project
  cp -r "$dd" "$dd2"
  rm "$dd2/Issue-2/questions/01-improve.md"
  _qrec acme "$dd2/Issue-2" 01 prune open
  _keep_mtime "$DA/config.toml" _n2_cfg
  _n2 acme "open question: Issue-2 01 at prune"
  # a question record
  _keep_mtime "$REC" _answer "$REC"
  _n2 acme "unfinished answer: Issue-2 01 at prune"
  # a STUCK file (new: the checklist's mtime)
  _qstuck acme "$dd2/Issue-1" 02 implement 9
  touch -r "$dd2/Issue-1/checklist.md" "$dd2/Issue-1/STUCK"
  _n2 acme "held: Issue-1 question 02 at implement"
  [ "$N2_N" -eq 8 ]
  if (( ${#N2_RED[@]} )); then printf 'path: %s\n' "${N2_RED[@]}" >&2; false; fi
}

# ---- AC 4: where.sh is the base tree's ---------------------------------------

# _w1_one <fx>: this tree's where.sh and $WHERE_BASE_TREE's over one fixture.
_w1_one() {
  (
    _reset
    "fx_$1" > /dev/null 2>&1
    local a="$T/w1" ra=0 rb=0
    mkdir -p "$a"
    (cd "$WHERE_BASE_TREE" && bash scripts/where.sh "$P") > "$a/b.out" 2> "$a/b.err" || ra=$?
    (cd "$ROOT" && bash scripts/where.sh "$P") > "$a/h.out" 2> "$a/h.err" || rb=$?
    [ "$ra" = "$rb" ] || { echo "rc base $ra, head $rb"; exit 0; }
    # A base before #1290 read with awk, and gawk warns on invalid bytes in a UTF-8
    # locale. The builtin readers have no such line, and nothing replaces it.
    sed -i '/^g*awk: .*warning: Invalid multibyte data detected/d' "$a/b.err"
    cmp -s "$a/b.out" "$a/h.out" || { diff "$a/b.out" "$a/h.out" >&2; echo "stdout differs"; exit 0; }
    cmp -s "$a/b.err" "$a/h.err" || { diff "$a/b.err" "$a/h.err" >&2; echo "stderr differs"; exit 0; }
    echo ok
  )
}

@test "W1 where.sh output equals the base tree's for every fixture" {
  [ -n "${WHERE_BASE_TREE:-}" ] \
    || skip "WHERE_BASE_TREE is unset: point it at a base checkout to compare its scripts/where.sh with this tree's"
  [ -f "$WHERE_BASE_TREE/scripts/where.sh" ]
  local fx lc v n=0
  local -a bad=()
  for fx in "${W1_FX[@]}"; do
    v="$(_w1_one "$fx")"; n=$((n + 1))
    [ "$v" = ok ] || bad+=("$fx: $v")
  done
  for lc in C C.UTF-8; do
    for fx in "${E10_CASES[@]}"; do
      v="$(E10_LC=$lc _w1_one "e10_$fx")"; n=$((n + 1))
      [ "$v" = ok ] || bad+=("$lc e10_$fx: $v")
    done
  done
  if (( ${#bad[@]} )); then printf 'FAIL %s\n' "${bad[@]}" >&2; false; fi
  [ "$n" -eq $(( ${#W1_FX[@]} + 2 * ${#E10_CASES[@]} )) ]
}
