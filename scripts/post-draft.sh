#!/usr/bin/env bash
# scripts/post-draft.sh — #1374: the draft files of a tracker post, written by a
# script so that a step needs no shell form of its own, which no command's grant
# covers and an unattended session is refused.
#
#   post-draft.sh <project> <issue> --edit <name> --target <repo>#<n>
#   post-draft.sh <project> <issue> --record <name>
#
# The files are in the issue's analysis/ (skills/next/references/tracker-posts.md):
# <name>.md the text, <name>-review.md the review record and, for an edit,
# <name>.base.md the base.
#
# --edit readies the edit `edit-<step>-<n>[-<k>]` of a GitHub issue's body. It
# compares the hashes of the base and the text with every edit-body sidecar of the
# target, and prints one of:
#
#   staged <NN> <state>   the newest post staged from both files that is not
#                         superseded; the files are left as they are
#   fresh                 there is none: the record and the text are removed, the
#                         issue's body is saved as the base, and the text is a copy
#                         of it, to be edited
#   answer <path>         after `fresh`, when the target's newest edit is
#                         superseded: the record of the operator's answer, who
#                         wants another text. It is read from the posts, never from
#                         the drafts, so a rebuild cut short at any point has it.
#
# --record starts the review record of <name>.md: the hash line the gate reads
# and, for an edit, a `Base-read:` line, which keeps a rebuilt edit with the same
# bytes apart from the one that was closed.
#
# Exits: 0 done; 1 it could not (the cause on stderr), and no draft was touched
# unless a write failed; 2 a wrong call, with the usage line on stderr; a trust or
# quarantine code. A failed read of the issue's body exits its own code. Spec §9.1
# ("post.sh").

set -euo pipefail

PLUGIN_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=/dev/null
source "$PLUGIN_ROOT/scripts/lib/paths.sh"
# shellcheck source=/dev/null
source "$PLUGIN_ROOT/scripts/lib/io.sh"
# shellcheck source=/dev/null
source "$PLUGIN_ROOT/scripts/lib/config.sh"
# shellcheck source=/dev/null
source "$PLUGIN_ROOT/scripts/lib/state.sh"
# shellcheck source=/dev/null
source "$PLUGIN_ROOT/scripts/lib/checklist.sh"
# shellcheck source=/dev/null
source "$PLUGIN_ROOT/scripts/lib/trust.sh"
# shellcheck source=/dev/null
source "$PLUGIN_ROOT/scripts/lib/quarantine.sh"

_usage() {
  echo 'post-draft.sh: usage: post-draft.sh <project> <issue> (--edit <name> --target <repo>#<n> | --record <name>)' >&2
  exit 2
}

edit="" record="" target=""
_pos=()
while (( $# )); do
  case "$1" in
    --edit|--record|--target)
      (( $# >= 2 )) && [[ -n "$2" ]] || _usage
      case "$1" in
        --edit) [[ -z "$edit" ]] || _usage; edit="$2" ;;
        --record) [[ -z "$record" ]] || _usage; record="$2" ;;
        --target) [[ -z "$target" ]] || _usage; target="$2" ;;
      esac
      shift 2 ;;
    -*) _usage ;;
    *) _pos+=("$1"); shift ;;
  esac
done
(( ${#_pos[@]} == 2 )) || _usage
project="${_pos[0]}" issue="${_pos[1]}"
# The name is a file's, so its shape is checked whole; an edit's number is its
# target's.
LC_ALL=C
target_re='^([!-"$-~]+)#([1-9][0-9]{0,9})$'
if [[ -n "$edit" ]]; then
  [[ -z "$record" && "$target" =~ $target_re ]] || _usage
  repo="${BASH_REMATCH[1]}" num="${BASH_REMATCH[2]}"
  [[ "$edit" =~ ^edit-[a-z][a-z-]*-${num}(-[1-9][0-9]?)?$ ]] || _usage
else
  [[ -z "$target" && "$record" =~ ^(post|edit)-[a-z][a-z-]*-[1-9][0-9]{0,9}(-[1-9][0-9]?)?$ ]] || _usage
fi
if ! [[ "$issue" =~ ^[A-Za-z0-9][A-Za-z0-9._-]{0,63}$ ]] || ! _state_issue_id_ok "$issue"; then _usage; fi
config_is_project "$project" || _usage

trust_entry_check "post-draft" "$project"
quarantine_guard "post-draft" "$project" "$issue"

issue_dir="$(issue_dir_for "$project" "$issue")" || exit 1
[[ -d "$issue_dir" ]] || die "no such issue directory: $issue_dir"
name="${edit:-$record}"
base="$issue_dir/analysis/$name.base.md"
text="$issue_dir/analysis/$name.md"
review="$issue_dir/analysis/$name-review.md"

# _hash <file>: the hash the gate and the sidecars use.
_hash() { bash "$PLUGIN_ROOT/scripts/lib/post-gate.sh" hash "$1"; }

if [[ -n "$record" ]]; then
  [[ -f "$text" && -r "$text" ]] || die "cannot read $text"
  sha="$(_hash "$text")" || die "cannot hash $text"
  lines="Reviewed-sha256: $sha"
  [[ "$name" != edit-* ]] || lines+=$'\n'"Base-read: $(date -u +%Y-%m-%dT%H:%M:%SZ)"
  printf '%s\n' "$lines" > "$review" || die "cannot write $review"
  exit 0
fi

backend="$(config_get_project_field "$project" issue_source.backend 2>/dev/null)" || backend=""
[[ "$backend" == github ]] || die "only a GitHub issue's body can be edited; $project's tracker is '$backend'"

# Without both files there is nothing to match; the posts are still read, for the
# operator's answer.
base_sha="" sha=""
if [[ -e "$base" && -e "$text" ]]; then
  base_sha="$(_hash "$base")" || die "cannot tell: cannot hash $base"
  sha="$(_hash "$text")" || die "cannot tell: cannot hash $text"
fi

# _field <variable> <key> <ERE>: set <variable> to a header value of sidecar $f,
# which must match.
_field() {
  local v
  v="$(stuck_header_value "$f" "$2")" || die "cannot tell: cannot read $f"
  [[ "$v" =~ $3 ]] || die "cannot tell: $f has no usable $2"
  printf -v "$1" '%s' "$v"
}

posts_dir="$issue_dir/posts" hex='^[0-9a-f]{64}$'
live="" answer="" st="" s="" b="" qq="" step=""
if [[ -e "$posts_dir" || -L "$posts_dir" ]]; then
  # A glob over a directory that cannot be listed matches nothing.
  [[ -d "$posts_dir" && -r "$posts_dir" && -x "$posts_dir" ]] || die "cannot tell: cannot list $posts_dir"
  # By number, so the last match is the newest: one glob would list 100 before 99.
  for f in "$posts_dir"/[0-9][0-9]-edit-body.state "$posts_dir"/[0-9][0-9][0-9]-edit-body.state \
           "$posts_dir"/[0-9][0-9][0-9][0-9]-edit-body.state; do
    [[ -e "$f" || -L "$f" ]] || continue
    [[ -f "$f" && -r "$f" ]] || die "cannot tell: cannot read $f"
    # As in post.sh: one another session is still writing has no State yet, and
    # nothing was sent from it.
    st="$(stuck_header_value "$f" State)" || die "cannot tell: cannot read $f"
    [[ -n "$st" ]] || continue
    _field st State '^[a-z][a-z-]*$'
    [[ "$(stuck_header_value "$f" Target)" == "$target" ]] || continue
    _field s Sha256 "$hex"
    _field b Base-sha256 "$hex"
    answer=""
    if [[ "$st" == superseded ]]; then
      _field qq Question '^[0-9]{2,4}$'
      _field step Step '^[a-z][a-z0-9-]*$'
      answer="$issue_dir/questions/$qq-$step.md"
    elif [[ "$s" == "$sha" && "$b" == "$base_sha" ]]; then
      live="${f##*/}"; live="${live%%-*} $st"
    fi
  done
fi

if [[ -n "$live" ]]; then
  echo "staged $live"
  exit 0
fi

# The body is read whole before a draft is touched. The text goes before the new
# base comes, so that an old text never stands beside a newer base.
mkdir -p "$issue_dir/analysis" || die "cannot make $issue_dir/analysis"
new="$base.new"
rc=0
bash "$PLUGIN_ROOT/scripts/issue/github.sh" issue-body "$repo" "$num" > "$new" || rc=$?
if (( rc )); then rm -f -- "$new"; exit "$rc"; fi
rm -f -- "$review" "$text" || die "cannot remove $review and $text"
mv -f -- "$new" "$base" || die "cannot write $base"
cp -- "$base" "$text" || die "cannot write $text"
echo fresh
[[ -z "$answer" ]] || echo "answer $answer"
