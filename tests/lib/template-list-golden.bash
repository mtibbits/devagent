# tests/lib/template-list-golden.bash — #795: the `template.sh list` golden.
#
# template_list_golden_run <repo> <root> <out>
#   Truncates <out>, then for each scenario below builds a fixture under
#   <root>/<scenario> (call it T), runs `bash <repo>/scripts/template.sh
#   --project tlp list` against it, and appends one framed block to <out>:
#     == <scenario> rc=<N>
#     --- stdout
#     <stdout>
#     --- stderr
#     <stderr>
#   Every run is scrubbed of the test-only seams (DEVAGENT_ROOT,
#   DEVAGENT_TEST_DEVDOC, DEVAGENT_REPO_ROOT, DEVAGENT_ACTIVE_PROJECT,
#   DEVAGENT_PLUGIN_TEMPLATES and every TEMPLATE_PATHS_OVERRIDE_*), so each
#   value is read through the DA_HOME=T config, with HOME=T/home. Only the
#   `absent` scenario sets DEVAGENT_PLUGIN_TEMPLATES, to its own stub dir.
#   T becomes <TMP> and the repo root <PLUGIN>, by bash parameter expansion
#   (python's argv is MSYS-converted in Git Bash, so a python substitution of a
#   /tmp/… prefix matches nothing), longer prefix first, so the golden holds no
#   machine path.
#   rc 0 written; rc 1 a machine path (<root> or the repo root) survived the
#   substitution; rc 2 usage.
#
# Scenarios (row kinds pinned):
#   workflow    absolute, relative (under devdoc_dir), dead (stderr warning) and
#               tilde paths overrides; a devdoc-layer key; plugin-layer keys;
#               potholes_workflow layer=workflow
#   absent      a stub plugin dir (MISSING rows), and a tilde global
#               [paths] potholes_workflow naming no file: layer=absent
#   unset       devdoc_dir only: layer=unset
#   reldevdoc   a relative override with no devdoc_dir: template_resolve dies
#               inside list's $( ), so the row is MISSING and the list goes on
#   relative    a relative global potholes_workflow: ERROR row, rc 1
#   unreadable  a broken table header: plugin rows, ERROR row, rc 1
#   noconfig    no config.toml: plugin rows, ERROR row, rc 1
#
# Regenerate tests/fixtures/template-list/golden.txt (in WSL or Linux, from the
# repo root) ONLY for a DEVAGENT_TEMPLATE_KEYS change or a change to the set of
# plugin templates/<key>.md files — never to bless an output change:
#   bash -c '. tests/lib/template-list-golden.bash; template_list_golden_run "$PWD" "$(mktemp -d)" tests/fixtures/template-list/golden.txt'

_tlg_fixture() {   # <T> <scenario> — write the scenario's fixture under T
  local T="$1" s="$2"
  mkdir -p "$T/home" "$T/devdoc/templates" || return 2
  printf '# epic (devdoc layer)\n' > "$T/devdoc/templates/epic_template.md"
  case "$s" in
    workflow|absent)
      mkdir -p "$T/abs" "$T/devdoc/rel" "$T/home/tilde"
      printf '# coding standards (absolute override)\n' > "$T/abs/coding_standards.md"
      printf '# commit (relative override)\n' > "$T/devdoc/rel/commit.md"
      printf '# imPlan (tilde override)\n' > "$T/home/tilde/imPlan_template.md"
      {
        printf '[project.tlp]\ndevdoc_dir = "%s/devdoc"\n\n' "$T"
        printf '[project.tlp.paths]\n'
        printf 'coding_standards = "%s/abs/coding_standards.md"\n' "$T"
        printf 'commit_template = "rel/commit.md"\n'
        printf 'mr_template = "%s/missing/mr_template.md"\n' "$T"
        printf 'imPlan_template = "~/tilde/imPlan_template.md"\n'
      } > "$T/config.toml"
      if [ "$s" = workflow ]; then
        printf '# WF\n' > "$T/wf.md"
        printf 'potholes_workflow = "%s/wf.md"\n' "$T" >> "$T/config.toml"
      else
        mkdir -p "$T/plugin"
        printf '# mr (stub plugin layer)\n' > "$T/plugin/mr_template.md"
        printf '# potholes (stub plugin layer)\n' > "$T/plugin/potholes.md"
        printf '\n[paths]\npotholes_workflow = "~/absent-wf.md"\n' >> "$T/config.toml"
      fi ;;
    unset)
      printf '[project.tlp]\ndevdoc_dir = "%s/devdoc"\n' "$T" > "$T/config.toml" ;;
    reldevdoc)
      printf '[project.tlp.paths]\ncoding_standards = "rel/cs.md"\n' > "$T/config.toml" ;;
    relative)
      printf '[project.tlp]\ndevdoc_dir = "%s/devdoc"\n\n[paths]\npotholes_workflow = "rel/wf.md"\n' "$T" > "$T/config.toml" ;;
    unreadable)
      printf '[project.tlp\ndevdoc_dir = "%s/devdoc"\n' "$T" > "$T/config.toml" ;;
    noconfig) : ;;
    *) return 2 ;;
  esac
}

_tlg_subst() {   # <file> <T> <plugin> — print <file> with T → <TMP>, plugin → <PLUGIN>
  local s="" a="$2" b="$3"
  IFS= read -r -d '' s < "$1" || true
  if [ "${#a}" -ge "${#b}" ]; then
    s="${s//"$a"/<TMP>}"; s="${s//"$b"/<PLUGIN>}"
  else
    s="${s//"$b"/<PLUGIN>}"; s="${s//"$a"/<TMP>}"
  fi
  printf '%s' "$s"
}

template_list_golden_run() {
  local repo="${1:-}" root="${2:-}" out="${3:-}" plugin s T rc n
  local -a unset_args
  if [ -z "$repo" ] || [ -z "$root" ] || [ -z "$out" ]; then
    echo "template_list_golden_run: <repo> <root> <out> required" >&2
    return 2
  fi
  plugin="$(cd "$repo" && pwd)" || return 2
  root="$(mkdir -p "$root" && cd "$root" && pwd)" || return 2
  unset_args=(-u DEVAGENT_ROOT -u DEVAGENT_TEST_DEVDOC -u DEVAGENT_REPO_ROOT
              -u DEVAGENT_ACTIVE_PROJECT -u DEVAGENT_PLUGIN_TEMPLATES)
  for n in $(compgen -e TEMPLATE_PATHS_OVERRIDE_); do unset_args+=(-u "$n"); done
  : > "$out" || return 2
  for s in workflow absent unset reldevdoc relative unreadable noconfig; do
    T="$root/$s"
    _tlg_fixture "$T" "$s" || return 2
    local -a seam=()
    [ "$s" = absent ] && seam=("DEVAGENT_PLUGIN_TEMPLATES=$T/plugin")
    rc=0
    env "${unset_args[@]}" DA_HOME="$T" HOME="$T/home" "${seam[@]}" \
      bash "$plugin/scripts/template.sh" --project tlp list \
      > "$T.stdout" 2> "$T.stderr" < /dev/null || rc=$?
    {
      printf '== %s rc=%s\n--- stdout\n' "$s" "$rc"
      _tlg_subst "$T.stdout" "$T" "$plugin"
      printf -- '--- stderr\n'
      _tlg_subst "$T.stderr" "$T" "$plugin"
    } >> "$out"
  done
  s=""
  IFS= read -r -d '' s < "$out" || true
  case "$s" in
    *"$root"*|*"$plugin"*)
      echo "template_list_golden_run: a machine path survived the substitution in $out" >&2
      return 1 ;;
  esac
  return 0
}
