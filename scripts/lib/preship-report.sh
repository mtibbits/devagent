#!/usr/bin/env bash
# scripts/lib/preship-report.sh — the preship report and its record (#1240).
#
# preship_report_parse <file>: one LC_ALL=C awk pass over a verifier report.
#   Prints a line record on stdout and returns 0, also when the verdict is
#   unknown; returns 2 with a stderr reason when the file is unreadable. It never
#   dies, so it is safe inside $(...) (register Issue-120/282). Record, in order;
#   the payload is always the last field:
#     verdict pass|fail|unknown
#     why <reason>                        (only when unknown: the first rule that failed)
#     section <n> <PASS|FAIL|N/A> <start> <end>   (one per readable heading, ascending n)
#     failed <n>[,<n>...]|-
#     pinned <hex40|hex64>|-
#     tree clean|dirty|-
#     model <value>|-
#     closing pass|other                  (#1062: whether the report ends with a PASS
#                                         verdict outside a fence; printed whatever
#                                         `verdict` says)
#     item <section> <start> <end> <label>         (sections 1 and 2 only)
#     evidence <section> tests|fix-files <start> <end> <item-start|-> <payload>
#   Offsets are 0-based bytes into the raw file, CR included; end is exclusive.
#   An evidence line's range is the line without its LF.
#   The grammar is agents/preship-verifier.md § Artifact format; #1062 reuses it.
#
# Sourcing has no side effects and uses no bash >= 4 construct at source time:
# sow.sh and revise.sh source this file (register Issue-795). Strings reach awk
# through ENVIRON, never awk -v (register: escapes); every regex is mawk-safe and
# uses no interval expression ({n}), which mawk before 1.3.4-20200717 (Debian 12,
# Ubuntu 22.04) reads as literal braces.

# The parser program, passed to awk as an argument.
# shellcheck disable=SC2016  # awk program: $0 and friends are awk's, not bash's
_PRESHIP_PARSE_AWK='
function clean(s) { sub(/\r$/, "", s); return s }
function ctl(s) { gsub(CTL, "?", s); return s }
function ishex(s, n) { return length(s) == n && s ~ /^[0-9a-f]+$/ }
function hfail(s,    r, i1, i2, i, sl) {   # a numbered heading whose status reads FAIL
  if (s !~ /^## [0-9]+\. /) return 0
  match(s, /^## [0-9]+\./); r = substr(s, RLENGTH + 2)
  i1 = index(r, ": "); i2 = index(r, " — "); i = i1; sl = 2
  if (i2 && (!i1 || i2 < i1)) { i = i2; sl = length(" — ") }
  return i && substr(r, i + sl, 4) == "FAIL"
}
function isort(a, n,    i, j, t) {   # ascending numeric sort of a[1..n] (mawk has no asort)
  for (i = 2; i <= n; i++) { t = a[i]; for (j = i - 1; j >= 1 && a[j] + 0 > t + 0; j--) a[j + 1] = a[j]; a[j + 1] = t }
}
BEGIN {
  CTL = "[" sprintf("%c", 1) "-" sprintf("%c", 31) sprintf("%c", 127) "]"
  fsize = ENVIRON["_PRESHIP_FSIZE"] + 0
  off = 0; infence = 0; cur = ""; nsec = 0; nb = 0; nh3 = 0; nev = 0
  vfound = 0; model = "-"
  cany = 0; cout = 0; cfail = 0
}
{
  raw = $0; line = clean(raw); start = off; off += length(raw) + 1
  if (NR == 2 && substr(line, 1, 7) == "model: ") model = ctl(substr(line, 8))
  # closing (#1062): a verdict line is located loosely and accepted strictly, so a
  # near-miss after a PASS refuses. Located: any case; list, quote, table, heading or
  # bold marks; one leading word; a spaced dash for the colon. That is a chosen list, not
  # every spelling: each one added also refuses more prose after a real PASS. cany is
  # the last one anywhere, cout the last one outside a fence, and both must be PASS. A
  # fenced FAIL verdict refuses whatever follows it, and so does a fence left open at
  # the end, which would make a quoted line read as the report itself.
  isv = tolower(line) ~ /^[ \t#*+>_|0-9.)-]*([a-z]+[*_]*[ \t]+)?[*_]*verdict[*_]*([ \t]*:|[ \t]+(-|–|—)[ \t])/
  if (isv) cany = isp = (line ~ /^(\*\*)?Verdict:(\*\*)?[ \t]+(\*\*)?PASS(\*\*)?([ \t*.)].*)?$/)
  # Fences (CommonMark): an opener of 3+ backticks or tildes, up to 3 spaces in;
  # it closes on the same character at least as long, with only blanks after.
  if (infence) {
    t = line; sub(/^ ? ? ?/, "", t)
    k = 0; while (substr(t, k + 1, 1) == fch) k++
    if (k >= flen && substr(t, k + 1) ~ /^[ \t]*$/) infence = 0
    else if (t ~ /^(\*\*)?Verdict:(\*\*)?[ \t]+(\*\*)?FAIL/) ffail = cfail = 1
    else if (hfail(t)) ffail = 1
    next
  }
  if (match(line, /^ ? ? ?(```|~~~)/)) {
    t = substr(line, RSTART + RLENGTH - 3); fch = substr(t, 1, 1)
    flen = 0; while (substr(t, flen + 1, 1) == fch) flen++
    # A backtick run with a backtick later on the line is inline code, not a fence.
    if (!(fch == "`" && index(substr(t, flen + 1), "`"))) { infence = 1; next }
  }
  if (line ~ /^[ \t]*$/) next
  if (isv) cout = isp
  # The two nearest non-blank, non-fenced lines above each verdict line.
  if (line ~ /^(\*\*)?Verdict:(\*\*)?[ \t]+(\*\*)?(PASS|FAIL)(\*\*)?([ \t*.)].*)?$/) {
    match(line, /PASS|FAIL/); vfound = 1; v = (substr(line, RSTART, 4) == "PASS") ? "pass" : "fail"
    l1 = p1; l1off = p1off; l2 = p2; l2off = p2off
  }
  p1 = p2; p1off = p2off; p2 = line; p2off = start
  if (line ~ /^## [0-9]+\. /) {
    match(line, /^## [0-9]+\./); n = substr(line, 4, RLENGTH - 4) + 0
    rest = substr(line, RLENGTH + 2)
    i1 = index(rest, ": "); i2 = index(rest, " — "); i = i1; sl = 2
    if (i2 && (!i1 || i2 < i1)) { i = i2; sl = length(" — ") }
    st = ""
    if (i) {
      tl = substr(rest, i + sl)
      if (match(tl, /^(PASS|FAIL|N\/A)/)) {
        st = substr(tl, 1, RLENGTH); tl = substr(tl, RLENGTH + 1)
        if (tl ~ /^ \([^()]*\)/ && tl !~ /^ \(carried from /) { match(tl, /^ \([^()]*\)/); tl = substr(tl, RLENGTH + 1) }
        if (match(tl, /^ \(carried from [0-9a-f]+\)/) && RLENGTH == 23) tl = substr(tl, RLENGTH + 1)
        if (tl !~ /^[ \t]*$/) st = ""
      }
    }
    nsec++; sn[nsec] = n; ss[nsec] = start; sst[nsec] = st
    if (st == "" && badoff == "") badoff = start
    seen[n]++; if (seen[n] == 2 && dup == "") dup = n
    nb++; bnd[nb] = start; cur = n
    next
  }
  if (line ~ /^##? / && line !~ /^## [0-9]+[a-z]/) { nb++; bnd[nb] = start; cur = ""; next }
  if (substr(line, 1, 4) == "### ") {
    nh3++; h3[nh3] = start; h3sec[nh3] = cur; h3lab[nh3] = ctl(substr(line, 5))
    next
  }
  if (cur != "" && (substr(line, 1, 7) == "tests: " || substr(line, 1, 11) == "fix files: ")) {
    nev++; evs[nev] = start; eve[nev] = start + length(raw); evsec[nev] = cur
    if (substr(line, 1, 7) == "tests: ") { evk[nev] = "tests"; evp[nev] = substr(line, 8) }
    else { evk[nev] = "fix-files"; evp[nev] = substr(line, 12) }
  }
}
END {
  # The two lines.
  pinned = "-"; tree = "-"; pinoff = -1
  if (vfound) {
    a = l1; sub(/[ \t]+$/, "", a); b = l2; sub(/[ \t]+$/, "", b)
    if (b ~ /^Tree at end: (clean|dirty)$/) tree = substr(b, 14)
    # With no Tree line, the Pinned head line is the nearest one: the report
    # then lacks the Tree line, not the Pinned one.
    hb = substr(b, 14); ha = substr(a, 14)
    if (tree == "-" && substr(b, 1, 13) == "Pinned head: " && (ishex(hb, 40) || ishex(hb, 64))) { pinned = hb; pinoff = l2off }
    else if (substr(a, 1, 13) == "Pinned head: " && (ishex(ha, 40) || ishex(ha, 64))) { pinned = ha; pinoff = l1off }
  }
  # Section ends: the next boundary, the chosen Pinned head line, or EOF.
  for (i = 1; i <= nsec; i++) {
    e = fsize
    for (j = 1; j <= nb; j++) if (bnd[j] > ss[i]) { e = bnd[j]; break }
    if (pinoff > ss[i] && pinoff < e) e = pinoff
    se[i] = e
  }
  # Verdict and the first failing rule, in the documented order.
  # An unclosed fence comes first: one stray opener inverts every later fence, so
  # a quoted report could otherwise read as the real one.
  why = ""
  if (infence) why = "unclosed fence"
  for (k = 1; k <= 5 && why == ""; k++) if (!(k in seen)) why = "missing section " k
  if (why == "" && dup != "") why = "duplicate section " dup
  if (why == "" && badoff != "") why = "unreadable heading at byte " badoff
  if (why == "" && !vfound) why = "no verdict line"
  nf = 0; for (i = 1; i <= nsec; i++) if (sst[i] == "FAIL") { nf++; fl[nf] = sn[i] }
  if (why == "" && ((v == "fail" && nf == 0) || (v == "pass" && nf > 0))) why = "verdict contradicts statuses"
  # A fenced FAIL verdict or heading never yields pass: under a stray opener the
  # real report is the fenced text, and no fence state can hide both its lines.
  if (why == "" && v == "pass" && ffail) why = "FAIL line inside a fence"
  if (why == "" && pinned == "-") why = "missing Pinned head line"
  if (why == "" && tree == "-") why = "missing Tree at end line"
  print "verdict " (why == "" ? v : "unknown")
  if (why != "") print "why " why
  # Sections, ascending by number then by offset.
  for (i = 1; i <= nsec; i++) ord[i] = i
  for (i = 2; i <= nsec; i++) {
    t = ord[i]
    for (j = i - 1; j >= 1 && (sn[ord[j]] > sn[t] || (sn[ord[j]] == sn[t] && ss[ord[j]] > ss[t])); j--) ord[j + 1] = ord[j]
    ord[j + 1] = t
  }
  for (i = 1; i <= nsec; i++) { k = ord[i]; if (sst[k] != "") print "section " sn[k] " " sst[k] " " ss[k] " " se[k] }
  isort(fl, nf); f = ""; for (i = 1; i <= nf; i++) f = f (i > 1 ? "," : "") fl[i]
  print "failed " (f == "" ? "-" : f)
  print "pinned " pinned
  print "tree " tree
  print "model " (model == "" ? "-" : model)
  print "closing " (cany && cout && !cfail && !infence ? "pass" : "other")
  # Items: a ### line inside section 1 or 2, to the next ### line or its section end.
  ni = 0
  for (i = 1; i <= nh3; i++) {
    if (h3sec[i] != "1" && h3sec[i] != "2") continue
    send = -1
    for (k = 1; k <= nsec; k++) if (ss[k] < h3[i] && h3[i] < se[k] && sn[k] "" == h3sec[i]) send = se[k]
    if (send < 0) continue
    e = send; if (i < nh3 && h3[i + 1] < e) e = h3[i + 1]
    ni++; is[ni] = h3[i]; ie[ni] = e
    print "item " h3sec[i] " " h3[i] " " e " " h3lab[i]
  }
  for (i = 1; i <= nev; i++) {
    ok = 0
    for (k = 1; k <= nsec; k++) if (ss[k] < evs[i] && evs[i] < se[k] && sn[k] "" == evsec[i] "") ok = 1
    if (!ok) continue
    it = "-"
    for (k = 1; k <= ni; k++) if (is[k] < evs[i] && evs[i] < ie[k]) it = is[k]
    print "evidence " evsec[i] " " evk[i] " " evs[i] " " eve[i] " " it " " evp[i]
  }
}'

preship_report_parse() {
  local f=$1 sz
  if [ ! -f "$f" ] || [ ! -r "$f" ]; then
    printf 'preship_report_parse: cannot read %s\n' "$f" >&2
    return 2
  fi
  if ! sz=$(wc -c < "$f"); then
    printf 'preship_report_parse: cannot size %s\n' "$f" >&2
    return 2
  fi
  sz=${sz//[!0-9]/}
  _PRESHIP_FSIZE=$sz LC_ALL=C awk "$_PRESHIP_PARSE_AWK" "$f" || {
    printf 'preship_report_parse: awk failed on %s\n' "$f" >&2
    return 2
  }
}

# ---- the record's inputs (#1240) ----------------------------------------------
#
# None of these dies; each returns non-zero with a stderr reason. The digest and
# the backend line need config.sh and ci.sh sourced (and their own prerequisites,
# as the step scripts source them).

# The twelve state keys of the preship record: the eight verdict keys, then the
# four pin keys beside preship_pin_head. revise.sh, sow.sh and state.sh's reset and
# snapshot lists clear or carry exactly these.
# shellcheck disable=SC2034  # read by preship-verified-head.sh, revise.sh, sow.sh and state.sh
PRESHIP_RECORD_KEYS=(preship_verdict preship_verdict_head preship_verdict_failed
  preship_verdict_report preship_verdict_model preship_verdict_inputs
  preship_verdict_baseline preship_verdict_tree
  preship_pin_tree preship_pin_baseline preship_pin_inputs preship_pin_report)

# preship_code_backend_line <project>: the `code backend:` line preship-deferred.sh
# prints, from the same predicate (ci_checks_capable) and spelling.
preship_code_backend_line() {
  ci_checks_capable "$1" || { printf 'preship_code_backend_line: %s\n' "${CI_CAPABLE_WHY:-ci_checks_capable failed}" >&2; return 1; }
  printf 'code backend: %s (mr-checks: %s)\n' "$CI_CAPABLE_BACKEND" "$CI_CAPABLE"
}

# preship_tree_state <tree>: clean|dirty by `git status --porcelain
# --untracked-files=no` (untracked files are out of scope, as for verification 3,
# forward and ship's dirty-tree gate). Returns 1 when git fails.
preship_tree_state() {
  local out
  out=$("${DEVAGENT_GIT:-git}" -C "$1" status --porcelain --untracked-files=no 2>/dev/null) || {
    printf 'preship_tree_state: git status failed in %s\n' "$1" >&2
    return 1
  }
  if [ -n "$out" ]; then printf 'dirty\n'; else printf 'clean\n'; fi
}

# _preship_sha256 <file>: the file's 64-hex sha256.
_preship_sha256() {
  local h
  h=$(sha256sum < "$1") || return 1
  h=${h%% *}
  [ "${#h}" -eq 64 ] || return 1
  printf '%s' "$h"
}

# _preship_frame_file <name> <path> <out>: append `<name>\0<len>\0<bytes>`, or
# `<name>\0absent` when <path> is not a regular file.
_preship_frame_file() {
  local n
  if [ ! -f "$2" ]; then printf '%s\0absent' "$1" >> "$3" || return 1; return 0; fi
  n=$(wc -c < "$2") || return 1
  n=${n//[!0-9]/}
  printf '%s\0%s\0' "$1" "$n" >> "$3" || return 1
  cat "$2" >> "$3" || return 1
}
# _preship_frame_text <name> <text> <out>: append `<name>\0<len>\0<text>`.
_preship_frame_text() {
  local LC_ALL=C
  printf '%s\0%s\0%s' "$1" "${#2}" "$2" >> "$3"
}

# _preship_ls_z <dir> <glob>...: the regular files directly in <dir> matching any
# <glob>, each once, NUL-terminated, in LC_ALL=C order; nothing when <dir> is missing.
_preship_ls_z() {
  local dir=$1 g f
  shift
  # shellcheck disable=SC2086  # $g is a glob, expanded inside <dir>
  (cd "$dir" 2>/dev/null || exit 0
   for g in "$@"; do for f in $g; do [ -f "$f" ] && printf '%s\0' "$f"; done; done) | LC_ALL=C sort -zu
}

# _preship_digest_frames <project> <issue-dir> <plugin-root> <out>: append every
# framed input to <out>; returns 1 at the first failure, with a stderr reason.
_preship_digest_frames() {
  local project=$1 dir=$2 root=$3 tmp=$4 f req line ver h
  local droot="${DEVAGENT_ROOT:-${BASH_SOURCE[0]%/scripts/lib/*}}"
  _preship_frame_file issue.md "$dir/issue.md" "$tmp" || return 1
  _preship_frame_file imPlan.md "$dir/imPlan.md" "$tmp" || return 1
  while IFS= read -r -d '' f; do
    case "$f" in *.candidate.md) continue ;; esac   # #930: a staged report is not an input
    _preship_frame_file "analysis/$f" "$dir/analysis/$f" "$tmp" || return 1
  done < <(_preship_ls_z "$dir/analysis" '*review*.md' '*redmr*.md')
  if [ -d "$dir/evidence" ]; then
    # Each stage's status is checked: no pipe hides a failed find (register Issue-314).
    if ! { (cd "$dir/evidence" && find . -type f -print0) > "$tmp.list" &&
           LC_ALL=C sort -z "$tmp.list" > "$tmp.sorted"; }; then
      echo "preship_inputs_digest: cannot list $dir/evidence" >&2; return 1
    fi
    while IFS= read -r -d '' f; do
      f=${f#./}
      _preship_frame_file "evidence/$f" "$dir/evidence/$f" "$tmp" || return 1
    done < "$tmp.sorted"
  fi
  req=$(bash "$droot/scripts/required-checks.sh" "$project") \
    || { echo "preship_inputs_digest: required-checks.sh failed" >&2; return 1; }
  [ -z "$req" ] || req+=$'\n'
  _preship_frame_text required-checks.sh "$req" "$tmp" || return 1
  line=""
  if [ -n "$req" ]; then line=$(preship_code_backend_line "$project") || return 1; line+=$'\n'; fi
  _preship_frame_text "code backend" "$line" "$tmp" || return 1
  ver=$(sed -n 's/^[[:space:]]*"version"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' "$root/.claude-plugin/plugin.json" 2>/dev/null | head -n 1)
  [ -n "$ver" ] || { echo "preship_inputs_digest: no version in $root/.claude-plugin/plugin.json" >&2; return 1; }
  _preship_frame_text "plugin version" "$ver" "$tmp" || return 1
  h=$(_preship_sha256 "$root/agents/preship-verifier.md" 2>/dev/null) \
    || { echo "preship_inputs_digest: cannot hash $root/agents/preship-verifier.md" >&2; return 1; }
  _preship_frame_text "agents/preship-verifier.md sha256" "$h" "$tmp"
}

# preship_inputs_digest <project> <issue-dir> <plugin-root>: the 64-hex sha256 of
# the run's inputs, framed per entry (issue-dir-relative names, so it is the same
# in any checkout): issue.md; imPlan.md; analysis/ files matching *review*.md or
# *redmr*.md (each once, LC_ALL=C order, no recursion; never a *.candidate.md, #930); every regular file under
# evidence/ (recursive, LC_ALL=C order); then always: required-checks.sh's stdout,
# the code backend line (only when there are required checks), <plugin-root>'s
# plugin.json version, and the sha256 of its agents/preship-verifier.md.
# It covers no other file: mr.md, preship.md, analysis/rejected/, superseded
# reports, analysis/*suite-count* and a root review.md do not move it.
preship_inputs_digest() {
  local tmp rc=0 h
  tmp=$(mktemp "${TMPDIR:-/tmp}/preship-digest.XXXXXX") || { echo "preship_inputs_digest: mktemp failed" >&2; return 1; }
  _preship_digest_frames "$1" "$2" "$3" "$tmp" || rc=1
  if [ "$rc" -eq 0 ]; then h=$(_preship_sha256 "$tmp") || { echo "preship_inputs_digest: sha256sum failed" >&2; rc=1; }; fi
  rm -f "$tmp" "$tmp.list" "$tmp.sorted"
  [ "$rc" -eq 0 ] || return 1
  printf '%s\n' "$h"
}

# preship_latest_report <issue-dir> review|redmr: the issue-dir-relative path of
# the step's findings report preship reads (#930), or return 1 when there is none
# (2 on a bad step). Names, directly in analysis/: <date>-<step>.md,
# <date>-<step>-r<N>.md (legacy) and <date>-<step>-run<N>.md (an adopted run).
# The latest date wins; within a date -run<N> beats -r<N> beats the unsuffixed
# name; then the highest N, as a number. Review falls back to a legacy root
# review.md. A *.candidate.md, analysis/rejected/, review-redmr.md and
# comment-1.review.md never match.
preship_latest_report() {
  local dir=$1 step=$2
  _preship_scan "$dir" "$step" || return 2
  if [ -n "$_PRESHIP_BEST" ]; then printf 'analysis/%s\n' "$_PRESHIP_BEST"; return 0; fi
  if [ "$step" = review ] && [ -f "$dir/review.md" ]; then printf 'review.md\n'; return 0; fi
  return 1
}

# _preship_scan <issue-dir> review|redmr: one listing of the step's report names
# in analysis/, by preship_latest_report's rules. Sets _PRESHIP_BEST (its pick in
# analysis/, or empty) and _PRESHIP_RUNS ("<N> <name>" per -run<N> report).
_preship_scan() {
  local dir=$1 step=$2 f key bkey="" rank n
  _PRESHIP_BEST="" _PRESHIP_RUNS=()
  case "$step" in review|redmr) ;; *) echo "preship_latest_report: the step is review or redmr, not '$step'" >&2; return 2 ;; esac
  while IFS= read -r -d '' f; do
    [[ "$f" =~ ^([0-9]{4}-[0-9]{2}-[0-9]{2})-$step(-run([0-9]{1,9})|-r([0-9]{1,9}))?\.md$ ]] || continue
    if [ -n "${BASH_REMATCH[3]}" ]; then rank=2 n=$(( 10#${BASH_REMATCH[3]} ))
    elif [ -n "${BASH_REMATCH[4]}" ]; then rank=1 n=$(( 10#${BASH_REMATCH[4]} ))
    else rank=0 n=0; fi
    [ -z "${BASH_REMATCH[2]}" ] || [ "$n" -gt 0 ] || continue
    if [ "$rank" -eq 2 ]; then _PRESHIP_RUNS+=("$n $f"); fi
    printf -v key '%s %d %010d' "${BASH_REMATCH[1]}" "$rank" "$n"
    if [ -z "$_PRESHIP_BEST" ] || [[ "$key" > "$bkey" ]]; then _PRESHIP_BEST=$f bkey=$key; fi
  done < <(_preship_ls_z "$dir/analysis" "*-$step.md" "*-$step-r*.md")
}

# _preship_is_recheck <file>: 0 iff <file> has a '## Previous findings' heading
# outside a fence: a re-check's report (#930).
_preship_is_recheck() {
  LC_ALL=C awk '{ sub(/\r$/, "") } /^ ? ? ?(\140\140\140|~~~)/ { f = !f; next } !f && /^## Previous findings[ \t]*$/ { found = 1; exit } END { exit !found }' "$1"
}

# preship_report_chain <issue-dir> review|redmr: the reports preship reads for a
# step (#930), on one line, space-separated, highest last: when
# preship_latest_report's report is an adopted run, every -run<N> report since
# the step's last full run (the full run, then each re-check; a run with no
# report, such as a red final suite run, is skipped); a legacy name alone.
# Returns 1 when there is none, 2 on a bad step.
preship_report_chain() {
  local dir=$1 step=$2 i chain
  local -a runs=()
  _preship_scan "$dir" "$step" || return 2
  case "$_PRESHIP_BEST" in *-"$step"-run*.md) ;; *) preship_latest_report "$dir" "$step"; return $? ;; esac
  mapfile -t runs < <(printf '%s\n' "${_PRESHIP_RUNS[@]}" | LC_ALL=C sort -k1,1n -k2,2 | cut -d' ' -f2)
  i=$(( ${#runs[@]} - 1 ))
  chain="analysis/${runs[i]}"
  while (( i > 0 )) && _preship_is_recheck "$dir/analysis/${runs[i]}"; do
    i=$(( i - 1 ))
    chain="analysis/${runs[i]} $chain"
  done
  printf '%s\n' "$chain"
}

# preship_report_locate <issue-dir> <sha256>: the issue-dir-relative path of the
# first report whose sha256 matches: preship.md, then analysis/*preship*.md in
# LC_ALL=C order. Never analysis/rejected/. Returns 1 when none matches.
preship_report_locate() {
  local dir=$1 want=$2 f h
  [ -n "$want" ] || return 1
  if [ -f "$dir/preship.md" ] && h=$(_preship_sha256 "$dir/preship.md") && [ "$h" = "$want" ]; then
    printf 'preship.md\n'; return 0
  fi
  while IFS= read -r -d '' f; do
    if h=$(_preship_sha256 "$dir/analysis/$f") && [ "$h" = "$want" ]; then
      printf 'analysis/%s\n' "$f"; return 0
    fi
  done < <(_preship_ls_z "$dir/analysis" '*preship*.md')
  return 1
}
