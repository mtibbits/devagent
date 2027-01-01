#!/usr/bin/env bash
set -uo pipefail   # not -e: we want to accumulate failures, not abort
PLUGIN_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=scripts/lib/prereqs.sh
source "$PLUGIN_ROOT/scripts/lib/prereqs.sh"   # #986: first — no dependencies, bash 3.2-safe
declare -i ERRORS=0

echo "devagent doctor — $(date -Iseconds)"
# #986: the bash gate runs before any library loads (they need 4.4); git and
# python3 are evaluated here too, and doctor_prereq_block prints the rows after
# the trust block.
prereq_bash_gate "${BASH_VERSINFO[0]}.${BASH_VERSINFO[1]}"
prereq_git || true
prereq_python3 || true

source "$PLUGIN_ROOT/scripts/lib/paths.sh"
source "$PLUGIN_ROOT/scripts/lib/io.sh"
source "$PLUGIN_ROOT/scripts/lib/config.sh"
# shellcheck source=/dev/null
source "$PLUGIN_ROOT/scripts/lib/artifact.sh"
source "$PLUGIN_ROOT/scripts/lib/state.sh"
# shellcheck source=/dev/null
source "$PLUGIN_ROOT/scripts/lib/active.sh"      # #316: state_ctx_get for the coherence check
# shellcheck source=/dev/null
source "$PLUGIN_ROOT/scripts/lib/checklist.sh"   # #316: checklist_step_state_by_name
source "$PLUGIN_ROOT/scripts/lib/secrets.sh"
# shellcheck source=/dev/null
source "$PLUGIN_ROOT/scripts/lib/transition.sh"   # #710: the tracker stage mapping
# shellcheck source=/dev/null
# shellcheck disable=SC2034  # consumed by template_resolve.sh (sourced next), which keys its
# source-set off DEVAGENT_ROOT — pinned to the plugin so an ambient/other-lib value cannot redirect it.
DEVAGENT_ROOT="$PLUGIN_ROOT"
source "$PLUGIN_ROOT/scripts/lib/template_resolve.sh"   # #611: potholes.sh (private-name predicate)
# shellcheck source=/dev/null
source "$PLUGIN_ROOT/scripts/lib/trust.sh"   # #713: the trust block
# shellcheck source=/dev/null
source "$PLUGIN_ROOT/scripts/lib/issue-source.sh"   # #1099: default_issue_source
# shellcheck source=/dev/null
source "$PLUGIN_ROOT/scripts/lib/merge-forward.sh"  # #1125: check_merge_forward
# shellcheck source=/dev/null
source "$PLUGIN_ROOT/scripts/lib/ci.sh"   # #1125: _ci_key_resolve (merge_checks)
# shellcheck source=/dev/null
source "$PLUGIN_ROOT/scripts/lib/watchdog-limits.sh"   # #932: check_watchdog
# shellcheck source=/dev/null
source "$PLUGIN_ROOT/scripts/lib/suite-slot.sh"   # #1278: check_suite_slot
# shellcheck source=/dev/null
source "$PLUGIN_ROOT/scripts/lib/runs.sh"   # #973: check_wrapped_runs
# shellcheck source=/dev/null
source "$PLUGIN_ROOT/scripts/lib/preship-delta.sh"   # #1241: check_preship_delta

# check <label> <status> [detail] lives in scripts/lib/prereqs.sh (#986), so the
# bash gate can print through it before any other library loads.

# Sets global _FIELD_VALUE; writes check output directly to stdout of calling shell.
require_field() {
  local project="$1" field="$2"
  _FIELD_VALUE="$(config_get_project_field "$project" "$field" 2>/dev/null || true)"
  if [[ -z "$_FIELD_VALUE" ]]; then
    check "project.$project.$field" fail "required field unset"
  else
    check "project.$project.$field" ok
  fi
}

check_template_resolves() {
  # #120: §12 registry (an override is exactly what this check must bless).
  local name="$1" project="$2" path
  path="$(artifact_resolve_or "$project" "checklist-${name}")"
  if [[ -f "$path" ]]; then
    check "checklist template '$name'" ok
  else
    check "checklist template '$name'" fail "not resolvable via registry or plugin: $path"
  fi
}

# check_tracker_mapping <project> (#710): warn-only — never touches ERRORS.
# Offline, for every project: label-table keys no transition reads, the retired
# remove_others_in_namespace key, and spec §3.2's nested
# issue_workflow.<backend>_labels table (list-keys drops sub-tables, so it is
# found with list-tables). Then, only when permissions.transition_issue is
# true, doctor's one tracker query: each mapped stage's state, checked with the
# backend's optional state-exists verb — the predicate the transition
# pre-check uses — for issue_source and issue_source_fork. At most three calls
# per tracker; an undetermined answer (auth, network) skips the rest of that
# tracker, so doctor never reports a missing state it could not see.
check_tracker_mapping() {
  local project="$1" b k t
  for b in github gitlab; do
    while IFS= read -r k; do
      k="${k//$'\r'/}"
      case "$k" in
        ""|on_draft_start|on_ship|on_merge) ;;
        remove_others_in_namespace)
          check "project.$project.${b}_labels.$k" warn "retired (#710): a transition now removes the other mapped stage labels; delete this key" ;;
        *)
          check "project.$project.${b}_labels.$k" warn "not read: stage keys are on_draft_start, on_ship, on_merge (#710)" ;;
      esac
    done < <(_config_toml list-keys "$(config_path)" "project.$project.${b}_labels" 2>/dev/null || true)
  done
  while IFS= read -r t; do
    t="${t//$'\r'/}"
    case "$t" in
      "project.$project.issue_workflow."*_labels)
        b="${t##*.}"; b="${b%_labels}"
        check "$t" warn "nested label table is not read; move its entries to [project.$project.${b}_labels] keyed on_draft_start/on_ship/on_merge (#710)" ;;
    esac
  done < <(_config_toml list-tables "$(config_path)" 2>/dev/null || true)

  transition_gate_open "$project" || return 0
  local which backend repo sh kind stage target rc
  for which in issue_source issue_source_fork; do
    backend="$(config_get_project_field "$project" "$which.backend" 2>/dev/null || true)"
    repo="$(config_get_project_field "$project" "$which.repo" 2>/dev/null || true)"
    backend="${backend//$'\r'/}"; repo="${repo//$'\r'/}"
    [[ -n "$backend" && -n "$repo" ]] || continue
    sh="$(transition_backend_sh "$backend")"
    if [[ ! -x "$sh" ]]; then
      check "tracker states on $repo" skip "issue backend $sh not executable"
      continue
    fi
    kind="$(stage_map_kind "$backend")"
    for stage in $_TRANSITION_STAGES; do
      target="$(stage_map_target "$backend" "$project" "$stage" 2>/dev/null || true)"
      [[ -n "$target" ]] || continue
      rc=0
      "$sh" state-exists "$repo" "$target" </dev/null >/dev/null 2>&1 || rc=$?
      case "$rc" in
        0) check "tracker state $stage → '$target' on $repo" ok ;;
        4) check "tracker state $stage → '$target' on $repo" warn "$kind not found on the tracker — create it (devagent never creates it) or change [project.$project.issue_workflow] $stage" ;;
        2|78) check "tracker states on $repo" skip "backend has no state-exists"; break ;;
        *) check "tracker states on $repo" skip "tracker unreachable or unauthenticated (state-exists exit $rc); mapped states not checked"; break ;;
      esac
    done
  done
}

# check_merge_step <project> (#885): warn-only — never touches ERRORS.
# (1) permissions.merge_mr used to gate mergetoall by fallback; it now approves
# merging the PR at mergemr (step 20), so a merge_mr with no merge_to_all_prs
# beside it changes what it permits. (2) A devdoc checklist override copied before
# #885 carries ship but no mergemr row: absent row = no merge step and no
# closeout gate (#558), silently. Plugin defaults are not overrides; a template
# with no ship row (oneshot, research) needs no merge step.
check_merge_step() {
  local project="$1" key res path mm
  mm="$(config_get_project_field "$project" permissions.merge_mr 2>/dev/null || true)"
  mm="${mm//$'\r'/}"
  if [[ -n "$mm" ]] \
     && [[ -z "$(config_get_project_field "$project" permissions.merge_to_all_prs 2>/dev/null || true)" ]]; then
    # shellcheck disable=SC2016  # the backticks are literal markdown, not a command
    if [[ "$mm" == true ]]; then
      check "project.$project.permissions.merge_mr" warn '`merge_mr` now approves merging the PR at step 20; set `merge_to_all_prs` to keep gating mergetoall (or ignore this if you do not use mergetoall)'
    else
      check "project.$project.permissions.merge_mr" warn '`merge_mr` no longer gates mergetoall; set `merge_to_all_prs` to keep that gate (or ignore this if you do not use mergetoall)'
    fi
  fi
  for key in checklist-standard checklist-perf checklist-docs-only checklist-oneshot checklist-research checklist-starter revision_block; do
    # §12 resolver (#425: no hand-built template path): skip the plugin layer.
    res="$(template_resolve "$project" "$key" 2>/dev/null || true)"
    [[ "$res" == *$'\nlayer=project' || "$res" == *$'\nlayer=devdoc' ]] || continue
    path="${res%%$'\n'*}"; path="${path#path=}"
    [[ -f "$path" ]] || continue
    checklist_step_state_by_name "$path" ship >/dev/null 2>&1 || continue
    checklist_step_state_by_name "$path" mergemr >/dev/null 2>&1 && continue
    check "$key" warn "checklist override $path has no mergemr row; the merge step will not run or gate closeout (#885)"
  done
}

# check_merge_forward <project> <src> (#1125): a bad [project.<p>.merge_forward] value is
# FAIL with the die text mergemr and forward print; a well-formed table warns on an
# append_only entry that names no tracked file, and on verify = "ci" under
# merge_checks = "if-present" (rule 17 never merges a forwarded head without CI). No
# table: no line at all.
check_merge_forward() {
  local project="$1" src="$2" out rc=0 e tmp
  local -a specs=() files=()
  local -A tracked=()
  out="$( (merge_forward_resolve "$project") 2>&1)" || rc=$?
  if [[ "$rc" -ne 0 ]]; then
    out="${out%%$'\n'*}"
    check "project.$project.merge_forward" fail "${out#*: }"
    return 0
  fi
  merge_forward_resolve "$project"   # bare: the subshell discarded MF_APPEND_ONLY
  if [[ "${#MF_APPEND_ONLY[@]}" -gt 0 ]]; then
    for e in "${MF_APPEND_ONLY[@]}"; do specs+=(":(literal)$e"); done
    # NUL output goes to a file, never $(...) or a pipe (#1125 cross-task rule).
    tmp="$(mktemp)"
    git -C "$src" ls-files -z -- "${specs[@]}" >"$tmp" 2>/dev/null && mapfile -d '' files <"$tmp"
    rm -f "$tmp"
    for e in "${files[@]}"; do tracked[$e]=1; done
    for e in "${MF_APPEND_ONLY[@]}"; do
      [[ -n "${tracked[$e]+x}" ]] \
        || check "project.$project.merge_forward.append_only" warn "'$e' names no tracked file in $src"
    done
  fi
  if [[ "$MF_VERIFY" == ci ]]; then
    # _ci_key_resolve, never merge_checks_resolve (it dies on a bad value).
    _ci_key_resolve "$project" merge_checks ""
    if [[ "$_CI_KEY_VAL" == if-present ]]; then
      check "project.$project.merge_forward.verify" warn 'verify = "ci" with merge_checks = "if-present": a project without CI can never merge a forwarded head (rule 17)'
    fi
  fi
}

# check_preship_delta <project> (#1241): [project.<p>.preship] delta, the delta
# re-verification opt-in, in one typed read. Absent: no line at all. A TOML
# boolean: ok. Anything else, a quoted "true" included, is FAIL in suite_slot's
# words: preship_delta_enabled refuses it, so it opts the project in to nothing.
check_preship_delta() {
  local project="$1" label="project.$1.preship.delta"
  if ! _preship_delta_read "$project"; then
    check "$label" fail "could not be read from $_PRESHIP_DELTA_CFG: $_PRESHIP_DELTA_READ_ERR"
    return 0
  fi
  [[ "$_PRESHIP_DELTA_KIND" != - ]] || return 0
  _preship_delta_bool_why "$_PRESHIP_DELTA_KIND" "$_PRESHIP_DELTA_TEXT"
  if [[ -n "$_PRESHIP_DELTA_BOOL_WHY" ]]; then
    check "$label" fail "$_PRESHIP_DELTA_BOOL_WHY"
  else
    check "$label" ok
  fi
}

# check_transition_env (#710, global, warn-only): the per-stage overrides are
# process-global — a set one redirects EVERY project's write — and the three
# retired names are ignored, so say so while any is set.
check_transition_env() {
  local name b stage
  for name in DEVAGENT_GITLAB_LABEL_NAMESPACE DEVAGENT_GITHUB_LABEL_IN_PROGRESS DEVAGENT_GITLAB_LABELS_IN_PROGRESS; do
    if [[ -n "${!name:-}" ]]; then check "env $name" warn "retired (#710), ignored; unset it"; fi
  done
  for b in $_TRANSITION_BUILTINS; do
    for stage in $_TRANSITION_STAGES; do
      name="$(stage_map_env_var "$b" "$stage")"
      if [[ -n "${!name:-}" ]]; then
        check "env $name" warn "process-global override active: every project's $stage writes '${!name}'"
      fi
    done
  done
}

# check_default_issue_source <project> (#1099): the same resolver pull.sh dies
# through, so doctor's FAIL and pull's die share one predicate (#585). OK when
# the key is set and valid; FAIL on a bad key or an unreadable config; WARN
# when both sources are configured and no key is set; silent otherwise (D5).
check_default_issue_source() {
  local project="$1" rc=0 label detail
  label="project.$project.default_issue_source"
  issue_source_default "$project" || rc=$?
  if [[ "$rc" -ne 0 ]]; then
    # Drop the "[project.<p>] default_issue_source " prefix: the label names it.
    detail="${ISRC_ERR#"[project.$project] default_issue_source "}"
    [[ "$detail" != "= "* ]] || detail="is ${detail#= }"
    check "$label" fail "$detail"
    return
  fi
  if [[ "$ISRC_RULE" == key ]]; then
    check "$label ($ISRC_DEFAULT)" ok
    return
  fi
  # "fallback" is both sources or neither, so one probe tells them apart.
  [[ "$ISRC_RULE" == fallback ]] || return 0
  if issue_source_configured "$project" origin; then
    check "$label" warn "unset while both [project.$project.issue_source] and [project.$project.issue_source_fork] are configured: a flagless /devagent:pull falls back to origin, and adding or removing a source changes that; set default_issue_source = \"origin\" or \"fork\""
  fi
}

# check_capacity (#743): the [capacity] section — global mode only, after the
# per-project checks, under its own header so its rows never read as the last
# project's. It always runs the reader (never greps the config for the table: the
# reader is the one parser) and branches on the reader's exit code, so any non-zero
# exit prints at least one FAIL and "not declared" is printed only for a document
# whose `declared` is false. Reader warnings are WARN rows, which leave ERRORS alone.
check_capacity() {
  local out err rc=0 line summary last=""
  local -a fails=() warns=()
  echo "[capacity]"
  out="$(mktemp)"
  err="$(mktemp)"
  bash "$PLUGIN_ROOT/scripts/capacity.sh" >"$out" 2>"$err" </dev/null || rc=$?
  while IFS= read -r line || [[ -n "$line" ]]; do
    line="${line%$'\r'}"
    [[ -n "$line" ]] || continue
    last="$line"
    if [[ "$line" == "capacity: warning: "* ]]; then
      warns+=("capacity: ${line#capacity: warning: }")
    else
      fails+=("$line")
    fi
  done <"$err"
  case "$rc" in
    0)
      if summary="$(python3 "$PLUGIN_ROOT/scripts/lib/capacity.py" summary <"$out" 2>/dev/null)"; then
        check "capacity: ${summary%$'\r'}" ok
      else
        check "capacity: reader failed (exit 0: no capacity document)" fail
      fi
      ;;
    3)
      for line in ${fails[@]+"${fails[@]}"}; do check "$line" fail; done
      (( ${#fails[@]} > 0 )) || check "capacity: reader failed (exit 3: no violation lines)" fail
      ;;
    *)
      check "capacity: reader failed (exit $rc)" fail "$last"
      ;;
  esac
  if [[ "$rc" == 0 || "$rc" == 3 ]]; then
    for line in ${warns[@]+"${warns[@]}"}; do check "$line" warn; done
  fi
  rm -f "$out" "$err"
}

# check_watchdog_wsl_exclude <table> <project or empty> (#974): the WSL distros no
# clean-up asks. The clean-up reads the list itself (_longrun_wsl.py) and, when it
# is no list of strings, asks no distro at all.
check_watchdog_wsl_exclude() {
  local key="$1.watchdog_wsl_exclude" out="" rc=0 name bad=0
  local -a names=()
  if [[ -n "$2" ]]; then
    check "$key" fail "the exclusion list is set in [defaults] only; a project-level key is never read — remove it"
    return 0
  fi
  out="$(_config_toml get-list "$(config_path)" "$key" 2>/dev/null; rc=$?; printf x; exit "$rc")" || rc=$?
  out="${out%x}"
  [[ -z "$out" ]] || mapfile -t names <<<"${out%$'\n'}"
  for name in ${names[@]+"${names[@]}"}; do
    name="${name%$'\r'}"
    [[ -n "$name" && "$name" != *[[:cntrl:]]* ]] && (( ${#name} <= 64 )) || bad=1
  done
  if (( rc || bad || ${#names[@]} > 32 )); then
    check "$key" fail "must be a list of at most 32 distro names of 1 to 64 characters, with no control character"
  else
    check "$key" ok
  fi
}

# _table_keys <table> — SETTER: TABLE_KEYS, every direct key of the config's
# <table>, one per line, table-typed ones included (list-keys leaves those out,
# list-tables names them). Empty, and no python3 start, for a table the config does
# not hold; each table is read once per run.
declare -A _TABLE_KEYS_READ=()
_table_keys() {
  local t held=0 sub=""
  TABLE_KEYS="${_TABLE_KEYS_READ[$1]-}"
  [[ -z "${_TABLE_KEYS_READ[$1]+x}" ]] || return 0
  if [[ -z "${_CONFIG_TABLES+x}" ]]; then
    _CONFIG_TABLES="$(_config_toml list-tables "$(config_path)" 2>/dev/null)" || _CONFIG_TABLES=""
  fi
  while IFS= read -r t; do
    t="${t%$'\r'}"
    [[ "$t" != "$1" ]] || held=1
    [[ "$t" == "$1".* ]] || continue
    t="${t#"$1".}"
    [[ "$t" == *.* ]] || sub+=$'\n'"$t"
  done <<< "$_CONFIG_TABLES"
  if [[ "$held" -eq 1 ]]; then
    TABLE_KEYS="$(_config_toml list-keys "$(config_path)" "$1" 2>/dev/null)" || TABLE_KEYS=""
    TABLE_KEYS+="$sub"
  fi
  _TABLE_KEYS_READ[$1]="$TABLE_KEYS"
}

# check_watchdog [<project>] (#932): the watchdog's limits in one table, [defaults]
# with no argument (global mode) or [project.<project>]. A key that is absent
# prints nothing. Each present key must be integer seconds in 1..604800 (a quoted
# integer reads like a bare one; a table is refused). watchdog_silent_max_secs is
# [defaults]-only, so a project-level one fails whatever it holds;
# analyze_silent_secs must not exceed the maximum; and any other key starting
# `watchdog_` fails as unknown, so a misspelt limit cannot silently mean the default.
check_watchdog() {
  local project="${1:-}" table k t rc max="" max_rc=""
  if [[ -n "$project" ]]; then table="project.$project"; else table="defaults"; fi
  _table_keys "$table"
  while IFS= read -r k; do
    k="${k%$'\r'}"
    case "$k" in
      watchdog_no_progress_secs|watchdog_telemetry_secs|analyze_silent_secs) ;;
      watchdog_silent_max_secs)
        if [[ -n "$project" ]]; then
          check "$table.$k" fail "the silent-window maximum is set in [defaults] only; a project-level key is never read — remove it"
          continue
        fi ;;
      watchdog_wsl_exclude)
        check_watchdog_wsl_exclude "$table" "$project"
        continue ;;
      watchdog_*)
        check "$table.$k" fail "unknown key; the watchdog's keys are $WATCHDOG_KEYS"
        continue ;;
      *) continue ;;
    esac
    rc=0
    watchdog_read "$table.$k" || rc=$?
    case "$rc" in
      0) ;;
      1) continue ;;
      2) if [[ "$WATCHDOG_RAW" != table ]]; then
           check "$table.$k" fail "must be an integer number of seconds from 1 to $WATCHDOG_SECS_MAX, got '$WATCHDOG_RAW'"
         else
           check "$table.$k" fail "must be an integer number of seconds from 1 to $WATCHDOG_SECS_MAX, got a table"
         fi
         continue ;;
      *) check "$table.$k" fail "could not be read from $(config_path)"
         continue ;;
    esac
    if [[ "$k" == analyze_silent_secs ]]; then
      t="$WATCHDOG_RAW"
      if [[ -z "$max_rc" ]]; then
        max_rc=0
        watchdog_limit watchdog_silent_max_secs || max_rc=$?
        max="$WATCHDOG_LIMIT"
      fi
      # A maximum that cannot be read is the [defaults] row's failure, not this one's.
      if [[ "$max_rc" == 0 ]] && (( 10#$t > 10#$max )); then
        check "$table.$k" fail "$t s exceeds the silent-window maximum of $max s (watchdog_silent_max_secs)"
        continue
      fi
    fi
    check "$table.$k" ok
  done <<< "$TABLE_KEYS"
}

# check_suite_slot [<project>] (#1278): the suite slot's keys, [defaults] with no
# argument (global mode) or [project.<project>], read in one typed read. A key
# that is absent prints nothing. [defaults]: suite_slot_dir must name an existing
# directory by an absolute path (~ expanded) in which a probe file can be created
# and removed (modes are not consulted: drvfs shows 777); suite_slot_wait_secs
# is whole seconds from 0 to 86400; a [defaults] suite_slot fails, since the
# opt-in is per project. A project: suite_slot must be a TOML boolean, and true
# with no [defaults] suite_slot_dir warns that the project never waits; a
# project-level suite_slot_dir or suite_slot_wait_secs fails ([defaults] only).
check_suite_slot() {
  local project="${1:-}" table k probe i
  local -a keys=() kinds=() texts=()
  if [[ -n "$project" ]]; then
    table="project.$project"
    keys=("$table.suite_slot" "$table.suite_slot_dir" "$table.suite_slot_wait_secs" defaults.suite_slot_dir)
  else
    table="defaults"
    keys=(defaults.suite_slot defaults.suite_slot_dir defaults.suite_slot_wait_secs)
  fi
  if ! _suite_slot_read "${keys[@]}"; then
    check "$table.suite_slot*" fail "could not be read from $(config_path): $_SUITE_SLOT_READ_ERR"
    return
  fi
  kinds=("${_SUITE_SLOT_KINDS[@]}") texts=("${_SUITE_SLOT_TEXTS[@]}")
  if [[ -n "$project" ]]; then
    if [[ "${kinds[0]}" != - ]]; then
      _suite_slot_bool_why "${kinds[0]}" "${texts[0]}"
      if [[ -n "$_SUITE_SLOT_WHY" ]]; then
        check "$table.suite_slot" fail "$_SUITE_SLOT_WHY"
      elif [[ "${texts[0]}" == true && "${kinds[3]}" == - ]]; then
        check "$table.suite_slot" warn "suite_slot = true, but [defaults] suite_slot_dir is not set, so this project never waits"
      else
        check "$table.suite_slot" ok
      fi
    fi
    for i in 1 2; do
      [[ "${kinds[$i]}" != - ]] || continue
      k="${keys[$i]}"
      check "$k" fail "[defaults] only; never read here: move it to [defaults]"
    done
    return
  fi
  [[ "${kinds[0]}" == - ]] \
    || check "defaults.suite_slot" fail "refused: the opt-in is per project; set [project.<name>] suite_slot = true instead"
  if [[ "${kinds[1]}" != - ]]; then
    _suite_slot_dir_why "${kinds[1]}" "${texts[1]}"
    if [[ -z "$_SUITE_SLOT_WHY" ]]; then
      probe="${_SUITE_SLOT_PATH%/}/.devagent-doctor-probe.$$.$RANDOM"
      if ! { : >"$probe"; } 2>/dev/null; then
        _SUITE_SLOT_WHY="is not writable: a probe file could not be created in '$_SUITE_SLOT_SHOWN'"
      elif ! rm -f "$probe" 2>/dev/null || [[ -e "$probe" ]]; then
        _SUITE_SLOT_WHY="a probe file could not be removed: $probe"
      fi
    fi
    if [[ -n "$_SUITE_SLOT_WHY" ]]; then
      check "defaults.suite_slot_dir" fail "$_SUITE_SLOT_WHY"
    else
      check "defaults.suite_slot_dir" ok
    fi
  fi
  if [[ "${kinds[2]}" != - ]]; then
    _suite_slot_wait_why "${kinds[2]}" "${texts[2]}"
    if [[ -n "$_SUITE_SLOT_WHY" ]]; then
      check "defaults.suite_slot_wait_secs" fail "$_SUITE_SLOT_WHY"
    else
      check "defaults.suite_slot_wait_secs" ok
    fi
  fi
}

# check_size_bins <devdoc> — #937: validates <devdoc>/size-bins.toml through
# size-bins.sh, so the checker stays the only parser. No file, no line and no
# subprocess; the entry count rides in the label because `check ... ok` drops detail.
check_size_bins() {
  local devdoc="$1" out rc=0
  [[ -e "$devdoc/size-bins.toml" || -L "$devdoc/size-bins.toml" ]] || return 0
  out="$(bash "$PLUGIN_ROOT/scripts/size-bins.sh" check --devdoc "$devdoc" 2>/dev/null)" || rc=$?
  if [[ "$rc" -eq 0 ]]; then
    [[ -z "$out" ]] || check "${out/ ok:/:}" ok
  elif [[ "$rc" -eq 3 ]]; then
    check "size-bins.toml" fail "$out"
  else
    check "size-bins.toml" fail "the size-bins check could not run (exit $rc)"
  fi
}

# check_pothole_ceilings [<project>] (#1359): the pothole layers' size ceilings in
# one table, [paths] with no argument (global mode) or [project.<project>.paths],
# and any written in the table beside it, [defaults] or [project.<project>], where
# most other limits are set and nothing reads these. A key that is valid or not set
# prints nothing. Fails: an invalid value, a key in one of the four tables that does
# not hold it, and a key that looks like a misspelled ceiling.
# A config that is missing or does not parse has its own FAIL row and gets none
# here.
check_pothole_ceilings() {
  local project="${1:-}" table=paths beside=defaults k low rc why
  [[ -z "$project" ]] || table="project.$project.paths" beside="project.$project"
  _table_keys "$beside"
  while IFS= read -r k; do
    k="${k%$'\r'}"
    case "${k,,}" in
      *pothol*max*) check "$beside.$k" fail "never read here: a pothole layer's ceiling is set in [paths] or [project.<name>.paths]" ;;
    esac
  done <<< "$TABLE_KEYS"
  _table_keys "$table"
  while IFS= read -r k; do
    k="${k%$'\r'}" why=""
    case "$k" in
      potholes|potholes_workflow|potholes_domain_nouns) continue ;;
      potholes_max_triggers|potholes_max_bytes)
        [[ -n "$project" ]] || why="never read here: the project layer's ceiling is set in [project.<name>.paths]" ;;
      potholes_workflow_max_triggers|potholes_workflow_max_bytes)
        if [[ -n "$project" ]]; then
          potholes_ceiling_table "$project" workflow
          [[ "$POTHOLES_CEILING_TABLE" == "$table" ]] \
            || why="never read here: this project uses the shared file named in [paths]; set the ceiling there, or name potholes_workflow in this table too"
        elif [[ -z "$(config_get paths.potholes_workflow 2>/dev/null || true)" ]]; then
          why="never read here: [paths] names no potholes_workflow file"
        fi ;;
      *)
        low="${k,,}"
        case "$low" in
          *pothol*|*trigger*|*_max_*|*max_byt*)
            check "$table.$k" fail "unknown key; the ceilings are ${POTHOLES_CEILING_KEYS[0]}, ${POTHOLES_CEILING_KEYS[1]}, ${POTHOLES_CEILING_KEYS[2]} and ${POTHOLES_CEILING_KEYS[3]}" ;;
        esac
        continue ;;
    esac
    if [[ -z "$why" ]]; then
      rc=0; potholes_ceiling_read "$table.$k" || rc=$?
      [[ "$rc" -eq 2 ]] || continue
      why="$POTHOLES_CEILING_RULE $POTHOLES_CEILING_GOT"
    fi
    check "$table.$k" fail "$why"
  done <<< "$TABLE_KEYS"
}

# check_pothole_sizes <project> (#1359): one row per present private pothole layer,
# its triggers and bytes, against the ceiling where one is set. Over is a WARN: the
# ceiling refuses nothing. A path lookup that fails has its own FAIL row already.
check_pothole_sizes() {
  local project="$1" files sizes ly t b f mt label
  files="$(potholes_layer_files "$project" 2>/dev/null)" || return 0
  if ! sizes="$(potholes_layer_sizes "$project")"; then
    while read -r ly f; do
      [[ -z "$ly" || "$ly" == seed ]] || check "potholes register size ($ly layer)" fail "could not be measured"
    done <<< "$files"
    return 0
  fi
  while IFS=$'\t' read -r ly t b f; do
    [[ -n "$ly" ]] || continue
    label="potholes register size ($ly layer)"
    if [[ "$t" == unreadable ]]; then check "$label" fail "$f could not be read"; continue; fi
    potholes_ceiling_max "$project" "$ly" triggers || true
    mt="$POTHOLES_CEILING_MAX"
    potholes_ceiling_max "$project" "$ly" bytes || true
    potholes_ceiling_judge "$t" "$mt" "$b" "$POTHOLES_CEILING_MAX"
    label+=": $POTHOLES_SIZE_TEXT"
    if [[ -n "$POTHOLES_SIZE_OVER" ]]; then
      check "$label" warn "over its ceiling in $POTHOLES_SIZE_OVER: a curation is due (the operator can draft one with /devagent:curate $project --layer $ly)"
    elif [[ -n "$POTHOLES_SIZE_NEAR" ]]; then
      check "$label" warn "$POTHOLES_SIZE_NEAR at 90% or more of the ceiling: plan a curation of $f"
    else
      check "$label" ok
    fi
  done <<< "$sizes"
}

# check_split_thresholds [<project>] — #1318: scope's split_* keys in one table,
# [defaults] with no argument or [project.<project>], through scope-rules.py, so
# scope and doctor share one parser and its messages. A config with no split_ key
# (the skeleton's comments are none) costs no python3.
check_split_thresholds() {
  local cfg out rc=0 state key message
  cfg="$(config_path)"
  grep -q '^[^#]*split_' "$cfg" 2>/dev/null || return 0
  out="$(python3 "$PLUGIN_ROOT/scripts/lib/scope-rules.py" thresholds --config "$cfg" ${1:+--project "$1"} 2>/dev/null)" || rc=$?
  if [[ "$rc" != 0 && "$rc" != 3 ]]; then
    check "split thresholds" fail "the check could not run (exit $rc)"
    return 0
  fi
  while IFS=$'\t' read -r state key message; do
    [[ -z "$state" ]] || check "$key" "$state" "$message"
  done <<< "$out"
}

check_one_project() {
  local project="$1"
  echo "[project: $project]"
  config_is_project "$project" \
    || { check "project block" fail "no [project.$project] in $(config_path)"; return; }

  local src devdoc
  require_field "$project" source_dir;         src="$(expand_tilde "$_FIELD_VALUE")"
  require_field "$project" devdoc_dir;         devdoc="$(expand_tilde "$_FIELD_VALUE")"
  require_field "$project" issue_source.backend
  require_field "$project" issue_source.repo
  require_field "$project" code_source.backend
  check_default_issue_source "$project"
  # #1009: under a trust policy a disk project refuses at every entry point;
  # doctor's trust block is host-level, so the per-project row says it here.
  if [[ "${TRUST_HOST:-0}" == 1 ]] && _trust_disk_project "$project"; then
    check "trust: disk issue backend" fail "$(_trust_detail disk-backend)"
  fi
  if [[ -d "$src" ]]; then
    check "source_dir exists ($src)" ok
  else
    check "source_dir exists ($src)" fail "directory not found"
  fi
  if [[ -d "$devdoc" ]]; then
    check "devdoc_dir exists ($devdoc)" ok
  else
    check "devdoc_dir exists ($devdoc)" fail "directory not found"
  fi

  # State file
  if state_exists "$project"; then
    local mode
    mode="$(stat -c '%a' "$(state_path "$project")")"
    # Mode-first (probe only on mismatch): matches doctor_auth.sh and avoids a
    # probe file on the healthy 600 path.
    if [[ "$mode" == "600" ]]; then
      check "state file ($mode)" ok
    elif ! posix_modes_representable "$(dirname "$(state_path "$project")")"; then
      check "state file ($mode)" skip "filesystem can't represent POSIX modes — verify access control by other means"
    else
      check "state file ($mode)" fail "expected mode 600"
    fi
    # #316: state coherence — an ACTIVE issue whose branch step (8) is DONE but
    # whose recorded branch is empty is the resume-after-cleanup corruption
    # (cleanup GC'd the [context.<issue>] table but left the issue parked; a
    # later bare resume restored defaults, branch=""). Gate on branch-step == x
    # so a fresh issue between pull and branch — where an empty branch is
    # legitimate — is not flagged. Active issue only; the broader last_step vs
    # checklist audit is the state epic's remit.
    local ai ai_dir ai_branch ai_bstep ai_lstep ai_lstep_glyph
    ai="$(state_get "$project" active_issue 2>/dev/null || true)"
    if [[ -n "$ai" && "$ai" != "null" ]]; then
      ai_dir="$(state_get "$project" issue_dir 2>/dev/null || true)"
      ai_branch="$(state_ctx_get "$project" branch "$ai" 2>/dev/null || true)"
      if [[ -n "$ai_dir" && -f "$ai_dir/checklist.md" ]]; then
        ai_bstep="$(checklist_step_state_by_name "$ai_dir/checklist.md" branch 2>/dev/null || true)"
        if [[ -z "$ai_branch" && "$ai_bstep" == "x" ]]; then
          check "state coherence ($ai)" fail "branch step complete but no branch recorded — resume-after-cleanup corruption (#316); re-run /devagent:branch"
        else
          check "state coherence ($ai)" ok
        fi
      fi
      # #329: broader last_step vs checklist cross-check. Each step writes state
      # (last_step_name=X) THEN marks checklist step X — two files, no ordering
      # contract; a crash between leaves state claiming a step the checklist
      # doesn't reflect. last_step_name always names the last COMPLETED step, so
      # a healthy in-progress issue (step N [x], step N+1 [ ]) stays coherent;
      # only the crash-between window diverges. [-] (skipped) counts as done.
      ai_lstep="$(state_ctx_get "$project" last_step_name "$ai" 2>/dev/null || true)"
      if [[ -n "$ai_lstep" && "$ai_lstep" != "null" && -n "$ai_dir" && -f "$ai_dir/checklist.md" ]]; then
        ai_lstep_glyph="$(checklist_step_state_by_name "$ai_dir/checklist.md" "$ai_lstep" 2>/dev/null || true)"
        if [[ "$ai_lstep_glyph" == "x" || "$ai_lstep_glyph" == "-" ]]; then
          check "step coherence ($ai)" ok
        else
          check "step coherence ($ai)" fail "state records last_step_name=$ai_lstep but that checklist step is '${ai_lstep_glyph:-unmarked}' — likely a crash between the state write and the checklist mark (the checklist is authoritative); re-run the step or mark it"
        fi
      fi
    fi
  else
    check "state file" fail "missing — run /devagent:init $project"
  fi

  # Checklist template resolution
  local tpl
  tpl="$(config_get_project_field "$project" checklist_template 2>/dev/null || true)"
  [[ -z "$tpl" ]] && tpl="$(config_get_default checklist_template 2>/dev/null || echo standard)"
  check_template_resolves "$tpl" "$project"

  # #611: the shared workflow pothole register, surfaced per project (a
  # [project.<name>.paths] override may differ from the global [paths] key).
  local wf
  if ! wf="$(potholes_workflow_path "$project")"; then
    check "potholes_workflow register" fail "lookup failed (a relative [paths] potholes_workflow, or an unreadable config) — see above"
  elif [[ -z "$wf" ]]; then
    check "potholes_workflow register: not configured ([paths] potholes_workflow — shared lessons cannot be staged)" ok
  elif [[ -s "$wf" ]]; then
    check "potholes_workflow register: $wf" ok
  else
    check "potholes_workflow register: $wf (absent — bootstrapped by the first --apply)" ok
  fi

  # #613 (redmr): the register FILE contract over each PRESENT devdoc layer — the
  # predicate --apply runs on its temp copy before writing, so a pre-existing
  # violation is a diagnostic here rather than a DEFER at the next closeout's
  # drain (which cleanup only warns about). Absent files are the rows above.
  local pr ly f crc cout
  pr="$(potholes_project_path "$project" 2>/dev/null || true)"
  for ly in workflow project; do
    if [[ "$ly" == workflow ]]; then f="${wf:-}"; else f="$pr"; fi
    [[ -n "$f" && -s "$f" ]] || continue
    if ! type potholes_file_check >/dev/null 2>&1; then
      check "potholes register contract ($ly layer)" fail "predicate potholes_file_check not loaded (scripts/lib/potholes.sh)"
      continue
    fi
    crc=0; cout="$(potholes_file_check "$ly" "$f" 2>&1)" || crc=$?
    if [[ "$crc" -eq 0 ]]; then
      check "potholes register contract ($ly layer): $f" ok
    elif [[ "$crc" -eq 1 ]]; then
      check "potholes register contract ($ly layer)" warn "$(printf '%s' "$cout" | tr '\n' ';') — the next --apply (cleanup's drain) DEFERs on this; fix the quoted line by hand (#613)"
    else
      check "potholes register contract ($ly layer)" fail "$f unreadable — the predicate could not run"
    fi
  done
  check_pothole_sizes "$project"   # #1359

  check_tracker_mapping "$project"
  check_merge_step "$project"
  check_merge_forward "$project" "$src"
  check_preship_delta "$project"   # #1241
  check_watchdog "$project"
  check_split_thresholds "$project"   # #1318
  check_size_bins "$devdoc"     # #937
  check_suite_slot "$project"   # #1278
  check_pothole_ceilings "$project"   # #1359

  # Phase 8 auth hook.
  local hook="$PLUGIN_ROOT/scripts/lib/doctor_auth.sh"
  if [[ -x "$hook" ]]; then
    local issue_backend code_backend backends=()
    issue_backend="$(config_get_project_field "$project" issue_source.backend 2>/dev/null || true)"
    code_backend="$(config_get_project_field "$project"  code_source.backend  2>/dev/null || true)"
    [[ -n "$issue_backend" ]] && backends+=("$issue_backend")
    [[ -n "$code_backend"  ]] && [[ "$code_backend" != "$issue_backend" ]] && backends+=("$code_backend")
    backends+=(ssh)
    local line
    while IFS= read -r line; do
      [[ -z "$line" ]] && continue
      # Lines look like "<key>: <STATUS> <details>" — promote STATUS to our check().
      local label="${line%%:*}" rest="${line#*: }"
      local status="${rest%% *}"
      local detail="${rest#* }"; [[ "$detail" == "$rest" ]] && detail=""
      case "$status" in
        OK)               check "auth/${label}" ok ;;
        SKIP)             check "auth/${label}" skip "${detail:-mode audit skipped (modes unrepresentable)}" ;;
        MISSING)          echo "  INFO auth/${label} — not configured (run /devagent:auth create $project ${label})" ;;
        WARN|ERROR)       check "auth/${label}" fail "${status}${detail:+ — $detail}" ;;
        *)                check "auth/${label}" fail "unparsed: $line" ;;
      esac
    done < <(DEVAGENT_SECRETS_DIR="$(secrets_dir)" "$hook" check "$project" "${backends[@]}")
  fi
}

# trust_doctor_block <caller> (#713): with a trust policy on the host, its
# report as the first global block (ok lines carry their detail in the label,
# since check prints no detail for ok); then any host-level refusal exits 9
# (or 10) before the per-project checks. No policy: [ -e ] / [ -L ] only.
# The [prerequisites] block (#986) follows it, so a host-level refusal on a
# broken python3 exits 9 before that block prints.
trust_doctor_block() {
  local f st label detail
  trust_locate_host || true
  [[ "$TRUST_HOST" == 1 ]] || return 0
  f="$(mktemp)"
  trust_report > "$f"
  while IFS=$'\t' read -r st label detail; do
    if [[ "$st" == ok ]]; then check "$label${detail:+ — $detail}" ok; else check "$label" "$st" "$detail"; fi
  done < "$f"
  rm -f "$f"
  echo
  if (( TRUST_REPORT_RC != 0 )); then "${TRUST_REPORT_REFUSAL[@]}"; fi
}

# check_prereq_jq (#986): jq on PATH is OK. When it is absent, FAIL if anything
# configured needs it — a GitHub/GitLab/Jira issue backend, a GitHub/GitLab code
# backend (the disk, local and custom backends call no jq), or git_guard on (the
# hook parses its input with jq) — else SKIP. An unreadable config is WARN: the
# need cannot be told. git_guard is read with tomllib, a superset of the hook's
# bare-line gate, so it over-approximates and fails closed. [defaults] git_guard
# counts on its own too: with no active project (or one with no [project.*] table)
# the hook falls back to it. The config is read only when jq is absent, so a
# normal host pays no extra python3 spawn.
check_prereq_jq() {
  local projects='' p field v hit=''
  if type -P jq >/dev/null 2>&1; then check "$PREREQ_LABEL_JQ" ok; return 0; fi
  if [[ -f "$(config_path)" ]] && ! projects="$(config_list_projects 2>/dev/null)"; then
    check "$PREREQ_LABEL_JQ" warn "not found on PATH; could not read the config to tell whether anything needs it"
    return 0
  fi
  while IFS= read -r p; do
    [[ -n "$p" ]] || continue
    for field in issue_source.backend issue_source_fork.backend code_source.backend; do
      v="$(config_get_project_field "$p" "$field" 2>/dev/null || true)"; v="${v//$'\r'/}"
      case "$field:${v,,}" in
        issue_source*:jira|*:github|*:gitlab) hit="project $p ($field = $v)"; break 2 ;;
      esac
    done
    if [[ "$(doctor_git_guard_toml "$p")" == true ]]; then hit="project $p (git_guard = true)"; break; fi
  done <<<"${projects//$'\r'/}"
  if [[ -z "$hit" && -f "$(config_path)" ]]; then
    v="$(config_get_default git_guard 2>/dev/null || true)"
    [[ "${v//$'\r'/}" == true ]] && hit='[defaults] git_guard = true'
  fi
  if [[ -n "$hit" ]]; then
    check "$PREREQ_LABEL_JQ" fail "not found on PATH; needed by $hit; $(prereq_remedy jq)"
  else
    check "$PREREQ_LABEL_JQ" skip "not found on PATH; nothing configured needs it (no GitHub, GitLab or Jira backend, git_guard off)"
  fi
}

# doctor_git_guard_toml <project>: git_guard as tomllib reads it — the project's
# value, else [defaults]. A superset of the hook's bare-line gate.
doctor_git_guard_toml() {
  local v
  v="$(config_get_project_field "$1" git_guard 2>/dev/null || true)"; v="${v//$'\r'/}"
  [[ -n "$v" ]] || { v="$(config_get_default git_guard 2>/dev/null || true)"; v="${v//$'\r'/}"; }
  printf '%s' "$v"
}

# doctor_prereq_block (#986): replay the rows prereqs.sh recorded before the
# libraries loaded, stop when python3 is unusable (every later check needs it),
# then add the config-reading jq row. Its git/jq FAILs stay in ERRORS and are
# also counted in PREREQ_ERRORS, which the global-error abort subtracts so the
# per-project checks still run.
PREREQ_ERRORS=0
doctor_prereq_block() {
  local before=$ERRORS
  echo "[prerequisites]"
  prereq_print
  if [[ "$PREREQ_PY_OK" != 1 ]]; then
    echo "$PREREQ_STOP_PYTHON3"
    exit 1
  fi
  check_prereq_jq
  echo
  PREREQ_ERRORS=$((ERRORS - before))
}

# ---- main ----------------------------------------------------------------

doctor_home=$(devagent_home)
echo "home: $doctor_home"
# #1234: clear the hook stamps (hooks/lib/hook-common.sh, THE STAMP RULE), the remedy
# for their documented gap. Before any block that can exit early; silent; the only
# state doctor changes (FR-85).
rm -rf -- "$doctor_home/state/hook-stamps" 2>/dev/null || true
echo
trust_doctor_block "doctor"
doctor_prereq_block

# Global checks
if [[ -f "$(config_path)" ]]; then
  check "config exists" ok
  if python3 "$PLUGIN_ROOT/scripts/lib/_toml.py" validate "$(config_path)" >/dev/null 2>&1; then
    check "config is valid TOML" ok
  else
    check "config is valid TOML" fail "tomllib failed to parse $(config_path)"
  fi
  # #352/#432: report the opt-in git-reflex guard state, but per what the HOOK
  # will ACTUALLY do — never "ON" for a hook that won't fire. tomllib (via
  # config_get_default) accepts any valid-TOML `git_guard = true`, INCLUDING a
  # trailing comment / extra whitespace; the hook's awk gate (git-guard.sh)
  # requires a LITERALLY BARE line. Run the hook's own gate here and reconcile:
  # both-off / both-on → report that state (off is a valid default, never a
  # failure); tomllib-on but gate-off → a silently-disabled guard the operator
  # opted into, which IS a failure (the divergence #432 exists to surface). The
  # gate awk below is byte-identical to the hook's (drift-pinned by a bats canary).
  # #433: resolve per the project doctor was invoked with (a [project.<name>]
  # override wins over [defaults]); no arg → defaults-only. The gate awk below is
  # BYTE-IDENTICAL to the hook's (drift-pinned by a bats canary). The tomllib side
  # mirrors the same project→defaults order so the divergence check compares like
  # for like.
  # An explicit `doctor <project>` arg checks THAT project; with no arg, resolve the
  # active project via the hook's own chain (DEVAGENT_ACTIVE_PROJECT env > pointer) so
  # a bare `doctor` predicts what the hook will do in the active session (#433).
  gproj="${1:-}"
  if [[ -z "$gproj" ]]; then
    gproj="${DEVAGENT_ACTIVE_PROJECT:-}"
    [[ -n "$gproj" ]] || gproj="$(awk -F'"' '/^active_project[[:space:]]*=/{print $2; exit}' \
      "$(dirname "$(config_path)")/state/_active.toml" 2>/dev/null || true)"
  fi
  gtoml="$(doctor_git_guard_toml "$gproj")"
  if awk -v proj="$gproj" '
    /^\[/ {
      in_def  = ($0 == "[defaults]")
      in_proj = (proj != "" && $0 == "[project." proj "]")
    }
    in_proj && /^[[:space:]]*git_guard[[:space:]]*=[[:space:]]*true[[:space:]]*$/  { pv = 1; ps = 1 }
    in_proj && /^[[:space:]]*git_guard[[:space:]]*=[[:space:]]*false[[:space:]]*$/ { pv = 0; ps = 1 }
    in_def  && /^[[:space:]]*git_guard[[:space:]]*=[[:space:]]*true[[:space:]]*$/  { dv = 1 }
    END { exit((ps ? pv : dv) ? 0 : 1) }
  ' "$(config_path)" 2>/dev/null; then
    check "git-reflex guard: ON (blocks reflexive stash/checkout--/restore/clean on a dirty tree)" ok
  elif [[ "$gtoml" == "true" ]]; then
    check "git-reflex guard: OFF despite git_guard=true — the hook's gate needs a LITERALLY BARE line (no trailing comment or extra tokens); the guard will NOT fire. Fix: git_guard = true" fail
  else
    check "git-reflex guard: off (opt-in; set [defaults] or [project.<name>] git_guard = true to enable)" ok
  fi
  # #611: private project names vs the shipped seed — WARN only (the suite
  # canary tests/potholes-seed-canary.bats is the gate, live since #613 curated
  # the seed; a hit here is a seed-curation regression, fixed by PR). The
  # roster is the LIVE config's project keys (private, on the operator's box)
  # minus the public allowlist; a key not in the suite fixture is reported as
  # INFO only — the fixture must never grow a new private name (red-team #611).
  seed="$(potholes_seed_path)"   # via the resolver (#425 canary), never a hand-rolled path
  fx="$PLUGIN_ROOT/tests/fixtures/private-project-names.txt"
  if [[ -f "$seed" && -f "$fx" ]]; then
    pub=" $(potholes_fixture_public "$fx" | tr '\n' ' ') "
    live=(); missing=()
    while IFS= read -r p; do
      [[ -z "$p" ]] && continue
      [[ "${pub,,}" == *" ${p,,} "* ]] && continue
      live+=("$p")
      potholes_fixture_private_names "$fx" | grep -qixF -- "$p" || missing+=("$p")
    done < <(config_list_projects)
    if (( ${#missing[@]} )); then
      echo "  INFO private project(s) checked live only (not in the suite fixture, by design): ${missing[*]}"
    fi
    if ! type potholes_private_name_hits >/dev/null 2>&1; then
      # Issue-316: a missing function must not drive the WARN branch with an empty hit list.
      check "seed carries no private project name" fail "predicate potholes_private_name_hits not loaded (scripts/lib/potholes.sh)"
    elif (( ${#live[@]} )); then
      hrc=0; hits="$(potholes_private_name_hits "$seed" "${live[@]}")" || hrc=$?
      if [[ "$hrc" -eq 0 ]]; then
        check "seed carries no private project name" ok
      elif [[ "$hrc" -eq 1 ]]; then
        check "seed carries no private project name" warn "$(printf '%s' "$hits" | tr '\n' ';') — seed-curation regression (#613): move the line to a devDoc layer by PR"
      else
        check "seed carries no private project name" fail "seed unreadable ($seed) — the predicate could not run"
      fi
    else
      check "seed carries no private project name" ok
    fi
  else
    # FAIL CLOSED (red-team r2): a missing input must never read as "checked".
    check "seed carries no private project name" fail "check did not run — seed ($seed) or fixture ($fx) missing"
  fi
else
  check "config exists" fail "no $(config_path) — run /devagent:init"
fi

if [[ -d "$(secrets_dir)" ]]; then
  if ! posix_modes_representable "$(secrets_dir)"; then
    # secrets_audit would skip-and-pass here; say so visibly rather than
    # printing a bare OK that implies the 700/600 invariant was verified (#289).
    check "secrets dir clean" skip "filesystem can't represent POSIX modes — verify access control by other means"
  elif secrets_audit 2>/dev/null; then
    check "secrets dir clean" ok
  else
    check "secrets dir clean" fail "mode drift — see warnings (re-run secrets_audit)"
  fi
else
  check "secrets dir present" fail "no $(secrets_dir)"
fi

# check_wrapped_runs (#973, warn only): registry entries of unattended runs whose
# wrapper is gone, and entries nothing can use. A pure read: it signals nothing and
# removes nothing. With no entry it starts no process and prints no row.
check_wrapped_runs() {
  local out="" rc=0 kind id a b c d e n=0 max=20 dir any=0 more
  runs_host || return 0
  for dir in "$doctor_home"/state/watchdog/*; do
    if runs_any "$dir"; then any=1; break; fi
  done
  (( any )) || return 0
  out="$(runs_sweep list "$doctor_home/state/watchdog" 2>/dev/null </dev/null)" || rc=$?
  if (( rc )); then
    check "wrapped runs" warn "check did not run (rc $rc)"
    return 0
  fi
  while IFS=$'\t' read -r kind id a b c d e; do
    [[ -n "$kind" ]] || continue
    n=$((n + 1))
    (( n <= max )) || continue
    case "$kind" in
      gone|gone-gitbash)
        more=""
        [[ "$kind" == gone ]] || more=" (a Git Bash run: its WSL part is swept by fire or by the session's next wrapped command; if a distro cannot be scanned, list it in watchdog_wsl_exclude)"
        # list gives a PID only while it is still that very process
        case "$d" in
          -) d="its command has ended" ;;
          none) d="its command's process is not recorded" ;;
          *) d="pid $d is running" ;;
        esac
        check "wrapped run left by session $id" warn "$a $b run $c: $d, log $e; fire for that session, project and issue, or the session's next wrapped command, ends what is left$more" ;;
      *) check "wrapped run entry of session $id" warn "$a cannot be used ($b); nothing will sweep it" ;;
    esac
  done <<<"$out"
  (( n <= max )) || check "wrapped runs" warn "$((n - max)) more not shown"
}

check_transition_env
check_watchdog   # #932: the [defaults] limits
check_split_thresholds   # #1318: the [defaults] thresholds
check_suite_slot   # #1278: the suite slot's [defaults] keys
check_pothole_ceilings   # #1359: the shared pothole layer's [paths] ceilings
check_wrapped_runs   # #973: runs whose wrapper is gone

# #731 (global, warn-only): transcript retention (cleanupPeriodDays) and the
# archive's last-run stamp. The helper is a pure read that prints
# "<label>TAB<detail>" lines; capture then test (Issue-314), never pipe, and a
# helper that did not run says so rather than passing silently.
_ta_rc=0
_ta_out="$(DA_HOME="$(devagent_home)" "$PLUGIN_ROOT/scripts/archive-transcripts.sh" --doctor 2>&1)" || _ta_rc=$?
if (( _ta_rc != 0 )); then
  check "transcript archive" warn "check did not run (rc $_ta_rc)"
else
  while IFS=$'\t' read -r _ta_label _ta_detail; do
    if [[ -n "$_ta_label" ]]; then check "$_ta_label" warn "$_ta_detail"; fi
  done <<< "${_ta_out//$'\r'/}"
fi
unset _ta_rc _ta_out _ta_label _ta_detail

# #541: recommended-plugin check — WARN only, never touches ERRORS.
# Tri-state (Issue-314/243): capture the CLI output, never pipe-under-`!`;
# a CLI failure or empty output is "undetermined", NOT "absent" — no WARN.
if command -v claude >/dev/null 2>&1; then
  # Issue-314: capture; a CLI failure/hang is NOT "absent". timeout guarded:
  # absent coreutils must not turn the whole check into a silent no-op (redmr).
  if command -v timeout >/dev/null 2>&1; then
    plugins="$(timeout 5 claude plugin list 2>/dev/null)" || plugins=""
  else
    plugins="$(claude plugin list 2>/dev/null)" || plugins=""
  fi
  if [[ -z "$plugins" ]]; then
    : # undetermined (CLI errored / empty) — fail closed, no claim either way (Issue-243)
  elif printf '%s\n' "$plugins" | awk '/❯/{f=($0 ~ /superpowers@/)} f && /✔ enabled/{ok=1} END{exit !ok}'; then
    : # present AND enabled — silent. Stanza-scoped (❯-delimited record, header
    # line included), not a fixed -A window: an inserted OR merged line in a
    # future `plugin list` layout must not false-WARN. '✔ enabled' exact:
    # plain 'enabled' would substring-match 'disabled'.
  elif printf '%s\n' "$plugins" | grep -q '❯ superpowers@'; then
    # installed but not enabled — the fix is enable, not a second install;
    # name taken from the actual stanza (any marketplace, redmr finding)
    sp_name="$(printf '%s\n' "$plugins" | grep -o '❯ superpowers@[^[:space:]]*' | head -1 | cut -d' ' -f2)"
    check "superpowers (recommended)" warn "installed but disabled: draft/implement/review use built-in fallbacks — recommended: claude plugin enable ${sp_name}"
  else
    check "superpowers (recommended)" warn "not installed: draft/implement/review use built-in fallbacks — recommended: claude plugin install superpowers@claude-plugins-official"
  fi
fi

echo

if (( ERRORS - PREREQ_ERRORS > 0 )); then
  echo "doctor: aborting per-project checks due to $((ERRORS - PREREQ_ERRORS)) global error(s)"
  exit 1
fi

if [[ $# -ge 1 ]]; then
  check_one_project "$1"
else
  any=0
  while IFS= read -r p; do
    [[ -z "$p" ]] && continue
    check_one_project "$p"
    any=1
  done < <(config_list_projects)
  (( any == 1 )) || { echo "no projects configured"; exit 1; }
  check_capacity
fi

echo
if (( ERRORS == 0 )); then
  echo "OK ($(date -Iseconds))"
  exit 0
else
  echo "FAIL ($ERRORS error(s))"
  exit 1
fi
