#!/usr/bin/env bash
# scripts/analyze-shellcheck.sh — #55: the bash analyzer family for step 13.
# Diff-scoped: shellcheck --severity=warning runs once over the shell files
# changed vs baseline (working-tree endpoint, matching static_analysis_diff.py's
# deliberate choice so uncommitted review-fix edits stay visible) PLUS every
# untracked, non-ignored *.sh/*.bats/*.bash as a whole file (#591, matching that
# file's untracked scope), and a finding is NEW iff its line falls inside a changed
# hunk's new-side range — or anywhere in an untracked file — the same novelty gate
# as the C path's filter_novel(). No baseline run, no worktree.
# Report-not-fail: new findings are surfaced in the artifact, never a failure.
# A failed scan is different: any death after the artifact header is
# write-then-die, and fails step 13 loud, with no count lines. A ShellCheck status
# other than 0/1, or a failed cd into the measured tree, records the status and
# stderr (#675); every other death records `shellcheck: aborted (<stage>)` from one
# EXIT trap, and the die line names the artifact (#692). A death before the header
# writes no artifact.
#
# Scope and legs (#1066): the shell scope also holds a file with no extension whose first
# line is a `#!` for sh, bash or bats. After the main scan, a second pass reports SC2314
# over the *.bats files, and flake8 lints the *.py files. One `NEW findings:` line, written
# when every leg has finished, counts them all; each leg's section below it has a status
# line, `sc2314:` or `flake8:`. A leg with nothing to do, a shellcheck that does not report
# SC2314, and a flake8 not found on PATH are `not run (<why>)`, and the step passes; the
# last two also stand in the count line. A leg that failed is a failed scan like the main
# one: `exit=<rc>` other than 0/1, `output unreadable` or `output names a missing file`,
# and no count lines. flake8 exits 1 for findings and for its own crash, so its output is
# unreadable too when stderr holds a traceback, or when an exit of 1 brings no finding.
#
# Names and settings (#695): findings are attributed to files whatever the host's
# locale or code page, because names are read as bytes from JSON. A scan whose output
# is not a list of findings is recorded as `shellcheck: exit=<rc>, output unreadable`,
# one that names a file that is not there as `shellcheck: exit=<rc>, output names a
# missing file`; both are failed scans. A name with a control character other than a tab
# is shown in $'...' form. The scope and the changed-line ranges ignore the user's git
# diff settings, the environment (GIT_DIFF_OPTS, GIT_EXTERNAL_DIFF, GIT_*_PATHSPECS) and
# any `diff` attribute; line-ending conversion still applies, as in any git diff.
#
# Every git call is anchored to the measured tree, never the cwd (cwd resets are a
# known hazard and the origin of this issue's sibling CWD bug).
#
# The measured tree (#689) is the issue's own: its recorded worktree_path, else
# source_dir (active_tree_resolve), and a run from another checkout of the project
# refuses (active_guard_tree). worktree_stamp's three lines, taken before the scope is
# read, name it above `scope:`, which is where scripts/preship-evidence.sh stops reading.
#
# Analyzer version (#657): the artifact header's `analyzer: shellcheck <version>`
# line names the shellcheck that produced the findings — `(version unknown)` when
# `shellcheck --version` names none. Policy: the analyzer runs under the SAME
# floor as the test suite and the CI lint gate (CONTRIBUTING.md "What you need";
# the SC2314 self-tests in .githooks/pre-push and .github/workflows/shellcheck.yml).
# A floor, not a pin: versions above it can disagree on PRE-EXISTING findings
# (#550). Enforced nowhere — no runtime version gate (#657 scope): a mismatch
# surfaces only in that header line, and a below-floor or unknown stamp leaves
# the artifact's NEW-findings count unattested.
set -euo pipefail

# #695: git reads these from the environment. A pathspec one empties, shrinks or widens
# the scope; GIT_DIFF_OPTS overrides the range diff's -U0.
unset GIT_LITERAL_PATHSPECS GIT_GLOB_PATHSPECS GIT_NOGLOB_PATHSPECS GIT_ICASE_PATHSPECS \
      GIT_DIFF_OPTS

DEVAGENT_ROOT="${DEVAGENT_ROOT:-$(cd "$(dirname "$0")/.." && pwd)}"
. "$DEVAGENT_ROOT/scripts/lib/paths.sh"
. "$DEVAGENT_ROOT/scripts/lib/io.sh"
. "$DEVAGENT_ROOT/scripts/lib/config.sh"
# shellcheck source=/dev/null
. "$DEVAGENT_ROOT/scripts/lib/quarantine.sh"
. "$DEVAGENT_ROOT/scripts/lib/state.sh"
# shellcheck source=lib/utf8-locale.sh
. "$DEVAGENT_ROOT/scripts/lib/utf8-locale.sh"
. "$DEVAGENT_ROOT/scripts/lib/active.sh"
. "$DEVAGENT_ROOT/scripts/lib/worktree.sh"

project="${1:-}"
[ -n "$project" ] || die "project required"
config_is_project "$project" || die "unknown project '$project'"
quarantine_guard_marker "analyze-shellcheck" "$project" "${2:-}"

issue_arg="${2:-}"
if [ -z "$issue_arg" ]; then
    # #240: mutating steps never act on a scan-GUESSED issue (the scan tier
    # can adopt a parked issue's checklist) — pin/state only, else die.
    # (stderr NOT suppressed: an invalid pin must die loudly here, F6.)
    active_resolve_issue_src "$project" || true
    if [ -z "$ACTIVE_RESOLVED_ISSUE" ] || [ "$ACTIVE_ISSUE_RESOLVED_FROM" = "scan" ]; then
        die "no active issue and no issue arg"
    fi
    issue_arg="$ACTIVE_RESOLVED_ISSUE"
fi

issue_dir="$(issue_context_dir "$project" "$issue_arg" 2>/dev/null || true)"
[ -d "$issue_dir" ] || die "issue_dir not set or missing"

# Resolved once (#657): the binary whose version is stamped below IS the one
# that produces the findings, by construction rather than by a matching lookup.
sc_bin="$(command -v shellcheck 2>/dev/null)" \
    || die "shellcheck not found on PATH"
# A relative PATH entry answers with a relative path, which the findings run
# would re-resolve from the measured tree after its cd: no binary there, so every
# relative-PATH run would fail loud with exit=127 (#675) — and the stamped binary
# would not be the one that scans (#657). Anchor it.
case "$sc_bin" in /*) ;; */*) sc_bin="$PWD/$sc_bin" ;; esac

# #657: name the shellcheck that produces the findings — stamped in the artifact
# header below. The output is captured whole, then parsed from a here-string: no
# producer pipe exists for the early-quitting sed to SIGPIPE under pipefail.
# `|| true` plus the fallback because there is no runtime version gate: an
# unreadable version is recorded as such, and the run goes on.
sc_version_out="$("$sc_bin" --version 2>/dev/null || true)"
sc_version="$(sed -n '/^version:/{s/^version:[[:space:]]*\([^[:space:]]*\).*/\1/p;q;}' <<< "$sc_version_out")"
[ -n "$sc_version" ] || sc_version="(version unknown)"

# _flake8_resolve - setter, called once a *.py is in scope (#1066): fl_bin is the flake8 on
# PATH, anchored like sc_bin, or empty; fl_stamp is the artifact's line for it. A flake8
# that is not there does not fail the step, so the stamp says that it did not run: step 14
# copies it into the MR.
_flake8_resolve() {
    local version
    fl_stamp="analyzer: flake8 not run (not found on PATH)"
    fl_bin="$(command -v flake8 2>/dev/null)" || { fl_bin=""; return 0; }
    case "$fl_bin" in /*) ;; */*) fl_bin="$PWD/$fl_bin" ;; esac
    version="$("$fl_bin" --version 2>/dev/null || true)"
    version="${version%%[[:space:]]*}"      # the real text runs on, over two lines
    [[ "$version" =~ ^[0-9][0-9A-Za-z.+-]*$ ]] || version="(version unknown)"
    fl_stamp="analyzer: flake8 $version"
}

baseline="$(state_ctx_get "$project" baseline_sha "$issue_arg" 2>/dev/null || true)"
[ -n "$baseline" ] || baseline="$(config_get_project_field "$project" default_baseline 2>/dev/null || true)"
[ -n "$baseline" ] || die "no baseline_sha in state and no default_baseline in config"

active_tree_resolve "$project" "$issue_arg"     # #689: setter-globals; never $( … )
active_guard_tree analyze-shellcheck
tree_dir="$ACTIVE_TREE_DIR"
worktree_stamp "$tree_dir" \
    || die "cannot name the tree to analyze, '$tree_dir': $WORKTREE_STAMP_WHY (no analysis performed; step 13 left unmarked, fix the repo state and re-run)"

mkdir -p "$issue_dir/analysis"
out="$issue_dir/analysis/$(date_tag)-shellcheck.txt"

# _scope_kind <name> - a setter, never $( … ): scope_kind is `shell`, `python` or empty.
# One rule for BOTH scope producers — the diff and the untracked enumeration below
# (#591): a kind of file added to one and not the other would put a tracked file of that
# kind in scope while an untracked one silently stayed out.
# A file with no extension (no dot after the first character of its name) is shell when
# its first line is a `#!` for sh, bash or bats, itself or through env (#1066). A symlink
# is not read: git diffs a link as its target's path, so it has no lines of its own, and
# the target is scoped under its own name. A file that cannot be opened is named in the
# artifact. The status of `read` says nothing: it is 1 for an empty file too.
shebang_re='^#![[:space:]]*(([^[:space:]]*/)?env[[:space:]]+((-[^[:space:]]+|[^[:space:]=/]+=[^[:space:]]*)[[:space:]]+)*)?([^[:space:]=]*/)?(sh|bash|bats)([[:space:]]|$)'
unread_files=()
_scope_kind() {
    local line="" LC_ALL=C      # C: a byte that is no UTF-8 must not stop the match (#600)
    scope_kind=""
    case "$1" in
        *.sh|*.bats|*.bash) scope_kind=shell; return 0 ;;
        *.py) scope_kind=python; return 0 ;;
    esac
    case "${1##*/}" in ?*.*) return 0 ;; esac
    [ ! -L "$tree_dir/$1" ] || return 0
    # Not `if ! { … } < file`: bash does not invert the status of a group whose
    # redirection failed (measured on 5.2).
    if { IFS= read -r -n 256 line || true; } 2>/dev/null < "$tree_dir/$1"; then
        if [[ "$line" =~ $shebang_re ]]; then scope_kind=shell; fi
    else
        unread_files+=("$1")
        warn "analyze-shellcheck: cannot read '$1', so its first line cannot say whether it is a shell script; it is not scanned"
    fi
}

# Scope: shell and Python files changed baseline→working tree, sorted by _scope_kind
# from the full list, because no pathspec can match a first line. --diff-filter=d drops
# deletions (shellcheck on a missing path is a hard exit-2); the -f filter is
# belt-and-braces for rename halves and races.
#
# #314: `|| die` on the diff's own status, so an unresolvable baseline DIES loud
# instead of yielding an empty scope and a vacuous "0 findings" pass (the #117 class,
# in the shellcheck family devagent itself runs). `< <(...)` hides that status, so it is
# read with `wait "$!"`. Plain `git diff` (no --exit-code) exits non-zero only on
# ERROR, never merely because diffs exist, so `|| die` fires on exactly the
# bad-ref case; an empty result (no file of either kind changed) falls through to the
# legitimate empty-scope path below.
# -z on both as well (#695): without it git quotes a name that holds a non-ASCII
# byte, a quote, a backslash or a tab, and the quoted form fails the -f test and
# vanishes from scope.
mapfile -d '' -t diff_list < <(worktree_git "$tree_dir" diff --name-only -z \
                                   --diff-filter=d "$baseline" --)
wait "$!" \
    || die "git diff against baseline '$baseline' failed (unresolvable ref? — no analysis performed; step 13 left unmarked, fix the baseline and re-run)"
files=() py_files=()
for f in "${diff_list[@]}"; do
    [ -f "$tree_dir/$f" ] || continue
    _scope_kind "$f"
    case "$scope_kind" in shell) files+=("$f") ;; python) py_files+=("$f") ;; esac
done

# #591: `git diff` lists TRACKED changes only, so a brand-new *.sh that was never
# `git add`-ed produced no hunks — it never entered scope and every warning in it
# counted as pre-existing, the vacuous pass in exactly the least-reviewed file of
# the branch. Enumerate the untracked, non-ignored files too. READ-ONLY: no
# `git add`, no `git add -N`, no temp commit (staging is step 12's job).
# --exclude-standard honours .gitignore / .git/info/exclude / core.excludesFile as
# `git status` does, so ignored build output stays out; --full-name keeps the paths
# repo-root relative like --name-only's (ls-files prints CWD-relative by default).
# Same `|| die` discipline as the diff above (#314): a swallowed enumeration
# failure is an empty set, which is precisely the vacuous pass being closed here —
# record-scope.sh:66 / io.sh:76 / born-red.sh:92 run this idiom with `|| true`,
# deliberately NOT copied.
mapfile -d '' -t untracked_list < <(worktree_git "$tree_dir" ls-files --others -z \
                                        --exclude-standard --full-name --)
wait "$!" \
    || die "git ls-files in '$tree_dir' failed (no untracked enumeration performed; step 13 left unmarked, fix the repo state and re-run)"
untracked=() py_untracked=()
declare -A is_untracked=()
for f in "${untracked_list[@]}"; do
    [ -f "$tree_dir/$f" ] || continue
    _scope_kind "$f"
    case "$scope_kind" in
        shell) untracked+=("$f") ;;
        python) py_untracked+=("$f") ;;
        *) continue ;;
    esac
    is_untracked["$f"]=1
done
files+=("${untracked[@]}")
py_files+=("${py_untracked[@]}")
bats_files=()
for f in "${files[@]}"; do
    case "$f" in *.bats) bats_files+=("$f") ;; esac
done
fl_bin="" fl_stamp=""
[ "${#py_files[@]}" -eq 0 ] || _flake8_resolve

# #692: from here on the artifact exists, so a death has to leave its mark in it. The
# stage names what was running; it is empty when nothing is owed: a finished scan, or a
# failure the arms below have already recorded. Marker first, the rest is best effort.
# sc_err is set before the trap is, because the empty-scope exit runs it under set -u.
scan_stage="header" sc_err=""
_scan_exit() {
    local rc=$?
    set +e
    if [ -n "$scan_stage" ]; then
        [ "$rc" -ne 0 ] || rc=1
        # The newline first: a write cut short inside a line must not swallow the marker.
        printf '\n%s\n' "shellcheck: aborted ($scan_stage)" >> "$out"
        info "shellcheck scan ABORTED at '$scan_stage' (exit=$rc) → $out (the scan is unfinished, whatever counts it holds; step 13 left unmarked — fix the error printed above and re-run /devagent:analyze; to skip the analyzer for a project, set analyze = \"none\")"
    fi
    [ -z "$sc_err" ] || rm -f "$sc_err"
    exit "$rc"
}
# _scan_recorded - nothing more is owed. The artifact is the record, so a failed copy of
# it to stdout is not a failure (#692).
_scan_recorded() { scan_stage=""; cat "$out" || true; }
trap _scan_exit EXIT

# _shown <name> - set $shown to the name as the artifact prints it: as it is, or in
# $'...' form when it holds a control character other than a tab: a line break could split
# or forge a line, and the artifact is printed to the terminal (#695).
_shown() {
    shown="$1"
    case "${1//$'\t'/}" in *[[:cntrl:]]*) printf -v shown '%q' "$1" ;; esac
}

{
    echo "=== shellcheck (diff-scoped + untracked) ==="
    echo "date: $(date_tag)"
    echo "baseline: $baseline"
    echo "analyzer: shellcheck $sc_version"
    [ -z "$fl_stamp" ] || echo "$fl_stamp"
    printf '%s\n' "$WORKTREE_STAMP"   # #689: above scope:, out of reach of names and findings
    echo "scope: ${#files[@]} file(s)"
    for f in "${files[@]}"; do _shown "$f"; printf '  %s\n' "$shown"; done
    # #591: printed only when non-empty, so a tracked-only run's artifact differs
    # from the pre-#591 shape only by the `analyzer:` line (#657), the stamp lines
    # (#689) and the `shellcheck: exit=<rc>` line (#675) below. This line IS the shell family's
    # artifact-visible notice (the twin of static_analysis_diff.py's
    # `Untracked files (whole-file scope):` progress line) and
    # tests/analyze-shellcheck.bats pins it exactly — one line, space-joined, no
    # trailing space.
    if [ "${#untracked[@]}" -gt 0 ]; then
        printf 'untracked (whole-file scope):'
        for f in "${untracked[@]}"; do _shown "$f"; printf ' %s' "$shown"; done
        echo
    fi
} > "$out"

# _unread_line - name the files _scope_kind could not open; nothing when there is none.
_unread_line() {
    [ "${#unread_files[@]}" -gt 0 ] || return 0
    printf 'not read (no extension, first line unreadable):'
    for f in "${unread_files[@]}"; do _shown "$f"; printf ' %s' "$shown"; done
    echo
}

# The SC2314 and Python legs (#1066) run after the main scan and before any count is
# written. Each adds its lines to $sections, which follow the counts, and its findings to
# the same arrays, so that one `NEW findings:` line speaks for every leg and none is written over a leg that
# failed. No line of $sections may start like one that scripts/preship-evidence.sh reads
# (`shellcheck:`, `analyzer:`, `scope:`, `NEW findings:`).
sections="" not_checked=""

# _run_tool <program> <arg>... - run it in the measured tree; sets run_out and run_rc, and
# leaves its stderr in $sc_err. The reserved $cd_failed says that it never ran.
cd_failed=125   # free: ShellCheck exits 0-4; bash's exec failures 126/127; signals 128+n
_run_tool() {
    run_rc=0
    run_out="$(exec 2>"$sc_err"
               cd "$tree_dir" || exit "$cd_failed"
               export LC_ALL="${UTF8_LOCALE:-C}"
               "$@")" || run_rc=$?
}

# _read_hits <python program> <arg>... - give run_out to a reader that writes NAME, LINE and
# TEXT per finding, NUL-terminated; sets render_rc and adds the findings. A finding already
# held is not added again: two passes may report the same one.
hit_line=() hit_text=()
declare -A hits_of=()     # name -> its indexes into the two arrays above
declare -A held=()
_read_hits() {
    local -a fields
    local i key
    render_rc=0
    mapfile -d '' -t fields < <(cd "$tree_dir" && python3 -I -c "$@" <<< "$run_out" 2>> "$sc_err")
    wait "$!" || render_rc=$?
    for ((i = 0; i < ${#fields[@]}; i += 3)); do
        _shown "${fields[i]}"
        key="$shown:${fields[i + 1]}:${fields[i + 2]}"
        [ -z "${held["$key"]:-}" ] || continue
        held["$key"]=1
        hits_of["${fields[i]}"]+=" ${#hit_line[@]}"
        hit_line+=("${fields[i + 1]}")
        hit_text+=("$key")
    done
}

# _classify - what run_rc and render_rc say of a scan: sets scan_status and scan_why, which
# is empty for a completed one. Completed is a status of 0 or 1 AND output that could be
# read (#695). The preship reader accepts only a bare `exit=0` or `exit=1` after
# `shellcheck:`, so the words after it refuse.
_classify() {
    scan_status="exit=$run_rc" scan_why=""
    case "$run_rc:$render_rc" in
        0:0|1:0) ;;
        0:4|1:4) scan_status+=", output names a missing file"; scan_why=missing ;;
        0:*|1:*) scan_status+=", output unreadable"; scan_why=unreadable ;;
        *) scan_why=failed ;;
    esac
}

# _leg_failed <tool> <status> <remedy> - a leg after the main scan failed: write the sections
# so far, then its output and stderr, and die with no count written. The tool's text is
# indented, so that no line of it reads as a count or a status.
_leg_failed() {
    {
        printf '%s' "$sections"
        _unread_line
        { [ -z "$run_out" ] || printf '%s\n' "$run_out"; cat "$sc_err"; } \
            | LC_ALL=C tr -d '\036' | LC_ALL=C sed 's/^/  /'
    } >> "$out"
    _scan_recorded
    die "$1 scan FAILED ($2) → $out (no findings counted; step 13 left unmarked — $3)"
}

sc2314_fix="fix what its stderr in the artifact names, or re-run /devagent:analyze once the tree settles; to skip the analyzer for a project, set analyze = \"none\""
# CI and .githooks/pre-push fail on SC2314 in tests/*.bats. It is a style-level note, so the
# main scan at --severity=warning never reports it.
_sc2314_leg() {
    sections+="=== SC2314 (*.bats, shellcheck -S style -i SC2314) ==="$'\n'
    if [ "${#bats_files[@]}" -eq 0 ]; then
        sections+="sc2314: not run (no *.bats changed)"$'\n'
        return 0
    fi
    # Can this shellcheck report it at all? A test of the capability, not of the version, as
    # in CI's job. --norc: a project that disables SC2314 must not read as an old shellcheck.
    # Status 3 and 4 mean an option this one does not know.
    scan_stage="SC2314 self-test"
    _run_tool "$sc_bin" --norc -s bats -S style -i SC2314 -f json - <<< '@test t { ! grep -q x /dev/null; }'
    case "$run_rc" in
        "$cd_failed")
            sections+="sc2314: not run (cd into the measured tree failed)"$'\n'
            _leg_failed SC2314 "cd into '$tree_dir' failed" "$sc2314_fix" ;;
        0|1|3|4)
            if [[ "$run_out" != *'"code":2314'* ]]; then
                sections+="sc2314: not run (this shellcheck does not report SC2314; self-test exit=$run_rc)"$'\n'
                not_checked+="; SC2314 not checked"
                return 0
            fi ;;
        *)
            sections+="sc2314: self-test exit=$run_rc"$'\n'
            _leg_failed SC2314 "self-test exit=$run_rc" "$sc2314_fix" ;;
    esac
    scan_stage="SC2314 pass"
    _run_tool "$sc_bin" -S style -i SC2314 -f json -- "${bats_files[@]}"
    if [ "$run_rc" -eq "$cd_failed" ]; then
        sections+="sc2314: not run (cd into the measured tree failed)"$'\n'
        _leg_failed SC2314 "cd into '$tree_dir' failed" "$sc2314_fix"
    fi
    _read_hits "$scan_render" "$run_rc" 2314
    _classify
    sections+="sc2314: $scan_status"$'\n'
    [ -z "$scan_why" ] || _leg_failed SC2314 "$scan_status" "$sc2314_fix"
    cat "$sc_err" >&2
}

# py_render reads flake8's output on stdin, with the measured tree as its cwd. Its arguments
# are flake8's status and the names flake8 was given. $fl_format starts every finding with a
# record separator, so a name may hold a colon or a line break, and what the project's own
# settings add between findings (count, statistics, show-source) is passed over. It writes
# what scan_render writes, and nothing until it has checked every record.
#   exit 3: a record that cannot be read, or status 1 with no finding at all
#   exit 4: a finding in a file that is not there or cannot be read (flake8's E902 at line 0,
#           which no changed line would ever match)
fl_format=$'\036''%(path)s:%(row)d:%(col)d: %(code)s %(text)s'
# shellcheck disable=SC2016  # Python text, not shell
py_render='
import os, re, sys

def stop(code, text):
    sys.stderr.write("flake8 output: " + text + "\n")
    sys.exit(code)

status = int(sys.argv[1])
names = sorted((os.fsencode(n) for n in sys.argv[2:]), key=len, reverse=True)
records = sys.stdin.buffer.read().split(b"\036")[1:]
if status > 1:
    sys.exit(0)
if status == 1 and not records:
    stop(3, "exit 1 with no finding in it: the scan died, or a setting of the project"
            " (quiet, output-file) hides the findings")
out = []
for record in records:
    for name in names:
        rest = record[len(name):]
        m = record.startswith(name) and re.match(rb":(\d+):(\d+: (\S+)[^\r\n]*)", rest)
        if m:
            break
    else:
        stop(3, "not a finding in a scanned file: " + ascii(record)[1:])
    line, text, code = m.groups()
    if (code == b"E902" and int(line) == 0) or not os.access(name, os.R_OK):
        stop(4, "names a file that is not there or cannot be read: " + ascii(name)[1:])
    out += [name, line, text]
sys.stdout.buffer.write(b"".join(field + b"\0" for field in out))
'
fl_fix="fix what flake8's stderr in the artifact names (a bad value in the project's flake8 settings, a file name that is not UTF-8); if it names nothing, take \`quiet\` or \`output-file\` out of those settings, because they hide the findings; if a file is missing, re-run /devagent:analyze once the tree settles; or take flake8 off PATH, which skips the Python leg and is recorded as such"
_python_leg() {
    sections+="=== Python (flake8 --max-line-length=90) ==="$'\n'
    if [ "${#py_files[@]}" -eq 0 ]; then
        sections+="flake8: not run (no *.py changed)"$'\n'
        return 0
    fi
    sections+="python scope: ${#py_files[@]} file(s)"$'\n'
    for f in "${py_files[@]}"; do _shown "$f"; sections+="  $shown"$'\n'; done
    if [ "${#py_untracked[@]}" -gt 0 ]; then
        sections+="untracked python (whole-file scope):"
        for f in "${py_untracked[@]}"; do _shown "$f"; sections+=" $shown"; done
        sections+=$'\n'
    fi
    if [ -z "$fl_bin" ]; then
        sections+="flake8: not run (flake8 not found on PATH)"$'\n'
        not_checked+="; Python not linted: flake8 not found on PATH"
        return 0
    fi
    # The project's own flake8 settings apply, except the two given here.
    scan_stage="flake8"
    _run_tool "$fl_bin" --max-line-length=90 --format="$fl_format" -- "${py_files[@]}"
    if [ "$run_rc" -eq "$cd_failed" ]; then
        sections+="flake8: not run (cd into the measured tree failed)"$'\n'
        _leg_failed flake8 "cd into '$tree_dir' failed" "$fl_fix"
    fi
    _read_hits "$py_render" "$run_rc" "${py_files[@]}"
    # flake8 exits 1 for findings and for its own crash, after which the findings it did
    # print are only part of them.
    if [ "$render_rc" -eq 0 ] && grep -q '^Traceback (most recent call last):' "$sc_err"; then
        render_rc=3
    fi
    _classify
    sections+="flake8: $scan_status"$'\n'
    [ -z "$scan_why" ] || _leg_failed flake8 "$scan_status" "$fl_fix"
    cat "$sc_err" >&2
}

if [ "${#files[@]}" -eq 0 ] && [ "${#py_files[@]}" -eq 0 ]; then
    _sc2314_leg
    _python_leg
    counts="$(echo "NEW findings: 0 (empty scope)"; printf '%s' "$sections"; _unread_line)"
    printf '%s\n' "$counts" >> "$out"
    _scan_recorded
    exit 0
fi

# The scan: every finding at severity=warning, from one call. One, because shellcheck
# follows a `source` only into files of the same call.
# #675: its status is classified, never swallowed. 0/1 mean the scan completed (1 means
# findings: data here, not failure); anything else, or the reserved 125 for a failed cd,
# is a failed scan: write-then-die, no counts. `--` keeps option-shaped names (`-x.sh`,
# `--rcfile=rc.sh`) from being parsed as options.
# #695: -f json, because it writes a name's bytes where -f gcc writes text in the
# host's encoding, and dies on a name that encoding lacks. Not json1: under `-a` its
# repeated findings carry wrong columns. The call still gets a UTF-8 locale where the
# host has one: without it, a `source` of a non-ASCII path is not followed. Failing that
# it gets C, never the host's own: in a latin-1 locale a name's bytes cannot be recovered.
#
# scan_render reads that document on stdin, with the measured tree as its cwd, and writes
# NAME, LINE and `COL: LEVEL: MESSAGE [SCnnnn]` per finding, NUL-terminated: gcc's line in
# three parts. It writes nothing until it has checked the whole document.
#   exit 3: not a list of findings (cut off, or another format from SHELLCHECK_OPTS)
#   exit 4: a finding names a file that is not there, so the names cannot be trusted
# Its first argument is the scan's own status: above 1, the scan's stderr is the story. A
# second one is the only code to keep.
# shellcheck disable=SC2016  # Python text, not shell
scan_render='
import json, os, sys

def why(text):
    if int(sys.argv[1]) <= 1:
        sys.stderr.write("scan output " + text + "\n")

# Under the C locale a name arrives with each byte above 0x7F as a lone surrogate.
def raw(text):
    return text.encode("utf-8", "surrogateescape")

files = {}
def lines_of(name):
    if name not in files:
        with open(name, "rb") as f:
            text = f.read().decode("utf-8", "surrogateescape")   # a bad byte is one character
        files[name] = text.split("\n")
        if files[name][-1] == "":
            files[name].pop()
    return files[name]

# -f json counts a tab to the next multiple of 8; gcc lines count it as one character.
# A column past the end of the line keeps its distance from it.
def real_column(name, line, column):
    lines = lines_of(name)
    if not 0 < line <= len(lines):
        return column
    seen = at = 0
    for ch in lines[line - 1]:
        if at >= column:
            break
        seen += 1
        at += 8 - at % 8 if ch == "\t" else 1
    return seen + max(0, column - at)

try:
    found = json.loads(sys.stdin.buffer.read().decode("utf-8", "surrogatepass"))
    if type(found) is not list:
        raise TypeError("not a list")
    done, out = set(), []
    for c in found:
        if len(sys.argv) > 2 and c["code"] != int(sys.argv[2]):
            continue
        key = tuple(c[k] for k in ("file", "line", "column", "level", "code", "message"))
        if key in done:
            continue
        done.add(key)
        name, line, column, level, code, message = key
        name = raw(name)
        if not os.path.exists(name):
            why("names a file that is not there: " + ascii(name)[1:])
            sys.exit(4)
        text = "%d: %s: %s [SC%d]" % (
            real_column(name, line, column), level, message.replace("\n", ""), code)
        out += [name, b"%d" % line, raw(text)]
    sys.stdout.buffer.write(b"".join(field + b"\0" for field in out))
except Exception as e:
    why("is not a list of findings (" + type(e).__name__ + ")")
    sys.exit(3)
'
scan_stage="mktemp"
sc_err="$(mktemp)"
scan_stage="scan"
utf8_locale_resolve || true
if [ "${#files[@]}" -gt 0 ]; then
    _run_tool "$sc_bin" --severity=warning -f json -- "${files[@]}"
    if [ "$run_rc" -eq "$cd_failed" ]; then
        {
            echo "shellcheck: not run (cd into the measured tree failed)"
            cat "$sc_err"
        } >> "$out"
        _scan_recorded
        die "shellcheck scan not run: cd into '$tree_dir' failed → $out (no findings counted; step 13 left unmarked — fix that tree and re-run /devagent:analyze)"
    fi
    _read_hits "$scan_render" "$run_rc"
    _classify
    case "$scan_why" in
        "")
            echo "shellcheck: $scan_status" >> "$out"
            cat "$sc_err" >&2
            ;;
        failed)
            sc_fix="fix what shellcheck's stderr in the artifact names, e.g. a bad SHELLCHECK_OPTS, an unreadable or vanished file (on a shared checkout, often another session's uncommitted script: re-run once it settles), a missing binary, and re-run /devagent:analyze"
            ;;
        missing)
            sc_fix="a file vanished during the scan, or its name was not reported as it is on disk: re-run /devagent:analyze once the tree settles"
            ;;
        unreadable)
            sc_fix="drop any -f from SHELLCHECK_OPTS; if shellcheck stopped on a file name it could not print, run under a UTF-8 locale (locale -a lists them; on Windows, try chcp.com 65001); then re-run /devagent:analyze"
            ;;
    esac
    if [ -n "$scan_why" ]; then
        {
            echo "shellcheck: $scan_status"
            if [ "$render_rc" -ne 0 ] && [ -n "$run_out" ]; then
                printf '%s\n' "$run_out"
            elif [ "${#hit_text[@]}" -gt 0 ]; then
                printf '%s\n' "${hit_text[@]}"
            fi
            cat "$sc_err"
        } >> "$out"
        _scan_recorded
        die "shellcheck scan FAILED ($scan_status) → $out (no findings counted; step 13 left unmarked — $sc_fix; to skip the analyzer for a project, set analyze = \"none\")"
    fi
fi

_sc2314_leg
_python_leg

scan_stage="git diff -U0"
# New-side hunk ranges per file ("start end" pairs) from a -U0 diff; a finding
# is NEW iff its line falls in one of its file's ranges (filter_novel semantics).
# #695: diff-index is `git diff <baseline>` without the user's diff settings, which can
# drop or move a hunk. The flags cover what plumbing still reads: a `-diff` attribute
# (--text), diff.indentHeuristic, and the algorithm of a `diff=<driver>` attribute.
# :(literal) stops a name from being read as a pattern that matches other files.
new_hits=()
for f in "${files[@]}" "${py_files[@]}"; do
    file_hits="${hits_of["$f"]:-}"     # indexes, unquoted below on purpose
    [ -n "$file_hits" ] || continue
    if [[ -n "${is_untracked[$f]:-}" ]]; then
        # #591: an untracked file has NO hunks — `git diff -U0 <baseline> -- <path>`
        # prints nothing for a path git does not track (measured), so the range
        # block below would leave $ranges empty and `continue` past it. Every line
        # of it is new, so every finding in it is NEW — the shell twin of
        # static_analysis_diff.py's whole-file range. Keyed on UNTRACKEDNESS, never
        # on "no hunks": a tracked file whose only hunks are pure deletions must
        # keep its empty range, or tool.sh's baseline SC2164 would be re-reported
        # as NEW.
        for h in $file_hits; do new_hits+=("${hit_text[h]}"); done
        continue
    fi
    # The count-0 skip must be an `if` — a `[ ... ] &&` tail on the LAST hunk
    # (pure deletion, `+c,0`) would exit the $() nonzero and set -e kills us.
    ranges="$(worktree_git "$tree_dir" diff-index -p -U0 --text --indent-heuristic \
                  --diff-algorithm=default "$baseline" -- ":(literal)$f" \
        | sed -n 's/^@@ -[0-9,]* +\([0-9][0-9,]*\) @@.*/\1/p' \
        | while IFS=, read -r start count; do
              count="${count:-1}"
              if [ "$count" -gt 0 ]; then
                  echo "$start $((start + count - 1))"
              fi
          done)"
    [ -n "$ranges" ] || continue
    for h in $file_hits; do
        while read -r start end; do
            if [ "${hit_line[h]}" -ge "$start" ] && [ "${hit_line[h]}" -le "$end" ]; then
                new_hits+=("${hit_text[h]}")
                break
            fi
        done <<< "$ranges"
    done
done

scan_stage="count lines"
total_count="${#hit_text[@]}"
new_count="${#new_hits[@]}"

# #692: composed first, then written at once, so a signal cannot leave `NEW findings:`
# in the artifact without the findings under it.
counts="$(
    echo "total findings in scoped files: $total_count"
    echo "NEW findings: $new_count (on changed lines vs baseline, or anywhere in an untracked file$not_checked)"
    if [ "$new_count" -gt 0 ]; then
        printf '%s\n' "${new_hits[@]}"
        echo "-- review before the commit gate"
    fi
    printf '%s' "$sections"
    _unread_line
)"
printf '%s\n' "$counts" >> "$out"
_scan_recorded
