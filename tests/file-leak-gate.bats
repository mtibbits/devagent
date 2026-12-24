#!/usr/bin/env bats
# #968: scripts/capture/file.sh runs the leak gate's tracker, names and review
# checks before it creates an issue. Every cause left standing refuses the
# filing with the leak-held exit: nothing is created and no .pending is left.
# --yes overrides an allow-list of causes and nothing else. Each run that
# reaches the gate appends to the capture's gate.log. The gate itself is
# tests/post-gate.bats; the plugin's own disk.sh, which skips it, is in
# tests/disk-callers.bats; a trust policy is in tests/trust-gates.bats.

bats_require_minimum_version 1.5.0   # run --separate-stderr
load 'lib/bats-helpers'
load 'lib/file-gate-fixture'

setup() {
  setup_tmp_devagent_home
  fg_setup
  DEVDOC="$BATS_TEST_TMPDIR/devDoc/lg"
  CAP="$DEVDOC/Captures/idea"
  LOG="$CAP/gate.log"
  mkdir -p "$CAP" "$BATS_TEST_TMPDIR/lg-src"
  _config github o/r
  _draft
  fg_stamp idea "$DEVDOC"

  # The tracker: `create` and every other call is one line in STUB_LOG. The repo's
  # owner (2002) is not the account (1001), so an unlisted owner is `unowned`.
  STUB_DIR="$BATS_TEST_TMPDIR/issue"
  STUB_LOG="$BATS_TEST_TMPDIR/backend.log"
  mkdir -p "$STUB_DIR"
  cat > "$STUB_DIR/github.sh" <<EOF
#!/usr/bin/env bash
echo "\$1 \$2" >> "$STUB_LOG"
case "\$1" in
  create) echo "\${STUB_NUM:-7}" ;;
  repo-owner) [ -z "\${STUB_NO_LOOKUP:-}" ] || exit 1; printf '2002\tsomeone\n' ;;
  whoami) echo 1001 ;;
  state-exists) exit 0 ;;
  *) exit 2 ;;
esac
EOF
  chmod +x "$STUB_DIR/github.sh"
  local b
  for b in gitlab jira acme; do cp "$STUB_DIR/github.sh" "$STUB_DIR/$b.sh"; done
  export DEVAGENT_DEVDOC_DIR="$DEVDOC" DEVAGENT_ISSUE_BACKEND_DIR="$STUB_DIR" DEVAGENT_PERMISSION_PUSH_MR=true
  unset DEVAGENT_ISSUE_BACKEND DEVAGENT_REPO_ORIGIN DEVAGENT_REPO_FORK DEVAGENT_PROJECT
  FILE_SH="$PLUGIN_ROOT/scripts/capture/file.sh"
}

teardown() { teardown_tmp_devagent_home; }

# _config <backend> <repo>: project lg owns DEVDOC and files to this tracker.
_config() {
  printf '%s\n' '[project.lg]' "source_dir = \"$BATS_TEST_TMPDIR/lg-src\"" "devdoc_dir = \"$DEVDOC\"" '' \
    '[project.lg.issue_source]' "backend = \"$1\"" "repo = \"$2\"" > "$DA_HOME/config.toml"
  fg_config
}
# _list_at <path>: the configured denylist becomes <path>.
_list_at() { FG_LIST="$1" _config github o/r; }
# _draft [<line>…]: the draft, with these lines in its body.
_draft() { printf '%s\n' '# A captured idea' '' 'Parent epic: 2026-12-24-an-epic' '' "${@:-Body.}" > "$CAP/draft.md"; }
_record_denylist() { bash "$PLUGIN_ROOT/scripts/lib/post-gate.sh" record-denylist --project lg --capture idea; }

_file() { run --separate-stderr "$FILE_SH" --slug idea --target origin "$@"; }
_created() { if [ -e "$STUB_LOG" ]; then grep -c '^create ' "$STUB_LOG" || true; else echo 0; fi; }
# _logged: gate.log's lines without their time, which every line must carry.
_logged() {
  if grep -qvE '^[0-9]{4}-[0-9]{2}-[0-9]{2} [0-9]{2}:[0-9]{2}  [^ ]' "$LOG"; then echo "gate.log: a line without a time" >&2; return 1; fi
  sed -E 's/^[0-9-]+ [0-9:]+  //' "$LOG"
}
# _refused <cause>[, <cause>…]: the last run was refused for exactly these.
_refused() {
  [ "$status" -eq "$(fg_held)" ] || { echo "rc=$status, want leak-held; out=$output err=$stderr" >&2; return 1; }
  [ -z "$output" ]
  [ "$(_created)" -eq 0 ] || { echo "an issue was created" >&2; return 1; }
  [ ! -e "$CAP/.pending" ]
  [ ! -e "$CAP/filed.toml" ]
  grep -qxF "file.sh: leak-held: capture idea was not filed: $1" <<<"$stderr" || { echo "want causes '$1'; stderr: $stderr" >&2; return 1; }
  fg_clean "$CAP"
}
_filed() {
  [ "$status" -eq 0 ] || { echo "rc=$status err=$stderr" >&2; return 1; }
  [ "$(_created)" -eq 1 ]
  [ -f "$CAP/filed.toml" ]
  [ ! -e "$CAP/.pending" ]
  fg_clean "$CAP"
}
# _held_line <line>: that verdict line is on stderr and in gate.log.
_held_line() {
  grep -qxF "$1" <<<"$stderr" || { echo "stderr lacks '$1': $stderr" >&2; return 1; }
  _logged | grep -qxF "$1" || { echo "gate.log lacks '$1': $(cat "$LOG")" >&2; return 1; }
}

@test "a clean stamped capture files" {
  _file
  _filed
  [ "$output" = "https://github.com/o/r/issues/7" ]
  [ "$(_logged)" = "post-gate: tracker pass
post-gate: names pass
post-gate: review pass" ]
}

# ---- refused without --yes, one cause each -------------------------------------

@test "refused without --yes: a name on the denylist, before any label lookup" {
  _draft 'Body.' "It mentions $FG_SENTINEL here."
  fg_stamp idea
  printf 'checking = "fable"\n' > "$CAP/tiers.toml"
  _file
  _refused names-hit
  _held_line 'post-gate: names hold names-hit hits=1 lines=6'
  [ ! -e "$STUB_LOG" ]
}

@test "refused without --yes: no redteam.md" {
  rm "$CAP/redteam.md"
  _file
  _refused review-missing
  _held_line 'post-gate: review hold review-missing'
  # reviewed, it files; the log keeps both runs.
  fg_stamp idea
  _file
  _filed
  [ "$(_logged | wc -l)" -eq 6 ]
}

@test "refused without --yes: a redteam.md with no Reviewed-sha256 line" {
  sed -i '/^Reviewed-sha256:/d' "$CAP/redteam.md"
  _file
  _refused review-missing
  _held_line 'post-gate: review hold review-missing'
}

@test "refused without --yes: a draft edited after its review" {
  echo 'One more line.' >> "$CAP/draft.md"
  _file
  _refused review-stale
  _held_line 'post-gate: review hold review-stale'
}

@test "refused without --yes: a Blocking finding" {
  fg_stamp idea "$DEVDOC" 1
  _file
  _refused review-blocking
  _held_line 'post-gate: review hold review-blocking'
}

@test "refused without --yes: no denylist" {
  rm "$FG_LIST"
  _file
  _refused denylist-missing-unrecorded
  _held_line 'post-gate: names hold denylist-missing-unrecorded'
}

@test "refused without --yes: an empty denylist" {
  : > "$FG_LIST"
  _file
  _refused denylist-empty
  _held_line 'post-gate: names hold denylist-empty'
}

@test "refused without --yes: a tracker the account does not own" {
  _config github stranger/x
  _file
  _refused unowned
  _held_line 'post-gate: tracker hold unowned'
}

@test "all three checks run: every cause is listed at once" {
  _config github stranger/x
  _draft "It mentions $FG_SENTINEL."
  rm "$CAP/redteam.md"
  _file
  _refused 'unowned, names-hit, review-missing'
  [ "$(_logged | wc -l)" -eq 3 ]
}

# ---- --yes ---------------------------------------------------------------------

# _yes_files <cause>: refused without --yes, filed with it, and the override is
# on stderr and the last line of gate.log.
_yes_files() {
  _file
  _refused "$1"
  _file --yes
  _filed
  _held_line "file.sh: --yes overrode $1"
  [ "$(_logged | tail -n 1)" = "file.sh: --yes overrode $1" ]
}

@test "--yes files past review-missing" { rm "$CAP/redteam.md"; _yes_files review-missing; }
@test "--yes files past review-stale" { echo more >> "$CAP/draft.md"; _yes_files review-stale; }
@test "--yes files past review-blocking" { fg_stamp idea "$DEVDOC" 2; _yes_files review-blocking; }
@test "--yes files past unowned" { _config github stranger/x; _yes_files unowned; }
@test "--yes files past denylist-missing-unrecorded" { rm "$FG_LIST"; _yes_files denylist-missing-unrecorded; }

# _yes_refused <cause>: refused with --yes too, with no override and no hint.
_yes_refused() {
  _file --yes
  _refused "$1"
  [[ "$stderr" != *--yes* ]] || { echo "a --yes on stderr: $stderr" >&2; return 1; }
  [[ "$(_logged)" != *overrode* ]]
}

@test "--yes never overrides names-hit" {
  _draft "It mentions $FG_SENTINEL."
  fg_stamp idea
  _yes_refused names-hit
}

@test "--yes never overrides denylist-empty" { : > "$FG_LIST"; _yes_refused denylist-empty; }

@test "--yes never overrides denylist-missing" {
  _record_denylist
  rm "$FG_LIST"
  _yes_refused denylist-missing
}

@test "--yes never overrides denylist-moved" {
  _record_denylist
  printf '%s\n' "$FG_SENTINEL" > "$BATS_TEST_TMPDIR/fg/other.txt"
  _list_at "$BATS_TEST_TMPDIR/fg/other.txt"
  _yes_refused denylist-moved
}

@test "--yes never overrides tracker-unavailable" {
  _config github stranger/x
  export STUB_NO_LOOKUP=1
  _yes_refused tracker-unavailable
}

@test "--yes never overrides gate-error" {
  rm "$CAP/redteam.md"
  mkdir "$CAP/redteam.md"
  _yes_refused gate-error
  _held_line 'post-gate: review hold gate-error review-unreadable'
}

# _tree: a copy of the plugin's scripts, whose file.sh the next _file runs.
_tree() {
  TREE="$BATS_TEST_TMPDIR/tree"
  if [ ! -d "$TREE" ]; then
    mkdir -p "$TREE"
    cp -r "$PLUGIN_ROOT/scripts" "$PLUGIN_ROOT/templates" "$TREE/"
  fi
  FILE_SH="$TREE/scripts/capture/file.sh"
}
# _stub_gate <names-line> <names-rc>: a gate whose names check answers this and
# whose other checks pass.
_stub_gate() {
  _tree
  printf '%s\n' '#!/usr/bin/env bash' \
    "if [ \"\$2\" = names ]; then [ -z '$1' ] || echo '$1' >&2; exit $2; fi" \
    'echo "post-gate: $2 pass" >&2' > "$TREE/scripts/lib/post-gate.sh"
}

@test "--yes never overrides no-utf8-locale" {
  _tree
  printf '\nutf8_locale_is_utf8() { return 1; }\n' >> "$TREE/scripts/lib/utf8-locale.sh"
  _yes_refused no-utf8-locale
}

@test "--yes never overrides a cause this file.sh does not know" {
  _stub_gate 'post-gate: names hold brand-new-cause' "$(fg_held)"
  _yes_refused brand-new-cause
  [[ "$stderr" == *'  brand-new-cause: see spec §9.1, "Leak gate"'* ]]
}

@test "an unowned tracker with a name hit is refused with --yes" {
  _config github stranger/x
  _draft "It mentions $FG_SENTINEL."
  fg_stamp idea
  # only the cause that --yes cannot override is left standing.
  _yes_refused names-hit
  _held_line 'post-gate: tracker hold unowned'
}

# ---- trackers ------------------------------------------------------------------

@test "gitlab namespace and jira key: listed passes, unlisted refused" {
  _config gitlab grp/sub/proj
  _file
  _refused unowned
  _config gitlab grp/proj
  _file
  _filed
  rm "$CAP/filed.toml" "$STUB_LOG"
  export STUB_NUM=ABC-12
  _config jira XYZ
  _file
  _refused unowned
  _config jira ABC
  _file
  _filed
}

@test "a jira key in the environment is the project the tracker check reads" {
  # jira.sh creates in that project, whatever the configured repo says.
  export STUB_NUM=ABC-12 DEVAGENT_JIRA_PROJECT_KEY=XYZ
  _config jira ABC
  _file
  _refused unowned
  grep -qxF 'file.sh: this filing goes to the JIRA project XYZ, set in the environment, not to the configured ABC' <<<"$stderr"
  # the other way round: the configured project is not listed, the one used is.
  export DEVAGENT_JIRA_PROJECT_KEY=ABC
  _config jira XYZ
  _file
  _filed
  # control: another backend does not read it.
  rm "$CAP/filed.toml" "$STUB_LOG"
  export STUB_NUM=7 DEVAGENT_JIRA_PROJECT_KEY=XYZ
  _config github o/r
  _file
  _filed
  [[ "$stderr" != *JIRA* ]]
}

@test "an unowned custom backend names no owner entry" {
  _config acme o/r
  _file
  _refused unowned
  grep -qxF '  unowned: no auto_post_owners entry can list this acme tracker: only the operator can file there, with --yes' <<<"$stderr"
  [[ "$stderr" != *"list the tracker's owner"* ]]
}

@test "a url appended to Parent epic after the review still files" {
  sed -i 's|^Parent epic: .*|& (https://github.com/o/r/issues/3)|' "$CAP/draft.md"
  grep -qF 'issues/3)' "$CAP/draft.md"
  _file
  _filed
}

# ---- a check that could not run ------------------------------------------------

@test "no project is gate-error" {
  python3 "$PLUGIN_ROOT/scripts/lib/_toml.py" set "$DA_HOME/config.toml" project.lg.devdoc_dir "$BATS_TEST_TMPDIR/elsewhere"
  export DEVAGENT_ISSUE_BACKEND=github DEVAGENT_REPO_ORIGIN=o/r
  _file --yes
  _refused gate-error
  [ "$(_logged)" = "file.sh: tracker hold gate-error no-project
file.sh: names hold gate-error no-project
file.sh: review hold gate-error no-project" ]
  [[ "$stderr" == *'  gate-error: no project owns this devdoc: set DEVAGENT_PROJECT to one, then file again'* ]]
  # DEVAGENT_PROJECT names the project when none owns the devdoc.
  DEVAGENT_PROJECT=lg _file
  _filed
}

@test "a usage line from the gate is relayed" {
  python3 "$PLUGIN_ROOT/scripts/lib/_toml.py" set "$DA_HOME/config.toml" project.lg.devdoc_dir "$BATS_TEST_TMPDIR/elsewhere"
  export DEVAGENT_ISSUE_BACKEND=github DEVAGENT_REPO_ORIGIN=o/r DEVAGENT_PROJECT=nobody
  _file
  _refused gate-error
  [[ "$stderr" == *'post-gate.sh: usage: '*'project is not a configured project'* ]] || { echo "$stderr" >&2; false; }
  _held_line 'file.sh: names hold gate-error no-verdict'
  [[ "$stderr" == *'  gate-error: a check could not run (no-verdict): fix it, then file again'* ]]
}

@test "a gate that prints no verdict, or whose exit disagrees with it, is gate-error" {
  local row n=0
  for row in '|0' "|$(fg_held)" 'post-gate: names pass|1' "post-gate: names pass|$(fg_held)" \
             'post-gate: names hold names-hit hits=1 lines=1|0' 'post-gate: review pass|0' 'post-gate: names passed|0' \
             'post-gate: names hold names-hit hits=1 lines=1 pass|0'; do
    rm -f "$LOG"
    _stub_gate "${row%|*}" "${row##*|}"
    # bare calls: in a `||` list the helper's own assertions could not fail.
    echo "row: $row"
    _yes_refused gate-error
    _held_line 'file.sh: names hold gate-error no-verdict'
    n=$((n + 1))
  done
  [ "$n" -eq 8 ]
  # control: the same stub with a verdict and its exit files.
  _stub_gate 'post-gate: names pass' 0
  _file
  _filed
}

@test "an unwritable gate.log refuses before create; a refused run only warns" {
  mkdir "$LOG"
  _file
  _refused gate-error
  [[ "$stderr" == *"  gate-error: cannot write $LOG: fix that, then file again"* ]]
  _file --yes
  _refused gate-error
  rm "$CAP/redteam.md"
  _file
  _refused review-missing
  [[ "$stderr" == *"file.sh: WARNING: cannot write $LOG"* ]]
}

# ---- remedies ------------------------------------------------------------------

@test "the remedy names --yes only when every cause is overridable" {
  rm "$CAP/redteam.md"
  _config github stranger/x
  _file
  _refused 'unowned, review-missing'
  [ "$(sed -n '/^file\.sh: leak-held/,$p' <<<"$stderr")" = "file.sh: leak-held: capture idea was not filed: unowned, review-missing
  unowned: list the tracker's owner in auto_post_owners (docs/configuration.md)
  review-missing: run /devagent:redissue idea
  to file anyway, the operator re-runs with --yes" ]
  # one cause --yes cannot override takes the hint away.
  : > "$FG_LIST"
  _file
  _refused 'unowned, denylist-empty, review-missing'
  [[ "$stderr" != *--yes* ]]
}

@test "denylist-missing prints its remedy and no --yes" {
  _record_denylist
  rm "$FG_LIST"
  _file
  _refused denylist-missing
  [ "$(tail -n 1 <<<"$stderr")" = '  denylist-missing: restore the denylist (docs/configuration.md)' ]
  # the operator alone accepts a moved list; no remedy names the command for it.
  _list_at "$BATS_TEST_TMPDIR/fg/other.txt"
  _file
  _refused denylist-moved
  [[ "$stderr" != *record-denylist* ]]
}

@test "an unattended refusal prints no --yes hint" {
  export DEVAGENT_UNATTENDED=1
  rm "$CAP/redteam.md"
  _file
  _refused review-missing
  [[ "$stderr" != *--yes* ]]
  _config acme o/r
  _file
  _refused 'unowned, review-missing'
  grep -qxF '  unowned: no auto_post_owners entry can list this acme tracker: only the operator can file there' <<<"$stderr"
  [[ "$stderr" != *--yes* ]]
}

@test "in a session marked unattended --yes overrides no cause" {
  # --yes is the operator's confirmation, and no operator is there to give it.
  export DEVAGENT_UNATTENDED=1
  # first, before any run has recorded the list's path.
  mv "$FG_LIST" "$FG_LIST.away"
  _yes_refused denylist-missing-unrecorded
  mv "$FG_LIST.away" "$FG_LIST"
  rm "$CAP/redteam.md"
  _yes_refused review-missing
  fg_stamp idea "$DEVDOC" 2
  _yes_refused review-blocking
  fg_stamp idea
  echo more >> "$CAP/draft.md"
  _yes_refused review-stale
  fg_stamp idea
  _config github stranger/x
  _yes_refused unowned
  _config github o/r
  # control: --yes still opens push_mr there, for a capture that no cause holds.
  rm "$LOG" "$DA_HOME/state/post-gate-denylist-path"
  export DEVAGENT_PERMISSION_PUSH_MR=false
  _file
  _plan pass
  _file --yes
  _filed
}

# ---- the closed permission gate (exit 4) ---------------------------------------

# _plan <line>…: the last run stopped at the closed gate, these are all its
# `leak gate:` lines, and nothing was written, recorded or created.
_plan() {
  [ "$status" -eq 4 ] || { echo "rc=$status err=$stderr" >&2; return 1; }
  [ "$(grep '^  leak gate:' <<<"$stderr")" = "$(printf '  leak gate: %s\n' "$@")" ] || { echo "stderr: $stderr" >&2; return 1; }
  [ "$(_created)" -eq 0 ]
  [ ! -e "$LOG" ]
  [ ! -e "$CAP/.pending" ]
  [ ! -e "$DA_HOME/state/post-gate-denylist-path" ]
  fg_clean "$CAP"
}

@test "a clean capture at the closed gate says leak gate: pass" {
  export DEVAGENT_PERMISSION_PUSH_MR=false
  _file
  _plan pass
  # the plan carries the verdict; the gate's own lines are not printed beside it.
  [[ "$stderr" != *post-gate:* ]]
  [[ "$stderr" != *'does not clear'* ]]
}

@test "a filing leaves no .review-hash of an unfinished review" {
  bash "$PLUGIN_ROOT/scripts/capture/stamp-review.sh" --begin "$CAP/draft.md"
  [ -f "$CAP/.review-hash" ]
  _file
  _filed
  [ ! -e "$CAP/.review-hash" ]
}

@test "the closed gate lists every cause and exits 4" {
  export DEVAGENT_PERMISSION_PUSH_MR=false
  _config github stranger/x
  _draft "It mentions $FG_SENTINEL."
  rm "$CAP/redteam.md"
  printf 'checking = "fable"\n' > "$CAP/tiers.toml"
  _file
  _plan 'tracker hold unowned' 'names hold names-hit hits=1 lines=5' 'review hold review-missing'
  [[ "$stderr" == *$'\n''  labels:  tier:check-fable'$'\n''  leak gate: tracker hold unowned'$'\n'* ]]
  # an unlisted owner costs two read-only lookups, and nothing else is called.
  [ "$(cat "$STUB_LOG")" = 'repo-owner stranger/x
whoami stranger/x' ]
}

@test "no repo configured lists gate-error no-repo and still exits 4" {
  export DEVAGENT_PERMISSION_PUSH_MR=false
  python3 "$PLUGIN_ROOT/scripts/lib/_toml.py" unset "$DA_HOME/config.toml" project.lg.issue_source.repo
  _draft "It mentions $FG_SENTINEL."
  _file
  _plan 'tracker hold gate-error no-repo' 'names hold names-hit hits=1 lines=5' 'review hold review-stale'
  [ ! -e "$STUB_LOG" ]
  # --yes would be refused for the first two, so the plan does not offer it as it stands.
  [[ "$stderr" == *$'\n''--yes does not override gate-error, names-hit: clear that first.'$'\n''Then re-run with --yes to proceed, or set'$'\n'* ]]
}

@test "the closed gate offers --yes plainly when every cause can be overridden" {
  export DEVAGENT_PERMISSION_PUSH_MR=false
  rm "$CAP/redteam.md"
  _file
  _plan 'review hold review-missing'
  [[ "$stderr" == *$'\n''Re-run with --yes to proceed, or set'$'\n'* ]]
  [[ "$stderr" != *'does not override'* ]]
  # push_mr = true opens the permission gate alone, and the plan says so.
  [ "$(tail -n 1 <<<"$stderr")" = 'push_mr = true alone does not clear the leak gate causes above.' ]
  DEVAGENT_PERMISSION_PUSH_MR=true _file
  _refused review-missing
}

@test "a missing backend script lists no-backend" {
  export DEVAGENT_PERMISSION_PUSH_MR=false
  rm "$STUB_DIR/github.sh"
  _file
  _plan 'tracker hold gate-error no-backend'
}

@test "at the closed gate a usage line from the gate is still relayed" {
  python3 "$PLUGIN_ROOT/scripts/lib/_toml.py" set "$DA_HOME/config.toml" project.lg.devdoc_dir "$BATS_TEST_TMPDIR/elsewhere"
  export DEVAGENT_PERMISSION_PUSH_MR=false DEVAGENT_ISSUE_BACKEND=github DEVAGENT_REPO_ORIGIN=o/r DEVAGENT_PROJECT=nobody
  _file
  _plan 'tracker hold gate-error no-verdict' 'names hold gate-error no-verdict' 'review hold gate-error no-verdict'
  [[ "$stderr" == *'project is not a configured project'* ]]
}

@test "the --yes run after the plan files and logs what it overrode" {
  export DEVAGENT_PERMISSION_PUSH_MR=false
  rm "$CAP/redteam.md"
  _file
  _plan 'review hold review-missing'
  _file --yes
  _filed
  [ "$(_logged | tail -n 1)" = 'file.sh: --yes overrode review-missing' ]
}

@test "an open capture question is refused first" {
  printf '%s\n' 'Step:        - crrf r3' 'Reason:      plain stop' > "$CAP/STUCK"
  rm "$CAP/redteam.md"
  _file
  [ "$status" -eq 3 ]
  [ ! -e "$LOG" ]
}
