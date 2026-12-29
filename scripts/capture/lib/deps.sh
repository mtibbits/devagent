#!/usr/bin/env bash
# scripts/capture/lib/deps.sh — the Dependencies block of a capture's draft, as the
# filing sees it (#1105). Used by file.sh and deps.sh.
# Sourced; defines functions only.
# shellcheck shell=bash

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
  local -a target=(--backend "${backend,,}" --slug "${slug}")
  [[ -z "${repo}" ]] || target+=(--repo "${repo}")
  DEPS_ROWS="" DEPS_ERR=""
  err="$(mktemp "${TMPDIR:-/tmp}/devagent-deps.XXXXXX")" || {
    DEPS_ERR="${caller}: cannot check the ## Dependencies block (no temporary file)"
    return 1
  }
  DEPS_ROWS="$(python3 "${BASH_SOURCE[0]%/*}/../../lib/deps-block.py" check "${draft}" "${target[@]}" 2>"${err}")" || rc=$?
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
