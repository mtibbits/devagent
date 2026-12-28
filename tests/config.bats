#!/usr/bin/env bats

bats_require_minimum_version 1.5.0   # #803: run --separate-stderr for wbs_order_config

load 'lib/bats-helpers'

setup() {
  setup_tmp_devagent_home
  install_fixture_config config-twoproject.toml
  source "$PLUGIN_ROOT/scripts/lib/paths.sh"
  source "$PLUGIN_ROOT/scripts/lib/io.sh"
  source "$PLUGIN_ROOT/scripts/lib/config.sh"
}

teardown() { teardown_tmp_devagent_home; }

@test "config_load passes on a good file" {
  run config_load
  [ "$status" -eq 0 ]
}

@test "config_load dies on a missing file" {
  rm "$DA_HOME/config.toml"
  run config_load
  [ "$status" -ne 0 ]
}

@test "config_get reads a default" {
  run config_get defaults.checklist_template
  [ "$status" -eq 0 ]
  [ "$output" = "standard" ]
}

@test "config_get_project_field reads a nested field" {
  run config_get_project_field volk issue_source.repo
  [ "$status" -eq 0 ]
  [ "$output" = "gnuradio/volk" ]
}

@test "config_list_projects lists both" {
  run config_list_projects
  [ "$status" -eq 0 ]
  [[ "$output" == *"volk"* ]]
  [[ "$output" == *"toy"*  ]]
}

@test "config_is_project true/false" {
  run config_is_project volk
  [ "$status" -eq 0 ]
  run config_is_project nope
  [ "$status" -ne 0 ]
}

@test "config_active_project dies on multi-project file" {
  run config_active_project
  [ "$status" -ne 0 ]
}

@test "config_active_project echoes the one project on single-project file" {
  install_fixture_config config-onproject.toml
  run config_active_project
  [ "$status" -eq 0 ]
  [ "$output" = "volk" ]
}

@test "config_require_project lists projects and suggests init on unknown" {
  run config_require_project nonexistent
  [ "$status" -eq 1 ]
  [[ "$output" == *"not found in config.toml"* ]]
  [[ "$output" == *"configured projects:"* ]]
  [[ "$output" == *"/devagent:init nonexistent"* ]]
}

@test "config_require_project says 'did you mean' with one configured project" {
  install_fixture_config config-onproject.toml
  run config_require_project typo
  [ "$status" -eq 1 ]
  [[ "$output" == *"did you mean 'volk'"* ]]
}

@test "config_require_project returns 0 for a known project" {
  run config_require_project volk
  [ "$status" -eq 0 ]
}

# --- #82: tilde expansion ---------------------------------------------------

@test "expand_tilde: ~/x -> \$HOME/x [#82]" {
  run expand_tilde '~/x'
  [ "$output" = "$HOME/x" ]
}
@test "expand_tilde: bare ~ -> \$HOME [#82]" {
  run expand_tilde '~'
  [ "$output" = "$HOME" ]
}
@test "expand_tilde: ~root/x -> root's passwd home + /x (not \${HOME}root) [#82]" {
  local rh; rh="$(getent passwd root | cut -d: -f6)"
  run expand_tilde '~root/x'
  [ "$output" = "${rh}/x" ]
}
@test "expand_tilde: unknown user left untouched, never mangled [#82]" {
  run expand_tilde '~no_such_user_zzq/x'
  [ "$output" = '~no_such_user_zzq/x' ]
}
@test "expand_tilde: absolute path untouched [#82]" {
  run expand_tilde '/a/b'
  [ "$output" = '/a/b' ]
}
@test "expand_tilde: mid-string tilde untouched (only leading) [#82]" {
  run expand_tilde '/a/~b'
  [ "$output" = '/a/~b' ]
}

@test "config_get_project_field expands ~ in a path field (devdoc_dir) [#82]" {
  run config_get_project_field volk devdoc_dir
  [ "$status" -eq 0 ]
  [ "$output" = "$HOME/src/devDoc/volk" ]   # fixture has '~/src/devDoc/volk'
}
@test "config_get_project_field expands ~ in source_dir too [#82]" {
  run config_get_project_field volk source_dir
  [ "$status" -eq 0 ]
  [ "$output" = "$HOME/src/volk" ]
}
@test "config_get_project_field does NOT expand a non-path field [#82]" {
  run config_get_project_field volk default_baseline
  [ "$status" -eq 0 ]
  [ "$output" = "origin/main" ]             # git ref, untouched
}

# --- #664: config_get_project_field_each (C2) --------------------------------
# Every array C2 sets must equal what config_get_project_field yields per
# project, in config_list_projects' order (empty names dropped), computed in a
# SEPARATE process. Both sides print records `rc<TAB>name<TAB>value`, the value
# as `$( … )` captures it ("" unless rc 0), after an `rc=<n>` line.
_each_drivers() {
  local libs=". '$PLUGIN_ROOT/scripts/lib/paths.sh'; . '$PLUGIN_ROOT/scripts/lib/io.sh'; . '$PLUGIN_ROOT/scripts/lib/config.sh'"
  cat > "$BATS_TEST_TMPDIR/each.sh" <<EOF
$libs
type config_get_project_field_each >/dev/null 2>&1 || { echo "config_get_project_field_each is not defined" >&2; exit 99; }
config_get_project_field_each "\$1"; rc=\$?
printf 'rc=%s\n' "\$rc"
for i in "\${!CONFIG_EACH_NAMES[@]}"; do
  printf '%s\t%s\t%s\n' "\${CONFIG_EACH_RCS[\$i]}" "\${CONFIG_EACH_NAMES[\$i]}" "\${CONFIG_EACH_VALUES[\$i]}"
done
[ "\$rc" -eq 0 ] || printf 'err=%s\n' "\$CONFIG_EACH_ERR"
EOF
  cat > "$BATS_TEST_TMPDIR/ref.sh" <<EOF
$libs
printf 'rc=0\n'
config_list_projects | while IFS= read -r p; do
  [ -n "\$p" ] || continue
  rc=0; v="\$(config_get_project_field "\$p" "\$1" 2>/dev/null)" || rc=\$?
  [ "\$rc" -eq 0 ] || v=""
  printf '%s\t%s\t%s\n' "\$rc" "\$p" "\$v"
done
EOF
}
# _each_eq <field> — C2's dump (python3 spawn log first on PATH) equals the reference
_each_eq() {
  _each_drivers
  : > "$BATS_TEST_TMPDIR/py.log"
  PATH="$BATS_TEST_TMPDIR/shim:$PATH" bash "$BATS_TEST_TMPDIR/each.sh" "$1" \
    > "$BATS_TEST_TMPDIR/each.out" 2> "$BATS_TEST_TMPDIR/each.err"
  bash "$BATS_TEST_TMPDIR/ref.sh" "$1" > "$BATS_TEST_TMPDIR/ref.out"
  cmp "$BATS_TEST_TMPDIR/each.out" "$BATS_TEST_TMPDIR/ref.out" \
    || { echo "--- each"; cat -A "$BATS_TEST_TMPDIR/each.out"; cat "$BATS_TEST_TMPDIR/each.err"; echo "--- reference"; cat -A "$BATS_TEST_TMPDIR/ref.out"; false; }
}
_each_shim() {
  . "$PLUGIN_ROOT/tests/lib/python3-spawn-log.bash"
  python3_spawn_log_install "$BATS_TEST_TMPDIR/shim" "$BATS_TEST_TMPDIR/py.log"
}
# _each_one_get_each — the C2 call made exactly one python3 spawn, a get-each
_each_one_get_each() {
  [ "$(grep -c '^py' "$BATS_TEST_TMPDIR/py.log")" -eq 1 ] || { cat "$BATS_TEST_TMPDIR/py.log"; false; }
  [ "$(awk -F'\t' '$1 == "py" {print $3}' "$BATS_TEST_TMPDIR/py.log")" = get-each ]
}

@test "each: arrays equal per-project config_get_project_field reads on the edge fixture: names, order, rc, bytes (#664)" {
  type config_get_project_field_each
  cat > "$DA_HOME/config.toml" <<'EOF'
["project.x"]
source_dir = "/phantom"

[project.abs]
source_dir = "/abs/path"
[project.drive]
source_dir = "c:/src/drive"
[project.space]
source_dir = "/a b/c"
[project.uni]
source_dir = "/srv/ünï/ß"
[project.bs]
source_dir = 'C:\src\bs'
[project.tilde]
source_dir = "~"
[project.tildex]
source_dir = "~/x"
[project.tildeu]
source_dir = "~nosuchuser664/x"
[project.empty]
source_dir = ""
[project.missing]
devdoc_dir = "/d"
[project.int]
source_dir = 5
[project.bool]
source_dir = true
[project.tv.source_dir]
a = 1
[project.share1]
source_dir = "/shared"
[project.share2]
source_dir = "/shared"
[project.subonly.permissions]
x = true
[project."a.b"]
source_dir = "/dotted"
[project.""]
source_dir = "/empty-name"
EOF
  _each_shim
  _each_eq source_dir
  _each_one_get_each
  # the fixture's rows are all there, the phantom x first (document order)
  [ "$(sed -n 2p "$BATS_TEST_TMPDIR/each.out")" = $'1\tx\t' ]
  [ "$(grep -c $'\t' "$BATS_TEST_TMPDIR/each.out")" -eq 17 ]
  grep -qx $'0\ttildex\t'"$HOME"'/x' "$BATS_TEST_TMPDIR/each.out"
}

@test "each: a dotted field (paths.x) equals per-project config_get_project_field reads (#664)" {
  type config_get_project_field_each
  printf '[project.a.paths]\nx = "~/p"\n[project.b]\nsource_dir = "/b"\n' > "$DA_HOME/config.toml"
  _each_shim
  _each_eq paths.x
  _each_one_get_each
  grep -qx $'0\ta\t'"$HOME"'/p' "$BATS_TEST_TMPDIR/each.out"
  grep -qx $'1\tb\t' "$BATS_TEST_TMPDIR/each.out"
}

@test "each: one python3 spawn on a valid config (#664)" {
  type config_get_project_field_each
  _each_shim
  _each_eq source_dir
  _each_one_get_each
  [ "$(grep -c $'\t' "$BATS_TEST_TMPDIR/each.out")" -eq 2 ]
}

@test "each: a get-each failure other than rc 2 warns the fallback line once and still equals the reference (#664)" {
  type config_get_project_field_each
  local real
  real="$(command -v python3)"
  mkdir -p "$BATS_TEST_TMPDIR/shim"
  # a python3 that fails get-each (rc 1) and runs every other verb for real
  cat > "$BATS_TEST_TMPDIR/shim/python3" <<EOF
#!/usr/bin/env bash
[ "\${2:-}" = get-each ] && exit 1
exec '$real' "\$@"
EOF
  chmod +x "$BATS_TEST_TMPDIR/shim/python3"
  _each_eq source_dir
  run grep -c 'WARNING: config_get_project_field_each: get-each failed (rc 1); falling back to per-project reads$' "$BATS_TEST_TMPDIR/each.err"
  [ "$output" -eq 1 ]
  [ "$(grep -c . "$BATS_TEST_TMPDIR/each.err")" -eq 1 ]
}

@test "each: TAB-in-name and line-break table path configs take the reference path; LF, CR and CR-tail values do not; all equal the reference (#664, #1199)" {
  type config_get_project_field_each
  printf '[project.ok]\nsource_dir = "/ok"\n[project."a\\tb"]\nsource_dir = "/t"\n' > "$DA_HOME/config.toml"
  _each_shim
  _each_eq source_dir
  grep -q $'^py\t[^\t]*\tlist-tables\t' "$BATS_TEST_TMPDIR/py.log"   # the reference path ran
  grep -q 'get-each failed (rc 3)' "$BATS_TEST_TMPDIR/each.err"
  # #1199: LF and CR values ride get-each's E record (one spawn, no warning); a
  # value whose text ends in CR once trailing LFs go is read per key (one get),
  # because $( … ) captures it differently by platform
  printf '[project.ok]\nsource_dir = "/ok"\n[project.l]\nsource_dir = "a\\nb\\n"\n[project.c]\nsource_dir = "a\\rb"\n' > "$DA_HOME/config.toml"
  _each_eq source_dir
  _each_one_get_each
  [ ! -s "$BATS_TEST_TMPDIR/each.err" ] || { cat "$BATS_TEST_TMPDIR/each.err"; false; }
  printf '[project.ok]\nsource_dir = "/ok"\n[project.r]\nsource_dir = "a\\r\\n"\n' > "$DA_HOME/config.toml"
  _each_eq source_dir
  [ "$(awk -F'\t' '$1 == "py" {print $3}' "$BATS_TEST_TMPDIR/py.log" | tr '\n' ' ')" = "get-each get " ] \
    || { cat "$BATS_TEST_TMPDIR/py.log"; false; }
  [ ! -s "$BATS_TEST_TMPDIR/each.err" ] || { cat "$BATS_TEST_TMPDIR/each.err"; false; }
  # a dotted name holding LF: config_list_projects yields the phantom `a`, and so
  # must the arrays (get-each refuses the path, so the reference path answers)
  printf '[project.ok]\nsource_dir = "/ok"\n[project."a\\nb.c"]\nsource_dir = "/x"\n' > "$DA_HOME/config.toml"
  _each_eq source_dir
  grep -q $'^py\t[^\t]*\tlist-tables\t' "$BATS_TEST_TMPDIR/py.log"
  grep -qx $'1\ta\t' "$BATS_TEST_TMPDIR/each.out"
}

@test "each: unparseable and missing config return 2 with the _toml message in CONFIG_EACH_ERR (#664)" {
  type config_get_project_field_each
  _each_drivers
  printf 'x = [\n' > "$DA_HOME/config.toml"
  run bash "$BATS_TEST_TMPDIR/each.sh" source_dir
  [[ "$output" == *"rc=2"* ]]
  [[ "$output" == *"err=_toml: "*"config.toml: "* ]]
  # the rc-2 fallback is silent: the only _toml line is the reference path's, in err=
  [ "$(printf '%s\n' "$output" | grep -c '_toml:')" -eq 1 ]
  [[ "$output" != *"get-each failed"* ]]
  rm "$DA_HOME/config.toml"
  run bash "$BATS_TEST_TMPDIR/each.sh" source_dir
  [[ "$output" == *"rc=2"* ]]
  [[ "$output" == *"err=_toml: "*"config.toml: "* ]]
}

@test "each: no [project] or a non-table project gives rc 0 and empty arrays (#664)" {
  type config_get_project_field_each
  _each_drivers
  local body
  for body in '[defaults]\nx = 1\n' 'project = "x"\n'; do
    printf "$body" > "$DA_HOME/config.toml"
    run bash "$BATS_TEST_TMPDIR/each.sh" source_dir
    [ "$status" -eq 0 ]
    [ "$output" = "rc=0" ] || { echo "body=$body: $output"; false; }
  done
}

@test "each: devdoc_dir is tilde-expanded and a non-path field is not, through _config_field_is_path (#664)" {
  type config_get_project_field_each
  type _config_field_is_path
  _config_field_is_path devdoc_dir
  _config_field_is_path paths.anything
  run _config_field_is_path default_baseline
  [ "$status" -eq 1 ]
  printf '[project.a]\ndevdoc_dir = "~/d"\ndefault_baseline = "~/not-a-path"\n' > "$DA_HOME/config.toml"
  _each_shim
  _each_eq devdoc_dir
  grep -qx $'0\ta\t'"$HOME"'/d' "$BATS_TEST_TMPDIR/each.out"
  _each_eq default_baseline
  grep -qx $'0\ta\t~/not-a-path' "$BATS_TEST_TMPDIR/each.out"
}

# --- #246: public project_devdoc_dir resolver (moved here from depends.sh) ---
# Sourcing ONLY the config trio (paths/io/config, per setup) proves the resolver
# genuinely lives in config.sh — not depends.sh. Preserves the #78 fail-loud +
# DEVAGENT_TEST_DEVDOC behavior. Hermetic bash -c with its own DA_HOME.

@test "project_devdoc_dir resolves from config via config.sh alone [#246]" {
  local tmp_home; tmp_home="$(mktemp -d)"
  mkdir -p "${tmp_home}/devdoc-target"
  printf '[project.cfgproj]\ndevdoc_dir = "%s/devdoc-target"\n' "${tmp_home}" > "${tmp_home}/config.toml"
  run env -u DEVAGENT_TEST_DEVDOC DA_HOME="${tmp_home}" bash -c \
    "source '$PLUGIN_ROOT/scripts/lib/paths.sh'; source '$PLUGIN_ROOT/scripts/lib/io.sh'; source '$PLUGIN_ROOT/scripts/lib/config.sh'; project_devdoc_dir cfgproj"
  local expected="${tmp_home}/devdoc-target"
  rm -rf "${tmp_home}"
  [ "$status" -eq 0 ]
  [ "$output" = "${expected}" ]
}

@test "project_devdoc_dir honors DEVAGENT_TEST_DEVDOC override [#246]" {
  run env DEVAGENT_TEST_DEVDOC=/tmp/devdoc-override-xyz bash -c \
    "source '$PLUGIN_ROOT/scripts/lib/paths.sh'; source '$PLUGIN_ROOT/scripts/lib/io.sh'; source '$PLUGIN_ROOT/scripts/lib/config.sh'; project_devdoc_dir anyproj"
  [ "$status" -eq 0 ]
  [ "$output" = "/tmp/devdoc-override-xyz" ]
}

@test "project_devdoc_dir dies loudly when devdoc_dir cannot be resolved [#246/#78]" {
  local tmp_home; tmp_home="$(mktemp -d)"
  printf '[project.otherproj]\ndevdoc_dir = "%s/x"\n' "${tmp_home}" > "${tmp_home}/config.toml"
  run env -u DEVAGENT_TEST_DEVDOC DA_HOME="${tmp_home}" bash -c \
    "source '$PLUGIN_ROOT/scripts/lib/paths.sh'; source '$PLUGIN_ROOT/scripts/lib/io.sh'; source '$PLUGIN_ROOT/scripts/lib/config.sh'; project_devdoc_dir missingproj"
  rm -rf "${tmp_home}"
  [ "$status" -ne 0 ]
  [[ "$output" == *"cannot resolve devdoc_dir"* ]]
}

@test "project_devdoc_dir dies loudly when devdoc_dir resolves empty [#246/#78]" {
  local tmp_home; tmp_home="$(mktemp -d)"
  printf '[project.emptyproj]\ndevdoc_dir = ""\n' > "${tmp_home}/config.toml"
  run env -u DEVAGENT_TEST_DEVDOC DA_HOME="${tmp_home}" bash -c \
    "source '$PLUGIN_ROOT/scripts/lib/paths.sh'; source '$PLUGIN_ROOT/scripts/lib/io.sh'; source '$PLUGIN_ROOT/scripts/lib/config.sh'; project_devdoc_dir emptyproj"
  rm -rf "${tmp_home}"
  [ "$status" -ne 0 ]
  [[ "$output" == *"resolved empty"* ]]
}

# --- #611: global [paths] + _toml.py get-list -------------------------------

@test "_toml.py get-list prints one element per line; rc 3 on a non-array; rc 1 missing [#611]" {
  f="$BATS_TEST_TMPDIR/c.toml"
  printf '[project.p.paths]\npotholes_domain_nouns = ["law", "matter id"]\npotholes = "x.md"\n' > "$f"
  run python3 "$PLUGIN_ROOT/scripts/lib/_toml.py" get-list "$f" project.p.paths.potholes_domain_nouns
  [ "$status" -eq 0 ]
  [ "${lines[0]}" = "law" ]
  [ "${lines[1]}" = "matter id" ]
  run python3 "$PLUGIN_ROOT/scripts/lib/_toml.py" get-list "$f" project.p.paths.potholes
  [ "$status" -eq 3 ]
  run python3 "$PLUGIN_ROOT/scripts/lib/_toml.py" get-list "$f" project.p.paths.nope
  [ "$status" -eq 1 ]
}

@test "config_get_global_path reads [paths] with tilde expansion; rc 1 when absent [#611]" {
  printf '[paths]\npotholes_workflow = "~/wf.md"\n' > "$DA_HOME/config.toml"
  run config_get_global_path potholes_workflow
  [ "$status" -eq 0 ]
  [ "$output" = "$HOME/wf.md" ]
  printf '[defaults]\n' > "$DA_HOME/config.toml"
  run config_get_global_path potholes_workflow
  [ "$status" -ne 0 ]
}

@test "_toml.py get-list refuses an element holding a line break (rc 3), and a plain list still reads [#654]" {
  f="$BATS_TEST_TMPDIR/n.toml"
  printf '[project.p]\nevidence_platforms = ["os=Linux\\nfs=ext4"]\nok = ["a", "b"]\n' > "$f"
  grep -qF 'os=Linux\nfs=ext4' "$f"                  # the TOML carries the escape, not a newline
  run python3 "$PLUGIN_ROOT/scripts/lib/_toml.py" get-list "$f" project.p.evidence_platforms
  [ "$status" -eq 3 ]
  [[ "$output" == *"line break"* ]]
  run python3 "$PLUGIN_ROOT/scripts/lib/_toml.py" get-list "$f" project.p.ok
  [ "$status" -eq 0 ]
  [ "${lines[1]}" = "b" ]
}

# _wbs_cfg <toml lines>: a fresh fixture config plus a [project.toy.wbs] table.
_wbs_cfg() {
  install_fixture_config config-twoproject.toml
  printf '\n[project.toy.wbs]\n%s\n' "$1" >> "$DA_HOME/config.toml"
}

@test "wbs_order_config: defaults, true/false, an invalid value, an unknown key (#803)" {
  run --separate-stderr wbs_order_config toy 'wbs order'
  [ "$status" -eq 0 ]
  [ "$output" = "WBS_ORDER=1 WBS_COMPLETED_LAST=0" ]
  [ "$stderr" = "" ]

  _wbs_cfg $'order_on_update = false\ncompleted_last = true'
  run --separate-stderr wbs_order_config toy 'wbs order'
  [ "$status" -eq 0 ]
  [ "$output" = "WBS_ORDER=0 WBS_COMPLETED_LAST=1" ]
  [ "$stderr" = "" ]

  _wbs_cfg 'order_on_update = "maybe"'
  run --separate-stderr wbs_order_config toy 'wbs order'
  [ "$status" -eq 3 ]
  [ "$output" = "WBS_ORDER=1 WBS_COMPLETED_LAST=0" ]
  [ "$stderr" = "wbs order: [project.toy.wbs] order_on_update must be true or false, got 'maybe'" ]

  _wbs_cfg $'completed_last = 1\norder_on_update = false'
  run --separate-stderr wbs_order_config toy 'wbs update' '; ordering skipped'
  [ "$status" -eq 3 ]
  [ "$output" = "WBS_ORDER=0 WBS_COMPLETED_LAST=0" ]
  [ "$stderr" = "wbs update: [project.toy.wbs] completed_last must be true or false, got '1'; ordering skipped" ]

  _wbs_cfg $'order_on_updates = false\nauto_import_below_pct = 30'
  run --separate-stderr wbs_order_config toy 'wbs update'
  [ "$status" -eq 0 ]
  [ "$output" = "WBS_ORDER=1 WBS_COMPLETED_LAST=0" ]
  [ "$stderr" = "wbs update: [project.toy.wbs] unknown key 'order_on_updates' ignored" ]
}

@test "#1016 code_backend_is_local takes only the exact name local, CR stripped" {
  local n=0 v
  for v in local $'local\r'; do
    run code_backend_is_local "$v"; [ "$status" -eq 0 ] || { echo "'$v': $status" >&2; false; }; n=$((n + 1))
  done
  for v in Local LOCAL github '' locale ' local'; do
    run code_backend_is_local "$v"; [ "$status" -eq 1 ] || { echo "'$v': $status" >&2; false; }; n=$((n + 1))
  done
  [ "$n" -eq 8 ]
}

@test "#1016 config_code_is_local reads code_source.backend, and a missing key is quietly not local" {
  python3 "$PLUGIN_ROOT/scripts/lib/_toml.py" set "$DA_HOME/config.toml" project.volk.code_source.backend '"local"'
  run --separate-stderr config_code_is_local volk
  [ "$status" -eq 0 ]
  run --separate-stderr config_code_is_local nosuch
  [ "$status" -eq 1 ]
  [ -z "$stderr" ]
  # Under set -e the absent key neither kills the caller nor prints.
  run --separate-stderr bash -c 'set -euo pipefail; . "$1/scripts/lib/paths.sh"; . "$1/scripts/lib/io.sh"; . "$1/scripts/lib/config.sh"
    if config_code_is_local nosuch; then echo local; else echo other; fi' _ "$PLUGIN_ROOT"
  [ "$status" -eq 0 ]
  [ "$output" = other ]
  [ -z "$stderr" ]
}

# #1050: the worktree-root shapes (projects a-g), for the trust pin.
_worktree_config() {
  cat > "$DA_HOME/config.toml" <<'TOML'
[project.a]
devdoc_dir = "/d/a"
source_dir = "/s/a"
worktree_root = "/w/a"

[project.b]
source_dir = "/s/b"

[project.c]
source_dir = "/s/c"
worktree_root = ""

[project.d]
devdoc_dir = "/d/d"

[project.e]
worktree_root = ""

[project.f]
source_dir = "~/s/f"

[project.g]
devdoc_dir = "/d/g"
TOML
}

@test "worktree_root_rule: set, unset or empty, no source_dir (#1050)" {
  local wt src want
  while IFS='|' read -r wt src want; do
    run --separate-stderr worktree_root_rule "$wt" "$src"
    echo "[$wt|$src]: status=$status output=[$output] stderr=[$stderr]"
    [ "$status" -eq 0 ]
    [ "$output" = "$want" ]
    [ -z "$stderr" ]
  done <<'ROWS'
/w/a|/s/a|/w/a
/w/x||/w/x
|/s/b|/s/b-wt
ROWS
  run --separate-stderr worktree_root_rule "" ""
  [ "$status" -eq 1 ]
  [ -z "$output" ]
  [ -z "$stderr" ]
}

@test "_trust_forbid_roots output is unchanged by worktree_root_rule (#1050)" {
  _worktree_config
  source "$PLUGIN_ROOT/scripts/lib/trust.sh"
  run _trust_forbid_roots
  [ "$status" -eq 0 ]
  local want
  want="$(printf '%s\n' --forbid "$DA_HOME" --forbid "$PLUGIN_ROOT" \
    --forbid /d/a --forbid /s/a --forbid /w/a \
    --forbid /s/b --forbid /s/b-wt \
    --forbid /s/c --forbid /s/c-wt \
    --forbid /d/d \
    --forbid "$HOME/s/f" --forbid "$HOME/s/f-wt" \
    --forbid /d/g)"
  diff <(printf '%s\n' "$output") <(printf '%s\n' "$want")
}

# --- #966: the leak gate's two user-level keys --------------------------------
# auto_post_owners (a top-level array) and [paths] denylist_path are read from
# the top level of the user config only; a [project.<name>] copy is never read.

@test "config_get_global_list: prints a top-level array, one element per line" {
  printf 'auto_post_owners = ["github:acme", "gitlab:grp/sub"]\n\n[defaults]\n' > "$DA_HOME/config.toml"
  run --separate-stderr config_get_global_list auto_post_owners
  [ "$status" -eq 0 ]
  [ "${#lines[@]}" -eq 2 ]
  [ "${lines[0]}" = "github:acme" ]
  [ "${lines[1]}" = "gitlab:grp/sub" ]
}

@test "config_get_global_list: absent is 1, a string or mixed array is 3, a broken config is 2" {
  printf '[defaults]\n' > "$DA_HOME/config.toml"
  run --separate-stderr config_get_global_list auto_post_owners
  [ "$status" -eq 1 ]
  [ -z "$output" ]
  printf 'auto_post_owners = "github:acme"\n' > "$DA_HOME/config.toml"
  run --separate-stderr config_get_global_list auto_post_owners
  [ "$status" -eq 3 ]
  [ -z "$output" ]
  printf 'auto_post_owners = ["github:acme", 7]\n' > "$DA_HOME/config.toml"
  run --separate-stderr config_get_global_list auto_post_owners
  [ "$status" -eq 3 ]
  [ -z "$output" ]
  printf 'auto_post_owners = [\n' > "$DA_HOME/config.toml"
  run --separate-stderr config_get_global_list auto_post_owners
  [ "$status" -eq 2 ]
  [ -z "$output" ]
  rm "$DA_HOME/config.toml"
  run --separate-stderr config_get_global_list auto_post_owners
  [ "$status" -eq 2 ]
  [ -z "$output" ]
}

@test "config_get_global_list: a [project.<name>] key of the same name is not read" {
  printf '[project.p]\nauto_post_owners = ["github:acme"]\n' > "$DA_HOME/config.toml"
  run --separate-stderr config_get_global_list auto_post_owners
  [ "$status" -eq 1 ]
  [ -z "$output" ]
  # a dotted key would walk into a table: refused, never read.
  run --separate-stderr config_get_global_list project.p.auto_post_owners
  [ "$status" -eq 2 ]
  [ -z "$output" ]
}

@test "config_get_global_path denylist_path: only the top-level [paths] table" {
  printf '[project.p.paths]\ndenylist_path = "/proj/list.txt"\n' > "$DA_HOME/config.toml"
  run --separate-stderr config_get_global_path denylist_path
  [ "$status" -eq 1 ]
  [ -z "$output" ]
  printf '[paths]\ndenylist_path = "~/user/list.txt"\n\n[project.p.paths]\ndenylist_path = "/proj/list.txt"\n' > "$DA_HOME/config.toml"
  run --separate-stderr config_get_global_path denylist_path
  [ "$status" -eq 0 ]
  [ "$output" = "$HOME/user/list.txt" ]
}

@test "skel: both gate keys are commented in place and read back once uncommented" {
  local skel="$PLUGIN_ROOT/templates/config.toml.skel" owners defaults paths_hdr deny archive
  owners="$(grep -n -m1 -xF '# auto_post_owners = ["github:<login>"]' "$skel" | cut -d: -f1)"
  defaults="$(grep -n -m1 -xF '[defaults]' "$skel" | cut -d: -f1)"
  [ -n "$owners" ] && [ -n "$defaults" ]
  [ "$owners" -lt "$defaults" ]
  # the comment above the key says where it must sit.
  sed -n "1,${owners}p" "$skel" | grep -qF 'TOP-LEVEL'
  sed -n "1,${owners}p" "$skel" | grep -qF 'ignored under any table header'
  # denylist_path sits in the commented [paths] block, before the next block.
  paths_hdr="$(grep -n -m1 -E '^# \[paths\]' "$skel" | cut -d: -f1)"
  deny="$(grep -n -m1 -xF '# denylist_path = "~/.config/denylist.txt"' "$skel" | cut -d: -f1)"
  archive="$(grep -n -m1 -E '^# \[archive\]' "$skel" | cut -d: -f1)"
  [ -n "$paths_hdr" ] && [ -n "$deny" ] && [ -n "$archive" ]
  [ "$paths_hdr" -lt "$deny" ] && [ "$deny" -lt "$archive" ]
  [ -z "$(sed -n "${paths_hdr},${deny}p" "$skel" | grep -vE '^#')" ]   # one unbroken comment block
  # A rendered copy with both keys (and the [paths] header) uncommented is valid
  # TOML, and the two readers return the samples.
  sed -e 's/{{[A-Z_]*}}/x/g' \
      -e 's/^# \(auto_post_owners = \)/\1/' \
      -e 's/^# \(\[paths\]\)/\1/' \
      -e 's/^# \(denylist_path = \)/\1/' "$skel" > "$DA_HOME/config.toml"
  run python3 "$PLUGIN_ROOT/scripts/lib/_toml.py" validate "$DA_HOME/config.toml"
  [ "$status" -eq 0 ]
  run --separate-stderr config_get_global_list auto_post_owners
  [ "$status" -eq 0 ]
  [ "$output" = "github:<login>" ]
  run --separate-stderr config_get_global_path denylist_path
  [ "$status" -eq 0 ]
  [ "$output" = "$HOME/.config/denylist.txt" ]
}

# --- #795: config_get_many ----------------------------------------------------
# Every entry config_get_many sets must equal what `config_get <key>` yields,
# computed in a SEPARATE process. Both sides print `rc=<n>`, then one record per
# key, `rc<TAB>key<TAB>value`, the value as `$( … )` captures it ("" unless rc 0).
_many_drivers() {
  local libs=". '$PLUGIN_ROOT/scripts/lib/paths.sh'; . '$PLUGIN_ROOT/scripts/lib/io.sh'; . '$PLUGIN_ROOT/scripts/lib/config.sh'"
  cat > "$BATS_TEST_TMPDIR/many.sh" <<EOF
$libs
type config_get_many >/dev/null 2>&1 || { echo "config_get_many is not defined" >&2; exit 99; }
config_get_many "\$@"; rc=\$?
printf 'rc=%s\n' "\$rc"
for k in "\$@"; do
  printf '%s\t%s\t%s\n' "\${CONFIG_MANY_RCS["\$k"]-unset}" "\$k" "\${CONFIG_MANY_VALUES["\$k"]-unset}"
done
EOF
  cat > "$BATS_TEST_TMPDIR/mref.sh" <<EOF
$libs
printf 'rc=0\n'
for k in "\$@"; do
  rc=0; v="\$(config_get "\$k" 2>/dev/null)" || rc=\$?
  [ "\$rc" -eq 0 ] || v=""
  printf '%s\t%s\t%s\n' "\$rc" "\$k" "\$v"
done
EOF
}
# _many_eq <key>... — config_get_many's dump (python3 spawn log first on PATH)
# equals the per-key reference
_many_eq() {
  _many_drivers
  : > "$BATS_TEST_TMPDIR/py.log"
  PATH="$BATS_TEST_TMPDIR/shim:$PATH" bash "$BATS_TEST_TMPDIR/many.sh" "$@" \
    > "$BATS_TEST_TMPDIR/many.out" 2> "$BATS_TEST_TMPDIR/many.err"
  bash "$BATS_TEST_TMPDIR/mref.sh" "$@" > "$BATS_TEST_TMPDIR/mref.out"
  cmp "$BATS_TEST_TMPDIR/many.out" "$BATS_TEST_TMPDIR/mref.out" \
    || { echo "--- many"; cat -A "$BATS_TEST_TMPDIR/many.out"; cat "$BATS_TEST_TMPDIR/many.err"; echo "--- reference"; cat -A "$BATS_TEST_TMPDIR/mref.out"; false; }
}
# _many_no_warning — config_get_many's run wrote no WARNING line
_many_no_warning() {
  ! grep -q 'WARNING' "$BATS_TEST_TMPDIR/many.err" || { cat "$BATS_TEST_TMPDIR/many.err"; false; }
}

@test "many: rc and stdout equal config_get per key in one get-many spawn (#795)" {
  type config_get_many
  cat > "$DA_HOME/config.toml" <<'EOF'
[project.p]
s = "plain"
empty = ""
i = 7
t = "~/x"
tab = "a\tb"

[project.p.tbl]
x = 1
EOF
  _each_shim
  _many_eq project.p.s project.p.empty project.p.i project.p.t project.p.tbl \
    project.p.absent project.nope.paths.x project.p.tab
  [ "$(grep -c '^py' "$BATS_TEST_TMPDIR/py.log")" -eq 1 ] || { cat "$BATS_TEST_TMPDIR/py.log"; false; }
  [ "$(awk -F'\t' '$1 == "py" {print $3}' "$BATS_TEST_TMPDIR/py.log")" = get-many ]
  grep -qx $'0\tproject.p.t\t~/x' "$BATS_TEST_TMPDIR/many.out"        # NOT tilde-expanded
  grep -qx $'0\tproject.p.tab\ta\tb' "$BATS_TEST_TMPDIR/many.out"
  grep -qx $'1\tproject.nope.paths.x\t' "$BATS_TEST_TMPDIR/many.out"
  _many_no_warning
}

@test "many: an unreadable config gives every key config_get's rc 2, with no warning (#795)" {
  type config_get_many
  printf 'x = [\n' > "$DA_HOME/config.toml"
  _many_eq project.p.s paths.potholes_workflow
  [ "$(sed -n 1p "$BATS_TEST_TMPDIR/many.out")" = rc=0 ]
  [ "$(grep -c $'^2\t[^\t]*\t$' "$BATS_TEST_TMPDIR/many.out")" -eq 2 ]
  _many_no_warning
  rm "$DA_HOME/config.toml"                                            # missing: the same
  _many_eq project.p.s paths.potholes_workflow
  [ "$(grep -c $'^2\t[^\t]*\t$' "$BATS_TEST_TMPDIR/many.out")" -eq 2 ]
  _many_no_warning
}

@test "many: LF and CR values ride the one get-many; a CR-tail value reads per key; no warning (#795, #1199)" {
  type config_get_many
  printf '[project.p]\nok = "fine"\nlf = "a\\nb"\ncr = "a\\rb"\ntl = "c\\n\\n"\ncrt = "d\\r"\n' > "$DA_HOME/config.toml"
  _each_shim
  _many_eq project.p.ok project.p.lf project.p.cr project.p.tl project.p.crt
  _many_no_warning
  [ ! -s "$BATS_TEST_TMPDIR/many.err" ] || { cat -A "$BATS_TEST_TMPDIR/many.err"; false; }
  # one get-many, then one get for the CR-tail key alone
  [ "$(awk -F'\t' '$1 == "py" {print $3 ":" $NF}' "$BATS_TEST_TMPDIR/py.log" | tr '\n' ' ')" \
      = "get-many:project.p.crt get:project.p.crt " ] || { cat "$BATS_TEST_TMPDIR/py.log"; false; }
  grep -q $'^0\tproject.p.lf\ta$' "$BATS_TEST_TMPDIR/many.out"          # the LF value, as $( ) captured it
  grep -q $'^0\tproject.p.tl\tc$' "$BATS_TEST_TMPDIR/many.out"          # trailing LFs gone, as $( ) drops them
}

@test "many: a value get-many cannot frame warns once and still equals config_get (#795)" {
  type config_get_many
  # #1199: a NUL beside an LF is the value get-many still refuses (rc 3)
  printf '[project.p]\nok = "fine"\nlf = "a\\u0000\\nb"\n' > "$DA_HOME/config.toml"
  _many_eq project.p.ok project.p.lf
  run grep -c 'WARNING: config_get_many: get-many failed (rc 3); falling back to per-key reads$' "$BATS_TEST_TMPDIR/many.err"
  [ "$output" -eq 1 ]
  [ "$(grep -c . "$BATS_TEST_TMPDIR/many.err")" -eq 1 ]
  grep -q $'^0\tproject.p.lf\ta$' "$BATS_TEST_TMPDIR/many.out"          # the value, as $( ) captured it
}

@test "many: a NUL in a value adds no stderr line, from get-many or the fallback (#795)" {
  type config_get_many
  # TOML's \u0000 escape: bash drops the NUL from a $( ) capture with a warning.
  # Per-key reads ran inside a stderr-discarded $( ), so they never showed it;
  # config_get_many must not show it either.
  printf '[project.p]\nn = "a\\u0000b"\n' > "$DA_HOME/config.toml"
  _many_eq project.p.n
  [ ! -s "$BATS_TEST_TMPDIR/many.err" ] || { cat -A "$BATS_TEST_TMPDIR/many.err"; false; }
  grep -q $'^0\tproject.p.n\tab$' "$BATS_TEST_TMPDIR/many.out"
  # a value get-many cannot frame (#1199: NUL beside LF) forces the per-key
  # fallback: one warning, no more
  printf 'lf = "x\\u0000\\ny"\n' >> "$DA_HOME/config.toml"
  _many_eq project.p.n project.p.lf
  ! grep -q 'null byte' "$BATS_TEST_TMPDIR/many.err" || { cat -A "$BATS_TEST_TMPDIR/many.err"; false; }
  [ "$(grep -c . "$BATS_TEST_TMPDIR/many.err")" -eq 1 ]
}

@test "many: a malformed get-many record warns once and falls back (#795)" {
  type config_get_many
  local real
  real="$(command -v python3)"
  mkdir -p "$BATS_TEST_TMPDIR/shim"
  # a python3 that answers get-many with a record for the wrong key (rc 0) and
  # runs every other verb for real
  cat > "$BATS_TEST_TMPDIR/shim/python3" <<EOF
#!/usr/bin/env bash
if [ "\${2:-}" = get-many ]; then printf '0\twrong.key\tx\n'; exit 0; fi
exec '$real' "\$@"
EOF
  chmod +x "$BATS_TEST_TMPDIR/shim/python3"
  printf '[project.p]\ns = "v"\n' > "$DA_HOME/config.toml"
  _many_eq project.p.s
  run grep -c 'WARNING: config_get_many: get-many failed (rc 0); falling back to per-key reads$' "$BATS_TEST_TMPDIR/many.err"
  [ "$output" -eq 1 ]
  [ "$(grep -c . "$BATS_TEST_TMPDIR/many.err")" -eq 1 ]
  grep -qx $'0\tproject.p.s\tv' "$BATS_TEST_TMPDIR/many.out"
}

@test "many: no key is a usage error (#795)" {
  type config_get_many
  run config_get_many
  [ "$status" -eq 2 ]
  [ "$(printf '%s\n' "$output" | grep -c .)" -eq 1 ]
  [[ "$output" == *"config_get_many"* ]]
}

@test "many: a non-ASCII project name round-trips under LC_ALL=C (#795)" {
  type config_get_many
  printf '[project."\303\261ame"]\ndevdoc_dir = "/d/\303\274"\n' > "$DA_HOME/config.toml"
  _each_shim
  LC_ALL=C _many_eq "project.$(printf '\303\261')ame.devdoc_dir" "project.$(printf '\303\261')ame.absent"
  _many_no_warning
  [ "$(grep -c '^py' "$BATS_TEST_TMPDIR/py.log")" -eq 1 ]
  grep -q "^0"$'\t'"project.$(printf '\303\261')ame.devdoc_dir"$'\t'"/d/$(printf '\303\274')\$" "$BATS_TEST_TMPDIR/many.out"
}

# --- #692: config_analyze_family ---------------------------------------------
@test "config_analyze_family reads absent and empty as cmake (#692)" {
  type config_analyze_family
  run config_analyze_family volk
  [ "$status" -eq 0 ]
  [ "$output" = "cmake" ]
  python3 "$PLUGIN_ROOT/scripts/lib/_toml.py" set "$DA_HOME/config.toml" project.volk.analyze '""'
  run config_analyze_family volk
  [ "$status" -eq 0 ]
  [ "$output" = "cmake" ]
  python3 "$PLUGIN_ROOT/scripts/lib/_toml.py" set "$DA_HOME/config.toml" project.volk.analyze '"shellcheck"'
  run config_analyze_family volk
  [ "$status" -eq 0 ]
  [ "$output" = "shellcheck" ]
}

@test "config_analyze_family refuses a table-valued analyze key (#692)" {
  type config_analyze_family
  printf '\n[project.volk.analyze]\nmode = "none"\n' >> "$DA_HOME/config.toml"
  run config_analyze_family volk
  [ "$status" -eq 1 ]
  [ -z "$output" ]
}
