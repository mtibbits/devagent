#!/usr/bin/env bats
# tests/doctor-split.bats — #1318: doctor checks scope's split thresholds in
# each project's table and in [defaults], through scope-rules.py's own parser.
# Untagged like every doctor test file: the doctor harness is unproven under Git Bash.
bats_require_minimum_version 1.5.0

load 'lib/bats-helpers'
load 'lib/doctor-harness'

setup() {
  setup_tmp_devagent_home
  seed_doctor_project
  stub_claude_cli enabled   # the quiet state: no live `claude plugin list` (#585)
}

teardown() { teardown_tmp_devagent_home; }

RULE="must be a number above 0 and at most 9999999, with at most 20 decimal places, got"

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
_has() { printf '%s\n' "$output" | grep -qxF -- "$1"; }

@test "doctor fails each malformed split threshold naming key and value" {
  _keys project.volk 'split_r1_prod_lines = "1,000"' 'split_r2_code_lines = 0' 'split_t1_hours = ""'
  run "$SCRIPTS/doctor.sh"
  [ "$status" -eq 1 ]
  _has "  FAIL project.volk.split_r1_prod_lines — $RULE \"1,000\""
  _has "  FAIL project.volk.split_r2_code_lines — $RULE 0"
  _has "  FAIL project.volk.split_t1_hours — $RULE \"\""
  [ "${lines[-1]}" = "FAIL (3 error(s))" ]
}

@test "doctor fails a malformed [defaults] split threshold, also under a valid project override" {
  _keys defaults 'split_r1_prod_lines = -5'
  _keys project.volk 'split_r1_prod_lines = 1200'
  run "$SCRIPTS/doctor.sh"
  [ "$status" -eq 1 ]
  _has "  FAIL defaults.split_r1_prod_lines — $RULE -5"
}

@test "doctor fails a misspelt split key" {
  _keys project.volk 'split_r2_code_line = 1200'
  run "$SCRIPTS/doctor.sh"
  [ "$status" -eq 1 ]
  _has "  FAIL project.volk.split_r2_code_line — unknown key; the split thresholds are split_r1_prod_lines, split_r2_code_lines and split_t1_hours"
}

@test "doctor names a split key with a space whole" {
  _keys defaults '"split_a b" = 1'
  run "$SCRIPTS/doctor.sh"
  [ "$status" -eq 1 ]
  _has '  FAIL defaults."split_a b" — unknown key; the split thresholds are split_r1_prod_lines, split_r2_code_lines and split_t1_hours'
}

@test "doctor fails when the split check itself cannot run" {
  _keys defaults 'split_t1_hours = 7'
  local real bin="$BATS_TEST_TMPDIR/bin"
  real="$(command -v python3)"
  mkdir -p "$bin"
  printf '#!/usr/bin/env bash\n[[ "$1" != */scope-rules.py ]] || exit 4\nexec "%s" "$@"\n' "$real" > "$bin/python3"
  chmod +x "$bin/python3"
  PATH="$bin:$PATH" run "$SCRIPTS/doctor.sh"
  [ "$status" -eq 1 ]
  _has "  FAIL split thresholds — the check could not run (exit 4)"
}

@test "doctor prints OK for a valid split threshold and nothing when unset" {
  run "$SCRIPTS/doctor.sh"
  [ "$status" -eq 0 ]
  [ "$(printf '%s\n' "$output" | grep -c 'split_')" -eq 0 ]
  _keys defaults 'split_t1_hours = 7.5'
  run "$SCRIPTS/doctor.sh"
  [ "$status" -eq 0 ]
  _has "  OK   defaults.split_t1_hours"
}

@test "the skeleton's three split keys read back at the shipped values once uncommented" {
  local skel="$BATS_TEST_TMPDIR/skel.toml"
  { echo '[defaults]'; sed -n 's/^# \(split_[a-z0-9_]* = .*\)$/\1/p' "$PLUGIN_ROOT/templates/config.toml.skel"; } > "$skel"
  [ "$(cat "$skel")" = '[defaults]
split_r1_prod_lines = 1000
split_r2_code_lines = 1500
split_t1_hours = 7' ]
  run python3 "$PLUGIN_ROOT/scripts/lib/scope-rules.py" thresholds --config "$skel"
  [ "$status" -eq 0 ]
  [ "${#lines[@]}" -eq 3 ]
}
