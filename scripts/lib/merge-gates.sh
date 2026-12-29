#!/usr/bin/env bash
# scripts/lib/merge-gates.sh — #911: the `## Merge gates` section of an issue's mr.md.
#
# A gate is a check only the operator can make, still owed before the merge. The format,
# and what mergemr does with it, are in commands/mergemr.md "Merge gates". This is the
# one reader: mergemr.sh, and merge-gates.sh for preship and draftmr. merge-forward.sh's
# merge_forward_gate asks it the wider question, whether mr.md mentions a merge gate.
#
# Sourcing has no side effects and needs no other lib. The awk is mawk- and
# busybox-safe (no interval expressions), runs in LC_ALL=C, and takes strings through
# ENVIRON, never awk -v.
#
# Callers capture with `out="$(merge_gates_scan …)" || rc=$?` and test rc. A pipe or a
# process substitution loses it, and an unclosed comment then reads as "no gates".

# visible(raw): the line without its comment spans; incom carries an open comment to the
# next line. A `-->` closes a comment wherever it stands. A `<!--` inside a code span (a
# pair of equal-length backtick runs on the line) opens none; a lone run is no span.
# After an opener the search resumes at its `--`, so `<!-->` closes itself, as a renderer
# reads it. A comment runs on to the next line only when it starts its line, at most three
# blanks in: Markdown shows any other `<!--` as text (indented code, a fence in a list, a
# quote), and reading it as a comment would hide a section below it. hidden is the text of
# a comment still open at the end of the line. opened is the line of the last opener.
#
# With _MG_MENTION=1 the program looks for the phrase instead: it prints the number of the
# first line that mentions a merge gate, exit 0, or exits 4. A closed comment or fence
# does not count; one left open does, from its opener on (pend), so it hides nothing.
# shellcheck disable=SC2016  # awk program: $0 and friends are awk's, not bash's
_MERGE_GATES_AWK='
function run(s, i, c,    n) { n = 0; while (substr(s, i + n, 1) == c) n++; return n }
function mentions(s) { return tolower(s) ~ /merge[ \t]+gate/ }
function visible(s,    out, c, b, n, m, i, t) {
  out = hidden = ""
  while (s != "") {
    if (incom) {
      i = index(s, "-->"); if (!i) { hidden = s; return out }
      s = substr(s, i + 3); incom = pend = 0; continue
    }
    c = index(s, "<!--"); b = index(s, "`")
    if (!c && !b) return out s
    if (c && (!b || c < b)) {
      if (!index(substr(s, c + 2), "-->") && (out substr(s, 1, c - 1)) !~ /^ ? ? ?$/) return out s
      out = out substr(s, 1, c - 1); s = substr(s, c + 2); incom = 1; opened = NR; continue
    }
    n = run(s, b, "`"); i = b + n
    while ((t = index(substr(s, i), "`")) > 0) {
      i += t - 1; m = run(s, i, "`"); i += m
      if (m == n) break
    }
    if (!t) i = b + n
    out = out substr(s, 1, i - 1); s = substr(s, i)
  }
  return out
}
function gate(s,    i, k) {   # "<state>\t<text>" of a normalised line
  if (s ~ /^- open: ./) return "open\t" substr(s, 9)
  if (s ~ /^- (met|waived): ./) {
    k = index(s, ": "); i = index(substr(s, k + 2), " — ")
    if (i > 1) return substr(s, 3, k - 3) "\t" substr(s, k + 2)
  }
  # A leading blank is shown as a mark: it is why the line is not read.
  sub(/^ /, "␣", s)
  return "unreadable\t" s
}
BEGIN { CTL = "[" sprintf("%c", 1) "-" sprintf("%c", 31) sprintf("%c", 127) "]"; mention = ENVIRON["_MG_MENTION"] == "1" }
{
  gsub(/\r/, "")
  # Fences (CommonMark), as in preship-report.sh, and one on the first line of a list item.
  # Such a fence ends with its item too, at a line indented less than the item text (foff).
  # A comment cannot be open inside a fence.
  if (infence && foff && $0 ~ /[^ \t]/) {
    while (match($0, /^ *\t/)) { k = RLENGTH - 1; $0 = substr($0, 1, k) substr("    ", k % 4 + 1) substr($0, k + 2) }
    match($0, /^ */)
    if (RLENGTH < foff) infence = pend = 0
    else $0 = substr($0, foff + 1)
  }
  if (infence) {
    # Not / ? ? ?/: in a sub, mawk 1.3.4 takes one blank for it, and the fence never closes.
    sub(/^(   |  | )/, ""); k = run($0, 1, fch)
    if (k >= flen && substr($0, k + 1) ~ /^[ \t]*$/) infence = pend = 0
    else if (!pend && mentions($0)) pend = NR
    next
  }
  if (!incom && match($0, /^ ? ? ?(([-*+]|[0-9]+[.)])  ? ? ?)?(```|~~~)/)) {
    foff = ($0 ~ /^ ? ? ?[`~]/) ? 0 : RLENGTH - 3
    t = substr($0, RLENGTH - 2); fch = substr(t, 1, 1); flen = run(t, 1, fch)
    # A backtick run with a backtick later on the line is inline code, not a fence.
    if (!(fch == "`" && index(substr(t, flen + 1), "`"))) { infence = 1; opened = NR; if (mentions($0)) pend = NR; next }
  }
  line = visible($0)
  if (mention) {
    if (mentions(line)) { seen = NR; exit }
    if (!pend && mentions(hidden)) pend = NR
    next
  }
  level = 0
  if (match(line, /^ ? ? ?#+([ \t]|$)/)) { t = substr(line, 1, RLENGTH); level = gsub(/#/, "", t) }
  gsub(/\t/, " ", line); gsub(CTL, "?", line); gsub(/  +/, " ", line); sub(/ $/, "", line)
  if (line == "") next
  if (level && level <= 6 && (!sec || level <= sec)) {
    sec = (level > 1 && tolower(line) ~ /^ ?#+ [*_]*merge gates?([^a-z]|$)/) ? level : 0
    next
  }
  if (sec) print NR "\t" gate(line)
}
END {
  if (mention) {
    if (!seen && (incom || infence)) seen = pend
    if (!seen) exit 4
    print seen; exit 0
  }
  if (!incom && !infence) exit 0
  print opened "\tunclosed\t" (incom ? "comment" : "fence")
  exit 3
}
'

# merge_gates_scan <file>: one `<line>\t<open|met|waived|unreadable>\t<text>` per gate
# line, in file order. <text> is what follows `<state>: `, or the whole line when
# unreadable, with blank runs collapsed and control characters replaced: it can never
# hold the two blanks the checklist Log's readers match on. rc 0; 3 when a comment or
# fence is open at the end of the file: the last record is then
# `<line of its opener>\tunclosed\t<comment|fence>`; 2 when the file cannot be read.
merge_gates_scan() {
  local rc=0
  [ -f "$1" ] && [ -r "$1" ] || return 2
  _MG_MENTION='' LC_ALL=C awk "$_MERGE_GATES_AWK" <"$1" || rc=$?
  case "$rc" in 0|3) return "$rc" ;; *) return 2 ;; esac
}

# merge_gates_mention <file>: prints the 1-based number of the first line that mentions a
# merge gate, in any case, outside comments and fences that close. rc 0; 1 when none does;
# 2 when it cannot tell (missing, not a regular file, unreadable, or awk failed).
merge_gates_mention() {
  local rc=0
  [ -f "$1" ] && [ -r "$1" ] || return 2
  _MG_MENTION=1 LC_ALL=C awk "$_MERGE_GATES_AWK" <"$1" || rc=$?
  case "$rc" in 0) return 0 ;; 4) return 1 ;; *) return 2 ;; esac
}

# _merge_gates_cut <text>: <text>, or its first 120 bytes, cut back to a whole UTF-8
# character, and `…`.
_merge_gates_cut() {
  local LC_ALL=C n=120
  if [ "${#1}" -gt 120 ]; then
    while [ "$n" -gt 0 ] && [[ "${1:n:1}" == [$'\x80'-$'\xbf'] ]]; do n=$((n - 1)); done
    printf '%s…' "${1:0:n}"
  else
    printf '%s' "$1"
  fi
}

# merge_gates_read <mr.md>: SETTER-GLOBALS, call bare (never in $(...)):
#   MG_REASON  why the merge waits; empty when nothing holds it
#   MG_DONE    ( "met: <text> — <evidence>" | "waived: <text> — <reason>" ... )
#   MG_OPENED  the line where a comment or fence still open at the end starts, or empty
# A missing file is no gate. Anything that cannot be read holds. Never dies.
# shellcheck disable=SC2034  # the three are the return channel
merge_gates_read() {
  local out="" rc=0 n state text open="" bad="" nbad=0
  MG_REASON="" MG_DONE=() MG_OPENED=""
  [ -e "$1" ] || [ -L "$1" ] || return 0
  out="$(merge_gates_scan "$1" 2>/dev/null)" || rc=$?
  while IFS=$'\t' read -r n state text; do
    case "$state" in
      open) open+="; $text" ;;
      met|waived) MG_DONE+=("$state: $text") ;;
      unclosed) MG_OPENED="$n" ;;
      unreadable)
        nbad=$((nbad + 1))
        [ "$nbad" -gt 5 ] || bad+="; $(_merge_gates_cut "$text")" ;;
    esac
  done <<<"$out"
  [ -z "$open" ] || MG_REASON+="; merge gate open: ${open#; }"
  if [ -n "$bad" ]; then
    [ "$nbad" -le 5 ] || bad+=" (+$((nbad - 5)) more)"
    MG_REASON+="; merge gate unreadable: ${bad#; } "
    MG_REASON+='(expected "- open: <text>", "- met: <text> — <evidence>" or "- waived: <text> — <reason>", with an em dash)'
  fi
  case "$rc" in
    0) ;;
    3) MG_REASON+="; merge gate unreadable: unclosed comment or fence" ;;
    *) MG_REASON+="; merge gate unreadable: cannot read mr.md" ;;
  esac
  MG_REASON="${MG_REASON#; }"
  return 0
}
