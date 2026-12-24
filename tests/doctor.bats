#!/usr/bin/env bats

load 'lib/bats-helpers'
load 'lib/doctor-harness'

setup() {
  setup_tmp_devagent_home
  seed_doctor_project
  # #585: default to `enabled` — the quiet state. doctor's superpowers check then
  # emits nothing, so none of this file's substring assertions can be perturbed by
  # it, and no live `claude plugin list` subprocess runs. doctor-recommended.bats is
  # where the other three states are exercised on purpose.
  stub_claude_cli enabled
}
teardown() { teardown_tmp_devagent_home; }

@test "doctor passes on a well-formed setup" {
  run "$PLUGIN_ROOT/scripts/doctor.sh" volk
  [ "$status" -eq 0 ]
  [[ "$output" == *"OK"* ]]
  # #1099: a single-source project says nothing about default_issue_source.
  [[ "$output" != *default_issue_source* ]]
}

@test "doctor flags a missing source_dir" {
  rmdir "$DA_HOME/fake-src"
  run "$PLUGIN_ROOT/scripts/doctor.sh" volk
  [ "$status" -ne 0 ]
  [[ "$output" == *"source_dir"* ]]
}

@test "doctor flags a missing devdoc_dir" {
  rmdir "$DA_HOME/fake-devdoc"
  run "$PLUGIN_ROOT/scripts/doctor.sh" volk
  [ "$status" -ne 0 ]
  [[ "$output" == *"devdoc_dir"* ]]
}

@test "doctor flags missing required field" {
  python3 "$PLUGIN_ROOT/scripts/lib/_toml.py" unset "$DA_HOME/config.toml" project.volk.issue_source.repo
  run "$PLUGIN_ROOT/scripts/doctor.sh" volk
  [ "$status" -ne 0 ]
  [[ "$output" == *"issue_source.repo"* ]]
}

@test "doctor flags missing state file" {
  rm "$DA_HOME/state/volk.toml"
  run "$PLUGIN_ROOT/scripts/doctor.sh" volk
  [ "$status" -ne 0 ]
  [[ "$output" == *"state"* ]]
}

@test "doctor flags drifted secrets dir mode" {
  chmod 755 "$DA_HOME/secrets"
  run "$PLUGIN_ROOT/scripts/doctor.sh" volk
  [ "$status" -ne 0 ]
  [[ "$output" == *"secrets"* ]]
}

@test "doctor flags unknown checklist_template" {
  python3 "$PLUGIN_ROOT/scripts/lib/_toml.py" set "$DA_HOME/config.toml" defaults.checklist_template '"no-such"'
  run "$PLUGIN_ROOT/scripts/doctor.sh" volk
  [ "$status" -ne 0 ]
  [[ "$output" == *"template"* ]]
}

@test "doctor without project arg runs against all projects" {
  run "$PLUGIN_ROOT/scripts/doctor.sh"
  [ "$status" -eq 0 ]
  [[ "$output" == *"volk"* ]]
}

@test "doctor fails when config does not exist" {
  rm "$DA_HOME/config.toml"
  run "$PLUGIN_ROOT/scripts/doctor.sh"
  [ "$status" -ne 0 ]
  [[ "$output" == *"config"* ]]
}

_seed_316_active_issue() {   # $1 = branch-step glyph (x = corrupt, ' ' = fresh)
  mkdir -p "$DA_HOME/fake-devdoc/Issue-1"
  cat > "$DA_HOME/fake-devdoc/Issue-1/checklist.md" <<CL
## Revision 1

- [x]  0. pull
- [$1]  8. branch
- [ ] 12. commit
CL
  state_set volk active_issue Issue-1
  state_set volk issue_dir "$DA_HOME/fake-devdoc/Issue-1"
  # branch key left absent => empty (the resume-after-cleanup state)
}

@test "doctor flags an active issue whose branch step is done but has no branch (#316)" {
  _seed_316_active_issue x
  run "$PLUGIN_ROOT/scripts/doctor.sh" volk
  [ "$status" -ne 0 ]
  [[ "$output" == *"316"* ]]
}

@test "doctor does NOT flag a fresh active issue (branch step pending, empty branch) (#316)" {
  _seed_316_active_issue ' '
  run "$PLUGIN_ROOT/scripts/doctor.sh" volk
  [ "$status" -eq 0 ]
  [[ "$output" != *"316"* ]]
}

_seed_329_active_issue() {   # $1 = commit-step glyph (' ' = divergent, x = coherent)
  mkdir -p "$DA_HOME/fake-devdoc/Issue-1"
  cat > "$DA_HOME/fake-devdoc/Issue-1/checklist.md" <<CL
## Revision 1

- [x]  0. pull
- [x]  8. branch
- [$1] 12. commit
CL
  state_set volk active_issue Issue-1
  state_set volk issue_dir "$DA_HOME/fake-devdoc/Issue-1"
  state_set volk branch "fix/1-real"      # so the #316 coherence check passes
  state_set volk last_step_name "commit"  # state claims commit is the last step
}

@test "doctor flags last_step vs checklist divergence (#329)" {
  _seed_329_active_issue ' '   # state says commit done; checklist commit unmarked
  run "$PLUGIN_ROOT/scripts/doctor.sh" volk
  [ "$status" -ne 0 ]
  [[ "$output" == *"step coherence"*"last_step_name=commit"* ]]
}

@test "doctor does NOT flag when last_step matches the checklist (#329)" {
  _seed_329_active_issue x     # commit step [x] agrees with state
  run "$PLUGIN_ROOT/scripts/doctor.sh" volk
  [ "$status" -eq 0 ]
  [[ "$output" == *"step coherence (Issue-1)"*"OK"* ]] || [[ "$output" == *"OK"*"step coherence"* ]]
}

@test "doctor does NOT flag a HEALTHY branched issue (recorded branch + branch step done) (#316 regression)" {
  # The false-positive axis the first cut missed: a normal in-progress issue has
  # a NON-EMPTY recorded branch AND branch step [x]. The #316 check must pass it.
  # (Catches doctor calling state_ctx_get without sourcing active.sh — that made
  # the branch read empty always and flagged every healthy issue.)
  _seed_316_active_issue x
  state_set volk branch "fix/1-real"
  run "$PLUGIN_ROOT/scripts/doctor.sh" volk
  [ "$status" -eq 0 ]
  [[ "$output" != *"316"* ]]
  [[ "$output" == *"state coherence"*"OK"* ]] || [[ "$output" == *"OK"*"state coherence"* ]] || [[ "$output" == *"coherence (Issue-1) OK"* ]]
}

@test "doctor reports the git-reflex guard state, never failing on off then ON (#352)" {
  run "$PLUGIN_ROOT/scripts/doctor.sh" volk
  [[ "$output" == *"git-reflex guard"* ]]
  [[ "$output" == *"off"* ]]
  # Enabling it in [defaults] flips the report to ON — still not a failure.
  python3 "$PLUGIN_ROOT/scripts/lib/_toml.py" set-bool "$DA_HOME/config.toml" defaults.git_guard true
  run "$PLUGIN_ROOT/scripts/doctor.sh" volk
  [[ "$output" == *"git-reflex guard"* ]]
  [[ "$output" == *"ON"* ]]
}

@test "doctor reports OFF and FAILs when git_guard=true has a trailing comment the hook rejects (#432)" {
  # A valid-TOML `git_guard = true  # note`: tomllib parses it as true, but the
  # hook's awk gate requires a LITERALLY BARE line — so the hook stays off while a
  # naive tomllib-only doctor would report ON. doctor must side with the hook.
  # (Insert via awk, not `sed -i` — that would trip the #429 state-TOML canary.)
  awk '/^\[defaults\]/{print; print "git_guard = true  # note"; next} {print}' \
    "$DA_HOME/config.toml" > "$DA_HOME/config.toml.tmp" && mv "$DA_HOME/config.toml.tmp" "$DA_HOME/config.toml"

  run "$PLUGIN_ROOT/scripts/doctor.sh" volk
  [[ "$output" == *"git-reflex guard"* ]]
  [[ "$output" == *"OFF despite git_guard=true"* ]]        # divergence surfaced
  [[ "$output" == *"FAIL"*"git-reflex guard"* ]] || [[ "$output" == *"FAIL git-reflex guard: OFF despite"* ]]
  # never reports ON for a hook that will not fire
  [[ "$output" != *"git-reflex guard: ON"* ]]
}

@test "doctor reports ON when git_guard=true is a literally bare line (#432 agreement)" {
  # set-bool writes the canonical bare `git_guard = true` — the hook's gate accepts
  # it, so doctor and the hook AGREE on ON.
  python3 "$PLUGIN_ROOT/scripts/lib/_toml.py" set-bool "$DA_HOME/config.toml" defaults.git_guard true
  run "$PLUGIN_ROOT/scripts/doctor.sh" volk
  [[ "$output" == *"git-reflex guard: ON"* ]]
  [[ "$output" != *"OFF despite"* ]]
}

@test "doctor's git_guard awk gate is byte-identical to the hook's (drift canary, #432/#433)" {
  # doctor replicates the hook's per-project awk gate (#433); if either drifts, the
  # ON/off divergence class #432 fixed silently reopens. Extract the WHOLE gate block
  # (from `awk -v proj=` through the `END { exit((ps …` line — incl. the `/^\[/`
  # section trigger that makes subtable scoping work) and compare it trimmed, so ANY
  # change to one file's gate — value rules OR section handling — fails.
  # Capture the awk PROGRAM BODY only (from the line AFTER `awk -v proj=` — the
  # invocation line differs by shell var name — through the `END { exit((ps …` line).
  _extract_gate() {
    awk '/awk -v proj=/{f=1; next} f{print} /END \{ exit\(\(ps/{exit}' "$1" | sed 's/^[[:space:]]*//'
  }
  local hook_gate doctor_gate
  hook_gate="$(_extract_gate "$PLUGIN_ROOT/hooks/git-guard.sh")"
  doctor_gate="$(_extract_gate "$PLUGIN_ROOT/scripts/doctor.sh")"
  [ -n "$hook_gate" ]
  [[ "$hook_gate" == *'/^\['* ]]                 # the section-trigger line is captured
  [ "$hook_gate" = "$doctor_gate" ] || { echo "gate DRIFT:"; diff <(echo "$hook_gate") <(echo "$doctor_gate"); false; }
}

# --- #1234: doctor clears the hook stamps ----------------------------------------

_gg_repo() {   # a dirty repo for git-guard's deny shape
  GGR="$BATS_TEST_TMPDIR/ggr"; mkdir -p "$GGR"; git -C "$GGR" init -q
  ( cd "$GGR" && echo base > f && git add f \
      && git -c user.email=t@t -c user.name=t commit -q -m base && echo dirty >> f )
  printf '#!%s\nprintf "%%s\\n" "$1" >> "%s"\n' "$BASH" "$BATS_TEST_TMPDIR/slow.log" > "$BATS_TEST_TMPDIR/logger"
  chmod +x "$BATS_TEST_TMPDIR/logger"
}
# _gg — rc 0 iff git-guard denies `git stash` on the dirty repo (seam logs slow paths).
_gg() {
  printf '{"tool_input":{"command":"git stash"},"cwd":"%s"}' "$GGR" \
    | DEVAGENT_TEST_HOOK_STAMP_SEAM="$BATS_TEST_TMPDIR/logger" bash "$PLUGIN_ROOT/hooks/git-guard.sh" 2>/dev/null
  [ "$?" -eq 2 ]
}
_slowcount() { if [ -f "$BATS_TEST_TMPDIR/slow.log" ]; then grep -c . "$BATS_TEST_TMPDIR/slow.log" || true; else echo 0; fi; }
_gg_line() {   # _gg_line <line|""> — set the [defaults] git_guard line in the seeded config
  # awk + mv, not `sed -i` (the #429 state-TOML canary), as the #432 leg above does.
  awk -v line="$1" '/git_guard/ {next} {print} /^\[defaults\]/ && line != "" {print line}' \
    "$DA_HOME/config.toml" > "$DA_HOME/config.toml.tmp" && mv "$DA_HOME/config.toml.tmp" "$DA_HOME/config.toml"
}
_backdate_cfg() { touch -d "@$(( $(date +%s) - 120 ))" "$DA_HOME/config.toml"; }

@test "doctor removes the hook stamps when it runs (#1234)" {
  mkdir -p "$DA_HOME/state/hook-stamps"
  printf 'git_guard _pointer off 1795000000\n' > "$DA_HOME/state/hook-stamps/git_guard._pointer"
  run "$PLUGIN_ROOT/scripts/doctor.sh" volk
  [ ! -e "$DA_HOME/state/hook-stamps" ]
  [[ "$output" != *hook-stamps* ]]          # silent
}

@test "doctor's git_guard report agrees with git-guard's decision through a stamp (#1234)" {
  _gg_repo
  export DEVAGENT_ACTIVE_PROJECT=volk
  local line on gg a
  for line in '' 'git_guard = true' 'git_guard = true  # note'; do
    rm -rf "$DA_HOME/state/hook-stamps"
    _gg_line "$line"; _backdate_cfg
    _gg || true                               # prime the stamp
    run "$PLUGIN_ROOT/scripts/doctor.sh" volk
    if [[ "$output" == *"git-reflex guard: ON"* ]]; then on=1; else on=0; fi
    if _gg; then gg=1; else gg=0; fi          # rebuilds: doctor cleared the stamp
    [ "$on" -eq "$gg" ] || { echo "line <<<$line>>>: doctor ON=$on git-guard deny=$gg" >&2; false; }
    a=$(_slowcount)
    if _gg; then gg=1; else gg=0; fi          # the rebuilt stamp answers
    [ "$on" -eq "$gg" ] || { echo "line <<<$line>>>: warm call deny=$gg, doctor ON=$on" >&2; false; }
    [ "$(_slowcount)" = "$a" ] || { echo "line <<<$line>>>: warm call took the slow path" >&2; false; }
  done
}

@test "doctor forces a rebuild past the known gap (#1234)" {
  _gg_repo
  export DEVAGENT_ACTIVE_PROJECT=volk
  _gg_line ''; _backdate_cfg
  run _gg; [ "$status" -ne 0 ]                       # fresh off stamp for volk
  [ -f "$DA_HOME/state/hook-stamps/git_guard.volk" ]
  # Enable the guard with an mtime OLDER than the stamp (mv of a prepared file).
  _gg_line 'git_guard = true'; _backdate_cfg
  run _gg; [ "$status" -ne 0 ]                       # the documented gap: still allows
  run "$PLUGIN_ROOT/scripts/doctor.sh" volk
  [[ "$output" == *"git-reflex guard: ON"* ]]
  run _gg; [ "$status" -eq 0 ]                       # denies after doctor's clear
}

# --- #611: seed canary + fixture coverage rows -------------------------------

@test "doctor: seed canary row is OK for a public-only config (#611)" {
  run "$PLUGIN_ROOT/scripts/doctor.sh" volk
  [ "$status" -eq 0 ]
  [[ "$output" == *"OK   seed carries no private project name"* ]]
  [[ "$output" != *"INFO private project"* ]]
}

@test "doctor: potholes_workflow register row per project — not configured / absent / present (#611)" {
  run "$PLUGIN_ROOT/scripts/doctor.sh" volk
  [[ "$output" == *"OK   potholes_workflow register: not configured"* ]]
  python3 "$PLUGIN_ROOT/scripts/lib/_toml.py" set "$DA_HOME/config.toml" paths.potholes_workflow "\"$DA_HOME/wf.md\""
  run "$PLUGIN_ROOT/scripts/doctor.sh" volk
  [[ "$output" == *"OK   potholes_workflow register: $DA_HOME/wf.md (absent"* ]]
  printf '# WF\n' > "$DA_HOME/wf.md"
  run "$PLUGIN_ROOT/scripts/doctor.sh" volk
  [[ "$output" == *"OK   potholes_workflow register: $DA_HOME/wf.md"* ]]
  [[ "$output" != *"(absent"* ]]
}

@test "doctor: register contract row per PRESENT layer — a pre-existing violation WARNs naming <file>:<line> (#613 redmr)" {
  python3 "$PLUGIN_ROOT/scripts/lib/_toml.py" set "$DA_HOME/config.toml" paths.potholes_workflow "\"$DA_HOME/wf.md\""
  printf '%s\n' '# WF' '' '## S' '- a bare token in the shared layer (Issue-1).' > "$DA_HOME/wf.md"
  mkdir -p "$DA_HOME/fake-devdoc/templates"
  printf '%s\n' '# P' '' '## S' '- a clean project line (Issue-2).' > "$DA_HOME/fake-devdoc/templates/potholes.md"
  run "$PLUGIN_ROOT/scripts/doctor.sh" volk
  [[ "$output" == *"WARN potholes register contract (workflow layer)"*"$DA_HOME/wf.md:4: workflow-layer token 'Issue-1' must be '<project> Issue-N'"*"DEFERs"* ]]
  [[ "$output" == *"OK   potholes register contract (project layer): $DA_HOME/fake-devdoc/templates/potholes.md"* ]]
  printf '%s\n' '# WF' '' '## S' '- a qualified token (volk Issue-1).' > "$DA_HOME/wf.md"
  run "$PLUGIN_ROOT/scripts/doctor.sh" volk
  [[ "$output" == *"OK   potholes register contract (workflow layer): $DA_HOME/wf.md"* ]]
  [[ "$output" != *"WARN potholes register contract"* ]]
  rm -f "$DA_HOME/wf.md" "$DA_HOME/fake-devdoc/templates/potholes.md"       # absent layers: no contract row at all
  run "$PLUGIN_ROOT/scripts/doctor.sh" volk
  [[ "$output" != *"potholes register contract"* ]]
}

@test "doctor: the private-name check FAILS closed when its fixture is missing (#611 red-team r2)" {
  # Run a COPY of the plugin with the fixture removed: doctor derives PLUGIN_ROOT from its own path.
  cp -r "$PLUGIN_ROOT" "$BATS_TEST_TMPDIR/plugin"
  rm -f "$BATS_TEST_TMPDIR/plugin/tests/fixtures/private-project-names.txt"
  run "$BATS_TEST_TMPDIR/plugin/scripts/doctor.sh" volk
  [ "$status" -ne 0 ]
  [[ "$output" == *"FAIL seed carries no private project name"*"fixture"* ]]
}

@test "doctor: a non-public project key absent from the suite fixture is INFO only — never a nudge to add it to the public repo (#611 red-team)" {
  python3 "$PLUGIN_ROOT/scripts/lib/_toml.py" set "$DA_HOME/config.toml" project.zzqnew.source_dir '"/tmp"'
  run "$PLUGIN_ROOT/scripts/doctor.sh" volk
  [ "$status" -eq 0 ]
  [[ "$output" == *"INFO private project(s) checked live only"*zzqnew* ]]
  [[ "$output" != *"WARN private-project"* ]]
  [[ "$output" != *"fixture list covers"* ]]
}
# No doctor test asserts a hit against the LIVE seed: #613 curated it, and
# tests/potholes-seed-canary.bats asserts the live seed is clean. The predicate's ability to
# fire is proven by the planted control in potholes-seed-canary.bats.

# ---- #710: the tracker stage mapping (warn-only) ----

# _tracker_setup: transition_issue on, the skeleton's issue_workflow, and a stub
# backend dir whose state-exists logs each call and answers rc-<target> (spaces
# as _), else $STUB_DIR/rc, else 0.
_tracker_setup() {
  printf '%s\n' '' '[project.volk.permissions]' 'transition_issue = true' \
    '' '[project.volk.issue_workflow]' 'on_draft_start = "In Progress"' \
    'on_ship = "In Review"' 'on_merge = "Done"' >> "$DA_HOME/config.toml"
  STUB_DIR="$BATS_TEST_TMPDIR/issue"
  mkdir -p "$STUB_DIR"
  cat > "$STUB_DIR/github.sh" <<STUB
#!/usr/bin/env bash
echo "\$*" >> "$STUB_DIR/calls"
[ "\$1" = state-exists ] || exit 2
f="$STUB_DIR/rc-\$(printf '%s' "\$3" | tr ' ' _)"
[ -f "\$f" ] && exit "\$(cat "\$f")"
exit "\$(cat "$STUB_DIR/rc" 2>/dev/null || echo 0)"
STUB
  chmod +x "$STUB_DIR/github.sh"
  export DEVAGENT_ISSUE_BACKEND_DIR="$STUB_DIR"
}

@test "doctor warns, never fails, on a mapped state missing on the tracker (#710)" {
  _tracker_setup
  echo 4 > "$STUB_DIR/rc-In_Review"
  run "$PLUGIN_ROOT/scripts/doctor.sh" volk
  [ "$status" -eq 0 ]
  [[ "$output" == *"WARN tracker state on_ship → 'In Review' on gnuradio/volk — label not found on the tracker — create it (devagent never creates it) or change [project.volk.issue_workflow] on_ship"* ]]
  [[ "$output" == *"OK   tracker state on_merge → 'Done' on gnuradio/volk"* ]]
}

@test "doctor OKs present mapped states (#710)" {
  _tracker_setup
  run "$PLUGIN_ROOT/scripts/doctor.sh" volk
  [ "$status" -eq 0 ]
  [[ "$output" == *"OK   tracker state on_draft_start → 'In Progress' on gnuradio/volk"* ]]
  [[ "$output" == *"OK   tracker state on_ship → 'In Review' on gnuradio/volk"* ]]
  [[ "$output" == *"OK   tracker state on_merge → 'Done' on gnuradio/volk"* ]]
  grep -qxF 'state-exists gnuradio/volk In Review' "$STUB_DIR/calls"
  [ "$(wc -l < "$STUB_DIR/calls")" -eq 3 ]
}

@test "doctor skips the tracker check when unreachable, after one call (#710)" {
  _tracker_setup
  echo 1 > "$STUB_DIR/rc"
  run "$PLUGIN_ROOT/scripts/doctor.sh" volk
  [ "$status" -eq 0 ]
  [[ "$output" == *"SKIP tracker states on gnuradio/volk — tracker unreachable or unauthenticated (state-exists exit 1); mapped states not checked"* ]]
  [ "$(grep -c 'SKIP tracker states' <<<"$output")" -eq 1 ]
  [ "$(wc -l < "$STUB_DIR/calls")" -eq 1 ]
}

@test "doctor skips a backend without state-exists (#710)" {
  _tracker_setup
  echo 78 > "$STUB_DIR/rc"
  run "$PLUGIN_ROOT/scripts/doctor.sh" volk
  [ "$status" -eq 0 ]
  [[ "$output" == *"SKIP tracker states on gnuradio/volk — backend has no state-exists"* ]]
  [ "$(wc -l < "$STUB_DIR/calls")" -eq 1 ]
}

@test "doctor makes no tracker call unless transition_issue is true (#710)" {
  _tracker_setup
  python3 "$PLUGIN_ROOT/scripts/lib/_toml.py" set-bool "$DA_HOME/config.toml" project.volk.permissions.transition_issue false
  run "$PLUGIN_ROOT/scripts/doctor.sh" volk
  [ "$status" -eq 0 ]
  [ ! -e "$STUB_DIR/calls" ]
  run grep -F 'tracker state' <<<"$output"
  [ "$status" -eq 1 ]
}

@test "doctor warns on unread label keys, the retired namespace key and the nested §3.2 table (#710)" {
  printf '%s\n' '' '[project.volk.github_labels]' 'in_progress = "status: wip"' 'on_ship = "In Review"' \
    '' '[project.volk.gitlab_labels]' 'remove_others_in_namespace = "status::"' \
    '' '[project.volk.issue_workflow.github_labels]' 'in_review = "In Review"' >> "$DA_HOME/config.toml"
  run "$PLUGIN_ROOT/scripts/doctor.sh" volk
  [ "$status" -eq 0 ]
  [[ "$output" == *"WARN project.volk.github_labels.in_progress — not read: stage keys are on_draft_start, on_ship, on_merge (#710)"* ]]
  [[ "$output" == *"WARN project.volk.gitlab_labels.remove_others_in_namespace — retired (#710): a transition now removes the other mapped stage labels; delete this key"* ]]
  [[ "$output" == *"WARN project.volk.issue_workflow.github_labels — nested label table is not read; move its entries to [project.volk.github_labels] keyed on_draft_start/on_ship/on_merge (#710)"* ]]
  # a key that IS read draws no warning
  run grep -F 'github_labels.on_ship' <<<"$output"
  [ "$status" -eq 1 ]
}

@test "doctor warns on a set retired env override (#710)" {
  DEVAGENT_GITLAB_LABEL_NAMESPACE="status::" run "$PLUGIN_ROOT/scripts/doctor.sh" volk
  [ "$status" -eq 0 ]
  [[ "$output" == *"WARN env DEVAGENT_GITLAB_LABEL_NAMESPACE — retired (#710), ignored; unset it"* ]]
}

@test "doctor warns on a set live per-stage override (#710)" {
  DEVAGENT_GITHUB_LABEL_ON_SHIP="Shipped" run "$PLUGIN_ROOT/scripts/doctor.sh" volk
  [ "$status" -eq 0 ]
  [[ "$output" == *"WARN env DEVAGENT_GITHUB_LABEL_ON_SHIP — process-global override active: every project's on_ship writes 'Shipped'"* ]]
}

# ---- #885: merge_mr now gates mergemr, not mergetoall -----------------------

@test "doctor warns on merge_mr without merge_to_all_prs (#885)" {
  printf '%s\n' '' '[project.volk.permissions]' 'merge_mr = true' >> "$DA_HOME/config.toml"
  run "$PLUGIN_ROOT/scripts/doctor.sh" volk
  [ "$status" -eq 0 ]
  [[ "$output" == *'WARN project.volk.permissions.merge_mr — `merge_mr` now approves merging the PR at step 20; set `merge_to_all_prs` to keep gating mergetoall (or ignore this if you do not use mergetoall)'* ]]
}

@test "doctor's merge_mr warning for a false merge_mr does not say it approves merging (#885)" {
  printf '%s\n' '' '[project.volk.permissions]' 'merge_mr = false' >> "$DA_HOME/config.toml"
  run "$PLUGIN_ROOT/scripts/doctor.sh" volk
  [ "$status" -eq 0 ]
  [[ "$output" == *'WARN project.volk.permissions.merge_mr — `merge_mr` no longer gates mergetoall; set `merge_to_all_prs` to keep that gate (or ignore this if you do not use mergetoall)'* ]]
  [[ "$output" != *"now approves merging"* ]]
}

@test "doctor is silent on merge_mr when merge_to_all_prs is also set (#885)" {
  printf '%s\n' '' '[project.volk.permissions]' 'merge_mr = true' 'merge_to_all_prs = false' >> "$DA_HOME/config.toml"
  run "$PLUGIN_ROOT/scripts/doctor.sh" volk
  [ "$status" -eq 0 ]
  [[ "$output" != *"merge_to_all_prs"* ]]
  # and with neither key set: no warning either
  python3 "$PLUGIN_ROOT/scripts/lib/_toml.py" unset "$DA_HOME/config.toml" project.volk.permissions.merge_mr
  python3 "$PLUGIN_ROOT/scripts/lib/_toml.py" unset "$DA_HOME/config.toml" project.volk.permissions.merge_to_all_prs
  run "$PLUGIN_ROOT/scripts/doctor.sh" volk
  [ "$status" -eq 0 ]
  [[ "$output" != *"merge_to_all_prs"* ]]
}

@test "doctor warns on a checklist override with ship and no mergemr row (#885)" {
  mkdir -p "$DA_HOME/fake-devdoc/templates"
  grep -v '^- \[.\] 20\. mergemr$' "$PLUGIN_ROOT/templates/checklist-standard.md" \
    > "$DA_HOME/fake-devdoc/templates/checklist-standard.md"
  grep -v '^- \[.\] 20\. mergemr$' "$PLUGIN_ROOT/templates/revision_block.md" \
    > "$DA_HOME/fake-devdoc/templates/revision_block.md"
  # positive control: the plugin copies DO carry the row the fixture strips
  grep -q '^- \[ \] 20\. mergemr$' "$PLUGIN_ROOT/templates/checklist-standard.md"
  grep -q '^- \[ \] 20\. mergemr$' "$PLUGIN_ROOT/templates/revision_block.md"
  # an override that keeps the row draws no warning
  cp "$PLUGIN_ROOT/templates/checklist-perf.md" "$DA_HOME/fake-devdoc/templates/checklist-perf.md"
  run "$PLUGIN_ROOT/scripts/doctor.sh" volk
  [ "$status" -eq 0 ]
  [[ "$output" == *"WARN checklist-standard — checklist override $DA_HOME/fake-devdoc/templates/checklist-standard.md has no mergemr row; the merge step will not run or gate closeout (#885)"* ]]
  [[ "$output" == *"WARN revision_block — checklist override $DA_HOME/fake-devdoc/templates/revision_block.md has no mergemr row; the merge step will not run or gate closeout (#885)"* ]]
  [[ "$output" != *"checklist-perf.md has no mergemr row"* ]]
}

@test "doctor warns on a checklist-starter override with ship and no mergemr row (#989)" {
  mkdir -p "$DA_HOME/fake-devdoc/templates"
  # positive control: the plugin copy DOES carry the row the fixture strips
  grep -q '^- \[ \] 20\. mergemr$' "$PLUGIN_ROOT/templates/checklist-starter.md"
  grep -v '^- \[.\] 20\. mergemr$' "$PLUGIN_ROOT/templates/checklist-starter.md" \
    > "$DA_HOME/fake-devdoc/templates/checklist-starter.md"
  grep -q '^- \[ \] 18\. ship$' "$DA_HOME/fake-devdoc/templates/checklist-starter.md"
  run "$PLUGIN_ROOT/scripts/doctor.sh" volk
  [ "$status" -eq 0 ]
  [[ "$output" == *"WARN checklist-starter — checklist override $DA_HOME/fake-devdoc/templates/checklist-starter.md has no mergemr row; the merge step will not run or gate closeout (#885)"* ]]
}

@test "doctor does not warn on an oneshot override (no ship row) (#885)" {
  mkdir -p "$DA_HOME/fake-devdoc/templates"
  cp "$PLUGIN_ROOT/templates/checklist-oneshot.md" "$DA_HOME/fake-devdoc/templates/checklist-oneshot.md"
  run grep -q '^- \[.\] [0-9]*\. ship$' "$DA_HOME/fake-devdoc/templates/checklist-oneshot.md"
  [ "$status" -eq 1 ]
  run "$PLUGIN_ROOT/scripts/doctor.sh" volk
  [ "$status" -eq 0 ]
  [[ "$output" != *"has no mergemr row"* ]]
}

# --- #731: transcript retention and the archive's last-run stamp (warn-only) ---

@test "doctor WARNs when cleanupPeriodDays is absent, 30 or not a number (#731)" {
  local s="$CLAUDE_CONFIG_DIR/settings.json" tail="; Claude Code deletes transcripts older than this (default 30). Set it above 30, e.g. 99999"
  rm -f "$s"
  run "$PLUGIN_ROOT/scripts/doctor.sh" volk
  [ "$status" -eq 0 ]
  [[ "$output" == *"WARN claude transcript retention — cleanupPeriodDays is not set in $s$tail"* ]]
  printf '{"cleanupPeriodDays": 30}\n' > "$s"
  run "$PLUGIN_ROOT/scripts/doctor.sh" volk
  [ "$status" -eq 0 ]
  [[ "$output" == *"WARN claude transcript retention — cleanupPeriodDays is 30 in $s$tail"* ]]
  printf '{"cleanupPeriodDays": "x"}\n' > "$s"
  run "$PLUGIN_ROOT/scripts/doctor.sh" volk
  [ "$status" -eq 0 ]
  [[ "$output" == *"WARN claude transcript retention — cleanupPeriodDays is not a number in $s$tail"* ]]
  local v
  for v in 31 99999; do
    printf '{"cleanupPeriodDays": %s}\n' "$v" > "$s"
    run "$PLUGIN_ROOT/scripts/doctor.sh" volk
    [ "$status" -eq 0 ]
    [[ "$output" != *"transcript retention"* ]]
  done
}

@test "doctor WARNs when the archive's last-run is missing or older than 7 days (#731)" {
  local a="$BATS_TEST_TMPDIR/archive" stamp="$BATS_TEST_TMPDIR/archive/h1/last-run"
  # No [archive]: no line.
  run "$PLUGIN_ROOT/scripts/doctor.sh" volk
  [ "$status" -eq 0 ]
  [[ "$output" != *"transcript archive"* ]]
  printf '\n[archive]\ntranscripts_dir = "%s"\nhost_id = "h1"\n' "$a" >> "$DA_HOME/config.toml"
  run "$PLUGIN_ROOT/scripts/doctor.sh" volk
  [ "$status" -eq 0 ]
  [[ "$output" == *"WARN transcript archive — no last-run stamp at $stamp; run scripts/archive-transcripts.sh"* ]]
  [ ! -e "$a" ]                                   # doctor is a pure read: nothing created
  mkdir -p "$a/h1"
  date -u -d '8 days ago' +%Y-%m-%dT%H:%M:%SZ > "$stamp"
  run "$PLUGIN_ROOT/scripts/doctor.sh" volk
  [ "$status" -eq 0 ]
  [[ "$output" == *"WARN transcript archive — last run 8 days ago ($stamp); run scripts/archive-transcripts.sh"* ]]
  date -u +%Y-%m-%dT%H:%M:%SZ > "$stamp"
  run "$PLUGIN_ROOT/scripts/doctor.sh" volk
  [ "$status" -eq 0 ]
  [[ "$output" != *"transcript archive"* ]]
  [ "$(ls -A "$a/h1")" = last-run ]               # still nothing but the stamp
}

@test "doctor WARNs with the refusal when [archive] would be refused (#731)" {
  local t="$PLUGIN_ROOT/.archive-731-probe"       # inside the plugin's git work tree; never created
  printf '\n[archive]\ntranscripts_dir = "%s"\nhost_id = "h1"\n' "$t" >> "$DA_HOME/config.toml"
  run "$PLUGIN_ROOT/scripts/doctor.sh" volk
  [ "$status" -eq 0 ]
  [[ "$output" == *"WARN transcript archive — [archive].transcripts_dir is inside a git work tree ("* ]]
  [ ! -e "$t" ]
}

# _dis_key <value> — set default_issue_source inside [project.volk] through the
# TOML helper (never an append, which lands in a sub-table; never sed -i, #335).
_dis_key() {
  python3 "$PLUGIN_ROOT/scripts/lib/_toml.py" set "$DA_HOME/config.toml" project.volk.default_issue_source "$1"
}

_add_fork_source() {
  cat >> "$DA_HOME/config.toml" <<'TOML'

[project.volk.issue_source_fork]
backend    = "github"
repo       = "mtibbits/volk"
dir_prefix = "Issue-Fork-"
TOML
}

@test "doctor FAILs default_issue_source = \"upstream\" naming the key (#1099)" {
  _dis_key upstream
  run "$PLUGIN_ROOT/scripts/doctor.sh" volk
  [ "$status" -eq 1 ]
  [[ "$output" == *"  FAIL project.volk.default_issue_source — must be \"origin\" or \"fork\", got: 'upstream'"* ]]
}

@test "doctor FAILs default_issue_source = \"fork\" with no fork source (#1099)" {
  _dis_key fork
  run "$PLUGIN_ROOT/scripts/doctor.sh" volk
  [ "$status" -eq 1 ]
  [[ "$output" == *'  FAIL project.volk.default_issue_source — is "fork" but [project.volk.issue_source_fork] has no backend configured'* ]]
}

@test "doctor FAILs a table-valued default_issue_source (#1099)" {
  _add_fork_source
  printf '\n[project.volk.default_issue_source]\nv = "fork"\n' >> "$DA_HOME/config.toml"
  run "$PLUGIN_ROOT/scripts/doctor.sh" volk
  [ "$status" -eq 1 ]
  [[ "$output" == *'  FAIL project.volk.default_issue_source — must be "origin" or "fork", got a table'* ]]
  [[ "$output" != *"WARN project.volk.default_issue_source"* ]]
}

@test "doctor WARNs both sources with no default_issue_source (#1099)" {
  _add_fork_source
  run "$PLUGIN_ROOT/scripts/doctor.sh" volk
  [ "$status" -eq 0 ]
  [[ "$output" == *'  WARN project.volk.default_issue_source — unset while both [project.volk.issue_source] and [project.volk.issue_source_fork] are configured: a flagless /devagent:pull falls back to origin, and adding or removing a source changes that; set default_issue_source = "origin" or "fork"'* ]]
}

@test "doctor OKs a valid default_issue_source (#1099)" {
  _dis_key fork
  _add_fork_source
  run "$PLUGIN_ROOT/scripts/doctor.sh" volk
  [ "$status" -eq 0 ]
  [[ "$output" == *"  OK   project.volk.default_issue_source (fork)"* ]]
  [[ "$output" != *"WARN project.volk.default_issue_source"* ]]
}

# #932: the watchdog's limits. The per-value matrix is tests/watchdog-config.bats;
# these two pin where the rows appear: [defaults] in the global block, which
# aborts the per-project checks on a failure, and the project's keys under its own.
_wd_set() { python3 "$PLUGIN_ROOT/scripts/lib/_toml.py" set-int "$DA_HOME/config.toml" "$1" "$2"; }

@test "doctor OKs the watchdog limits in [defaults] and in a project (#932)" {
  _wd_set defaults.watchdog_no_progress_secs 900
  _wd_set defaults.watchdog_silent_max_secs 1800
  _wd_set project.volk.watchdog_telemetry_secs 60
  _wd_set project.volk.analyze_silent_secs 1800
  run "$PLUGIN_ROOT/scripts/doctor.sh"
  [ "$status" -eq 0 ]
  [[ "$output" == *"  OK   defaults.watchdog_no_progress_secs"*"[project: volk]"*"  OK   project.volk.watchdog_telemetry_secs"* ]]
  [[ "$output" == *"  OK   defaults.watchdog_silent_max_secs"* ]]
  [[ "$output" == *"  OK   project.volk.analyze_silent_secs"* ]]
}

@test "doctor fails a [defaults] limit before the per-project checks and a project-level maximum under the project (#932)" {
  _wd_set project.volk.watchdog_silent_max_secs 7200
  run "$PLUGIN_ROOT/scripts/doctor.sh" volk
  [ "$status" -eq 1 ]
  [[ "$output" == *"[project: volk]"*"  FAIL project.volk.watchdog_silent_max_secs — the silent-window maximum is set in [defaults] only"* ]]
  _wd_set defaults.watchdog_telemetry_secs 0
  run "$PLUGIN_ROOT/scripts/doctor.sh" volk
  [ "$status" -eq 1 ]
  [[ "$output" == *"  FAIL defaults.watchdog_telemetry_secs — must be an integer number of seconds from 1 to 604800, got '0'"* ]]
  [[ "$output" == *"aborting per-project checks"* ]]
  [[ "$output" != *"[project: volk]"* ]]
}

# #973 — runs whose wrapper is gone. The entry is written by hand; the carrier is a
# real process that lists its token.
seed_wrapped_run() {
  local id=0f8fad5b-d9cb-469f-a165-70867728950e gone
  RUN_DIR="$DA_HOME/state/watchdog/$id"
  mkdir -p "$RUN_DIR"
  env DEVAGENT_RUN_TOKEN=tok-973 sleep 120 > /dev/null 2>&1 3>&- < /dev/null &
  CARRIER=$!
  true & gone=$!
  wait "$gone"
  # shellcheck source=/dev/null
  source "$PLUGIN_ROOT/scripts/lib/runs.sh"
  runs_boot_id
  runs_proc_start "$CARRIER"
  printf '%s\n' v1 "session=$id" project=volk issue=Issue-7 run=1700000000-42 token=tok-973 \
    "boot=$RUNS_BOOT" "wrapper_pid=$gone" wrapper_start=1 "log=$DA_HOME/x.log" 'cmd=secret-looking command' \
    "run_pid=$CARRIER" "run_start=$RUNS_START" > "$RUN_DIR/run.1700000000-42"
}

@test "doctor lists an entry whose wrapper is gone and ends nothing (#973)" {
  [[ "$OSTYPE" == linux* ]] || skip "runs are contained by setsid on Linux only"
  run "$PLUGIN_ROOT/scripts/doctor.sh" volk
  local before="$status"
  seed_wrapped_run
  printf 'v1\nsession=x\n' > "$RUN_DIR/run.1700000001-43"
  run "$PLUGIN_ROOT/scripts/doctor.sh" volk
  runs_live "$CARRIER" "$RUNS_START" || { echo "the carrier is gone" >&2; return 1; }
  kill -KILL "$CARRIER"
  [ "$status" -eq "$before" ]
  [[ "$output" == *"wrapped run left by session 0f8fad5b-d9cb-469f-a165-70867728950e"*"volk Issue-7 run 1700000000-42: pid $CARRIER is running, log $DA_HOME/x.log; fire for that session, project and issue, or the session's next wrapped command, ends what is left"* ]]
  [[ "$output" == *"run.1700000001-43 cannot be used ("*"); nothing will sweep it"* ]]
  [[ "$output" != *secret-looking* ]]
  [ -e "$RUN_DIR/run.1700000000-42" ] && [ -e "$RUN_DIR/run.1700000001-43" ]
  # the command has ended: no PID is named, since it may be another process's
  wait "$CARRIER" 2>/dev/null || true
  run "$PLUGIN_ROOT/scripts/doctor.sh" volk
  [[ "$output" == *"run 1700000000-42: its command has ended, log "* ]]
  sed -i '/^run_/d' "$RUN_DIR/run.1700000000-42"
  run "$PLUGIN_ROOT/scripts/doctor.sh" volk
  [[ "$output" == *"run 1700000000-42: its command's process is not recorded, log "* ]]
}

@test "doctor prints no wrapped-run row when there is no entry (#973)" {
  mkdir -p "$DA_HOME/state/watchdog/0f8fad5b-d9cb-469f-a165-70867728950e"
  run "$PLUGIN_ROOT/scripts/doctor.sh" volk
  [ "$status" -eq 0 ]
  [[ "$output" != *"wrapped run"* ]]
}

@test "doctor: a Git Bash entry whose wrapper is gone is listed and nothing is called (#974)" {
  local id=0f8fad5b-d9cb-469f-a165-70867728950e stub="$BATS_TEST_TMPDIR/stub" d
  d="$DA_HOME/state/watchdog/$id"
  mkdir -p "$d" "$stub"
  printf '%s\n' v1 "session=$id" project=volk issue=Issue-7 run=1700000000-42 token=1700000000-42-0123456789ab \
    host=gitbash wsl=present wrapper_pid=999999 wrapper_start=1 'cmd=secret-looking command' > "$d/run.1700000000-42"
  export WSL_STUB_DIR="$stub" DEVAGENT_RUNS_TEST_SEAMS=1 DEVAGENT_RUNS_HOST=gitbash DEVAGENT_RUNS_LXSS=present
  export DEVAGENT_RUNS_WSL_STUB="$PLUGIN_ROOT/tests/fixtures/watchdog/wsl_stub.py"
  printf 'Ubuntu\n' > "$stub/list.bin"
  run "$PLUGIN_ROOT/scripts/doctor.sh" volk
  [[ "$output" == *"wrapped run left by session $id"*"volk Issue-7 run 1700000000-42: its command's process is not recorded, log -; "*"(a Git Bash run: its WSL part is swept by fire or by the session's next wrapped command; if a distro cannot be scanned, list it in watchdog_wsl_exclude)"* ]] ||
    { echo "$output" >&2; false; }
  [[ "$output" != *secret-looking* ]]
  [ -e "$d/run.1700000000-42" ]
  [ ! -e "$stub/calls.log" ]
}
