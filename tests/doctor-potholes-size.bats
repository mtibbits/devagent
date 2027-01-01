#!/usr/bin/env bats
# tests/doctor-potholes-size.bats — #1359: doctor shows each private pothole
# layer's triggers and bytes, against the ceiling where one is set, and fails a
# ceiling key that is invalid, misspelled or in a table that does not hold it.
# Shared files are set with real config keys: the TEMPLATE_PATHS_OVERRIDE seam
# would hide which table names the file. Untagged like every doctor test file.
bats_require_minimum_version 1.5.0

load 'lib/bats-helpers'
load 'lib/doctor-harness'

setup() {
  setup_tmp_devagent_home
  seed_doctor_project
  stub_claude_cli enabled   # the quiet state: no live `claude plugin list` (#585)
  printf '\n[paths]\n\n[project.volk.paths]\n' >> "$DA_HOME/config.toml"
  WF="$DA_HOME/shared.md"
  PR="$DA_HOME/fake-devdoc/templates/potholes.md"
  mkdir -p "${PR%/*}"
  cp "$DA_HOME/config.toml" "$DA_HOME/clean.toml"
}

teardown() { teardown_tmp_devagent_home; }

RULE="must be a whole number above 0, of at most 18 digits, got"
UNKNOWN="unknown key; the ceilings are potholes_max_triggers, potholes_max_bytes, potholes_workflow_max_triggers and potholes_workflow_max_bytes"

# _keys <table> <toml line>...: add the lines at the top of [<table>], fail-loud
# on a missing table (#335). _toml.py set cannot write every malformed value.
_keys() {
  python3 - "$DA_HOME/config.toml" "$@" <<'PY'
import sys
path, table, *lines = sys.argv[1:]
text = open(path, encoding="utf-8").read()
head = f"[{table}]\n"
assert text.count(head) == 1, f"no single [{table}] in {path}"
with open(path, "w", encoding="utf-8") as f:
    f.write(text.replace(head, head + "".join(line + "\n" for line in lines)))
PY
}
_reset() { cp "$DA_HOME/clean.toml" "$DA_HOME/config.toml"; }
_has() { printf '%s\n' "$output" | grep -qxF -- "$1" || { echo "no row: $1"; printf '%s\n' "$output" | grep -i pothole; return 1; }; }
# A FAIL in a global table ends doctor before the per-project checks, so a test of
# both tables runs doctor once for each.
_no()  { ! printf '%s\n' "$output" | grep -qF -- "$1" || { echo "unexpected: $1"; return 1; }; }

# _entries <file> <n> <suffix>: a layer of n entries, one trigger and 22 bytes each
# (the newline included).
# The suffix keeps the two layers from repeating each other's entries.
_entries() {
  local i
  printf '%s\n' '# Register' '' '## A heading' > "$1"
  for ((i = 1; i <= $2; i++)); do printf -- '- %s%05d (Issue-%03d).\n' "$3" "$i" 1; done >> "$1"
}

@test "doctor shows triggers and bytes per layer with no ceiling" {
  _keys paths "potholes_workflow = \"$WF\""
  _entries "$WF" 3 a
  printf '%s\n' '# R' '' '## H' '- one (Issue-1; Issue-2; Issue-3).' > "$PR"
  run "$SCRIPTS/doctor.sh"
  [ "$status" -eq 0 ]
  _has "  OK   potholes register size (workflow layer): triggers 3, bytes 66 (no ceiling)"
  _has "  OK   potholes register size (project layer): triggers 3, bytes 35 (no ceiling)"
}

# _edge <entries> <status> <row tail>: the project layer at that size, its row whole.
_edge() {
  _entries "$PR" "$1" b
  run "$SCRIPTS/doctor.sh"
  [ "$status" -eq 0 ] || return 1
  _has "  $2 potholes register size (project layer): $3"
}

@test "doctor: below, from 90%, and over, for triggers" {
  _keys project.volk.paths 'potholes_max_triggers = 20'
  _edge 17 'OK  ' "triggers 17 of 20, bytes 374"
  _edge 18 WARN "triggers 18 of 20, bytes 396 — triggers at 90% or more of the ceiling: plan a curation of $PR"
  _edge 20 WARN "triggers 20 of 20, bytes 440 — triggers at 90% or more of the ceiling: plan a curation of $PR"
  _edge 21 WARN "triggers 21 of 20, bytes 462 — over its ceiling in triggers: a curation is due (the operator can draft one with /devagent:curate volk --layer project)"
}

@test "doctor: below, from 90%, and over, for bytes" {
  _keys project.volk.paths 'potholes_max_bytes = 440'
  _edge 17 'OK  ' "triggers 17, bytes 374 of 440"
  _edge 18 WARN "triggers 18, bytes 396 of 440 — bytes at 90% or more of the ceiling: plan a curation of $PR"
  _edge 20 WARN "triggers 20, bytes 440 of 440 — bytes at 90% or more of the ceiling: plan a curation of $PR"
  _edge 21 WARN "triggers 21, bytes 462 of 440 — over its ceiling in bytes: a curation is due (the operator can draft one with /devagent:curate volk --layer project)"
}

@test "doctor: the shared layer is judged against its own ceiling, both numbers" {
  _keys paths "potholes_workflow = \"$WF\"" 'potholes_workflow_max_triggers = 2' 'potholes_workflow_max_bytes = 50'
  _keys project.volk.paths 'potholes_max_triggers = 100' 'potholes_max_bytes = 40000'
  _entries "$WF" 3 a
  _entries "$PR" 3 b
  run "$SCRIPTS/doctor.sh"
  [ "$status" -eq 0 ]
  _has "  WARN potholes register size (workflow layer): triggers 3 of 2, bytes 66 of 50 — over its ceiling in triggers and bytes: a curation is due (the operator can draft one with /devagent:curate volk --layer workflow)"
  _has "  OK   potholes register size (project layer): triggers 3 of 100, bytes 66 of 40000"
}

@test "doctor: no row for a layer that is absent, empty or not configured" {
  _entries "$PR" 1 b
  run "$SCRIPTS/doctor.sh"
  [ "$status" -eq 0 ]
  _has "  OK   potholes register size (project layer): triggers 1, bytes 22 (no ceiling)"
  _no "potholes register size (workflow layer)"
  : > "$PR"
  _keys paths "potholes_workflow = \"$WF\""   # named, and no such file
  run "$SCRIPTS/doctor.sh"
  [ "$status" -eq 0 ]
  _no "potholes register size"
}

@test "doctor: headings only is zero; unreadable is a FAIL" {
  _entries "$PR" 0 b
  _keys paths "potholes_workflow = \"$WF\""
  mkdir "$WF"      # a directory: unreadable as a file for root too
  run "$SCRIPTS/doctor.sh"
  [ "$status" -eq 1 ]
  _has "  OK   potholes register size (project layer): triggers 0, bytes 0 (no ceiling)"
  _has "  FAIL potholes register size (workflow layer) — $WF could not be read"
}

@test "doctor: a measurement that fails is a FAIL, never a zero" {
  _entries "$PR" 2 b
  # an awk that fails for this measurement only; a seed that cannot be read would
  # already end doctor at its global seed check
  printf '#!/bin/sh\n[ "$MODE" != entries ] || exit 2\nexec %s "$@"\n' "$(command -v awk)" > "$STUBBIN/awk"
  chmod +x "$STUBBIN/awk"
  run "$SCRIPTS/doctor.sh"
  [ "$status" -eq 1 ]
  _has "  FAIL potholes register size (project layer) — could not be measured"
}

@test "doctor fails each bad ceiling by key name" {
  local t=project.volk.paths
  _entries "$PR" 1 b
  _entries "$WF" 1 a
  _keys "$t" "potholes_workflow = \"$WF\"" 'potholes_max_triggers = 0' 'potholes_max_bytes = 1000' \
    'potholes_workflow_max_triggers = -5' 'potholes_workflow_max_bytes = 1.5'
  run "$SCRIPTS/doctor.sh"
  [ "$status" -eq 1 ]
  _has "  FAIL $t.potholes_max_triggers — $RULE '0'"
  _has "  FAIL $t.potholes_workflow_max_triggers — $RULE '-5'"
  _has "  FAIL $t.potholes_workflow_max_bytes — $RULE '1.5'"
  _has "  OK   potholes register size (project layer): triggers 1 of an invalid ceiling, bytes 22 of 1000"
  _has "  OK   potholes register size (workflow layer): triggers 1 of an invalid ceiling, bytes 22 of an invalid ceiling"
  _reset
  _keys "$t" "potholes_workflow = \"$WF\"" 'potholes_max_triggers = "lots"' 'potholes_max_bytes = ""' \
    'potholes_workflow_max_triggers = true' 'potholes_workflow_max_bytes = [100]'
  run "$SCRIPTS/doctor.sh"
  [ "$status" -eq 1 ]
  _has "  FAIL $t.potholes_max_triggers — $RULE 'lots'"
  _has "  FAIL $t.potholes_max_bytes — $RULE ''"
  _has "  FAIL $t.potholes_workflow_max_triggers — $RULE 'true'"
  _has "  FAIL $t.potholes_workflow_max_bytes — $RULE '[100]'"
  _reset
  _keys paths "potholes_workflow = \"$WF\"" 'potholes_workflow_max_triggers = 0' 'potholes_workflow_max_bytes = "lots"'
  run "$SCRIPTS/doctor.sh"
  [ "$status" -eq 1 ]
  _has "  FAIL paths.potholes_workflow_max_triggers — $RULE '0'"
  _has "  FAIL paths.potholes_workflow_max_bytes — $RULE 'lots'"
}

@test "doctor fails a ceiling that is a table, in either table" {
  printf '%s\n' '[project.volk.paths.potholes_max_bytes]' 'x = 1' >> "$DA_HOME/config.toml"
  run "$SCRIPTS/doctor.sh"
  [ "$status" -eq 1 ]
  _has "  FAIL project.volk.paths.potholes_max_bytes — $RULE a table"
  _reset
  printf '%s\n' '[paths.potholes_workflow_max_bytes]' 'x = 1' >> "$DA_HOME/config.toml"
  _keys paths "potholes_workflow = \"$WF\""
  run "$SCRIPTS/doctor.sh"
  [ "$status" -eq 1 ]
  _has "  FAIL paths.potholes_workflow_max_bytes — $RULE a table"
}

@test "doctor fails a misspelled ceiling key" {
  local k t bad=(potholes_max_trigers pothole_max_bytes potholes_workflow_maxbytes pothoels_max_bytes Potholes_Max_Bytes
    potholse_triggers_max poholes_maxtriggers max_potholes)
  for t in paths project.volk.paths; do
    _reset
    _keys "$t" "${bad[@]/%/ = 100}"
    run "$SCRIPTS/doctor.sh"
    [ "$status" -eq 1 ] || { echo "$t: exit $status"; return 1; }
    for k in "${bad[@]}"; do _has "  FAIL $t.$k — $UNKNOWN" || return 1; done
  done
}

@test "doctor fails a ceiling where nothing reads it" {
  _keys paths 'potholes_max_bytes = 100' 'potholes_workflow_max_bytes = 100'   # and [paths] names no shared file
  run "$SCRIPTS/doctor.sh"
  [ "$status" -eq 1 ]
  _has "  FAIL paths.potholes_max_bytes — never read here: the project layer's ceiling is set in [project.<name>.paths]"
  _has "  FAIL paths.potholes_workflow_max_bytes — never read here: [paths] names no potholes_workflow file"
  _reset
  _keys project.volk.paths 'potholes_workflow_max_triggers = 100'   # nor does the project name one
  run "$SCRIPTS/doctor.sh"
  [ "$status" -eq 1 ]
  _has "  FAIL project.volk.paths.potholes_workflow_max_triggers — never read here: this project uses the shared file named in [paths]; set the ceiling there, or name potholes_workflow in this table too"
}

@test "doctor fails a ceiling written outside the two paths tables" {
  local k t keys=(potholes_max_triggers potholes_max_bytes potholes_workflow_max_triggers potholes_workflow_max_bytes potholes_max_trigers)
  for t in defaults project.volk; do
    _reset
    _keys "$t" "${keys[@]/%/ = 100}"
    run "$SCRIPTS/doctor.sh"
    [ "$status" -eq 1 ] || { echo "$t: exit $status"; return 1; }
    for k in "${keys[@]}"; do
      _has "  FAIL $t.$k — never read here: a pothole layer's ceiling is set in [paths] or [project.<name>.paths]" || return 1
    done
  done
}

@test "doctor leaves legal keys alone" {
  _keys paths "potholes_workflow = \"$WF\"" "denylist_path = \"$DA_HOME/deny.txt\"" 'potholes_workflow_max_bytes = 1000'
  _keys project.volk.paths 'potholes = "templates/potholes.md"' "potholes_workflow = \"$WF\"" 'potholes_domain_nouns = ["x"]' \
    'imPlan_template = "templates/none.md"' '"checklist-standard" = "templates/none.md"' 'potholes_workflow_max_bytes = 1000' 'potholes_max_triggers = 5'
  _keys defaults 'watchdog_silent_max_secs = 3600'
  _entries "$PR" 1 b
  run "$SCRIPTS/doctor.sh"
  _has "  OK   potholes register size (project layer): triggers 1 of 5, bytes 22"   # the project checks ran
  _no "unknown key"
  _no "never read here"
  _no "$RULE"
}

@test "doctor: a project with its own shared file ignores the [paths] ceiling" {
  _keys paths "potholes_workflow = \"$DA_HOME/other.md\"" 'potholes_workflow_max_triggers = 1'
  _keys project.volk.paths "potholes_workflow = \"$WF\""
  _entries "$WF" 3 a
  run "$SCRIPTS/doctor.sh"
  [ "$status" -eq 0 ]
  _has "  OK   potholes register size (workflow layer): triggers 3, bytes 66 (no ceiling)"
  _keys project.volk.paths 'potholes_workflow_max_triggers = 2'
  run "$SCRIPTS/doctor.sh"
  [ "$status" -eq 0 ]
  _has "  WARN potholes register size (workflow layer): triggers 3 of 2, bytes 66 — over its ceiling in triggers: a curation is due (the operator can draft one with /devagent:curate volk --layer workflow)"
}

@test "doctor: a missing or broken config gets no pothole row" {
  printf 'broken = =\n' >> "$DA_HOME/config.toml"
  run "$SCRIPTS/doctor.sh"
  [ "$status" -eq 1 ]
  _no pothole
  printf '%s\n' "$output" | grep -q '^  FAIL config is valid TOML'
  rm "$DA_HOME/config.toml"
  run "$SCRIPTS/doctor.sh"
  [ "$status" -eq 1 ]
  _no pothole
  printf '%s\n' "$output" | grep -q '^  FAIL config exists'
}
