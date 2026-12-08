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
#     item <section> <start> <end> <label>         (sections 1 and 2 only)
#     evidence <section> tests|fix-files <start> <end> <item-start|-> <payload>
#   Offsets are 0-based bytes into the raw file, CR included; end is exclusive.
#   An evidence line's range is the line without its LF.
#   The grammar is agents/preship-verifier.md § Artifact format; #1062 reuses it.
#
# Sourcing has no side effects and uses no bash >= 4 construct at source time:
# sow.sh and revise.sh source this file (register Issue-795). Strings reach awk
# through ENVIRON, never awk -v (register: escapes); every regex is mawk-safe.

# The parser program. It is passed to awk as an argument, so an interval-less
# awk sees the same /^a{2}$/ probe the tests rewrite.
# shellcheck disable=SC2016  # awk program: $0 and friends are awk's, not bash's
_PRESHIP_PARSE_AWK='
function clean(s) { sub(/\r$/, "", s); return s }
function ctl(s) { gsub(CTL, "?", s); return s }
function isort(a, n,    i, j, t) {   # ascending numeric sort of a[1..n] (mawk has no asort)
  for (i = 2; i <= n; i++) { t = a[i]; for (j = i - 1; j >= 1 && a[j] + 0 > t + 0; j--) a[j + 1] = a[j]; a[j + 1] = t }
}
BEGIN {
  CTL = "[" sprintf("%c", 1) "-" sprintf("%c", 31) sprintf("%c", 127) "]"
  nointerval = ("aa" ~ /^a{2}$/) ? 0 : 1
  fsize = ENVIRON["_PRESHIP_FSIZE"] + 0
  off = 0; infence = 0; cur = ""; nsec = 0; nb = 0; nh3 = 0; nev = 0; nvl = 0
  vfound = 0; model = "-"
}
{
  raw = $0; line = clean(raw); start = off; off += length(raw) + 1
  if (NR == 2 && substr(line, 1, 7) == "model: ") model = ctl(substr(line, 8))
  # Fences (CommonMark): an opener of 3+ backticks or tildes, up to 3 spaces in;
  # it closes on the same character at least as long, with only blanks after.
  if (infence) {
    t = line; sub(/^ ? ? ?/, "", t)
    k = 0; while (substr(t, k + 1, 1) == fch) k++
    if (k >= flen && substr(t, k + 1) ~ /^[ \t]*$/) infence = 0
    next
  }
  if (match(line, /^ ? ? ?(```|~~~)/)) {
    t = substr(line, RSTART + RLENGTH - 3); fch = substr(t, 1, 1)
    flen = 0; while (substr(t, flen + 1, 1) == fch) flen++
    infence = 1; next
  }
  if (line ~ /^[ \t]*$/) next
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
        if (match(tl, /^ \(carried from [0-9a-f]{7}\)/)) tl = substr(tl, RLENGTH + 1)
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
  # An unclosed fence swallows the rest of the file, as in CommonMark.
  # The two lines.
  pinned = "-"; tree = "-"; pinoff = -1
  if (vfound) {
    a = l1; sub(/[ \t]+$/, "", a); b = l2; sub(/[ \t]+$/, "", b)
    if (b ~ /^Tree at end: (clean|dirty)$/) tree = substr(b, 14)
    # With no Tree line, the Pinned head line is the nearest one: the report
    # then lacks the Tree line, not the Pinned one.
    if (tree == "-" && b ~ /^Pinned head: ([0-9a-f]{40}|[0-9a-f]{64})$/) { pinned = substr(b, 14); pinoff = l2off }
    else if (a ~ /^Pinned head: ([0-9a-f]{40}|[0-9a-f]{64})$/) { pinned = substr(a, 14); pinoff = l1off }
  }
  # Section ends: the next boundary, the chosen Pinned head line, or EOF.
  for (i = 1; i <= nsec; i++) {
    e = fsize
    for (j = 1; j <= nb; j++) if (bnd[j] > ss[i]) { e = bnd[j]; break }
    if (pinoff > ss[i] && pinoff < e) e = pinoff
    se[i] = e
  }
  # Verdict and the first failing rule, in the documented order.
  why = ""
  if (nointerval) why = "awk lacks interval expressions"
  for (k = 1; k <= 5 && why == ""; k++) if (!(k in seen)) why = "missing section " k
  if (why == "" && dup != "") why = "duplicate section " dup
  if (why == "" && badoff != "") why = "unreadable heading at byte " badoff
  if (why == "" && !vfound) why = "no verdict line"
  nf = 0; for (i = 1; i <= nsec; i++) if (sst[i] == "FAIL") { nf++; fl[nf] = sn[i] }
  if (why == "" && ((v == "fail" && nf == 0) || (v == "pass" && nf > 0))) why = "verdict contradicts statuses"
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
  # Items: a ### line inside section 1 or 2, to the next ### line or its section end.
  ni = 0
  for (i = 1; i <= nh3; i++) {
    if (h3sec[i] != "1" && h3sec[i] != "2") continue
    send = -1
    for (k = 1; k <= nsec; k++) if (ss[k] < h3[i] && h3[i] < se[k] && sn[k] "" == h3sec[i]) send = se[k]
    if (send < 0) continue
    e = send; if (i < nh3 && h3[i + 1] < e) e = h3[i + 1]
    ni++; is[ni] = h3[i]; ie[ni] = e; isec[ni] = h3sec[i]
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
