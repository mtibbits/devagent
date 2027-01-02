#!/usr/bin/env bats
# scripts/curate-potholes.sh (#1360): a draft of a smaller pothole layer, its check, and the
# apply that only the operator gives.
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
# prop <proposals> — the same from one argument, in which ";;" ends a line.
prop() { printf '%b\n' "${1//;;/\\n}" > "$DIR/proposals.md"; }
check() { run "$CUR" check "$TEST_PROJECT" "$DRAFT" "$@"; }
refused() {   # <message> — check refuses with it, and writes no draft
    check
    [ "$status" -eq 1 ] && [[ "$output" == *"$1"* ]] && [ ! -e "$DIR/checked" ] && [ ! -e "$DIR/draft.md" ] && return 0
    echo "wanted: $1"; echo "rc $status: $output"; return 1
}
# each_refused <count> <start of the proposals> <start of the message> — check refuses each
# "<proposals>@<message>" line of stdin, and there are <count> of them.
each_refused() {
    local n=0 body want
    while IFS='@' read -r body want; do
        prop "$2$body"
        refused "$3$want" || { echo "case: $body"; return 1; }
        n=$((n + 1))
    done
    [ "$n" -eq "$1" ]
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

@test "start leaves no folder behind for an entry longer than a page" {
    layer "- long: $(printf 'word%.0s ' $(seq 6000))(Issue-20)."
    run "$CUR" start "$TEST_PROJECT" --layer project --triggers 6
    [ "$status" -eq 1 ]
    [[ "$output" == *"entry 8 of the project layer is longer than a page"* ]]
    [ -z "$(compgen -G "$OUT/*" || true)" ]
}

@test "start says when commit_devdoc is off, so the draft cannot be applied yet" {
    layer
    draft
    [[ "$output" != *commit_devdoc* ]]
    devagent_config_set_bool "$HOME/.claude/devagent/config.toml" "project.$TEST_PROJECT.permissions.commit_devdoc" false
    draft
    [[ "$output" == *"permissions.commit_devdoc is not true for testproj: the draft can be made, but not applied until it is"* ]]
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
    p="## 1 drop;;entry: $(eid 'delta:');;reason: nobody uses the old form"
    prop "$p"
    refused "the result is short of the target (triggers 7 of 2, bytes "
    [[ "$output" == *"propose more, or say why you stopped in a 'stopped: <why>' line before the first proposal"* ]]
    prop "stopped: the rest still teaches something;;$p"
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
    prop "## 1 merge;;entry: $(eid 'gamma:');;entry: $copy;;new: - gamma (Issue-15; Issue-16; Issue-8).;;reason: r"
    refused "$want"
    prop "## 1 shorten;;entry: $copy;;new: - seed (Issue-8).;;reason: r"
    refused "$want"
    prop "## 1 drop;;entry: $copy;;reason: r"
    refused "$want"
}

@test "two entries with one text, one of them listed, are refused by check" {
    layer '- twice told (Issue-20).' '- twice told (Issue-20).' '- same words (Issue-21).' '- same words (Issue-22).'
    draft
    prop "stopped: s;;## 1 drop;;entry: $(eid 'twice told');;reason: r"
    refused "the layer holds this line 2 times"
    prop "stopped: s;;## 1 drop;;entry: $(eid 'same words');;reason: r"
    refused "an entry that no proposal lists would change: - same words (Issue-22)."
}

@test "a merge may keep any of its entries word for word" {
    layer '- kappa: short (Issue-20).' '- lambda: a text that says all of it (Issue-20; Issue-21).'
    draft --layer project --triggers 10
    local K L
    K="$(eid 'kappa:')" L="$(eid 'lambda:')"
    prop "## 1 merge;;entry: $L;;entry: $K;;new: - lambda: a text that says all of it (Issue-20; Issue-21).;;reason: r"
    recheck
    prop "## 1 merge;;entry: $K;;entry: $L;;new: - lambda: a text that says all of it (Issue-20; Issue-21).;;reason: r"
    recheck
    apply; applied
    [ "$(grep -c '^- lambda: ' "$PROJ_REG")" -eq 1 ]
    [ "$(grep -c '^- kappa: ' "$PROJ_REG")" -eq 0 ]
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

@test "sizes count bytes, not characters" {
    export LC_ALL=C.UTF-8
    layer '- naïve — café: an entry in more words than it needs (Issue-20).'
    draft --layer project --triggers 7
    prop "stopped: s;;## 1 shorten;;entry: $(eid 'café');;new: - naïve — café (Issue-20).;;reason: r"
    check
    [ "$status" -eq 0 ]
    grep -qxF '| 1 | shorten | Project-only heading | 69 | 31 |' "$DIR/draft.md"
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
    printf '%s\n' '' '## Long' '- zeta: has more (Issue-31).' '  an indented line of its own' \
        '' '## Odd [x]' '- theta: one; two (Issue-33; Issue-34).' >> "$PROJ_REG"
    devdoc_commit more
    draft
    local A B G D T odd="stands under '## Odd [x]', and no dropped line can name a section that holds ']'; keep this lesson, or ask the operator to rename the heading in the layer and then start a new draft"
    A="$(eid 'alpha: check')" B="$(eid 'alpha again')" G="$(eid 'gamma:')" D="$(eid 'delta:')" T="$(eid 'theta:')"
    each_refused 22 'stopped: s;;' '' <<EOF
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
## 1 drop;;entry: $T;;reason: r@proposal 1: $T $odd
## 1 shorten;;entry: $T;;new: - t (Issue-33).;;dropped: Issue-34 | two | w;;reason: r@proposal 1: $T $odd
## 1 shorten;;entry: $D;;new: - [x] d — mechanised by y (Issue-17).;;reason: r@retired-shaped line outside the Retired section
## 1 shorten;;entry: $B;;new: - a seed line (Issue-12; Issue-13).;;reason: r@the new line would not stand in the layer as one entry of its own: - a seed line (Issue-12; Issue-13).
EOF
}

@test "each wrong number of a key is refused" {
    layer
    draft
    local A B D
    A="entry: $(eid 'alpha: check')" B="entry: $(eid 'alpha again')" D="dropped: Issue-11 | alpha | w"
    local N='new: - a (Issue-11).' R='reason: r'
    each_refused 17 'stopped: s;;' 'proposal 1: a ' <<EOF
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
}

@test "a proposals file outside the format is refused by line" {
    layer
    draft
    local D
    D="entry: $(eid 'delta:')"
    refused "there is no $DIR/proposals.md"
    each_refused 9 '' '' <<EOF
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
    p="## 1 shorten;;$e;;"
    prop "${p}new: - the testproj tool (acme Issue-3; acme Issue-4).;;reason: r"
    refused "proposal 1: the line names the project ('testproj') in its body"
    prop "${p}new: - the matter (acme Issue-3; acme Issue-4).;;reason: r"
    refused "proposal 1: the body matches paths.potholes_domain_nouns ('matter')"
    prop "${p}new: - a tool (acme Issue-3).;;dropped: acme Issue-4 | at hand | testproj has it;;reason: r"
    refused "proposal 1: the line names the project ('testproj') in its body"
    prop "## 1 drop;;$e;;reason: no matter"
    refused "proposal 1: the body matches paths.potholes_domain_nouns ('matter')"
    # the same words pass when they are the old entry's own, or in a reason that stays in the draft
    prop "${p}new: - a tool (acme Issue-3).;;dropped: acme Issue-4 | the testproj tool and the matter | done;;reason: testproj has it"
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

# --- apply -------------------------------------------------------------------------

# ready — a layer, a checked draft of four kinds of change, and its digest in DIG.
ready() { layer; draft; four_kinds; recheck; }
recheck() { check; [ "$status" -eq 0 ] || { echo "$output"; return 1; }; DIG="$(cut -c1-12 "$DIR/checked")"; }
apply() { run "$CUR" apply "$TEST_PROJECT" "$DRAFT" "$DIG" "$@"; }
# stops <rc> <message> [<apply argument>…] — apply refuses, and layer and history stay.
stops() {
    local rc="$1" want="$2" sum head; shift 2
    sum="$(sha)" head="$(git -C "$DEVDOC_REPO" rev-parse HEAD)"
    apply "$@"
    [ "$status" -eq "$rc" ] && [[ "$output" == *"$want"* ]] && [ "$(sha)" = "$sum" ] \
        && [ "$(git -C "$DEVDOC_REPO" rev-parse HEAD)" = "$head" ] && [ ! -e "$DIR/applied" ] && return 0
    echo "wanted $rc: $want"; echo "got $status: $output"; return 1
}
applied() { [ "$status" -eq 0 ] || { echo "$output"; return 1; }; }
clean() { [ -z "$(git -C "$DEVDOC_REPO" status --porcelain -- "${1:-$PROJ_REG}")" ]; }
stage() { bash "$PP" "$TEST_PROJECT" "$ID" "$@" 2>/dev/null; }
BETA='- beta: this is a very long way of saying that a generated file must never be edited by hand (Issue-14).'

@test "nothing is applied without the approval" {
    layer
    local sum head
    sum="$(sha)" head="$(git -C "$DEVDOC_REPO" rev-parse HEAD)"
    draft; four_kinds; recheck
    [ "$(sha)" = "$sum" ]
    [ "$(git -C "$DEVDOC_REPO" rev-parse HEAD)" = "$head" ]
    DEVAGENT_UNATTENDED=1 stops 1 "only the operator approves a curation, and this session is unattended"
    apply; applied
}

@test "merge, shorten, drop and one lesson out of a merged entry" {
    ready
    local base show t
    base="$(git -C "$DEVDOC_REPO" rev-parse HEAD)"
    apply; applied
    [[ "$output" == *"4 proposals (1 merge, 2 shorten, 1 drop) applied to $PROJ_REG"* ]]
    [[ "$output" == *"(not pushed; the sync of the next close pushes it)"* ]]
    [[ "$output" == *"size: triggers 6 of 6, bytes "* ]]
    run bash "$PP" "$TEST_PROJECT" --check-curation --layer project --base "$base"
    [ "$status" -eq 0 ]
    show="$(bash "$DEVAGENT_ROOT/scripts/template.sh" --project "$TEST_PROJECT" show potholes)"
    for t in 'second lesson' 'old lesson no one needs' 'alpha again'; do [[ "$show" != *"$t"* ]]; done
    for t in '- alpha: set pipefail, or a pipe hides the first failure (Issue-11; Issue-12; Issue-13).' \
        '- beta: never edit a generated file by hand (Issue-14).' '- gamma: one lesson here (Issue-15).' \
        '- epsilon: keep me (Issue-18).' '- another seed line (Issue-8).' "$RETIRED_LINE" \
        '- [Docs / edit-neighborhood hygiene] second lesson | with a bar there — dropped by curation: a test covers it now (Issue-16).' \
        '- [Project-only heading] delta: an old lesson no one needs — dropped by curation: nobody uses the old form (Issue-17).'; do
        [ "$(grep -cxF -- "$t" "$PROJ_REG")" -eq 1 ] || { echo "not once: $t"; return 1; }
    done
    potholes_lib
    [ "$(potholes_layer_sizes "$TEST_PROJECT" | cut -f2)" -eq 6 ]
    # the folder keeps the record, without the copy of the layer, and is committed
    [ "$(cat "$DIR/applied")" = "commit: $(git -C "$DEVDOC_REPO" log -1 --format=%H -- "$PROJ_REG")"$'\n'"struck: none" ]
    [ ! -e "$DIR/base.md" ]
    [ -z "$(compgen -G "$DIR/entries-*" || true)" ]
    clean "$DIR"
}

@test "a struck proposal is not applied and the rest is" {
    ready
    apply --strike 1,4; applied
    grep -qxF -- '- alpha again: a pipe hides the first failure unless pipefail is set in the script (Issue-12; Issue-13).' "$PROJ_REG"
    grep -qxF -- '- delta: an old lesson no one needs (Issue-17).' "$PROJ_REG"
    grep -qxF -- '- beta: never edit a generated file by hand (Issue-14).' "$PROJ_REG"
    [ "$(tail -n 1 "$DIR/applied")" = "struck: 1,4" ]
}

@test "striking all, or a number that is not there, is refused" {
    ready
    stops 1 "--strike leaves no proposal; to decline a draft, delete its folder $DIR" --strike 1,2,3,4
    stops 1 "--strike 9: the draft has 4 proposals" --strike 9
    stops 2 "--strike takes proposal numbers such as 2,5, got 'x'" --strike x
}

@test "an entry added after the draft survives" {
    ready
    sed -i 's/^- epsilon: keep me (Issue-18)\.$/&\n- zeta: came later (Issue-40)./' "$PROJ_REG"
    devdoc_commit later
    apply; applied
    grep -qxF -- '- zeta: came later (Issue-40).' "$PROJ_REG"
    grep -qxF -- '- gamma: one lesson here (Issue-15).' "$PROJ_REG"
}

@test "a listed entry changed since the draft stops the apply" {
    ready
    sed -i 's/^- beta: this is/- beta: that is/' "$PROJ_REG"
    devdoc_commit changed
    stops 1 "proposal 2: $(grep -o 'E3\.[0-9]*' "$DIR/proposals.md") has changed in the layer since the draft, or is gone; strike proposal 2, or start a new draft"
    apply --strike 2; applied
}

@test "a listed entry that stands twice since the draft stops the apply" {
    ready
    sed -i 's/^- epsilon: keep me (Issue-18)\.$/&\n- delta: an old lesson no one needs (Issue-17)./' "$PROJ_REG"
    devdoc_commit twice
    stops 1 "proposal 4: $(grep -o 'E6\.[0-9]*' "$DIR/proposals.md") has changed in the layer since the draft, or is gone"
}

@test "a listed entry that gained a line of its own stops the apply" {
    ready
    sed -i 's/^- delta: .*$/&\n  and more on it/' "$PROJ_REG"
    devdoc_commit grown
    stops 1 "proposal 4: $(grep -o 'E6\.[0-9]*' "$DIR/proposals.md") has changed in the layer since the draft, or is gone"
}

@test "a result that changes an unlisted entry stops the apply" {
    ready
    sed -i 's/^- epsilon: keep me (Issue-18)\.$/&\n- delta: an old lesson no one needs (Issue-41)./' "$PROJ_REG"
    devdoc_commit twin
    stops 1 "an entry that no proposal lists would change: - delta: an old lesson no one needs (Issue-41)."
}

@test "a listed entry moved above every section stops the apply" {
    ready
    sed -i -e '/^- delta: /d' -e '1a - delta: an old lesson no one needs (Issue-17).' "$PROJ_REG"
    devdoc_commit moved
    stops 1 "the result changes a line that no proposal lists"
}

@test "a staged operation of this project stops the apply and is named" {
    ready
    stage --amend --layer project "$BETA" '- beta: reworded (Issue-14; Issue-1).'
    stops 1 "testproj Issue-1 has a staged operation on $(grep -o 'E3\.[0-9]*' "$DIR/proposals.md") (proposal 2)"
    [[ "$output" == *"close that issue or drop the operation first, or strike proposal 2"* ]]
    [[ "$output" != *"reworded"* ]]
    printf 'devagent-quarantine 1\n' > "$ID/QUARANTINE"
    stops 1 "That issue is quarantined: a trusted approver releases it, or you remove the operation from $ID/potholes-promotion.md by hand"
    rm "$ID/QUARANTINE"
    # control: an operation that touches no listed entry, and one already applied
    sed -i "s/^old: .*/old: - epsilon: keep me (Issue-18)./" "$ID/potholes-promotion.md"
    apply --strike 1; applied
}

# two_projects — a shared layer that testproj and lawFirm both use, found through the config.
two_projects() {
    local cfg="$HOME/.claude/devagent/config.toml"
    unset TEMPLATE_PATHS_OVERRIDE_potholes_workflow DEVAGENT_TEST_DEVDOC
    LAW="$DEVDOC_REPO/lawFirm"
    mkdir -p "$LAW/Issue-7" "$DEVAGENT_TMP/src/law"
    devagent_config_set "$cfg" paths.potholes_workflow "$WF"
    devagent_config_set "$cfg" project.lawFirm.source_dir "$DEVAGENT_TMP/src/law"
    devagent_config_set "$cfg" project.lawFirm.devdoc_dir "$LAW"
    seed_workflow_layer '- one: a shared lesson in many more words than it needs (acme Issue-3).' '- two: keep (acme Issue-5; acme Issue-6).'
    devdoc_commit wf
    draft --layer workflow --triggers 2
    prop "stopped: s;;## 1 shorten;;entry: $(eid 'one:');;new: - one: a shared lesson (acme Issue-3).;;reason: r"
    recheck
}
law_stage() { bash "$PP" lawFirm "$LAW/Issue-7" "$@" 2>/dev/null; }

@test "a staged operation of another project on the same layer stops the apply" {
    two_projects
    law_stage --retire --layer workflow '- one: a shared lesson in many more words than it needs (acme Issue-3).' 'a test'
    PROJ_REG="$WF" stops 1 "lawFirm Issue-7 has a staged operation on $(grep -o 'E1\.[0-9]*' "$DIR/proposals.md") (proposal 1)"
    # control: the same line staged for lawFirm's own layer, a file this draft does not touch
    sed -i 's/^layer: workflow$/layer: project/' "$LAW/Issue-7/potholes-promotion.md"
    apply; applied
    grep -qxF -- '- one: a shared lesson (acme Issue-3).' "$WF"
}

@test "staged operations that cannot be read stop the apply" {
    two_projects
    local f="$LAW/Issue-7/potholes-promotion.md" cfg="$HOME/.claude/devagent/config.toml"
    PROJ_REG="$WF"
    mkdir "$f"
    stops 1 "cannot read the staged operations of lawFirm Issue-7 in $f; repair or remove that file"
    rmdir "$f"
    printf 'status: pending\n\n## Docs / edit-neighborhood hygiene\nop: retire\nlayer: workflow\n' > "$f"
    stops 1 "cannot read the staged operations of lawFirm Issue-7 in $f; repair or remove that file"
    [[ "$output" == *"needs 'old:' and 'mechanism:'"* ]]
    rm "$f"
    cp "$cfg" "$BATS_TEST_TMPDIR/cfg"
    printf '\n[project.broken]\nsource_dir = "/nowhere"\n' >> "$cfg"
    stops 1 "cannot look up the devDoc of project broken; repair [project.broken] devdoc_dir in config.toml"
    # a devDoc that is not on this machine is no failure
    sed "s|^source_dir = \"/nowhere\"|&\ndevdoc_dir = \"$DEVAGENT_TMP/not-here\"|" "$cfg" > "$cfg.2" && mv "$cfg.2" "$cfg"
    printf '\n[project.far]\nsource_dir = "/nowhere"\ndevdoc_dir = "%s"\n\n[project.far.paths]\npotholes_workflow = "%s"\n' \
        "$DEVAGENT_TMP/not-here-2" "$DEVAGENT_TMP/its-own.md" >> "$cfg"
    apply; applied
    [[ "$output" == *"project broken shares this layer, and its devDoc $DEVAGENT_TMP/not-here is not on this machine: an operation staged there was not looked for"* ]]
    [[ "$output" != *"project far"* ]]
}

@test "a failed lookup of another project's layers stops the apply" {
    two_projects
    local cfg="$HOME/.claude/devagent/config.toml"
    # testproj names its own file; lawFirm falls back to a [paths] value that is no absolute path
    sed -i 's|^potholes_workflow = .*|potholes_workflow = "relative.md"|' "$cfg"
    printf '\n[project.testproj.paths]\npotholes_workflow = "%s"\n' "$WF" >> "$cfg"
    PROJ_REG="$WF" stops 1 "cannot look up the pothole layers of project lawFirm; repair potholes and potholes_workflow under [project.lawFirm.paths] or [paths] in config.toml"
    # a project of another machine is not judged by this one's paths
    mv "$LAW" "$LAW.away"
    apply; applied
    [[ "$output" == *"project lawFirm is not on this machine, and its pothole layers cannot be looked up: an operation staged there was not looked for"* ]]
    [[ "$output" != *"must be an ABSOLUTE path"* ]]
    [[ "$output" != *"lookup failed"* ]]
}

@test "an issue folder that cannot be entered stops the apply" {
    [ "$(id -u)" -ne 0 ] || skip "root enters any folder"
    ready
    stage --amend --layer project "$BETA" '- beta: reworded (Issue-14; Issue-1).'
    chmod 000 "$ID"
    stops 1 "cannot look for a staged operation of testproj in $ID; make that folder readable" || { chmod 755 "$ID"; false; }
    chmod 755 "$ID"
    chmod 311 "$DEVDOC_DIR"
    stops 1 "cannot look for a staged operation of testproj in $DEVDOC_DIR; make that folder readable" || { chmod 755 "$DEVDOC_DIR"; false; }
    chmod 755 "$DEVDOC_DIR"
}

@test "a staged operation on the entry of a struck proposal does not stop the apply" {
    ready
    stage --amend --layer project "$BETA" '- beta: reworded (Issue-14; Issue-1).'
    apply --strike 2; applied
    run bash "$PP" "$TEST_PROJECT" "$ID" --apply
    applied
    grep -qxF -- '- beta: reworded (Issue-14; Issue-1).' "$PROJ_REG"
}

@test "potholes_stage_targets prints what real staged operations take away" {
    layer
    use_workflow
    seed_workflow_layer '- shared (acme Issue-3).'
    devdoc_commit wf
    stage --amend --layer project "$BETA" '- beta: reworded (Issue-14; Issue-1).'
    stage --retire --layer project '- delta: an old lesson no one needs (Issue-17).' 'a test'
    stage --add --layer project "Docs / edit-neighborhood hygiene" '- new (Issue-1).'
    stage --retire --layer workflow '- shared (acme Issue-3).' 'a test'
    potholes_lib
    . "$DEVAGENT_ROOT/scripts/lib/potholes-write.sh"
    run potholes_stage_targets "$ID/potholes-promotion.md" project
    [ "$status" -eq 0 ]
    [ "$output" = "$BETA"$'\n''- delta: an old lesson no one needs (Issue-17).' ]
    run potholes_stage_targets "$ID/potholes-promotion.md" workflow
    [ "$output" = '- shared (acme Issue-3).' ]
    sed -i 's/^status: pending/status: applied/' "$ID/potholes-promotion.md"
    run potholes_stage_targets "$ID/potholes-promotion.md" project
    [ "$status" -eq 0 ]
    [ -z "$output" ]
}

@test "commit_devdoc off is refused even with DA_YES=1" {
    ready
    devagent_config_set_bool "$HOME/.claude/devagent/config.toml" "project.$TEST_PROJECT.permissions.commit_devdoc" false
    DA_YES=1 stops 3 "permissions.commit_devdoc is not true for testproj"
}

@test "a layer that cannot be written now stops the apply with exit 3" {
    ready
    printf 'an edit in flight\n' >> "$PROJ_REG"
    stops 3 "testproj/templates/potholes.md is dirty in $DEVDOC_REPO (another session's in-flight edit) — the draft stays as it is; re-run /devagent:curate-apply once it lands"
    git -C "$DEVDOC_REPO" checkout -q -- "$PROJ_REG"
    mkdir "$PROJ_REG.lock"
    stops 3 "lock $PROJ_REG.lock is held"
    rmdir "$PROJ_REG.lock"
    apply; applied
    [ ! -e "$PROJ_REG.lock" ]
}

@test "the second of two applies at once is told that the draft has been applied" {
    ready
    local hook="$DEVDOC_REPO/.git/hooks/pre-commit" first
    mkdir -p "${hook%/*}"
    printf '#!/bin/sh\n: > "%s/in-hook"\nsleep 2\n' "$BATS_TEST_TMPDIR" > "$hook"; chmod +x "$hook"
    "$CUR" apply "$TEST_PROJECT" "$DRAFT" "$DIG" > "$BATS_TEST_TMPDIR/first" 2>&1 3>&- & first="$!"
    for _ in $(seq 100); do [ ! -e "$BATS_TEST_TMPDIR/in-hook" ] || break; sleep 0.1; done
    apply
    wait "$first" || { cat "$BATS_TEST_TMPDIR/first"; return 1; }
    [ "$status" -eq 1 ]
    [[ "$output" == *"$DRAFT has been applied; start a new draft"* ]] || { echo "$output"; return 1; }
    [ "$(git -C "$DEVDOC_REPO" log --format=%s | grep -c '^chore: curate the project pothole layer$')" -eq 1 ]
    clean
}

@test "a draft that the quiet-items commit took first is applied all the same" {
    ready
    touch -d '2 hours ago' "$DIR"/* "$DIR"
    run bash "$DEVAGENT_ROOT/scripts/devdoc-commit-target.sh" v1 commit 60 60
    [[ "$output" == *"PotholeCurations\",\"state\":\"committed\""* ]] || { echo "$output"; false; }
    git -C "$DEVDOC_REPO" cat-file -e "HEAD:./${DIR#"$DEVDOC_REPO/"}/base.md"
    apply
    applied
    clean
    clean "$DIR"
    [ ! -e "$DIR/base.md" ]
    run git -C "$DEVDOC_REPO" cat-file -e "HEAD:./${DIR#"$DEVDOC_REPO/"}/base.md"
    [ "$status" -ne 0 ]
    git -C "$DEVDOC_REPO" cat-file -e "HEAD:./${DIR#"$DEVDOC_REPO/"}/applied"
}

@test "a failed commit restores the layer, and the same apply passes later" {
    ready
    local hook="$DEVDOC_REPO/.git/hooks/pre-commit"
    mkdir -p "${hook%/*}"
    printf '#!/bin/sh\nexit 1\n' > "$hook"; chmod +x "$hook"
    stops 1 "the layer was not committed (git commit failed) and is restored; the draft can still be applied"
    clean
    rm "$hook"
    apply; applied
    clean
}

@test "a commit that stands is kept when git reports a failure" {
    ready
    # git commits, is cut off before it writes its index, and exits 1
    printf '%s\n' '#!/usr/bin/env bash' 'case " $* " in' \
        "*' commit '*'curate the'*) cp '$DEVDOC_REPO/.git/index' '$BATS_TEST_TMPDIR/index'; git \"\$@\"; cp '$BATS_TEST_TMPDIR/index' '$DEVDOC_REPO/.git/index'; exit 1 ;;" \
        'esac' 'exec git "$@"' > "$BATS_TEST_TMPDIR/git-cut"
    chmod +x "$BATS_TEST_TMPDIR/git-cut"
    DEVAGENT_GIT="$BATS_TEST_TMPDIR/git-cut" apply; applied
    grep -qxF -- '- gamma: one lesson here (Issue-15).' "$PROJ_REG"
    [ -e "$DIR/applied" ]
    clean
}

@test "a signal during the commit leaves layer and HEAD equal" {
    local hook="$DEVDOC_REPO/.git/hooks/pre-commit" mark="$BATS_TEST_TMPDIR/in-hook" who sig pid i
    # A background job of a shell ignores INT from birth, so the launcher resets the signals.
    local launch='import os, signal, sys
for s in (signal.SIGHUP, signal.SIGINT, signal.SIGTERM): signal.signal(s, signal.SIG_DFL)
os.setsid(); os.execv(sys.argv[1], sys.argv[1:])'
    while read -r who sig; do
        ready
        mkdir -p "${hook%/*}"
        printf '#!/bin/sh\n: > "%s"\nsleep 1\n' "$mark" > "$hook"; chmod +x "$hook"
        rm -f "$mark"
        python3 -c "$launch" "$CUR" apply "$TEST_PROJECT" "$DRAFT" "$DIG" > "$BATS_TEST_TMPDIR/out" 2>&1 3>&- < /dev/null & pid=$!
        for i in $(seq 200); do [ ! -e "$mark" ] || break; sleep 0.05; done
        [ -e "$mark" ]
        if [ "$who" = script ]; then kill "-$sig" "$pid"; else kill "-$sig" -- "-$pid"; fi
        i=0; wait "$pid" || i=$?
        sleep 1.2                                          # an orphaned hook ends
        clean || { echo "$who $sig: $(git -C "$DEVDOC_REPO" status --porcelain)"; return 1; }
        cmp "$PROJ_REG" <(git -C "$DEVDOC_REPO" show HEAD:testproj/templates/potholes.md)
        [ ! -e "$PROJ_REG.lock" ]
        if [ "$i" -eq 0 ]; then grep -q 'dropped by curation' "$PROJ_REG"; [ -e "$DIR/applied" ]
        else [ "$(grep -c 'dropped by curation' "$PROJ_REG")" -eq 0 ]; [ ! -e "$DIR/applied" ]; fi
        [ "$who" = group ] || [ "$i" -eq 0 ]              # git was not hit, so the commit stands
        rm -f "$hook"
    done <<< $'script TERM\ngroup TERM\nscript HUP\ngroup INT'
}

@test "a reader that goes away during the commit leaves layer and HEAD equal" {
    ready
    : > "$DEVDOC_REPO/.git/index.lock"                     # the wait for it writes a line
    DEVAGENT_DEVDOC_INDEX_WAIT_MS=300 "$CUR" apply "$TEST_PROJECT" "$DRAFT" "$DIG" 2>&1 | true
    clean
    [ ! -e "$DIR/applied" ]
    rm "$DEVDOC_REPO/.git/index.lock"
    apply; applied
}

@test "a layer that cannot be written is put back" {
    ready
    local bin="$BATS_TEST_TMPDIR/bin" real
    real="$(command -v cat)"
    mkdir "$bin"
    # the disk is full half way through the new text
    printf '%s\n' '#!/usr/bin/env bash' 'case "${!#}" in */result.md) head -c 200 -- "${!#}"; exit 1 ;; esac' "exec '$real' \"\$@\"" > "$bin/cat"
    chmod +x "$bin/cat"
    PATH="$bin:$PATH" stops 1 "$PROJ_REG could not be written and is restored; the draft can still be applied"
    clean
    [ "$(id -u)" -eq 0 ] || {
        chmod 444 "$PROJ_REG"
        stops 1 "$PROJ_REG could not be written and is restored; the draft can still be applied"
        chmod 644 "$PROJ_REG"
    }
    apply; applied
}

@test "an edit made while the apply runs is kept, and stops it" {
    ready
    # the edit lands after every check, just before the write
    printf '%s\n' '#!/usr/bin/env bash' \
        "case \" \$* \" in *' hash-object '*) sed -i '/^- epsilon: /a - zeta: by hand (Issue-19).' '$PROJ_REG' ;; esac" \
        'exec git "$@"' > "$BATS_TEST_TMPDIR/git-edit"
    chmod +x "$BATS_TEST_TMPDIR/git-edit"
    DEVAGENT_GIT="$BATS_TEST_TMPDIR/git-edit" apply
    [ "$status" -eq 3 ] || { echo "$output"; false; }
    [[ "$output" == *"$PROJ_REG was changed while this ran — the draft stays as it is; re-run /devagent:curate-apply once that edit is committed"* ]]
    grep -qxF -- '- zeta: by hand (Issue-19).' "$PROJ_REG"
    grep -qxF -- "$BETA" "$PROJ_REG"
    [ ! -e "$DIR/applied" ]
    devdoc_commit by-hand
    apply; applied
    grep -qxF -- '- zeta: by hand (Issue-19).' "$PROJ_REG"
}

@test "a record that cannot be written does not make the commit a failure" {
    [ "$(id -u)" -ne 0 ] || skip "root writes any folder"
    ready
    chmod 555 "$DIR"
    apply
    chmod 755 "$DIR"
    applied
    clean
    grep -q 'dropped by curation' "$PROJ_REG"
    [[ "$output" == *"the layer is committed as $(git -C "$DEVDOC_REPO" log -1 --format=%H -- "$PROJ_REG"), but the record in $DIR could not be finished; delete that folder"* ]]
    [[ "$output" == *"4 proposals "*" applied to $PROJ_REG"* ]]
}

@test "the next drain applies an add and an amend without deferring" {
    ready
    local n
    n="$(git -C "$DEVDOC_REPO" rev-list --count HEAD -- "$PROJ_REG")"
    apply; applied
    [ "$(git -C "$DEVDOC_REPO" rev-list --count HEAD -- "$PROJ_REG")" -eq $((n + 1)) ]
    clean
    stage --add --layer project "Docs / edit-neighborhood hygiene" '- new (Issue-1).'
    stage --amend --layer project '- gamma: one lesson here (Issue-15).' '- gamma: one better lesson (Issue-15; Issue-1).'
    run bash "$PP" "$TEST_PROJECT" "$ID" --apply
    applied
    grep -qxF -- '- gamma: one better lesson (Issue-15; Issue-1).' "$PROJ_REG"
    clean
}

@test "an approval holds for the text that was read, and once" {
    ready
    local old="$DIG"
    run "$CUR" apply "$TEST_PROJECT" "$DRAFT"
    [ "$status" -eq 2 ]
    DIG=000000000000 stops 1 "000000000000 is not the digest of this draft; read $DIR/draft.md again, it shows the command to give"
    sed -i 's/^reason: same lesson/reason: the same lesson/' "$DIR/proposals.md"
    stops 1 "$DRAFT has changed since it was checked; run check again and read the new draft.md"
    recheck
    DIG="$old" stops 1 "$old is not the digest of this draft"
    # the target and the copy of the layer are part of what was approved
    sed -i 's/^max_bytes: .*/max_bytes: 99999/' "$DIR/meta"
    stops 1 "$DRAFT has changed since it was checked"
    recheck
    printf '\n' >> "$DIR/base.md"
    stops 1 "$DRAFT has changed since it was checked"
    recheck
    sed -i 's/Reason: the same lesson/Reason: another lesson/' "$DIR/draft.md"
    stops 1 "$DRAFT has changed since it was checked"
    rm "$DIR/checked"
    stops 1 "$DRAFT has not been checked; run check first"
    recheck
    apply; applied
    apply
    [ "$status" -eq 1 ]
    [[ "$output" == *"$DRAFT has been applied; start a new draft"* ]]
}

# --- the command body ------------------------------------------------------------

# block <file> <n> — the n-th ```text block of a command body.
block() { awk -v want="$2" '/^```text$/ { n++; on = (n == want); next } /^```$/ { on = 0 } on' "$1"; }

@test "curate.md has the lost lessons looked for before the check" {
    local doc="$DEVAGENT_ROOT/commands/curate.md" look check
    look="$(grep -n 'look for every trigger and every remedy' "$doc" | cut -d: -f1)"
    check="$(grep -n 'curate-potholes.sh" check <project>' "$doc" | cut -d: -f1)"
    [ -n "$look" ] && [ "$look" -lt "$check" ]
}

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
