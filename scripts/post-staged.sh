#!/usr/bin/env bash
# scripts/post-staged.sh — #1374: was a post ever staged from these two files?
#
#   post-staged.sh <project> <issue> --base <base> --file <text>
#
# A step that is entered again asks this before it sends a saved edit of an
# issue's body (skills/next/references/tracker-posts.md). It compares the hashes of
# both files with `Base-sha256` and `Sha256` of every edit-body sidecar of the
# issue: a text alone would also match beside a newer base. One line on stdout:
#
#   staged <NN> <state>   the newest post staged from both files that is not
#                         superseded
#   superseded <NN>       only superseded posts match; the newest
#   none                  no post matches
#
# With `superseded`, and with `none` when the issue's newest edit is superseded,
# stderr names the record of the operator's answer: a rebuild that was cut short
# would otherwise go on without it, and could send the text the operator declined.
#
# Read-only: no lock, no trust or quarantine call, and the project and the issue
# come from argv alone, never from the active issue. Spec §9.1 ("post.sh").
#
# Exits: 0 with the line; 1 it cannot tell (a file cannot be hashed, or a sidecar
# cannot be read or has no usable hash or State): the cause on stderr, nothing on
# stdout, and never `none`; 2 a wrong call, with the usage line on stderr.

set -euo pipefail

PLUGIN_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=/dev/null
source "$PLUGIN_ROOT/scripts/lib/paths.sh"
# shellcheck source=/dev/null
source "$PLUGIN_ROOT/scripts/lib/io.sh"
# shellcheck source=/dev/null
source "$PLUGIN_ROOT/scripts/lib/config.sh"
# shellcheck source=/dev/null
source "$PLUGIN_ROOT/scripts/lib/checklist.sh"
# shellcheck source=/dev/null
source "$PLUGIN_ROOT/scripts/lib/question-actions.sh"

_usage() {
  echo 'post-staged.sh: usage: post-staged.sh <project> <issue> --base <base> --file <text>' >&2
  exit 2
}

base="" file=""
_pos=()
while (( $# )); do
  case "$1" in
    --base) { (( $# >= 2 )) && [[ -n "$2" && -z "$base" ]]; } || _usage; base="$2"; shift ;;
    --file) { (( $# >= 2 )) && [[ -n "$2" && -z "$file" ]]; } || _usage; file="$2"; shift ;;
    -*) _usage ;;
    *) _pos+=("$1") ;;
  esac
  shift
done
[[ -n "$base" && -n "$file" ]] || _usage
(( ${#_pos[@]} == 2 )) || _usage
project="${_pos[0]}" issue="${_pos[1]}"
[[ "$issue" =~ ^[A-Za-z0-9][A-Za-z0-9._-]{0,63}$ ]] || _usage
config_is_project "$project" || _usage
# Not issue_dir_for: see answer-for-step.sh's _read_issue.
devdoc="$(project_devdoc_dir "$project")" || exit 1
issue_dir="${devdoc%/}/$issue"
[[ -d "$issue_dir" ]] || _usage

hex='^[0-9a-f]{64}$'
# _hash <file>: the hash the sidecars hold.
_hash() { bash "$PLUGIN_ROOT/scripts/lib/post-gate.sh" hash "$1"; }
base_sha="$(_hash "$base")" || die "cannot tell: cannot hash $base"
sha="$(_hash "$file")" || die "cannot tell: cannot hash $file"

posts_dir="$issue_dir/posts"
live="" live_state="" gone="" last="" last_state=""
if [[ -e "$posts_dir" || -L "$posts_dir" ]]; then
  # A glob over a directory that cannot be listed matches nothing.
  [[ -d "$posts_dir" && -r "$posts_dir" && -x "$posts_dir" ]] || die "cannot tell: cannot list $posts_dir"
  for f in "$posts_dir"/*-edit-body.state; do
    [[ -e "$f" || -L "$f" ]] || continue
    n="${f##*/}"; n="${n%%-*}"
    [[ "$n" =~ ^[0-9]{2,4}$ ]] || continue
    [[ -f "$f" && -r "$f" ]] || die "cannot tell: cannot read $f"
    st="$(stuck_header_value "$f" State)" || die "cannot tell: cannot read $f"
    s="$(stuck_header_value "$f" Sha256)" || die "cannot tell: cannot read $f"
    b="$(stuck_header_value "$f" Base-sha256)" || die "cannot tell: cannot read $f"
    [[ "$st" =~ ^[a-z][a-z-]*$ ]] || die "cannot tell: $f has no usable State"
    [[ "$s" =~ $hex ]] || die "cannot tell: $f has no usable Sha256"
    [[ "$b" =~ $hex ]] || die "cannot tell: $f has no usable Base-sha256"
    # By number: the glob lists 100 before 99.
    (( 10#$n <= 10#${last:-0} )) || last="$n" last_state="$st"
    [[ "$s" == "$sha" && "$b" == "$base_sha" ]] || continue
    if [[ "$st" == superseded ]]; then
      (( 10#$n <= 10#${gone:-0} )) || gone="$n"
    elif (( 10#$n > 10#${live:-0} )); then
      live="$n" live_state="$st"
    fi
  done
fi

# _declined <NN>: name on stderr the answer that asked for another text than edit
# <NN>'s, in the words of post.sh's.
_declined() {
  local f="$posts_dir/$1-edit-body.state" qq step
  qq="$(stuck_header_value "$f" Question)" || die "cannot tell: cannot read $f"
  step="$(stuck_header_value "$f" Step)" || die "cannot tell: cannot read $f"
  echo "post-staged.sh: the operator wants another text than edit $1's${qq:+; the answer is in $issue_dir/questions/$qq-$step.md; read it}" >&2
}

if [[ -n "$live" ]]; then echo "staged $live $live_state"
elif [[ -n "$gone" ]]; then _declined "$gone"; echo "superseded $gone"
else
  [[ "$last_state" != superseded ]] || _declined "$last"
  echo none
fi
