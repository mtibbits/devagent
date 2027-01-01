#!/usr/bin/env bash
# scripts/curate-potholes.sh — /devagent:curate and /devagent:curate-apply (#1360): a smaller
# version of one private pothole layer, drafted by the model and applied by the operator.
#
#   start <project> --layer project|workflow [--triggers <N>] [--bytes <N>]
#   check <project> <draft-id> [--strike <n>[,<n>...]]
#   apply <project> <draft-id> <digest> [--strike <n>[,<n>...]]
#
# start claims <devdoc_dir>/PotholeCurations/<YYYY-MM-DD>-<layer>-<NN>/ and writes meta (the
# layer and its target), base.md (a copy of the layer) and entries-NN.md (the entries the
# readers load, each with an id, in pages a Read returns whole). The model writes
# proposals.md there. check holds it to the rules below, renders draft.md for the operator
# and seals both in `checked`, whose first 12 digits are the digest in the apply command.
# With --strike it only prints the size of what is left. Neither writes the layer.
#
# proposals.md (blank lines are free; blocks are numbered from 1):
#   stopped: <why the target was not reached>
#   ## <n> merge|shorten|drop
#   entry: E<number>.<bytes>
#   new: - <text> (<tok>[; <tok>]*).
#   dropped: <tok>[; <tok>]* | <the lesson's own words> | <why>
#   reason: <why>
# The model names entries by id and types every citation itself: old text never passes
# through it, and a citation list filled in here could not show a loss. A dropped lesson
# goes, with its citations and the reason, under the layer's Retired heading.
#
# apply is the operator's alone. It holds the devDoc lock, makes sure that each listed entry
# still stands in the layer as it did and that no project sharing the layer has a staged
# operation on one, builds the result on the layer as it is now, and commits that one file.
# It refuses an unattended session, but it cannot tell the operator from a model that runs it
# in an attended one: a guard against accidents, not a security boundary.
#
# A draft quotes the register, so it stays in the private devDoc. Declining one is deleting
# its folder; until then cleanup lists it as uncommitted,
# unless devdoc-commit-target.sh (#1388) has committed it, which changes nothing here.
#
# Exit: 0 done | 1 refused or failed, the layer unchanged | 2 usage | 3 apply: the layer
# cannot be written now (commit_devdoc not true, a lock held, the file dirty, untracked or
# changed meanwhile, the repository mid-merge, the path outside the devDoc repository or a link).
set -euo pipefail

DEVAGENT_ROOT="${DEVAGENT_ROOT:-$(cd "$(dirname "$0")/.." && pwd)}"
. "$DEVAGENT_ROOT/scripts/lib/template_resolve.sh"   # pulls paths/io/config + potholes.sh
. "$DEVAGENT_ROOT/scripts/lib/permission.sh"
# shellcheck source=/dev/null
source "$DEVAGENT_ROOT/scripts/lib/trust.sh"
# shellcheck source=/dev/null
source "$DEVAGENT_ROOT/scripts/lib/quarantine.sh"
: "${DEVAGENT_GIT:=git}"
. "$DEVAGENT_ROOT/scripts/lib/devdoc-repo.sh"
. "$DEVAGENT_ROOT/scripts/lib/potholes-write.sh"     # the rules the drain follows too

PAGE_BYTES=28000                                     # a page the Read tool returns whole (#1358)
DRAFT_ID_RE='^[0-9]{4}-[0-9]{2}-[0-9]{2}-(project|workflow)-[0-9]{2}$'

usage() {
    [ "$#" -eq 0 ] || echo "$(_io_progname): $*" >&2
    echo "usage: curate-potholes.sh start <project> --layer project|workflow [--triggers <N>] [--bytes <N>]
       curate-potholes.sh check <project> <draft-id> [--strike <n>[,<n>...]]
       curate-potholes.sh apply <project> <draft-id> <digest> [--strike <n>[,<n>...]]" >&2
    exit 2
}

verb="${1:-}" project="${2:-}"
case "$verb" in start|check|apply) ;; *) usage ;; esac
[ -n "$project" ] || usage
config_is_project "$project" || die "unknown project '$project'"
shift 2
devdoc_dir="$(project_devdoc_dir "$project")"
trust_entry_check "curate-potholes" "$project"

drafts="${devdoc_dir%/}/PotholeCurations"
layer="" LAYER_FILE="" tmp=""
MAX_T=- MAX_B=-

# --- reading a layer ---------------------------------------------------------------

# _layer_file — SETTER: LAYER_FILE, the live file of $layer.
_layer_file() {
    _potholes_memo "$project"
    case "$layer" in
        project)  LAYER_FILE="$_POTHOLES_MEMO_PR" ;;
        workflow) LAYER_FILE="$_POTHOLES_MEMO_WF"
                  [ -n "$LAYER_FILE" ] || die "no workflow register is configured ([paths] potholes_workflow)" ;;
    esac
    [ -s "$LAYER_FILE" ] || die "there is no $layer layer at $LAYER_FILE"
}
# _entries <file> — potholes_entries' rows of $layer, with <file> in place of its file. All
# layers are read, because whether an entry is a copy depends on the ones before it.
_entries() {
    local i
    local -a names paths args=()
    _potholes_layers_into "$project" names paths "$layer" "$1"
    for i in "${!names[@]}"; do args+=("${names[i]}" "${paths[i]}"); done
    potholes_entries "${args[@]}" | LY="$layer" awk -F'\t' '$2 == ENVIRON["LY"]'
}
# _load <file> — SETTER: E_*, one element per bullet of the layer, from 1: its class, the
# layer a copy repeats, its bytes, its text and its section; E_COUNT[<text>] is how often a
# line stands there.
_load() {
    local rows class from bytes text line sec="" n=0 i=0
    E_CLASS=("") E_FROM=("") E_BYTES=(0) E_TEXT=("") E_SEC=("")
    declare -gA E_COUNT=()
    rows="$(_entries "$1")" || die "cannot read the entries of $1"
    while IFS=$'\t' read -r class _ from _ bytes text; do
        [ -n "$class" ] || continue
        E_CLASS+=("$class") E_FROM+=("$from") E_BYTES+=("$bytes") E_TEXT+=("$text")
        E_COUNT[$text]=$((${E_COUNT[$text]:-0} + 1)); n=$((n + 1))
    done <<< "$rows"
    while IFS= read -r line || [ -n "$line" ]; do
        case "$line" in "## "*) sec="${line#\#\# }" ;; "- "*) E_SEC+=("$sec"); i=$((i + 1)) ;; esac
    done < "$1"
    [ "$n" -gt 0 ] && [ "$n" -eq "$i" ] || die "cannot read the entries of $1 ($n of $i)"
}
# _size <file> — SETTER: SIZE_T and SIZE_B, what the readers load of $layer when it is <file>.
_size() {
    local rows ly t b
    SIZE_T="" SIZE_B=""
    rows="$(potholes_layer_sizes "$project" "$layer" "$1")" || die "cannot measure $1"
    while IFS=$'\t' read -r ly t b _; do [ "$ly" != "$layer" ] || { SIZE_T="$t" SIZE_B="$b"; }; done <<< "$rows"
    case "$SIZE_T" in ""|unreadable) die "cannot measure $1" ;; esac
}
# _len <text> — SETTER: LEN, its bytes.
_len() { local LC_ALL=C; LEN="${#1}"; }
# _n <count> <singular> <plural>
_n() { if [ "$1" -eq 1 ]; then printf '1 %s' "$2"; else printf '%s %s' "$1" "$3"; fi; }
_left_out() {
    local c copies=0 gone=0
    for c in "${E_CLASS[@]}"; do case "$c" in copy) copies=$((copies + 1)) ;; retired) gone=$((gone + 1)) ;; esac; done
    printf 'Left out: %s in another place, %s.' "$(_n "$copies" 'copy of an entry' 'copies of entries')" \
        "$(_n "$gone" 'retired or dropped line' 'retired or dropped lines')"
}

# --- start -------------------------------------------------------------------------

# _target <given triggers> <given bytes> — SETTER: MAX_T and MAX_B. A given number replaces
# that one ceiling.
_target() {
    local what given max keys=()
    for what in triggers bytes; do
        given="$1"; shift
        if [ -n "$given" ]; then max="$given"
        else
            potholes_ceiling_max "$project" "$layer" "$what" || die "cannot read the ceilings in config.toml"
            max="$POTHOLES_CEILING_MAX"; keys+=("$POTHOLES_CEILING_KEY")
            [ "$max" != invalid ] || die "$POTHOLES_CEILING_KEY $POTHOLES_CEILING_RULE $POTHOLES_CEILING_GOT"
        fi
        if [ "$what" = triggers ]; then MAX_T="$max"; else MAX_B="$max"; fi
    done
    [ "$MAX_T$MAX_B" != -- ] || die "no target: give --triggers or --bytes, or set ${keys[0]} or ${keys[1]}"
}
# _claim — SETTER: DIR, a new draft folder. The noclobber create of meta is the claim:
# two mkdir calls can both succeed under uutils coreutils.
_claim() {
    local day nn
    day="$(date_tag)"
    for nn in {01..99}; do
        DIR="$drafts/$day-$layer-$nn"
        mkdir -p "$DIR" || die "cannot create $DIR"
        if (set -C; printf 'layer: %s\nmax_triggers: %s\nmax_bytes: %s\n' "$layer" "$MAX_T" "$MAX_B" > "$DIR/meta") 2>/dev/null; then return 0; fi
        [ -e "$DIR/meta" ] || die "cannot write $DIR/meta"
    done
    die "$drafts holds 99 drafts of the $layer layer from $day; delete the ones you declined"
}
# _write_pages — entries-NN.md from base.md and E_*. A page breaks between entries, repeats
# the section it breaks in, and ends in its PAGE line.
_write_pages() {
    local LC_ALL=C line sec="" n=0 i on=0 block="" page="" shown="" last
    local -a pages=()
    _flush() {      # the block read so far goes to this page, or to a new one
        [ -n "$block" ] || return 0
        [ "$((${#block} + ${#sec} + 300))" -le "$PAGE_BYTES" ] || die "entry $n of the $layer layer is longer than a page"
        if [ "$((${#page} + ${#block} + ${#sec} + 300))" -gt "$PAGE_BYTES" ]; then pages+=("$page"); page="" shown=""; fi
        if [ "$shown" != "$sec" ]; then page+="${page:+$'\n'}$sec"$'\n'; shown="$sec"; fi
        page+="$block"; block=""
    }
    while IFS= read -r line || [ -n "$line" ]; do
        case "$line" in
            "## "*) _flush; sec="$line" on=0 ;;
            "- "*)  _flush; n=$((n + 1)) on=0
                    if [ "${E_CLASS[n]}" = read ]; then on=1 block="[E$n.${E_BYTES[n]}] $line"$'\n'; fi ;;
            [$' \t']*) if [ "$on" -eq 1 ] && [[ "$line" == *[![:space:]]* ]]; then block+="$line"$'\n'; else on=0; fi ;;
            *)      on=0 ;;
        esac
    done < "$DIR/base.md"
    _flush
    last="$(_left_out)"
    pages+=("$page"$'\n'"$last"$'\n')
    for i in "${!pages[@]}"; do
        printf '%sPAGE %d/%d\n' "${pages[i]}" "$((i + 1))" "${#pages[@]}" > "$DIR/entries-$(printf '%02d' "$((i + 1))").md"
    done
    PAGES="${#pages[@]}"
}
cmd_start() {
    local given_t="" given_b=""
    while [ "$#" -gt 0 ]; do
        case "$1" in
            --layer|--triggers|--bytes) [ "$#" -ge 2 ] || usage "$1 needs a value" ;;
            *) usage "unknown argument '$1'" ;;
        esac
        case "$1" in
            --layer) layer="$2" ;;
            *) _potholes_ceiling_ok "$2" || usage "$1 $POTHOLES_CEILING_RULE '$2'"
               if [ "$1" = --triggers ]; then given_t="$2"; else given_b="$2"; fi ;;
        esac
        shift 2
    done
    case "$layer" in project|workflow) ;; *) usage "--layer project or --layer workflow is required" ;; esac
    _layer_file
    potholes_file_check "$layer" "$LAYER_FILE" || die "repair the $layer layer before you curate it"
    _target "$given_t" "$given_b"
    _size "$LAYER_FILE"
    potholes_ceiling_judge "$SIZE_T" "$MAX_T" "$SIZE_B" "$MAX_B"
    [ -n "$POTHOLES_SIZE_OVER" ] || die "the $layer layer is already within the target ($POTHOLES_SIZE_TEXT)"
    _claim
    trap 'rm -rf -- "$DIR"' EXIT                         # a refusal below leaves no folder behind
    cat -- "$LAYER_FILE" > "$DIR/base.md"
    _load "$DIR/base.md"
    _write_pages
    trap - EXIT
    [ "$(_commit_devdoc_raw)" = true ] \
        || warn "permissions.commit_devdoc is not true for $project: the draft can be made, but not applied until it is"
    cat <<EOF
layer: $layer $LAYER_FILE
size: $POTHOLES_SIZE_TEXT
draft: ${DIR##*/}
pages: $DIR/entries-01.md to entries-$(printf '%02d' "$PAGES").md
next: write $DIR/proposals.md, then run: check $project ${DIR##*/}
EOF
}

# --- a draft's proposals -------------------------------------------------------------

_unapplied() { [ ! -e "$DIR/applied" ] || die "$1 has been applied; start a new draft"; }
# _open_draft <draft-id> — SETTER: DIR, layer, MAX_T, MAX_B.
_open_draft() {
    local key value
    [[ "$1" =~ $DRAFT_ID_RE ]] || usage "'$1' is no draft id"
    DIR="$drafts/$1"
    [ -f "$DIR/meta" ] || die "there is no draft $DIR"
    _unapplied "$1"
    [ -f "$DIR/base.md" ] || die "there is no $DIR/base.md; start a new draft"
    while IFS= read -r value; do
        key="${value%%: *}" value="${value#*: }"
        case "$key" in layer) layer="$value" ;; max_triggers) MAX_T="$value" ;; max_bytes) MAX_B="$value" ;; esac
    done < "$DIR/meta"
    case "$layer" in project|workflow) ;; *) die "$DIR/meta names no layer" ;; esac
    for value in "$MAX_T" "$MAX_B"; do
        [ "$value" = - ] || _potholes_ceiling_ok "$value" || die "$DIR/meta holds no valid target"
    done
}
# _strikes <list> — SETTER: KEPT, the numbers of the proposals that are not struck.
_strikes() {
    local n
    local -a struck=()
    KEPT=()
    for n in ${1//,/ }; do
        [ "$n" -le "$P_N" ] || die "--strike $n: the draft has $(_n "$P_N" proposal proposals)"
        struck[n]=1
    done
    for ((n = 1; n <= P_N; n++)); do [ -n "${struck[n]:-}" ] || KEPT+=("$n"); done
    [ "${#KEPT[@]}" -gt 0 ] || die "--strike leaves no proposal; to decline a draft, delete its folder $DIR"
}
# _strike_arg <argument>… — SETTER: STRIKE, the list of an optional --strike.
_strike_arg() {
    STRIKE=""
    [ "$#" -gt 0 ] || return 0
    [ "$1" = --strike ] || usage "unknown argument '$1'"
    [ "$#" -ge 2 ] || usage "--strike needs a value"
    [ "$#" -eq 2 ] || usage "unknown argument '$3'"
    STRIKE="$2"
    [[ "$2" =~ ^[1-9][0-9]{0,5}(,[1-9][0-9]{0,5})*$ ]] || usage "--strike takes proposal numbers such as 2,5, got '$2'"
}
# _read_proposals — SETTER: P_N, P_KIND[<n>], STOPPED, and per "<n>.<key>" the number of
# lines (P_COUNT) and their values, one a line (P_VALUE). Only the format is judged here.
_read_proposals() {
    local f="$DIR/proposals.md" l key v n=0
    P_N=0 P_KIND=("") STOPPED=""
    declare -gA P_COUNT=() P_VALUE=()
    [ -f "$f" ] || die "there is no $f"
    ! grep -q $'\r' "$f" || die "proposals.md holds a CR byte; write it with LF line ends"
    while IFS= read -r l || [ -n "$l" ]; do
        n=$((n + 1))
        [[ "$l" == *[![:space:]]* ]] || continue
        if [[ "$l" =~ ^"## "([0-9]{1,6})" "(merge|shorten|drop)$ ]]; then
            P_N=$((P_N + 1)); P_KIND+=("${BASH_REMATCH[2]}")
            [ "${BASH_REMATCH[1]}" = "$P_N" ] || die "proposals.md line $n: proposal ${BASH_REMATCH[1]} stands where proposal $P_N should"
            continue
        fi
        [[ "$l" =~ ^(stopped|entry|new|dropped|reason):(.*)$ ]] || die "proposals.md line $n: not a line of the format: $l"
        key="${BASH_REMATCH[1]}" v="${BASH_REMATCH[2]}"
        v="${v#"${v%%[![:space:]]*}"}"; v="${v%"${v##*[![:space:]]}"}"
        [ -n "$v" ] || die "proposals.md line $n: '$key:' is empty"
        if [ "$key" = stopped ]; then
            [ "$P_N" -eq 0 ] && [ -z "$STOPPED" ] || die "proposals.md line $n: 'stopped:' stands once, before the first proposal"
            STOPPED="$v"; continue
        fi
        [ "$P_N" -gt 0 ] || die "proposals.md line $n: '$key:' stands before the first proposal"
        P_COUNT[$P_N.$key]=$((${P_COUNT[$P_N.$key]:-0} + 1))
        P_VALUE[$P_N.$key]="${P_VALUE[$P_N.$key]+"${P_VALUE[$P_N.$key]}"$'\n'}$v"
    done < "$f"
    [ "$P_N" -gt 0 ] || die "proposals.md holds no proposal"
}

# --- the rules on one proposal ---------------------------------------------------------

_bad() { warn "$MODE: $*"; BAD=1; }
# _cite <line> — SETTER: BODY without "- ", and TOKS, one a line. rc 1 without a citation.
_cite() { potholes_cite_split "$1" || return 1; BODY="${CITE_BODY#- }" TOKS="$CITE_TOKS"; }
# _takes <n> <key> <number, or 2+> — the key count of D4's table.
_takes() {
    local got="${P_COUNT[$1.$2]:-0}"
    case "$3" in
        2+) [ "$got" -ge 2 ] || _bad "a ${P_KIND[$1]} takes 2 or more '$2:' lines, got $got" ;;
        1)  [ "$got" -eq 1 ] || _bad "a ${P_KIND[$1]} takes 1 '$2:' line, got $got" ;;
        0)  [ "$got" -eq 0 ] || _bad "a ${P_KIND[$1]} takes 0 '$2:' lines, got $got" ;;
    esac
}
# _entry_rules <n> — SETTER: P_ORD[<n>], the places of its entries; OLD_TOKS; OLD_BYTES.
_entry_rules() {
    local id ord
    P_ORD[$1]="" OLD_TOKS="" OLD_BYTES=0
    while IFS= read -r id; do
        [[ "$id" =~ ^E([1-9][0-9]{0,6})\.([1-9][0-9]{0,8})$ ]] || { _bad "'$id' is no entry id (E<number>.<bytes>)"; continue; }
        ord="${BASH_REMATCH[1]}"
        if [ "$ord" -ge "${#E_TEXT[@]}" ] || [ "${E_BYTES[ord]}" != "${BASH_REMATCH[2]}" ]; then
            _bad "there is no entry $id; copy the id from its page"; continue
        fi
        case "${E_CLASS[ord]}" in
            copy)    _bad "$id repeats an entry of the ${E_FROM[ord]} layer, and a curation leaves copies alone"; continue ;;
            retired) _bad "$id is a retired or dropped line"; continue ;;
        esac
        [ -n "${E_SEC[ord]}" ] || { _bad "$id stands above the first section"; continue; }
        [ "${E_COUNT[${E_TEXT[ord]}]}" -eq 1 ] || { _bad "$id: the layer holds this line ${E_COUNT[${E_TEXT[ord]}]} times"; continue; }
        _len "${E_TEXT[ord]}"
        [ "$LEN" -eq "$((E_BYTES[ord] - 1))" ] || { _bad "$id has indented lines of its own; edit it by hand"; continue; }
        [ -z "${USED[ord]:-}" ] || { _bad "$id is already in proposal ${USED[ord]}"; continue; }
        USED[ord]="$1"; P_ORD[$1]+="$ord "
        _cite "${E_TEXT[ord]}" || { _bad "$id has no citation"; continue; }
        OLD_TOKS+="$TOKS"$'\n'; OLD_BYTES=$((OLD_BYTES + E_BYTES[ord]))
    done <<< "${P_VALUE[$1.entry]}"
}
# _old_only <tokens> <key> — every citation there is one of the listed entries'.
_old_only() {
    local t
    while IFS= read -r t; do
        potholes_tokens_has "$OLD_TOKS" "$t" || { _bad "'$2:' cites $t, which no listed entry has"; return 1; }
    done <<< "$1"
}
# _reason_rules <what it is> <text> — a reason that goes into the file.
_reason_rules() {
    _no_cite_shape "$1" "$2" || BAD=1
    [ "$layer" != workflow ] || _name_rails "$2" || BAD=1
}
# _recordable <place> — its section can stand in a dropped line, "- [<section>] ...".
_recordable() {
    [[ "${E_SEC[$1]}" == *"]"* ]] || return 0
    _bad "E$1.${E_BYTES[$1]} stands under '## ${E_SEC[$1]}', and no dropped line can name a section that holds ']'; keep this lesson, or ask the operator to rename the heading in the layer and then start a new draft"
    return 1
}
# _gone_line <place> <words> <why> <tokens> — the line a dropped lesson leaves (D6).
_gone_line() { _retired_line "${E_SEC[$1]}" "$2" "$POTHOLES_DROPPED_SEP" "$3" "$4"; }
# _dropped_rule <n> <value> — one `dropped:` line: its words and its citations are those of
# one listed entry. It splits at its first and its last ` | `, since a lesson may hold one.
_dropped_rule() {
    local form="'dropped:' must read <citations> | <the lesson's own words> | <why>: $2"
    local toks words why ord t piece rest
    words="${2#* | }" toks="${2%% | *}"
    [ "$words" != "$2" ] && [ "$words" != "${words% | *}" ] || { _bad "$form"; return 0; }
    why="${words##* | }" words="${words% | *}"
    potholes_cite_split "($toks)." && [ -z "$CITE_BODY" ] && [[ "$words" == *[![:space:]]* ]] && [ -n "$why" ] || { _bad "$form"; return 0; }
    toks="$CITE_TOKS"
    _old_only "$toks" dropped || return 0
    _reason_rules "the why of a 'dropped:' line" "$why"
    for ord in ${P_ORD[$1]}; do
        _cite "${E_TEXT[ord]}"
        while IFS= read -r t; do potholes_tokens_has "$TOKS" "$t" || continue 2; done <<< "$toks"
        rest="$words … "
        while [ -n "$rest" ]; do
            piece="${rest%% … *}" rest="${rest#* … }"
            [ -n "$piece" ] && [[ "$BODY" == *"$piece"* ]] || continue 2
        done
        _recordable "$ord" || return 0
        P_GONE[$1]+="$(_gone_line "$ord" "$words" "$why" "$toks")"$'\n'
        NEW_TOKS+="$toks"$'\n'
        return 0
    done
    _bad "no one listed entry holds both the words and the citations of this 'dropped:' line: $2"
}
# _new_rules <n> — SETTER: P_NEW[<n>].
_new_rules() {
    local new="${P_VALUE[$1.new]}"
    _bullet_shape "$new" || { BAD=1; return 0; }
    _cite "$new" || { _bad "'new:' does not end in a citation '(<tok>[; <tok>]*).': $new"; return 0; }
    P_NEW[$1]="$new"; NEW_TOKS+="$TOKS"$'\n'
    [ "$layer" != workflow ] || _name_rails "$BODY" || BAD=1
    _old_only "$TOKS" new || return 0
    _len "$new"
    [ "$((LEN + 1))" -lt "$OLD_BYTES" ] || _bad "the new line has $((LEN + 1)) bytes and what it replaces has $OLD_BYTES; it must be smaller"
}
# _judge_proposals — SETTER: P_ORD, P_NEW and P_GONE. Names every fault, then exits 1 on any.
_judge_proposals() {
    local i was l t BAD=0 MODE OLD_TOKS OLD_BYTES NEW_TOKS
    local -a USED=()
    P_ORD=() P_NEW=() P_GONE=()
    for ((i = 1; i <= P_N; i++)); do
        MODE="proposal $i" NEW_TOKS="" P_GONE[i]="" P_NEW[i]="" was="$BAD"
        BAD=0
        case "${P_KIND[i]}" in
            merge)   _takes "$i" entry 2+; _takes "$i" new 1 ;;
            shorten) _takes "$i" entry 1;  _takes "$i" new 1 ;;
            drop)    _takes "$i" entry 1;  _takes "$i" new 0; _takes "$i" dropped 0 ;;
        esac
        _takes "$i" reason 1
        [ "$BAD" -ne 0 ] || _entry_rules "$i"
        if [ "$BAD" -eq 0 ] && [ "${P_KIND[i]}" = drop ]; then
            l="${P_VALUE[$i.reason]}"
            _reason_rules "the reason of a drop" "$l"
            t="${P_ORD[i]% }"
            _cite "${E_TEXT[t]}"
            ! _recordable "$t" || P_GONE[i]="$(_gone_line "$t" "$BODY" "$l" "$TOKS")"$'\n'
        elif [ "$BAD" -eq 0 ]; then
            _new_rules "$i"
            while IFS= read -r l; do [ -z "$l" ] || _dropped_rule "$i" "$l"; done <<< "${P_VALUE[$i.dropped]:-}"
            [ "$BAD" -ne 0 ] || while IFS= read -r t; do
                [ -z "$t" ] || potholes_tokens_has "$NEW_TOKS" "$t" || _bad "citation $t is neither in 'new:' nor in a 'dropped:' line"
            done <<< "$OLD_TOKS"
        fi
        BAD=$((BAD | was))
    done
    [ "$BAD" -eq 0 ] || exit 1
}

# --- the result ----------------------------------------------------------------------

# _build_result <layer copy> <out> — the proposals that are not struck, applied to <out>.
# The lines they take out and the lines they put in go to $tmp/listed and $tmp/added. A new
# line goes in last, in the place of its first entry: it may be the text of another one.
_build_result() {
    local i ord l put first
    cat -- "$1" > "$2"
    : > "$tmp/listed"; : > "$tmp/added"
    for i in "${KEPT[@]}"; do
        put="${P_NEW[i]}" first="${P_ORD[i]%% *}"
        for ord in ${P_ORD[i]}; do
            printf '%s\n' "${E_TEXT[ord]}" >> "$tmp/listed"
            [ -n "$put" ] && [ "$ord" = "$first" ] || _delete_line "$2" "${E_TEXT[ord]}"
        done
        if [ -n "$put" ]; then
            _replace_line "$2" "${E_TEXT[first]}" "$put"
            printf '%s\n' "$put" >> "$tmp/added"
        fi
        while IFS= read -r l; do
            [ -n "$l" ] || continue
            _append_in_section "$2" "$POTHOLES_RETIRED_HEADING" "$l"
            printf '%s\n' "$l" >> "$tmp/added"
        done <<< "${P_GONE[i]}"
    done
}
# _without <file> <list> — <file>'s lines that are not in <list>.
_without() {
    local rc=0
    LC_ALL=C grep -vxF -f "$2" -- "$1" || rc=$?
    [ "$rc" -le 1 ]
}
# _rows_without <rows> <list> — the same for potholes_entries rows, by their text.
_rows_without() {
    LC_ALL=C awk 'FNR == NR { skip[$0] = 1; next }
        { t = $0; for (i = 1; i <= 5; i++) sub(/^[^\t]*\t/, "", t); if (!(t in skip)) print }' "$2" "$1"
}
# _result_checks <before> <after> — nothing but the listed lines changed, and the file is one
# the drain and the readers take. Dies with the reason.
_result_checks() {
    local i line report
    _without "$1" "$tmp/listed" > "$tmp/rest1" && _without "$2" "$tmp/added" > "$tmp/rest2" || die "cannot compare the result with the layer"
    if ! grep -qxF -- "$POTHOLES_RETIRED_HEADING" "$1" && grep -qxF -- "$POTHOLES_RETIRED_HEADING" "$2"; then
        printf '\n%s\n' "$POTHOLES_RETIRED_HEADING" >> "$tmp/rest1"        # the heading the build had to add
    fi
    cmp -s "$tmp/rest1" "$tmp/rest2" || die "the result changes a line that no proposal lists"
    _entries "$1" > "$tmp/rows1" && _entries "$2" > "$tmp/rows2" || die "cannot read the entries of the result"
    for i in "${KEPT[@]}"; do [ -z "${P_NEW[i]}" ] || printf '%s\n' "${P_NEW[i]}"; done > "$tmp/new"
    line="$(LC_ALL=C awk 'FILENAME == ARGV[1] { new[++k] = $0; next }
        { t = $0; for (i = 1; i <= 5; i++) sub(/^[^\t]*\t/, "", t); n[t]++; class[t] = $1 }
        END { for (i = 1; i <= k; i++) if (n[new[i]] != 1 || class[new[i]] != "read") { print new[i]; exit } }' "$tmp/new" "$tmp/rows2")"
    [ -z "$line" ] || die "the new line would not stand in the layer as one entry of its own: $line"
    _rows_without "$tmp/rows1" "$tmp/listed" > "$tmp/rest1"
    _rows_without "$tmp/rows2" "$tmp/added" > "$tmp/rest2"
    if ! cmp -s "$tmp/rest1" "$tmp/rest2"; then
        line="$(LC_ALL=C comm -13 <(LC_ALL=C sort "$tmp/rest1") <(LC_ALL=C sort "$tmp/rest2") | head -n 1 | cut -f6-)"
        die "an entry that no proposal lists would change: $line"
    fi
    report="$(potholes_curation_check "$layer" "$1" "$2" "$(potholes_seed_path)" "the result" 2>&1)" \
        || die "the result fails the curation check:"$'\n'"$report"
}

# --- check ---------------------------------------------------------------------------

# _kinds — "4 (1 merge, 2 shorten, 1 drop)" of the proposals that are not struck.
_kinds() {
    local i
    local -A k=([merge]=0 [shorten]=0 [drop]=0)
    for i in "${KEPT[@]}"; do k[${P_KIND[i]}]=$((k[${P_KIND[i]}] + 1)); done
    printf '(%d merge, %d shorten, %d drop)' "${k[merge]}" "${k[shorten]}" "${k[drop]}"
}
# _render_head / _render_rest — draft.md above and below the apply command's line.
_render_head() {
    cat <<EOF
# Draft curation $1

- Layer: $layer ($LAYER_FILE)
- $SIZE_BEFORE
- $SIZE_AFTER
- $REACHED
- Proposals: $P_N $(_kinds)
- $(_left_out)
- Nothing has changed yet. The command below applies every proposal; add \`--strike 2,5\` to leave out proposals 2 and 5. To decline the draft, delete its folder.
EOF
}
_render_rest() {
    local i ord l before
    printf '\n| # | kind | section | bytes before | bytes after |\n|---|---|---|---|---|\n'
    for ((i = 1; i <= P_N; i++)); do
        before=0 LEN=-1
        for ord in ${P_ORD[i]}; do before=$((before + E_BYTES[ord])); done
        [ -z "${P_NEW[i]}" ] || _len "${P_NEW[i]}"
        ord="${P_ORD[i]%% *}"
        printf '| %d | %s | %s | %d | %d |\n' "$i" "${P_KIND[i]}" "${E_SEC[ord]//|/\\|}" "$before" "$((LEN + 1))"
    done
    for ((i = 1; i <= P_N; i++)); do
        printf '\n## %d %s\n\nReason: %s\n\nBefore:\n\n' "$i" "${P_KIND[i]}" "${P_VALUE[$i.reason]}"
        for ord in ${P_ORD[i]}; do printf '> [E%d.%d, %s] %s\n>\n' "$ord" "${E_BYTES[ord]}" "${E_SEC[ord]}" "${E_TEXT[ord]}"; done
        [ -z "${P_NEW[i]}" ] || printf '\nAfter:\n\n> %s\n' "${P_NEW[i]}"
        [ -z "${P_GONE[i]}" ] || printf '\nDropped, kept on record under "%s":\n\n' "${POTHOLES_RETIRED_HEADING#\#\# }"
        while IFS= read -r l; do [ -z "$l" ] || printf '> %s\n>\n' "$l"; done <<< "${P_GONE[i]}"
    done
}
# _seal — one sha256 over everything an approval stands for; draft.md without the apply
# command's line comes on stdin.
_seal() {
    local f
    { for f in "$DIR/meta" "$DIR/base.md" "$DIR/proposals.md"; do sha256sum < "$f" || return 1; done; sha256sum; } | sha256sum | cut -d' ' -f1
}
# _apply_line <draft-id> <digest>
_apply_line() { printf -- '- Apply: `/devagent:curate-apply %s %s %s`\n' "$project" "$1" "$2"; }
cmd_check() {
    local id="${1:-}" seal
    [ -n "$id" ] || usage
    _strike_arg "${@:2}"
    _open_draft "$id"
    _layer_file
    [ -n "$STRIKE" ] || rm -f "$DIR/draft.md" "$DIR/checked"     # an older draft must not outlive a refusal
    _read_proposals
    _strikes "$STRIKE"
    _load "$DIR/base.md"
    _judge_proposals
    tmp="$(mktemp -d)"; trap 'rm -rf "$tmp"' EXIT
    _build_result "$DIR/base.md" "$tmp/result.md"
    _result_checks "$DIR/base.md" "$tmp/result.md"

    _size "$DIR/base.md"
    potholes_ceiling_judge "$SIZE_T" "$MAX_T" "$SIZE_B" "$MAX_B"; SIZE_BEFORE="Size before: $POTHOLES_SIZE_TEXT"
    _size "$tmp/result.md"
    potholes_ceiling_judge "$SIZE_T" "$MAX_T" "$SIZE_B" "$MAX_B"; SIZE_AFTER="Size after: $POTHOLES_SIZE_TEXT"
    if [ -n "$STRIKE" ]; then
        printf 'Left after the strikes: %s %s\n%s\n%s\n' "$(_n "${#KEPT[@]}" proposal proposals)" "$(_kinds)" "$SIZE_BEFORE" "$SIZE_AFTER"
        return 0
    fi
    REACHED="Target reached: yes"
    if [ -n "$POTHOLES_SIZE_OVER" ]; then
        [ -n "$STOPPED" ] || die "the result is short of the target ($POTHOLES_SIZE_TEXT): propose more, or say why you stopped in a 'stopped: <why>' line before the first proposal"
        REACHED="Target reached: NO — $STOPPED"
    fi
    _render_head "$id" > "$tmp/head"; _render_rest > "$tmp/rest"
    seal="$(cat "$tmp/head" "$tmp/rest" | _seal)"
    { cat "$tmp/head"; _apply_line "$id" "${seal:0:12}"; cat "$tmp/rest"; } > "$DIR/draft.md"
    printf '%s\n' "$seal" > "$DIR/checked"
    printf 'draft: %s\n%s\n%s\n%s\nThe operator alone approves it, with: %s\n' "$DIR/draft.md" "$SIZE_BEFORE" "$SIZE_AFTER" "$REACHED" \
        "/devagent:curate-apply $project $id ${seal:0:12}"
}

# --- apply ---------------------------------------------------------------------------

# _still_there — each listed entry stands in the layer once, read by the readers, with the
# bytes the draft saw. Names every one that does not, then exits 1.
_still_there() {
    local rows class bytes text i ord bad=0
    local -A seen=()                                     # a line that stands there twice is last seen as a copy
    rows="$(_entries "$tmp/live.md")" || die "cannot read the entries of $LAYER_FILE"
    while IFS=$'\t' read -r class _ _ _ bytes text; do
        [ -z "$class" ] || seen[$text]="$class $bytes"
    done <<< "$rows"
    for i in "${KEPT[@]}"; do
        for ord in ${P_ORD[i]}; do
            text="${E_TEXT[ord]}"
            [ "${seen[$text]:-}" != "read ${E_BYTES[ord]}" ] || continue
            warn "proposal $i: E$ord.${E_BYTES[ord]} has changed in the layer since the draft, or is gone; strike proposal $i, or start a new draft"
            bad=1
        done
    done
    [ "$bad" -eq 0 ] || exit 1
}
# _no_staged_ops — no project that shares this file has a staged operation on a listed entry:
# applied first, the curation would leave that operation stale. What cannot be read stops the
# apply too, unlike in _dse_kind_ok: it could hide one. Staging takes no lock, so an
# operation staged after this scan goes stale, loudly, at its own drain.
_no_staged_ops() {
    local names pr dd paths ly f dir old i ord bad=0
    local -A where=()
    for i in "${KEPT[@]}"; do
        for ord in ${P_ORD[i]}; do where[${E_TEXT[ord]}]="E$ord.${E_BYTES[ord]} $i"; done
    done
    names="$(config_list_projects)" || die "cannot list the projects of config.toml; repair it"
    while IFS= read -r pr; do
        pr="${pr%$'\r'}"; [ -n "$pr" ] || continue
        dd="$(project_devdoc_dir "$pr")" || die "cannot look up the devDoc of project $pr; repair [project.$pr] devdoc_dir in config.toml"
        if [ -d "$dd" ]; then
            paths="$(potholes_workflow_path "$pr" && potholes_project_path "$pr")" \
                || die "cannot look up the pothole layers of project $pr; repair potholes and potholes_workflow under [project.$pr.paths] or [paths] in config.toml"
        else                                                 # a project of another machine
            paths="$(potholes_workflow_path "$pr" 2>/dev/null && potholes_project_path "$pr" 2>/dev/null)" \
                || { warn "project $pr is not on this machine, and its pothole layers cannot be looked up: an operation staged there was not looked for"; continue; }
        fi
        for ly in workflow project; do
            if [ "$ly" = workflow ]; then f="${paths%%$'\n'*}"; else f="${paths#*$'\n'}"; fi
            [ -n "$f" ] && [ "$f" -ef "$LAYER_FILE" ] || continue
            [ -d "$dd" ] || { warn "project $pr shares this layer, and its devDoc $dd is not on this machine: an operation staged there was not looked for"; continue; }
            [ -r "$dd" ] && [ -x "$dd" ] || die "cannot look for a staged operation of $pr in $dd; make that folder readable"
            for dir in "$dd"/*/; do
                dir="${dir%/}" f="${dir%/}/potholes-promotion.md"
                [ -d "$dir" ] || continue                    # no folder at all: the pattern itself
                [ -x "$dir" ] || die "cannot look for a staged operation of $pr in $dir; make that folder readable"
                [ -e "$f" ] || continue
                old="$(potholes_stage_targets "$f" "$ly")" \
                    || die "cannot read the staged operations of $pr ${dir##*/} in $f; repair or remove that file"
                while IFS= read -r old; do
                    [ -n "$old" ] && [ -n "${where[$old]:-}" ] || continue
                    i="${where[$old]#* }" bad=1
                    warn "$pr ${dir##*/} has a staged operation on ${where[$old]% *} (proposal $i): close that issue or drop the operation first, or strike proposal $i"
                    ! quarantine_marked "$dir" \
                        || warn "That issue is quarantined: a trusted approver releases it, or you remove the operation from $f by hand"
                done <<< "$old"
            done
        done
    done <<< "$names"
    [ "$bad" -eq 0 ] || exit 1
}
# _commit_layer <draft-id> — SETTER: SHA. Writes $tmp/result.md over the layer and commits it,
# unless the layer is no longer the $tmp/live.md that was judged. HUP, INT, TERM and PIPE are
# ignored over both, so this script outlives git and decides by what HEAD then holds: the new
# text is a commit that stands; anything else puts the old text back, because a dirty layer
# makes the next drain defer. Only a KILL here leaves one. The caller restores the signals.
_commit_layer() {
    local want
    want="$("$DEVAGENT_GIT" -C "$LAYER_REPO" hash-object --path="$LAYER_REL" -- "$tmp/result.md")" || die "git hash-object failed"
    trap '' HUP INT TERM PIPE
    if ! cmp -s -- "$tmp/live.md" "$LAYER_FILE"; then
        warn "$LAYER_WHO: $LAYER_FILE was changed while this ran — $LAYER_KEPT; re-run $LAYER_RERUN once that edit is committed"
        exit 3
    fi
    cat -- "$tmp/result.md" > "$LAYER_FILE" || _undo "$LAYER_FILE could not be written"
    if ! devdoc_commit_paths "$LAYER_REPO" --no-add -s -q -m "chore: curate the $layer pothole layer" \
        -m "draft: $1; $(_kinds); struck: ${STRIKE:-none}" -- "$LAYER_REL"; then
        if [ "$("$DEVAGENT_GIT" -C "$LAYER_REPO" rev-parse -q --verify "HEAD:$LAYER_REL" 2>/dev/null)" = "$want" ]; then
            devdoc_git_index -C "$LAYER_REPO" reset -q -- "$LAYER_REL" || true    # git was cut off before it wrote its index
        else
            _undo "the layer was not committed ($DEVDOC_COMMIT_WHY)"
        fi
    fi
    SHA="$("$DEVAGENT_GIT" -C "$LAYER_REPO" log -1 --format=%H -- "$LAYER_REL")" || SHA=unknown
}
# _undo <what failed> — puts the old text back, unless it still stands there (a file that
# could not be opened was never touched), and dies.
_undo() {
    cmp -s -- "$tmp/live.md" "$LAYER_FILE" || cat -- "$tmp/live.md" > "$LAYER_FILE" \
        || die "$1 and could not be restored; restore it with git checkout"
    die "$1 and is restored; the draft can still be applied"
}
cmd_apply() {
    local id="${1:-}" digest="${2:-}" seal size
    [ -n "$id" ] && [ -n "$digest" ] || usage
    _strike_arg "${@:3}"
    ! devagent_unattended || die "only the operator approves a curation, and this session is unattended"
    _open_draft "$id"
    [ -f "$DIR/checked" ] && [ -f "$DIR/draft.md" ] || die "$id has not been checked; run check first"
    seal="$(cat -- "$DIR/checked")"
    [ "$digest" = "${seal:0:12}" ] || die "$digest is not the digest of this draft; read $DIR/draft.md again, it shows the command to give"
    [ "$(grep -vxF -- "$(_apply_line "$id" "$digest")" "$DIR/draft.md" | _seal)" = "$seal" ] \
        || die "$id has changed since it was checked; run check again and read the new draft.md"
    _layer_file
    _read_proposals
    _strikes "$STRIKE"

    LAYER_WHO="curate-potholes" LAYER_KEPT="the draft stays as it is" LAYER_RERUN="/devagent:curate-apply"
    layer_write_open - "/devagent:curate-apply $project $id $digest${STRIKE:+ --strike $STRIKE}"
    _unapplied "$id"                                     # by another run, while this one waited for the lock
    tmp="$(mktemp -d)"
    cat -- "$LAYER_FILE" > "$tmp/live.md"               # before the rail, which finds it clean
    layer_rail "$layer" "$LAYER_FILE"
    _load "$DIR/base.md"
    _judge_proposals
    _still_there
    _no_staged_ops
    _build_result "$tmp/live.md" "$tmp/result.md"
    _result_checks "$tmp/live.md" "$tmp/result.md"
    permission_gate "$project" commit_devdoc "curate-potholes plan: commit $LAYER_REL in $LAYER_REPO for draft $id"
    _commit_layer "$id"
    # The commit stands. Exit 1 says that the layer is unchanged, so nothing below may fail.
    if ! printf 'commit: %s\nstruck: %s\n' "$SHA" "${STRIKE:-none}" > "$DIR/applied" || ! rm -f "$DIR/base.md" "$DIR"/entries-*.md; then
        warn "the layer is committed as $SHA, but the record in $DIR could not be finished; delete that folder" || true
    fi
    trap - HUP INT TERM PIPE
    devdoc_commit_dir "$devdoc_dir" "$DIR" - "chore: record pothole curation $id" || true
    size="$(_size "$LAYER_FILE" && potholes_ceiling_judge "$SIZE_T" "$MAX_T" "$SIZE_B" "$MAX_B" && printf '%s' "$POTHOLES_SIZE_TEXT")" \
        || size="not measured"
    printf '%s %s applied to %s\ncommit: %s (not pushed; the sync of the next close pushes it)\nsize: %s\n' \
        "$(_n "${#KEPT[@]}" proposal proposals)" "$(_kinds)" "$LAYER_FILE" "$SHA" "$size" || true
}

"cmd_$verb" "$@"
