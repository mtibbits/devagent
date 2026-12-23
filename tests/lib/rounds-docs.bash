# tests/lib/rounds-docs.bash — #929, #930: the helpers the rounds-docs tests
# share (tests/improve-rounds-docs.bats, tests/review-rounds-docs.bats). They
# read documents under $R, which the loading file sets to the plugin root.
# shellcheck shell=bash
. "$(dirname "${BASH_SOURCE[0]}")/hermetic-env.bash"   # idempotent (#322, #338)

# _flat [<file>]: the file (or stdin) with runs of white space made one space,
# so a re-wrapped sentence still matches.
_flat() { if [ "$#" -gt 0 ]; then tr -s '[:space:]' ' ' < "$1"; else tr -s '[:space:]' ' '; fi; }

# _in <label> <text> <fixed text>...: each fixed text is in <text>; a miss says
# "<label> lacks: <fixed text>".
_in() {
  local label="$1" text="$2" t
  shift 2
  for t in "$@"; do
    [[ "$text" == *"$t"* ]] || { echo "$label lacks: $t" >&2; return 1; }
  done
}

# _has <file> <fixed text>...: each text is in the flattened file.
_has() { local f="$1"; shift; _in "${f#"$R/"}" "$(_flat "$f")" "$@"; }

# _lacks <file> <fixed text>...
_lacks() {
  local f="$1" t flat
  shift
  flat="$(_flat "$f")"
  for t in "$@"; do
    [[ "$flat" != *"$t"* ]] || { echo "${f#"$R/"} still has: $t" >&2; return 1; }
  done
}

# _section <file> <heading>: the lines of a "## " section, without its heading.
_section() { awk -v h="$2" '$0 == h {on = 1; next} on && /^## / {exit} on {print}' "$1"; }

# _block <file> <marker>: the first indented block after the line holding
# <marker>, up to the next unindented non-blank line, its four-space indent removed.
_block() {
  awk -v m="$2" 'index($0, m) {seen = 1; next}
    seen && !on && /^    / {on = 1}
    on && /^[^ ]/ && NF {exit}
    on {sub(/^    /, ""); print}' "$1"
}

# _validate <file> <step>: question_validate's verdict on <file>, as hold.sh asks it.
_validate() {
  bash -c 'for l in paths io config checklist question-actions; do source "$1/scripts/lib/$l.sh"; done
    question_validate "$2" "$3" issue' _ "$R" "$1" "$2"
}
