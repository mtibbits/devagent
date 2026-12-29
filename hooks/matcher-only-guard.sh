#!/usr/bin/env bash
# hooks/matcher-only-guard.sh — #1358 PreToolUse guard on Agent. The plan-improver and
# the planner hold the Agent tool for one thing: starting devagent:pothole-matcher. A
# call by either that names another agent, or none, is refused; every other caller, the
# main session included, is left alone.
#
# CONTRACT (hook-common.sh), with one difference: it is ALWAYS ON. It reads no config
# key, writes no stamp and has no override, since it limits only two agents of this
# plugin. It still FAILS OPEN: with python3 missing, unreadable input or a crash, only
# the two agents' instructions hold the limit (accepted on #1358). NO `set -e`.

case ${BASH_SOURCE[0]} in */*) _hc_dir=${BASH_SOURCE[0]%/*} ;; *) _hc_dir=. ;; esac
# shellcheck source=/dev/null
source "$_hc_dir/lib/hook-common.sh" 2>/dev/null || exit 0

input="$(hook_read_input)"

# Fast path: neither caller's name anywhere in the input, so no parse and no python3.
case $input in *devagent:plan-improver* | *devagent:plan-drafter*) ;; *) exit 0 ;; esac

hook_json_fields_set "$input" agent_type tool_input.subagent_type
caller=${HOOK_JSON_FIELDS[0]:-} type=${HOOK_JSON_FIELDS[1]:-}
case $caller in devagent:plan-improver | devagent:plan-drafter) ;; *) exit 0 ;; esac
[ "$type" != devagent:pothole-matcher ] || exit 0

printf 'devAgent: %s may start devagent:pothole-matcher and no other agent (this call names %s). To match the pothole register, call devagent:pothole-matcher by that exact name. Do any other work yourself.\n' \
  "$caller" "${type:-no agent type}" >&2
exit 2
