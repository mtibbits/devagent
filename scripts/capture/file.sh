#!/usr/bin/env bash
# scripts/capture/file.sh — file a capture draft as a tracker issue.
# Honors the push_mr permission gate (spec §8); with commit_devdoc (#1055) it
# commits the filed capture's folder alone to devDoc, best effort. A capture
# with an operator question that is not done is not filed (#965), and neither is
# one whose Dependencies block cannot be read as it stands (#1105). Same-repo
# "Blocked by:" entries become native links of the new issue (#1390).
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib/paths.sh
source "${SCRIPT_DIR}/lib/paths.sh"
# shellcheck source=lib/draft.sh
source "${SCRIPT_DIR}/lib/draft.sh"
# shellcheck source=/dev/null
source "${SCRIPT_DIR}/../lib/trust.sh"
# shellcheck source=/dev/null
source "${SCRIPT_DIR}/../lib/permission.sh"
# shellcheck source=/dev/null
source "${SCRIPT_DIR}/../lib/flags.sh"
# shellcheck source=lib/tiers.sh
source "${SCRIPT_DIR}/lib/tiers.sh"
# shellcheck source=lib/deps.sh
source "${SCRIPT_DIR}/lib/deps.sh"
# #1055: the best-effort devDoc commit of the filed capture (needs io.sh's warn).
# shellcheck source=/dev/null
source "${SCRIPT_DIR}/../lib/io.sh"
# shellcheck source=scripts/lib/issue-source.sh
source "${SCRIPT_DIR}/../lib/issue-source.sh"
# shellcheck source=/dev/null
source "${SCRIPT_DIR}/../lib/devdoc-repo.sh"
# #965: the operator questions of the capture (question_present, question_list,
# question_report_capture); the library reads a STUCK through checklist.sh.
# shellcheck source=/dev/null
source "${SCRIPT_DIR}/../lib/checklist.sh"
# shellcheck source=/dev/null
source "${SCRIPT_DIR}/../lib/question-actions.sh"

usage() {
  cat <<'USAGE' >&2
Usage: file.sh --slug <slug> --target {origin|fork} [--yes] [--refile]
       file.sh --links-only --slug <slug> [--yes]

Reads <devdoc>/Captures/<slug>/draft.md, calls
$DEVAGENT_ISSUE_BACKEND_DIR/<backend>.sh create <repo> <title> <body-file>,
writes returned issue number + URL to filed.toml. An optional
Captures/<slug>/tiers.toml is validated first (invalid → exit 3); a proposed
tier that departs from the project's is passed to create as --label.

A capture with an operator question that is not done (its question STUCK, an
open or unfinished record under questions/, or a STUCK or questions entry that
cannot be read) is not filed: exit 3, before the permission gate, with or
without --refile. Answer it with /devagent:answer <project> --capture <slug>.

The draft's "## Dependencies" block is read before the permission gate, with or
without --yes and --refile. A placeholder, a malformed block or a capture: entry
is not filed: exit 3, with the line and the reason. A draft with no such block is
filed with one warning. Check it first with deps.sh check --slug <slug>.

On GitHub and disk, with no trust policy on the host, each "Blocked by:" entry of
the repo filed to becomes a native link after the issue exists, when the account
may write it (TRIAGE or above on GitHub). Every other entry is filed as text,
"Blocked by (not linked): ...". draft.md is never changed. filed.toml keeps each
link's state under [blocked_by]; a link that fails leaves the issue filed, exit 0.

--links-only writes the links of a filed capture that filed.toml still holds as
pending or failed, and nothing else: draft.md is not read. The issue, the tracker
and the numbers come from filed.toml. Exit 0: all written, or none was left; 2:
usage; 3: no filed.toml, one that cannot be read, or a link that failed again; 4:
the permission gate is closed; 9: a trust policy is on this host.

Permission gate: DEVAGENT_PERMISSION_PUSH_MR=true|false
  false (default) → must pass --yes to proceed

Leak gate (#968): before anything is created, post-gate.sh checks the tracker's
owner, the draft against the private-names list, and that redteam.md reviewed
this very text with no Blocking finding. A cause left standing exits leak-held
(scripts/lib/refusals.sh) with one remedy per cause; nothing is created. --yes
overrides review-missing, review-stale, review-blocking, unowned and
denylist-missing-unrecorded, and nothing else. Each run appends its verdicts to
Captures/<slug>/gate.log. This plugin's own disk backend skips the gate.
At a closed permission gate (exit 4) the plan lists the causes instead.

Env:
  DEVAGENT_DEVDOC_DIR            required
  DEVAGENT_ISSUE_BACKEND         optional; unset → from the config of the project
                                 that owns DEVAGENT_DEVDOC_DIR, else github
  DEVAGENT_ISSUE_BACKEND_DIR     path to issue/ backends (required unless the
                                 backend came from config: then this plugin's)
  DEVAGENT_REPO_ORIGIN           for --target origin (unset → from that config)
  DEVAGENT_REPO_FORK             for --target fork (unset → from that config)
  DEVAGENT_PERMISSION_PUSH_MR    true|false (default false; a disk target asks none)
  DEVAGENT_PROJECT               the leak gate's project when no single project
                                 owns DEVAGENT_DEVDOC_DIR; read for nothing else
  commit_devdoc: read from [project.<owner>.permissions] of the project that owns
                 DEVAGENT_DEVDOC_DIR (the policy's value under a trust policy); true
                 commits Captures/<slug>/ after filing (#1055). No env var carries it.
USAGE
}

# ---- the leak gate (#968) ------------------------------------------------------

# _leak_verdict <check> <gate-stderr>: SETTER-GLOBAL LEAK_VERDICT, the last line
# that is a verdict of <check> ("" when none is).
_leak_verdict() {
  local LC_ALL=C line re="^post-gate: $1 (pass|hold [a-z0-9-]+( .+)?)\$"
  LEAK_VERDICT=""
  while IFS= read -r line; do
    [[ ! "${line}" =~ $re ]] || LEAK_VERDICT="${line}"
  done <<<"$2"
}

# leak_gate <backend> <repo> <backend-script> [plan]: run the gate's tracker,
# names and review checks on the draft, all three whatever the first ones say,
# and relay what they print. With `plan` nothing is recorded, and the verdict
# lines are left to the caller's plan. SETTER-GLOBALS, in that order of checks: LEAK_LINES, one
# verdict line per check; LEAK_HOLDS, "<cause>[ <detail>]" per held check.
# A verdict counts only with its own exit code. A check that could not run, or
# whose verdict cannot be read, is a hold in file.sh's name, never a pass.
leak_gate() {
  local project="${_proj:-${DEVAGENT_PROJECT:-}}" plan="${4:-}" repo="$2" held check fault out shown rc
  local -a target=() record=()
  # jira.sh creates in the project the environment names, when it names one, so
  # that is the one to check. With no answer the tracker check holds (no-repo).
  if [[ "${1,,}" == jira && -n "$2" ]]; then
    repo="$(python3 "${SCRIPT_DIR}/../lib/wbs-tracker.py" jira-key "$2")" || repo=""
    [[ -z "${repo}" || "${repo}" == "$2" ]] \
      || echo "file.sh: this filing goes to the JIRA project ${repo}, set in the environment, not to the configured $2" >&2
  fi
  held="$(trust_exit_code leak-held)"
  LEAK_LINES=() LEAK_HOLDS=()
  [[ -z "${plan}" ]] || record=(--no-record)
  [[ -z "$1" || -z "${repo}" || ! -x "$3" ]] || target=(--repo "${repo}" --backend "$1" --backend-script "$3")
  for check in tracker names review; do
    fault=""
    if [[ -z "${project}" ]]; then
      fault=no-project
    elif [[ "${check}" == tracker && "${#target[@]}" -eq 0 ]]; then
      fault=no-backend
      [[ -n "${repo}" ]] || fault=no-repo
    else
      rc=0
      out="$(bash "${SCRIPT_DIR}/../lib/post-gate.sh" check "${check}" --project "${project}" --capture "${SLUG}" \
        --file "${draft}" --record "${cap_dir}/redteam.md" --draft "${target[@]}" "${record[@]}" 2>&1 >/dev/null)" || rc=$?
      shown="${out}"
      [[ -z "${plan}" ]] || shown="$(grep -v '^post-gate: ' <<<"${out}" || true)"
      [[ -z "${shown}" ]] || printf '%s\n' "${shown}" >&2
      _leak_verdict "${check}" "${out}"
      case "${LEAK_VERDICT}" in
        *" hold "*) [[ "${rc}" -eq "${held}" ]] || fault=no-verdict ;;   # first: a detail may end in "pass"
        *" pass") [[ "${rc}" -eq 0 ]] || fault=no-verdict ;;
        *) fault=no-verdict ;;
      esac
    fi
    if [[ -n "${fault}" ]]; then
      LEAK_VERDICT="file.sh: ${check} hold gate-error ${fault}"
      [[ -n "${plan}" ]] || printf '%s\n' "${LEAK_VERDICT}" >&2
    fi
    LEAK_LINES+=("${LEAK_VERDICT}")
    [[ "${LEAK_VERDICT}" != *" hold "* ]] || LEAK_HOLDS+=("${LEAK_VERDICT#* hold }")
  done
}

# leak_overridable <cause>: 0 iff --yes may override it. An allow-list, so a
# cause the gate gains later is final until it is listed here. --yes is the
# operator's confirmation, so in a session marked unattended every cause is final.
leak_overridable() {
  ! devagent_unattended || return 1
  case "$1" in
    review-missing | review-stale | review-blocking | unowned | denylist-missing-unrecorded) return 0 ;;
  esac
  return 1
}

# leak_log <line>…: append the lines to the capture's gate.log, each with the
# UTC time. No line holds a private name: a names-hit carries counts only.
leak_log() {
  local now
  now="$(date -u '+%Y-%m-%d %H:%M')" || return 1
  question_append "${cap_dir}/gate.log" "${@/#/${now}  }" 2>/dev/null
}

# leak_causes <hold>…: their causes, each once, as `<cause>[, <cause>...]`.
leak_causes() {
  local hold causes=""
  for hold in "$@"; do
    [[ ", ${causes}, " == *", ${hold%% *}, "* ]] || causes+="${causes:+, }${hold%% *}"
  done
  printf '%s\n' "${causes}"
}

# leak_remedy <cause> <detail>: how to clear it, the fix and never a bypass.
leak_remedy() {
  case "$1" in
    names-hit) echo "edit the draft at the lines the gate names, then run /devagent:redissue ${SLUG}" ;;
    review-missing | review-stale) echo "run /devagent:redissue ${SLUG}" ;;
    review-blocking) echo "resolve the Blocking findings, then run /devagent:redissue ${SLUG}" ;;
    unowned)
      case "${backend,,}" in
        github | gitlab | jira) echo "list the tracker's owner in auto_post_owners (docs/configuration.md)" ;;
        *)
          printf 'no auto_post_owners entry can list this %s tracker' "${backend}"
          if [[ "${TRUST_IN_SCOPE:-0}" == 1 ]]; then
            echo ", so a capture cannot be filed there under a trust policy"
          else
            printf ': only the operator can file there'
            devagent_unattended || printf ', with --yes'
            echo
          fi ;;
      esac ;;
    tracker-unavailable) echo "the tracker account could not be read: retry, or list the owner in auto_post_owners" ;;
    denylist-missing-unrecorded) echo "create the denylist with at least one entry (docs/configuration.md)" ;;
    denylist-missing | denylist-empty) echo "restore the denylist (docs/configuration.md)" ;;
    denylist-moved) echo "the configured denylist is not the recorded one: restore denylist_path, or the operator accepts the new one (docs/configuration.md)" ;;
    no-utf8-locale) echo "install a UTF-8 locale on this host" ;;
    gate-error)
      case "$2" in
        no-project) echo "no project owns this devdoc: set DEVAGENT_PROJECT to one, then file again" ;;
        log-failed) echo "cannot write ${cap_dir}/gate.log: fix that, then file again" ;;
        *) echo "a check could not run ($2): fix it, then file again" ;;
      esac ;;
    *) echo 'see spec §9.1, "Leak gate"' ;;
  esac
}

# leak_refuse <hold>…: name each cause once with its remedy, and exit leak-held.
leak_refuse() {
  local hold cause detail remedies="" line final=0
  for hold in "$@"; do
    cause="${hold%% *}" detail=""
    [[ "${hold}" != *" "* ]] || detail="${hold#* }"
    leak_overridable "${cause}" || final=1
    line="  ${cause}: $(leak_remedy "${cause}" "${detail}")"$'\n'
    [[ "${remedies}" == *"${line}"* ]] || remedies+="${line}"
  done
  printf 'file.sh: leak-held: capture %s was not filed: %s\n%s' "${SLUG}" "$(leak_causes "$@")" "${remedies}" >&2
  if [[ "${final}" -eq 0 && "${TRUST_IN_SCOPE:-0}" != 1 ]] && ! devagent_unattended; then
    echo "  to file anyway, the operator re-runs with --yes" >&2
  fi
  exit "$(trust_exit_code leak-held)"
}

# ---- what a filing and --links-only share --------------------------------------

# backend_kind: SETTER-GLOBALS from ${backend}: is_disk, gate_exempt, and _shape,
# the backend kind by name (#199's table; #1101 reads it for the label lookup).
# A disk backend (any case) files into a folder on this machine, and no record
# ever names the folder (#1009). Nothing leaves the machine, so no push_mr gate
# is asked (under a policy, trust already refused it), but only when the script
# that will run is this plugin's own disk.sh: one of that name in another
# backends dir may send the issue anywhere, and is gated like any other.
backend_kind() {
  is_disk=0 gate_exempt=0 _shape="${backend}"
  issue_backend_is_disk "${backend}" || return 0
  is_disk=1 _shape=disk
  [[ ! "${DEVAGENT_ISSUE_BACKEND_DIR:-}/${backend}.sh" -ef "$(plugin_root)/scripts/issue/disk.sh" ]] || gate_exempt=1
}

# push_gate_open: may this run write to the tracker? (spec §8)
push_gate_open() {
  [[ "${gate_exempt}" -eq 1 || "${DEVAGENT_PERMISSION_PUSH_MR:-false}" == true || "${YES}" -eq 1 ]]
}

# open_links: "#1, #2", the links filed.toml still holds as pending or failed; empty
# with none, and for a file that cannot be read (--links-only says what is wrong).
open_links() {
  local rows kind number state out=""
  rows="$(python3 "${SCRIPT_DIR}/../lib/deps-block.py" links list "${filed}" 2>/dev/null)" || return 0
  while IFS=$'\t' read -r kind number state _; do
    [[ "${kind}" == link && ( "${state}" == pending || "${state}" == failed* ) ]] || continue
    out+=", #${number}"
  done <<<"${rows}"
  printf '%s' "${out#, }"
}

# links_only (#1390): write the links filed.toml still holds as pending or failed,
# then exit. It sends recorded issue numbers alone, so draft.md is never opened and
# none of a filing's checks of it run. DEVAGENT_ISSUE_BACKEND and DEVAGENT_REPO_*
# are not read: the record says where the issue is.
links_only() {
  local rows kind a b c d issue="" side="" label section folder rc=0
  local -a todo=()
  if [[ ! -e "${filed}" ]]; then
    if [[ -e "${pending}" ]]; then
      echo "file.sh: capture ${SLUG} has a .pending marker and no filed.toml: the last filing did not finish; check the tracker, then file it with --refile" >&2
    else
      echo "file.sh: capture ${SLUG} has no filed.toml, so it has no links to retry; file it first" >&2
    fi
    exit 3
  fi
  rows="$(python3 "${SCRIPT_DIR}/../lib/deps-block.py" links list "${filed}" 2>&1)" || rc=$?
  if [[ "${rc}" -ne 0 ]]; then
    [[ "${rc}" -eq 3 ]] || rows="deps-block.py exit ${rc}"
    echo "file.sh: capture ${SLUG}: filed.toml cannot be read (${rows#deps-block: filed.toml: }): repair or restore it, or add the links to the issue by hand" >&2
    exit 3
  fi
  while IFS=$'\t' read -r kind a b c d; do
    case "${kind}" in
      filing) issue="${a}" backend="${b}" repo="${c}" side="${d}" ;;
      link) [[ "${b}" != pending && "${b}" != failed* ]] || todo+=("${a}") ;;
    esac
  done <<<"${rows}"
  if [[ "${#todo[@]}" -eq 0 ]]; then
    echo "file.sh: no link of capture ${SLUG} is left to retry" >&2
    exit 0
  fi
  label="${repo}"
  [[ ! -e "${pending}" ]] || echo "file.sh: capture ${SLUG} also has a .pending marker: the last filing may not have finished; retrying the links of ${backend}:${label}#${issue}, the one filed.toml records" >&2

  : "${DEVAGENT_ISSUE_BACKEND_DIR:=$(plugin_root)/scripts/issue}"
  config_prime_all   # one read for the lookups below
  _proj="$(trust_project_for_devdoc "${DEVAGENT_DEVDOC_DIR:-}")"
  backend_kind
  if [[ "${is_disk}" -eq 1 ]]; then
    # The record never names the folder, so the owner's config does.
    [[ -n "${_proj}" ]] || {
      echo "file.sh: capture ${SLUG} was filed on disk, and no single project in config.toml owns its devDoc, so the folder is not known; no link was written" >&2
      exit 3
    }
    section="$(issue_source_section "${side}")" folder=""
    if issue_backend_is_disk "$(config_get_project_field "${_proj}" "${section}.backend" 2>/dev/null || true)"; then
      folder="$(config_get_project_field "${_proj}" "${section}.repo" 2>/dev/null || true)"
    fi
    [[ -n "${folder}" ]] || {
      echo "file.sh: capture ${SLUG} was filed on disk, and [project.${_proj}.${section}] names no disk folder; no link was written" >&2
      exit 3
    }
    repo="${folder}"
  fi
  backend_script="${DEVAGENT_ISSUE_BACKEND_DIR}/${backend}.sh"
  [[ -x "${backend_script}" ]] || { echo "backend not executable: ${backend_script}" >&2; exit 3; }

  if ! push_gate_open; then
    printf -v a ', #%s' "${todo[@]}"
    cat >&2 <<EOF
Permission gate: push_mr=${DEVAGENT_PERMISSION_PUSH_MR:-false}

Plan:
  backend: ${backend}
  repo:    ${label}
  issue:   #${issue}
  links:   ${a#, } (blocked-by)

Re-run with --yes to proceed, or set
[project.<name>.permissions].push_mr = true in config.toml.
EOF
    exit 4
  fi

  deps_link_all "${backend_script}" "${repo}" "${issue}" "${SLUG}" "${filed}" "${todo[@]}"
  commit_capture "devdoc: links of ${SLUG} (${label}#${issue})"
  [[ "${DEPS_LINKS_OPEN}" -eq 0 ]] || exit 3
  exit 0
}

SLUG=""; TARGET=""; YES=0; REFILE=0; LINKS_ONLY=0
while [[ $# -gt 0 ]]; do
  case "$1" in
    --slug) SLUG="${2:?}"; shift 2 ;;
    --target) TARGET="${2:?}"; shift 2 ;;
    --yes) YES=1; shift ;;
    --refile) REFILE=1; shift ;;
    --links-only) LINKS_ONLY=1; shift ;;
    -h|--help) usage; exit 0 ;;
    *) echo "unknown arg: $1" >&2; usage; exit 2 ;;
  esac
done

[[ -n "${SLUG}" ]] || { echo "--slug required" >&2; exit 2; }
if [[ "${LINKS_ONLY}" -eq 1 ]]; then
  [[ -z "${TARGET}" && "${REFILE}" -eq 0 ]] || { echo "--links-only takes no --target and no --refile" >&2; exit 2; }
else
  case "${TARGET}" in origin|fork) ;; *) echo "--target must be origin|fork" >&2; exit 2 ;; esac
fi

cap_dir="$(devagent_capture_dir "${SLUG}")"
draft="${cap_dir}/draft.md"
filed="${cap_dir}/filed.toml"

pending="${cap_dir}/.pending"

if [[ "${LINKS_ONLY}" -ne 1 ]]; then
  [[ -f "${draft}" ]] || { echo "missing draft.md at ${draft}" >&2; exit 3; }
  if [[ -e "${filed}" && "${REFILE}" -ne 1 ]]; then
    _open="$(open_links)"
    if [[ -n "${_open}" ]]; then
      echo "already filed: ${filed}, but its links to ${_open} are not written; write them with /devagent:file --links-only ${SLUG} (--refile would file a second issue)" >&2
    else
      echo "already filed: ${filed} (use --refile to re-file)" >&2
    fi
    exit 3
  fi
  # #113: a .pending marker with no filed.toml means a prior run died between the
  # remote create and the filed.toml write — the remote issue may already exist.
  # Refuse rather than file a duplicate.
  if [[ -e "${pending}" && ! -e "${filed}" && "${REFILE}" -ne 1 ]]; then
    cat >&2 <<EOF
A previous filing left a pending marker but no filed.toml:
  ${pending}
The remote issue may already exist. Verify the tracker, then re-run with
--refile (or remove the marker) to proceed.
EOF
    exit 3
  fi
fi
# #713: pinned before the check, so its whoami runs through the backend dir
# the filing uses.
trust_locate_host || true   # a defect refuses inside the check
if [[ "${TRUST_HOST}" == 1 ]]; then
  # #1390: refused before the check, so the run asks the tracker nothing.
  [[ "${LINKS_ONLY}" -ne 1 ]] || refuse links-under-policy
  DEVAGENT_ISSUE_BACKEND_DIR="$(plugin_root)/scripts/issue"
fi
trust_entry_check_devdoc "capture/file" "${DEVAGENT_DEVDOC_DIR:-}"

# commit_capture <subject> (#1055): commit the capture's folder alone. The gate is
# the owning project's commit_devdoc (the policy's under a trust policy, #713),
# read through permission_value; no owner → no commit. Best effort: a failure
# prints one warning and changes no exit code — the tracker issue already exists.
commit_capture() {
  # What a killed state write left (#1390); the commit takes the whole folder.
  [[ ! -e "${cap_dir}/.filed.toml.tmp" ]] || rm -f -- "${cap_dir}/.filed.toml.tmp"
  [[ -n "${_proj}" && "$(permission_value "${_proj}" commit_devdoc)" == true ]] || return 0
  devdoc_commit_dir "${DEVAGENT_DEVDOC_DIR}" "${cap_dir}" - "$1" || true
}

[[ "${LINKS_ONLY}" -ne 1 ]] || links_only

# #713: with a trust policy on the host, the backend and repos come from the
# config of the project that owns DEVAGENT_DEVDOC_DIR — the one the scope was
# decided for — whether or not it is in scope; the DEVAGENT_ISSUE_BACKEND* /
# DEVAGENT_REPO_* env is overwritten, never read (an unscoped devdoc must not
# file onto a scoped repo). In scope the policy also decides the gate: its
# `file` gate replaces push_mr (DEVAGENT_PERMISSION_PUSH_MR is ignored) and
# --yes is refused.
gate_name=push_mr
if [[ "${TRUST_HOST:-0}" == 1 ]]; then
  _section=issue_source
  [[ "${TARGET}" == fork ]] && _section=issue_source_fork
  DEVAGENT_ISSUE_BACKEND="$(config_get_project_field "${TRUST_PROJECT}" "${_section}.backend" 2>/dev/null || true)"
  DEVAGENT_REPO_ORIGIN="$(config_get_project_field "${TRUST_PROJECT}" issue_source.repo 2>/dev/null || true)"
  DEVAGENT_REPO_FORK="$(config_get_project_field "${TRUST_PROJECT}" issue_source_fork.repo 2>/dev/null || true)"
  [[ -n "${DEVAGENT_ISSUE_BACKEND}" ]] || { echo "${_section}.backend not configured for ${TRUST_PROJECT}" >&2; exit 2; }
fi
# #1009: with no policy and no DEVAGENT_ISSUE_BACKEND handed in, the project
# that owns DEVAGENT_DEVDOC_DIR names the backend, and fills in each repo and
# the backend dir (this plugin's) that the env leaves unset: an exported value
# still wins. Its push_mr gate is still the env's.
# #1101: the owning project is also what the tier proposal below compares
# against (ITS step_models), never DEVAGENT_PROJECT (ambient scope, Issue-566).
# Under a policy that is the policy's project; otherwise it is looked up once
# here (one config read per project) — the #1055 commit gate at the end needs
# it on every filing.
tiers_file="${cap_dir}/tiers.toml"
if [[ "${TRUST_HOST:-0}" == 1 ]]; then
  _proj="${TRUST_PROJECT:-}"
else
  _proj="$(trust_project_for_devdoc "${DEVAGENT_DEVDOC_DIR:-}")"
  if [[ -z "${DEVAGENT_ISSUE_BACKEND:-}" && -n "${_proj}" ]]; then
    _section=issue_source
    [[ "${TARGET}" == fork ]] && _section=issue_source_fork
    DEVAGENT_ISSUE_BACKEND="$(config_get_project_field "${_proj}" "${_section}.backend" 2>/dev/null || true)"
    : "${DEVAGENT_REPO_ORIGIN:=$(config_get_project_field "${_proj}" issue_source.repo 2>/dev/null || true)}"
    : "${DEVAGENT_REPO_FORK:=$(config_get_project_field "${_proj}" issue_source_fork.repo 2>/dev/null || true)}"
    : "${DEVAGENT_ISSUE_BACKEND_DIR:=$(plugin_root)/scripts/issue}"
  fi
fi
backend="${DEVAGENT_ISSUE_BACKEND:-github}"
backend_kind

if [[ "${TRUST_IN_SCOPE:-0}" == 1 ]]; then
  [[ "${YES}" -ne 1 ]] || refuse yes-refused
  gate_name="file"
  DEVAGENT_PERMISSION_PUSH_MR="$(permission_value "${TRUST_PROJECT}" file)"
fi

# #965: a capture is filed only when nothing in it waits on the operator. Each
# of these stops the filing, exit 3, with or without --refile, before the tiers
# check, the permission gate and .pending: a question of the capture that is
# not done (its question STUCK, a record under questions/); a STUCK there that
# the list does not take as a question (a plain one, a damaged `Kind:` line,
# one that cannot be read: "cannot tell" is never "no question"); a questions
# entry that cannot be listed. A row that is done stops nothing, the STUCK's
# included. The lines under the first are the capture report's
# (question_report_capture). A capture with neither a STUCK nor a questions
# entry forks nothing here (question_present is file tests).
if question_present "${cap_dir}"; then
  _q_rc=0
  question_capture_waits "${cap_dir}" || _q_rc=$?
  _q_report=""
  if [[ "${_q_rc}" -eq 0 ]]; then
    _q_report="$(question_report_capture "${_proj:-<project>}" "${SLUG}" "${cap_dir}" "  ")" || _q_rc=2
  fi
  # Only 1 (nothing waits) files: any status but 0 and 1 is "cannot tell".
  if [[ "${_q_rc}" -ne 0 && "${_q_rc}" -ne 1 ]]; then
    echo "file.sh: cannot list the questions of ${cap_dir}; check its permissions, then file again; nothing was filed" >&2
    exit 3
  fi
  if [[ "${_q_rc}" -eq 0 ]]; then
    echo "file.sh: capture ${SLUG} has an operator question that is not done; answer it with /devagent:answer ${_proj:-<project>} --capture ${SLUG}, then file:" >&2
    [[ -z "${_q_report}" ]] || printf '%s\n' "${_q_report}" >&2
    exit 3
  fi
fi

# #1101: a capture's tiers.toml proposes a model tier per class. It is validated
# BEFORE the gate (a bad proposal stops the filing, exit 3, with nothing created
# and no .pending) and compared with the owning project's class tier: a proposal
# that departs becomes a tier:impl-/tier:check- label, looked up after the gate.
# Per-class scalars (_tier_tok_<c>, _tier_label_<c>, _tier_out_<c>), no arrays.
has_tiers=0
_tier_tok_thinking=""; _tier_tok_checking=""
_tier_label_thinking=""; _tier_label_checking=""
_tier_out_thinking=""; _tier_out_checking=""
if [[ -e "${tiers_file}" || -L "${tiers_file}" ]]; then
  has_tiers=1
  _trc=0; tiers_read "${tiers_file}" || _trc=$?
  [[ "${_trc}" -eq 0 ]] || { echo "file.sh: ${TIERS_ERR}" >&2; exit 3; }
  _tier_tok_thinking="${TIERS_THINKING}"; _tier_tok_checking="${TIERS_CHECKING}"
  for _cls in thinking checking; do
    _tv="_tier_tok_${_cls}"; _tok="${!_tv}"
    [[ -n "${_tok}" ]] || continue
    if [[ -z "${_proj}" ]]; then
      printf -v "_tier_out_${_cls}" '%s' "not applied (no project)"
      continue
    fi
    _trc=0; tiers_class_tier "${_proj}" "${_cls}" || _trc=$?
    [[ "${_trc}" -eq 0 ]] || { echo "file.sh: ${TIERS_ERR}" >&2; exit 3; }
    if [[ "${TIERS_RESOLVED}" == "${_tok}" ]]; then
      printf -v "_tier_out_${_cls}" '%s' "matches project tier"
    else
      printf -v "_tier_label_${_cls}" '%s' "$(tiers_label "${_cls}" "${_tok}")"
    fi
  done
fi

case "${TARGET}" in
  origin) repo="${DEVAGENT_REPO_ORIGIN:-}" ;;
  fork)   repo="${DEVAGENT_REPO_FORK:-}" ;;
esac

# #1105: the draft's Dependencies block, for every target, before any gate: the
# filed body is made from draft.md as it stands, so a block that would be read
# wrong, or not at all, stops the filing here. The reader's lines quote nothing
# of the draft, which the leak gate has not read yet.
_drc=0
deps_check file.sh "${draft}" "${SLUG}" "${backend}" "${repo}" || _drc=$?
case "${_drc}" in
  0) ;;
  4) echo "file.sh: warning: draft.md has no ## Dependencies block, so the issue will state no dependencies" >&2 ;;
  3)
    printf '%s\n' "${DEPS_ERR}" >&2
    echo "file.sh: capture ${SLUG} was not filed: correct the ## Dependencies block in draft.md, then run /devagent:redissue ${SLUG}" >&2
    exit 3
    ;;
  *) echo "${DEPS_ERR}; nothing was filed" >&2; exit 3 ;;
esac

# #1390: what the block asks of the filing. _links: the numbers of the "Blocked
# by:" entries that are issues of the repo filed to, where the tracker can hold a
# native link and no trust policy is on the host. _render: the block states
# something, so the filed body differs from the draft.
_links=(); _render=0
while IFS=$'\t' read -r _side _form _ _ _same _number; do
  [[ -n "${_side}" && "${_form}" != none ]] || continue
  _render=1
  [[ "${_side}" != blocked || "${_same}" != 1 ]] || _links+=("${_number}")
done <<<"${DEPS_ROWS}"
[[ "${TRUST_HOST:-0}" != 1 && ("${_shape}" == github || "${_shape}" == disk) ]] || _links=()

gate="${DEVAGENT_PERMISSION_PUSH_MR:-false}"
if ! push_gate_open; then
  # #1101 D7: the labels: line prints only when tiers.toml exists, so a capture
  # without one gets a byte-identical plan.
  _labels_line=""
  if [[ "${has_tiers}" -eq 1 ]]; then
    _l="${_tier_label_thinking}${_tier_label_thinking:+${_tier_label_checking:+ }}${_tier_label_checking}"
    if [[ -z "${_l}" ]]; then
      _l="(none)"
      [[ -n "${_proj}" || -z "${_tier_tok_thinking}${_tier_tok_checking}" ]] \
        || _l="(none; not applied (no project))"
    fi
    _labels_line="  labels:  ${_l}
"
  fi
  # #1390: the approval covers the link writes too, so the plan names them.
  _links_line=""
  if [[ "${#_links[@]}" -gt 0 ]]; then
    printf -v _links_line ', #%s' "${_links[@]}"
    _links_line="  links:   ${_links_line#, } (blocked-by, if the account may write them)"$'\n'
  fi
  # #968: what the leak gate would refuse, so the operator sees it before --yes.
  # Nothing is recorded and no gate.log is written; the exit stays 4.
  leak_gate "${backend}" "${repo}" "${DEVAGENT_ISSUE_BACKEND_DIR:-}/${backend}.sh" plan
  _leak_lines=""
  for _line in "${LEAK_LINES[@]}"; do
    [[ "${_line}" != *" hold "* ]] || _leak_lines+="  leak gate: ${_line#*: }"$'\n'
  done
  [[ -n "${_leak_lines}" ]] || _leak_lines="  leak gate: pass"$'\n'
  if [[ "${gate_name}" == file ]]; then
    _gate_line="Permission gate: file=${gate} (trust policy)"
    _remedy="The trust policy's file gate is closed; only the policy (${TRUST_FILE}) can open it."
  else
    _gate_line="Permission gate: push_mr=${gate}"
    # A cause that --yes does not override makes "re-run with --yes" wrong as it stands.
    _final=()
    for _hold in "${LEAK_HOLDS[@]}"; do
      leak_overridable "${_hold%% *}" || _final+=("${_hold}")
    done
    _remedy="Re-run"
    [[ "${#_final[@]}" -eq 0 ]] || _remedy="--yes does not override $(leak_causes "${_final[@]}"): clear that first.
Then re-run"
    _remedy+=" with --yes to proceed, or set
[project.<name>.permissions].push_mr = true in config.toml."
    [[ "${#LEAK_HOLDS[@]}" -eq 0 ]] || _remedy+="
push_mr = true alone does not clear the leak gate causes above."
  fi
  cat >&2 <<EOF
${_gate_line}

Plan:
  backend: ${DEVAGENT_ISSUE_BACKEND:-github}
  repo:    ${repo:-<not set>}
  title:   $(head -n1 "${draft}" | sed 's/^# *//')
  body:    ${draft}
${_links_line}${_labels_line}${_leak_lines}
${_remedy}
EOF
  exit 4
fi

[[ -n "${repo}" ]] || { echo "repo for target=${TARGET} not configured" >&2; exit 2; }

title="$(devagent_draft_h1 "${draft}")"
[[ -n "${title}" ]] || { echo "draft has no H1 title" >&2; exit 3; }

backend_script="${DEVAGENT_ISSUE_BACKEND_DIR:?DEVAGENT_ISSUE_BACKEND_DIR not set}/${backend}.sh"
[[ -x "${backend_script}" ]] || { echo "backend not executable: ${backend_script}" >&2; exit 3; }

# #968: the leak gate, before the first call that sends anything and before
# .pending. It is skipped exactly where push_mr is: this plugin's own disk.sh
# sends nothing off the machine. The script is the one `create` runs below, and
# the body it gets says nothing that this draft does not (#1390). The log is
# written before the create, so an override that cannot be recorded does not
# file.
if [[ "${gate_exempt}" -ne 1 ]]; then
  leak_gate "${backend}" "${repo}" "${backend_script}"
  _standing=(); _overrode=()
  for _hold in "${LEAK_HOLDS[@]}"; do
    if [[ "${YES}" -eq 1 ]] && leak_overridable "${_hold%% *}"; then
      _overrode+=("file.sh: --yes overrode ${_hold%% *}")
    else
      _standing+=("${_hold}")
    fi
  done
  [[ "${#_standing[@]}" -eq 0 ]] || _overrode=()   # nothing is filed, so nothing was overridden
  if ! leak_log "${LEAK_LINES[@]}" "${_overrode[@]}"; then
    if [[ "${#_standing[@]}" -eq 0 ]]; then
      _standing=("gate-error log-failed")
    else
      echo "file.sh: WARNING: cannot write ${cap_dir}/gate.log" >&2
    fi
  fi
  [[ "${#_standing[@]}" -eq 0 ]] || leak_refuse "${_standing[@]}"
  [[ "${#_overrode[@]}" -eq 0 ]] || printf '%s\n' "${_overrode[@]}" >&2
fi

# #1101: look each departing label up on the tracker, after the gate and before
# .pending. github, gitlab and any custom/unknown backend are CHECKED through the
# same backend script as create (state-exists: 0 exists, 4 missing, anything else
# undetermined); jira and disk take labels as given. A lookup never changes the
# exit code: a label that cannot be confirmed is left off and reported.
_label_args=()
for _cls in thinking checking; do
  _lv="_tier_label_${_cls}"; _lbl="${!_lv}"
  [[ -n "${_lbl}" ]] || continue
  _lrc=0
  case "${_shape}" in
    jira|disk) ;;
    *) "${backend_script}" state-exists "${repo}" "${_lbl}" >/dev/null || _lrc=$? ;;
  esac
  case "${_lrc}" in
    0)
      _label_args+=(--label "${_lbl}")
      _out="applied as ${_lbl}" ;;
    4)
      _out="not applied (label missing); add it to the issue before its first pull, after creating it"
      case "${_shape}" in
        github) _out+=": gh label create ${_lbl} --repo ${repo}" ;;
        gitlab) _out+=": glab label create --name ${_lbl} --repo ${repo}" ;;
        *)      _out+=" on the tracker" ;;
      esac ;;
    *)
      _out="not applied (lookup failed); state-exists exit ${_lrc}" ;;
  esac
  printf -v "_tier_out_${_cls}" '%s' "${_out}"
done

# #1390: may the account write the links? Asked last and at most once, and only
# when an entry could use it. All or nothing: without a yes every entry is filed
# as text, so none is ever stated nowhere.
if [[ "${#_links[@]}" -gt 0 && "${_shape}" == github ]]; then
  _word="$("${backend_script}" viewer-permission "${repo}" </dev/null)" || _word=""
  case "${_word}" in
    TRIAGE | WRITE | MAINTAIN | ADMIN) ;;
    *)
      _links=()
      if [[ "${_word}" =~ ^[A-Z]{1,20}$ ]]; then
        echo "file.sh: links: the account's permission on ${repo} is ${_word}, so every dependency stays as text" >&2
      else
        echo "file.sh: links: the account's permission on ${repo} could not be read, so every dependency stays as text" >&2
      fi ;;
  esac
fi

# #1390: the body to file. draft.md itself when its block states nothing, else a
# rendered copy, which goes as soon as `create` returns; the trap is a backstop.
body="${draft}" _body_tmp=""
if [[ "${_render}" -eq 1 ]]; then
  _body_tmp="$(mktemp "${TMPDIR:-/tmp}/devagent-body.XXXXXX")" || {
    echo "file.sh: cannot write the issue body (no temporary file); nothing was filed" >&2
    exit 3
  }
  trap 'rm -f -- "${_body_tmp}"' EXIT
  _rc=0
  deps_render "${draft}" "${SLUG}" "${backend}" "${repo}" "${_body_tmp}" ${_links[0]:+--links} || _rc=$?
  [[ "${_rc}" -eq 0 ]] || {
    echo "file.sh: cannot write the issue body (${DEPS_ERR:-deps-block.py exit ${_rc}}); nothing was filed" >&2
    exit 3
  }
  body="${_body_tmp}"
fi

# #113: mark the create→filed.toml window. If the script dies after the remote
# create but before filed.toml is written, this marker survives and blocks a
# duplicate re-file (see the guard above). Cleared once filed.toml is written.
: >"${pending}"

_rc=0
issue_num="$("${backend_script}" create "${repo}" "${title}" "${body}" ${_label_args[@]+"${_label_args[@]}"})" || _rc=$?
[[ -z "${_body_tmp}" ]] || { rm -f -- "${_body_tmp}"; trap - EXIT; }
if [[ "${_rc}" -ne 0 ]]; then
  [[ "${is_disk}" -eq 1 ]] || exit "${_rc}"
  # #1009: disk.sh exits 1 or 2 only when it wrote no issue file (a folder
  # fault, or a prompt the format refuses), so the marker is cleared and the
  # failure is a draft/state problem (3), never usage (2).
  [[ "${_rc}" -ne 1 && "${_rc}" -ne 2 ]] || rm -f "${pending}"
  echo "disk create failed (exit ${_rc})" >&2
  exit 3
fi
[[ -n "${issue_num}" ]] || { echo "backend returned empty issue number" >&2; exit 3; }

# #199: validate the identifier's SHAPE at the consumer boundary (defense-in-depth
# complementing #27's producer-side github fix). A backend that violates its contract
# — e.g. returns a full URL — would otherwise be written verbatim into filed.toml
# (malformed issue_num, doubled url) and break downstream parsers silently. Fail
# closed instead. The .pending marker is intentionally NOT cleared here: the remote
# create already ran, so the issue may exist, and #113's marker must keep blocking a
# silent duplicate re-file.
case "${_shape}" in
  github|gitlab) [[ "${issue_num}" =~ ^[0-9]+$ ]] ;;
  disk)          [[ "${issue_num}" =~ ^[1-9][0-9]*$ ]] ;;
  jira)          [[ "${issue_num}" =~ ^[A-Z][A-Z0-9]*-[0-9]+$ ]] ;;
  *)             # custom/unknown: reject a URL-shaped value, accept an opaque token
                 [[ "${issue_num}" != *[/:[:space:]]* && "${issue_num}" != http* ]] ;;
esac || {
  cat >&2 <<EOF
backend '${backend}' returned a malformed issue identifier:
  '${issue_num}'
Expected a bare issue id (numeric for github/gitlab/disk; KEY-123 for jira). Refusing to
write a corrupt filed.toml. The remote issue may already have been created — verify
the tracker, then re-run with --refile if appropriate (.pending marker left in place).
EOF
  exit 3
}

# #113: build the canonical URL from the active backend instead of hardcoding
# github for every backend (which recorded dead links for gitlab/jira).
case "${_shape}" in
  disk)   url="disk:${issue_num}" ;;
  github) url="https://github.com/${repo}/issues/${issue_num}" ;;
  gitlab) url="${DEVAGENT_GITLAB_API:-https://gitlab.com/api/v4}"
          url="${url%/api/v4}/${repo}/-/issues/${issue_num}" ;;
  jira)   url="${DEVAGENT_JIRA_BASE:-https://jira.example}/browse/${issue_num}" ;;
  *)      url="https://github.com/${repo}/issues/${issue_num}" ;;
esac
_link_repo="${repo}"
repo="$(issue_repo_label "${backend}" "${repo}")"   # filed.toml names a disk repo `disk`

# #1390: every link starts pending, in the same write as the issue's number, so a
# kill from here on leaves a record of what is left to link.
_links_table=""
if [[ "${#_links[@]}" -gt 0 ]]; then
  _links_table=$'\n\n[blocked_by]'
  for _number in "${_links[@]}"; do _links_table+=$'\n'"\"${_number}\" = \"pending\""; done
fi

now="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
cat >"${filed}" <<TOML
# Written by scripts/capture/file.sh
issue_num = "${issue_num}"
url = "${url}"
repo = "${repo}"
target = "${TARGET}"
backend = "${backend}"
filed_at = "${now}"${_links_table}
TOML

# #113: filing committed — clear the in-flight marker. #968: and what a review
# that was begun and never stamped left, so the commit below does not take it.
rm -f "${pending}" "${cap_dir}/.review-hash"

# #1101 D7: one outcome line per proposed class, thinking first, on stderr
# (stdout stays the URL alone).
for _cls in thinking checking; do
  _tv="_tier_tok_${_cls}"; _ov="_tier_out_${_cls}"
  [[ -z "${!_tv}" ]] || printf 'file.sh: tier %s=%s: %s\n' "${_cls}" "${!_tv}" "${!_ov}" >&2
done

printf '%s\n' "${url}"

# #1390: the links, after the URL, so a kill among them does not lose it.
[[ "${#_links[@]}" -eq 0 ]] || \
  deps_link_all "${backend_script}" "${_link_repo}" "${issue_num}" "${SLUG}" "${filed}" "${_links[@]}"

# #1055: commit the filed capture's folder alone, AFTER the URL is on stdout (a
# kill during the bounded lock wait loses only this commit).
commit_capture "devdoc: file ${SLUG} as ${repo}#${issue_num}"
