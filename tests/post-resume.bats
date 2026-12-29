#!/usr/bin/env bats
# #1331: scripts/post.sh --resume, which acts once on the operator's answer to
# each comment the current step has held. Untagged: the Git Bash shard runs
# tests/post.bats only. Every test runs under post_setup
# (tests/lib/post-fixture.bash): its own DA_HOME and HOME, a fixture denylist,
# the gh-stub first on PATH. No test posts to a real tracker.

bats_require_minimum_version 1.5.0   # run --separate-stderr
load 'lib/bats-helpers'
load 'lib/post-fixture'
load 'lib/trust-fixture'

setup() {
  post_setup
}

# _is <status> <stdout>: the last run's exit and its whole stdout.
_is() {
  [ "$status" -eq "$1" ] || { echo "rc=$status, want $1; out: $output; err: $stderr" >&2; return 1; }
  [ "$output" = "$2" ] || { echo "out: $output" >&2; echo "want: $2" >&2; return 1; }
}

# ---- the report (Task 3) --------------------------------------------------------

@test "resume: the door" {
  local c before
  _held 01 names-hit 01
  _pq 01 01
  before="$(_snap)"
  for c in "--resume --resume" "--resume --kind comment" "--resume --base $POST" "--resume --target acme/widgets#7" \
           "--resume --file $POST" "--resume --review $RECORD" "--resume extra"; do
    # shellcheck disable=SC2086  # argv words
    pg_run "$POST_SH" alpha Issue-7 $c
    _refused usage || { echo "call: $c" >&2; false; }
  done
  pg_run "$POST_SH" nosuch Issue-7 --resume
  _refused usage
  pg_run "$POST_SH" alpha ./Issue-7 --resume
  _refused usage
  [ "$(_snap)" = "$before" ]
  printf 'devagent-quarantine 1\nkey github:github.com/acme/widgets#7\nreason screen\nevent ? ?\n' > "$D/QUARANTINE"
  before="$(_snap)"
  _resume
  _is "$(_code quarantine-refused)" ""
  [ "$(_snap)" = "$before" ]
  rm "$D/QUARANTINE"
  trust_fixture_policy "$HOME/.config/devagent/trust" 'scopes = ["github:github.com/acme/widgets"]' \
    'worker_identities = ["github:2002"]' 'trusted_approvers = ["github:1001"]'
  before="$(_snap)"
  _resume
  _is "$(_code host)" ""
  [ "$(_snap)" = "$before" ]
  rm -rf "$HOME/.config/devagent"
  sed -i '/^## Log/d' "$CK"
  _resume
  _refused no-log
  _post_issue
  sed -i -E 's/^- \[[ ~]\]/- [x]/' "$CK"
  _resume
  _refused no-step
  rm "$CK"
  _resume
  _refused issue
  [ "$(post_posts)" -eq 0 ]
}

@test "resume: with nothing held it prints nothing and exits 0" {
  local st before
  _resume
  _is 0 ""
  [ -z "$stderr" ]
  [ ! -e "$D/posts" ]
  for st in staged posted posted-by-hand dropped superseded; do
    post_reset
    _seed 01 "$st"
    before="$(_snap)"
    _resume
    _is 0 "" || { echo "$st" >&2; false; }
    [ -z "$stderr" ]
    [ "$(_snap)" = "$before" ]
  done
  [ "$(pg_gh_calls)" -eq 0 ]
}

@test "resume: an unanswered question is reported and not touched" {
  local leg q log
  for leg in interactive unattended notify-failed; do
    post_reset
    _hit
    pg_resolved "$PG_LIST" > "$PG_RECORDED"
    [ "$leg" != notify-failed ] || mkdir -p "$PG_NOTIFY"
    [ "$leg" = interactive ] || export DEVAGENT_UNATTENDED=1
    post_send
    [ "$(post_state 01 State)" = held ]
    q="$(_qfiles)" log="$(cat "$CK")"
    rm -f "$GH_STUB_ARGV_LOG"
    _resume
    if [ "$leg" = interactive ]; then
      _is 3 "01 held names-hit
$(_ask_block 01)"
    else
      _is "$(pg_held)" "01 held names-hit" || { echo "$leg" >&2; false; }
    fi
    [ "$(_qfiles)" = "$q" ]
    [ "$(cat "$CK")" = "$log" ]
    [ "$(pg_gh_calls)" -eq 0 ]
    unset DEVAGENT_UNATTENDED
  done
}

@test "resume: an unfinished or unreadable answer is never acted on" {
  local mode leg before q="$D/questions/01-improve.md"
  for mode in interactive unattended; do
    for leg in unfinished stuck option unreadable; do
      post_reset
      _held 01 names-hit 01
      _pq 01 01 release
      case "$leg" in
        unfinished) sed -i '/^Done:/d' "$q" ;;
        stuck) sed -i '/^Done:/d' "$q"; mv "$q" "$D/STUCK" ;;
        option) sed -i 's/^Option:.*/Option:      frob/' "$q" ;;
        unreadable)
          chmod a-r "$q"
          if [ -r "$q" ]; then continue; fi ;;   # root, or Git Bash
      esac
      before="$(find "$D" "$DA_HOME/state" | sort; sha256sum "$CK" "$D"/posts/*)"
      [ "$mode" = interactive ] || export DEVAGENT_UNATTENDED=1
      _resume
      unset DEVAGENT_UNATTENDED
      _is "$(pg_held)" "01 held names-hit" || { echo "$mode $leg" >&2; false; }
      [[ "$stderr" == *"question 01"* ]] || { echo "$mode $leg: $stderr" >&2; false; }
      [ "$(_acted_n)" -eq 0 ]
      [ "$(find "$D" "$DA_HOME/state" | sort; sha256sum "$CK" "$D"/posts/*)" = "$before" ]
    done
  done
  [ "$(pg_gh_calls)" -eq 0 ]
}

@test "resume: an answer already acted on, no question, or a question that is gone is asked again" {
  local leg marker cause new acted
  for marker in none dead; do
    for leg in acted no-question gone foreign; do
      post_reset
      cause=names-hit
      _held 01 names-hit 03
      [ "$marker" = none ] || { _dead_marker 01; cause=post-unconfirmed; }
      case "$leg" in
        acted) _pq 03 01 release; _acted 03 release ;;
        no-question) sed -i '/^Question:/d' "$D/posts/01-comment.state" ;;
        gone) : ;;
        foreign) _pq 03 09 release ;;   # the number was given out again
      esac
      acted="$(_acted_n)"
      _resume
      new="$(post_state 01 Question)"
      [ -n "$new" ] && [ "$new" != 03 ] || { echo "$marker $leg: question '$new'; $stderr" >&2; false; }
      _is 3 "01 held $cause
$(_ask_block "$new")" || { echo "$marker $leg" >&2; false; }
      grep -qxF 'posts/01-comment.md' "$D/questions/$new-improve.md"
      [ "$(grep -cE "improve: post 01 held $cause\$" "$CK")" -eq 1 ]
      [ "$(_acted_n)" -eq "$acted" ]
      [ "$(post_state 01 State)" = held ]
      [ "$(post_state 01 Cause)" = "$cause" ]
      if [ "$marker" = dead ]; then
        [ "$(_ids "$D/questions/$new-improve.md")" = 'posted-by-hand* resend drop' ]
        [ -e "$D/posts/01-comment.pending" ]
      fi
    done
  done
  [ "$(pg_gh_calls)" -eq 0 ]
}

@test "resume: a post waits behind another post's question, and behind the step's own" {
  local mode whose q log sc want
  for mode in interactive unattended; do
    for whose in post own; do
      post_reset
      want="02 held names-hit"
      if [ "$whose" = post ]; then
        _held 01 names-hit 01
        _pq 01 01
        want="01 held names-hit
$want"
      else
        mkdir -p "$D/questions"
        ( _lib; _q "$BATS_TEST_TMPDIR/q.md"
          question_render "$BATS_TEST_TMPDIR/q.md" alpha Issue-7 improve 5 r "4 scope" 01 t > "$D/questions/01-improve.md" )
      fi
      _held 02 names-hit
      if [ "$mode" = unattended ]; then
        mv "$D/questions/01-improve.md" "$D/STUCK"
        export DEVAGENT_UNATTENDED=1
      fi
      q="$(_qfiles)" log="$(cat "$CK")" sc="$(cat "$D/posts/02-comment.state")"
      _resume
      unset DEVAGENT_UNATTENDED
      if [ "$mode" = interactive ]; then
        _is 3 "$want
$(_ask_block 01)" || { echo "$mode $whose" >&2; false; }
      else
        _is "$(pg_held)" "$want" || { echo "$mode $whose" >&2; false; }
      fi
      [ "$(_qfiles)" = "$q" ]
      [ "$(cat "$CK")" = "$log" ]
      [ "$(cat "$D/posts/02-comment.state")" = "$sc" ]
    done
  done
}

@test "resume: a question written before a crash is bound, not asked twice" {
  # the sidecar names no question, or an older one that was acted on
  _held 01 names-hit
  _pq 01 01
  _resume
  _is 3 "01 held names-hit
$(_ask_block 01)"
  [ "$(post_state 01 Question)" = 01 ]
  [ "$(find "$D/questions" -name '*.md' | wc -l | tr -d ' ')" -eq 1 ]
  post_reset
  _held 01 names-hit 01
  _pq 01 01 release
  _acted 01 release
  _pq 02 01
  _resume
  _is 3 "01 held names-hit
$(_ask_block 02)"
  [ "$(post_state 01 Question)" = 02 ]
  [ "$(post_state 01 Cause)" = names-hit ]
  [ "$(find "$D/questions" -name '*.md' | wc -l | tr -d ' ')" -eq 2 ]
}

@test "resume: a sidecar with a missing or malformed field fails and changes nothing" {
  local key how before
  for key in Kind Step Target Sha256; do
    for how in missing malformed; do
      [ "$key-$how" != Step-malformed ] || continue   # any other word is another step
      post_reset
      _held 01 names-hit
      _held 02 names-hit 01
      _pq 01 02
      if [ "$how" = missing ]; then sed -i "/^$key:/d" "$D/posts/01-comment.state"
      else sed -i "s/^$key:.*/$key: frob/" "$D/posts/01-comment.state"; fi
      before="$(_snap)"
      _resume
      _is 1 "02 held names-hit" || { echo "$key $how" >&2; false; }
      [[ "$stderr" == *"$D/posts/01-comment.state"*"$key"* ]] || { echo "$key $how: $stderr" >&2; false; }
      [ "$(_snap)" = "$before" ]
    done
  done
}

@test "resume: another step's post and a held edit are left alone" {
  local before
  _held 01 names-hit 01
  sed -i 's/^Step:.*/Step:        draft/' "$D/posts/01-comment.state"
  _held 02 names-hit 02
  sed 's/^Kind:.*/Kind:        edit-body/' "$D/posts/02-comment.state" > "$D/posts/02-edit-body.state"
  rm "$D"/posts/02-comment.*
  _pq 02 02 recompose
  sed -i 's|^posts/02-comment.md$|posts/02-edit-body.md|' "$D/questions/02-improve.md"
  before="$(_snap)"
  _resume
  _is 0 ""
  [ "$stderr" = "post.sh: post 01 is held by step draft, not by improve; left alone
post.sh: edit 02 is held; --resume leaves a body edit alone until #1374" ] || { echo "$stderr" >&2; false; }
  [ "$(_snap)" = "$before" ]
  [ "$(_acted_n)" -eq 0 ]
}

# _worst <NN> <leg>: comment <NN> in the state that gives the leg's status:
# failure 1, unfinished leak-held, open 3, trust the code of a stub hold.sh.
_worst() {
  case "$2" in
    failure) _held "$1" names-hit; sed -i '/^Sha256:/d' "$D/posts/$1-comment.state" ;;
    unfinished) _held "$1" names-hit "$1"; _pq "$1" "$1" drop; sed -i '/^Done:/d' "$D/questions/$1-improve.md" ;;
    open) _held "$1" names-hit "$1"; _pq "$1" "$1" ;;
    trust) _held "$1" names-hit ;;
  esac
}

@test "resume: the exit is the worst status, not the largest" {
  local pair a b want n
  _stub_hold - "$(_code host)"
  for pair in "failure unfinished 1" "unfinished failure 1" "unfinished open $(pg_held)" "open unfinished $(pg_held)" \
              "trust failure $(_code host)" "failure trust $(_code host)"; do
    read -r a b want <<< "$pair"
    post_reset
    _worst 01 "$a"
    _worst 02 "$b"
    POST_SH="$TREE/scripts/post.sh" _resume
    [ "$status" -eq "$want" ] || { echo "$pair: rc=$status: $output $stderr" >&2; false; }
    # every post is reported: on stdout, or on stderr when its sidecar failed
    for n in 01 02; do
      [[ "$output" == *"$n held names-hit"* || "$stderr" == *"posts/$n-comment.state"* ]] \
        || { echo "$pair: $n is not reported" >&2; false; }
    done
    [[ "$output" != *ASK:* ]] || { echo "$pair: $output" >&2; false; }
  done
}
