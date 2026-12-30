#!/usr/bin/env bash
# scripts/capture/deps.sh — check a capture's Dependencies block before it is
# reviewed and filed (#1105).
#
#   deps.sh check --slug <slug>
#
# It asks what file.sh asks, of <devdoc>/Captures/<slug>/draft.md, for the default
# filing target of the project that owns DEVAGENT_DEVDOC_DIR (a github tracker of
# unknown name when no single project does). Read only: it writes nothing and
# calls no tracker.
#
# Exits: 0 good, one row per entry on stdout (scripts/lib/deps-block.py) ·
# 2 usage, or no draft · 3 refused, the reason on stderr · 4 no block ·
# 1 the check could not run.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=scripts/capture/lib/paths.sh
source "${SCRIPT_DIR}/lib/paths.sh"
# shellcheck source=scripts/capture/lib/deps.sh
source "${SCRIPT_DIR}/lib/deps.sh"
# shellcheck source=scripts/lib/trust.sh
source "${SCRIPT_DIR}/../lib/trust.sh"
# shellcheck source=scripts/lib/issue-source.sh
source "${SCRIPT_DIR}/../lib/issue-source.sh"

usage() {
  echo 'usage: deps.sh check --slug <slug>' >&2
  exit 2
}

[[ $# -eq 3 && "$1" == check && "$2" == --slug ]] || usage
slug="$3"
dir="$(devagent_capture_dir "${slug}")" || usage
draft="${dir}/draft.md"
[[ -f "${draft}" ]] || { echo "deps.sh: no draft.md in the capture" >&2; exit 2; }

backend=github
repo=""
cfg="$(config_path)"
if [[ -e "${cfg}" ]]; then
  _config_toml validate "${cfg}" >/dev/null 2>&1 || { echo 'deps.sh: cannot read config.toml; run /devagent:doctor' >&2; exit 1; }
  config_prime_all   # one read for the lookups below
fi
project="$(trust_project_for_devdoc "${DEVAGENT_DEVDOC_DIR}")"
if [[ -n "${project}" ]]; then
  issue_source_default "${project}" || { echo "deps.sh: ${ISRC_ERR}" >&2; exit 1; }
  section="$(issue_source_section "${ISRC_DEFAULT}")"
  backend="$(config_get_project_field "${project}" "${section}.backend" 2>/dev/null || true)"
  repo="$(config_get_project_field "${project}" "${section}.repo" 2>/dev/null || true)"
  backend="${backend//$'\r'/}"
  backend="${backend:-github}"
  repo="${repo//$'\r'/}"
fi

rc=0
deps_check deps.sh "${draft}" "${slug}" "${backend}" "${repo}" || rc=$?
case "${rc}" in
  0) printf '%s\n' "${DEPS_ROWS}" ;;
  4) echo 'deps.sh: draft.md has no ## Dependencies block' >&2 ;;
  *) printf '%s\n' "${DEPS_ERR}" >&2 ;;
esac
exit "${rc}"
