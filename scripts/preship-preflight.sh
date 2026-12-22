#!/usr/bin/env bash
# scripts/preship-preflight.sh — #1122. The main-session preflight of /devagent:preship
# (commands/preship.md "Preflight (between 2 and 2a)"), as ONE script so every call the
# session makes is `bash "${CLAUDE_PLUGIN_ROOT}/scripts/…"`, inside the plugin's
# allowed-tools grant (#548/#584): no compound shell, and no script stderr or mr.md text
# typed into a command line. It holds the evidence stop, the claims runs and their cap,
# the prior-decision lookup and the seven log spellings; the session keeps the judgment
# (the three correction rules) and the mr.md edits.
#
#   usage: preship-preflight.sh <subcommand> <project> <Issue-N> <issue-dir> [args]
#     evidence          preship-evidence.sh <project> <Issue-N> --attestable-exit, and a
#                       fresh preflight (the run count resets). Exit 0 or 4: continue (on 4
#                       only attestations are absent; the verifier attests). 9, 10 or 11:
#                       quarantine, passed through. Any other exit STOPS the step: an older
#                       preship.md moves to analysis/<date>-<HHMMSS>-preship-superseded.md
#                       (logged), and checklist-stuck.sh marks the step [!] with
#                       "preship: evidence preflight: <first failure line>". Exits the
#                       checker's code; prints "evidence rc=<rc>".
#     claims            one run of claims-check.sh <project> <Issue-N>, at most three per
#                       preflight (a fourth exits 2). Prints its output and
#                       "claims run <n> of 3, rc=<rc>"; exits its code.
#     prior <L>         exit 0 (printing the entry) when the log holds
#                       "claims: mr.md:<L> left as written: '<text>'" with <text> equal to
#                       line <L> now (truncated as logged); else exit 1.
#     save <L>          keep line <L> of mr.md, before an edit, for log corrected/named-commit.
#     supersede         (#1240) move an existing preship.md to
#                       analysis/<date>-<HHMMSS>-preship-superseded.md, the evidence stop's
#                       mover, so the prior report is kept. Takes no args. No preship.md:
#                       prints "supersede: no preship.md", exit 0, logs nothing. Moved: logs
#                       "preflight: moved preship.md to <rel>", prints "supersede: moved
#                       preship.md to <rel>". The destination exists: exit 1, nothing moved.
#                       DEVAGENT_TIME_OVERRIDE (HHMMSS) freezes the time, as
#                       DEVAGENT_DATE_OVERRIDE freezes the date.
#     reports           (#930) print "review: <path> [<path> ...]|none" and the same for
#                       redmr: each step's chain since its last full run, highest last, as
#                       preship_report_chain finds it (its last is the highest run of the
#                       latest date; a legacy name stands alone). Takes no args, exit 0,
#                       and writes nothing: it runs before the state dir is made.
#     mode              (#1241) decide how this run verifies the pinned head: by its delta
#                       from verified_head, or in full. Takes no args. Prints "delta" then
#                       "report <issue-dir-relative path of the bound report>", or the one
#                       line "full <reason>"; exit 0 for both, or the log writer's code with
#                       nothing printed when the log line cannot be written. It first removes
#                       any <issue-dir>/.preship-delta it can; on delta it writes that file
#                       (version 1, scripts/lib/preship-delta.sh, which also holds the
#                       conditions and the reasons) through a temp file and one mv, before it
#                       prints. Logs
#                       one line: "mode delta (from <vh7>, <N> paths, <K> carriable, base
#                       verified_head|merge of <b7>)" or "mode full (<reason>)". A condition
#                       it cannot check is full, never delta. Like reports, it runs before
#                       the state dir is made.
#     delta-check       (#1241) the post-check of a delta run: judge the preship.md the
#                       verifier wrote against the bound report and the .preship-delta
#                       that mode left (the rules and the reasons: scripts/lib/
#                       preship-delta-check.py). Takes no args. Like mode, it runs before
#                       the state dir is made. Each exit below removes .preship-delta; the
#                       argument checks every subcommand shares come first and leave it.
#                         0  accepted: logs and prints "delta carried <c>/<n> criteria,
#                            <f>/<m> findings"; preship.md stays.
#                         3  refused: moves preship.md to analysis/rejected/
#                            <date>-preship-delta-refused<N>.md (N the next free number),
#                            logs "mode full (delta-check: <reason>)", then prints
#                            "delta-check: refused: <reason>". The command falls back to
#                            one full dispatch. Whatever it could not read or run (git,
#                            python3) is a refusal too, "could not check: <why>".
#                         2  usage, or no .preship-delta, or no preship.md.
#                         1  the refused artifact could not be moved, or the log line could
#                            not be written (stderr says which); nothing is logged or printed.
#     log <kind> [<L>]  append the one spelling for <kind> through checklist-log.sh:
#                       corrected <L> | named-commit <L> | left-as-written <L> (the reason is
#                       the first line of <issue-dir>/.preflight-reason, which the session
#                       writes with its Write tool and this removes once logged; else of
#                       stdin) | unresolved <L> | could-not-run | preflight (then the
#                       preflight's state and any leftover reason file are removed).
# "First failure line" = stderr's first "  - " entry (plus "(+N more)"), else its first
# non-empty line, else "(no stderr)". Logged mr.md lines are truncated to 200 characters
# plus "…". Every CR is dropped from what is logged (an mr.md line, the reason, the first
# stderr line, the summary line): checklist-log.sh refuses a CR (#965), and `prior` and
# `save` read mr.md through the same _line, so they agree with the log.
# Exits 2 on usage. Never runs run-suite.sh or the Evidence stamper.
# State between calls (the run count, the last exits, the last claims output, saved lines)
# lives in ${TMPDIR:-/tmp}/devagent-preflight-<uid>/<project>/<Issue-N>, mode 700, refused
# when another user owns it.
set -euo pipefail

DEVAGENT_ROOT="${DEVAGENT_ROOT:-$(cd "$(dirname "$0")/.." && pwd)}"
SCRIPTS="$(cd "$(dirname "$0")" && pwd)"
# shellcheck source=lib/paths.sh
. "$DEVAGENT_ROOT/scripts/lib/paths.sh"
# shellcheck source=lib/io.sh
. "$DEVAGENT_ROOT/scripts/lib/io.sh"
# shellcheck source=/dev/null
. "$DEVAGENT_ROOT/scripts/lib/quarantine.sh"
# shellcheck source=lib/history.sh
. "$DEVAGENT_ROOT/scripts/lib/history.sh"
# shellcheck source=lib/utf8-locale.sh
. "$DEVAGENT_ROOT/scripts/lib/utf8-locale.sh"

usage="usage: preship-preflight.sh <subcommand> <project> <Issue-N> <issue-dir> [args], where <subcommand> [args] is evidence | claims | prior <L> | save <L> | log <kind> [<L>] | reports | mode | delta-check | supersede"
_usage() { printf 'preship-preflight: %s\n%s\n' "$1" "$usage" >&2; exit 2; }

# `log <kind> <project> …` is read like `log <project> … <kind>`: the doc's `… log corrected <L>`
# shorthand reads both ways (two of three eval subjects wrote the kind first).
_kind_first=""
if [ "${1:-}" = log ]; then
  case "${2:-}" in corrected|named-commit|left-as-written|unresolved|could-not-run|preflight) _kind_first="$2"; set -- log "${@:3}" ;; esac
fi
[ "$#" -ge 4 ] || _usage "expected <subcommand> <project> <Issue-N> <issue-dir>"
sub="$1"; project="$2"; issue="$3"; issue_dir="${4%/}"; shift 4
[ -z "$_kind_first" ] || set -- "$_kind_first" "$@"
case "$issue" in ''|*[!A-Za-z0-9_-]*) _usage "'$issue' is not an issue id" ;; esac
case "$project" in ''|.|..|*[!A-Za-z0-9_.-]*) _usage "'$project' is not a project name" ;; esac
[ "$(basename -- "$issue_dir")" = "$issue" ] || _usage "issue dir '$issue_dir' is not $issue's"
[ -f "$issue_dir/checklist.md" ] || _usage "no checklist.md in '$issue_dir'"
quarantine_guard_dir "preship-preflight" "$issue_dir"
mr="$issue_dir/mr.md"

_line_arg() { case "${1:-}" in ''|*[!0-9]*|0*) _usage "a line number is required, got '${1:-}'" ;; esac; }
# _t <text> - the text, or its first 200 characters plus "…". Characters under a UTF-8
# locale whatever the session's, so a cut never splits one and `prior` matches across
# sessions (bytes only when the host has no UTF-8 locale).
utf8_locale_resolve || true
_t() {
  local LC_ALL="${UTF8_LOCALE:-${LC_ALL:-}}"
  if [ "${#1}" -gt 200 ]; then printf '%s…' "${1:0:200}"; else printf '%s' "$1"; fi
}
# _line <L> - LINE: line <L> of mr.md, every CR dropped ("" past the end).
_line() {
  local i=0 l
  LINE=""
  while IFS= read -r l || [ -n "$l" ]; do
    i=$((i + 1))
    if [ "$i" -eq "$1" ]; then LINE="${l//$'\r'/}"; return 0; fi
  done < "$mr"
}
# _first <file> - FIRST: the file's first non-empty line ("" when none, or no file), every
# CR dropped before the test: checklist-log.sh refuses a CR (#965), and a CRLF file's blank
# line is a bare CR.
_first() {
  local l
  FIRST=""
  [ -f "$1" ] || return 0
  while IFS= read -r l || [ -n "$l" ]; do
    l="${l//$'\r'/}"
    if [ -n "$l" ]; then FIRST="$l"; return 0; fi
  done < "$1"
}
_log() { bash "$SCRIPTS/checklist-log.sh" "$issue_dir" preship "$1"; }

# reports (#930) reads two names and writes nothing, not even the state dir.
if [ "$sub" = reports ]; then
  [ "$#" -eq 0 ] || _usage "reports takes no arguments"
  # shellcheck source=lib/preship-report.sh
  . "$DEVAGENT_ROOT/scripts/lib/preship-report.sh"
  for _s in review redmr; do
    _p=$(preship_report_chain "$issue_dir" "$_s") || _p=none
    printf '%s: %s\n' "$_s" "$_p"
  done
  exit 0
fi

# mode (#1241) reads the issue's state and tree and writes .preship-delta and one log
# line (git's trial merge also adds loose objects to the tree's repository). Its libs are
# sourced here alone: no other subcommand needs them.
if [ "$sub" = mode ]; then
  [ "$#" -eq 0 ] || _usage "mode takes no arguments"
  # shellcheck source=lib/config.sh
  . "$DEVAGENT_ROOT/scripts/lib/config.sh"
  # shellcheck source=lib/state.sh
  . "$DEVAGENT_ROOT/scripts/lib/state.sh"
  # shellcheck source=lib/active.sh
  . "$DEVAGENT_ROOT/scripts/lib/active.sh"
  # shellcheck source=lib/merge-forward.sh
  . "$DEVAGENT_ROOT/scripts/lib/merge-forward.sh"
  # shellcheck source=lib/preship-report.sh
  . "$DEVAGENT_ROOT/scripts/lib/preship-report.sh"
  # shellcheck source=lib/preship-delta.sh
  . "$DEVAGENT_ROOT/scripts/lib/preship-delta.sh"
  : "${DEVAGENT_GIT:=git}"
  rm -f -- "$issue_dir/.preship-delta" 2>/dev/null || true
  preship_delta_mode "$project" "$issue" "$issue_dir" "$SCRIPTS" || true   # setter-globals; never $( … )
  if [ "$PRESHIP_DELTA_MODE" = delta ]; then
    # The file is written; a log line that cannot be is no delta run.
    _log "mode delta ($PRESHIP_DELTA_SUMMARY)" || { _rc=$?; rm -f -- "$issue_dir/.preship-delta"; exit "$_rc"; }
    printf 'delta\nreport %s\n' "$PRESHIP_DELTA_REPORT"
  else
    _log "mode full ($PRESHIP_DELTA_REASON)"
    printf 'full %s\n' "$PRESHIP_DELTA_REASON"
  fi
  exit 0
fi

# delta-check (#1241) reads .preship-delta, the artifact and the bound report; it writes
# one log line and, on a refusal, moves the artifact. No exit of this branch leaves
# .preship-delta; the shared argument checks above run before it and leave the file.
if [ "$sub" = delta-check ]; then
  _stored="$issue_dir/.preship-delta"
  trap 'rm -f -- "$_stored" 2>/dev/null || true' EXIT
  [ "$#" -eq 0 ] || _usage "delta-check takes no arguments"
  [ -f "$_stored" ] || _usage "delta-check: no .preship-delta in '$issue_dir'"
  [ -f "$issue_dir/preship.md" ] || _usage "delta-check: no preship.md in '$issue_dir'"
  # shellcheck source=lib/config.sh
  . "$DEVAGENT_ROOT/scripts/lib/config.sh"
  # shellcheck source=lib/state.sh
  . "$DEVAGENT_ROOT/scripts/lib/state.sh"
  # shellcheck source=lib/active.sh
  . "$DEVAGENT_ROOT/scripts/lib/active.sh"
  # shellcheck source=lib/preship-report.sh
  . "$DEVAGENT_ROOT/scripts/lib/preship-report.sh"
  # shellcheck source=lib/preship-delta.sh
  . "$DEVAGENT_ROOT/scripts/lib/preship-delta.sh"
  : "${DEVAGENT_GIT:=git}"
  preship_delta_check "$project" "$issue" "$issue_dir" || true   # setter-globals; never $( … )
  [ -z "$PRESHIP_DELTA_CHECK_ERR" ] || printf 'preship-preflight: delta-check: %s\n' "$PRESHIP_DELTA_CHECK_ERR" >&2
  if [ "$PRESHIP_DELTA_CHECK" = accepted ]; then
    _log "$PRESHIP_DELTA_CHECK_LINE" || exit 1   # the logger says why; an unlogged acceptance is none
    printf '%s\n' "$PRESHIP_DELTA_CHECK_LINE"
    exit 0
  fi
  # Refused. The move and the log line come before the print: a caller that reads
  # "refused" finds the artifact archived and the fallback already on the log.
  if ! preship_delta_archive "$issue_dir" "$(date_tag)"; then
    printf 'preship-preflight: delta-check refused the artifact (%s) but could not move preship.md into analysis/rejected/; nothing is logged\n' "$PRESHIP_DELTA_CHECK_LINE" >&2
    exit 1
  fi
  _log "mode full (delta-check: $PRESHIP_DELTA_CHECK_LINE)" || exit 1
  printf 'delta-check: refused: %s\n' "$PRESHIP_DELTA_CHECK_LINE"
  exit 3
fi

base="${TMPDIR:-/tmp}/devagent-preflight-$(id -u)"
state="$base/$project/$issue"
# The per-user base is private (700) and must be ours: checked here, before any subcommand
# reads, writes or removes $state, and everything below inherits it.
mkdir -m 700 "$base" 2>/dev/null || true
# shellcheck disable=SC2015  # die exits: a guard, not an if-then-else
[ ! -L "$base" ] && [ -d "$base" ] && [ -O "$base" ] \
  || die "preflight state dir $base is missing, a symlink, or not owned by $(id -un)"
chmod 700 "$base"
_state_ready() { mkdir -p "$state"; }
# _supersede: move preship.md aside (#1240; the evidence stop's mover). Sets SUP_REL to
# the destination when it moved one, "" when there was none. Returns 1 with a stderr
# reason, moving nothing, when the destination exists or the move fails.
_supersede() {
  local hms="${DEVAGENT_TIME_OVERRIDE:-}"
  SUP_REL=""
  [ -f "$issue_dir/preship.md" ] || return 0
  [[ "$hms" =~ ^[0-9]{6}$ ]] || hms="$(date +%H%M%S)"
  local rel; rel="analysis/$(date_tag)-$hms-preship-superseded.md"
  if [ -e "$issue_dir/$rel" ] || [ -L "$issue_dir/$rel" ]; then
    printf 'preship-preflight: %s already exists; preship.md was not moved\n' "$rel" >&2
    return 1
  fi
  mkdir -p "$issue_dir/analysis" && mv -- "$issue_dir/preship.md" "$issue_dir/$rel" \
    || { printf 'preship-preflight: could not move preship.md to %s\n' "$rel" >&2; return 1; }
  _log "preflight: moved preship.md to $rel"
  SUP_REL="$rel"
}
_get() { if [ -f "$state/$1" ]; then cat "$state/$1"; else printf '%s' "${2-}"; fi; }

case "$sub" in
  evidence)
    rm -rf -- "$state"; _state_ready; rm -f -- "$issue_dir/.preflight-reason"   # a fresh preflight
    rc=0
    bash "$SCRIPTS/preship-evidence.sh" "$project" "$issue" --attestable-exit 2>"$state/evidence.err" || rc=$?
    cat "$state/evidence.err" >&2
    printf '%s' "$rc" > "$state/evrc"
    case "$rc" in
      0|4|9|10|11) ;;
      *)
        first=""; more=0
        while IFS= read -r l || [ -n "$l" ]; do
          case "$l" in
            '  - '*) if [ -z "$first" ]; then first="${l#  - }"; else more=$((more + 1)); fi ;;
          esac
        done < "$state/evidence.err"
        if [ -z "$first" ]; then _first "$state/evidence.err"; first="$FIRST"; fi
        [ -n "$first" ] || first='(no stderr)'
        [ "$more" -eq 0 ] || first="$first (+$more more)"
        # A refused move must not abort the stop: the [!] and the rc still follow.
        sup_rc=0
        _supersede || sup_rc=$?
        [ "$sup_rc" -eq 0 ] || warn "preship.md was not moved aside (exit $sup_rc); marking the step [!] anyway"
        # #963: a held issue refuses the mark (exit operator-question) and keeps
        # its question; preflight still reports and exits with rc. Any other
        # failure (a trust or quarantine refusal, a die) stops with its own code.
        crc=0
        bash "$SCRIPTS/checklist-stuck.sh" "$issue_dir" "preship: evidence preflight: $first" || crc=$?
        if [ "$crc" -ne 0 ]; then
          [ "$crc" = "$(trust_exit_code operator-question)" ] \
            || exit "$crc"
        fi ;;
    esac
    printf 'evidence rc=%s\n' "$rc"
    exit "$rc" ;;
  claims)
    _state_ready
    n="$(_get runs 0)"
    [ "$n" -lt 3 ] || { printf 'preship-preflight: at most three runs of claims-check.sh per preflight; this was run four — log the lines still reported as unresolved\n' >&2; exit 2; }
    n=$((n + 1)); printf '%s' "$n" > "$state/runs"
    rc=0
    bash "$SCRIPTS/claims-check.sh" "$project" "$issue" >"$state/claims.out" 2>"$state/claims.err" || rc=$?
    printf '%s' "$rc" > "$state/rc"
    cat "$state/claims.out"; cat "$state/claims.err" >&2
    printf 'claims run %s of 3, rc=%s\n' "$n" "$rc"
    exit "$rc" ;;
  prior)
    _line_arg "${1:-}"; _line "$1"
    want="claims: mr.md:$1 left as written: '$(_t "$LINE")' — "
    while IFS='|' read -r ts _iss step msg; do
      if [ "$step" = preship ] && [[ "$msg" == "$want"* ]]; then printf 'prior: %s  %s: %s\n' "$ts" "$step" "$msg"; exit 0; fi
    done < <(history_parse_log "$issue_dir/checklist.md" "$issue")
    printf 'prior: no prior decision for mr.md:%s\n' "$1"
    exit 1 ;;
  save)
    _line_arg "${1:-}"; _state_ready; _line "$1"
    printf '%s\n' "$LINE" > "$state/old.$1"
    printf 'saved mr.md:%s\n' "$1" ;;
  log)
    kind="${1:-}"; shift || true
    case "$kind" in
      corrected|named-commit)
        _line_arg "${1:-}"; _line "$1"
        [ -f "$state/old.$1" ] || _usage "nothing saved for line $1: run 'save $1' before the edit"
        IFS= read -r old < "$state/old.$1" || true
        msg="claims: mr.md:$1 ${kind/-/ }: '$(_t "$old")' -> '$(_t "$LINE")'" ;;
      left-as-written)
        _line_arg "${1:-}"; _line "$1"
        # A file, not a heredoc: a multi-line command falls outside the plugin grant (Issue-584).
        why=""
        if [ -f "$issue_dir/.preflight-reason" ]; then IFS= read -r why < "$issue_dir/.preflight-reason" || true
        elif [ ! -t 0 ]; then IFS= read -r why || true
        fi
        why="${why//$'\r'/}"   # #965: every CR, as _line; a reason of CRs alone is empty
        [ -n "$why" ] || _usage "left-as-written needs a one-line reason in $issue_dir/.preflight-reason (write it with the Write tool first)"
        msg="claims: mr.md:$1 left as written: '$(_t "$LINE")' — $why" ;;
      unresolved)
        _line_arg "${1:-}"; _line "$1"
        msg="claims: mr.md:$1 unresolved after run $(_get runs 0): '$(_t "$LINE")'" ;;
      could-not-run)
        _first "$state/claims.err"
        msg="claims: could not run (exit $(_get rc '(none)')): ${FIRST:-(no stderr)}; verifier dispatched" ;;
      preflight)
        sum=""
        if [ -f "$state/claims.out" ]; then
          while IFS= read -r l; do
            case "$l" in 'claims-check: checked '*) sum="${l//$'\r'/}" ;; esac   # #965: every CR, as _first
          done < "$state/claims.out"
        fi
        msg="preflight: evidence exit $(_get evrc '(none)'); claims runs $(_get runs 0), last exit $(_get rc '(none)'); ${sum:-(none)}" ;;
      *) _usage "unknown log kind '$kind'" ;;
    esac
    _log "$msg"
    case "$kind" in
      left-as-written) rm -f -- "$issue_dir/.preflight-reason" ;;
      preflight)       rm -rf -- "$state"; rm -f -- "$issue_dir/.preflight-reason" ;;
    esac ;;
  supersede)
    [ "$#" -eq 0 ] || _usage "supersede takes no arguments"
    _supersede || exit 1
    if [ -n "$SUP_REL" ]; then printf 'supersede: moved preship.md to %s\n' "$SUP_REL"
    else printf 'supersede: no preship.md\n'; fi
    exit 0 ;;
  *) _usage "unknown subcommand '$sub'" ;;
esac
