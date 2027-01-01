# tests/lib/quarantine-fixture.bash — shared #714 quarantine fixtures. Load
# after lib/bats-helpers and lib/trust-fixture.

. "$(dirname "${BASH_SOURCE[0]}")/hermetic-env.bash"   # idempotent (#322)

QF_LABEL="devagent:quarantine"

# The policy lines of a test whose history is `unknown` by design (#716):
# under `provenance = "optional"` an unknown history falls back to the
# reporter, and the base history's creator (3003) is a trusted one. Pass them
# after the shape: qf_policy separate "${QF_OPTIONAL[@]}".
# shellcheck disable=SC2034  # read by the tests that load this file
QF_OPTIONAL=('provenance = "optional"' 'trusted_reporters = ["github:3003"]')

# qf_policy <separate|single|hardened>: the user-level policy for project wid
# (scope acme/widgets): worker 1001, approver 2002, quarantine = QF_LABEL.
#   separate  single_identity = false (the default)
#   single    1001 is also an approver; single_identity = true
#   hardened  single plus required_hardening = ["signatures"] (refuses at
#             entry: unit cases only)
# Extra toml lines after the shape are appended; QF_WORKERS replaces the
# worker_identities members.
qf_policy() {
  local shape="$1" lines
  shift
  lines=('scopes = ["github:github.com/acme/widgets"]' "worker_identities = [${QF_WORKERS:-\"github:1001\"}]"
         "quarantine = \"$QF_LABEL\"")
  case "$shape" in
    separate) lines+=('trusted_approvers = ["github:2002"]') ;;
    single)   lines+=('trusted_approvers = ["github:2002", "github:1001"]' 'single_identity = true') ;;
    hardened) lines+=('trusted_approvers = ["github:2002", "github:1001"]' 'single_identity = true'
                      'required_hardening = ["signatures"]') ;;
    *) echo "qf_policy: unknown shape $shape" >&2; return 1 ;;
  esac
  trust_fixture_policy "$HOME/.config/devagent/trust" "${lines[@]}" "$@"
}

# qf_project: project wid (origin acme/widgets, dir_prefix Issue-,
# transition_issue = true) on a tmp DA_HOME; an active Issue-7 and a parked
# Issue-8, each with a checklist; the quarantine backend stub through
# DEVAGENT_ISSUE_BACKEND_DIR with its state in QB_DIR, and the gh-stub on PATH
# logging into the same calls file (pull's fetch goes to gh directly). The
# stub starts with the approved base history (qf_history approved): every
# issue number it answers for was created by 3003 and approved by 2002.
qf_project() {
  trust_fixture_home
  unset GH_HOST DEVAGENT_ACTIVE_ISSUE DEVAGENT_ACTIVE_PROJECT DEVAGENT_PROJECT
  setup_tmp_devagent_home
  QB_DIR="$BATS_TEST_TMPDIR/qb"
  mkdir -p "$QB_DIR"
  : > "$QB_DIR/calls"
  export QB_DIR
  qf_history approved
  export DEVAGENT_ISSUE_BACKEND_DIR="$PLUGIN_ROOT/tests/fixtures/quarantine-backend"
  STUB_BIN="$BATS_TEST_TMPDIR/bin"
  mkdir -p "$STUB_BIN"
  cp "$PLUGIN_ROOT/tests/fixtures/gh-stub" "$STUB_BIN/gh"
  chmod +x "$STUB_BIN/gh"
  export PATH="$STUB_BIN:$PATH"
  export GH_STUB_CASE=standard GH_STUB_ARGV_LOG="$QB_DIR/calls"
  qf_claude_stub   # #717: the PATH tripwire, so no fixture pull reaches a real CLI
  DEVDOC="$BATS_TEST_TMPDIR/devDoc/wid"
  mkdir -p "$DEVDOC/Issue-7" "$DEVDOC/Issue-8" "$BATS_TEST_TMPDIR/wid"
  cat > "$DA_HOME/config.toml" <<CFG
[project.wid]
source_dir = "$BATS_TEST_TMPDIR/wid"
devdoc_dir = "$DEVDOC"

[project.wid.permissions]
transition_issue = true

[project.wid.issue_source]
backend = "github"
repo = "acme/widgets"
dir_prefix = "Issue-"
CFG
  cat > "$DA_HOME/state/wid.toml" <<STATE
active_issue = "Issue-7"
issue_dir = "$DEVDOC/Issue-7"
branch = "feat/7-widgets"

[parked]
Issue-8 = true
STATE
  local i
  for i in 7 8; do
    cat > "$DEVDOC/Issue-$i/checklist.md" <<CL
# Checklist — Issue-$i

Template: standard

## Revision 1

- [x] 0. pull
- [x] 2. draft
- [ ] 4. scope
- [ ] 8. branch
- [ ] 12. commit
- [ ] 18. ship
- [ ] 24. cleanup

## Log
CL
  done
}

# qf_empty_slot: no active issue, for a test about the pulled ticket alone. An
# in-scope pull also reads the tracker for the active issue it would displace
# (#1280), which a pinned call log or a call-numbered events.<k> file counts.
# Call after qf_project, never where the test re-pulls the active Issue-7.
qf_empty_slot() {
  local st="$DA_HOME/state/wid.toml"
  grep -vE '^(active_issue|issue_dir|branch) = ' "$st" > "$st.new" && mv "$st.new" "$st"
}

# qf_get <key>: a value of the state file. qf_absent <key>: the key is not there
# (exactly 1: a broken read is not absence).
qf_get() { python3 "$PLUGIN_ROOT/scripts/lib/_toml.py" get "$DA_HOME/state/wid.toml" "$1"; }
qf_absent() {
  local rc=0
  qf_get "$1" >/dev/null 2>&1 || rc=$?
  [ "$rc" -eq 1 ] || { echo "$1: get rc=$rc, want 1 (absent)" >&2; return 1; }
}

# qf_history <none|approved>: the stub's base history (#716), the records it
# prints before each `events` call's own (events.base.tsv, a file apart from
# events.tsv, so a test that clears or rewrites its own records keeps it).
#   approved  write it again: trust_fixture_history, the created record and
#             the approval label by approver 2002 (what qf_project starts with)
#   none      remove it: the stub prints a test's own records and nothing
#             else, for a test that reads the raw `events` output, or whose
#             issue was never approved
qf_history() {
  case "${1:-}" in
    none)     rm -f "$QB_DIR/events.base.tsv" ;;
    approved) trust_fixture_history > "$QB_DIR/events.base.tsv" ;;
    *) echo "qf_history: want none or approved, got '${1:-}'" >&2; return 1 ;;
  esac
}

# qf_ev <time> <seq> <actor> <atype> <kind> [<label>]: append one bc_rec line
# to the stub's events (label defaults to QF_LABEL). With QF_FOR=<num>, to the
# events the stub serves for that issue alone (#1280).
qf_ev() {
  printf '%s\t%s\t%s\t%s\t%s\tLA_x %s\n' "$1" "$2" "$3" "$4" "$5" "${6:-$QF_LABEL}" >> "$QB_DIR/events${QF_FOR:+.for-$QF_FOR}.tsv"
}

# qf_rec <time> <seq> <actor> <atype> <kind> [<detail>]: append one bc_rec
# line of any kind to the stub's events (detail defaults to empty) (#953).
qf_rec() {
  printf '%s\t%s\t%s\t%s\t%s\t%s\n' "$1" "$2" "$3" "$4" "$5" "${6:-}" >> "$QB_DIR/events.tsv"
}

# qf_claim_rec <sec> <seq> <actor> <kind> [<detail>]: print one bc_rec line
# dated <sec> seconds after 10:00:00 (the stub's own claim is dated 10:00:00)
# (#719). L and U are the claim label's labeled and unlabeled.
qf_claim_rec() {
  local kind="$4" detail="${5:-LA_c ${QB_CLAIM:-devagent:claimed}}"
  case "$kind" in L) kind=labeled ;; U) kind=unlabeled ;; esac
  printf '2026-11-02T10:00:%02dZ\t%s\t%s\tuser\t%s\t%s\n' "$1" "$2" "$3" "$kind" "$detail"
}

# qf_jira <approver> <worker>… [-- <policy line>…]: the stub as the JIRA backend
# and a JIRA-scoped policy of those account ids (#719).
qf_jira() {
  local jb="$BATS_TEST_TMPDIR/jira-backend" approver="$1" workers=""
  shift
  while [ $# -gt 0 ] && [ "$1" != -- ]; do workers+="${workers:+, }\"jira:$1\""; shift; done
  [ $# -eq 0 ] || shift
  mkdir -p "$jb"
  cp "$PLUGIN_ROOT/tests/fixtures/quarantine-backend/github.sh" "$jb/jira.sh"
  export DEVAGENT_ISSUE_BACKEND_DIR="$jb"
  trust_fixture_policy "$HOME/.config/devagent/trust" \
    'scopes = ["jira:corp.atlassian.net/PROJ"]' "worker_identities = [$workers]" \
    "trusted_approvers = [\"jira:$approver\"]" "quarantine = \"$QF_LABEL\"" \
    'trackers = { jira = { base_url = "https://corp.atlassian.net" } }' "$@"
}

# qf_crec <id> <author> <created> <last-edited|""> <body> [<atype>]: append one
# bc_crec line (id, author, atype, created, last-edited, body) to the stub's
# comment-records, TSV-escaped as jq's @tsv does; atype defaults to user (#953).
qf_crec() {
  jq -nr --arg id "$1" --arg au "$2" --arg cr "$3" --arg le "$4" --arg b "$5" --arg at "${6:-user}" \
    '[$id, $au, $at, $cr, $le, $b] | @tsv' | tr -d '\r' >> "$QB_DIR/crecs.tsv"
}

# qf_kinds <kind> <coverage>…: write the stub's `events --kinds` table as
# exactly these pairs, in the order given, replacing the GitHub default (#953).
qf_kinds() {
  if [ $(( $# % 2 )) -ne 0 ]; then echo "qf_kinds: want <kind> <coverage> pairs" >&2; return 1; fi
  : > "$QB_DIR/kinds.tsv"
  while [ $# -gt 0 ]; do
    printf '%s\t%s\n' "$1" "$2" >> "$QB_DIR/kinds.tsv"
    shift 2
  done
}

# qf_crecs_probe <out>: a tmp copy of the plugin's scripts/ and templates/ in
# QF_P2 whose staging_render first copies the staged crecs.jsonl to <out>
# (nothing when there is none), so a test proves its comment records reached
# pull's trust path before it asserts they never leak or steer (#953). Run
# "$QF_P2/scripts/pull.sh". Keep <out> outside DEVDOC and DA_HOME.
qf_crecs_probe() {
  QF_P2="$BATS_TEST_TMPDIR/plugin-crecs"
  mkdir -p "$QF_P2"
  cp -r "$PLUGIN_ROOT/scripts" "$PLUGIN_ROOT/templates" "$QF_P2/"
  {
    printf '\n'
    # shellcheck disable=SC2016  # shell text appended to the copy
    printf '%s\n' 'eval "_qf_staging_render_orig() $(declare -f staging_render | tail -n +2)"'
    # shellcheck disable=SC2016
    printf 'staging_render() { cp "$STAGE_DIR/crecs.jsonl" %q 2>/dev/null || true; _qf_staging_render_orig "$@"; }\n' "$1"
  } >> "$QF_P2/scripts/lib/staging.sh"
}

# qf_as_worker <id> <command…>: run the command as a second worker (#719): its
# own HOME (a copy of this test's policy), DA_HOME and devdoc under
# $BATS_TEST_TMPDIR/w<id>, kept between calls, over the same stub state
# (QB_DIR), with QB_WHOAMI=<id>. The policy must list both ids (QF_WORKERS).
qf_as_worker() {
  local id="$1" w="$BATS_TEST_TMPDIR/w$1"
  shift
  if [ ! -d "$w" ]; then
    mkdir -p "$w/home" "$w/da/state" "$w/devDoc"
    cp -r "$HOME/.config" "$w/home/"
    sed "s|^devdoc_dir = .*|devdoc_dir = \"$w/devDoc\"|" "$DA_HOME/config.toml" > "$w/da/config.toml"
  fi
  env HOME="$w/home" DA_HOME="$w/da" QB_WHOAMI="$id" "$@"
}

# qf_sleep_stub: a `sleep` first on PATH that logs its argument to
# $QB_DIR/sleep.calls and returns at once (#719). Call after qf_project.
qf_sleep_stub() {
  printf '#!/usr/bin/env bash\nprintf "%%s\\n" "$1" >> "$QB_DIR/sleep.calls"\n' > "$STUB_BIN/sleep"
  chmod +x "$STUB_BIN/sleep"
}

# qf_calls: the stub's call log, verbs only (gh-stub lines keep their argv).
qf_calls() { cut -d' ' -f1 "$QB_DIR/calls"; }

# qf_ticket <body-json> [<labels-json>] [<comments-json>] [<title-json>]: the
# ticket pull's fetch serves, through the gh-stub knobs (#715). Each argument is
# JSON exactly as the knob takes it (a JSON string, or a JSON array); an empty
# or absent argument leaves that knob's default.
qf_ticket() {
  export GH_STUB_BODY_JSON="$1"
  if [ -n "${2:-}" ]; then export GH_STUB_LABELS_JSON="$2"; fi
  if [ -n "${3:-}" ]; then export GH_STUB_COMMENTS_JSON="$3"; fi
  if [ -n "${4:-}" ]; then export GH_STUB_TITLE_JSON="$4"; fi
}

# qf_claude_stub: a `claude` on PATH (qf_project installs it) that appends its
# argv to $QB_DIR/claude.calls and exits 0, so a test can assert no screener
# call was made (the file absent). The log path is written into the stub's
# body when it is installed: the screener runs under `env -i` (#717), so the
# stub cannot read QB_DIR from its environment.
qf_claude_stub() {
  mkdir -p "$STUB_BIN"
  {
    printf '#!/bin/sh\n'
    printf '%s %q\n' "printf '%s\\n' \"\$*\" >>" "$QB_DIR/claude.calls"
  } > "$STUB_BIN/claude"
  chmod +x "$STUB_BIN/claude"
}
