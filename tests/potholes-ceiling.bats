#!/usr/bin/env bats
# tests/potholes-ceiling.bats — #1359: a private pothole layer's size in
# triggers and bytes, its ceiling, and what an over-ceiling layer leaves alone.
# Untagged for Git Bash, like the register's other library and promotion files.
bats_require_minimum_version 1.5.0

load 'helpers/common'
load 'helpers/potholes-fixture'

setup()    { potholes_fixture_setup; use_workflow; }
teardown() { devagent_test_teardown; }

DOCS='## Docs / edit-neighborhood hygiene'

# One layer set that holds every class of line: an entry, a merged entry, a copy
# of a seed entry, a repeat within a layer and across layers, a malformed
# citation, a retired entry, and an indented line after an entry and after a copy.
_every_class() {
    seed_workflow_layer \
        '- shared one (testproj Issue-1).' \
        '  more of shared one' \
        '- merged (testproj Issue-2; testproj Issue-3; volk Issue-4).' \
        '- a seed line (testproj Issue-5).' \
        '  after a copy' \
        '- shared one (volk Issue-6).' \
        '- no citation at all' \
        '' \
        '## Retired (mechanised)' \
        '- [x] gone — mechanised by y (testproj Issue-7).'
    seed_project_layer \
        '- merged (Issue-11).' \
        '- caché (Issue-12; Issue-13).'
}

# _size <layer>: "<triggers> <bytes>" of one private layer.
_size() { potholes_layer_sizes testproj | awk -F'\t' -v l="$1" '$1 == l { print $2, $3 }'; }
_bytes() { printf '%s\n' "$@" | LC_ALL=C wc -c | tr -d ' '; }

@test "show potholes: union output is unchanged by the walk (golden)" {
    _every_class
    cat > "$BATS_TEST_TMPDIR/want" <<WANT
# === template potholes (layers=seed,workflow,project) ===
# layer: seed
# source: $SEED

# Pothole register

## Bash exit-status & control flow
- a seed line (Issue-7).

## Docs / edit-neighborhood hygiene
- another seed line (Issue-8).

# layer: workflow
# source: $WF

# WF

## Docs / edit-neighborhood hygiene
- shared one (testproj Issue-1).
  more of shared one
- merged (testproj Issue-2; testproj Issue-3; volk Issue-4).
  after a copy
- no citation at all


# layer: project
# source: $PROJ_REG

# Pothole register (project)

## Docs / edit-neighborhood hygiene
- a project line (Issue-9).
- caché (Issue-12; Issue-13).

## Project-only heading
- p (Issue-10).
WANT
    "$DEVAGENT_ROOT/scripts/template.sh" --project testproj show potholes > "$BATS_TEST_TMPDIR/got"
    diff "$BATS_TEST_TMPDIR/want" "$BATS_TEST_TMPDIR/got"
}

@test "size: an entry with three citations is three triggers" {
    local line='- merged (testproj Issue-2; testproj Issue-3; volk Issue-4).'
    seed_workflow_layer "$line"
    potholes_lib
    [ "$(_size workflow)" = "3 $(_bytes "$line")" ]
}

@test "size: retired entries and copies of seed entries count nothing" {
    potholes_lib
    seed_workflow_layer '- one (testproj Issue-1).'
    local before; before="$(_size workflow)"
    [ "$before" = "1 $(_bytes '- one (testproj Issue-1).')" ]
    seed_workflow_layer '- one (testproj Issue-1).' '- a seed line (testproj Issue-5; volk Issue-6).' \
        '' '## Retired (mechanised)' '- [x] gone — mechanised by y (testproj Issue-7).'
    [ "$(_size workflow)" = "$before" ]
    # control: an ordinary entry changes both numbers
    seed_workflow_layer '- one (testproj Issue-1).' '- two (testproj Issue-2).'
    [ "$(_size workflow)" = "2 $(_bytes '- one (testproj Issue-1).' '- two (testproj Issue-2).')" ]
}

@test "size: a repeat counts once, in the first place" {
    potholes_lib
    seed_workflow_layer '- one (testproj Issue-1).' '- one (volk Issue-2; volk Issue-3).'
    seed_project_layer '- one (Issue-4).'
    [ "$(_size workflow)" = "1 $(_bytes '- one (testproj Issue-1).')" ]
    [ "$(_size project)" = "2 $(_bytes '- a project line (Issue-9).' '- p (Issue-10).')" ]
}

@test "size: a malformed citation is one trigger and its whole line" {
    potholes_lib
    seed_workflow_layer '- no citation at all' '- half (testproj Issue-1; nonsense).'
    [ "$(_size workflow)" = "2 $(_bytes '- no citation at all' '- half (testproj Issue-1; nonsense).')" ]
}

@test "size: a multi-byte character counts in bytes" {
    local loc; loc="$(locale -a | grep -iE '^(C|en_US)\.utf-?8$' | head -1)"
    [ -n "$loc" ] || skip "no UTF-8 locale on this host"
    potholes_lib
    seed_workflow_layer '- caché (testproj Issue-1).'
    # 27 characters, 28 bytes, and the newline
    [ "$(LC_ALL="$loc" _size workflow)" = "1 29" ]
}

@test "size: the entries are the ones pothole_pages.py loads" {
    _every_class
    potholes_lib
    local rows; rows="$(potholes_entries seed "$SEED" workflow "$WF" project "$PROJ_REG")"
    local c
    for c in read copy retired; do grep -q "^$c"$'\t' <<< "$rows"; done
    potholes_show_union testproj > "$BATS_TEST_TMPDIR/union"
    python3 -X utf8 - "$DEVAGENT_ROOT/scripts/lib" "$BATS_TEST_TMPDIR/union" > "$BATS_TEST_TMPDIR/pages" <<'PY'
import sys
sys.path.insert(0, sys.argv[1])
import pothole_pages as pp
layer, count, size = None, {}, {}
for _, is_entry, text in pp.blocks(pp.read_text(sys.argv[2])):
    if text.startswith("# layer: "):
        layer = text.split()[2]
    if is_entry:
        count[layer] = count.get(layer, 0) + 1
        size[layer] = size.get(layer, 0) + len(text.encode())
for layer in ("seed", "workflow", "project"):
    print(layer, count[layer], size[layer])
PY
    awk -F'\t' '$1 == "read" { n[$2]++; b[$2] += $5 }
        END { split("seed workflow project", l, " "); for (i = 1; i <= 3; i++) print l[i], n[l[i]], b[l[i]] }' \
        <<< "$rows" > "$BATS_TEST_TMPDIR/rows"
    diff "$BATS_TEST_TMPDIR/pages" "$BATS_TEST_TMPDIR/rows"
    # and the sizes are the sums of those rows
    [ "$(_size workflow | cut -d' ' -f2)" = "$(awk '$1 == "workflow" { print $3 }' "$BATS_TEST_TMPDIR/pages")" ]
    [ "$(_size project | cut -d' ' -f2)" = "$(awk '$1 == "project" { print $3 }' "$BATS_TEST_TMPDIR/pages")" ]
}

@test "entries: a copy names the layer it copies" {
    potholes_lib
    local f="$BATS_TEST_TMPDIR/any.md" line='- a seed line (volk Issue-5; volk Issue-6).'
    printf '%s\n' '## H' '- own (volk Issue-1).' "$line" > "$f"
    run potholes_entries seed "$SEED" workflow "$f"
    [ "$status" -eq 0 ]
    [ "${#lines[@]}" -eq 4 ]
    [ "${lines[2]}" = "read"$'\t'"workflow"$'\t'"-"$'\t'"1"$'\t'"22"$'\t'"- own (volk Issue-1)." ]
    [ "${lines[3]}" = "copy"$'\t'"workflow"$'\t'"seed"$'\t'"2"$'\t'"$(_bytes "$line")"$'\t'"$line" ]
}

@test "size: an unreadable layer is not zero, and a layer of headings is" {
    potholes_lib
    seed_project_layer
    mkdir -p "$WF"      # a directory: unreadable as a file for root too
    run potholes_layer_sizes testproj
    [ "$status" -eq 0 ]
    [ "${lines[0]}" = "workflow"$'\t'"unreadable"$'\t'"unreadable"$'\t'"$WF" ]
    [ "${lines[1]}" = "project"$'\t'"2"$'\t'"$(_bytes '- a project line (Issue-9).' '- p (Issue-10).')"$'\t'"$PROJ_REG" ]
    rmdir "$WF"
    seed_workflow_layer
    [ "$(_size workflow)" = "0 0" ]
}

@test "size: a seed that cannot be read stops the measurement; an absent one copies nothing" {
    potholes_lib
    seed_workflow_layer '- a seed line (testproj Issue-5).'
    [ "$(_size workflow)" = "0 0" ]
    rm "$SEED"
    [ "$(_size workflow)" = "1 $(_bytes '- a seed line (testproj Issue-5).')" ]
    mkdir "$SEED"
    run potholes_layer_sizes testproj
    [ "$status" -eq 2 ]
    [ -z "$output" ]
}

@test "size: mawk agrees" {
    command -v mawk >/dev/null || skip "no mawk on this host"
    _every_class
    potholes_lib
    local want got
    want="$(potholes_entries seed "$SEED" workflow "$WF" project "$PROJ_REG"; potholes_layer_sizes testproj)"
    mkdir "$BATS_TEST_TMPDIR/bin"
    ln -s "$(command -v mawk)" "$BATS_TEST_TMPDIR/bin/awk"
    got="$(PATH="$BATS_TEST_TMPDIR/bin:$PATH"
           potholes_entries seed "$SEED" workflow "$WF" project "$PROJ_REG"; potholes_layer_sizes testproj)"
    [ -n "$want" ]
    [ "$got" = "$want" ]
}

# --- the ceilings --------------------------------------------------------------

CFG() { printf '%s\n' "$HOME/.claude/devagent/config.toml"; }
# _toml_add <line>...: raw lines at the end of the config; the config helpers
# cannot write every malformed kind.
_toml_add() { printf '%s\n' "$@" >> "$(CFG)"; config_prime_clear; }
# _read_ceiling <dotted key>: rc in $rc, the setter's globals in this shell.
_read_ceiling() { rc=0; potholes_ceiling_read "$1" || rc=$?; }

@test "ceiling: every invalid kind is invalid, absent is absent" {
    potholes_lib
    cp "$(CFG)" "$BATS_TEST_TMPDIR/clean.toml"
    local key=project.testproj.paths.potholes_max_bytes rc n=0 v
    _toml_add '[project.testproj.paths]'
    _read_ceiling "$key"
    [ "$rc" -eq 1 ]
    for v in 0 -5 1.5 '"lots"' '""' true '[100]' '"007"' 2026-12-30 1234567890123456789; do
        cp "$BATS_TEST_TMPDIR/clean.toml" "$(CFG)"
        _toml_add '[project.testproj.paths]' "potholes_max_bytes = $v"
        _read_ceiling "$key"
        [ "$rc" -eq 2 ] || { echo "$v: rc $rc"; return 1; }
        [ -z "$POTHOLES_CEILING" ]
        case "$v" in
            '[100]') [[ "$POTHOLES_CEILING_GOT" == "'"*100*"'" ]] ;;
            *) v="${v//\"/}"; [ "$POTHOLES_CEILING_GOT" = "'$v'" ] || { echo "$v: $POTHOLES_CEILING_GOT"; return 1; } ;;
        esac
        n=$((n + 1))
    done
    for v in '[project.testproj.paths.potholes_max_bytes]' '[[project.testproj.paths.potholes_max_bytes]]'; do
        cp "$BATS_TEST_TMPDIR/clean.toml" "$(CFG)"
        _toml_add "$v" 'x = 1'
        _read_ceiling "$key"
        [ "$rc" -eq 2 ] || { echo "$v: rc $rc"; return 1; }
        [ "$POTHOLES_CEILING_GOT" = "a table" ]
        n=$((n + 1))
    done
    [ "$n" -eq 12 ]
}

@test "ceiling: 18 digits is valid, a quoted number is valid, a non-ASCII digit is not" {
    potholes_lib
    local rc
    _toml_add '[project.testproj.paths]' 'potholes_max_bytes = 999999999999999999' 'potholes_max_triggers = "100"' \
        'potholes_workflow_max_bytes = "1٣"' 'potholes_workflow_max_triggers = 1_000'
    _read_ceiling project.testproj.paths.potholes_max_bytes
    [ "$rc" -eq 0 ]; [ "$POTHOLES_CEILING" = 999999999999999999 ]
    _read_ceiling project.testproj.paths.potholes_max_triggers
    [ "$rc" -eq 0 ]; [ "$POTHOLES_CEILING" = 100 ]
    _read_ceiling project.testproj.paths.potholes_workflow_max_triggers
    [ "$rc" -eq 0 ]; [ "$POTHOLES_CEILING" = 1000 ]
    _read_ceiling project.testproj.paths.potholes_workflow_max_bytes
    [ "$rc" -eq 2 ]
}

@test "ceiling: a long or multi-line value is shown on one short line" {
    potholes_lib
    local rc
    _toml_add '[project.testproj.paths]' 'potholes_max_bytes = "one\ntwo aaaaaaaaaabbbbbbbbbbccccccccccdddddddddd"'
    _read_ceiling project.testproj.paths.potholes_max_bytes
    [ "$rc" -eq 2 ]
    [ "$POTHOLES_CEILING_GOT" = "'one?two aaaaaaaaaabbbbbbbbbbccccccccccdd'" ]
}

@test "ceiling: an unreadable config is not \"not set\"" {
    potholes_lib
    local rc
    _toml_add 'broken = ='
    _read_ceiling paths.potholes_workflow_max_bytes
    [ "$rc" -eq 3 ]
}

@test "ceiling: the shared table is the one that names the shared file" {
    potholes_lib
    cp "$(CFG)" "$BATS_TEST_TMPDIR/clean.toml"
    potholes_ceiling_table testproj project
    [ "$POTHOLES_CEILING_TABLE" = project.testproj.paths ]
    _toml_add '[paths]' "potholes_workflow = \"$WF\""
    potholes_ceiling_table testproj workflow
    [ "$POTHOLES_CEILING_TABLE" = paths ]
    _toml_add '[project.testproj.paths]' 'potholes_workflow = ""'
    potholes_ceiling_table testproj workflow
    [ "$POTHOLES_CEILING_TABLE" = paths ]
    cp "$BATS_TEST_TMPDIR/clean.toml" "$(CFG)"
    _toml_add '[paths]' "potholes_workflow = \"$WF\"" '[project.testproj.paths]' 'potholes_workflow = "/own/file.md"'
    potholes_ceiling_table testproj workflow
    [ "$POTHOLES_CEILING_TABLE" = project.testproj.paths ]
}

# _judge <n> <max>: "over", "near" or "below", the same for either number.
_judge() {
    potholes_ceiling_judge "$1" "$2" 1 -
    local t="${POTHOLES_SIZE_OVER:+over}${POTHOLES_SIZE_NEAR:+near}"
    potholes_ceiling_judge 1 - "$1" "$2"
    [ "$t" = "${POTHOLES_SIZE_OVER:+over}${POTHOLES_SIZE_NEAR:+near}" ] || return 1
    printf '%s\n' "${t:-below}"
}

@test "ceiling: the 90% boundary" {
    potholes_lib
    local want got=""
    want="13/15 below 14/15 near 15/15 near 16/15 over 0/1 below 1/1 near 2/1 over 89/100 below 90/100 near 100/100 near 101/100 over"
    local c
    for c in 13/15 14/15 15/15 16/15 0/1 1/1 2/1 89/100 90/100 100/100 101/100; do
        got+="${got:+ }$c $(_judge "${c%/*}" "${c#*/}")"
    done
    [ "$got" = "$want" ] || { echo "$got"; return 1; }
    # the largest legal ceiling: no overflow on either side of its 90%
    [ "$(_judge 899999999999999999 999999999999999999)" = below ]
    [ "$(_judge 900000000000000000 999999999999999999)" = near ]
    [ "$(_judge 999999999999999999 999999999999999999)" = near ]
}

@test "ceiling: one number set judges that number only" {
    potholes_lib
    potholes_ceiling_judge 87 100 27438 -
    [ "$POTHOLES_SIZE_TEXT" = "triggers 87 of 100, bytes 27438" ]
    [ -z "$POTHOLES_SIZE_OVER$POTHOLES_SIZE_NEAR" ]
    potholes_ceiling_judge 87 - 27438 27000
    [ "$POTHOLES_SIZE_TEXT" = "triggers 87, bytes 27438 of 27000" ]
    [ "$POTHOLES_SIZE_OVER" = bytes ]
    potholes_ceiling_judge 87 - 27438 -
    [ "$POTHOLES_SIZE_TEXT" = "triggers 87, bytes 27438 (no ceiling)" ]
    potholes_ceiling_judge 87 80 27438 27000
    [ "$POTHOLES_SIZE_OVER" = "triggers and bytes" ]
    # over in one and near in the other: only the first is over
    potholes_ceiling_judge 87 80 27438 28000
    [ "$POTHOLES_SIZE_OVER" = triggers ]
    [ "$POTHOLES_SIZE_NEAR" = bytes ]
    potholes_ceiling_judge 87 invalid 27438 40000
    [ "$POTHOLES_SIZE_TEXT" = "triggers 87 of an invalid ceiling, bytes 27438 of 40000" ]
    [ -z "$POTHOLES_SIZE_OVER$POTHOLES_SIZE_NEAR" ]
}

# --- what an over-ceiling layer leaves alone -------------------------------------

# _ops: stage one op of each kind on the project layer, then drain them. Every
# line printed, with the temp root and the commit id made stable.
_ops() {
    local a flag old new
    for a in \
        "--add|Docs / edit-neighborhood hygiene|- a new line (Issue-1)." \
        "--amend|- to amend (Issue-21).|- amended (Issue-21; Issue-1)." \
        "--retire|- to retire (Issue-20).|a check"; do
        IFS='|' read -r flag old new <<< "$a"
        bash "$PP" testproj "$ID" "$flag" --layer project "$old" "$new" 2>&1; echo "rc $?"
    done
    bash "$PP" testproj "$ID" --apply 2>&1; echo "rc $?"
}
_stable() { sed -E -e "s#$DEVAGENT_TMP#TMP#g" -e 's/(committed|status: applied) [0-9a-f]{7,40}/\1 SHA/'; }

@test "over its ceiling, --add, --amend and --retire stage and apply as with none, and as they do today" {
    potholes_lib
    seed_project_layer '- to retire (Issue-20).' '- to amend (Issue-21).'
    local start; start="$(git -C "$DEVDOC_REPO" rev-parse HEAD)"
    # what promote-potholes.sh printed at 84c0c730, before the ceilings
    cat > "$BATS_TEST_TMPDIR/today" <<'WANT'
promote-potholes.sh: staged for Issue-1 (project layer): - a new line (Issue-1).
rc 0
promote-potholes.sh: staged amend for Issue-1 (project layer): - to amend (Issue-21). → - amended (Issue-21; Issue-1).
rc 0
promote-potholes.sh: staged retire for Issue-1 (project layer): - to retire (Issue-20). → - [Docs / edit-neighborhood hygiene] to retire — mechanised by a check (Issue-20; Issue-1).
rc 0
promote-potholes.sh: promote-potholes: 3 op(s) applied for Issue-1 to TMP/devdoc/testproj/templates/potholes.md (project layer) — committed SHA on main (NOT pushed)
rc 0
WANT
    _ops | _stable > "$BATS_TEST_TMPDIR/without"
    _stable < "$ID/potholes-promotion.md" > "$BATS_TEST_TMPDIR/staging"
    cp "$PROJ_REG" "$BATS_TEST_TMPDIR/layer"
    diff "$BATS_TEST_TMPDIR/today" "$BATS_TEST_TMPDIR/without"

    git -C "$DEVDOC_REPO" reset -q --hard "$start"
    rm -f "$ID/potholes-promotion.md"
    _toml_add '[project.testproj.paths]' 'potholes_max_triggers = 1' 'potholes_max_bytes = 1'
    potholes_ceiling_max testproj project triggers
    [ "$POTHOLES_CEILING_MAX" = 1 ]          # the ceiling is live, and the layer is over it
    [ "$(_size project | cut -d' ' -f1)" -gt 1 ]
    _ops | _stable > "$BATS_TEST_TMPDIR/with"
    diff "$BATS_TEST_TMPDIR/without" "$BATS_TEST_TMPDIR/with"
    diff "$BATS_TEST_TMPDIR/staging" <(_stable < "$ID/potholes-promotion.md")
    diff "$BATS_TEST_TMPDIR/layer" "$PROJ_REG"
}

# --- the documents -----------------------------------------------------------------

@test "docs: the four keys are in the skeleton, the configuration page and the spec" {
    potholes_lib
    local k f n=0
    for k in "${POTHOLES_CEILING_KEYS[@]}"; do
        for f in templates/config.toml.skel docs/configuration.md docs/specs/2026-05-19-devagent-plugin-design.md; do
            grep -qE "(^|[^a-z_])$k([^a-z_]|\$)" "$DEVAGENT_ROOT/$f" || { echo "$k is not in $f"; return 1; }
        done
        n=$((n + 1))
    done
    [ "$n" -eq 4 ]
    # two sentences that the ceilings made false
    run bash -c "cat '$DEVAGENT_ROOT/docs/configuration.md' '$DEVAGENT_ROOT/docs/specs/2026-05-19-devagent-plugin-design.md' | tr -s ' \n' ' ' | grep -oE 'the one key that reads the global table|no other key reads the global table'"
    [ "$status" -eq 1 ]
}

@test "docs: the skeleton's ceilings, uncommented, are read as valid" {
    potholes_lib
    local rc what
    grep -E '^# (\[paths\]|potholes_workflow_max_[a-z]+ = )' "$DEVAGENT_ROOT/templates/config.toml.skel" | sed 's/^# //' >> "$(CFG)"
    config_prime_clear
    for what in triggers bytes; do
        _read_ceiling "paths.potholes_workflow_max_$what"
        [ "$rc" -eq 0 ]
    done
}

# --- #1360: a dropped lesson, and the size of a file that is not the layer yet -------

@test "#1360 size: a dropped lesson counts nothing" {
    potholes_lib
    seed_workflow_layer '- one (testproj Issue-1).'
    local before; before="$(_size workflow)"
    seed_workflow_layer '- one (testproj Issue-1).' '' '## Retired (mechanised)' \
        "- [Docs / edit-neighborhood hygiene] gone${POTHOLES_DROPPED_SEP}too narrow (testproj Issue-7; volk Issue-8)."
    [ "$(_size workflow)" = "$before" ]
}

@test "#1360 size: a candidate file is measured in the layer's place" {
    potholes_lib
    seed_workflow_layer '- one (testproj Issue-1).'
    seed_project_layer
    local cand="$BATS_TEST_TMPDIR/cand.md" sum; sum="$(sha1sum "$WF" "$PROJ_REG")"
    WF="$cand" seed_workflow_layer '- two (testproj Issue-2; volk Issue-3).' '- a seed line (testproj Issue-5).'
    run potholes_layer_sizes testproj workflow "$cand"
    [ "$status" -eq 0 ]
    [ "${lines[0]}" = "workflow"$'\t'"2"$'\t'"$(_bytes '- two (testproj Issue-2; volk Issue-3).')"$'\t'"$cand" ]
    [ "${lines[1]}" = "$(potholes_layer_sizes testproj | tail -1)" ]
    # without the pair the live layer is measured, and neither file was touched
    [ "$(_size workflow)" = "1 $(_bytes '- one (testproj Issue-1).')" ]
    [ "$(sha1sum "$WF" "$PROJ_REG")" = "$sum" ]
}
