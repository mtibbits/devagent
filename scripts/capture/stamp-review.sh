#!/usr/bin/env bash
# scripts/capture/stamp-review.sh — tie a capture's redteam.md to the draft that
# was reviewed (#968).
#
#   stamp-review.sh --begin <capture>   before the review reads the draft: save
#                                       the draft's hash in .review-hash, and the
#                                       hash of the redteam.md that is there
#   stamp-review.sh --end <capture>     after redteam.md is written: check that
#                                       it was written again and that the draft
#                                       still has that hash, and write
#                                       it into redteam.md as `Reviewed-sha256:`
#
# <capture> is a slug (then DEVAGENT_DEVDOC_DIR names the devdoc) or the absolute
# path of its draft, .../Captures/<slug>/draft.md (then no environment is needed).
#
# The hash and the check of the record are the leak gate's own functions
# (scripts/lib/post-gate.sh), so a record this script stamps is one the gate can
# read. Each --end uses up the hash its --begin saved.
#
# Exits: 0 done · 2 usage · 3 refused; redteam.md is left as it was.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=scripts/capture/lib/paths.sh
source "${SCRIPT_DIR}/lib/paths.sh"
# shellcheck source=scripts/lib/post-gate.sh
source "${SCRIPT_DIR}/../lib/post-gate.sh"

usage() {
  [[ $# -eq 0 ]] || printf 'stamp-review.sh: %s\n' "$1" >&2
  echo 'usage: stamp-review.sh --begin <capture> | --end <capture>   (<capture>: a slug, or the absolute path of its draft.md)' >&2
  exit 2
}
refuse() {
  printf 'stamp-review.sh: %s\n' "$1" >&2
  exit 3
}

[[ $# -eq 2 && -n "$2" ]] || usage
case "$1" in
  --begin | --end) mode="$1" ;;
  *) usage ;;
esac

_pg_posix_path "$2"
capture="${PG_POSIX}"
if [[ "${capture}" == /* ]]; then
  [[ "${capture}" =~ ^(.*/Captures/+([^/]+))/+draft\.md$ ]] \
    || usage "not the path of a capture's draft (.../Captures/<slug>/draft.md): ${capture}"
  dir="${BASH_REMATCH[1]}"
  devagent_validate_slug "${BASH_REMATCH[2]}" || usage
else
  dir="$(devagent_capture_dir "${capture}")" || usage
fi
text="${dir}/draft.md"
record="${dir}/redteam.md"
saved="${dir}/.review-hash"

# A hash line and nothing else: a sentence of the review that only starts like
# one is never dropped.
hash_line='/^Reviewed-sha256: [0-9a-f]\{64\}'$'\r''\{0,1\}$/d'

hash="$(post_gate_hash --draft "${text}")" || refuse "cannot read the draft: ${text}"

# The hash of redteam.md without its hash lines, or `none`: what --begin found
# there. A record that still has it at --end is an earlier review's.
record_hash=none
if [[ -f "${record}" ]]; then
  record_hash="$(LC_ALL=C sed "${hash_line}" "${record}" | sha256sum)" || refuse "cannot read ${record}"
  record_hash="${record_hash%% *}"
fi

if [[ "${mode}" == --begin ]]; then
  printf '%s\n' "${hash}" "${record_hash}" > "${saved}" || refuse "cannot write ${saved}"
  printf 'stamp-review.sh: review of %s begun\n' "${text}"
  exit 0
fi

[[ -f "${saved}" ]] || refuse "no review was begun for ${text}: run --begin before the review reads the draft, then review it again"
[[ -f "${record}" ]] || refuse "no redteam.md to stamp: ${record}"
{ IFS= read -r saved_draft && IFS= read -r saved_record; } < "${saved}" || refuse "cannot read ${saved}: run the review again"
if [[ "${saved_draft}" != "${hash}" ]]; then
  refuse "the draft changed since --begin, so redteam.md does not review this text: run the review again"
fi
if [[ "${saved_record}" == "${record_hash}" ]]; then
  refuse "redteam.md was not written again since --begin, so it is an earlier review's: write this review to it, then run --end"
fi

if LC_ALL=C sed "${hash_line}" "${record}" | grep '^Reviewed-sha256:' > /dev/null; then
  # shellcheck disable=SC2016  # the backquotes are Markdown, not a command
  refuse 'a line of the review starts `Reviewed-sha256:`, which only the hash line may: reword it in redteam.md, then run --end'
fi

trap pg_cleanup EXIT
pg_tmp "${record}.XXXXXX" || refuse "cannot write beside ${record}"
tmp="${PG_TMP}"
# cp -p first, so that the record keeps its mode.
cp -p -- "${record}" "${tmp}" || refuse "cannot read ${record}"
{
  LC_ALL=C sed "${hash_line}" "${record}"
  printf '\nReviewed-sha256: %s\n' "${hash}"
} > "${tmp}" || refuse "cannot write ${tmp}"
if ! _pg_review_read "${tmp}"; then
  # shellcheck disable=SC2016  # the backquotes are Markdown, not a command
  refuse 'the leak gate cannot read this record: redteam.md needs exactly one `### Blocking (N)` heading, with N a plain number'
fi
mv -f -- "${tmp}" "${record}" || refuse "cannot replace ${record}"
rm -f -- "${saved}"
printf 'stamp-review.sh: stamped %s\n' "${record}"
