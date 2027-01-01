#!/usr/bin/env bash
# tests/fixtures/quarantine-backend/github.sh — a stateful issue-backend stub for
# the #714 quarantine tests, reached through DEVAGENT_ISSUE_BACKEND_DIR. State
# lives in $QB_DIR:
#   calls        one line per call: the verb, then its args (appended)
#   events.tsv   the bc_rec lines `events` prints; transition appends to it
#   events.rc    `events` exit code (default 0)
#   events.err   what a failing `events` prints on stderr
#   events.n     how many `events <repo> <num>` calls were made (#953); call k
#                uses events.<k>.rc and events.<k>.tsv when present, else
#                events.rc / events.tsv
#   events.for-<num>.tsv, events.for-<num>.rc   what `events <repo> <num>`
#                prints, and its exit code, for that issue number alone (#1280);
#                each wins over the numbered and plain files. The call still
#                counts in events.n
#   events.base.tsv   the base history (#716): bc_rec lines every `events
#                <repo> <num>` call that exits 0 prints first, before its own
#                file; nothing when absent. A failing call prints none of it.
#   kinds.rc, kinds.tsv   `events --kinds` (not counted): its exit code, then
#                its table; with no kinds.tsv, the real GitHub backend's table
#   crecs.rc, crecs.tsv   `comment-records`: its exit code, then the bc_crec
#                lines it prints (none when absent)
#   transition.rc, label.rc   `transition` / `state-exists` exit codes (0)
#   transition.<stage>.rc   the exit code of that stage alone (#719); it wins
#                over transition.rc
#   label.claim.rc   `state-exists`' exit code when its label is QB_CLAIM
#                (#719); it wins over label.rc
#   claim.pre.tsv, claim.post.tsv   bc_rec lines `transition … claim` appends
#                before and after its own record, once (#719): a rival's record
#                landing between two of this worker's reads
#   claim.seq    the seq field of the claim's record (#719), for a tracker that
#                gives none (`?`)
#   transition.err   what a failing `transition` prints on stderr
#   clock        the time a transition's labeled record carries
#   seq          the last seq handed out (transition takes the next one)
#   transition.silent   if present, transition writes no record (a read-back miss)
# QB_WHOAMI is the account id (default 1001); QB_LABEL the label name
# `transition … quarantine` writes (default devagent:quarantine); QB_CLAIM the
# one `transition … claim` writes (default devagent:claimed).
# QB_PROBE_DIR (#715): if set, `transition` first writes `ls -A "$QB_PROBE_DIR"`
# to $QB_DIR/probe — what the directory held when the label write began.
set -u
d="${QB_DIR:?QB_DIR unset}"
printf '%s\n' "$*" >> "$d/calls"
_rc() { if [ -f "$d/$1" ]; then tr -d '\r\n' < "$d/$1"; else echo 0; fi; }
case "${1:-}" in
  whoami)
    echo "${QB_WHOAMI:-1001}" ;;
  events)
    if [ "${2:-}" = --kinds ]; then
      rc="$(_rc kinds.rc)"
      [ "$rc" = 0 ] || exit "$rc"
      [ ! -f "$d/kinds.tsv" ] || { cat "$d/kinds.tsv"; exit 0; }
      # The default is the real backend's own table, so the two cannot drift.
      exec "$(dirname "${BASH_SOURCE[0]}")/../../../scripts/issue/github.sh" "$@"
    fi
    n=$(( $(_rc events.n) + 1 ))
    echo "$n" > "$d/events.n"
    rcf=events.rc tsv=events.tsv
    [ ! -f "$d/events.$n.rc" ] || rcf="events.$n.rc"
    [ ! -f "$d/events.$n.tsv" ] || tsv="events.$n.tsv"
    [ ! -f "$d/events.for-${3:-}.rc" ] || rcf="events.for-$3.rc"
    [ ! -f "$d/events.for-${3:-}.tsv" ] || tsv="events.for-$3.tsv"
    rc="$(_rc "$rcf")"
    if [ "$rc" != 0 ]; then
      [ ! -f "$d/events.err" ] || cat "$d/events.err" >&2
      exit "$rc"
    fi
    [ ! -f "$d/events.base.tsv" ] || cat "$d/events.base.tsv"
    [ ! -f "$d/$tsv" ] || cat "$d/$tsv" ;;
  comment-records)
    rc="$(_rc crecs.rc)"
    [ "$rc" = 0 ] || exit "$rc"
    [ ! -f "$d/crecs.tsv" ] || cat "$d/crecs.tsv" ;;
  transition)
    if [ -n "${QB_PROBE_DIR:-}" ]; then ls -A "$QB_PROBE_DIR" > "$d/probe" 2>&1; fi
    rcf=transition.rc
    [ ! -f "$d/transition.${4:-}.rc" ] || rcf="transition.$4.rc"
    rc="$(_rc "$rcf")"
    if [ "$rc" != 0 ]; then
      [ ! -f "$d/transition.err" ] || cat "$d/transition.err" >&2
      exit "$rc"
    fi
    # #719: the claim's record goes to the issue's own file when it has one.
    if [ "${4:-}" = claim ] && [ ! -e "$d/transition.silent" ]; then
      to="$d/events.tsv"
      [ ! -f "$d/events.for-${3:-}.tsv" ] || to="$d/events.for-$3.tsv"
      seq=$(( $(_rc seq) + 1 ))
      echo "$seq" > "$d/seq"
      [ ! -f "$d/claim.seq" ] || seq="$(tr -d '\r\n' < "$d/claim.seq")"
      clock="2026-11-02T10:00:00Z"
      [ ! -f "$d/clock" ] || clock="$(tr -d '\r\n' < "$d/clock")"
      if [ -f "$d/claim.pre.tsv" ]; then cat "$d/claim.pre.tsv" >> "$to"; rm -f "$d/claim.pre.tsv"; fi
      printf '%s\t%s\t%s\tuser\tlabeled\tLA_c %s\n' "$clock" "$seq" "${QB_WHOAMI:-1001}" \
        "${QB_CLAIM:-devagent:claimed}" >> "$to"
      if [ -f "$d/claim.post.tsv" ]; then cat "$d/claim.post.tsv" >> "$to"; rm -f "$d/claim.post.tsv"; fi
    fi
    if [ "${4:-}" = quarantine ] && [ ! -e "$d/transition.silent" ]; then
      seq=$(( $(_rc seq) + 1 ))
      echo "$seq" > "$d/seq"
      clock="2026-11-02T10:00:00Z"
      [ ! -f "$d/clock" ] || clock="$(tr -d '\r\n' < "$d/clock")"
      printf '%s\t%s\t%s\tuser\tlabeled\tLA_q %s\n' "$clock" "$seq" "${QB_WHOAMI:-1001}" \
        "${QB_LABEL:-devagent:quarantine}" >> "$d/events.tsv"
    fi ;;
  state-exists)
    if [ "${3:-}" = "${QB_CLAIM:-devagent:claimed}" ] && [ -f "$d/label.claim.rc" ]; then exit "$(_rc label.claim.rc)"; fi
    exit "$(_rc label.rc)" ;;
  *) exit 0 ;;
esac
