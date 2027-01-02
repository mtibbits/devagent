#!/usr/bin/env bash
# scripts/lib/potholes.sh — #611 two-layer pothole register.
#
# bash >= 4.4: namerefs (local -n) and empty-array expansion under set -u. The
# resolver sources this lib unconditionally, so the floor is plugin-wide
# (README states it); fail with the cause named rather than a cryptic
# `local: -n: invalid option` from inside a sourced lib.
# The same 4.4 floor is doctor's bash gate (scripts/lib/prereqs.sh, #986).
if [ "${BASH_VERSINFO[0]}" -lt 4 ] || { [ "${BASH_VERSINFO[0]}" -eq 4 ] && [ "${BASH_VERSINFO[1]}" -lt 4 ]; }; then
  echo "potholes.sh: bash >= 4.4 required (found ${BASH_VERSION}) — devAgent's scripts need a modern bash (Git Bash, WSL and Linux all provide 5.x)" >&2
  # A `return` is swallowed by callers without set -e (doctor, template.sh) and
  # the next call then misreports a config fault; exit unless sourced interactively.
  case "$-" in *i*) return 1 ;; *) exit 1 ;; esac
fi
# Requires template_resolve.sh (which sources paths/io/config) sourced FIRST;
# template_resolve.sh sources this file at its end, so any consumer of the
# resolver gets these for free.
#
# Layers, in READ order (the first copy of a deduped line wins):
#   seed      <plugin>/templates/potholes.md — public, never written by the workflow
#   workflow  [project.<p>.paths].potholes_workflow, else global [paths].potholes_workflow
#             — private, shared by every project; cites (<project> Issue-N)
#   project   [project.<p>.paths].potholes, else <devdoc_dir>/templates/potholes.md
#             — private, one per project; cites (Issue-N)
# "Present" = the file exists AND is non-empty (-s, not -f: a zero-byte file
# would desynchronise the awk FNR==1 layer markers in potholes_show_union).
# The workflow/project paths are printed even when the file does not exist
# yet: promote-potholes.sh --apply bootstraps them.

# Citation grammar (#612), in ONE place: a line ends `(<tok>[; <tok>]*).` where
# <tok> is `(<project> )?Issue-N` (N: [0-9]+ or Fork-[0-9]+). The per-layer
# token FORM is potholes_line_cite_ok's business (project: bare; workflow:
# project-qualified); POTHOLES_CITE_TAIL_RE only recognises the shape (sed -E /
# grep -E). potholes_cite_re builds the layer-aware CHECK match, the own token
# anywhere in the list: the SHARED workflow file must carry the project token (a
# bare (Issue-42) moved there by the #613 migration would otherwise satisfy
# EVERY project's Issue-42), and so must the SEED for every project except the
# one whose source_dir IS the plugin — the seed's bare (Issue-N) citations are
# that project's own history (red-team #611). The project layer and temp files
# accept the bare form. Every consumer — potholes_cited_union (--check and the
# post-apply postcondition), the --add/--amend/--retire end-rule, the body-strip,
# the union-read dedupe — reads these constants; none re-spells them (a guard
# and its probe share one predicate, Issue-585). Two unions: the READ union
# (potholes_show_union) EXCLUDES each layer's Retired section; the CHECK union
# (potholes_cited_union) reads the layer FILES, Retired included.
POTHOLES_PROJ_RE='[A-Za-z0-9_-]+'
POTHOLES_ISSUE_RE='Issue-(Fork-)?[0-9]+'     # #613: tightened from Issue-[A-Za-z0-9-]+
POTHOLES_TOK_RE="(${POTHOLES_PROJ_RE} )?${POTHOLES_ISSUE_RE}"
# shellcheck disable=SC2034  # consumed by scripts that source this lib (promote-potholes.sh _body)
POTHOLES_CITE_TAIL_RE=" *\\(${POTHOLES_TOK_RE}(; ${POTHOLES_TOK_RE})*\\)\\.\$"
POTHOLES_RETIRED_HEADING='## Retired (mechanised)'   # written only by --retire and by a curation (#1360); excluded from the READ union
# shellcheck disable=SC2034  # consumed by promote-potholes.sh (--add warn-cap) and tests/potholes-seed-canary.bats
POTHOLES_SECTION_CAP=25                              # --add warns at >= this many bullets in the target LAYER FILE's section
# shellcheck disable=SC2034  # consumed by tests/potholes-seed-canary.bats and the Issue-613 migration
POTHOLES_SEED_TOTAL_CAP=100                          # the curated seed's hard bullet ceiling (#613)
# Retired-line SHAPE — written by #612's _retire_result; #613's potholes_file_check polices WHERE it may sit.
POTHOLES_RETIRED_SEP=' — mechanised by '              # between a retired line's text and its mechanism; no regex metacharacter
# #1360: a lesson that a curation dropped sits under the same heading, so every reader
# that skips retired lines skips it too. An older devagent refuses such a line in
# potholes_file_check, so its drain defers; it never reads the lesson as a live one.
POTHOLES_DROPPED_SEP=' — dropped by curation: '       # between a dropped lesson's text and the reason
POTHOLES_RETIRED_LINE_RE="^- \\[[^]]+\\] .*(${POTHOLES_RETIRED_SEP}|${POTHOLES_DROPPED_SEP})"
# potholes_cite_tokens for the awk programs below: cite_tokens(<cited line>, <array>) — the count.
_POTHOLES_AWK_TOKENS='function cite_tokens(s, toks) { sub(/^.*\(/, "", s); sub(/\)\.$/, "", s); return split(s, toks, "; ") }'
# _potholes_plugin_name <dir> — the "name" in <dir>/.claude-plugin/plugin.json, or "".
_potholes_plugin_name() {
  [ -f "$1/.claude-plugin/plugin.json" ] || return 1
  # first "name" key wins — the manifest's top-level name precedes author.name
  sed -n 's/.*"name"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' "$1/.claude-plugin/plugin.json" | head -1
}
_POTHOLES_OWNER_MEMO=""   # "<project>=yes|no"
# _potholes_owns_seed <project> — does the project DEVELOP the plugin whose seed
# is being read? Keyed on PROVENANCE, not filesystem identity: the seed's own
# tree (dirname of the seed, up one) and the project's source_dir must both
# carry a .claude-plugin/plugin.json with the same "name". The installed copy
# under ~/.claude/plugins/cache and the source checkout then agree (red-team r2:
# a plugin_root() comparison was true only when run from the source tree).
_potholes_owns_seed() {
  local sd seed_root sn pn
  if [ -n "$_POTHOLES_OWNER_MEMO" ] && [ "${_POTHOLES_OWNER_MEMO%%=*}" = "$1" ]; then
    [ "${_POTHOLES_OWNER_MEMO#*=}" = yes ]; return
  fi
  _POTHOLES_OWNER_MEMO="$1=no"
  sd="$(config_get_project_field "$1" source_dir 2>/dev/null || true)"
  seed_root="$(dirname "$(dirname "$(potholes_seed_path)")")"
  [ -n "$sd" ] && [ -d "$sd" ] || return 1
  sn="$(_potholes_plugin_name "$seed_root" || true)"; pn="$(_potholes_plugin_name "$sd" || true)"
  if [ -n "$sn" ] && [ "$sn" = "$pn" ]; then _POTHOLES_OWNER_MEMO="$1=yes"; return 0; fi
  return 1
}
potholes_cite_re() {   # <project> <issue_id> <layer> — the own token may sit anywhere in the list
  local tok
  case "$3" in
    workflow) tok="$1 $2" ;;                                        # the shared file always names the project
    seed)     if _potholes_owns_seed "$1"; then tok="($1 )?$2"; else tok="$1 $2"; fi ;;
    *)        tok="($1 )?$2" ;;
  esac
  printf '\\(([^)]*; )?%s(; [^)]*)?\\)\n' "$tok"
}

# potholes_cite_split <line> — SETTER: CITE_BODY, the line without its citation, and
# CITE_TOKS, the citation's tokens, one per line. rc 1, with the whole line in CITE_BODY,
# when the line does not end in a well-formed tail. Forks nothing: it runs once per entry.
# shellcheck disable=SC2034  # the callers read both
potholes_cite_split() {
  CITE_BODY="$1" CITE_TOKS=""
  [[ "$1" =~ $POTHOLES_CITE_TAIL_RE ]] || return 1
  CITE_BODY="${1%"${BASH_REMATCH[0]}"}"
  CITE_TOKS="${BASH_REMATCH[0]#*(}"; CITE_TOKS="${CITE_TOKS%).}"; CITE_TOKS="${CITE_TOKS//; /$'\n'}"
}
# potholes_cite_tokens <line> — CITE_TOKS on stdout, same rc. potholes_cite_join is
# its inverse (tokens on stdin → the "; "-joined list), so no caller re-spells
# the separator.
potholes_cite_tokens() { potholes_cite_split "$1" || return 1; printf '%s\n' "$CITE_TOKS"; }
potholes_cite_join() { paste -sd ';' | sed 's/;/; /g'; }
# potholes_tokens_has <tokens> <tok> — is <tok> in the newline-separated
# <tokens> (case-insensitive)? Pure bash — the callers loop over tokens.
potholes_tokens_has() {
  local t
  while IFS= read -r t; do [ "${t,,}" = "${2,,}" ] && return 0; done <<< "$1"
  return 1
}

# potholes_own_token <project> <issue_id> <layer> — the calling issue's token in
# the layer's form (workflow: project-qualified; any other layer: bare).
potholes_own_token() { case "$3" in workflow) printf '%s %s' "$1" "$2" ;; *) printf '%s' "$2" ;; esac; }

# potholes_layer_form <layer> — the token FORM regex for a layer (workflow:
# '<project> Issue-N'; any other layer: bare 'Issue-N'). ONE spelling, shared by
# potholes_line_cite_ok (staging rails) and potholes_file_check (the file
# contract, #613) — a guard and its probe share a predicate (Issue-585).
potholes_layer_form() {
  case "$1" in
    workflow) printf '^%s %s$\n' "$POTHOLES_PROJ_RE" "$POTHOLES_ISSUE_RE" ;;
    *)        printf '^%s$\n' "$POTHOLES_ISSUE_RE" ;;
  esac
}
# potholes_token_form_reason <layer> <tok> — the diagnostic for a token outside
# the layer's form; <tok> may be a printf '%s' placeholder (potholes_file_check
# hands the format to awk's sprintf).
potholes_token_form_reason() {
  case "$1" in
    workflow) printf "workflow-layer token '%s' must be '<project> Issue-N' — the shared register cites the project\n" "$2" ;;
    *)        printf "%s-layer token '%s' must be bare 'Issue-N'\n" "$1" "$2" ;;
  esac
}

# potholes_line_cite_ok <project> <issue_id> <layer> <line> — every token is in
# the LAYER's form and the caller's own token is present (case-insensitive).
# Reason on stderr, rc 1. Any layer other than workflow takes the bare form.
potholes_line_cite_ok() {
  local project="$1" issue_id="$2" layer="$3" line="$4" toks t own=0 want form
  toks="$(potholes_cite_tokens "$line")" \
    || { echo "line must end with a citation '(<tok>[; <tok>]*).': $line" >&2; return 1; }
  want="$(potholes_own_token "$project" "$issue_id" "$layer")"
  form="$(potholes_layer_form "$layer")"
  while IFS= read -r t; do
    if ! [[ "$t" =~ $form ]]; then
      potholes_token_form_reason "$layer" "$t" >&2
      return 1
    fi
    [ "${t,,}" = "${want,,}" ] && own=1
  done <<< "$toks"
  [ "$own" -eq 1 ] || { echo "citation lacks this issue's own token '$want': $line" >&2; return 1; }
}

# potholes_section_count <file> <heading> — bullets under that heading; 0 for an
# absent file. Shared by --add's warn-cap and the seed-cap canary.
potholes_section_count() {
  [ -f "$1" ] || { echo 0; return; }
  S="$2" awk '/^## /{in_=($0==ENVIRON["S"])} in_ && /^- /{c++} END{print c+0}' "$1"
}

# potholes_file_check <layer> <file> [<label>] — the register FILE contract (#613): ONE
# predicate for every writer and the suite. promote-potholes.sh --apply runs it on
# each temp copy before writing (so a pre-existing violation DEFERs, line quoted);
# the Issue-613 migration runs it on every file it writes; tests/potholes-
# postcondition.bats pins it. Layer: seed | project (bare tokens) | workflow
# (project-qualified tokens).
#   1  no bullet immediately before a '## ' heading
#   2  every '- ' line ends in the citation grammar (POTHOLES_CITE_TAIL_RE)
#   3  every token of every citation is in the layer's form (FORM only — the
#      seed's extra rule, no fork token, is potholes_seed_sweep's, not the form's)
#   4  retired-shaped lines only under POTHOLES_RETIRED_HEADING, and only those there
#   5  LF only — no CR byte anywhere
# One "<file>:<line>: <reason>" per violation on stderr — <label> (default: <file>)
# is the path printed, so a caller checking a temp copy names the real file; rc 1
# on any, 0 clean, 2 unreadable / unknown layer (never "clean", Issue-316).
potholes_file_check() {
  local layer="$1" f="$2" form rf
  [ -r "$f" ] || { echo "potholes_file_check: cannot read $f" >&2; return 2; }
  case "$layer" in
    seed|project|workflow) form="$(potholes_layer_form "$layer")"; rf="$(potholes_token_form_reason "$layer" '%s')" ;;
    *) echo "potholes_file_check: unknown layer '$layer' (seed|project|workflow)" >&2; return 2 ;;
  esac
  FORM="$form" RF="$rf" RH="$POTHOLES_RETIRED_HEADING" TAIL="$POTHOLES_CITE_TAIL_RE" \
  RL="$POTHOLES_RETIRED_LINE_RE" F="${3:-$f}" awk "$_POTHOLES_AWK_TOKENS"'
    function bad(reason) { printf "%s:%d: %s\n", ENVIRON["F"], FNR, reason > "/dev/stderr"; rc = 1 }
    BEGIN { rc = 0; prev = ""; retired = 0 }   # explicit: "never clean" AND "never spuriously dirty" are both load-bearing (Issue-316)
    /\r/   { bad("CR byte — register files are LF only") }
    /^## / { if (prev ~ /^- /) bad("bullet immediately before a ## heading"); retired = ($0 == ENVIRON["RH"]) }
    /^- /  {
      if ($0 !~ ENVIRON["TAIL"]) bad("bullet does not end in the citation grammar (<tok>[; <tok>]*).")
      else {
        n = cite_tokens($0, toks)
        for (i = 1; i <= n; i++) if (toks[i] !~ ENVIRON["FORM"]) bad(sprintf(ENVIRON["RF"], toks[i]))
      }
      isret = ($0 ~ ENVIRON["RL"])
      if (isret && !retired) bad("retired-shaped line outside the Retired section")
      if (!isret && retired) bad("non-retired line inside the Retired section")
    }
    { prev = $0 }
    END { exit rc }' "$f"
}

# potholes_curation_check <layer> <base-file> <to-file> <seed-file> [<label>] — did a
# hand edit of a register layer lose a citation or a seed twin, or break the file (#912)?
# The text of an own entry is not compared. Prints a report, then one line per failure,
# all on stdout:
#   missing token: <tok> (was on: <base line>)   a citation token of any base bullet, Retired
#                                                ones included, that no <to> bullet carries;
#                                                compared whole and case-insensitively
#   lost seed twin: <seed line>                  a base bullet whose body is a seed line's,
#                                                now neither an active bullet with that body
#                                                nor a Retired line made from it
#   <label>:<line>: <reason>                     potholes_file_check on <to-file>
# Active means under a `## ` heading that is not the Retired one, in all three files: a
# bullet above the first heading is no twin, but its tokens count. One trailing CR is
# dropped before comparing, so a CRLF copy fails on the contract alone. A base bullet
# whose citation does not parse has no tokens to compare.
# rc 0 clean, 1 on any failure, 2 unreadable / unknown layer / awk failed (never "clean").
potholes_curation_check() {
  local layer="$1" base="$2" to="$3" seed="$4" f rc=0 crc=0
  case "$layer" in
    project|workflow) ;;
    *) echo "potholes_curation_check: unknown layer '$layer' (project|workflow)" >&2; return 2 ;;
  esac
  for f in "$base" "$to" "$seed"; do
    [ -r "$f" ] || { echo "potholes_curation_check: cannot read $f" >&2; return 2; }
  done
  # `role=` operands name the files: an empty one has no line to be recognised by. awk
  # exits 10 for a finding, since 1 is also busybox awk's own error exit.
  RH="$POTHOLES_RETIRED_HEADING" SEP="$POTHOLES_RETIRED_SEP" TAIL="$POTHOLES_CITE_TAIL_RE" BYTES="$(($(wc -c < "$base"))) -> $(($(wc -c < "$to")))" \
  LC_ALL=C awk "$_POTHOLES_AWK_TOKENS"'
    function cut(s) {   # at a blank, so never inside a UTF-8 character
      if (length(s) <= 100) return s
      s = substr(s, 1, 100); sub(/ [^ ]*$/, "", s)
      return s " ..."
    }
    function kept(body,   i, want) {
      if (body in active_to) return 1
      want = substr(body, 3) ENVIRON["SEP"]
      for (i = 1; i <= nret; i++) if (substr(retired_to[i], 1, length(want)) == want) return 1
      return 0
    }
    function row(role, sec) { return (n[role, sec] + 0) " " (tw[role, sec] + 0) " " (n[role, sec] - tw[role, sec]) }
    FNR == 1 { sec = ""; retired = 0 }
    { sub(/\r$/, "") }
    /^## / {
      sec = $0; retired = (sec == ENVIRON["RH"])
      if (role != "seed" && !retired && !(sec in known)) { known[sec] = 1; secs[++ns] = sec }
      next
    }
    /^- / {
      body = $0; cited = sub(ENVIRON["TAIL"], "", body); active = (sec != "" && !retired)
      if (role == "seed") { if (active && !(body in seeds)) seeds[body] = $0; next }
      twin = (active && (body in seeds))
      if (active) { total[role]++; n[role, sec]++; tw[role, sec] += twin } else if (retired) gone[role]++
      if (role == "to") {
        if (active) active_to[body] = 1
        else if (retired && sub(/^- \[[^]]+\] /, "", body)) retired_to[++nret] = body
      } else if (twin && !(body in twins)) { twins[body] = 1; twin_of[++nt] = body }
      if (!cited) next
      c = cite_tokens($0, toks)
      for (i = 1; i <= c; i++) {
        k = tolower(toks[i])
        if (role == "to") have[k] = 1
        else if (!(k in lost)) { lost[k] = "missing token: " toks[i] " (was on: " cut($0) ")"; tok_of[++nk] = k }
      }
    }
    END {
      printf "bullets: %d -> %d active, %d -> %d retired; file bytes: %s\n", total["base"], total["to"], gone["base"], gone["to"], ENVIRON["BYTES"]
      print "active bullets, seed twins, own lines per section (before -> after):"
      for (i = 1; i <= ns; i++) print "  " row("base", secs[i]) " -> " row("to", secs[i]) "  " secs[i]
      for (i = 1; i <= nk; i++) if (!(tok_of[i] in have)) { bad = 10; print lost[tok_of[i]] }
      for (i = 1; i <= nt; i++) if (!kept(twin_of[i])) { bad = 10; print "lost seed twin: " cut(seeds[twin_of[i]]) }
      exit bad + 0
    }' role=seed "$seed" role=base "$base" role=to "$to" || rc=$?
  case "$rc" in 0|10) ;; *) echo "potholes_curation_check: awk failed (rc $rc)" >&2; return 2 ;; esac
  potholes_file_check "$layer" "$to" "${5:-}" 2>&1 || crc=$?
  [ "$crc" -le 1 ] || return 2
  [ "$rc" -eq 0 ] && [ "$crc" -eq 0 ]
}

# potholes_line_sha1 <line> — sha1 of the LF-normalised line (one trailing CR
# stripped, no newline appended): the #613 ledger key, defined here so a ledger
# reader can re-derive it (the Issue-613 migration mirrors it in Python). A CRLF
# and an LF copy of one line hash alike, so a row survives a line-ending accident.
potholes_line_sha1() { printf '%s' "${1%$'\r'}" | sha1sum | cut -d' ' -f1; }

# potholes_seed_sweep <file> [<word>…] — the #613 privacy sweep the curated seed
# must pass: ONE predicate for the migration (which passes the operator's
# usernames) and tests/potholes-seed-canary.bats (which passes the git e-mail
# local part). Universe, DECLARED: a fork-tracker token (Issue-Fork-);
# home paths (/home/, /Users/, ~/, /mnt/<drive>/) — drive forms like /c/ and c:/
# are NOT in it (they are lesson content, not locations); URLs and
# .local/.lan/.internal hosts; e-mail addresses; each <word> whole, case-
# insensitively. Project NAMES are potholes_private_name_hits' business.
# Prints "<line>: <kind>: <text>" per hit; rc 1 iff any; rc 2 when grep could
# not run (never "clean", Issue-316).
potholes_seed_sweep() {
  local seed="$1"; shift
  local -a kinds=(fork path host email)
  local -a pats=('Issue-Fork-' '(^|[^A-Za-z0-9_])(/home/|/Users/|~/|/mnt/[a-z]/)'
                 '([a-z]+://|[A-Za-z0-9-]+\.(local|lan|internal)\b)' '[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}')
  local w i f out l grc rc=0
  [ -r "$seed" ] || { echo "potholes_seed_sweep: cannot read $seed" >&2; return 2; }
  for w in "$@"; do [ -n "$w" ] && { kinds+=("word:$w"); pats+=("$w"); }; done
  for i in "${!kinds[@]}"; do
    case "${kinds[i]}" in word:*) f=-iwF ;; *) f=-E ;; esac      # words are whole-word literals
    grc=0; out="$(grep -n "$f" -- "${pats[i]}" "$seed")" || grc=$?
    [ "$grc" -le 1 ] || { echo "potholes_seed_sweep: grep rc $grc on $seed" >&2; return 2; }
    [ -z "$out" ] && continue
    while IFS= read -r l; do printf '%s: %s: %s\n' "${l%%:*}" "${kinds[i]}" "${l#*:}"; done <<< "$out"; rc=1
  done
  return $rc
}

potholes_seed_path() { printf '%s\n' "$(template_plugin_dir)/potholes.md"; }

# The workflow/project paths cost 1-2 config reads (python3 spawns) each, and
# one script run asks for them several times — memoised per project. The memo
# runs in the CALLER's shell (never inside a `$( )` or `< <( )`), so a lookup
# failure dies loudly here instead of vanishing with a subshell (#611 review).
_POTHOLES_MEMO_PROJECT=""; _POTHOLES_MEMO_WF=""; _POTHOLES_MEMO_PR=""
_potholes_memo() {
  local project="$1" d
  [ "$_POTHOLES_MEMO_PROJECT" = "$project" ] && [ -n "$_POTHOLES_MEMO_PROJECT" ] && return 0
  _POTHOLES_MEMO_WF="$(template_project_paths_override "$project" potholes_workflow)" \
    || die "potholes: workflow register lookup failed for '$project' — see above"
  _POTHOLES_MEMO_PR="$(template_project_paths_override "$project" potholes)" \
    || die "potholes: project register lookup failed for '$project' — see above"
  if [ -z "$_POTHOLES_MEMO_PR" ]; then
    d="$(template_devdoc_dir "$project")"
    [ -n "$d" ] && _POTHOLES_MEMO_PR="${d%/}/templates/potholes.md"
  fi
  _POTHOLES_MEMO_PROJECT="$project"
}
potholes_workflow_path() { _potholes_memo "$1"; printf '%s\n' "$_POTHOLES_MEMO_WF"; }
potholes_project_path()  { _potholes_memo "$1"; printf '%s\n' "$_POTHOLES_MEMO_PR"; }

# potholes_layer_files <project> — "<layer> <path>" per PRESENT file, seed first.
potholes_layer_files() {
  local project="$1" s
  _potholes_memo "$project"
  s="$(potholes_seed_path)"; [ -s "$s" ] && printf 'seed %s\n' "$s"
  [ -n "$_POTHOLES_MEMO_WF" ] && [ -s "$_POTHOLES_MEMO_WF" ] && printf 'workflow %s\n' "$_POTHOLES_MEMO_WF"
  [ -n "$_POTHOLES_MEMO_PR" ] && [ -s "$_POTHOLES_MEMO_PR" ] && printf 'project %s\n' "$_POTHOLES_MEMO_PR"
  return 0
}

# _potholes_layers_into <project> <layers-array> <paths-array> [<layer> <file>] — fill two
# parallel arrays (layer names, paths) with the PRESENT layers, seed first. With the pair,
# <file> stands in place of that layer's file (#1360: a curation before it is applied).
_potholes_layers_into() {
  local project="$1" line
  local -n _l="$2" _p="$3"
  _l=(); _p=()
  _potholes_memo "$project"          # in THIS shell, before the process substitution below
  while IFS= read -r line; do
    [ -n "$line" ] || continue
    _l+=("${line%% *}")
    if [ "${line%% *}" = "${4:-}" ]; then _p+=("$5"); else _p+=("${line#* }"); fi
  done < <(potholes_layer_files "$project")
}

# potholes_union_headings <project> — every '## ' heading across the present layers.
potholes_union_headings() {
  local -a _layers files
  _potholes_layers_into "$1" _layers files
  [ "${#files[@]}" -gt 0 ] || return 0
  grep -h '^## ' -- "${files[@]}" | grep -vxF -- "$POTHOLES_RETIRED_HEADING" | sort -u
}

# potholes_cited_union <project> <issue_id> [file…] — does ANY present layer (or an
# extra file, e.g. a temp copy about to be written, matched with the bare-form
# grammar) cite the issue? Closing paren load-bearing (Issue-1 must not match
# Issue-10)); the per-layer grammar is potholes_cite_re's.
potholes_cited_union() {
  local project="$1" issue_id="$2"; shift 2
  local -a files=("$@") lnames=() layers paths
  [ "${#files[@]}" -eq 0 ] || lnames=("${files[@]/*/extra}")   # every extra file uses the bare-form grammar
  _potholes_layers_into "$project" layers paths
  files+=("${paths[@]}"); lnames+=("${layers[@]}")
  local i re
  _potholes_owns_seed "$project" || true     # memoise in THIS shell, not inside the $( ) below
  for i in "${!files[@]}"; do
    [ -s "${files[i]}" ] || continue
    re="$(potholes_cite_re "$project" "$issue_id" "${lnames[i]}")"
    grep -qiE -- "$re" "${files[i]}" && return 0
  done
  return 1
}

# _potholes_walk <show|entries> "<layer names>" <path>… — the ONE decision of which
# entries the readers load, over the files in READ order. `show` prints the READ
# union (potholes_show_union), `entries` one record per bullet (potholes_entries),
# so the sizes and the ceilings (#1359) can never count what the readers skip.
# Bullets are deduped by their citation-STRIPPED text (the whole multi-token
# suffix, POTHOLES_CITE_TAIL_RE as a dynamic awk regex): the seed cites (Issue-N)
# where the workflow layer cites (<project> Issue-N; …) for the same lesson.
# Each layer's Retired section (#612) is skipped. An indented line right after an
# entry belongs to it, as pothole_pages.py's blocks() reads the union: after a
# dropped copy that is the entry printed above the copy. Runs under mawk too.
_potholes_walk() {
  local mode="$1" names="$2"; shift 2
  MODE="$mode" LAYERS="$names" RH="$POTHOLES_RETIRED_HEADING" RE="$POTHOLES_CITE_TAIL_RE" awk '
    BEGIN { split(ENVIRON["LAYERS"], L, " "); entries = (ENVIRON["MODE"] == "entries") }
    FNR == 1 {
      i++; skip = 0; cur = 0
      if (!entries) { if (i > 1) print ""; printf "# layer: %s\n# source: %s\n\n", L[i], FILENAME }
    }
    /^## / { skip = ($0 == ENVIRON["RH"]) }
    skip && !entries { next }
    /^- / {
      class = "read"; from = "-"
      if (skip) class = "retired"
      else {
        k = $0
        sub(ENVIRON["RE"], "", k)
        if (k in seen) { class = "copy"; from = seen[k] } else seen[k] = L[i]
      }
      if (entries) {
        n++
        cites = match($0, ENVIRON["RE"]) ? split(substr($0, RSTART), toks, "; ") : 1   # no citation: still one entry read
        head[n] = class "\t" L[i] "\t" from "\t" cites; bytes[n] = length($0) + 1; text[n] = $0
        if (class != "copy") cur = n
        next
      }
      if (class == "copy") next
    }
    !entries { print; next }
    /^[ \t]/ && /[^ \t\r\f\v]/ { if (cur) bytes[cur] += length($0) + 1; next }
    { cur = 0 }
    END { for (j = 1; j <= n; j++) print head[j] "\t" bytes[j] "\t" text[j] }' "$@"
}

# potholes_show_union <project> — seed + workflow + project. '# layer:' markers
# ONLY when >1 layer is present (rc 1 and no output otherwise, so template_show
# falls back to the single-layer form — byte-identical to pre-#611 output).
# What is left out (copies, Retired sections) is _potholes_walk's: this is the
# READ union — retired lines stop costing reads.
potholes_show_union() {
  local project="$1"
  local -a layers paths
  _potholes_layers_into "$project" layers paths
  [ "${#paths[@]}" -gt 1 ] || return 1
  printf '# === template potholes (layers=%s) ===\n' "$(IFS=,; printf '%s' "${layers[*]}")"
  _potholes_walk show "${layers[*]}" "${paths[@]}"
}

# potholes_entries <layer> <path> [<layer> <path>]… (#1359) — one TAB-separated
# record per bullet, in file order, no field ever empty:
#   <read|copy|retired> <layer> <the layer a copy repeats, or -> <triggers> <bytes> <text>
# A trigger is one citation token; bytes are the line, its newline and the indented
# lines that belong to it. Every row carries its own size: a reader's total is the
# sum of the `read` rows. It takes paths, not a project, so a caller can ask about
# any file: after `potholes_entries seed <seed> workflow <file>` the `copy` rows of
# `seed` are the seed entries that file repeats. Pass readable regular files.
potholes_entries() {
  local names="" ; local -a files=()
  while [ "$#" -ge 2 ]; do
    # an empty file has no line to announce its layer (FNR == 1), so it is left out
    if [ -s "$2" ]; then names+="${names:+ }$1"; files+=("$2"); fi
    shift 2
  done
  [ "${#files[@]}" -gt 0 ] || return 0       # awk with no file would read stdin
  LC_ALL=C _potholes_walk entries "$names" "${files[@]}"
}

# potholes_layer_sizes <project> [<layer> <file>] (#1359) — "<layer> TAB <triggers> TAB <bytes> TAB
# <path>" for each PRESENT private layer: what the readers load from it.
# `unreadable` stands in both numbers for a layer that is no readable regular file
# (the other is measured without it). rc 2, and nothing printed, when the seed is
# present and cannot be read or awk fails: never a zero (Issue-316). An absent seed
# is no error: the readers then drop no copies either. The pair is
# _potholes_layers_into's.
potholes_layer_sizes() {
  local -a layers paths args=()
  local -A size=()
  local i ly out sums
  _potholes_layers_into "$1" layers paths "${@:2}"
  for i in "${!layers[@]}"; do
    ly="${layers[i]}"
    if [ -f "${paths[i]}" ] && [ -r "${paths[i]}" ]; then args+=("$ly" "${paths[i]}") size[$ly]=$'0\t0'
    elif [ "$ly" = seed ]; then return 2
    else size[$ly]=$'unreadable\tunreadable'; fi
  done
  out="$(potholes_entries "${args[@]}")" || return 2
  sums="$(awk -F'\t' '$1 == "read" { t[$2] += $4; b[$2] += $5 }
    END { for (ly in t) print ly "\t" t[ly] "\t" b[ly] }' <<< "$out")" || return 2
  while IFS=$'\t' read -r ly out; do [ -z "$ly" ] || size[$ly]="$out"; done <<< "$sums"
  for i in "${!layers[@]}"; do
    ly="${layers[i]}"
    [ "$ly" = seed ] || printf '%s\t%s\t%s\n' "$ly" "${size[$ly]}" "${paths[i]}"
  done
}

# --- the size ceilings (#1359) -------------------------------------------------
# Optional, per layer, in triggers and in bytes. The shared layer's two sit in the
# table that NAMES the shared file, so a ceiling never judges another file; the
# project layer's two sit in [project.<name>.paths]. They refuse nothing: doctor
# shows the sizes against them, and cleanup says when a curation is due.
# shellcheck disable=SC2034  # read by doctor.sh and tests/potholes-ceiling.bats
POTHOLES_CEILING_KEYS=(potholes_max_triggers potholes_max_bytes potholes_workflow_max_triggers potholes_workflow_max_bytes)
POTHOLES_CEILING_RE='^[1-9][0-9]{0,17}$'    # 18 digits always fit bash's 64-bit integers; 19 may wrap
POTHOLES_CEILING_RULE='must be a whole number above 0, of at most 18 digits, got'
_potholes_ceiling_ok() { local LC_ALL=C; [[ "$1" =~ $POTHOLES_CEILING_RE ]]; }   # C: [0-9] is ASCII only

# The functions below are SETTERS: call them bare (with `|| rc=$?`), never inside $( ).

# potholes_ceiling_read <dotted key> — POTHOLES_CEILING (the number, or "") and
# POTHOLES_CEILING_GOT (what an invalid value is, ready to follow the RULE).
# rc 0 valid, 1 not set, 2 invalid, 3 the config cannot be read. config_get exits 1
# for an absent key AND for a table, and only the second says why on stderr, so
# rc 1 with any output is invalid, never "not set".
potholes_ceiling_read() {
  local out rc=0
  POTHOLES_CEILING="" POTHOLES_CEILING_GOT=""
  out="$(config_get "$1" 2>&1)" || rc=$?
  case "$rc" in
    0) if _potholes_ceiling_ok "$out"; then POTHOLES_CEILING="$out"; return 0; fi
       out="${out//[[:cntrl:]]/?}"
       POTHOLES_CEILING_GOT="'${out:0:40}'" ;;
    1) [ -n "$out" ] || return 1
       POTHOLES_CEILING_GOT="a table" ;;
    *) return 3 ;;
  esac
  return 2
}

# potholes_ceiling_table <project> <workflow|project> — POTHOLES_CEILING_TABLE, the
# dotted table that layer's ceilings are read from. A project "names its own shared
# file" by template_project_paths_override's rule: a non-empty potholes_workflow.
potholes_ceiling_table() {
  POTHOLES_CEILING_TABLE="project.$1.paths"
  [ "$2" = workflow ] || return 0
  [ -n "$(config_get "project.$1.paths.potholes_workflow" 2>/dev/null || true)" ] || POTHOLES_CEILING_TABLE=paths
}

# potholes_ceiling_max <project> <workflow|project> <triggers|bytes> — that ceiling:
# POTHOLES_CEILING_KEY is its dotted key and POTHOLES_CEILING_MAX a number, `-`
# (not set) or `invalid`. rc 3 when the config cannot be read.
potholes_ceiling_max() {
  local rc=0
  potholes_ceiling_table "$1" "$2"
  POTHOLES_CEILING_KEY="$POTHOLES_CEILING_TABLE.potholes_max_$3"
  [ "$2" = project ] || POTHOLES_CEILING_KEY="$POTHOLES_CEILING_TABLE.potholes_workflow_max_$3"
  potholes_ceiling_read "$POTHOLES_CEILING_KEY" || rc=$?
  case "$rc" in
    0) POTHOLES_CEILING_MAX="$POTHOLES_CEILING" ;;
    2) POTHOLES_CEILING_MAX=invalid ;;
    *) POTHOLES_CEILING_MAX=- ;;
  esac
  [ "$rc" -ne 3 ] || return 3
}

# potholes_ceiling_judge <triggers> <max> <bytes> <max> — a max is a number, `-`
# (not set) or `invalid`. POTHOLES_SIZE_TEXT is the size line; POTHOLES_SIZE_OVER
# and POTHOLES_SIZE_NEAR name the numbers above their ceiling and from 90% of it.
potholes_ceiling_judge() {
  local what n max none=""
  [ "$2$4" != -- ] || none=" (no ceiling)"
  POTHOLES_SIZE_TEXT="" POTHOLES_SIZE_OVER="" POTHOLES_SIZE_NEAR=""
  for what in triggers bytes; do
    n="$1" max="$2"; shift 2
    POTHOLES_SIZE_TEXT+="${POTHOLES_SIZE_TEXT:+, }$what $n"
    case "$max" in
      -) continue ;;
      invalid) POTHOLES_SIZE_TEXT+=" of an invalid ceiling"; continue ;;
    esac
    POTHOLES_SIZE_TEXT+=" of $max"
    if [ "$n" -gt "$max" ]; then POTHOLES_SIZE_OVER+="${POTHOLES_SIZE_OVER:+ and }$what"
    elif [ "$n" -ge $((max - max / 10)) ]; then POTHOLES_SIZE_NEAR+="${POTHOLES_SIZE_NEAR:+ and }$what"; fi   # 90%, rounded up; cannot overflow
  done
  POTHOLES_SIZE_TEXT+="$none"
}

# potholes_ceiling_report <project> — cleanup's warnings: each private layer above
# its ceiling, and each ceiling whose value is invalid. Silent, and no path lookup,
# when no ceiling is set. Always rc 0: a report never decides a close. The lines
# carry their own rule, because under /devagent:next the agent reads this output
# and never commands/cleanup.md.
potholes_ceiling_report() {
  local project="$1" ly what sizes t b f any=0 failed=0
  local -A max=()
  for ly in workflow project; do
    for what in triggers bytes; do
      potholes_ceiling_max "$project" "$ly" "$what" || failed=1
      max[$ly.$what]="$POTHOLES_CEILING_MAX"
      case "$POTHOLES_CEILING_MAX" in
        -) ;;
        invalid) warn "cleanup: $POTHOLES_CEILING_KEY $POTHOLES_CEILING_RULE $POTHOLES_CEILING_GOT; this ceiling is not checked" ;;
        *) any=1 ;;
      esac
    done
  done
  if [ "$any" -eq 1 ]; then
    # in $( ): a path lookup that fails dies, and must end only this capture
    sizes="$(potholes_layer_sizes "$project")" || { sizes=""; failed=1; }
    while IFS=$'\t' read -r ly t b f; do
      [ -n "$ly" ] && [ "${max[$ly.triggers]}${max[$ly.bytes]}" != -- ] || continue
      if [ "$t" = unreadable ]; then failed=1; continue; fi
      potholes_ceiling_judge "$t" "${max[$ly.triggers]}" "$b" "${max[$ly.bytes]}"
      [ -z "$POTHOLES_SIZE_OVER" ] \
        || warn "cleanup: the pothole register's $ly layer is over its ceiling ($POTHOLES_SIZE_TEXT): a curation is due. The operator can draft one with /devagent:curate $project --layer $ly. For the operator: repeat this line in your report, and do not edit $f in this session"
    done <<< "$sizes"
  fi
  [ "$failed" -eq 0 ] || warn "cleanup: the pothole register's size could not be checked against its ceiling"
  return 0
}

# Fixture-list parsers shared by doctor, the suite canary and the leak gate
# (scripts/lib/post-gate.sh, #966) — ONE grammar. Line 1 is first stripped of
# a UTF-8 BOM (Windows PowerShell 5.1 writes one; left on, it would hide the
# first entry from every scan), then every line of a trailing CR and of leading
# and trailing whitespace. Then a blank line
# and a '#' line are not names; a '# public: <name> <name>…' line is the
# allowlist, printed without its key, and every reader splits it on whitespace
# (so a public name cannot hold a space); any other line is one private name.
_POTHOLES_LIST_STRIP=(-e $'1s/^\xEF\xBB\xBF//' -e $'s/\r$//' -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//')
potholes_fixture_private_names() { sed "${_POTHOLES_LIST_STRIP[@]}" -e '/^$/d' -e '/^#/d' "$1"; }
potholes_fixture_public()        { sed -n "${_POTHOLES_LIST_STRIP[@]}" -e 's/^# public:[[:space:]]*//p' "$1"; }

# _potholes_name_hit <seed> <name>: one name's two counts. Prints
# "<name> citations=<n> words=<m>" and returns 1 on any hit; 0 on none; 2 when
# grep could not run. The pattern reaches grep on stdin (-f -), never in argv.
_potholes_name_hit() {
  local seed="$1" name="$2" c w grc
  # grep -c: rc 0 hits, rc 1 none (prints 0), rc >= 2 could not run — the
  # last must never read as "clean" (Issue-316). -F on both: names are
  # literals, never patterns.
  grc=0; c="$(grep -ciF -f - -- "$seed" <<<"(${name} Issue-")" || grc=$?
  [ "$grc" -le 1 ] || { echo "potholes_private_name_hits: cannot read $seed (grep rc $grc)" >&2; return 2; }
  grc=0; w="$(grep -ciwF -f - -- "$seed" <<<"${name}")" || grc=$?
  [ "$grc" -le 1 ] || { echo "potholes_private_name_hits: cannot read $seed (grep rc $grc)" >&2; return 2; }
  if [ "${c:-0}" -gt 0 ] || [ "${w:-0}" -gt 0 ]; then
    printf '%s citations=%s words=%s\n' "$name" "$c" "$w"
    return 1
  fi
  return 0
}

# potholes_private_name_hits <seed> <name>…
# potholes_private_name_hits --names-fd <N> <seed>
# ONE predicate shared by the suite canary (tests/potholes-seed-canary.bats),
# doctor and the leak gate (register: a guard and its probe share a predicate,
# Issue-585). Prints "<name> citations=<n> words=<m>" per name with any hit;
# rc 1 iff any, rc 2 when it cannot read. Case-insensitive; the citation form
# "(<name> Issue-" is primary, a word-bounded bare mention secondary. The public
# allowlist is the CALLER's filter — this predicate knows nothing of it.
# --names-fd (#966) reads the names, one per line, from file descriptor N: a
# blank line is skipped and a last line with no newline is read. Output and rc
# are the positional form's, and no name reaches an exec argv, so a private
# roster stays out of the process table.
potholes_private_name_hits() {
  local seed name rc=0 hrc fd
  local -a names=()
  if [ "${1:-}" = --names-fd ]; then
    if [ "$#" -ne 3 ] || ! [[ "$2" =~ ^[0-9]+$ ]]; then
      echo "potholes_private_name_hits: usage: --names-fd <N> <file>" >&2
      return 2
    fi
    fd="$2" seed="$3"
    if ! { true <&"$fd"; } 2>/dev/null; then
      echo "potholes_private_name_hits: file descriptor $fd is not open" >&2
      return 2
    fi
    if [ ! -f "$seed" ] || [ ! -r "$seed" ]; then
      echo "potholes_private_name_hits: cannot read $seed" >&2
      return 2
    fi
    while IFS= read -r -u "$fd" name || [ -n "$name" ]; do
      [ -z "$name" ] || names+=("$name")
    done
  else
    seed="$1"; shift
    names=("$@")
  fi
  for name in "${names[@]}"; do
    hrc=0; _potholes_name_hit "$seed" "$name" || hrc=$?
    [ "$hrc" -le 1 ] || return 2
    [ "$hrc" -eq 0 ] || rc=1
  done
  return "$rc"
}
