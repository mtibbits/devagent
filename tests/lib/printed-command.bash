# tests/lib/printed-command.bash — #944: run a command that a message told the operator to
# run, so a test proves the printed text works and not only that it is there.
# shellcheck shell=bash

# run_printed <text> <extended regex>: run the first part of <text> that matches. No match
# fails here, naming the regex, rather than running an empty command that succeeds.
run_printed() {
    local cmd; cmd="$(grep -oE -- "$2" <<<"$1" | head -1)"
    [ -n "$cmd" ] || { echo "no printed command matches: $2"; return 1; }
    echo "running: $cmd"
    bash -c "$cmd"
}
