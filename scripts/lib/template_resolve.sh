#!/usr/bin/env bash
# scripts/lib/template_resolve.sh — three-layer template resolution.
# Order (per spec §12):
#   1. [project.<name>.paths].<key>  → file path (abs, or relative to devdoc_dir)
#   2. <devdoc>/templates/<key>.md
#   3. <plugin>/templates/<key>.md
#
# #81: self-sources paths/io/config (DEVAGENT_ROOT from BASH_SOURCE, like
# revision.sh) so the resolver works regardless of how the caller is wired —
# template.sh sources only this file, so config_get_project_field / plugin_root
# would otherwise be undefined and every layer would fail (everything MISSING).

: "${DEVAGENT_ROOT:=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)}"
# shellcheck source=/dev/null
source "$DEVAGENT_ROOT/scripts/lib/paths.sh"
# shellcheck source=/dev/null
source "$DEVAGENT_ROOT/scripts/lib/io.sh"
# shellcheck source=/dev/null
source "$DEVAGENT_ROOT/scripts/lib/config.sh"

DEVAGENT_TEMPLATE_KEYS=(
  coding_standards
  commit_template
  mr_template
  issue_template-bug
  issue_template-feature
  issue_template-docs
  issue_template-perf
  issue_template-chore
  epic_template
  redteam_issue_shared
  redteam_issue_light
  redteam_issue_standard
  redteam_issue_full
  redteam_mr
  imPlan_template
  actualWork_template
  lessonsLearned_template
  wbs_template
  statusreport_template
  checklist-standard
  checklist-perf
  checklist-docs-only
  checklist-research
  checklist-oneshot
  checklist-starter
  revision_block
  intent_template
  potholes
)

# ---- #795: template_list's config batch --------------------------------------
# template_list loads ONE batch of config values for its project, read by one
# config_get_many (one python3 spawn) where each key used to cost two config
# reads. The two config readers below, template_project_paths_override and
# template_devdoc_dir, replay from it through _template_cfg_field and
# _template_cfg_global_path, and only while it is loaded: _potholes_memo reaches
# it through those same two readers, unchanged. The reads sit BELOW the test
# seams (TEMPLATE_PATHS_OVERRIDE_<key>, DEVAGENT_TEST_DEVDOC), which keep their
# precedence.
#   _TEMPLATE_BATCH_PROJECT     the project it is loaded for; "" = no batch
#   _TEMPLATE_BATCH_RC[k]       dotted key -> the delegate's rc (assoc)
#   _TEMPLATE_BATCH_VAL[k]      dotted key -> its stdout as $( ) captures it (assoc)
#   _TEMPLATE_BATCH_DEVDOC      template_devdoc_dir <project>, computed at load
#   _TEMPLATE_BATCH_PLUGIN_DIR  template_plugin_dir, computed at load
# Only template_list loads it, and it clears it on every return path. The
# globals are declared at the END of this file, after potholes.sh's bash-version
# gate (see there).

_template_batch_clear() {
  _TEMPLATE_BATCH_RC=() _TEMPLATE_BATCH_VAL=()
  _TEMPLATE_BATCH_PROJECT="" _TEMPLATE_BATCH_DEVDOC="" _TEMPLATE_BATCH_PLUGIN_DIR=""
}

# _template_batch_load <project> — SETTER: call it bare, never inside $( … )
# (register Issue-282/120). Clears the batch; with a project, loads every key
# template_list reads: devdoc_dir, paths.<key> for each DEVAGENT_TEMPLATE_KEYS
# entry, paths.potholes_workflow, and the global [paths].potholes_workflow.
# Values are tilde-expanded where the delegate expands them: every project
# field config_get_project_field expands (_config_field_is_path), and the
# global path, which config_get_global_path always expands.
_template_batch_load() {
  local p="$1" k v
  local -a keys=()
  _template_batch_clear
  [ -n "${p}" ] || return 0
  keys=("project.${p}.devdoc_dir")
  for k in "${DEVAGENT_TEMPLATE_KEYS[@]}"; do keys+=("project.${p}.paths.${k}"); done
  keys+=("project.${p}.paths.potholes_workflow" "paths.potholes_workflow")
  config_get_many "${keys[@]}"
  for k in "${keys[@]}"; do
    _TEMPLATE_BATCH_RC["$k"]="${CONFIG_MANY_RCS["$k"]}"
    v="${CONFIG_MANY_VALUES["$k"]}"
    if [ "${v:0:1}" = "~" ]; then
      case "$k" in
        "project.${p}."*) _config_field_is_path "${k#"project.${p}."}" && v="$(expand_tilde "$v")" ;;
        *) v="$(expand_tilde "$v")" ;;
      esac
    fi
    _TEMPLATE_BATCH_VAL["$k"]="$v"
  done
  _TEMPLATE_BATCH_PROJECT="${p}"
  _TEMPLATE_BATCH_DEVDOC="$(template_devdoc_dir "${p}")"
  _TEMPLATE_BATCH_PLUGIN_DIR="$(template_plugin_dir)"
}

# _template_cfg_field <project> <field> — config_get_project_field <project>
# <field>: its rc and stdout, replayed from the batch when it is loaded for
# <project> and holds the key; any miss calls the delegate itself.
_template_cfg_field() {
  local k="project.$1.$2"
  if [ -n "${_TEMPLATE_BATCH_PROJECT}" ] && [ "${_TEMPLATE_BATCH_PROJECT}" = "$1" ] \
     && [ -n "${_TEMPLATE_BATCH_RC["$k"]+set}" ]; then
    [ "${_TEMPLATE_BATCH_RC["$k"]}" -eq 0 ] || return "${_TEMPLATE_BATCH_RC["$k"]}"
    printf '%s\n' "${_TEMPLATE_BATCH_VAL["$k"]}"
    return 0
  fi
  config_get_project_field "$1" "$2"
}

# _template_cfg_global_path <key> — config_get_global_path <key>, replayed from
# the batch when one is loaded and holds paths.<key> (the global table is the
# same for every project); any miss calls the delegate itself.
_template_cfg_global_path() {
  local k="paths.$1"
  if [ -n "${_TEMPLATE_BATCH_PROJECT}" ] && [ -n "${_TEMPLATE_BATCH_RC["$k"]+set}" ]; then
    [ "${_TEMPLATE_BATCH_RC["$k"]}" -eq 0 ] || return "${_TEMPLATE_BATCH_RC["$k"]}"
    printf '%s\n' "${_TEMPLATE_BATCH_VAL["$k"]}"
    return 0
  fi
  config_get_global_path "$1"
}

# template_project_paths_override <project> <key>
# Returns the path from [project.<P>.paths].<key>, or empty. Absolute paths are
# used directly; relative paths are taken under the project's devdoc_dir (mirrors
# artifact.sh:21). Tests can short-circuit via TEMPLATE_PATHS_OVERRIDE_<key>.
template_project_paths_override() {
  local project="$1" key="$2"
  local env_name="TEMPLATE_PATHS_OVERRIDE_${key//-/_}"
  if [ -n "${!env_name:-}" ]; then
    printf '%s\n' "${!env_name}"
    return 0
  fi
  local override
  override="$(_template_cfg_field "${project}" "paths.${key}" 2>/dev/null || true)"
  # #611: the global [paths] table is a fallback for potholes_workflow ONLY
  # (gating keeps the other keys off a second python3 spawn per resolve —
  # measured 0.027 s each). rc is DISCRIMINATED, never `|| true`: 1 = absent
  # (fine), anything else (127 = function not in this source-set, 2 = bad
  # TOML) dies rather than silently dropping the rung (register Issue-316).
  if [ -z "${override}" ] && [ "${key}" = potholes_workflow ]; then
    local _grc=0
    override="$(_template_cfg_global_path "${key}" 2>/dev/null)" || _grc=$?
    [ "${_grc}" -le 1 ] || die "template_project_paths_override: global [paths].${key} lookup failed (rc ${_grc}: $([ -f "$(config_path)" ] && echo 'config unreadable/invalid TOML' || echo 'config file missing'))"
    if [ -n "${override}" ] && [ "${override#/}" = "${override}" ]; then
      die "template_project_paths_override: [paths].${key} must be an ABSOLUTE path (got '${override}') — a relative global path would name a different file per project"
    fi
  fi
  [ -n "${override}" ] || return 0
  if [ "${override#/}" != "${override}" ]; then
    printf '%s\n' "${override}"           # absolute
  else
    local devdoc
    devdoc="$(template_devdoc_dir "${project}")"
    [ -n "${devdoc}" ] && printf '%s/%s\n' "${devdoc%/}" "${override}"
  fi
}

template_devdoc_dir() {
  local project="$1"
  if [ -n "${DEVAGENT_TEST_DEVDOC:-}" ]; then
    printf '%s\n' "${DEVAGENT_TEST_DEVDOC}"; return 0
  fi
  _template_cfg_field "${project}" "devdoc_dir" 2>/dev/null || true
}

# template_plugin_dir — plugin template dir. #81: derive from plugin_root
# (BASH_SOURCE-based) so it works in prod; keep the env override for tests.
template_plugin_dir() {
  printf '%s\n' "${DEVAGENT_PLUGIN_TEMPLATES:-$(plugin_root)/templates}"
}

# template_resolve <project> <key>
# Prints:
#   path=<absolute path>
#   layer=<project|devdoc|plugin>
# Returns 1 if no layer satisfies.
template_resolve() {
  local project="$1" key="$2"
  local path

  path="$(template_project_paths_override "${project}" "${key}")" \
    || die "template_resolve: paths override lookup for '${key}' failed — see above"   # #611: a die inside \$( ) only exits the subshell
  if [ -n "${path}" ]; then
    if [ -f "${path}" ]; then
      printf 'path=%s\nlayer=project\n' "${path}"
      return 0
    fi
    # #341: configured override present but file missing — warn (naming the dead
    # path), then fall through. Blind spot: a RELATIVE override with devdoc_dir
    # unset collapses to empty in template_project_paths_override, so it reaches
    # here as "no override" and is not warned (devdoc_dir is effectively always
    # configured; artifact.sh's inline warn covers that corner).
    warn "template_resolve: configured override for '${key}' not found: ${path} (falling through to defaults)"
  fi

  # #795: while template_list's batch is loaded for this project, the devdoc
  # and plugin dirs were computed once at load, through these same two
  # functions (so DEVAGENT_TEST_DEVDOC and DEVAGENT_PLUGIN_TEMPLATES still
  # win); each costs a subshell per key otherwise.
  local devdoc plugin_dir batch=0
  if [ -n "${_TEMPLATE_BATCH_PROJECT}" ] && [ "${_TEMPLATE_BATCH_PROJECT}" = "${project}" ]; then
    batch=1
  fi
  if [ "${batch}" -eq 1 ]; then
    devdoc="${_TEMPLATE_BATCH_DEVDOC}"
  else
    devdoc="$(template_devdoc_dir "${project}")"
  fi
  if [ -n "${devdoc}" ]; then
    path="${devdoc%/}/templates/${key}.md"
    if [ -f "${path}" ]; then
      printf 'path=%s\nlayer=devdoc\n' "${path}"
      return 0
    fi
  fi

  if [ "${batch}" -eq 1 ]; then
    plugin_dir="${_TEMPLATE_BATCH_PLUGIN_DIR}"
  else
    plugin_dir="$(template_plugin_dir)"
  fi
  path="${plugin_dir}/${key}.md"
  if [ -f "${path}" ]; then
    printf 'path=%s\nlayer=plugin\n' "${path}"
    return 0
  fi

  return 1
}

# template_list <project> — table of all known keys + resolved layer. #795:
# every config read the rows make is answered from one batch (one python3
# spawn), cleared on every return path, the ERROR row's included.
template_list() {
  _template_batch_load "$1"
  local rc=0
  _template_list_rows "$1" || rc=$?
  _template_batch_clear
  return "$rc"
}

_template_list_rows() {
  local project="$1"
  local key out
  printf '%-32s %-8s %s\n' "KEY" "LAYER" "PATH"
  for key in "${DEVAGENT_TEMPLATE_KEYS[@]}"; do
    if out="$(template_resolve "${project}" "${key}")"; then
      local p l
      # #795: parameter expansion, not two sed pipelines (forks per key). The
      # same as `sed -n 's/^path=//p'` / `'s/^layer=//p'` on template_resolve's
      # two lines for any path that does not itself hold a newline followed by
      # "layer=" (accepted: no template path does). template_show keeps sed.
      p="${out#path=}"; p="${p%%$'\n'*}"
      l="${out##*$'\n'layer=}"
      printf '%-32s layer=%-7s %s\n' "${key}" "${l}" "${p}"
    else
      printf '%-32s layer=%-7s %s\n' "${key}" "MISSING" "(none)"
    fi
  done
  # #611: the workflow register has no plugin fallback, so it is not a KEYS
  # member (it would print MISSING on every project) — its own row kind.
  local w
  if ! w="$(potholes_workflow_path "${project}")"; then
    printf '%-32s layer=%-7s %s\n' potholes_workflow ERROR "(lookup failed — see stderr; a relative [paths] potholes_workflow or an unreadable config)"
    return 1
  fi
  if [ -z "${w}" ]; then
    printf '%-32s layer=%-7s %s\n' potholes_workflow unset "(not configured — [paths] potholes_workflow)"
  elif [ -s "${w}" ]; then
    printf '%-32s layer=%-7s %s\n' potholes_workflow workflow "${w}"
  else
    printf '%-32s layer=%-7s %s\n' potholes_workflow absent "${w} (bootstrapped by the first --apply)"
  fi
}

# template_show <project> <key> — print resolved layer banner + file contents.
template_show() {
  local project="$1" key="$2"
  local out p l
  # #611: the register is a UNION of layers; one layer → today's form, below.
  if [ "${key}" = potholes ] && potholes_show_union "${project}"; then return 0; fi
  if ! out="$(template_resolve "${project}" "${key}")"; then
    printf 'template_show: no template found for key: %s\n' "${key}" >&2
    return 1
  fi
  p="$(printf '%s\n' "${out}" | sed -n 's/^path=//p')"
  l="$(printf '%s\n' "${out}" | sed -n 's/^layer=//p')"
  printf '# === template %s (layer=%s) ===\n' "${key}" "${l}"
  printf '# source: %s\n\n' "${p}"
  cat "${p}"
}

# #611: layer helpers for the potholes register (need the functions above).
# shellcheck source=/dev/null
source "$DEVAGENT_ROOT/scripts/lib/potholes.sh"

# #795: template_list's batch globals. Declared only here, AFTER potholes.sh's
# bash >= 4.4 gate, so an old bash meets that gate's named message rather than
# `declare: -g: invalid option`. -g keeps them global when this lib is sourced
# inside a function (the bats legs). An assoc array cannot be exported, and the
# scalars are reset here, so an inherited value is never consulted (register
# Issue-570).
declare -gA _TEMPLATE_BATCH_RC=() _TEMPLATE_BATCH_VAL=()
declare -g _TEMPLATE_BATCH_PROJECT="" _TEMPLATE_BATCH_DEVDOC="" _TEMPLATE_BATCH_PLUGIN_DIR=""
