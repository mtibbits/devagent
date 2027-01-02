# shellcheck shell=bash
# shellcheck disable=SC2154  # the caller sets project and devdoc_dir (see below)
# scripts/lib/potholes-write.sh — #1360: the rules that both writers of a private pothole
# layer follow: the drain (promote-potholes.sh --apply) and a curation (curate-potholes.sh).
# Moved out of promote-potholes.sh, so that neither rule has a second spelling.
#
# Source it after template_resolve.sh, permission.sh and devdoc-repo.sh. The caller sets
# `project`, `devdoc_dir` and MODE (the prefix of a rule's message), and before
# layer_write_open also:
#   LAYER_WHO     the prefix of a rail's message
#   LAYER_KEPT    what a stop leaves as it was ("Issue-1 stays pending")
#   LAYER_RERUN   what to run again
# _parse_stage reads the staging file `$stage`.

# _commit_devdoc_raw — the operator's flag, read RAW (no gate; DA_YES cannot
# stand in for it).
_commit_devdoc_raw() { permission_value "$project" commit_devdoc; }   # #713: the policy alone under trust

# Citation-STRIPPED body of a line — the WHOLE multi-token suffix (a token may
# legitimately carry the project; the body may not).
_body() { potholes_cite_split "$1" || true; printf '%s' "$CITE_BODY"; }
# _retired_line <section> <body> <separator> <why> <tokens> — a line of the Retired section.
_retired_line() { printf -- '- [%s] %s%s%s (%s).' "$1" "$2" "$3" "$4" "${5//$'\n'/; }"; }

# _bullet_shape <line> — single line, '- ' prefix. Owned here, called by every
# rail and every old-line check (one predicate, Issue-585). Reason on stderr, rc 1.
_bullet_shape() {
    case "$1" in *$'\n'*) warn "$MODE: the line must be a SINGLE line"; return 1 ;; esac
    case "$1" in "- "*) ;; *) warn "$MODE: the line must be a bullet starting with '- ' — a heading is not a legal target: $1"; return 1 ;; esac
}
# Optional operator noun list, read ONCE per process (a python3 spawn per read).
_NOUNS_LOADED=0; _NOUNS=""; _NOUNS_RC=0
_nouns() {
    [ "$_NOUNS_LOADED" -eq 1 ] && return 0
    _NOUNS="$(config_get_project_list "$project" paths.potholes_domain_nouns 2>/dev/null)" || _NOUNS_RC=$?
    _NOUNS_LOADED=1
}
# _name_rails <text> — the shared layer's leak rails on text without its citation: neither
# the project's name nor one of its domain nouns. Reason on stderr, rc 1.
_name_rails() {
    local body="$1" hit
    if printf '%s' "$body" | grep -qiF -- "$project"; then
        warn "$MODE: the line names the project ('$project') in its body — the workflow register is shared; strip the noun or use --layer project"; return 1
    fi
    _nouns   # rc 3 (wrong type) refuses; rc 1 (absent) is the common case
    [ "$_NOUNS_RC" -ne 3 ] || { warn "$MODE: [project.$project.paths] potholes_domain_nouns must be an array of strings"; return 1; }
    if [ "$_NOUNS_RC" -eq 0 ] && [ -n "$_NOUNS" ]; then
        hit="$(printf '%s\n' "$body" | grep -iowF -f <(printf '%s\n' "$_NOUNS") | head -1 || true)"
        [ -z "$hit" ] || { warn "$MODE: the body matches paths.potholes_domain_nouns ('$hit') — domain content belongs in --layer project"; return 1; }
    fi
}
# _no_cite_shape <what it is> <text> — text that goes between a Retired line's body and its
# citation holds neither ')' nor 'Issue-'. Reason on stderr, rc 1.
_no_cite_shape() {
    case "$2" in *")"*) warn "$MODE: $1 may not contain ')' — a retired line must carry exactly one citation-shaped tail: $2"; return 1 ;; esac
    case "$2" in *Issue-*) warn "$MODE: $1 may not contain the substring 'Issue-': $2"; return 1 ;; esac
}

# Exact whole-line operations over the ACTIVE region — under a '## ' heading
# that is not the Retired heading; a bullet ABOVE the first heading (a
# bootstrapped skeleton's preamble, a hand edit) belongs to no section and is
# neither a hit nor a legal target. ONE awk program, mode-switched, so the
# region predicate is spelled once. Values travel via ENVIRON — never -v, never
# a regex (a line may carry '(' '[' '*' '$' '\\').
#   count | section | in_retired            → stdout / rc, file untouched
#   delete | replace <new>                  → rewrite the file in place
_region_awk() {   # <mode> <file> <line> [<new>]
    local mode="$1" f="$2" prog
    case "$mode" in
        count)      [ -f "$f" ] || { echo 0; return; } ;;
        in_retired) [ -f "$f" ] || return 1 ;;
    esac
    # shellcheck disable=SC2016  # an awk program, not shell
    prog='
      BEGIN { sec = ""; m = ENVIRON["MODE_"]; c = 0; f = 0 }
      /^## / { sec = $0 }
      { active = (sec != "" && sec != ENVIRON["RH"]); hit = (active && $0 == ENVIRON["L"]) }
      m == "count"      { if (hit) c++; next }
      m == "section"    { if (hit) { print sec; exit }; next }
      m == "in_retired" { if (sec == ENVIRON["RH"] && $0 == ENVIRON["L"]) f = 1; next }
      m == "delete"     { if (!hit) print; next }
      m == "replace"    { if (hit) print ENVIRON["N"]; else print; next }
      END { if (m == "count") print c; if (m == "in_retired") exit !f }'
    case "$mode" in
        delete|replace)   # rewrite in place; the read modes never touch the tree beside a real register
            if MODE_="$mode" RH="$POTHOLES_RETIRED_HEADING" L="$3" N="${4:-}" awk "$prog" "$f" > "$f.2"
            then mv "$f.2" "$f"; else rm -f "$f.2"; return 1; fi ;;
        *)  MODE_="$mode" RH="$POTHOLES_RETIRED_HEADING" L="$3" awk "$prog" "$f" ;;
    esac
}
_hits()         { _region_awk count      "$1" "$2"; }
_section_of()   { _region_awk section    "$1" "$2"; }
_in_retired()   { _region_awk in_retired "$1" "$2" >/dev/null; }
_delete_line()  { _region_awk delete     "$1" "$2"; }
_replace_line() { _region_awk replace    "$1" "$2" "$3"; }

_append_in_section() {   # <file> <heading> <line> — at the END of the section; heading added at EOF if absent
    # A heading valid in the UNION but absent from THIS layer file is added at
    # the end (blank line first: never a bullet directly before a heading).
    grep -qxF -- "$2" "$1" || printf '\n%s\n' "$2" >> "$1"
    # Append at the END of the section: buffer the blank run before the next
    # heading so the line lands after the last bullet and the blank run
    # survives (the #570 hazard). ENVIRON, not -v: -v processes C escapes and
    # would corrupt a `\(`.
    S="$2" L="$3" awk '
      BEGIN{ins=0; nb=0}
      /^## /{
        if (ins==1) { print ENVIRON["L"]; ins=2 }
        for(k=1;k<=nb;k++) print b[k]; nb=0
        print; if (ins==0 && $0==ENVIRON["S"]) ins=1; next
      }
      {
        if (ins==1 && $0 ~ /^[[:space:]]*$/) { b[++nb]=$0; next }
        for(k=1;k<=nb;k++) print b[k]; nb=0; print
      }
      END{
        if (ins==1) { print ENVIRON["L"]; ins=2 }
        for(k=1;k<=nb;k++) print b[k]
        if (ins!=2) exit 9
      }' "$1" > "$1.2" || return 1
    mv "$1.2" "$1"
}

# --- staging-file parser (#612): one op per '## ' block --------------------------
# Parallel arrays, one entry per op. add: A=line, B="" · retire: A=old,
# B=mechanism · amend: A=old, B=new. Block index == op index == the --drop
# number == the "op N" the DEFER messages quote (one op per block, enforced).
OP_SEC=(); OP_LAYER=(); OP_KIND=(); OP_A=(); OP_B=()
_b_reset() { b_sec=""; b_layer=""; b_op=""; b_lines=(); b_old=""; b_new=""; b_mech=""; }
_b_flush() {   # close the current block into the OP_* arrays; malformed → die (rc 1, a parse error)
    [ -n "$b_sec" ] || return 0
    [ -n "$b_layer" ] || die "$MODE: staged block '$b_sec' has no 'layer:' line in $stage — re-stage it with --layer project|workflow"
    case "$b_layer" in project|workflow) ;; *) die "$MODE: unknown layer '$b_layer' in $stage" ;; esac
    case "${b_op:-add}" in
        add)
            [ "${#b_lines[@]}" -gt 0 ] || die "$MODE: add block '$b_sec' has no '- ' line in $stage"
            [ "${#b_lines[@]}" -eq 1 ] || die "$MODE: add block '$b_sec' holds ${#b_lines[@]} '- ' lines in $stage — one op per block (a hand-edit; --add never writes this); re-stage one line per block"
            [ -z "$b_old$b_new$b_mech" ] || die "$MODE: add block '$b_sec' carries old:/new:/mechanism: keys in $stage"
            OP_SEC+=("$b_sec"); OP_LAYER+=("$b_layer"); OP_KIND+=(add); OP_A+=("${b_lines[0]}"); OP_B+=("") ;;
        retire)
            [ -n "$b_old" ] && [ -n "$b_mech" ] || die "$MODE: retire block '$b_sec' needs 'old:' and 'mechanism:' in $stage"
            [ "${#b_lines[@]}" -eq 0 ] && [ -z "$b_new" ] || die "$MODE: retire block '$b_sec' has a stray '- ' or 'new:' line in $stage: ${b_lines[*]:-$b_new}"
            OP_SEC+=("$b_sec"); OP_LAYER+=("$b_layer"); OP_KIND+=(retire); OP_A+=("$b_old"); OP_B+=("$b_mech") ;;
        amend)
            [ -n "$b_old" ] && [ -n "$b_new" ] || die "$MODE: amend block '$b_sec' needs 'old:' and 'new:' in $stage"
            [ "${#b_lines[@]}" -eq 0 ] && [ -z "$b_mech" ] || die "$MODE: amend block '$b_sec' has a stray '- ' or 'mechanism:' line in $stage: ${b_lines[*]:-$b_mech}"
            OP_SEC+=("$b_sec"); OP_LAYER+=("$b_layer"); OP_KIND+=(amend); OP_A+=("$b_old"); OP_B+=("$b_new") ;;
        *)  die "$MODE: unknown op '$b_op' in block '$b_sec' of $stage (add|retire|amend)" ;;
    esac
    _b_reset
}
_parse_stage() {
    local l; _b_reset
    while IFS= read -r l; do
        case "$l" in
            "## "*)         _b_flush; b_sec="$l" ;;
            "layer: "*)     b_layer="${l#layer: }" ;;
            "op: "*)        b_op="${l#op: }" ;;
            "old: "*)       b_old="${l#old: }" ;;
            "new: "*)       b_new="${l#new: }" ;;
            "mechanism: "*) b_mech="${l#mechanism: }" ;;
            "- "*)          [ -n "$b_sec" ] || die "$MODE: staged line before any '## ' section in $stage"
                            b_lines+=("$l") ;;
        esac
    done < <(grep -E '^(## |layer: |op: |old: |new: |mechanism: |- )' "$stage")
    _b_flush
}

# potholes_stage_targets <staging file> <layer> — the line that each staged retire and amend
# of that layer takes away, one a line; nothing for a file that is not pending. rc 1, with
# the reason on stderr, when the file cannot be read or a block is malformed. A subshell: the
# parser's die ends only this call. Call it with errexit on, or test its rc.
potholes_stage_targets() (
    MODE=staging stage="$1" OP_SEC=() OP_LAYER=() OP_KIND=() OP_A=() OP_B=() rc=0
    grep -q '^status: pending' -- "$stage" || rc=$?
    [ "$rc" -ne 1 ] || exit 0
    [ "$rc" -eq 0 ] || exit 1
    _parse_stage
    for rc in "${!OP_KIND[@]}"; do
        [ "${OP_KIND[rc]}" = add ] || [ "${OP_LAYER[rc]}" != "$2" ] || printf '%s\n' "${OP_A[rc]}"
    done
)

# --- the rails -------------------------------------------------------------------
# Both functions exit 3 themselves, after one line that says why. Call them bare: on the
# left of `||` or in `$( )` the exit, the trap and the variables they set would be lost.

# layer_write_open <lock holder> <command to re-run> — SETTER: $doc_repo, LOCKS and $tmp.
# The flag, the repository, the ONE EXIT trap and the devDoc repository lock.
layer_write_open() {
    local lk=0
    # Rail 0 — the operator's RAW flag, before any gate: DA_YES=1 must not stand
    # in for it. false → stop, a one-flag fix, said so.
    if [ "$(_commit_devdoc_raw)" != true ]; then
        warn "$LAYER_WHO: permissions.commit_devdoc is not true for $project — the devdoc-resident register(s) would go uncommitted; $LAYER_KEPT (one-flag fix: [project.$project.permissions] commit_devdoc = true, then re-run $LAYER_RERUN)"
        exit 3
    fi
    doc_repo="$(devdoc_repo_top "$devdoc_dir" || true)"
    [ -n "$doc_repo" ] || { warn "$LAYER_WHO: devdoc_dir $devdoc_dir is not inside a git repo — $LAYER_KEPT"; exit 3; }

    # Every rail for EVERY layer BEFORE any write, so a stop on the second layer
    # never strands a half-written run. Locks are taken here and released by the
    # ONE EXIT trap — a die can never leak one. The register locks nest inside
    # the devDoc repository lock (#749), so they go first and the repository lock
    # last; under cleanup's hold this run is a reentrant child that neither took
    # nor releases it.
    LOCKS=(); tmp=""
    trap _layer_release EXIT
    # #749: the whole run — rails, writes, layer commits — under the repository
    # lock. A held lock stops it (rc 3) like every other rail.
    devdoc_lock_acquire "$devdoc_dir" "$1" "$2" || lk=$?
    if [ "$lk" -ne 0 ]; then
        warn "$LAYER_WHO: the devdoc repository lock was not taken (see above) — $LAYER_KEPT"
        exit 3
    fi
}
_layer_release() {
    local L
    for L in "${LOCKS[@]+"${LOCKS[@]}"}"; do rmdir "$L" 2>/dev/null || true; done
    devdoc_lock_release
    [ -z "$tmp" ] || rm -rf "$tmp"
}
_layer_outside() {   # <layer> <target> — the containment refusal
    warn "$LAYER_WHO: $1 register $2 is not inside the git repo holding devdoc_dir ($doc_repo) — containment bound; $LAYER_KEPT"
    exit 3
}
# layer_rail <layer> <target> — SETTER: LAYER_REPO and LAYER_REL, and the register lock
# into LOCKS. Every condition under which this file may not be written now.
layer_rail() {
    local ly="$1" target="$2" st lock
    LAYER_REPO="$(devdoc_repo_top "$target" || true)"
    # Containment: the repo holding the layer path MUST be the repo holding
    # devdoc_dir — a mistyped absolute path can never make us commit elsewhere.
    if [ -z "$LAYER_REPO" ] || [ "$LAYER_REPO" != "$doc_repo" ]; then _layer_outside "$ly" "$target"; fi
    if devdoc_mid_merge "$LAYER_REPO"; then
        warn "$LAYER_WHO: $LAYER_REPO is mid-merge — $LAYER_KEPT; finish the merge and re-run $LAYER_RERUN"
        exit 3
    fi
    if [ -L "$target" ]; then                             # a link would write THROUGH the containment bound
        warn "$LAYER_WHO: $ly register $target is a symlink — refusing to write through it; $LAYER_KEPT"
        exit 3
    fi
    mkdir -p "$(dirname "$target")"                     # empty dir: invisible to git
    # git's own repo-relative form (#1056): a path typed in another letter case
    # names the same file on Windows, and only git's form matches the index.
    LAYER_REL="$(devdoc_rel "$LAYER_REPO" "$target")" || _layer_outside "$ly" "$target"
    st="$(devdoc_git_ro -C "$LAYER_REPO" status --porcelain -- "$LAYER_REL")"   # #749: no optional index lock
    if [ -n "$st" ]; then
        case "$st" in
            '??'*) warn "$LAYER_WHO: $LAYER_REL is untracked in $LAYER_REPO (a stray skeleton?) — commit or remove it; $LAYER_KEPT" ;;
            *)     warn "$LAYER_WHO: $LAYER_REL is dirty in $LAYER_REPO (another session's in-flight edit) — $LAYER_KEPT; re-run $LAYER_RERUN once it lands" ;;
        esac
        exit 3
    fi
    lock="$target.lock"
    if ! mkdir "$lock" 2>/dev/null; then
        warn "$LAYER_WHO: lock $lock is held — a concurrent closeout is writing this register, or a killed run left it; if no other $LAYER_RERUN is running, rmdir it and re-run. $LAYER_KEPT"
        exit 3
    fi
    LOCKS+=("$lock")
}
