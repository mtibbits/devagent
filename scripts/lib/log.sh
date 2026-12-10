#!/usr/bin/env bash
# scripts/lib/log.sh — append/tail log entries in <issue-dir>/checklist.md.
# Requires paths.sh + io.sh sourced.
# Format (spec §5.2):
#   - YYYY-MM-DD HH:MM  <step-name>: <message>

_log_now() {
  date '+%Y-%m-%d %H:%M'
}

log_append() {
  local issue_dir="$1" step="$2" msg="$3"
  local file="$issue_dir/checklist.md"
  [[ -f "$file" ]] || die "log_append: no checklist at $file"
  [[ -n "$step" ]] || die "log_append: step name required"
  [[ -n "$msg"  ]] || die "log_append: message required"
  if [[ "$msg" == *$'\n'* ]]; then
    die "log_append: message must be a single line"
  fi
  # #965: a carriage return in the message is written as a space. A reader that
  # takes a lone CR for a line break would otherwise see the text after it as a
  # line of its own (a forged `grant:` line). checklist-log.sh refuses one
  # before it gets here; the other callers pass tool output that may hold one.
  msg="${msg//$'\r'/ }"
  # #965: a line break or a carriage return in the step name would open a
  # second line under a name of the caller's choosing (a forged `grant:` line).
  if [[ "$step" == *$'\n'* || "$step" == *$'\r'* ]]; then
    die "log_append: step name must be a single line"
  fi
  if ! grep -q '^## Log' "$file"; then
    die "log_append: '## Log' section missing in $file"
  fi
  local line tmp
  line="- $(_log_now)  ${step}: ${msg}"
  # #75: insert at the END of the `## Log` section (before the next `## `
  # heading, or EOF if Log is last), not at EOF — revise.sh appends
  # `## Revision N` blocks after `## Log`, and the log parsers stop at the next
  # heading, so an EOF append would be lost. Trailing blank lines inside the
  # section are buffered so the new entry sits with the other log lines.
  # #329: same-dir temp → atomic rename (a cross-fs mv can truncate the log).
  devagent_parent_into tmp "$file"   # #1199: the same directory, no dirname fork
  tmp="$(mktemp "$tmp/.tmp.XXXXXX")"
  # #1122: the line reaches awk through ENVIRON, never -v: -v processes escape
  # sequences, so a message holding `\n` (an mr.md line, a script's stderr) became
  # several lines and other backslashes vanished.
  if _LOG_LINE="$line" awk '
    BEGIN { line = ENVIRON["_LOG_LINE"] }
    /^## / {
      if (in_log && !inserted) { print line; inserted = 1 }
      for (i = 1; i <= nb; i++) print blanks[i]
      nb = 0
      print
      in_log = ($0 ~ /^## Log/) ? 1 : 0
      next
    }
    {
      if (in_log && !inserted && $0 ~ /^[[:space:]]*$/) {
        blanks[++nb] = $0
        next
      }
      for (i = 1; i <= nb; i++) print blanks[i]
      nb = 0
      print
    }
    END {
      if (in_log && !inserted) print line
      for (i = 1; i <= nb; i++) print blanks[i]
    }
  ' "$file" > "$tmp"; then
    # #329: preserve the target's mode (mktemp is 0600) before replacing it.
    [ -e "$file" ] && chmod --reference="$file" "$tmp"
    mv "$tmp" "$file"
  else
    rm -f "$tmp"
    die "log_append: failed to update $file (file left intact)"
  fi
}

log_tail() {
  local issue_dir="$1" n="${2:-10}"
  local file="$issue_dir/checklist.md"
  [[ -f "$file" ]] || die "log_tail: no checklist at $file"
  awk '/^## Log/{p=1; next} p' "$file" | grep -E '^- [0-9]{4}-' | tail -n "$n"
}
