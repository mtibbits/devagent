# tests/lib/flake8-stub.bash - a stand-in flake8 (#1066), because the suite's hosts need not
# have the real one. Load it from a bats file that has loaded helpers/common.
# shellcheck shell=bash
. "$(dirname "${BASH_SOURCE[0]}")/hermetic-env.bash"   # idempotent (#322, #338)

# _stub_flake8_body: put a flake8 on PATH that answers --version with the real tool's
# two-line text and runs the body on stdin for any other call. Its cwd and arguments are
# left in flake8.log, and $fmt holds the --format it was given, so that a wrong one shows.
_stub_flake8_body() {
    {
        printf '#!/usr/bin/env bash\nlog=%q\n' "$DEVAGENT_TMP/flake8.log"
        cat <<'STUB'
if [ "${1:-}" = --version ]; then
    printf '7.3.0 (mccabe: 0.7.0, pycodestyle: 2.14.0, pyflakes: 3.4.0) CPython 3.12.3 on\nLinux\n'
    exit 0
fi
{ printf 'cwd=%s\n' "$PWD"; printf 'arg=%s\n' "$@"; } > "$log"
fmt='%(path)s:%(row)d:%(col)d: %(code)s %(text)s'
for a in "$@"; do case "$a" in --format=*) fmt="${a#--format=}" ;; esac; done
finding() {    # <path> <row> <col> <code and text>
    local o="$fmt"
    o="${o//'%(path)s'/"$1"}"; o="${o//'%(row)d'/"$2"}"; o="${o//'%(col)d'/"$3"}"
    o="${o//'%(code)s %(text)s'/"$4"}"
    printf '%s\n' "$o"
}
STUB
        cat
    } > "$DEVAGENT_STUB_BIN/flake8"
    chmod +x "$DEVAGENT_STUB_BIN/flake8"
}

# _stub_flake8 <exit> [<path> <row> <col> <code and text>]...
_stub_flake8() {
    local rc="$1"; shift
    { [ "$#" -eq 0 ] || printf 'finding %q %q %q %q\n' "$@"; echo "exit $rc"; } | _stub_flake8_body
}
