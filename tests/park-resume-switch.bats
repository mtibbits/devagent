#!/usr/bin/env bats

load 'lib/bats-helpers'
. "${BATS_TEST_DIRNAME}/lib/printed-command.bash"

setup() {
  setup_tmp_devagent_home
  DEVDOC="$BATS_TEST_TMPDIR/devDoc/volk"
  mkdir -p "$DEVDOC/Issue-676" "$DEVDOC/Issue-203"
  cat > "$DA_HOME/config.toml" <<EOF
[project.volk]
devdoc_dir = "$DEVDOC"
EOF
  cat > "$DA_HOME/state/volk.toml" <<EOF
active_issue = "Issue-676"
issue_dir = "$DEVDOC/Issue-676"
EOF
  cat > "$DEVDOC/Issue-676/checklist.md" <<'EOF'
- [x]  0. pull
- [~]  2. draft
## Log
EOF
  cat > "$DEVDOC/Issue-203/checklist.md" <<'EOF'
- [~]  5. improve
## Log
EOF
}

teardown() { teardown_tmp_devagent_home; }

@test "park marks active issue [P] and clears active_issue" {
  run "$PLUGIN_ROOT/scripts/park.sh" volk
  [ "$status" -eq 0 ]
  # active_issue should no longer be Issue-676 (key removed or empty)
  run grep -qE '^active_issue *= *"Issue-676"' "$DA_HOME/state/volk.toml"
  [ "$status" -ne 0 ]
  # Issue-676 must appear under [parked] table as `Issue-676 = true`
  grep -qE '^Issue-676 *= *true' "$DA_HOME/state/volk.toml"
  # Either the [P] mark on step 1, or a "park: ..." log entry
  grep -E '^- \[P\] +2\. draft' "$DEVDOC/Issue-676/checklist.md" \
    || grep -q 'park: ' "$DEVDOC/Issue-676/checklist.md"
}

@test "park with explicit issue parks that one even if not active" {
  run "$PLUGIN_ROOT/scripts/park.sh" volk Issue-203
  [ "$status" -eq 0 ]
  grep -qE '^Issue-203 *= *true' "$DA_HOME/state/volk.toml"
  # Active issue not changed
  grep -qE '^active_issue *= *"Issue-676"' "$DA_HOME/state/volk.toml"
}

@test "resume reactivates a parked issue" {
  "$PLUGIN_ROOT/scripts/park.sh" volk
  run "$PLUGIN_ROOT/scripts/resume.sh" volk Issue-676
  [ "$status" -eq 0 ]
  grep -qE '^active_issue *= *"Issue-676"' "$DA_HOME/state/volk.toml"
  run grep -qE '^Issue-676 *= *true' "$DA_HOME/state/volk.toml"
  [ "$status" -ne 0 ]
}

@test "resume errors when issue isn't parked" {
  run "$PLUGIN_ROOT/scripts/resume.sh" volk Issue-999
  [ "$status" -ne 0 ]
  [[ "$output" == *"not parked"* || "$output" == *"unknown"* ]]
}

@test "switch parks current and resumes target" {
  # Park 203 so it's resumable
  "$PLUGIN_ROOT/scripts/park.sh" volk Issue-203
  run "$PLUGIN_ROOT/scripts/switch.sh" volk Issue-203
  [ "$status" -eq 0 ]
  grep -qE '^active_issue *= *"Issue-203"' "$DA_HOME/state/volk.toml"
  grep -qE '^Issue-676 *= *true' "$DA_HOME/state/volk.toml"
}

@test "switch refuses an unparked target WITHOUT parking the current issue (#142)" {
  # Issue-203 exists but is NOT parked → switch must die before parking 676,
  # leaving no half-applied switch.
  run "$PLUGIN_ROOT/scripts/switch.sh" volk Issue-203
  [ "$status" -ne 0 ]
  # current issue still active and NOT freshly parked
  grep -qE '^active_issue *= *"Issue-676"' "$DA_HOME/state/volk.toml"
  run grep -qE '^Issue-676 *= *true' "$DA_HOME/state/volk.toml"
  [ "$status" -ne 0 ]
}

@test "switch refuses a parked target whose dir is missing, leaving current intact (#142)" {
  "$PLUGIN_ROOT/scripts/park.sh" volk Issue-203
  rm -rf "$DEVDOC/Issue-203"
  run "$PLUGIN_ROOT/scripts/switch.sh" volk Issue-203
  [ "$status" -ne 0 ]
  grep -qE '^active_issue *= *"Issue-676"' "$DA_HOME/state/volk.toml"
  run grep -qE '^Issue-676 *= *true' "$DA_HOME/state/volk.toml"
  [ "$status" -ne 0 ]
}

@test "park errors when no active issue and no arg" {
  rm "$DA_HOME/state/volk.toml"
  run "$PLUGIN_ROOT/scripts/park.sh" volk
  [ "$status" -ne 0 ]
}

@test "park refuses a typo'd issue id whose dir is missing (A21)" {
  # A non-existent issue dir used to be parked anyway: marking was skipped but
  # the parked entry was still written, stranding junk in [parked].
  run "$PLUGIN_ROOT/scripts/park.sh" volk Issue-99999
  [ "$status" -ne 0 ]
  [[ "$output" == *"not found"* ]]
  # No stranded parked entry was written.
  run grep -qE '^Issue-99999 *= *true' "$DA_HOME/state/volk.toml"
  [ "$status" -ne 0 ]
}

@test "resume restores the parked issue's branch/baseline/mr_url, not the interloper's (#98)" {
  # Issue-676 is active with a branch (parked after its branch step).
  cat >> "$DA_HOME/state/volk.toml" <<'CTX'
branch = "fix/676-foo"
baseline_sha = "aaa111"
mr_url = "https://example.com/pr/676"
CTX
  run "$PLUGIN_ROOT/scripts/park.sh" volk
  [ "$status" -eq 0 ]
  # Interloper issue 203 takes over and sets its own context.
  python3 "$PLUGIN_ROOT/scripts/lib/_toml.py" set "$DA_HOME/state/volk.toml" branch "feat/203-bar"
  python3 "$PLUGIN_ROOT/scripts/lib/_toml.py" set "$DA_HOME/state/volk.toml" baseline_sha "bbb222"
  run "$PLUGIN_ROOT/scripts/resume.sh" volk Issue-676
  [ "$status" -eq 0 ]
  grep -qE '^branch = "fix/676-foo"$'  "$DA_HOME/state/volk.toml"
  grep -qE '^baseline_sha = "aaa111"$' "$DA_HOME/state/volk.toml"
  grep -qE '^mr_url = "https://example.com/pr/676"$' "$DA_HOME/state/volk.toml"
}

@test "park clears per-issue keys so a new issue starts clean (#98)" {
  cat >> "$DA_HOME/state/volk.toml" <<'CTX'
branch = "fix/676-foo"
mr_url = "https://example.com/pr/676"
CTX
  run "$PLUGIN_ROOT/scripts/park.sh" volk
  [ "$status" -eq 0 ]
  grep -qE '^branch = ""$' "$DA_HOME/state/volk.toml"
  grep -qE '^mr_url = ""$' "$DA_HOME/state/volk.toml"
}

@test "park of a non-active issue leaves the active issue's context alone (#98)" {
  cat >> "$DA_HOME/state/volk.toml" <<'CTX'
branch = "fix/676-foo"
CTX
  run "$PLUGIN_ROOT/scripts/park.sh" volk Issue-203
  [ "$status" -eq 0 ]
  grep -qE '^branch = "fix/676-foo"$' "$DA_HOME/state/volk.toml"
}

@test "resume of a legacy-parked issue (no snapshot) resets keys and warns (#98)" {
  cat >> "$DA_HOME/state/volk.toml" <<'CTX'
branch = "feat/203-bar"

[parked]
Issue-676 = true
CTX
  python3 "$PLUGIN_ROOT/scripts/lib/_toml.py" unset "$DA_HOME/state/volk.toml" active_issue
  run "$PLUGIN_ROOT/scripts/resume.sh" volk Issue-676
  [ "$status" -eq 0 ]
  [[ "$output" == *"no saved context"* ]]   # bats `run` folds stderr into $output
  grep -qE '^branch = ""$' "$DA_HOME/state/volk.toml"
}

@test "resume over a live unparked issue snapshots the displaced issue's context (#98 review M2)" {
  cat >> "$DA_HOME/state/volk.toml" <<'CTX'
branch = "fix/676-foo"
CTX
  # Park 203 (non-active), then resume it while 676 is still active+unparked.
  run "$PLUGIN_ROOT/scripts/park.sh" volk Issue-203
  [ "$status" -eq 0 ]
  run "$PLUGIN_ROOT/scripts/resume.sh" volk Issue-203
  [ "$status" -eq 0 ]
  v="$(python3 "$PLUGIN_ROOT/scripts/lib/_toml.py" get "$DA_HOME/state/volk.toml" context.Issue-676.branch)"
  [ "$v" = "fix/676-foo" ]
}

@test "resume of an already-active issue is a no-op on context (#98 redmr MAJ-1 legacy guard)" {
  cat >> "$DA_HOME/state/volk.toml" <<'CTX'
branch = "feat/676-NEW"

[context.Issue-676]
branch = "feat/676-OLD"

[parked]
Issue-676 = true
CTX
  run "$PLUGIN_ROOT/scripts/resume.sh" volk Issue-676
  [ "$status" -eq 0 ]
  grep -qE '^branch = "feat/676-NEW"$' "$DA_HOME/state/volk.toml"
  run python3 "$PLUGIN_ROOT/scripts/lib/_toml.py" get "$DA_HOME/state/volk.toml" parked.Issue-676
  [ "$status" -ne 0 ]
}

@test "resume warns when the restored worktree_path no longer exists on disk (#248)" {
  # Issue-676 parked with a worktree that is removed out-of-band before resume.
  local dead="$BATS_TEST_TMPDIR/gone-worktree"
  cat >> "$DA_HOME/state/volk.toml" <<CTX
branch = "fix/676-foo"
worktree_path = "$dead"
CTX
  run "$PLUGIN_ROOT/scripts/park.sh" volk
  [ "$status" -eq 0 ]
  # The worktree dir never exists ($dead) — resume must warn, naming path + issue,
  # and still resume (rc 0).
  run "$PLUGIN_ROOT/scripts/resume.sh" volk Issue-676
  [ "$status" -eq 0 ]
  [[ "$output" == *"WARNING"* ]]
  [[ "$output" == *"$dead"* ]]        # names the dead path
  [[ "$output" == *"Issue-676"* ]]    # names the issue
  [[ "$output" == *"worktree"* ]]     # signals the worktree is the problem
  # #944: re-running step 8 dies on a dead record, so the warning says what works. With no
  # source_dir configured (this fixture) that is clearing the record.
  [[ "$output" == *"clear the record: set [context.Issue-676].worktree_path = \"\""*"$DA_HOME/state/volk.toml"* ]]
  [[ "$output" != *"or re-run /devagent:branch before"* ]]
}

@test "#944 a pinned resume prints the same remedy, and with a source_dir the restore command works" {
  local src="$BATS_TEST_TMPDIR/src" dead="$BATS_TEST_TMPDIR/gone-worktree"
  git -c init.defaultBranch=main init -q "$src"
  git -C "$src" -c user.email=t@example.com -c user.name=T commit -q --allow-empty -m init
  git -C "$src" branch fix/676-foo
  printf 'source_dir = "%s"\n' "$src" >> "$DA_HOME/config.toml"
  cat >> "$DA_HOME/state/volk.toml" <<CTX
branch = "fix/676-foo"
worktree_path = "$dead"
CTX
  run "$PLUGIN_ROOT/scripts/park.sh" volk
  [ "$status" -eq 0 ]
  DEVAGENT_ACTIVE_PROJECT=volk DEVAGENT_ACTIVE_ISSUE=Issue-676 run "$PLUGIN_ROOT/scripts/resume.sh" volk Issue-676
  [ "$status" -eq 0 ]
  [[ "$output" == *"WARNING"*"$dead"* ]]
  [[ "$output" != *"or re-run /devagent:branch before"* ]]
  run_printed "$output" "git -C '[^']*' worktree add[^;]*"
  [ "$(git -C "$dead" symbolic-ref --short HEAD)" = fix/676-foo ]
}

@test "resume does NOT warn when worktree_path points at a live git tree (#248)" {
  local live="$BATS_TEST_TMPDIR/live-worktree"
  mkdir -p "$live"
  git -C "$live" init -q
  cat >> "$DA_HOME/state/volk.toml" <<CTX
branch = "fix/676-foo"
worktree_path = "$live"
CTX
  run "$PLUGIN_ROOT/scripts/park.sh" volk
  [ "$status" -eq 0 ]
  run "$PLUGIN_ROOT/scripts/resume.sh" volk Issue-676
  [ "$status" -eq 0 ]
  [[ "$output" != *"WARNING"* ]]      # live tree → no spurious warning
  [[ "$output" == *"resumed Issue-676"* ]]
}

@test "resume promotes and restores in ONE state transaction (#317)" {
  # The promote-before-restore window: HEAD flipped active_issue first, then
  # state_context_restore repopulated the top level across ~12 more
  # transactions — a crash (or the table-miss fallback under a concurrent
  # reader) inside the window pairs the NEW active_issue with the OLD issue's
  # top-level keys. Pin the fix by observing the _toml.py traffic itself:
  # the mutation that writes active_issue must carry the restored per-issue
  # keys in the SAME transaction.
  cat >> "$DA_HOME/state/volk.toml" <<'CTX'
branch = "fix/676-foo"
CTX
  run "$PLUGIN_ROOT/scripts/park.sh" volk          # snapshot + park (no shim)
  [ "$status" -eq 0 ]
  # Shim python3 to log every _toml.py argv, then exec the real interpreter.
  REAL_PY="$(command -v python3)"
  mkdir -p "$BATS_TEST_TMPDIR/shim"
  cat > "$BATS_TEST_TMPDIR/shim/python3" <<SH
#!/usr/bin/env bash
printf '%s\n' "\$*" >> "$BATS_TEST_TMPDIR/toml-calls.log"
exec "$REAL_PY" "\$@"
SH
  chmod +x "$BATS_TEST_TMPDIR/shim/python3"
  : > "$BATS_TEST_TMPDIR/toml-calls.log"
  PATH="$BATS_TEST_TMPDIR/shim:$PATH" run "$PLUGIN_ROOT/scripts/resume.sh" volk Issue-676
  [ "$status" -eq 0 ]
  # 1. The fused transaction: the mutation carrying active_issue also carries
  #    the restore AND its table delete in the SAME invocation. (#327 evolution
  #    of the #317 pin: restored VALUES now move in-lock via --restore, so the
  #    branch value no longer appears in argv — the behavioral assert below
  #    still pins that it lands.)
  fused="$(grep ' active_issue ' "$BATS_TEST_TMPDIR/toml-calls.log" | grep ' transact ')"
  [ -n "$fused" ]
  # The PROMOTE pair must ride the same transact (review MINOR: a bare
  # ' active_issue ' grep is also satisfied by --print-old active_issue, so a
  # de-fused regression — promote in a separate set-many — needs this pair
  # assert plus the exact ≤2 cap to stay caught).
  [[ "$fused" == *" active_issue Issue-676"* ]]
  [[ "$fused" == *"--restore context.Issue-676"* ]]
  [[ "$fused" == *"--unset context.Issue-676"* ]]
  # 2. Cap: remove_parked + the one transact = exactly 2 mutations.
  muts="$(awk '{print $2}' "$BATS_TEST_TMPDIR/toml-calls.log" | grep -cE '^(set|set-int|set-bool|set-many|set-many-if|set-if|unset|transact)$')"
  [ "$muts" -le 2 ]
  # 3. Behavioral: the branch is restored.
  grep -qE '^branch = "fix/676-foo"$' "$DA_HOME/state/volk.toml"
}

@test "resume displacing an in-flight active issue parks it so it is recoverable (#415)" {
  # Issue-676 active in-flight (branch); Issue-203 parked+displaced with context.
  T="$PLUGIN_ROOT/scripts/lib/_toml.py"; S="$DA_HOME/state/volk.toml"
  python3 "$T" set "$S" branch "fix/676-live"
  python3 "$T" set-bool "$S" parked.Issue-203 true
  python3 "$T" set "$S" context.Issue-203.branch "feat/203"
  run "$PLUGIN_ROOT/scripts/resume.sh" volk Issue-203
  [ "$status" -eq 0 ]
  grep -qE '^active_issue *= *"Issue-203"' "$S"
  # Issue-676 (displaced by the resume) is now parked → recoverable in turn.
  run python3 "$T" get "$S" parked.Issue-676
  [ "$status" -eq 0 ]
}

@test "resume flips the [P] row in an OLDER revision block, not the active block's twin (#587)" {
  # park marks the ACTIVE block, but a park that predates a /devagent:revise
  # leaves the [P] in an OLDER block whose number the new block REUSES.
  # resume.sh's number-keyed mark then flips the new block's pending twin and
  # the issue is left looking parked in its own checklist.
  f="$DEVDOC/Issue-676/checklist.md"
  "$PLUGIN_ROOT/scripts/park.sh" volk                   # -> rev-1 `- [P]  2. draft`
  cat >> "$f" <<'EOC'

## Revision 2

- [ ]  2. draft
EOC
  run "$PLUGIN_ROOT/scripts/resume.sh" volk Issue-676
  [ "$status" -eq 0 ]
  # RELATIVE, not absolute: park.sh's and resume.sh's log_append entries are
  # inserted at the END of `## Log` (scripts/lib/log.sh), before
  # `## Revision 2`, shifting every row below. Heading and rows shift together.
  rev2="$(grep -n '^## Revision 2' "$f" | cut -d: -f1)"
  [ -n "$rev2" ]
  run grep -cE '^- \[~\][[:space:]]+2\. draft' "$f"
  [ "$output" = "1" ]
  hit="$(grep -nE '^- \[~\][[:space:]]+2\. draft' "$f" | cut -d: -f1)"
  [ "$hit" -lt "$rev2" ]           # the row that CARRIED [P] is the one flipped
  run grep -cE '^- \[P\]' "$f"
  [ "$output" = "0" ]
  run grep -cE '^- \[ \][[:space:]]+2\. draft' "$f"
  [ "$output" = "1" ]
  twin="$(grep -nE '^- \[ \][[:space:]]+2\. draft' "$f" | cut -d: -f1)"
  [ "$twin" -gt "$rev2" ]          # rev-2's twin untouched, still in its block
  # Resume's state machine is not touched by this issue — pin it so the rewire
  # cannot silently regress the promote/restore path.
  grep -qE '^active_issue *= *"Issue-676"' "$DA_HOME/state/volk.toml"
}
