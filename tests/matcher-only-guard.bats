#!/usr/bin/env bats
# bats file_tags=gitbash
# #1358: hooks/matcher-only-guard.sh, the PreToolUse guard on Agent. It lets
# devagent:plan-improver and devagent:plan-drafter start devagent:pothole-matcher and
# no other agent. It is always on: no config key, no override. Every test runs with an
# empty DA_HOME, so with no config file. The input's shape is what the harness sent on
# 2.1.358 and 2.1.223 (Issue-1358's spike).

bats_require_minimum_version 1.5.0   # run --separate-stderr
. "${BATS_TEST_DIRNAME}/lib/hermetic-env.bash"

REPO="${BATS_TEST_DIRNAME}/.."
HOOK="$REPO/hooks/matcher-only-guard.sh"

setup() {
  export DA_HOME="$BATS_TEST_TMPDIR/da"; mkdir -p "$DA_HOME"
  # Every agent with the Agent tool, so one that gains it is limited too or fails here.
  local f; CALLERS=()
  for f in $(grep -lE '^tools:.*\bAgent\b' "$REPO"/agents/*.md); do f="${f##*/}"; CALLERS+=("devagent:${f%.md}"); done
  [ "${#CALLERS[@]}" -ge 2 ]
}

# _json <agent_type JSON or -> <subagent_type JSON or -> [prompt]: one Agent call; `-` leaves
# the key out.
_json() {
  local caller="" type=""
  [ "$1" = - ] || caller="\"agent_id\":\"a1\",\"agent_type\":$1,"
  [ "$2" = - ] || type=",\"subagent_type\":$2"
  printf '{"session_id":"s","cwd":"/x","permission_mode":"auto",%s"hook_event_name":"PreToolUse","tool_name":"Agent","tool_input":{"description":"d","prompt":"%s"%s}}' \
    "$caller" "${3:-p}" "$type"
}
_feed() { run --separate-stderr bash "$HOOK" < <(printf '%s' "$1"); }
_allowed() {
  _feed "$1"
  [ "$status" -eq 0 ] && [ -z "$output$stderr" ] || { echo "want allow, got $status <$output$stderr> for $1" >&2; return 1; }
}
_refused() {
  _feed "$1"
  [ "$status" -eq 2 ] && [ -z "$output" ] || { echo "want refuse, got $status <$output> for $1" >&2; return 1; }
}

@test "#1358 the matcher is allowed for both callers" {
  local c
  for c in "${CALLERS[@]}"; do _allowed "$(_json "\"$c\"" '"devagent:pothole-matcher"')"; done
}

@test "#1358 any other agent is refused for both callers, and the refusal says what to do" {
  local c t
  for c in "${CALLERS[@]}"; do
    for t in general-purpose Explore fork devagent:plan-improver pothole-matcher devagent:pothole-matcher-x; do
      _refused "$(_json "\"$c\"" "\"$t\"")"
      [ "$stderr" = "devAgent: $c may start devagent:pothole-matcher and no other agent (this call names $t). To match the pothole register, call devagent:pothole-matcher by that exact name. Do any other work yourself." ] \
        || { echo "stderr: $stderr" >&2; false; }
    done
  done
}

@test "#1358 a call that names no agent type is refused" {
  local c t
  for c in "${CALLERS[@]}"; do
    for t in - null '""' 7; do
      _refused "$(_json "\"$c\"" "$t")"
      [[ "$stderr" == *"$c may start"*"(this call names no agent type)"* ]]
    done
  done
}

@test "#1358 every other caller is left alone" {
  local c
  for c in - null '""' '"general-purpose"' '"devagent:preship-verifier"' '"devagent:redteam-reviewer"' \
           '"devagent:branch-reviewer"' '"plan-improver"' '"devagent:plan-improver-x"'; do
    _allowed "$(_json "$c" '"general-purpose"')"
    # a prompt that quotes a caller's name does not make the session that caller
    _allowed "$(_json "$c" '"devagent:plan-improver"' 'start devagent:plan-drafter')"
  done
}

@test "#1358 input that cannot be read is let through" {
  local good; good="$(_json '"devagent:plan-improver"' '"Explore"')"
  _refused "$good"
  _allowed ''
  _allowed "${good%\}\}}"
  _allowed "[$good]"
  # python3 not on PATH: a directory with what the hook needs, with and without it
  local d="$BATS_TEST_TMPDIR/bin" t; mkdir -p "$d/with" "$d/without"
  for t in bash cat; do
    printf '#!%s\nexec "%s" "$@"\n' "$BASH" "$(command -v "$t")" | tee "$d/with/$t" > "$d/without/$t"
  done
  printf '#!%s\nexec "%s" "$@"\n' "$BASH" "$(command -v python3)" > "$d/with/python3"
  chmod +x "$d"/*/*
  run --separate-stderr env PATH="$d/with" "$BASH" "$HOOK" <<<"$good"
  [ "$status" -eq 2 ]
  run --separate-stderr env PATH="$d/without" "$BASH" "$HOOK" <<<"$good"
  [ "$status" -eq 0 ]
  # the library is missing
  cp "$HOOK" "$d/alone.sh"
  run --separate-stderr bash "$d/alone.sh" <<<"$good"
  [ "$status" -eq 0 ]
}

@test "#1358 no config key and no override turns it off" {
  mkdir -p "$DA_HOME/state"
  printf '[defaults]\nmatcher_only_guard = false\ngit_guard = false\n[project.p]\nmatcher_only_guard = false\n' > "$DA_HOME/config.toml"
  export DEVAGENT_ACTIVE_PROJECT=p DEVAGENT_MATCHER_ONLY_GUARD_OVERRIDE=1 DEVAGENT_GIT_GUARD_OVERRIDE=1 DEVAGENT_COMMIT_GUARD_OVERRIDE=1
  _refused "$(_json '"devagent:plan-improver"' '"Explore"')"
  [ ! -e "$DA_HOME/state/hook-stamps" ]
}

@test "#1358 hooks.json registers the guard on Agent" {
  local cmd
  cmd="$(python3 -c '
import json, sys
hits = [(e["matcher"], h["type"], h["timeout"], h["command"], sorted(h)) for e in json.load(open(sys.argv[1]))["hooks"]["PreToolUse"]
        for h in e["hooks"] if "matcher-only-guard" in h["command"]]
assert len(hits) == 1 and hits[0][:3] == ("Agent", "command", 5), hits
assert hits[0][4] == ["command", "timeout", "type"], hits   # no onFailure (the operator, #1358)
sys.stdout.write(hits[0][3])' "$REPO/hooks/hooks.json")"
  [ -x "$HOOK" ]
  run --separate-stderr env CLAUDE_PLUGIN_ROOT="$REPO" bash -c "$cmd" <<<"$(_json '"devagent:plan-improver"' '"Explore"')"
  [ "$status" -eq 2 ]
  [[ "$stderr" == devAgent:* ]]
}
