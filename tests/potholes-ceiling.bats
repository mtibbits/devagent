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
