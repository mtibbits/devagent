#!/usr/bin/env bash
# scripts/capture/lib/deps.sh — the Dependencies block of a capture's draft, as the
# filing sees it (#1105). Used by file.sh and deps.sh.
# Sourced; defines functions only.
# shellcheck shell=bash

# _deps_reader <verb> <draft> <slug> <backend> <repo> [flag]...: run deps-block.py on
# the draft. One home for the target's flags: `check` says which entries get a link and
# `render` which leave the text, so both must see the same target.
_deps_reader() {
  local verb="$1" draft="$2" backend="$4"
  local -a target=(--backend "${backend,,}" --slug "$3")
  [[ -z "$5" ]] || target+=(--repo "$5")
  shift 5
  python3 "${BASH_SOURCE[0]%/*}/../../lib/deps-block.py" "${verb}" "${draft}" "${target[@]}" "$@"
}

# deps_check <caller> <draft> <slug> <backend> <repo>: run scripts/lib/deps-block.py
# on the draft. SETTER-GLOBALS: DEPS_ROWS, the reader's rows (only with 0);
# DEPS_ERR, the line to print (only with 3 and 1). Returns
#   0  the block can be filed      4  the draft has no block
#   3  the block is refused        1  the reader did not run; DEPS_ERR names its exit
# A capture: entry is refused here: nothing resolves one yet (#1391). What the
# reader wrote to stderr is shown for a refusal only, so a traceback, which may
# quote the draft, never reaches the terminal.
# shellcheck disable=SC2034  # the globals are the callers'
deps_check() {
  local caller="$1" draft="$2" slug="$3" backend="$4" repo="$5" err rc=0 form line _
  DEPS_ROWS="" DEPS_ERR=""
  err="$(mktemp "${TMPDIR:-/tmp}/devagent-deps.XXXXXX")" || {
    DEPS_ERR="${caller}: cannot check the ## Dependencies block (no temporary file)"
    return 1
  }
  DEPS_ROWS="$(_deps_reader check "${draft}" "${slug}" "${backend}" "${repo}" 2>"${err}")" || rc=$?
  [[ "${rc}" -ne 3 ]] || DEPS_ERR="$(<"${err}")"
  rm -f -- "${err}"
  case "${rc}" in
    0) ;;
    3 | 4) DEPS_ROWS=""; return "${rc}" ;;
    *)
      DEPS_ROWS=""
      DEPS_ERR="${caller}: cannot check the ## Dependencies block (deps-block.py exit ${rc})"
      return 1
      ;;
  esac
  while IFS=$'\t' read -r _ form _ line _; do
    [[ "${form}" != capture ]] || {
      DEPS_ROWS=""
      DEPS_ERR="${caller}: draft.md line ${line}: a capture: reference cannot be filed yet; name the sibling in prose, or its issue once it is filed"
      return 3
    }
  done <<<"${DEPS_ROWS}"
}

# deps_render <draft> <slug> <backend> <repo> <out> [--links]: write the body to file
# (#1390) to <out>. Returns the reader's exit, 0 when <out> is good. SETTER-GLOBAL:
# DEPS_ERR, the refusal (only with 3: the draft changed after deps_check). What
# another exit wrote to stderr may be a traceback, so it is dropped.
# shellcheck disable=SC2034  # the global is the callers'
deps_render() {
  local rc=0
  DEPS_ERR="$(_deps_reader render "$1" "$2" "$3" "$4" "${@:6}" 2>&1 >"$5")" || rc=$?
  if [[ "${rc}" -eq 3 ]]; then DEPS_ERR="${DEPS_ERR#deps-block: }"; else DEPS_ERR=""; fi
  return "${rc}"
}

# deps_link_all <backend-script> <repo> <issue> <slug> <filed.toml> <N>...: write
# one native link per <N>, which blocks <issue> (#1390), save each state in
# <filed.toml> and print one line per link on stderr. SETTER-GLOBAL:
# DEPS_LINKS_OPEN, 1 when the file still holds one of them as pending or failed.
# Always returns 0: the issue exists, whatever became of its links.
# shellcheck disable=SC2034  # the global is the callers'
deps_link_all() {
  local script="$1" repo="$2" issue="$3" slug="$4" filed="$5" n rc state more by_hand
  local retry="/devagent:file --links-only ${slug}"
  shift 5
  DEPS_LINKS_OPEN=0
  for n in "$@"; do
    rc=0
    "${script}" link-blocked-by "${repo}" "${issue}" "${n}" </dev/null >/dev/null || rc=$?
    by_hand="add this line to the issue by hand: Blocked by: #${n}" more="; ${by_hand}"
    case "${rc}" in
      0) state=linked more="" ;;
      2 | 78) state="refused (unsupported)" ;;
      3) state="refused (permission denied)" ;;
      *)
        state="failed (exit ${rc})" DEPS_LINKS_OPEN=1
        more="; retry with ${retry}; if it fails the same way again, the cause will not pass by itself: fix it, or ${by_hand}"
        ;;
    esac
    if ! python3 "${BASH_SOURCE[0]%/*}/../../lib/deps-block.py" links set "${filed}" "${n}" "${state}"; then
      more=", but filed.toml was not updated; check that it can be written, then run ${retry}"
      DEPS_LINKS_OPEN=1
    fi
    echo "file.sh: link #${n}: ${state}${more}" >&2
  done
}
