#!/usr/bin/env bats
# #612: register OPS — multi-token citation grammar, --retire / --amend / --drop,
# keyed op: staging blocks, validate-all-then-write --apply, Retired section,
# warn-cap. Staging + drain basics live in tests/promote-potholes.bats.
load 'helpers/common'
load 'helpers/potholes-fixture'
setup()    { potholes_fixture_setup; }
teardown() { devagent_test_teardown; }

# A committed project layer holding a line with every shell-special character
# an exact-line op must survive.
SPECIAL='- a line with (parens) [brackets] *stars* $dollar and \back (Issue-9).'
seed_special_layer() { seed_project_layer "$SPECIAL" '- plain (Issue-11).'; }

# --- floor -------------------------------------------------------------------

@test "ops: --retire / --amend / --drop are recognised modes (anti-vacuous floor, #572)" {
    run bash "$PP" "$TEST_PROJECT" "$ID" --retire
    [ "$status" -ne 127 ]
    [[ "$output" == *"--retire"* ]]                 # the usage text names the new mode
}

# --- grammar (lib) --------------------------------------------------------------

@test "grammar: potholes_cite_tokens splits a multi-token tail; rejects a bad tail" {
    potholes_lib
    run potholes_cite_tokens '- x (devagent Issue-541; lawFirm Issue-9).'
    [ "$status" -eq 0 ]
    [ "$output" = $'devagent Issue-541\nlawFirm Issue-9' ]
    run potholes_cite_tokens '- x (devagent Issue-541; lawFirm Issue-9)'      # no trailing dot
    [ "$status" -eq 1 ]
    run potholes_cite_tokens '- x (Issue-541;lawFirm Issue-9).'               # missing space after ;
    [ "$status" -eq 1 ]
}

@test "grammar: potholes_line_cite_ok — every token in the layer's form AND the own token present" {
    potholes_lib
    run potholes_line_cite_ok testproj Issue-1 workflow '- x (lawFirm Issue-9; testproj Issue-1).'
    [ "$status" -eq 0 ]                                                        # own token not first: fine
    run potholes_line_cite_ok testproj Issue-1 workflow '- x (Issue-9; testproj Issue-1).'
    [ "$status" -eq 1 ]; [[ "$output" == *"Issue-9"* ]]                        # bare token refused in the workflow layer
    run potholes_line_cite_ok testproj Issue-1 workflow '- x (lawFirm Issue-1; other Issue-2).'
    [ "$status" -eq 1 ]; [[ "$output" == *"testproj Issue-1"* ]]               # own token absent
    run potholes_line_cite_ok testproj Issue-1 project '- x (Issue-9; Issue-1).'
    [ "$status" -eq 0 ]
    run potholes_line_cite_ok testproj Issue-1 project '- x (testproj Issue-9; Issue-1).'
    [ "$status" -eq 1 ]                                                        # project-qualified token refused in the project layer
    run potholes_line_cite_ok testproj Issue-1 project '- x (Issue-10).'
    [ "$status" -eq 1 ]                                                        # Issue-1 is not a prefix match of Issue-10
}

@test "grammar: potholes_cite_re matches the own token anywhere in a multi-token list, never as a prefix" {
    potholes_lib
    re="$(potholes_cite_re testproj Issue-1 workflow)"
    printf '%s\n' '- x (lawFirm Issue-9; testproj Issue-1).' | grep -qE -- "$re"
    printf '%s\n' '- x (testproj Issue-1; lawFirm Issue-9).' | grep -qE -- "$re"
    run grep -qE -- "$re" <(printf '%s\n' '- x (testproj Issue-10; lawFirm Issue-9).'); [ "$status" -eq 1 ]
    run grep -qE -- "$re" <(printf '%s\n' '- x (Issue-1; lawFirm Issue-9).');           [ "$status" -eq 1 ]
    re="$(potholes_cite_re testproj Issue-1 project)"
    printf '%s\n' '- x (Issue-9; Issue-1).' | grep -qE -- "$re"
}

@test "grammar: the union dedupe stripper strips the WHOLE multi-token suffix (seed line + its merged workflow copy dedupe)" {
    use_workflow
    mkdir -p "$(dirname "$WF")"
    printf '%s\n' '# WF' '' '## Bash exit-status & control flow' \
        "- a seed line ($TEST_PROJECT Issue-7; lawFirm Issue-2)." > "$WF"
    run bash "$DEVAGENT_ROOT/scripts/template.sh" --project "$TEST_PROJECT" show potholes
    [ "$status" -eq 0 ]
    [ "$(printf '%s\n' "$output" | grep -c 'a seed line')" -eq 1 ]
}

@test "grammar: POTHOLES_SECTION_CAP is defined once in the lib; neither the script nor the skill retypes the number" {
    potholes_lib
    [ "$POTHOLES_SECTION_CAP" -eq 25 ]
    [ "$(grep -c '^POTHOLES_SECTION_CAP=' "$DEVAGENT_ROOT/scripts/lib/potholes.sh")" -eq 1 ]
    grep -q 'POTHOLES_SECTION_CAP' "$DEVAGENT_ROOT/scripts/promote-potholes.sh"          # the script reads the lib constant …
    run grep -nE -- '-(lt|le|gt|ge|eq|ne) +25([^0-9]|$)' "$DEVAGENT_ROOT/scripts/promote-potholes.sh"
    [ "$status" -eq 1 ]                    # … and never compares against a literal 25 (an issue number like #25 is fine)
    run grep -nE '(^|[^0-9#-])25([^0-9]|$)' "$DEVAGENT_ROOT/skills/core-lessons-learned/SKILL.md"
    [ "$status" -eq 1 ]                    # nor does the skill prose retype the cap (Task 9) — a bare 25 outside a #25 / Issue-25 / date reference
}

@test "show potholes: the READ union omits every layer's Retired section; the CHECK union still sees it" {
    seed_project_layer
    printf '%s\n' '' '## Retired (mechanised)' \
        '- [Docs / edit-neighborhood hygiene] a retired line — mechanised by foo (Issue-9; Issue-1).' >> "$PROJ_REG"
    devdoc_commit retired
    run bash "$DEVAGENT_ROOT/scripts/template.sh" --project "$TEST_PROJECT" show potholes
    [ "$status" -eq 0 ]
    [[ "$output" != *"a retired line"* ]]
    [[ "$output" != *"## Retired (mechanised)"* ]]
    [[ "$output" == *"- a project line (Issue-9)."* ]]                         # active lines still shown
    potholes_lib
    run potholes_union_headings "$TEST_PROJECT"
    [[ "$output" != *"Retired"* ]]
    potholes_cited_union "$TEST_PROJECT" Issue-1                               # the CHECK union reads the FILE
}

# --- --add on the shared grammar --------------------------------------------------

@test "--add: a merged multi-token line is legal; every token must take the layer's form; the own token must be present" {
    use_workflow
    run bash "$PP" "$TEST_PROJECT" "$ID" --add --layer workflow "Docs / edit-neighborhood hygiene" "- merged (lawFirm Issue-9; $TEST_PROJECT Issue-1)."
    [ "$status" -eq 0 ]
    run bash "$PP" "$TEST_PROJECT" "$ID" --add --layer workflow "Docs / edit-neighborhood hygiene" "- merged (Issue-9; $TEST_PROJECT Issue-1)."
    [ "$status" -eq 1 ]; [[ "$output" == *"Issue-9"* ]]
    run bash "$PP" "$TEST_PROJECT" "$ID" --add --layer workflow "Docs / edit-neighborhood hygiene" "- merged (lawFirm Issue-9; lawFirm Issue-1)."
    [ "$status" -eq 1 ]; [[ "$output" == *"$TEST_PROJECT Issue-1"* ]]
    run bash "$PP" "$TEST_PROJECT" "$ID" --add --layer project "Docs / edit-neighborhood hygiene" "- merged (Issue-9; Issue-1)."
    [ "$status" -eq 0 ]
    run bash "$PP" "$TEST_PROJECT" "$ID" --add --layer project "Docs / edit-neighborhood hygiene" "- merged ($TEST_PROJECT Issue-9; Issue-1)."
    [ "$status" -eq 1 ]
}

@test "--add: the body-strip strips the WHOLE multi-token suffix — a devagent-authored merged workflow line passes the project-name rail" {
    use_workflow
    run bash "$PP" "$TEST_PROJECT" "$ID" --add --layer workflow "Docs / edit-neighborhood hygiene" "- neutral body ($TEST_PROJECT Issue-3; $TEST_PROJECT Issue-1)."
    [ "$status" -eq 0 ]
    run bash "$PP" "$TEST_PROJECT" "$ID" --add --layer workflow "Docs / edit-neighborhood hygiene" "- the $TEST_PROJECT body (lawFirm Issue-3; $TEST_PROJECT Issue-1)."
    [ "$status" -eq 1 ]; [[ "$output" == *"names the project"* ]]
}

@test "--add: own token normalised to the config spelling inside a multi-token list" {
    use_workflow
    run bash "$PP" "$TEST_PROJECT" "$ID" --add --layer workflow "Docs / edit-neighborhood hygiene" "- merged (lawFirm Issue-9; TESTPROJ Issue-1)."
    [ "$status" -eq 0 ]
    grep -qxF -- "- merged (lawFirm Issue-9; $TEST_PROJECT Issue-1)." "$ID/potholes-promotion.md"
}

@test "--add refuses the Retired section as a target" {
    seed_project_layer
    seed_retired_line
    run bash "$PP" "$TEST_PROJECT" "$ID" --add --layer project "Retired (mechanised)" "- x (Issue-1)."
    [ "$status" -eq 1 ]; [[ "$output" == *"Retired"* ]]
    [ ! -e "$ID/potholes-promotion.md" ]
}

@test "--add writes an 'op: add' keyed block; --list-pending counts blocks" {
    bash "$PP" "$TEST_PROJECT" "$ID" --add --layer project "Docs / edit-neighborhood hygiene" "- one (Issue-1)."
    bash "$PP" "$TEST_PROJECT" "$ID" --add --layer project "Docs / edit-neighborhood hygiene" "- two (Issue-1)."
    [ "$(grep -c '^op: add$' "$ID/potholes-promotion.md")" -eq 2 ]
    run bash "$PP" "$TEST_PROJECT" --list-pending
    [[ "$output" == *"(2 ops)"* ]]
}

@test "--add WARNS (never refuses) at >= POTHOLES_SECTION_CAP bullets in the target section of the target LAYER FILE, naming section, count and cap; the union is not counted" {
    mkdir -p "$DEVDOC_DIR/templates"
    { printf '%s\n' '# P' '' '## Docs / edit-neighborhood hygiene'
      for i in $(seq 1 25); do printf -- '- filler %s (Issue-%s).\n' "$i" "$i"; done
      printf '%s\n' '' '## Bash exit-status & control flow' '- one (Issue-3).'; } > "$PROJ_REG"
    devdoc_commit full
    run bash "$PP" "$TEST_PROJECT" "$ID" --add --layer project "Docs / edit-neighborhood hygiene" "- x (Issue-1)."
    [ "$status" -eq 0 ]
    [[ "$output" == *"Docs / edit-neighborhood hygiene"*"25"*"25"* ]]
    grep -qxF -- '- x (Issue-1).' "$ID/potholes-promotion.md"
    run bash "$PP" "$TEST_PROJECT" "$ID" --add --layer project "Bash exit-status & control flow" "- y (Issue-1)."
    [ "$status" -eq 0 ]
    [[ "$output" != *"cap"* ]]                        # 1 bullet in the file's section; the seed's 1 is not added to it
    run bash "$PP" "$TEST_PROJECT" "$ID" --apply      # a full section never blocks the drain
    [ "$status" -eq 0 ]
}

# --- staging blocks / --drop ------------------------------------------------------

@test "--apply: a block without op: is an add (legacy); an unknown op: dies (rc 1) writing nothing" {
    printf '%s\n' '# Pothole promotion — Issue-1' 'status: pending' '' \
        '## Docs / edit-neighborhood hygiene' 'layer: project' '- legacy (Issue-1).' > "$ID/potholes-promotion.md"
    run bash "$PP" "$TEST_PROJECT" "$ID" --apply
    [ "$status" -eq 0 ]; grep -qxF -- '- legacy (Issue-1).' "$PROJ_REG"
    printf '%s\n' '# Pothole promotion — Issue-1' 'status: pending' '' \
        '## Docs / edit-neighborhood hygiene' 'layer: project' 'op: frobnicate' '- x (Issue-1).' > "$ID/potholes-promotion.md"
    before="$(cd "$DEVDOC_REPO" && git rev-parse HEAD)"
    run bash "$PP" "$TEST_PROJECT" "$ID" --apply
    [ "$status" -eq 1 ]; [[ "$output" == *"frobnicate"* ]]
    [ "$(cd "$DEVDOC_REPO" && git rev-parse HEAD)" = "$before" ]
    run grep -q 'x (Issue-1)' "$PROJ_REG"; [ "$status" -ne 0 ]
}

@test "--apply: a retire/amend block with a stray bare '- ' line dies (never read as a second add)" {
    seed_project_layer
    printf '%s\n' '# Pothole promotion — Issue-1' 'status: pending' '' \
        '## Docs / edit-neighborhood hygiene' 'layer: project' 'op: retire' 'old: - a project line (Issue-9).' 'mechanism: foo' '- stray (Issue-1).' > "$ID/potholes-promotion.md"
    run bash "$PP" "$TEST_PROJECT" "$ID" --apply
    [ "$status" -eq 1 ]; [[ "$output" == *"stray"* ]]
    run grep -q 'stray' "$PROJ_REG"; [ "$status" -ne 0 ]
}

@test "--apply: an add block with TWO bare bullets dies (one op per block) — nothing written" {
    printf '%s\n' '# Pothole promotion — Issue-1' 'status: pending' '' \
        '## Docs / edit-neighborhood hygiene' 'layer: project' '- a (Issue-1).' '- b (Issue-1).' > "$ID/potholes-promotion.md"
    run bash "$PP" "$TEST_PROJECT" "$ID" --apply
    [ "$status" -eq 1 ]; [[ "$output" == *"one op per block"* ]]
    [ ! -e "$PROJ_REG" ]
}

@test "--drop refuses on a non-pending file; dropping the last op flips status to dropped, which --apply ignores and --check reads as no promise" {
    seed_project_layer
    bash "$PP" "$TEST_PROJECT" "$ID" --add --layer project "Docs / edit-neighborhood hygiene" "- one (Issue-1)."
    run bash "$PP" "$TEST_PROJECT" "$ID" --apply; [ "$status" -eq 0 ]
    run bash "$PP" "$TEST_PROJECT" "$ID" --drop 1; [ "$status" -eq 1 ]; [[ "$output" == *"not pending"* ]]
    grep -q '^## Docs' "$ID/potholes-promotion.md"                              # record intact
    mkdir -p "$DEVDOC_DIR/Issue-2"; cp "$ID/checklist.md" "$DEVDOC_DIR/Issue-2/checklist.md"
    bash "$PP" "$TEST_PROJECT" "$DEVDOC_DIR/Issue-2" --add --layer project "Docs / edit-neighborhood hygiene" "- two (Issue-2)."
    run bash "$PP" "$TEST_PROJECT" "$DEVDOC_DIR/Issue-2" --drop 1; [ "$status" -eq 0 ]
    grep -qx 'status: dropped (all ops)' "$DEVDOC_DIR/Issue-2/potholes-promotion.md"
    before="$(cd "$DEVDOC_REPO" && git rev-parse HEAD)"
    run bash "$PP" "$TEST_PROJECT" "$DEVDOC_DIR/Issue-2" --apply; [ "$status" -eq 0 ]
    [ "$(cd "$DEVDOC_REPO" && git rev-parse HEAD)" = "$before" ]
    run bash "$PP" "$TEST_PROJECT" "$DEVDOC_DIR/Issue-2" --check; [ "$status" -eq 0 ]                      # no log claim, no promise: clean
    printf '%s\n' "$LL register: 1 staged; retired: 0, amended: 0" >> "$DEVDOC_DIR/Issue-2/checklist.md"
    run bash "$PP" "$TEST_PROJECT" "$DEVDOC_DIR/Issue-2" --check; [ "$status" -eq 1 ]                      # the stale log claim is honestly refused, with the fix named
    [[ "$output" == *"correct the log line"* ]]
}

@test "--drop <n> removes the nth block; out of range refuses; --list-pending count follows" {
    bash "$PP" "$TEST_PROJECT" "$ID" --add --layer project "Docs / edit-neighborhood hygiene" "- one (Issue-1)."
    bash "$PP" "$TEST_PROJECT" "$ID" --add --layer project "Docs / edit-neighborhood hygiene" "- two (Issue-1)."
    bash "$PP" "$TEST_PROJECT" "$ID" --add --layer project "Docs / edit-neighborhood hygiene" "- three (Issue-1)."
    run bash "$PP" "$TEST_PROJECT" "$ID" --drop 4;  [ "$status" -eq 1 ]
    run bash "$PP" "$TEST_PROJECT" "$ID" --drop 0;  [ "$status" -eq 2 ]
    run bash "$PP" "$TEST_PROJECT" "$ID" --drop 2;  [ "$status" -eq 0 ]
    run grep -c '^## ' "$ID/potholes-promotion.md"; [ "$output" = "2" ]
    run grep -q 'two (Issue-1)' "$ID/potholes-promotion.md"; [ "$status" -ne 0 ]
    grep -q '^- one (Issue-1)\.$' "$ID/potholes-promotion.md"; grep -q '^- three (Issue-1)\.$' "$ID/potholes-promotion.md"
    grep -q '^status: pending$' "$ID/potholes-promotion.md"
    run bash "$PP" "$TEST_PROJECT" --list-pending; [[ "$output" == *"(2 ops)"* ]]
}

# --- --retire / --amend staging -----------------------------------------------------

@test "--retire stages a keyed block; the result line carries [section], the mechanism, old tokens + own token" {
    seed_special_layer
    run bash "$PP" "$TEST_PROJECT" "$ID" --retire --layer project "$SPECIAL" "the --foo guard in bar.sh"
    [ "$status" -eq 0 ]
    grep -qxF -- 'op: retire' "$ID/potholes-promotion.md"
    grep -qxF -- "old: $SPECIAL" "$ID/potholes-promotion.md"
    grep -qxF -- 'mechanism: the --foo guard in bar.sh' "$ID/potholes-promotion.md"
    grep -qxF -- '## Docs / edit-neighborhood hygiene' "$ID/potholes-promotion.md"
    [ "$(grep -c '^- ' "$ID/potholes-promotion.md")" -eq 0 ]                   # no bare bullet in an op block
    [ ! -e "$PROJ_REG.lock" ]; run bash -c "cd '$DEVDOC_REPO' && git status --porcelain -- testproj/templates"; [ -z "$output" ]
}

@test "--retire refuses: --layer missing; heading target; multi-hit; mechanism with ')' or 'Issue-'; multi-line args" {
    seed_project_layer
    run bash "$PP" "$TEST_PROJECT" "$ID" --retire "- a project line (Issue-9)." m;                    [ "$status" -eq 1 ]; [[ "$output" == *"--layer"* ]]
    run bash "$PP" "$TEST_PROJECT" "$ID" --retire --layer project "## Project-only heading" m;         [ "$status" -eq 1 ]; [[ "$output" == *"bullet"* ]]
    printf '%s\n' '- a project line (Issue-9).' >> "$PROJ_REG"; devdoc_commit dup
    run bash "$PP" "$TEST_PROJECT" "$ID" --retire --layer project "- a project line (Issue-9)." m;      [ "$status" -eq 1 ]; [[ "$output" == *"2 times"* ]]
    run bash "$PP" "$TEST_PROJECT" "$ID" --retire --layer project "- p (Issue-10)." "a (paren) mech";   [ "$status" -eq 1 ]; [[ "$output" == *")"* ]]
    run bash "$PP" "$TEST_PROJECT" "$ID" --retire --layer project "- p (Issue-10)." "see Issue-4";      [ "$status" -eq 1 ]; [[ "$output" == *"Issue-"* ]]
    run bash "$PP" "$TEST_PROJECT" "$ID" --retire --layer project "- p (Issue-10)." "$(printf 'a\nb')"; [ "$status" -eq 1 ]
    [ ! -e "$ID/potholes-promotion.md" ]
}

@test "staging onto a DRAINED file: dropped (all ops) re-opens as pending and drains; applied refuses every mode (rc 1, 'record, not a queue'), nothing appended" {
    seed_project_layer
    bash "$PP" "$TEST_PROJECT" "$ID" --add --layer project "Project-only heading" "- one (Issue-1)."
    bash "$PP" "$TEST_PROJECT" "$ID" --drop 1
    grep -q '^status: dropped (all ops)' "$ID/potholes-promotion.md"
    run bash "$PP" "$TEST_PROJECT" "$ID" --add --layer project "Project-only heading" "- two (Issue-1)."
    [ "$status" -eq 0 ]; [[ "$output" == *"re-opened"* ]]
    grep -q '^status: pending' "$ID/potholes-promotion.md"
    run bash "$PP" "$TEST_PROJECT" "$ID" --apply; [ "$status" -eq 0 ]
    grep -qxF -- '- two (Issue-1).' "$PROJ_REG"
    grep -q '^status: applied' "$ID/potholes-promotion.md"
    before="$(cat "$ID/potholes-promotion.md")"
    run bash "$PP" "$TEST_PROJECT" "$ID" --add --layer project "Project-only heading" "- three (Issue-1)."
    [ "$status" -eq 1 ]; [[ "$output" == *"record, not a queue"* ]]
    run bash "$PP" "$TEST_PROJECT" "$ID" --retire --layer project "- p (Issue-10)." m
    [ "$status" -eq 1 ]; [[ "$output" == *"record, not a queue"* ]]
    run bash "$PP" "$TEST_PROJECT" "$ID" --amend --layer project "- p (Issue-10)." "- p2 (Issue-10; Issue-1)."
    [ "$status" -eq 1 ]; [[ "$output" == *"record, not a queue"* ]]
    [ "$(cat "$ID/potholes-promotion.md")" = "$before" ]
}

@test "staging refusals: a no-op amend (new == old), a multi-line --add <section>, a retire of a citation-less line — nothing staged" {
    seed_project_layer '- no citation here'
    run bash "$PP" "$TEST_PROJECT" "$ID" --amend --layer project "- p (Issue-10)." "- p (Issue-10)."
    [ "$status" -eq 1 ]; [[ "$output" == *"identical"* ]]
    run bash "$PP" "$TEST_PROJECT" "$ID" --add --layer project "$(printf 'Project-only heading\nBOGUS')" "- x (Issue-1)."
    [ "$status" -eq 1 ]; [[ "$output" == *"SINGLE line"* ]]
    run bash "$PP" "$TEST_PROJECT" "$ID" --retire --layer project "- no citation here" m
    [ "$status" -eq 1 ]; [[ "$output" == *"no well-formed citation"* ]]
    [ ! -e "$ID/potholes-promotion.md" ]
}

@test "staging idempotency is keyed on the WHOLE op: a byte-identical re-run is a no-op (rc 0); a DIFFERENT op on the same line refuses (rc 1) naming the staged block; --add of one line under two sections refuses" {
    seed_project_layer
    bash "$PP" "$TEST_PROJECT" "$ID" --retire --layer project "- p (Issue-10)." m
    run bash "$PP" "$TEST_PROJECT" "$ID" --retire --layer project "- p (Issue-10)." m
    [ "$status" -eq 0 ]; [[ "$output" == *"idempotent"* ]]
    run bash "$PP" "$TEST_PROJECT" "$ID" --amend --layer project "- p (Issue-10)." "- p merged (Issue-10; Issue-1)."
    [ "$status" -eq 1 ]; [[ "$output" == *"DIFFERENT op"* ]] && [[ "$output" == *"mechanism: m"* ]] && [[ "$output" == *"--drop 1"* ]]
    run bash "$PP" "$TEST_PROJECT" "$ID" --retire --layer project "- p (Issue-10)." "other mechanism"
    [ "$status" -eq 1 ]; [[ "$output" == *"DIFFERENT op"* ]]
    [ "$(grep -c '^## ' "$ID/potholes-promotion.md")" -eq 1 ]
    # execute the printed remedy: --drop the retire (the last op — the file re-opens on the next stage), then the amend lands
    n="$(printf '%s\n' "$output" | grep -oE -- '--drop [0-9]+' | head -1 | grep -oE '[0-9]+')"; [ "$n" = 1 ]
    bash "$PP" "$TEST_PROJECT" "$ID" --drop "$n"
    run bash "$PP" "$TEST_PROJECT" "$ID" --amend --layer project "- p (Issue-10)." "- p merged (Issue-10; Issue-1)."; [ "$status" -eq 0 ]
    bash "$PP" "$TEST_PROJECT" "$ID" --amend --layer project "- a project line (Issue-9)." "- a project line, merged (Issue-9; Issue-1)."
    run bash "$PP" "$TEST_PROJECT" "$ID" --amend --layer project "- a project line (Issue-9)." "- a project line, other (Issue-9; Issue-1)."
    [ "$status" -eq 1 ]; [[ "$output" == *"DIFFERENT op"* ]] && [[ "$output" == *"--drop 2"* ]]
    run bash "$PP" "$TEST_PROJECT" "$ID" --retire --layer project "- a project line (Issue-9)." m
    [ "$status" -eq 1 ]; [[ "$output" == *"DIFFERENT op"* ]]
    bash "$PP" "$TEST_PROJECT" "$ID" --add --layer project "Project-only heading" "- new (Issue-1)."
    run bash "$PP" "$TEST_PROJECT" "$ID" --add --layer project "Project-only heading" "- new (Issue-1)."
    [ "$status" -eq 0 ]; [[ "$output" == *"idempotent"* ]]
    run bash "$PP" "$TEST_PROJECT" "$ID" --add --layer project "Docs / edit-neighborhood hygiene" "- new (Issue-1)."
    [ "$status" -eq 1 ]; [[ "$output" == *"DIFFERENT op"* ]] && [[ "$output" == *"--drop 3"* ]]
    [ "$(grep -c '^## ' "$ID/potholes-promotion.md")" -eq 3 ]
    run bash "$PP" "$TEST_PROJECT" "$ID" --apply; [ "$status" -eq 0 ]
    grep -qxF -- '- p merged (Issue-10; Issue-1).' "$PROJ_REG"
    grep -qxF -- '- a project line, merged (Issue-9; Issue-1).' "$PROJ_REG"
    grep -qxF -- '- new (Issue-1).' "$PROJ_REG"
    run grep -q 'mechanised by m' "$PROJ_REG"; [ "$status" -ne 0 ]              # the dropped retire never landed
}

@test "--retire refuses a seed-only line with the seed-curation message; a line absent everywhere says not found" {
    seed_project_layer
    run bash "$PP" "$TEST_PROJECT" "$ID" --retire --layer project "- a seed line (Issue-7)." m
    [ "$status" -eq 1 ]; [[ "$output" == *"seed line"*"seed-curation"* ]]
    [[ "$output" == *"no devdoc layer carries this lesson"*"[actionable] lesson"* ]]   # no twin: the follow-up remedy
    [[ "$output" != *"target THAT line"* ]]
    run bash "$PP" "$TEST_PROJECT" "$ID" --retire --layer project "- nowhere (Issue-7)." m
    [ "$status" -eq 1 ]; [[ "$output" == *"not found"* ]]
}

@test "--retire / --amend on a seed line whose body-twin lives in a devdoc layer names the twin as the target (#613 review I2)" {
    # Every curated seed line has a body-identical workflow twin differing only by
    # citation form; the union read dedupes the twin away, so an op copied from the
    # union hits the seed refusal — which must point at the editable line, not at
    # filing a follow-up.
    use_workflow; seed_workflow_layer "- a seed line ($TEST_PROJECT Issue-7)."; devdoc_commit wf
    seed_project_layer
    run bash "$PP" "$TEST_PROJECT" "$ID" --retire --layer project "- a seed line (Issue-7)." m
    [ "$status" -eq 1 ]; [[ "$output" == *"seed line"*"seed-curation"* ]]
    [[ "$output" == *"lives in the workflow layer $WF as: - a seed line ($TEST_PROJECT Issue-7)."*"target THAT line"* ]]
    [[ "$output" != *"[actionable] lesson"* ]]
    run bash "$PP" "$TEST_PROJECT" "$ID" --amend --layer workflow "- a seed line (Issue-7)." "- a seed line, amended ($TEST_PROJECT Issue-7; $TEST_PROJECT Issue-1)."
    [ "$status" -eq 1 ]; [[ "$output" == *"target THAT line"* ]]
    [ ! -e "$ID/potholes-promotion.md" ]                                       # refused: nothing staged
    # a project-layer twin is found too (workflow first, then project)
    rm -f "$WF"; devdoc_commit nowf
    printf '%s\n' '- a seed line (Issue-7).' >> "$PROJ_REG"; devdoc_commit twin   # bare form: the project layer's own spelling
    run bash "$PP" "$TEST_PROJECT" "$ID" --retire --layer workflow "- a seed line (Issue-7)." m
    [ "$status" -eq 1 ]; [[ "$output" == *"lives in the project layer $PROJ_REG as: - a seed line (Issue-7)."* ]]
    # a twin that sits ONLY under Retired is not a target: the no-twin remedy applies
    printf '%s\n' '- a seed line (Issue-7).' > "$PROJ_REG.new"
    grep -vxF -- '- a seed line (Issue-7).' "$PROJ_REG" > "$PROJ_REG.tmp"; mv "$PROJ_REG.tmp" "$PROJ_REG"; rm -f "$PROJ_REG.new"
    printf '%s\n' '' '## Retired (mechanised)' '- [x] a seed line — mechanised by y (Issue-7).' >> "$PROJ_REG"; devdoc_commit retired
    run bash "$PP" "$TEST_PROJECT" "$ID" --retire --layer project "- a seed line (Issue-7)." m
    [ "$status" -eq 1 ]; [[ "$output" == *"no devdoc layer carries this lesson"* ]]
}

@test "--retire / --amend refuse a bullet that sits ABOVE the first heading (no section — never an empty '## ' block)" {
    mkdir -p "$DEVDOC_DIR/templates"
    printf '%s\n' '# Pothole register (project)' '- orphan (Issue-9).' '' '## Project-only heading' '- p (Issue-10).' > "$PROJ_REG"; devdoc_commit orphan
    run bash "$PP" "$TEST_PROJECT" "$ID" --retire --layer project "- orphan (Issue-9)." m
    [ "$status" -eq 1 ]; [[ "$output" == *"not found"* ]]
    run bash "$PP" "$TEST_PROJECT" "$ID" --amend --layer project "- orphan (Issue-9)." "- orphan2 (Issue-9; Issue-1)."
    [ "$status" -eq 1 ]
    [ ! -e "$ID/potholes-promotion.md" ]
}

@test "--retire refuses a target that lives only in the Retired section (cannot retire twice)" {
    seed_project_layer
    seed_retired_line
    run bash "$PP" "$TEST_PROJECT" "$ID" --retire --layer project "$RETIRED_LINE" m
    [ "$status" -eq 1 ]; [[ "$output" == *"not found"* ]]
}

@test "--amend stages a keyed block; the new line must keep every old token and add the own token; per-layer form enforced" {
    seed_project_layer
    run bash "$PP" "$TEST_PROJECT" "$ID" --amend --layer project "- a project line (Issue-9)." "- a project line, sharper (Issue-9; Issue-1)."
    [ "$status" -eq 0 ]
    grep -qxF -- 'op: amend' "$ID/potholes-promotion.md"
    grep -qxF -- 'old: - a project line (Issue-9).' "$ID/potholes-promotion.md"
    grep -qxF -- 'new: - a project line, sharper (Issue-9; Issue-1).' "$ID/potholes-promotion.md"
    run bash "$PP" "$TEST_PROJECT" "$ID" --amend --layer project "- p (Issue-10)." "- p, sharper (Issue-1)."
    [ "$status" -eq 1 ]; [[ "$output" == *"Issue-10"* ]]                        # dropped the old token
    run bash "$PP" "$TEST_PROJECT" "$ID" --amend --layer project "- p (Issue-10)." "- p, sharper (Issue-10)."
    [ "$status" -eq 1 ]                                                          # own token missing
    run bash "$PP" "$TEST_PROJECT" "$ID" --amend --layer project "- p (Issue-10)." "- p, sharper ($TEST_PROJECT Issue-10; Issue-1)."
    [ "$status" -eq 1 ]                                                          # qualified token in the project layer
}

@test "--amend cannot rewrite a Retired line back into an active shape" {
    seed_project_layer
    seed_retired_line
    run bash "$PP" "$TEST_PROJECT" "$ID" --amend --layer project "$RETIRED_LINE" '- r again (Issue-9; Issue-2; Issue-1).'
    [ "$status" -eq 1 ]; [[ "$output" == *"not found"* ]]
}

@test "--amend workflow layer: the replacement passes the project-name rail on a multi-token tail" {
    use_workflow
    seed_workflow_layer "- w (lawFirm Issue-2)."; devdoc_commit wf
    run bash "$PP" "$TEST_PROJECT" "$ID" --amend --layer workflow "- w (lawFirm Issue-2)." "- w, merged (lawFirm Issue-2; $TEST_PROJECT Issue-1)."
    [ "$status" -eq 0 ]
}

# --- --apply: ops --------------------------------------------------------------------

@test "--apply retire: exact whole-line move (special characters intact) into '## Retired (mechanised)' at the END of the layer file; one path-scoped commit; --check + postcondition pass on a retire-only issue" {
    seed_special_layer
    bash "$PP" "$TEST_PROJECT" "$ID" --retire --layer project "$SPECIAL" "the --foo guard"
    printf '%s\n' "$LL register: 1 staged; retired: 1, amended: 0" >> "$ID/checklist.md"
    run bash "$PP" "$TEST_PROJECT" "$ID" --apply
    [ "$status" -eq 0 ]
    run grep -cxF -- "$SPECIAL" "$PROJ_REG"; [ "$output" = "0" ]
    expected='- [Docs / edit-neighborhood hygiene] a line with (parens) [brackets] *stars* $dollar and \back — mechanised by the --foo guard (Issue-9; Issue-1).'
    grep -qxF -- "$expected" "$PROJ_REG"
    [ "$(grep -n '^## Retired (mechanised)$' "$PROJ_REG" | cut -d: -f1)" -gt "$(grep -n '^## Project-only heading$' "$PROJ_REG" | cut -d: -f1)" ]
    run awk 'prev ~ /^- / && /^## / {c++} {prev=$0} END{print c+0}' "$PROJ_REG"; [ "$output" = "0" ]
    grep -qxF -- '- plain (Issue-11).' "$PROJ_REG"                              # neighbours untouched
    sha="$(cd "$DEVDOC_REPO" && git rev-parse --short HEAD)"
    grep -qx "status: applied $sha" "$ID/potholes-promotion.md"
    run bash "$PP" "$TEST_PROJECT" "$ID" --check; [ "$status" -eq 0 ]           # Retired-only citation satisfies --check
    run bash "$DEVAGENT_ROOT/scripts/template.sh" --project "$TEST_PROJECT" show potholes
    [[ "$output" != *"mechanised by the --foo guard"* ]]                        # and is absent from the READ union
}

@test "--apply retire: absent Retired heading is created; present one is appended to" {
    seed_project_layer
    bash "$PP" "$TEST_PROJECT" "$ID" --retire --layer project "- a project line (Issue-9)." m1
    bash "$PP" "$TEST_PROJECT" "$ID" --retire --layer project "- p (Issue-10)." m2
    run bash "$PP" "$TEST_PROJECT" "$ID" --apply; [ "$status" -eq 0 ]
    [ "$(grep -c '^## Retired (mechanised)$' "$PROJ_REG")" -eq 1 ]
    [ "$(sed -n '/^## Retired (mechanised)$/,$p' "$PROJ_REG" | grep -c '^- ')" -eq 2 ]
}

@test "--apply amend: exact in-place replacement; the old text is gone, position kept" {
    seed_special_layer
    bash "$PP" "$TEST_PROJECT" "$ID" --amend --layer project "$SPECIAL" "- merged: (parens) [brackets] (Issue-9; Issue-1)."
    run bash "$PP" "$TEST_PROJECT" "$ID" --apply; [ "$status" -eq 0 ]
    run grep -cxF -- "$SPECIAL" "$PROJ_REG"; [ "$output" = "0" ]
    grep -qxF -- '- merged: (parens) [brackets] (Issue-9; Issue-1).' "$PROJ_REG"
    [ "$(grep -n 'merged: (parens)' "$PROJ_REG" | cut -d: -f1)" -lt "$(grep -n '^- plain (Issue-11)' "$PROJ_REG" | cut -d: -f1)" ]
}

@test "--apply: ops validate SEQUENTIALLY — an add of L staged beside an amend →L is REFUSED (old+new both present), rc 3, nothing written, op + line quoted" {
    seed_project_layer
    bash "$PP" "$TEST_PROJECT" "$ID" --add   --layer project "Docs / edit-neighborhood hygiene" "- L (Issue-9; Issue-1)."
    bash "$PP" "$TEST_PROJECT" "$ID" --amend --layer project "- a project line (Issue-9)." "- L (Issue-9; Issue-1)."
    before="$(cd "$DEVDOC_REPO" && git rev-parse HEAD)"
    run bash "$PP" "$TEST_PROJECT" "$ID" --apply
    [ "$status" -eq 3 ]
    [[ "$output" == *"op 2"* ]] && [[ "$output" == *"- L (Issue-9; Issue-1)."* ]] && [[ "$output" == *"both present"* ]]
    run grep -q 'L (Issue-9; Issue-1)' "$PROJ_REG"; [ "$status" -ne 0 ]        # op 1 was NOT written either
    [ "$(cd "$DEVDOC_REPO" && git rev-parse HEAD)" = "$before" ]
    grep -q '^status: pending' "$ID/potholes-promotion.md"
    [ ! -e "$PROJ_REG.lock" ]
}

@test "--apply: zero-hit with the exact result present is ALREADY APPLIED (retire + amend + add); a token-only match is not" {
    seed_project_layer
    bash "$PP" "$TEST_PROJECT" "$ID" --retire --layer project "- a project line (Issue-9)." m
    bash "$PP" "$TEST_PROJECT" "$ID" --amend  --layer project "- p (Issue-10)." "- p2 (Issue-10; Issue-1)."
    bash "$PP" "$TEST_PROJECT" "$ID" --add    --layer project "Project-only heading" "- added (Issue-1)."
    run bash "$PP" "$TEST_PROJECT" "$ID" --apply; [ "$status" -eq 0 ]
    sha="$(cd "$DEVDOC_REPO" && git rev-parse --short HEAD)"
    sed -i 's/^status: applied .*/status: pending/' "$ID/potholes-promotion.md"   # simulate a run that crashed after the commit
    run bash "$PP" "$TEST_PROJECT" "$ID" --apply; [ "$status" -eq 0 ]
    [ "$(cd "$DEVDOC_REPO" && git rev-parse --short HEAD)" = "$sha" ]             # converged: nothing re-committed
    [ "$(grep -c 'mechanised by m' "$PROJ_REG")" -eq 1 ]; [ "$(grep -c -- '- p2 ' "$PROJ_REG")" -eq 1 ]; [ "$(grep -c -- '- added ' "$PROJ_REG")" -eq 1 ]
    # a SIBLING retire whose own result is absent is not "already applied" just because a Retired line carries this issue's token
    sed -i 's/^status: applied .*/status: pending/' "$ID/potholes-promotion.md"
    bash "$PP" "$TEST_PROJECT" "$ID" --drop 1; bash "$PP" "$TEST_PROJECT" "$ID" --drop 1; bash "$PP" "$TEST_PROJECT" "$ID" --drop 1
    printf '%s\n' '## Project-only heading' 'layer: project' 'op: retire' 'old: - vanished (Issue-12).' 'mechanism: z' >> "$ID/potholes-promotion.md"
    sed -i 's/^status: dropped.*/status: pending/' "$ID/potholes-promotion.md"
    run bash "$PP" "$TEST_PROJECT" "$ID" --apply
    [ "$status" -eq 3 ]; [[ "$output" == *"STALE"* ]] && [[ "$output" == *"by-hand"* ]] && [[ "$output" == *"--drop"* ]]
}

@test "--apply: stale amend (old and new both absent) DEFERs naming the two closes; multi-hit DEFERs; a heading or Retired-region target DEFERs" {
    seed_project_layer
    seed_retired_line
    printf '%s\n' '# Pothole promotion — Issue-1' 'status: pending' '' \
        '## Docs / edit-neighborhood hygiene' 'layer: project' 'op: amend' 'old: - gone (Issue-3).' 'new: - gone2 (Issue-3; Issue-1).' > "$ID/potholes-promotion.md"
    run bash "$PP" "$TEST_PROJECT" "$ID" --apply; [ "$status" -eq 3 ]; [[ "$output" == *"STALE"*"--drop"*"by-hand"* ]]
    printf '%s\n' '# Pothole promotion — Issue-1' 'status: pending' '' \
        '## Docs / edit-neighborhood hygiene' 'layer: project' 'op: retire' 'old: ## Project-only heading' 'mechanism: m' > "$ID/potholes-promotion.md"
    run bash "$PP" "$TEST_PROJECT" "$ID" --apply; [ "$status" -eq 3 ]; [[ "$output" == *"bullet"* ]]
    printf '%s\n' '# Pothole promotion — Issue-1' 'status: pending' '' \
        '## Docs / edit-neighborhood hygiene' 'layer: project' 'op: amend' 'old: - [x] r — mechanised by y (Issue-9; Issue-2).' 'new: - r (Issue-9; Issue-2; Issue-1).' > "$ID/potholes-promotion.md"
    run bash "$PP" "$TEST_PROJECT" "$ID" --apply; [ "$status" -eq 3 ]; [[ "$output" == *"STALE"* ]]   # a Retired-only line is invisible to the active region
    sed -i 's/^- p (Issue-10)\.$/&\n- p (Issue-10)./' "$PROJ_REG"; devdoc_commit dup    # duplicate IN the active region (an append would land under Retired)
    printf '%s\n' '# Pothole promotion — Issue-1' 'status: pending' '' \
        '## Project-only heading' 'layer: project' 'op: retire' 'old: - p (Issue-10).' 'mechanism: m' > "$ID/potholes-promotion.md"
    run bash "$PP" "$TEST_PROJECT" "$ID" --apply; [ "$status" -eq 3 ]; [[ "$output" == *"2 times"* ]]
    run bash -c "cd '$DEVDOC_REPO' && git status --porcelain -- testproj/templates"; [ -z "$output" ]
}

@test "--apply STALE: executing the message's own remedy end-to-end recovers — --drop N (N == the quoted op) then cleanup's --check/--apply pass; the by-hand close without a landed token is refused honestly" {
    seed_project_layer
    bash "$PP" "$TEST_PROJECT" "$ID" --add    --layer project "Project-only heading" "- keep (Issue-1)."
    printf '%s\n' '## Docs / edit-neighborhood hygiene' 'layer: project' 'op: retire' 'old: - vanished (Issue-12).' 'mechanism: z' >> "$ID/potholes-promotion.md"
    printf '%s\n' "$LL register: 2 staged; retired: 1, amended: 0" >> "$ID/checklist.md"
    run bash "$PP" "$TEST_PROJECT" "$ID" --apply
    [ "$status" -eq 3 ]; [[ "$output" == *"op 2"*"--drop 2"* ]]
    n="$(printf '%s\n' "$output" | grep -oE -- "--drop [0-9]+" | head -1 | cut -d' ' -f2)"
    run bash "$PP" "$TEST_PROJECT" "$ID" --drop "$n"; [ "$status" -eq 0 ]            # the remedy AS PRINTED
    run grep -q 'vanished' "$ID/potholes-promotion.md"; [ "$status" -ne 0 ]
    grep -q '^- keep (Issue-1)\.$' "$ID/potholes-promotion.md"                     # the sibling op survived
    run bash "$PP" "$TEST_PROJECT" "$ID" --check; [ "$status" -eq 0 ]              # still pending: an IOU
    run bash "$PP" "$TEST_PROJECT" "$ID" --apply; [ "$status" -eq 0 ]
    grep -qxF -- '- keep (Issue-1).' "$PROJ_REG"
    run bash "$PP" "$TEST_PROJECT" "$ID" --check; [ "$status" -eq 0 ]              # applied, cited: cleanup would proceed
    # the OTHER close, taken wrongly: by-hand with nothing landed → --check refuses (a lie is not a close)
    mkdir -p "$DEVDOC_DIR/Issue-3"; cp "$ID/checklist.md" "$DEVDOC_DIR/Issue-3/checklist.md"
    printf '%s\n' '# Pothole promotion — Issue-3' 'status: applied by-hand deadbee' '' \
        '## Docs / edit-neighborhood hygiene' 'layer: project' 'op: retire' 'old: - vanished (Issue-12).' 'mechanism: z' > "$DEVDOC_DIR/Issue-3/potholes-promotion.md"
    run bash "$PP" "$TEST_PROJECT" "$DEVDOC_DIR/Issue-3" --check; [ "$status" -eq 1 ]
}

@test "--apply re-runs the per-line rails at drain time — a domain noun configured AFTER staging DEFERs (rc 3) with the line quoted, nothing written" {
    use_workflow
    bash "$PP" "$TEST_PROJECT" "$ID" --add --layer workflow "Docs / edit-neighborhood hygiene" "- the docket rule ($TEST_PROJECT Issue-1)."
    printf '%s\n' "[project.$TEST_PROJECT.paths]" 'potholes_domain_nouns = ["docket"]' >> "$HOME/.claude/devagent/config.toml"
    run bash "$PP" "$TEST_PROJECT" "$ID" --apply
    [ "$status" -eq 3 ]; [[ "$output" == *"docket"* ]] && [[ "$output" == *"op 1"* ]]
    [ ! -e "$WF" ]; grep -q '^status: pending' "$ID/potholes-promotion.md"
}

@test "--apply: a rail failure on a hand-edited op DEFERs (rc 3), never dies" {
    seed_project_layer
    printf '%s\n' '# Pothole promotion — Issue-1' 'status: pending' '' \
        '## Docs / edit-neighborhood hygiene' 'layer: project' 'op: amend' 'old: - a project line (Issue-9).' 'new: - no own token (Issue-9).' > "$ID/potholes-promotion.md"
    run bash "$PP" "$TEST_PROJECT" "$ID" --apply
    [ "$status" -eq 3 ]; [[ "$output" == *"Issue-1"* ]]
    grep -qxF -- '- a project line (Issue-9).' "$PROJ_REG"
}

@test "--apply: two-file staging where the SECOND file's commit fails — first commit stands, second restored, rc 1, pending; the re-run converges to applied" {
    use_workflow; seed_project_layer
    seed_workflow_layer "- w (lawFirm Issue-2)."; devdoc_commit wf
    bash "$PP" "$TEST_PROJECT" "$ID" --amend  --layer workflow "- w (lawFirm Issue-2)." "- w2 (lawFirm Issue-2; $TEST_PROJECT Issue-1)."
    bash "$PP" "$TEST_PROJECT" "$ID" --retire --layer project  "- a project line (Issue-9)." m
    cat > "$DEVDOC_REPO/.git/hooks/pre-commit" <<'HOOK'
#!/bin/sh
git diff --cached --name-only | grep -q 'testproj/templates/potholes.md' && exit 1
exit 0
HOOK
    chmod +x "$DEVDOC_REPO/.git/hooks/pre-commit"
    run bash "$PP" "$TEST_PROJECT" "$ID" --apply
    [ "$status" -eq 1 ]; [[ "$output" == *"restored"* ]] && [[ "$output" == *"already landed"* ]]
    grep -qxF -- "- w2 (lawFirm Issue-2; $TEST_PROJECT Issue-1)." "$WF"          # workflow commit stands
    grep -qxF -- '- a project line (Issue-9).' "$PROJ_REG"                        # project file restored
    run bash -c "cd '$DEVDOC_REPO' && git status --porcelain -- testproj/templates"; [ -z "$output" ]
    grep -q '^status: pending' "$ID/potholes-promotion.md"
    [ ! -e "$WF.lock" ] && [ ! -e "$PROJ_REG.lock" ]
    rm "$DEVDOC_REPO/.git/hooks/pre-commit"
    run bash "$PP" "$TEST_PROJECT" "$ID" --apply; [ "$status" -eq 0 ]            # workflow op: already applied; project op: applies
    grep -q 'mechanised by m' "$PROJ_REG"
    sha="$(cd "$DEVDOC_REPO" && git rev-parse --short HEAD)"; grep -qx "status: applied $sha" "$ID/potholes-promotion.md"
    [ "$(cd "$DEVDOC_REPO" && git log --format=%s | grep -c 'promote pothole-register')" -eq 2 ]
}

@test "--apply: an op-only run takes the parent's lock before its first snapshot — a held lock DEFERs (simulated concurrent closeout), nothing written" {
    seed_project_layer
    bash "$PP" "$TEST_PROJECT" "$ID" --retire --layer project "- a project line (Issue-9)." m
    mkdir -p "$PROJ_REG.lock"
    run bash "$PP" "$TEST_PROJECT" "$ID" --apply
    [ "$status" -eq 3 ]; [[ "$output" == *"$PROJ_REG.lock"* ]]
    grep -qxF -- '- a project line (Issue-9).' "$PROJ_REG"
    rmdir "$PROJ_REG.lock"
    run bash "$PP" "$TEST_PROJECT" "$ID" --apply; [ "$status" -eq 0 ]
}

@test "--apply: the format postcondition runs on the temp copy — an add into an EMPTY section whose heading is immediately followed by the next heading produces 'bullet before heading', rc 3, nothing written" {
    # Reachable only through add (retire deletes; amend replaces in place). The #570 awk prints the new
    # bullet when it meets the NEXT heading, so a layer file hand-edited to '## A' directly above '## B'
    # (no blank line) yields '- L' immediately before '## B'.
    mkdir -p "$DEVDOC_DIR/templates"
    printf '%s\n' '# Pothole register (project)' '' '## Docs / edit-neighborhood hygiene' '## Project-only heading' '- p (Issue-10).' > "$PROJ_REG"; devdoc_commit tight
    bash "$PP" "$TEST_PROJECT" "$ID" --add --layer project "Docs / edit-neighborhood hygiene" "- x (Issue-1)."
    before="$(cd "$DEVDOC_REPO" && git rev-parse HEAD)"
    run bash "$PP" "$TEST_PROJECT" "$ID" --apply
    [ "$status" -eq 3 ]; [[ "$output" == *"bullet immediately before"* ]]
    run grep -q 'x (Issue-1)' "$PROJ_REG"; [ "$status" -ne 0 ]
    [ "$(cd "$DEVDOC_REPO" && git rev-parse HEAD)" = "$before" ]
    grep -q '^status: pending' "$ID/potholes-promotion.md"
}

# --- --check on the grammar -----------------------------------------------------------

@test "--check: a merged workflow line backs BOTH projects' claims; a bare token in the workflow layer backs neither" {
    use_workflow
    # the second project: a COPY of the fixture's project block set with the names substituted (bounded — no more keys than testproj has)
    sed -n "/^\[project.$TEST_PROJECT\]/,/^\[project.$TEST_PROJECT.issue_workflow\]/p" "$HOME/.claude/devagent/config.toml" \
        | sed "s/project\.$TEST_PROJECT/project.lawFirm/; s#$DEVDOC_DIR#$DEVAGENT_TMP/devdoc/lawFirm#" >> "$HOME/.claude/devagent/config.toml"
    printf '%s\n' 'on_draft_start = "In Progress"' >> "$HOME/.claude/devagent/config.toml"
    mkdir -p "$DEVAGENT_TMP/devdoc/lawFirm/Issue-9"; cp "$ID/checklist.md" "$DEVAGENT_TMP/devdoc/lawFirm/Issue-9/checklist.md"
    seed_workflow_layer "- merged ($TEST_PROJECT Issue-1; lawFirm Issue-9)."
    printf '%s\n' "$LL register: 1 staged; retired: 0, amended: 1" >> "$ID/checklist.md"
    printf '%s\n' "$LL register: 1 staged; retired: 0, amended: 1" >> "$DEVAGENT_TMP/devdoc/lawFirm/Issue-9/checklist.md"
    run bash "$PP" "$TEST_PROJECT" "$ID" --check;                                   [ "$status" -eq 0 ]
    run bash "$PP" lawFirm "$DEVAGENT_TMP/devdoc/lawFirm/Issue-9" --check;           [ "$status" -eq 0 ]
    # controls: each claim reddens on its OWN token, independently
    seed_workflow_layer "- merged ($TEST_PROJECT Issue-10; lawFirm Issue-9)."
    run bash "$PP" "$TEST_PROJECT" "$ID" --check;                                   [ "$status" -eq 1 ]
    run bash "$PP" lawFirm "$DEVAGENT_TMP/devdoc/lawFirm/Issue-9" --check;           [ "$status" -eq 0 ]
    seed_workflow_layer "- merged ($TEST_PROJECT Issue-1; lawFirm Issue-90)."
    run bash "$PP" lawFirm "$DEVAGENT_TMP/devdoc/lawFirm/Issue-9" --check;           [ "$status" -eq 1 ]
    seed_workflow_layer "- bare (Issue-1; lawFirm Issue-9)."
    run bash "$PP" "$TEST_PROJECT" "$ID" --check;                                   [ "$status" -eq 1 ]
}

@test "--check: the machine field with retired/amended counters is a claim; an op-only pending staging file honours it" {
    seed_project_layer
    printf '%s\n' "$LL register: 1 staged; retired: 1, amended: 0; note: x" >> "$ID/checklist.md"
    run bash "$PP" "$TEST_PROJECT" "$ID" --check; [ "$status" -eq 1 ]
    bash "$PP" "$TEST_PROJECT" "$ID" --retire --layer project "- a project line (Issue-9)." m
    run bash "$PP" "$TEST_PROJECT" "$ID" --check; [ "$status" -eq 0 ]; [[ "$output" == *PENDING* ]]
    run bash "$PP" "$TEST_PROJECT" --list-pending; [[ "$output" == *"(1 ops)"* ]]
}

# --- #1360: dropped lessons, which a curation writes under the Retired heading ----------

DROPPED_LINE='- [Project-only heading] q — dropped by curation: too narrow (Issue-12; Issue-1).'
seed_dropped_line() {
    printf '%s\n' '' '## Retired (mechanised)' "$DROPPED_LINE" >> "$PROJ_REG"
    devdoc_commit dropped
}

@test "#1360: --amend and --retire refuse a dropped lesson" {
    seed_project_layer
    seed_dropped_line
    run bash "$PP" "$TEST_PROJECT" "$ID" --amend --layer project "$DROPPED_LINE" '- q again (Issue-12; Issue-1).'
    [ "$status" -eq 1 ]
    [[ "$output" == *"--amend: <old-line> not found outside '## Retired (mechanised)' in the project layer $PROJ_REG: $DROPPED_LINE"* ]]
    run bash "$PP" "$TEST_PROJECT" "$ID" --retire --layer project "$DROPPED_LINE" m
    [ "$status" -eq 1 ]
    [[ "$output" == *"--retire: <old-line> not found outside '## Retired (mechanised)' in the project layer $PROJ_REG: $DROPPED_LINE"* ]]
    [ ! -e "$ID/potholes-promotion.md" ]
}

@test "#1360: --add refuses the section that holds dropped lessons" {
    seed_project_layer
    seed_dropped_line
    run bash "$PP" "$TEST_PROJECT" "$ID" --add --layer project "Retired (mechanised)" "- x (Issue-1)."
    [ "$status" -eq 1 ]
    [[ "$output" == *"--add: '## Retired (mechanised)' is not a legal target — only --retire and a curation write it"* ]]
    [ ! -e "$ID/potholes-promotion.md" ]
}

@test "#1360: --check finds a dropped lesson's citation" {
    seed_project_layer
    printf '%s\n' "$LL register: 1 staged; retired: 0, amended: 0" >> "$ID/checklist.md"
    run bash "$PP" "$TEST_PROJECT" "$ID" --check; [ "$status" -eq 1 ]
    seed_dropped_line
    run bash "$PP" "$TEST_PROJECT" "$ID" --check; [ "$status" -eq 0 ]
}

@test "#1360: a drain applies an add and an amend beside a dropped line" {
    seed_project_layer
    seed_dropped_line
    bash "$PP" "$TEST_PROJECT" "$ID" --add --layer project "Project-only heading" "- new (Issue-1)."
    bash "$PP" "$TEST_PROJECT" "$ID" --amend --layer project "- p (Issue-10)." "- p, sharper (Issue-10; Issue-1)."
    local n; n="$(git -C "$DEVDOC_REPO" rev-list --count HEAD)"
    run bash "$PP" "$TEST_PROJECT" "$ID" --apply
    [ "$status" -eq 0 ]
    [ "$(git -C "$DEVDOC_REPO" rev-list --count HEAD)" -eq $((n + 1)) ]
    grep -qxF -- '- new (Issue-1).' "$PROJ_REG"
    grep -qxF -- '- p, sharper (Issue-10; Issue-1).' "$PROJ_REG"
    [ "$(tail -1 "$PROJ_REG")" = "$DROPPED_LINE" ]
}

# --- docs -----------------------------------------------------------------------------

@test "--apply DEFERs (rc 3) when the target layer file ALREADY violates the register contract (a CRLF bullet) — #613: the file contract covers the whole temp copy, line quoted, nothing written" {
    seed_project_layer $'- a CRLF line (Issue-9).\r'      # the fixture's layer, line 5 CRLF-terminated
    bash "$PP" "$TEST_PROJECT" "$ID" --add --layer project "Docs / edit-neighborhood hygiene" "- x (Issue-1)."
    before="$(cd "$DEVDOC_REPO" && git rev-parse HEAD)"
    run bash "$PP" "$TEST_PROJECT" "$ID" --apply
    [ "$status" -eq 3 ]; [[ "$output" == *"$PROJ_REG:5: CR byte"* ]]; [[ "$output" == *"NOT modified"* ]]   # the REAL path (improve B4) …
    [ -z "$(grep ':5: CR byte' <<< "$output" | grep -vF -- "$PROJ_REG:5: CR byte")" ]                      # … and never the temp copy's
    run grep -q 'x (Issue-1)' "$PROJ_REG"; [ "$status" -ne 0 ]
    [ "$(cd "$DEVDOC_REPO" && git rev-parse HEAD)" = "$before" ]
    grep -q '^status: pending' "$ID/potholes-promotion.md"
    # one predicate: the script calls the lib function and no longer re-spells the heading-adjacency awk
    [ "$(grep -c 'potholes_file_check' "$PP")" -ge 1 ]
    [ "$(grep -c "prev ~ /\^- / && /\^## /" "$PP")" -eq 0 ]
    # second limb never exercised by an existing --apply row (improve S2): a retired-shaped line in an ACTIVE section
    seed_project_layer "$RETIRED_LINE"                    # the fixture's retired shape, in an ACTIVE section at line 5
    run bash "$PP" "$TEST_PROJECT" "$ID" --apply
    [ "$status" -eq 3 ]; [[ "$output" == *"$PROJ_REG:5: retired-shaped line outside the Retired section"* ]]
    run grep -q 'x (Issue-1)' "$PROJ_REG"; [ "$status" -ne 0 ]
}

@test "docs: the skill carries 7a retire-on-fix, 7b consolidate, 7c stage, and the retired/amended Logging fields; both commands, cleanup.sh and the spec name the ops" {
    S="$DEVAGENT_ROOT/skills/core-lessons-learned/SKILL.md"
    grep -q '7a\. \*\*Retire-on-fix' "$S"; grep -q '7b\. \*\*Consolidate-before-add' "$S"; grep -q '7c\. \*\*Stage' "$S"
    grep -q 'register: S staged; retired: T, amended: M' "$S"
    grep -q 'one op per line' "$S"; grep -q 'not an amend candidate' "$S"   # the staging refusal the 7a→7b ordering can hit, and its resolution
    grep -q 'seed family' "$S"                                     # a seed-only match yields an add citing the seed family
    grep -qiF 'uncommitted' "$S"; grep -qi 'dedupe by citation' "$S"   # the two phrases tests/skill_core_lessons.bats pins inside item 7
    grep -q 'STALE\|stale' "$DEVAGENT_ROOT/scripts/cleanup.sh"          # cleanup's DEFER message names the new rc-3 class and its closes
    grep -q -- '--drop' "$DEVAGENT_ROOT/scripts/cleanup.sh"
    grep -q -- '--retire' "$DEVAGENT_ROOT/commands/lessonslearned.md"
    grep -q -- '--drop' "$DEVAGENT_ROOT/commands/cleanup.md"
    grep -q 'Retired (mechanised)' "$DEVAGENT_ROOT/docs/specs/2026-05-19-devagent-plugin-design.md"
}
