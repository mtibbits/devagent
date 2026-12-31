#!/usr/bin/env bats

load lib/_helpers

setup() { setup_phase9_env; }
teardown() { teardown_phase9_env; }

@test "template.sh list shows all keys with their layer" {
  run bash "${DEVAGENT_REPO_ROOT}/scripts/template.sh" \
    --project "${DEVAGENT_TEST_PROJECT}" list
  [ "$status" -eq 0 ]
  echo "$output" | grep -q "coding_standards"
  echo "$output" | grep -q "layer=devdoc"
  echo "$output" | grep -q "mr_template"
  echo "$output" | grep -q "layer=plugin"
}

@test "template resolves the project via the documented chain with no --project/env (#331)" {
  DEVAGENT_ACTIVE_PROJECT='' run bash "${DEVAGENT_REPO_ROOT}/scripts/template.sh" list
  [ "$status" -eq 0 ]
  echo "$output" | grep -q "coding_standards"
}

@test "template.sh list resolves plugin layer without env injection (#81)" {
  # Drop the test-only env vars that previously masked broken resolution;
  # config_get_project_field + plugin_root (self-sourced) must carry it.
  run env -u DEVAGENT_PLUGIN_TEMPLATES -u DEVAGENT_REPO_ROOT -u DEVAGENT_TEST_DEVDOC \
    bash "${DEVAGENT_REPO_ROOT}/scripts/template.sh" \
    --project "${DEVAGENT_TEST_PROJECT}" list
  [ "$status" -eq 0 ]
  echo "$output" | grep -q "layer=plugin"
  # mr_template resolved (it reported MISSING in real use before the fix)
  echo "$output" | grep mr_template | grep -vq MISSING
}

@test "template.sh show prints layer banner and content" {
  run bash "${DEVAGENT_REPO_ROOT}/scripts/template.sh" \
    --project "${DEVAGENT_TEST_PROJECT}" show coding_standards
  [ "$status" -eq 0 ]
  echo "$output" | grep -q "layer=devdoc"
  echo "$output" | grep -q "devdoc override"
}

@test "template.sh show on missing template exits non-zero" {
  run bash "${DEVAGENT_REPO_ROOT}/scripts/template.sh" \
    --project "${DEVAGENT_TEST_PROJECT}" show no_such_thing
  [ "$status" -ne 0 ]
}

@test "template.sh: project override wins over devdoc, shown in banner" {
  override="${TEST_TMP}/proj_standards.md"
  printf '# project layer override\n' > "${override}"
  export TEMPLATE_PATHS_OVERRIDE_coding_standards="${override}"
  run bash "${DEVAGENT_REPO_ROOT}/scripts/template.sh" \
    --project "${DEVAGENT_TEST_PROJECT}" show coding_standards
  [ "$status" -eq 0 ]
  echo "$output" | grep -q "layer=project"
  echo "$output" | grep -q "project layer override"
}

@test "template list includes the checklist + revision_block keys (#120)" {
  run bash "${DEVAGENT_REPO_ROOT}/scripts/template.sh"     --project "${DEVAGENT_TEST_PROJECT}" list
  [ "$status" -eq 0 ]
  [[ "$output" == *checklist-standard* ]]
  [[ "$output" == *checklist-research* ]]
  [[ "$output" == *revision_block* ]]
}

@test "intent_template key resolves at the plugin layer (#284)" {
  run bash "${DEVAGENT_REPO_ROOT}/scripts/template.sh"     --project "${DEVAGENT_TEST_PROJECT}" list
  [ "$status" -eq 0 ]
  [[ "$output" == *intent_template* ]]
  run bash "${DEVAGENT_REPO_ROOT}/scripts/template.sh"     --project "${DEVAGENT_TEST_PROJECT}" show intent_template
  [ "$status" -eq 0 ]
  [[ "$output" != *MISSING* ]]
}

@test "potholes register key resolves at the plugin layer (#286)" {
  run bash "${DEVAGENT_REPO_ROOT}/scripts/template.sh"     --project "${DEVAGENT_TEST_PROJECT}" list
  [ "$status" -eq 0 ]
  [[ "$output" == *potholes* ]]
  run bash "${DEVAGENT_REPO_ROOT}/scripts/template.sh"     --project "${DEVAGENT_TEST_PROJECT}" show potholes
  [ "$status" -eq 0 ]
  [[ "$output" != *MISSING* ]]
}

@test "imPlan_template carries the Potholes considered section (#286)" {
  grep -q '^## Potholes considered' "${DEVAGENT_REPO_ROOT}/templates/imPlan_template.md"
}

@test "imPlan_template carries the Declared silent windows section (#932)" {
  local t="${DEVAGENT_REPO_ROOT}/templates/imPlan_template.md"
  [ "$(grep -c '^## Declared silent windows$' "$t")" -eq 1 ]
  # the default is (none), and no entry is live: the form and its example are
  # inside a comment, indented
  local body
  body="$(awk '/^## Declared silent windows$/{on=1; next} on && /^## /{exit} on{print}' "$t")"
  [ "$(grep -c '^(none)$' <<<"$body")" -eq 1 ]
  [ "$(grep -c '^- ' <<<"$body")" -eq 0 ]
  [ "$(grep -cF -- '- <command> | --silent <window> | why it cannot print' <<<"$body")" -eq 1 ]
  [ "$(grep -cE -- '^ +- .+ \| --silent [1-9][0-9]*[ms]? \| .+' <<<"$body")" -eq 1 ]
  [ "$(grep -c -- '^<!--' <<<"$body")" -eq 1 ]
  [ "$(grep -c -- '-->$' <<<"$body")" -eq 1 ]
  # it sits between Tasks and Validation, where the tasks' commands are in view
  local tasks win val
  tasks="$(grep -n '^## Tasks$' "$t" | cut -d: -f1)"
  win="$(grep -n '^## Declared silent windows$' "$t" | cut -d: -f1)"
  val="$(grep -n '^## Validation$' "$t" | cut -d: -f1)"
  [ "$tasks" -lt "$win" ]
  [ "$win" -lt "$val" ]
}

@test "global [paths] table is a fallback for potholes_workflow only, absolute paths only (#611)" {
  printf '\n[paths]\nmr_template = "%s/mr.md"\npotholes_workflow = "%s/wf.md"\n' "${TEST_TMP}" "${TEST_TMP}" >> "${TEST_TMP}/config.toml"
  run bash -c ". '${DEVAGENT_LIB}/template_resolve.sh'; template_project_paths_override testproj mr_template"
  [ "$status" -eq 0 ]
  [ -z "$output" ]                                      # other keys never read the global table
  run bash -c ". '${DEVAGENT_LIB}/template_resolve.sh'; template_project_paths_override testproj potholes_workflow"
  [ "$status" -eq 0 ]
  [ "$output" = "${TEST_TMP}/wf.md" ]
  printf '\n[project.testproj.paths]\npotholes_workflow = "%s/proj-wf.md"\n' "${TEST_TMP}" >> "${TEST_TMP}/config.toml"
  run bash -c ". '${DEVAGENT_LIB}/template_resolve.sh'; template_project_paths_override testproj potholes_workflow"
  [ "$output" = "${TEST_TMP}/proj-wf.md" ]          # project wins over global
  printf '[project.testproj]\ndevdoc_dir = "%s/devdoc"\nsource_dir = "%s/src"\n\n[paths]\npotholes_workflow = "relative/wf.md"\n' "${TEST_TMP}" "${TEST_TMP}" > "${TEST_TMP}/config.toml"
  # The CLI form every production caller uses (a die inside $( ) only exits the subshell — #611 review):
  run bash "${DEVAGENT_REPO_ROOT}/scripts/template.sh" --project "${DEVAGENT_TEST_PROJECT}" list
  [ "$status" -ne 0 ]
  [[ "$output" == *ABSOLUTE* ]]
  [[ "$output" == *"potholes_workflow"*"layer=ERROR"* ]]
  [[ "$output" != *"layer=unset"* ]]
  run bash "${DEVAGENT_REPO_ROOT}/scripts/template.sh" --project "${DEVAGENT_TEST_PROJECT}" show potholes
  [ "$status" -ne 0 ]
}

@test "no [paths] table → template_project_paths_override is empty, as today (#611 back-compat)" {
  run bash -c ". '${DEVAGENT_LIB}/template_resolve.sh'; template_project_paths_override testproj potholes_workflow"
  [ "$status" -eq 0 ]
  [ -z "$output" ]
}

# --- #611: the layered potholes register ---------------------------------------

seed_layers() {   # workflow + project layer files with a shared heading and one overlapping line
  mkdir -p "${TEST_TMP}/devdoc/templates"
  printf '%s\n' '# WF' '' '## Shared heading' '- only in workflow (testproj Issue-3).' '- overlap line (testproj Issue-4).' > "${TEST_TMP}/wf.md"
  printf '%s\n' '# PR' '' '## Shared heading' '- only in project (Issue-5).' '- overlap line (Issue-6).' '' '## Project-only heading' '- p (Issue-7).' > "${TEST_TMP}/devdoc/templates/potholes.md"
}

@test "show potholes: seed-only project is byte-identical to today (#611 back-compat)" {
  seed="${DEVAGENT_PLUGIN_TEMPLATES}/potholes.md"
  { printf '# === template potholes (layer=plugin) ===\n# source: %s\n\n' "$seed"; cat "$seed"; } > "${TEST_TMP}/expected"
  bash "${DEVAGENT_REPO_ROOT}/scripts/template.sh" --project "${DEVAGENT_TEST_PROJECT}" show potholes > "${TEST_TMP}/got"
  cmp "${TEST_TMP}/expected" "${TEST_TMP}/got"
}

@test "show potholes: union of seed + workflow + project with layer markers and citation-stripped dedupe (#611)" {
  seed_layers
  export TEMPLATE_PATHS_OVERRIDE_potholes_workflow="${TEST_TMP}/wf.md"
  run bash "${DEVAGENT_REPO_ROOT}/scripts/template.sh" --project "${DEVAGENT_TEST_PROJECT}" show potholes
  [ "$status" -eq 0 ]
  [[ "$output" == *"# layer: seed"* ]]
  [[ "$output" == *"# layer: workflow"* ]]
  [[ "$output" == *"# layer: project"* ]]
  [[ "$output" == *"only in workflow (testproj Issue-3)."* ]]      # an entry present in ONE layer fires
  [[ "$output" == *"only in project (Issue-5)."* ]]
  [ "$(printf '%s\n' "$output" | grep -c 'overlap line')" -eq 1 ]   # deduped
  [[ "$output" == *"overlap line (testproj Issue-4)."* ]]           # first copy (workflow) kept
  s=$(printf '%s\n' "$output" | grep -n '^# layer: seed' | cut -d: -f1)
  w=$(printf '%s\n' "$output" | grep -n '^# layer: workflow' | cut -d: -f1)
  p=$(printf '%s\n' "$output" | grep -n '^# layer: project' | cut -d: -f1)
  [ "$s" -lt "$w" ] && [ "$w" -lt "$p" ]
}

@test "show potholes: only a project layer → two layers, markers present, workflow absent (#611)" {
  seed_layers
  run bash "${DEVAGENT_REPO_ROOT}/scripts/template.sh" --project "${DEVAGENT_TEST_PROJECT}" show potholes
  [ "$status" -eq 0 ]
  [[ "$output" == *"# layer: project"* ]]
  [[ "$output" != *"# layer: workflow"* ]]
}

@test "template list: potholes_workflow is its own row kind, never MISSING (#611)" {
  run bash "${DEVAGENT_REPO_ROOT}/scripts/template.sh" --project "${DEVAGENT_TEST_PROJECT}" list
  [ "$status" -eq 0 ]
  row="$(printf '%s\n' "$output" | grep '^potholes_workflow ')"
  [[ "$row" == *"layer=unset"* ]]
  [[ "$row" != *MISSING* ]]
  export TEMPLATE_PATHS_OVERRIDE_potholes_workflow="${TEST_TMP}/wf.md"
  run bash "${DEVAGENT_REPO_ROOT}/scripts/template.sh" --project "${DEVAGENT_TEST_PROJECT}" list
  row="$(printf '%s\n' "$output" | grep '^potholes_workflow ')"
  [[ "$row" == *"layer=absent"* ]]
  printf '# WF\n' > "${TEST_TMP}/wf.md"
  run bash "${DEVAGENT_REPO_ROOT}/scripts/template.sh" --project "${DEVAGENT_TEST_PROJECT}" list
  row="$(printf '%s\n' "$output" | grep '^potholes_workflow ')"
  [[ "$row" == *"layer=workflow"* ]] && [[ "$row" != *absent* ]]
}

@test "potholes_union_headings / potholes_cited_union span every existing layer (#611)" {
  seed_layers
  export TEMPLATE_PATHS_OVERRIDE_potholes_workflow="${TEST_TMP}/wf.md"
  run bash -c ". '${DEVAGENT_LIB}/template_resolve.sh'; potholes_union_headings testproj"
  [[ "$output" == *"## Shared heading"* ]]
  [[ "$output" == *"## Project-only heading"* ]]
  [ "$(printf '%s\n' "$output" | grep -c '^## Shared heading$')" -eq 1 ]
  run bash -c ". '${DEVAGENT_LIB}/template_resolve.sh'; potholes_cited_union testproj Issue-3"   # workflow only
  [ "$status" -eq 0 ]
  run bash -c ". '${DEVAGENT_LIB}/template_resolve.sh'; potholes_cited_union testproj Issue-7"   # project only
  [ "$status" -eq 0 ]
  run bash -c ". '${DEVAGENT_LIB}/template_resolve.sh'; potholes_cited_union testproj Issue-30"  # Issue-3 must not prefix-match
  [ "$status" -eq 1 ]
  printf '%s\n' '- bare in the shared file (Issue-40).' >> "${TEST_TMP}/wf.md"
  run bash -c ". '${DEVAGENT_LIB}/template_resolve.sh'; potholes_cited_union testproj Issue-40"  # bare form in the WORKFLOW file does not count
  [ "$status" -eq 1 ]
}

@test "a zero-byte layer file counts as ABSENT (markers cannot desynchronise) (#611)" {
  seed_layers
  : > "${TEST_TMP}/wf.md"
  export TEMPLATE_PATHS_OVERRIDE_potholes_workflow="${TEST_TMP}/wf.md"
  run bash "${DEVAGENT_REPO_ROOT}/scripts/template.sh" --project "${DEVAGENT_TEST_PROJECT}" show potholes
  [ "$status" -eq 0 ]
  [[ "$output" != *"# layer: workflow"* ]]
  [[ "$output" == *"layers=seed,project"* ]]
}

@test "template list includes checklist-oneshot and checklist-starter at the plugin layer (#989)" {
  # Scoped like the #81 test: setup_phase9_env's plugin-templates fixture holds
  # no checklist templates, so unscoped every checklist-* key reads MISSING.
  run env -u DEVAGENT_PLUGIN_TEMPLATES -u DEVAGENT_REPO_ROOT -u DEVAGENT_TEST_DEVDOC \
    bash "${DEVAGENT_REPO_ROOT}/scripts/template.sh" \
    --project "${DEVAGENT_TEST_PROJECT}" list
  [ "$status" -eq 0 ]
  oneshot_line="$(grep -E '^checklist-oneshot ' <<<"$output")"
  starter_line="$(grep -E '^checklist-starter ' <<<"$output")"
  [ -n "$oneshot_line" ]
  [ -n "$starter_line" ]
  [[ "$oneshot_line" != *MISSING* ]]
  [[ "$starter_line" != *MISSING* ]]
}

# --- #795: characterisation guards for the batched config reads in `list` ------

@test "template list matches the golden for every row kind, stdout and stderr (#795)" {
  . "${BATS_TEST_DIRNAME}/lib/template-list-golden.bash"
  local want="${BATS_TEST_DIRNAME}/fixtures/template-list/golden.txt"
  local got="${BATS_TEST_TMPDIR}/golden-got.txt"
  template_list_golden_run "${DEVAGENT_REPO_ROOT}" "${BATS_TEST_TMPDIR}/golden" "$got"
  if ! cmp -s "$want" "$got"; then
    diff -u "$want" "$got" || true
    echo "regenerate (WSL or Linux, from the repo root):"
    echo "  bash -c '. tests/lib/template-list-golden.bash; template_list_golden_run \"\$PWD\" \"\$(mktemp -d)\" tests/fixtures/template-list/golden.txt'"
    echo "ONLY for a DEVAGENT_TEMPLATE_KEYS change or a change to the set of plugin templates/<key>.md files; never to bless an output change"
    false
  fi
}

@test "template list: TEMPLATE_PATHS_OVERRIDE_<key> and DEVAGENT_TEST_DEVDOC win over config (#795)" {
  local T="${BATS_TEST_TMPDIR}/prec" cs ep
  mkdir -p "$T/cfgdoc/templates" "$T/envdoc/templates" "$T/home"
  printf '# cfg\n' > "$T/cfg.md"
  printf '# env\n' > "$T/env.md"
  printf '# cfg epic\n' > "$T/cfgdoc/templates/epic_template.md"
  printf '# env epic\n' > "$T/envdoc/templates/epic_template.md"
  printf '[project.tlp]\ndevdoc_dir = "%s/cfgdoc"\n\n[project.tlp.paths]\ncoding_standards = "%s/cfg.md"\n' "$T" "$T" > "$T/config.toml"
  run env -u DEVAGENT_ROOT -u DEVAGENT_REPO_ROOT -u DEVAGENT_ACTIVE_PROJECT -u DEVAGENT_PLUGIN_TEMPLATES \
    DA_HOME="$T" HOME="$T/home" \
    TEMPLATE_PATHS_OVERRIDE_coding_standards="$T/env.md" DEVAGENT_TEST_DEVDOC="$T/envdoc" \
    bash "${DEVAGENT_REPO_ROOT}/scripts/template.sh" --project tlp list
  [ "$status" -eq 0 ]
  cs="$(printf '%-32s layer=%-7s %s' coding_standards project "$T/env.md")"
  ep="$(printf '%-32s layer=%-7s %s' epic_template devdoc "$T/envdoc/templates/epic_template.md")"
  grep -qxF -- "$cs" <<<"$output" || { printf '%s\n' "$output"; false; }
  grep -qxF -- "$ep" <<<"$output" || { printf '%s\n' "$output"; false; }
}

@test "template show keeps its per-key reads: two get spawns (#795)" {
  local T="${BATS_TEST_TMPDIR}/show"
  mkdir -p "$T/devdoc/templates" "$T/home"
  printf '# cs (devdoc)\n' > "$T/devdoc/templates/coding_standards.md"
  printf '[project.tlp]\ndevdoc_dir = "%s/devdoc"\n' "$T" > "$T/config.toml"
  . "${BATS_TEST_DIRNAME}/lib/python3-spawn-log.bash"
  python3_spawn_log_install "$T/shim" "$T/py.log"
  run env -u DEVAGENT_ROOT -u DEVAGENT_TEST_DEVDOC -u DEVAGENT_REPO_ROOT -u DEVAGENT_ACTIVE_PROJECT -u DEVAGENT_PLUGIN_TEMPLATES \
    PATH="$T/shim:$PATH" DA_HOME="$T" HOME="$T/home" \
    bash "${DEVAGENT_REPO_ROOT}/scripts/template.sh" --project tlp show coding_standards
  [ "$status" -eq 0 ]
  [[ "$output" == *"layer=devdoc"* ]]
  run awk -F'\t' '$1 == "py" {print $3 " " $5}' "$T/py.log"
  [ "$output" = $'get project.tlp.paths.coding_standards\nget project.tlp.devdoc_dir' ] || { cat "$T/py.log"; false; }
}

@test "template.sh list makes one python3 spawn, a get-many (#795)" {
  . "${BATS_TEST_DIRNAME}/lib/template-list-golden.bash"
  . "${BATS_TEST_DIRNAME}/lib/python3-spawn-log.bash"
  local T="${BATS_TEST_TMPDIR}/spawn" n
  _tlg_fixture "$T" absent           # every config read: project paths, devdoc_dir, the global
  python3_spawn_log_install "$T/shim" "$T/py.log"
  run env -u DEVAGENT_ROOT -u DEVAGENT_TEST_DEVDOC -u DEVAGENT_REPO_ROOT -u DEVAGENT_ACTIVE_PROJECT \
    PATH="$T/shim:$PATH" DA_HOME="$T" HOME="$T/home" DEVAGENT_PLUGIN_TEMPLATES="$T/plugin" \
    bash "${DEVAGENT_REPO_ROOT}/scripts/template.sh" --project tlp list
  [ "$status" -eq 0 ]
  [[ "$output" == *"potholes_workflow"*"layer=absent  $T/home/absent-wf.md"* ]]   # the global was read
  n="$(grep -c '^py' "$T/py.log")" || true
  [ "$n" -eq 1 ] || { echo "python3 spawns: $n"; cut -f3,5 "$T/py.log"; false; }
  [ "$(awk -F'\t' '$1 == "py" {print $3}' "$T/py.log")" = get-many ]
}

@test "template list: a CR in an override path rides the batch with no warning; stdout and rc unchanged (#795, #1199)" {
  . "${BATS_TEST_DIRNAME}/lib/template-list-golden.bash"
  local T="${BATS_TEST_TMPDIR}/cr" rc=0 want got
  _tlg_fixture "$T" unset
  printf '\n[project.tlp.paths]\nmr_template = "%s/x\\ry"\n' "$T" >> "$T/config.toml"
  env -u DEVAGENT_ROOT -u DEVAGENT_TEST_DEVDOC -u DEVAGENT_REPO_ROOT -u DEVAGENT_ACTIVE_PROJECT -u DEVAGENT_PLUGIN_TEMPLATES \
    DA_HOME="$T" HOME="$T/home" \
    bash "${DEVAGENT_REPO_ROOT}/scripts/template.sh" --project tlp list > "$T.out" 2> "$T.err" || rc=$?
  [ "$rc" -eq 0 ]
  # stdout is the base tree's: a dead mr_template override falls through to the
  # plugin row, so the rows are the golden's `unset` block, captured at the base
  want="$(awk '/^== unset rc=0$/ {on=1; next} on && /^--- stdout$/ {s=1; next} s && /^--- stderr$/ {exit} s {print}' \
    "${BATS_TEST_DIRNAME}/fixtures/template-list/golden.txt")"
  got="$(_tlg_subst "$T.out" "$T" "$(cd "${DEVAGENT_REPO_ROOT}" && pwd)")"
  [ -n "$want" ]
  [ "$got" = "$want" ] || { diff <(printf '%s\n' "$want") <(printf '%s\n' "$got"); false; }
  # stderr is the base tree's one dead-override line and nothing else: #1199's
  # E record carries the CR, so get-many no longer fails and warns
  printf "template.sh: WARNING: template_resolve: configured override for 'mr_template' not found: %s/x\\ry (falling through to defaults)\\n" "$T" \
    > "$T.want-err"
  cmp "$T.want-err" "$T.err" || { cat -A "$T.err"; false; }
}

# --- #1331: the post-review template ------------------------------------------

@test "template: redteam_post's record passes the leak gate's review check (#1331)" {
  # loaded here, not at the top: only this test needs the gate's fixture
  load 'lib/bats-helpers'
  load 'lib/post-gate-fixture'
  local tmpl block n want
  tmpl="$(env -u DEVAGENT_PLUGIN_TEMPLATES -u DEVAGENT_REPO_ROOT -u DEVAGENT_TEST_DEVDOC \
    bash "${DEVAGENT_REPO_ROOT}/scripts/template.sh" --project "${DEVAGENT_TEST_PROJECT}" show redteam_post)"
  # the lines the reviewer returns, as the template gives them: the one indented
  # block. The session writes the hash line first (tracker-posts.md, 2 and 3).
  block="$(sed -n 's/^    //p' <<<"$tmpl")"
  [ "$(grep -c . <<<"$block")" -eq 3 ] || { echo "block: $block" >&2; false; }
  pg_setup
  pg_post
  for n in 0 1; do
    printf 'Reviewed-sha256: %s\n' "$("$PG" hash "$POST")" > "$RECORD"
    sed -e 's/<Light|Standard>/Light/' -e "s/<N>/$n/" <<<"$block" >> "$RECORD"
    if grep -q '<' "$RECORD"; then cat "$RECORD" >&2; false; fi
    want=0
    [ "$n" -eq 0 ] || want="$(pg_held)"
    run "$PG" check review "${PG_COMMON[@]}" --record "$RECORD"
    [ "$status" -eq "$want" ] || { echo "n=$n rc=$status: $output" >&2; false; }
    [ "$n" -eq 0 ] || [[ "$output" == *"post-gate: review hold review-blocking"* ]]
  done
}

@test "template: redteam_post states the tier and citation rules (#1331)" {
  local flat
  flat="$(tr -s '[:space:]' ' ' < "${DEVAGENT_REPO_ROOT}/templates/redteam_post.md")"
  grep -qF '20 lines or fewer' <<<"$flat"
  grep -qF '**Light**' <<<"$flat"
  grep -qF '**Standard**' <<<"$flat"
  grep -qF 'A claim with no citation is Blocking.' <<<"$flat"
}

@test "template: redteam_post states the rules for an edit (#1374)" {
  local f="${DEVAGENT_REPO_ROOT}/templates/redteam_post.md" flat t
  flat="$(tr -s '[:space:]' ' ' < "$f")"
  for t in "a comment, or an edit of an issue's body" \
           'Read all of the output of `diff -a --strip-trailing-cr <base> <new>`' \
           "The tier counts those lines, not the file's" \
           'an edit that only removes 21 lines is Standard' \
           'Findings cover the added, changed and removed lines.' \
           'A line that the edit leaves alone is not a finding.' \
           'A claim with no citation in an added or changed line is Blocking.' \
           'For a removed line, say what the issue loses.'; do
    grep -qF -- "$t" <<<"$flat" || { echo "missing: $t" >&2; false; }
  done
  # read before the checks it changes
  [ "$(grep -n "^## An edit of an issue's body\$" "$f" | cut -d: -f1)" -lt "$(grep -n '^## Light$' "$f" | cut -d: -f1)" ]
}

@test "template: redteam_post's line count, run as written (#1374)" {
  local cmd b="$BATS_TEST_TMPDIR/the base.md" n="$BATS_TEST_TMPDIR/the new.md" flat t
  flat="$(tr -s '[:space:]' ' ' < "${DEVAGENT_REPO_ROOT}/templates/redteam_post.md")"
  # shellcheck disable=SC2016  # the backticks are the template's markdown
  cmd="$(grep -oE '`diff [^`]*[|] grep -c [^`]*`' <<<"$flat" | tr -d '`')"
  [ "$(grep -c . <<<"$cmd")" -eq 1 ] || { echo "cmd: $cmd" >&2; false; }
  cmd="${cmd/<base>/\"\$1\"}"
  cmd="${cmd/<new>/\"\$2\"}"
  _lines() { [ "$(bash -c "$cmd" _ "$b" "$n")" = "$1" ] || { echo "want $1: $(bash -c "$cmd" _ "$b" "$n")" >&2; return 1; }; }
  seq -f 'line %g' 1 40 > "$b"
  sed '5,25d' "$b" > "$n"
  _lines 21
  sed '1,10s/line/row/' "$b" > "$n"
  _lines 20
  sed '1,11s/line/row/' "$b" > "$n"
  _lines 22
  # line endings alone are no change
  while IFS= read -r t; do printf '%s\r\n' "$t"; done < "$b" > "$n"
  _lines 0
}
