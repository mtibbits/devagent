#!/usr/bin/env bats
# tests/merge-gates.bats — #911: the one reader of an MR body's `## Merge gates`
# section (scripts/lib/merge-gates.sh) and its listing command (scripts/merge-gates.sh).
# Bare-setup file: it sources the hermetic-env guard itself. What mergemr does with
# the result is tests/mergemr-gates.bats.
. "${BATS_TEST_DIRNAME}/lib/hermetic-env.bash"

ROOT="${BATS_TEST_DIRNAME}/.."

setup() {
    # shellcheck source=/dev/null
    . "$ROOT/scripts/lib/merge-gates.sh"
    F="$BATS_TEST_TMPDIR/mr.md"
}

# _body <line>...: write mr.md, one argument per line.
_body() { printf '%s\n' "$@" > "$F"; }

# _awk_dirs: one directory per awk installed here (the default one, gawk, mawk, busybox;
# each program once), whose `awk` is that one. Put it first in PATH to use it. The awks
# differ in what they accept, so _scan_is and _gate_is ask each of them every time.
_awk_dirs() {
    local a p seen="|" dir
    for a in awk gawk mawk busybox; do
        p="$(command -v "$a")" && p="$(readlink -f "$p")" || continue
        [[ "$seen" != *"|$p|"* ]] || continue
        seen+="$p|"; dir="$BATS_TEST_TMPDIR/awk-$a"
        if [ ! -e "$dir/awk" ]; then
            mkdir -p "$dir"
            printf '#!/bin/sh\nexec "%s"%s "$@"\n' "$p" "$([ "${p##*/}" != busybox ] || echo ' awk')" > "$dir/awk"
            chmod +x "$dir/awk"
        fi
        printf '%s\n' "$dir"
    done
}

# _scan_is <rc> [<record>...]: merge_gates_scan prints exactly these records, written
# with `|` for the tab, under each awk.
_scan_is() {
    local rc out want="" r dir n=0
    for r in "${@:2}"; do want+="${want:+$'\n'}${r//|/$'\t'}"; done
    for dir in $(_awk_dirs); do
        rc=0; n=$((n + 1))
        out="$(PATH="$dir:$PATH"; merge_gates_scan "$F")" || rc=$?
        if [ "$rc" != "$1" ] || [ "$out" != "$want" ]; then
            printf '%s: rc %s, want %s\n--- got\n%s\n--- want\n%s\n--- body\n%s\n' "${dir##*/}" "$rc" "$1" "$out" "$want" "$(cat "$F")" >&2
            return 1
        fi
    done
    [ "$n" -gt 0 ]
}

@test "#911 these tests compare at least two awks" {
    [ "$(_awk_dirs | wc -l)" -ge 2 ] || { echo "install mawk or gawk beside the default awk" >&2; return 1; }
}

EXPECTED='(expected "- open: <text>", "- met: <text> — <evidence>" or "- waived: <text> — <reason>", with an em dash)'

# _reason_is <reason>: merge_gates_read, called bare, sets exactly this MG_REASON.
_reason_is() {
    merge_gates_read "$F"
    [ "$MG_REASON" = "$1" ] || { printf 'got  [%s]\nwant [%s]\n' "$MG_REASON" "$1" >&2; return 1; }
}

@test "#911 scan: open, met and waived lines are read with their line numbers" {
    _body '# T' '' '## Merge gates' '- open: click it → prints' '- met: run — ran, ok' '' \
        '- waived: smoke — no host — see #1' '## Next' '- open: not here'
    _scan_is 0 '4|open|click it → prints' '5|met|run — ran, ok' '7|waived|smoke — no host — see #1'
}

@test "#911 scan: near-misses are unreadable" {
    local l
    for l in '- met: a' '- met: a - b' '- met: a —' '- met: — b' '- waived: a' '- opne: a' '- open:' \
        '- open:a' '* open: a' '- Open: a' '- [ ] a' '### a' 'plain prose'; do
        _body '## Merge gates' "$l"
        _scan_is 0 "2|unreadable|$l"
    done
    # A leading blank shows as a mark: it is the reason the line is not read.
    _body '## Merge gates' '  - open: a'
    _scan_is 0 '2|unreadable|␣- open: a'
    _body '## Merge gates' '- open: a long gate' '  wrapped here'
    _scan_is 0 '2|open|a long gate' '3|unreadable|␣wrapped here'
}

@test "#911 scan: headings" {
    local h
    for h in '## Merge gates' '## merge gates' '## Merge gate' '## Merge gates (operator-run)' \
        '### Merge gates' '###### Merge gates' '## **Merge gates**' '## Merge  gates' \
        '   ## Merge gates' '## Merge gates ##'; do
        _body "$h" '- open: a'
        _scan_is 0 '2|open|a'
    done
    for h in '# Merge gates' '## Merge gateway' '####### Merge gates' '##Merge gates' 'Merge gates'; do
        _body "$h" '- open: a'
        _scan_is 0
    done
    _body '## Merge gates' '- open: a' '## Else' '- open: no' '## Merge gates' '- open: b'
    _scan_is 0 '2|open|a' '6|open|b'
    # Four blanks in is a code line, not a heading: it starts no section and ends none.
    _body '    ## Merge gates' '- open: no' $'##\tMerge gates' '- open: a' '    ## Else' '- open: b'
    _scan_is 0 '4|open|a' '5|unreadable|␣## Else' '6|open|b'
}

@test "#911 scan: the section ends at the next heading of its level or above, and a deeper one is unreadable" {
    _body '## Merge gates' '- open: a' '### Sub' '- open: b' '## End' '- open: no'
    _scan_is 0 '2|open|a' '3|unreadable|### Sub' '4|open|b'
    _body '### Merge gates' '- open: a' '#### Sub' '### End' '- open: no'
    _scan_is 0 '2|open|a' '3|unreadable|#### Sub'
    _body '### Merge gates' '- open: a' '## End' '- open: no'
    _scan_is 0 '2|open|a'
}

@test "#911 scan: a CRLF file reads as its LF twin" {
    _body '## Merge gates' '- open: a' '- met: b — c' '```' '- open: no' '```' '' 'prose'
    local lf crlf
    lf="$(merge_gates_scan "$F")"
    sed 's/$/\r/' "$F" > "$F.crlf"
    crlf="$(merge_gates_scan "$F.crlf")"
    [ -n "$lf" ]
    [ "$lf" = "$crlf" ]
}

@test "#911 scan: a section in a comment, a backtick fence or a tilde fence is not read, and one after each close is" {
    local pair
    for pair in '<!--|-->' '```|```' '````md|````' '~~~|~~~~' '   ```|  ```'; do
        _body "${pair%|*}" '## Merge gates' '- open: no' "${pair#*|}" '## Merge gates' '- open: yes'
        _scan_is 0 '6|open|yes'
        _body '## Merge gates' '- open: a' "${pair%|*}" '- open: no' "${pair#*|}" '- open: b'
        _scan_is 0 '2|open|a' '6|open|b'
    done
    # A shorter run, and one with text after it, do not close a fence.
    _body '````' '```' '```` x' '## Merge gates' '- open: no' '````' '## Merge gates' '- open: yes'
    _scan_is 0 '8|open|yes'
    _body '## Merge gates' '<!-- note -->' '- open: a <!-- why -->' '<!-- c -->- open: b'
    _scan_is 0 '3|open|a' '4|open|b'
}

@test "#911 scan: a quoted <!-- opens no comment" {
    _body 'Quote `<!--` here.' '## Merge gates' '- open: a' '<!-- x -->'
    _scan_is 0 '3|open|a'
}

@test "#911 scan: where the rules meet" {
    local g=('## Merge gates' '- open: a')
    _body '<!-- one' 'closed by `-->`' "${g[@]}"
    _scan_is 0 '4|open|a'
    _body '```' '<!--' '```' "${g[@]}"
    _scan_is 0 '5|open|a'
    _body '<!--' '```' '-->' "${g[@]}"
    _scan_is 0 '5|open|a'
    _body 'a ``x ` <!-- `` span' "${g[@]}"
    _scan_is 0 '3|open|a'
    _body 'a <!--> b' "${g[@]}"
    _scan_is 0 '3|open|a'
    # A backtick run with a backtick after it on the line is inline code, not a fence.
    _body '``` x ``` inline' "${g[@]}"
    _scan_is 0 '3|open|a'
    # A lone backtick opens no span, so this comment is one, and it closes.
    _body '## Merge gates' '- open: a ` lone <!-- hidden -->'
    _scan_is 0 '2|open|a ` lone'
}

@test "#911 scan: a <!-- that Markdown shows as text hides no section" {
    local o g=('## Merge gates' '- open: a' '## Evidence' '<!-- stamped -->')
    # Indented code, a fence inside a list item, a block quote, a paragraph, an escape.
    for o in '    <!-- note' $'\t<!-- note' '> <!-- note' 'see <!-- note' '\<!-- note' 'a ` lone <!-- note'; do
        _body '# T' "$o" "${g[@]}"
        _scan_is 0 '4|open|a'
    done
    _body '1. Check:' '    ```html' '    <!-- note' '    ```' "${g[@]}"
    _scan_is 0 '6|open|a'
    # Up to three blanks in, and after a comment that closed, it does open one.
    for o in '   <!-- note' '<!-- x --> <!-- note'; do
        _body "$o" '## Merge gates' '- open: no' '-->' "${g[@]}"
        _scan_is 0 '6|open|a'
    done
}

@test "#911 scan: a fence that opens on a list item's first line" {
    local m g=('## Merge gates' '- open: a' '## Evidence' '```text' 'suite: ok' '```')
    # It closes inside the item, and the section after it is read.
    for m in '- ' '* ' '1. ' '  12)  '; do
        _body "$m"'```sh' "${m//?/ }make test" "${m//?/ }"'```' "${g[@]}"
        _scan_is 0 '5|open|a'
        _body "$m"'~~~' "${m//?/ }<!-- note" "${m//?/ }## Merge gates" '' "${m//?/ }- open: no" "${m//?/ }"'~~~' "${g[@]}"
        _scan_is 0 '8|open|a'
    done
    # The item ends at a line indented less, and its fence ends with it.
    _body '- ```sh' '  make test' '' "${g[@]}"
    _scan_is 0 '5|open|a'
    # A tab reaches the next column of four.
    _body '10. ```' $'\tcode' $'  \t```' "${g[@]}"
    _scan_is 0 '5|open|a'
    # Inline code after a marker is no fence, and five blanks after it make indented code.
    _body '- ```x``` y' "${g[@]}"
    _scan_is 0 '3|open|a'
    _body '-     ```' "${g[@]}"
    _scan_is 0 '3|open|a'
}

@test "#911 scan: a fence indented up to three blanks closes at a fence indented as much" {
    local i
    for i in '' ' ' '  ' '   '; do
        _body '- Run:' '' "$i"'```sh' "$i"'make test' "$i"'```' '' '## Merge gates' '- open: a' '## Evidence' '```' 'x' '```'
        _scan_is 0 '8|open|a'
    done
    _body '```' '    ```' '## Merge gates' '- open: no' '```'
    _scan_is 0
}

@test "#911 scan: an unclosed comment or fence returns 3 and names its first line" {
    local o k
    for o in '<!--' '```' '~~~'; do
        k=fence; [ "$o" != '<!--' ] || k=comment
        _body "$o" '## Merge gates' '- open: a'
        _scan_is 3 "1|unclosed|$k"
        _body '## Merge gates' '- open: a' '## Next' "$o" 'tail'
        _scan_is 3 '2|open|a' "4|unclosed|$k"
    done
    # The line is that of the opener still open, not of one that closed.
    _body '<!-- a' '-->' '```' '```' '<!-- b' 'tail'
    _scan_is 3 '5|unclosed|comment'
}

@test "#911 read: MG_REASON joins open, unreadable and unclosed in that order" {
    _body '## Merge gates' '- opne: x' '- open: a' '- met: m — e' '- open: b' 'prose' '- waived: w — r' '<!--'
    _reason_is "merge gate open: a; b; merge gate unreadable: - opne: x; prose $EXPECTED; merge gate unreadable: unclosed comment or fence"
    [ "$MG_OPENED" = 8 ]
    [ "${#MG_DONE[@]}" -eq 2 ]
    [ "${MG_DONE[0]}" = 'met: m — e' ]
    [ "${MG_DONE[1]}" = 'waived: w — r' ]
    # Every global is reset by the next call.
    _body '# nothing'
    _reason_is ''
    [ -z "$MG_OPENED" ]
    [ "${#MG_DONE[@]}" -eq 0 ]
}

@test "#911 read: a missing file is no gate; a directory is cannot read" {
    _reason_is ''
    [ "${#MG_DONE[@]}" -eq 0 ]
    mkdir "$F"
    _reason_is 'merge gate unreadable: cannot read mr.md'
    rmdir "$F"; ln -s "$BATS_TEST_TMPDIR/nowhere" "$F"
    _reason_is 'merge gate unreadable: cannot read mr.md'
}

@test "#911 read: control characters and blank runs" {
    _body '## Merge gates' '- open:  x  revise: y' $'- open: a\tb\x01c\x7f — → d  ' $'z  sync: y \t merged' '   revise: x'
    _reason_is "merge gate open: x revise: y; a b?c? — → d; merge gate unreadable: z sync: y merged; ␣revise: x $EXPECTED"
    [[ "$MG_REASON" != *'  '* ]]
}

@test "#911 read: more than five unreadable lines, and a long one, are cut" {
    local a119
    a119="$(printf 'a%.0s' {1..119})"
    # Byte 120 is the first of a two-byte character, which goes with its second byte.
    _body '## Merge gates' "${a119}é tail" 2 3 4 5 6 7
    _reason_is "merge gate unreadable: ${a119}…; 2; 3; 4; 5 (+2 more) $EXPECTED"
    _body '## Merge gates' "${a119}b" 2 3 4 5
    _reason_is "merge gate unreadable: ${a119}b; 2; 3; 4; 5 $EXPECTED"
    _body '## Merge gates' "- open: ${a119}${a119}"
    _reason_is "merge gate open: ${a119}${a119}"
}

@test "#911 command: exits 0, 1, 2, 3 and 4, and prints what merge_gates_scan prints" {
    local cmd="$ROOT/scripts/merge-gates.sh" d="$BATS_TEST_TMPDIR/a dir"
    mkdir "$d"
    F="$d/mr.md"
    _body '## Merge gates' '- open: a' 'bad'
    run "$cmd" "$F"
    [ "$status" -eq 0 ]
    [ "$output" = "$(merge_gates_scan "$F")" ]
    [ "$output" = $'2\topen\ta\n3\tunreadable\tbad' ]
    run "$cmd" "$d"
    [ "$status" -eq 1 ]
    run "$cmd"
    [ "$status" -eq 2 ]
    run "$cmd" "$F" extra
    [ "$status" -eq 2 ]
    printf '%s\n' '<!--' >> "$F"
    run "$cmd" "$F"
    [ "$status" -eq 3 ]
    [[ "$output" == *$'2\topen\ta'* ]]
    [[ "$output" == *'unclosed comment or fence'* ]]
    run "$cmd" "$d/none.md"
    [ "$status" -eq 4 ]
}

@test "#911 scan: one body with every rule in it" {
    _body 'Quote `<!--`.' '~~~ x' '<!--' '~~~' '### **Merge  gates** (é)' '- open: a → b' '- met: c — d' \
        $'- waived:\te\x01 — f' '- met: g - h' '#### deep' '<!-- x' '-->' '- open: z' '## End' '```' 'tail'
    _scan_is 3 '6|open|a → b' '7|met|c — d' '8|waived|e? — f' '9|unreadable|- met: g - h' \
        '10|unreadable|#### deep' '13|open|z' '15|unclosed|fence'
}

# ---- the #1125 predicate: does mr.md mention a merge gate? --------------------------
# merge_forward_gate (lib/merge-forward.sh) for forward, delta preship and rule 14. It
# reads the phrase anywhere in the text a reader sees, not only in the section.

# _gate_is <rc> [<line>]: merge_forward_gate on the directory of mr.md, under each awk.
_gate_is() {
    local rc dir n=0 path="$PATH"
    # shellcheck source=/dev/null
    . "$ROOT/scripts/lib/merge-forward.sh"
    for dir in $(_awk_dirs); do
        rc=0; n=$((n + 1)); MF_GATE_LINE=stale
        PATH="$dir:$path"
        merge_forward_gate "$BATS_TEST_TMPDIR" || rc=$?
        PATH="$path"
        [ "$rc" = "$1" ] && [ "$MF_GATE_LINE" = "${2:-}" ] \
            || { printf '%s: rc %s line [%s], want %s [%s]\n%s\n' "${dir##*/}" "$rc" "$MF_GATE_LINE" "$1" "${2:-}" "$(cat "$F" 2>&1)" >&2; return 1; }
    done
    [ "$n" -gt 0 ]
}

@test "#911 predicate: a prose mention outside the section still trips" {
    _body '# T' '' 'A Merge Gate: the Git Bash run at abc1234.' 'merge gate again'
    _gate_is 0 3
}

@test "#911 predicate: commented and fenced mentions do not trip" {
    _body '# T' '<!-- merge gate -->' 'x'
    _gate_is 1
    local pair
    for pair in '<!-- merge gate|-->' '``` merge gate|```' '~~~|~~~'; do
        _body '# T' "${pair%|*}" 'a merge gate' "${pair#*|}" 'x'
        _gate_is 1
        _body '# T' "${pair%|*}" 'a merge gate' "${pair#*|}" 'x' 'the merge gate'
        _gate_is 0 6
    done
}

@test "#911 predicate: a commented example section does not trip; the same section uncommented does" {
    _body '## Testing' '<!--' '## Merge gates' '- open: a' '-->'
    _gate_is 1
    _body '## Testing' '## Merge gates' '- open: a'
    _gate_is 0 2
}

@test "#911 predicate: a section trips in every state" {
    local g
    for g in '- open: a' '- met: a — b' '- waived: a — b'; do
        _body '# T' '## Merge  gates' "$g"
        _gate_is 0 2
    done
}

@test "#911 predicate: an unclosed comment or fence hides neither a prose mention nor a section" {
    local o m
    for o in '<!-- note' '```'; do
        for m in 'a merge gate' '## Merge gates'; do
            _body '# T' "$o" 'x' "$m" '- open: a'
            _gate_is 0 4
        done
    done
    _body '# T' '<!-- merge gate'
    _gate_is 0 2
}

@test "#911 predicate: an unclosed comment or fence with no mention is rc 1, and a closed comment's mention before it does not count" {
    local o
    for o in '<!-- note' '```'; do
        _body '# T' "$o" 'x'
        _gate_is 1
        _body '<!-- merge gate' '-->' '```' 'merge gate' '```' "$o" 'x'
        _gate_is 1
    done
}

@test "#911 predicate: a mention after a <!-- shown as text, or after a list item's fence, counts" {
    _body '# T' '    <!-- note' 'a merge gate' '<!-- x -->'
    _gate_is 0 3
    _body '- ```' '  merge gate' '  ```' 'a merge gate' '```' '```'
    _gate_is 0 4
    _body '1. Run:' '   ```' '   merge gate' '   ```' 'a merge gate' '```' '```'
    _gate_is 0 5
}

@test "#911 predicate: the shipped template mentions no merge gate" {
    cp "$ROOT/templates/mr_template.md" "$F"
    _gate_is 1
}

@test "#911 predicate: a missing mr.md and a directory are rc 2" {
    _gate_is 2
    mkdir "$F"
    _gate_is 2
}

@test "#911 predicate: one body with every rule in it" {
    _body '<!-- `<!--` merge gate' '-->' '~~~' 'merge gate' '~~~' '<!-- open' 'x' 'Merge gate é'
    _gate_is 0 8
}

# ---- templates/mr_template.md --------------------------------------------------------

@test "#911 template: the example is commented out, and uncommented it parses" {
    F="$ROOT/templates/mr_template.md"
    _scan_is 0
    sed -n '/^ *## Merge gates$/,/^-->$/p' "$F" | sed '$d; s/^ *//' > "$BATS_TEST_TMPDIR/ex.md"
    F="$BATS_TEST_TMPDIR/ex.md"
    _scan_is 0 '2|open|<what must be done or decided>' '3|met|<what was done> — <evidence>' \
        '4|waived|<what was not done> — <reason>'
}
