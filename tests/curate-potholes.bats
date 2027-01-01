#!/usr/bin/env bats
# scripts/curate-potholes.sh (#1360): a draft of a smaller pothole layer, and its check.
bats_require_minimum_version 1.5.0
load 'helpers/common'
load 'helpers/potholes-fixture'

setup() {
    potholes_fixture_setup
    CUR="$DEVAGENT_ROOT/scripts/curate-potholes.sh"
    OUT="$DEVDOC_DIR/PotholeCurations"
}
teardown() { devagent_test_teardown; }

# The project layer most cases use: 6 read entries with 8 triggers, 1 copy of a seed
# entry and 1 retired line. Extra arguments are bullets under the last section.
layer() {
    mkdir -p "$DEVDOC_DIR/templates"
    printf '%s\n' '# Pothole register (project)' '' \
        '## Docs / edit-neighborhood hygiene' \
        '- alpha: check the exit code of every stage of a pipe before you trust its output (Issue-11).' \
        '- alpha again: a pipe hides the first failure unless pipefail is set in the script (Issue-12; Issue-13).' \
        '- beta: this is a very long way of saying that a generated file must never be edited by hand (Issue-14).' \
        '- gamma: one lesson here; second lesson | with a bar there (Issue-15; Issue-16).' \
        '- another seed line (Issue-8).' '' \
        '## Project-only heading' \
        '- delta: an old lesson no one needs (Issue-17).' \
        '- epsilon: keep me (Issue-18).' "$@" '' \
        '## Retired (mechanised)' "$RETIRED_LINE" > "$PROJ_REG"
    devdoc_commit layer
}
ceiling() { printf '\n[project.%s.paths]\n%s\n' "$TEST_PROJECT" "$1" >> "$HOME/.claude/devagent/config.toml"; }
sha() { sha256sum < "${1:-$PROJ_REG}"; }

# draft [<start argument>…] — start a draft of the project layer; sets DRAFT and DIR.
draft() {
    [ "$#" -gt 0 ] || set -- --layer project --triggers 6 --bytes 100000
    run "$CUR" start "$TEST_PROJECT" "$@"
    [ "$status" -eq 0 ] || { echo "$output"; return 1; }
    DRAFT="$(sed -n 's/^draft: //p' <<< "$output")"; DIR="$OUT/$DRAFT"
}
# eid <text> — the id on the pages of the one entry that holds <text>.
eid() { grep -hF -- "$1" "$DIR"/entries-*.md | sed -n 's/^\[\(E[0-9.]*\)\] - .*/\1/p'; }
props() { cat > "$DIR/proposals.md"; }
check() { run "$CUR" check "$TEST_PROJECT" "$DRAFT" "$@"; }
refused() {   # <message> — check refuses with it, and writes no draft
    check
    [ "$status" -eq 1 ] && [[ "$output" == *"$1"* ]] && [ ! -e "$DIR/checked" ] && [ ! -e "$DIR/draft.md" ] && return 0
    echo "wanted: $1"; echo "rc $status: $output"; return 1
}
four_kinds() {
    props <<EOF
## 1 merge
entry: $(eid 'alpha: check')
entry: $(eid 'alpha again')
new: - alpha: set pipefail, or a pipe hides the first failure (Issue-11; Issue-12; Issue-13).
reason: both teach the same pipe lesson

## 2 shorten
entry: $(eid 'beta:')
new: - beta: never edit a generated file by hand (Issue-14).
reason: same lesson in fewer words

## 3 shorten
entry: $(eid 'gamma:')
new: - gamma: one lesson here (Issue-15).
dropped: Issue-16 | second lesson | with a bar there | a test covers it now
reason: half of it is out of date

## 4 drop
entry: $(eid 'delta:')
reason: nobody uses the old form
EOF
}

# --- start ---------------------------------------------------------------------

@test "start leaves the layer byte-identical and pages every read entry once" {
    local i before want got f
    local -a more=()
    for i in $(seq 100 399); do more+=("- entry $i: $(printf 'word%.0s ' $(seq 40)) (Issue-$i)."); done
    layer "${more[@]}"
    before="$(sha)"
    draft --layer project --triggers 10
    [ "$(sha)" = "$before" ]
    [[ "$output" == *"layer: project $PROJ_REG"* ]]
    cmp "$PROJ_REG" "$DIR/base.md"
    potholes_lib
    want="$(potholes_entries seed "$SEED" project "$PROJ_REG" \
        | awk -F'\t' '$2 == "project" { n++ } $2 == "project" && $1 == "read" { print "[E" n "." $5 "] " $6 }')"
    got="$(grep -h '^\[E' "$DIR"/entries-*.md)"
    [ "$(wc -l <<< "$want")" -eq 306 ]
    [ "$got" = "$want" ]
    [ "$(ls "$DIR"/entries-*.md | wc -l)" -ge 2 ]
    i=0
    for f in "$DIR"/entries-*.md; do
        i=$((i + 1))
        [ "$(wc -c < "$f")" -le 28000 ]
        [ "$(tail -n 1 "$f")" = "PAGE $i/$(ls "$DIR"/entries-*.md | wc -l)" ]
        grep -q '^## ' "$f"
    done
    grep -qxF 'Left out: 1 copy of an entry in another place, 1 retired or dropped line.' "$f"
}

@test "start takes the ceiling, or the numbers given" {
    layer
    ceiling $'potholes_max_triggers = 7\npotholes_max_bytes = 5000'
    draft --layer project
    [ "$(cat "$DIR/meta")" = $'layer: project\nmax_triggers: 7\nmax_bytes: 5000' ]
    draft --layer project --triggers 3 --bytes 400
    [ "$(cat "$DIR/meta")" = $'layer: project\nmax_triggers: 3\nmax_bytes: 400' ]
    [[ "$DRAFT" == *-project-02 ]]
}

@test "one given number leaves the other ceiling in force" {
    layer
    ceiling 'potholes_max_triggers = 7'
    draft --layer project --bytes 100000
    [ "$(cat "$DIR/meta")" = $'layer: project\nmax_triggers: 7\nmax_bytes: 100000' ]
    draft --layer project --triggers 5
    [ "$(cat "$DIR/meta")" = $'layer: project\nmax_triggers: 5\nmax_bytes: -' ]
}

@test "start refuses without a target, with an invalid one, and on a layer already within it" {
    layer
    run "$CUR" start "$TEST_PROJECT" --layer project
    [ "$status" -eq 1 ]
    [[ "$output" == *"no target: give --triggers or --bytes, or set project.$TEST_PROJECT.paths.potholes_max_triggers or project.$TEST_PROJECT.paths.potholes_max_bytes"* ]]
    run "$CUR" start "$TEST_PROJECT" --layer project --triggers 8
    [ "$status" -eq 1 ]
    [[ "$output" == *"the project layer is already within the target (triggers 8 of 8, bytes "* ]]
    ceiling 'potholes_max_triggers = "many"'
    run "$CUR" start "$TEST_PROJECT" --layer project --bytes 10
    [ "$status" -eq 1 ]
    [[ "$output" == *"project.$TEST_PROJECT.paths.potholes_max_triggers must be a whole number above 0, of at most 18 digits, got 'many'"* ]]
    [ ! -e "$OUT" ]
}

@test "start refuses a layer that is not there or breaks the register's format" {
    run "$CUR" start "$TEST_PROJECT" --layer project --triggers 1
    [ "$status" -eq 1 ]
    [[ "$output" == *"there is no project layer at $PROJ_REG"* ]]
    run "$CUR" start "$TEST_PROJECT" --layer workflow --triggers 1
    [ "$status" -eq 1 ]
    [[ "$output" == *"no workflow register is configured ([paths] potholes_workflow)"* ]]
    layer '- no citation here'
    run "$CUR" start "$TEST_PROJECT" --layer project --triggers 1
    [ "$status" -eq 1 ]
    [[ "$output" == *"$PROJ_REG:13: bullet does not end in the citation grammar"* ]]
    [[ "$output" == *"repair the project layer before you curate it"* ]]
    [ ! -e "$OUT" ]
}

@test "an unknown or empty flag is refused, and so is a 19-digit number" {
    layer
    local n=0 args want
    while IFS='|' read -r args want; do
        # shellcheck disable=SC2086  # the words are the arguments
        run "$CUR" $args
        [ "$status" -eq 2 ] && [[ "$output" == *"$want"* ]] || { echo "$args -> $status $output"; return 1; }
        n=$((n + 1))
    done <<EOF
start $TEST_PROJECT --layer project --size 4|unknown argument '--size'
start $TEST_PROJECT --layer project --triggers|--triggers needs a value
start $TEST_PROJECT --triggers 4|--layer project or --layer workflow is required
start $TEST_PROJECT --layer seed --triggers 4|--layer project or --layer workflow is required
start $TEST_PROJECT --layer project --triggers 0|--triggers must be a whole number above 0, of at most 18 digits, got '0'
start $TEST_PROJECT --layer project --bytes 1234567890123456789|--bytes must be a whole number above 0, of at most 18 digits, got '1234567890123456789'
check $TEST_PROJECT|usage: curate-potholes.sh
check $TEST_PROJECT ../x|'../x' is no draft id
check $TEST_PROJECT 2026-01-01-project-01 --strike|--strike needs a value
check $TEST_PROJECT 2026-01-01-project-01 --strike 1,,2|--strike takes proposal numbers such as 2,5, got '1,,2'
shrink $TEST_PROJECT|usage: curate-potholes.sh
EOF
    [ "$n" -eq 11 ]
    run "$CUR" start "$TEST_PROJECT" --layer project --bytes ""
    [ "$status" -eq 2 ]
    [[ "$output" == *"--bytes must be a whole number above 0, of at most 18 digits, got ''"* ]]
    [ ! -e "$OUT" ]
}

@test "concurrent starts never share a folder" {
    layer
    local i won=0
    local -a pids=()
    for i in 1 2 3 4 5 6 7 8; do
        "$CUR" start "$TEST_PROJECT" --layer project --triggers 6 > "$BATS_TEST_TMPDIR/s$i" 2>&1 3>&- & pids+=("$!")
    done
    for i in "${pids[@]}"; do if wait "$i"; then won=$((won + 1)); fi; done
    [ "$won" -eq 8 ]
    [ "$(sed -n 's/^draft: //p' "$BATS_TEST_TMPDIR"/s? | sort -u | wc -l)" -eq 8 ]
    for i in "$OUT"/*; do cmp "$PROJ_REG" "$i/base.md"; done
}

# --- check ---------------------------------------------------------------------

@test "a draft lists every change with its reason and the sizes" {
    layer
    local before t b s
    before="$(sha)"
    draft
    four_kinds
    check
    [ "$status" -eq 0 ]
    [ "$(sha)" = "$before" ]
    [ -z "$(cd "$DEVDOC_REPO" && git status --porcelain -- "$PROJ_REG")" ]
    s="$(cat "$DIR/draft.md")"
    for t in 'Layer: project' 'Proposals: 4 (1 merge, 2 shorten, 1 drop)' 'Target reached: yes' \
        '- alpha: check the exit code of every stage of a pipe before you trust its output (Issue-11).' \
        '- alpha again: a pipe hides the first failure unless pipefail is set in the script (Issue-12; Issue-13).' \
        '- alpha: set pipefail, or a pipe hides the first failure (Issue-11; Issue-12; Issue-13).' \
        'Reason: both teach the same pipe lesson' \
        '- beta: this is a very long way of saying that a generated file must never be edited by hand (Issue-14).' \
        '- beta: never edit a generated file by hand (Issue-14).' \
        'Reason: same lesson in fewer words' \
        '- gamma: one lesson here; second lesson | with a bar there (Issue-15; Issue-16).' \
        '- gamma: one lesson here (Issue-15).' \
        '- [Docs / edit-neighborhood hygiene] second lesson | with a bar there — dropped by curation: a test covers it now (Issue-16).' \
        'Reason: half of it is out of date' \
        '- [Project-only heading] delta: an old lesson no one needs — dropped by curation: nobody uses the old form (Issue-17).' \
        'Reason: nobody uses the old form'; do
        [[ "$s" == *"$t"* ]] || { echo "not in the draft: $t"; echo "$s"; return 1; }
    done
    # the sizes are those of the file the proposals make, built here by hand
    printf '%s\n' '# Pothole register (project)' '' \
        '## Docs / edit-neighborhood hygiene' \
        '- alpha: set pipefail, or a pipe hides the first failure (Issue-11; Issue-12; Issue-13).' \
        '- beta: never edit a generated file by hand (Issue-14).' \
        '- gamma: one lesson here (Issue-15).' \
        '- another seed line (Issue-8).' '' \
        '## Project-only heading' '- epsilon: keep me (Issue-18).' > "$BATS_TEST_TMPDIR/hand.md"
    potholes_lib
    IFS=$'\t' read -r _ t b _ <<< "$(potholes_layer_sizes "$TEST_PROJECT")"
    [[ "$s" == *"Size before: triggers $t of 6, bytes $b of 100000"* ]]
    IFS=$'\t' read -r _ t b _ <<< "$(potholes_layer_sizes "$TEST_PROJECT" project "$BATS_TEST_TMPDIR/hand.md")"
    [ "$t" -eq 6 ]
    [[ "$s" == *"Size after: triggers $t of 6, bytes $b of 100000"* ]]
    [[ "$output" == *"Size after: triggers $t of 6, bytes $b of 100000"* ]]
    # the apply command carries the digest of what was checked
    t="/devagent:curate-apply $TEST_PROJECT $DRAFT $(cut -c1-12 "$DIR/checked")"
    [[ "$s" == *"- Apply: \`$t\`"* ]]
    [[ "$output" == *"$t"* ]]
}

@test "a lost citation is refused, and passes when it is listed as dropped" {
    layer
    draft --layer project --triggers 7
    props <<EOF
## 1 merge
entry: $(eid 'alpha: check')
entry: $(eid 'alpha again')
new: - alpha: set pipefail (Issue-11; Issue-12).
reason: one lesson
EOF
    refused "proposal 1: citation Issue-13 is neither in 'new:' nor in a 'dropped:' line"
    props <<EOF
## 1 merge
entry: $(eid 'alpha: check')
entry: $(eid 'alpha again')
new: - alpha: set pipefail (Issue-11; Issue-12).
dropped: Issue-13 | a pipe hides the first failure | said twice
reason: one lesson
EOF
    check
    [ "$status" -eq 0 ]
    props <<EOF
## 1 shorten
entry: $(eid 'gamma:')
new: - gamma: one lesson here (Issue-15).
reason: shorter
EOF
    refused "proposal 1: citation Issue-16 is neither in 'new:' nor in a 'dropped:' line"
}

@test "a draft short of its target says so" {
    layer
    draft --layer project --triggers 2
    local p
    p="## 1 drop"$'\n'"entry: $(eid 'delta:')"$'\n'"reason: nobody uses the old form"
    props <<< "$p"
    refused "the result is short of the target (triggers 7 of 2, bytes "
    [[ "$output" == *"propose more, or say why you stopped in a 'stopped: <why>' line before the first proposal"* ]]
    props <<< "stopped: the rest still teaches something"$'\n'"$p"
    check
    [ "$status" -eq 0 ]
    [[ "$output" == *"Target reached: NO — the rest still teaches something"* ]]
    grep -qxF -- '- Target reached: NO — the rest still teaches something' "$DIR/draft.md"
}

@test "a copy of a seed entry is refused for merge, shorten and drop" {
    layer
    draft
    # a copy has no id on the pages, so the id is worked out: the 5th bullet, 31 bytes
    local copy=E5.31 want="proposal 1: E5.31 repeats an entry of the seed layer, and a curation leaves copies alone"
    props <<< "## 1 merge"$'\n'"entry: $(eid 'gamma:')"$'\n'"entry: $copy"$'\n'"new: - gamma (Issue-15; Issue-16; Issue-8)."$'\n'"reason: r"
    refused "$want"
    props <<< "## 1 shorten"$'\n'"entry: $copy"$'\n'"new: - seed (Issue-8)."$'\n'"reason: r"
    refused "$want"
    props <<< "## 1 drop"$'\n'"entry: $copy"$'\n'"reason: r"
    refused "$want"
}

@test "two entries with one text, one of them listed, are refused by check" {
    layer '- twice told (Issue-20).' '- twice told (Issue-20).' '- same words (Issue-21).' '- same words (Issue-22).'
    draft
    props <<< "stopped: s"$'\n'"## 1 drop"$'\n'"entry: $(eid 'twice told')"$'\n'"reason: r"
    refused "the layer holds this line 2 times"
    props <<< "stopped: s"$'\n'"## 1 drop"$'\n'"entry: $(eid 'same words')"$'\n'"reason: r"
    refused "an entry that no proposal lists would change: - same words (Issue-22)."
}

@test "a dropped lesson whose words hold a bar is kept whole" {
    layer
    draft --layer project --triggers 7
    props <<EOF
## 1 shorten
entry: $(eid 'gamma:')
new: - gamma: one lesson (Issue-15).
dropped: Issue-16 | here … second lesson | with a bar there | a test covers it now
reason: half of it is out of date
EOF
    check
    [ "$status" -eq 0 ]
    grep -qF -- '- [Docs / edit-neighborhood hygiene] here … second lesson | with a bar there — dropped by curation: a test covers it now (Issue-16).' "$DIR/draft.md"
}

@test "words and citations from two entries in one dropped line are refused" {
    layer
    draft --layer project --triggers 7
    props <<EOF
## 1 merge
entry: $(eid 'beta:')
entry: $(eid 'gamma:')
new: - gamma: one lesson here (Issue-14; Issue-15).
dropped: Issue-16 | a very long way | r
reason: r
EOF
    refused "proposal 1: no one listed entry holds both the words and the citations of this 'dropped:' line: Issue-16 | a very long way | r"
}

@test "each other rule on a proposal refuses with its own words" {
    layer
    sed -i '1a - above any section (Issue-30).' "$PROJ_REG"
    printf '%s\n' '' '## Long' '- zeta: has more (Issue-31).' '  an indented line of its own' >> "$PROJ_REG"
    devdoc_commit more
    draft
    local A B G D n=0 body want
    A="$(eid 'alpha: check')" B="$(eid 'alpha again')" G="$(eid 'gamma:')" D="$(eid 'delta:')"
    while IFS='@' read -r body want; do
        printf 'stopped: s\n%b\n' "${body//;;/\\n}" > "$DIR/proposals.md"
        refused "$want" || { echo "case: $body"; return 1; }
        n=$((n + 1))
    done <<EOF
## 1 drop;;entry: $D;;reason: r;;## 2 drop;;entry: $D;;reason: r@proposal 2: $D is already in proposal 1
## 1 drop;;entry: E1;;reason: r@proposal 1: 'E1' is no entry id (E<number>.<bytes>)
## 1 drop;;entry: ${D%.*}.7;;reason: r@proposal 1: there is no entry ${D%.*}.7; copy the id from its page
## 1 drop;;entry: E900.7;;reason: r@proposal 1: there is no entry E900.7; copy the id from its page
## 1 drop;;entry: E9.48;;reason: r@proposal 1: E9.48 is a retired or dropped line
## 1 drop;;entry: $(eid 'above any');;reason: r@proposal 1: $(eid 'above any') stands above the first section
## 1 drop;;entry: $(eid 'zeta:');;reason: r@proposal 1: $(eid 'zeta:') has indented lines of its own; edit it by hand
## 1 shorten;;entry: $D;;new: - d (Issue-17; Issue-99).;;reason: r@proposal 1: 'new:' cites Issue-99, which no listed entry has
## 1 shorten;;entry: $G;;new: - g (Issue-15; Issue-16).;;dropped: Issue-99 | one lesson | w;;reason: r@proposal 1: 'dropped:' cites Issue-99, which no listed entry has
## 1 shorten;;entry: $D;;new: - delta: an old lesson that is not shorter at all (Issue-17).;;reason: r@proposal 1: the new line has 62 bytes and what it replaces has 48; it must be smaller
## 1 shorten;;entry: $D;;new: d (Issue-17).;;reason: r@proposal 1: the line must be a bullet starting with '- '
## 1 shorten;;entry: $D;;new: - d.;;reason: r@proposal 1: 'new:' does not end in a citation '(<tok>[; <tok>]*).': - d.
## 1 shorten;;entry: $G;;new: - g (Issue-15; Issue-16).;;dropped: Issue-16 | one lesson;;reason: r@proposal 1: 'dropped:' must read <citations> | <the lesson's own words> | <why>: Issue-16 | one lesson
## 1 shorten;;entry: $G;;new: - g (Issue-15; Issue-16).;;dropped: none | one lesson | w;;reason: r@proposal 1: 'dropped:' must read <citations> | <the lesson's own words> | <why>: none | one lesson | w
## 1 shorten;;entry: $G;;new: - g (Issue-15).;;dropped: Issue-16 | other words | w;;reason: r@proposal 1: no one listed entry holds both the words and the citations of this 'dropped:' line: Issue-16 | other words | w
## 1 shorten;;entry: $G;;new: - g (Issue-15).;;dropped: Issue-16 | one lesson | w (x);;reason: r@proposal 1: the why of a 'dropped:' line may not contain ')'
## 1 drop;;entry: $D;;reason: see (x)@proposal 1: the reason of a drop may not contain ')'
## 1 drop;;entry: $D;;reason: see Issue-4@proposal 1: the reason of a drop may not contain the substring 'Issue-'
## 1 shorten;;entry: $B;;new: - a seed line (Issue-12; Issue-13).;;reason: r@the new line would not stand in the layer as one entry of its own: - a seed line (Issue-12; Issue-13).
EOF
    [ "$n" -eq 19 ]
}

@test "each wrong number of a key is refused" {
    layer
    draft
    local n=0 body want A B D
    A="entry: $(eid 'alpha: check')" B="entry: $(eid 'alpha again')" D="dropped: Issue-11 | alpha | w"
    local N='new: - a (Issue-11).' R='reason: r'
    while IFS='@' read -r body want; do
        printf 'stopped: s\n%b\n' "${body//;;/\\n}" > "$DIR/proposals.md"
        refused "proposal 1: a $want" || { echo "case: $body"; return 1; }
        n=$((n + 1))
    done <<EOF
## 1 merge;;$A;;$N;;$R@merge takes 2 or more 'entry:' lines, got 1
## 1 merge;;$A;;$B;;$R@merge takes 1 'new:' line, got 0
## 1 merge;;$A;;$B;;$N;;$N;;$R@merge takes 1 'new:' line, got 2
## 1 merge;;$A;;$B;;$N@merge takes 1 'reason:' line, got 0
## 1 merge;;$A;;$B;;$N;;$R;;$R@merge takes 1 'reason:' line, got 2
## 1 shorten;;$N;;$R@shorten takes 1 'entry:' line, got 0
## 1 shorten;;$A;;$B;;$N;;$R@shorten takes 1 'entry:' line, got 2
## 1 shorten;;$A;;$R@shorten takes 1 'new:' line, got 0
## 1 shorten;;$A;;$N;;$N;;$R@shorten takes 1 'new:' line, got 2
## 1 shorten;;$A;;$N@shorten takes 1 'reason:' line, got 0
## 1 shorten;;$A;;$N;;$R;;$R@shorten takes 1 'reason:' line, got 2
## 1 drop;;$R@drop takes 1 'entry:' line, got 0
## 1 drop;;$A;;$B;;$R@drop takes 1 'entry:' line, got 2
## 1 drop;;$A;;$N;;$R@drop takes 0 'new:' lines, got 1
## 1 drop;;$A;;$D;;$R@drop takes 0 'dropped:' lines, got 1
## 1 drop;;$A@drop takes 1 'reason:' line, got 0
## 1 drop;;$A;;$R;;$R@drop takes 1 'reason:' line, got 2
EOF
    [ "$n" -eq 17 ]
}

@test "a proposals file outside the format is refused by line" {
    layer
    draft
    local n=0 body want D
    D="entry: $(eid 'delta:')"
    refused "there is no $DIR/proposals.md"
    while IFS='@' read -r body want; do
        printf '%b\n' "${body//;;/\\n}" > "$DIR/proposals.md"
        refused "$want" || { echo "case: $body"; return 1; }
        n=$((n + 1))
    done <<EOF
## 1 drop;;$D;;because: r@proposals.md line 3: not a line of the format: because: r
## 1 delete;;$D;;reason: r@proposals.md line 1: not a line of the format: ## 1 delete
## 2 drop;;$D;;reason: r@proposals.md line 1: proposal 2 stands where proposal 1 should
## 1 drop;;$D;;reason:  @proposals.md line 3: 'reason:' is empty
$D;;## 1 drop;;reason: r@proposals.md line 1: 'entry:' stands before the first proposal
## 1 drop;;$D;;reason: r;;stopped: s@proposals.md line 4: 'stopped:' stands once, before the first proposal
stopped: a;;stopped: b;;## 1 drop;;$D;;reason: r@proposals.md line 2: 'stopped:' stands once, before the first proposal
stopped: a@proposals.md holds no proposal
## 1 drop\\r;;$D;;reason: r@proposals.md holds a CR byte; write it with LF line ends
EOF
    [ "$n" -eq 9 ]
}

@test "a changed proposal gives a new digest, and an unchanged one the same" {
    layer
    draft
    four_kinds
    check
    [ "$status" -eq 0 ]
    local one two
    one="$(cat "$DIR/checked")"
    [[ "$one" =~ ^[0-9a-f]{64}$ ]]
    check
    [ "$(cat "$DIR/checked")" = "$one" ]
    sed -i 's/nobody uses the old form/nobody uses this form/' "$DIR/proposals.md"
    check
    [ "$status" -eq 0 ]
    two="$(cat "$DIR/checked")"
    [ "${one:0:12}" != "${two:0:12}" ]
}

@test "name rules hold on new shared text" {
    use_workflow
    seed_workflow_layer "- the testproj tool and the matter at hand, in many words (acme Issue-3; acme Issue-4)." \
        '- other (acme Issue-5).'
    devdoc_commit wf
    printf '\n[project.%s.paths]\npotholes_domain_nouns = ["matter"]\n' "$TEST_PROJECT" >> "$HOME/.claude/devagent/config.toml"
    draft --layer workflow --triggers 2
    local e p
    e="entry: $(eid 'the testproj tool')"
    p="## 1 shorten"$'\n'"$e"$'\n'
    props <<< "${p}new: - the testproj tool (acme Issue-3; acme Issue-4)."$'\n'"reason: r"
    refused "proposal 1: the line names the project ('testproj') in its body"
    props <<< "${p}new: - the matter (acme Issue-3; acme Issue-4)."$'\n'"reason: r"
    refused "proposal 1: the body matches paths.potholes_domain_nouns ('matter')"
    props <<< "${p}new: - a tool (acme Issue-3)."$'\n'"dropped: acme Issue-4 | at hand | testproj has it"$'\n'"reason: r"
    refused "proposal 1: the line names the project ('testproj') in its body"
    props <<< "## 1 drop"$'\n'"$e"$'\n'"reason: no matter"
    refused "proposal 1: the body matches paths.potholes_domain_nouns ('matter')"
    # the same words pass when they are the old entry's own, or in a reason that stays in the draft
    props <<< "${p}new: - a tool (acme Issue-3)."$'\n'"dropped: acme Issue-4 | the testproj tool and the matter | done"$'\n'"reason: testproj has it"
    check
    [ "$status" -eq 0 ]
}

@test "check --strike previews and writes nothing" {
    layer
    draft
    four_kinds
    check
    [ "$status" -eq 0 ]
    local before
    before="$(cd "$OUT" && find . -type f -exec sha256sum {} + | sort)"
    check --strike 2,4
    [ "$status" -eq 0 ]
    [[ "$output" == *"Left after the strikes: 2 proposals (1 merge, 1 shorten, 0 drop)"* ]]
    [[ "$output" == *"Size after: triggers 7 of 6, bytes "* ]]
    [[ "$output" != *"curate-apply"* ]]
    [ "$(cd "$OUT" && find . -type f -exec sha256sum {} + | sort)" = "$before" ]
    check --strike 5
    [ "$status" -eq 1 ]
    [[ "$output" == *"--strike 5: the draft has 4 proposals"* ]]
    check --strike 1,2,3,4
    [ "$status" -eq 1 ]
    [[ "$output" == *"--strike leaves no proposal; to decline a draft, delete its folder $DIR"* ]]
    [ "$(cd "$OUT" && find . -type f -exec sha256sum {} + | sort)" = "$before" ]
}

@test "a draft that is not there is refused" {
    layer
    run "$CUR" check "$TEST_PROJECT" 2026-01-01-project-01
    [ "$status" -eq 1 ]
    [[ "$output" == *"there is no draft $OUT/2026-01-01-project-01"* ]]
}

# --- the command body ------------------------------------------------------------

# block <file> <n> — the n-th ```text block of a command body.
block() { awk -v want="$2" '/^```text$/ { n++; on = (n == want); next } /^```$/ { on = 0 } on' "$1"; }

@test "the example in curate.md passes check" {
    local doc="$DEVAGENT_ROOT/commands/curate.md" page
    page="$(block "$doc" 1)"
    [ "$(grep -c '^\[E' <<< "$page")" -eq 5 ]
    mkdir -p "$DEVDOC_DIR/templates"
    { printf '# Pothole register (project)\n\n'; sed 's/^\[E[0-9.]*\] //' <<< "$page"; } > "$PROJ_REG"
    devdoc_commit example
    draft --layer project --triggers 4
    [ "$(grep -h '^\[E' "$DIR"/entries-01.md)" = "$(grep '^\[E' <<< "$page")" ]     # the ids shown are the real ones
    block "$doc" 2 | props
    check
    [ "$status" -eq 0 ] || { echo "$output"; return 1; }
    [[ "$output" == *"Target reached: NO — "* ]]
    grep -qF 'Proposals: 4 (1 merge, 2 shorten, 1 drop)' "$DIR/draft.md"
}
