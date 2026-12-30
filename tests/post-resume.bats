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
    for leg in unfinished stuck option unlisted empty unreadable; do
      post_reset
      _held 01 names-hit 01
      _pq 01 01 release
      case "$leg" in
        unfinished) sed -i '/^Done:/d' "$q" ;;
        stuck) sed -i '/^Done:/d' "$q"; mv "$q" "$D/STUCK" ;;
        option) sed -i 's/^Option:.*/Option:      frob/' "$q" ;;
        unlisted) sed -i '/^- `release` /d' "$q" ;;   # an option of other causes only
        empty) sed -i 's/^Option:.*/Option:      (none)/' "$q" ;;   # and no text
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
        _own 01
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
  # the same newer question, answered: it is the one acted on
  _done "$D/questions/02-improve.md" drop
  sed -i 's/^Question:.*/Question:    01/' "$D/posts/01-comment.state"
  _resume
  _is 0 "01 closed dropped"
  grep -qE 'improve: acted on question 02 \(drop\)$' "$CK"
}

@test "resume: a sidecar with a missing or malformed field fails and changes nothing" {
  local key how before
  for key in Kind Step Target Sha256 Question; do
    for how in missing malformed; do
      [ "$key-$how" != Step-malformed ] || continue   # any other word is another step
      [ "$key-$how" != Question-missing ] || continue   # held with no question: asked again
      post_reset
      _held 01 names-hit 05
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
post.sh: edit 02 is held; a body edit is left alone until #1374" ] || { echo "$stderr" >&2; false; }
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

# ---- the crashes and the marker (Task 4) -------------------------------------------

@test "resume: after a crash only resend sends again, once per answer" {
  _crash
  post_send
  _is 3 "01 held post-unconfirmed
$(_ask_block 01)"
  _reply 01 resend
  _crash --resume
  [ "$(post_posts)" -eq 2 ]
  local i
  for i in 1 2; do
    _resume
    _is 3 "01 held post-unconfirmed
$(_ask_block 02)" || { echo "run $i" >&2; false; }
  done
  [ "$(post_posts)" -eq 2 ]
  [ "$(_acted_n)" -eq 1 ]
}

@test "resume: a crash during a release asks post-unconfirmed" {
  _hit
  post_send
  _reply 01 release
  _public
  _crash --resume
  rm -f "$GH_STUB_ARGV_LOG"
  _resume
  _is 3 "01 held post-unconfirmed
$(_ask_block 02)"
  [ "$(_ids "$D/questions/02-improve.md")" = 'posted-by-hand* resend drop' ]
  [ "$(pg_gh_calls)" -eq 0 ]
  [ "$(post_posts)" -eq 1 ]
}

@test "resume: release over a marker with no URL does not send" {
  _held 01 names-hit 01
  _pq 01 01 release
  _dead_marker 01
  _resume
  _is 3 "01 held post-unconfirmed
$(_ask_block 02)"
  grep -qE 'improve: acted on question 01 \(release\)$' "$CK"
  [ -e "$D/posts/01-comment.pending" ]
  [ "$(pg_gh_calls)" -eq 0 ]
}

@test "resume: a text reply to a post that may be on the tracker asks again, and the same file is not sent twice" {
  _crash
  post_send
  _is 3 "01 held post-unconfirmed
$(_ask_block 01)"
  _done "$D/questions/01-improve.md" "(none)" "I am not sure what this is about."
  _resume
  _is 3 "01 held post-unconfirmed
$(_ask_block 02)"
  [[ "$stderr" == *"the operator's text is in $D/questions/01-improve.md; read it"* ]]
  [ -e "$D/posts/01-comment.pending" ]
  [ "$(_acted_n)" -eq 1 ]
  post_send
  _is 3 "01 held post-unconfirmed
$(_ask_block 02)"
  [ "$(post_posts)" -eq 1 ]
  # and so does a recompose over a marker, whatever held the post first
  post_reset
  _held 01 names-hit 01
  _pq 01 01 recompose
  _dead_marker 01
  _resume
  _is 3 "01 held post-unconfirmed
$(_ask_block 02)"
  [ "$(post_state 01 State)" = held ]
}

@test "resume: a post another session is sending is left alone" {
  local live before leg
  sleep 60 &
  live=$!
  for leg in waiting logged; do
    post_reset
    _held 01 names-hit 01
    _pq 01 01 release
    # the other session logs the entry before it sends
    [ "$leg" = waiting ] || _acted 01 release
    printf 'pid %s\nhost %s\n' "$live" "$(uname -n)" > "$D/posts/01-comment.pending"
    before="$(_snap)"
    _resume
    _is 1 "" || { kill "$live"; echo "$leg" >&2; false; }
    [[ "$stderr" == *"being sent by process $live"* ]]
    [ "$(_snap)" = "$before" ]
  done
  kill "$live" 2>/dev/null || true
  [ "$(pg_gh_calls)" -eq 0 ]
}

@test "resume: a post another session changed before the lock is left alone" {
  # path: where the lock is taken; key: what the other session wrote just before
  local path key body st
  for path in act ask rebind; do
    for key in State Question; do
      post_reset
      case "$path" in
        act) _held 01 names-hit 01; _pq 01 01 release ;;
        ask) _held 01 names-hit 01; _pq 01 01 release; _acted 01 release ;;
        rebind) _held 01 names-hit; _pq 01 01 ;;
      esac
      if [ "$key" = State ]; then body="sed -i 's/^State:.*/State:       posted/' '$D/posts/01-comment.state'"
      else body="{ sed -i '/^Question:/d' '$D/posts/01-comment.state'; echo 'Question:    07' >> '$D/posts/01-comment.state'; }"; fi
      _shim mkdir "[[ \"\${@: -1}\" != */questions ]] || $body"
      PATH="$SHIM:$PATH" _resume
      _is 1 "" || { echo "$path $key" >&2; false; }
      [[ "$stderr" == *"another session has changed post 01; left alone"* ]] || { echo "$path $key: $stderr" >&2; false; }
      st=held
      [ "$key" = Question ] || st=posted
      [ "$(post_state 01 State)" = "$st" ] || { echo "$path $key: $(post_state 01 State)" >&2; false; }
      [ "$key" = State ] || [ "$(post_state 01 Question)" = 07 ]
      [ "$(find "$D/questions" -name '*.md' | wc -l | tr -d ' ')" -eq 1 ]
      [ "$(_acted_n)" -eq "$([ "$path" = ask ] && echo 1 || echo 0)" ]
    done
  done
  [ "$(pg_gh_calls)" -eq 0 ]
}

@test "resume: a send that was cut short is named, and one that goes on is not" {
  local before live
  _seed 01 staged
  _dead_marker 01
  before="$(_snap)"
  _resume
  _is 0 ""
  [ "$stderr" = "post.sh: the send of $D/posts/01-comment.state was cut short, and its text may be on the tracker; send the same file again to be asked about it" ] \
    || { echo "$stderr" >&2; false; }
  [ "$(_snap)" = "$before" ]
  sleep 30 &
  live=$!
  printf 'pid %s\nhost %s\n' "$live" "$(uname -n)" > "$D/posts/01-comment.pending"
  _resume
  kill "$live" 2>/dev/null || true
  _is 0 ""
  [ -z "$stderr" ] || { echo "$stderr" >&2; false; }
  # the sender recorded the post and ended before it removed its marker
  post_reset
  _seed 01 posted
  _dead_marker 01
  _resume
  _is 0 ""
  [ -z "$stderr" ] || { echo "$stderr" >&2; false; }
}

@test "resume: a used resend stays used when its log entry is lost" {
  _held 01 post-unconfirmed 01
  _pq 01 01 resend
  _dead_marker 01
  _crash --resume
  [ "$(_acted_n)" -eq 1 ]
  sed -i '/acted on question/d' "$CK"
  _resume
  _is 3 "01 held post-unconfirmed
$(_ask_block 02)"
  # and the mark outlives the hold that follows
  sed -i '/^Question:/d' "$D/posts/01-comment.state"
  rm "$D/questions/02-improve.md"
  _resume
  [ "$status" -eq 3 ] || { echo "rc=$status: $output $stderr" >&2; false; }
  [ "$(post_posts)" -eq 1 ]
}

@test "resume: a text edited after its review is held, not sent" {
  local opt
  for opt in release resend; do
    post_reset
    _held 01 denylist-missing 01
    _pq 01 01 "$opt"
    printf 'Another text.\n' >> "$D/posts/01-comment.md"
    pg_record "$D/posts/01-comment.md" "$D/posts/01-comment.review.md"
    _resume
    _is 3 "01 held review-stale
$(_ask_block 02)" || { echo "$opt" >&2; false; }
    [ "$(_ids "$D/questions/02-improve.md")" = 'recompose* drop' ]
    [ "$(pg_gh_calls)" -eq 0 ]
  done
}

@test "resume: gate lines are logged under the post they belong to" {
  _held 01 names-hit 01
  _pq 01 01 release
  _held 02 names-hit
  _resume
  _is 3 "01 posted $POST_URL
02 held names-hit
$(_ask_block 02)"
  [ "$(grep -c 'improve: post 01 post-gate: ' "$CK")" -eq 4 ]
  if grep 'post 02 post-gate:' "$CK"; then false; fi
}

# ---- the answers -------------------------------------------------------------------

@test "resume: release sends once, and the same post again is unchanged" {
  _hit
  DEVAGENT_UNATTENDED=1 post_send
  _is "$(pg_held)" "01 held names-hit"
  _reply 01 release
  _public
  _resume
  _is 0 "01 posted $POST_URL"
  [ "$(post_posts)" -eq 1 ]
  [ "$(sed -nE '/acted on question 01/,$ s/^- [0-9-]+ [0-9:]+  (improve: .*)$/\1/p' "$CK")" = "improve: acted on question 01 (release)
improve: post 01 post-gate: permission pass
improve: post 01 post-gate: tracker pass
improve: post 01 post-gate: names pass
improve: post 01 post-gate: review pass
improve: post 01 posted $POST_URL" ] || { cat "$CK" >&2; false; }
  [ "$(post_state 01 State)" = posted ]
  [ "$(post_state 01 Url)" = "$POST_URL" ]
  [ ! -e "$D/posts/01-comment.pending" ]
  local before
  before="$(_snap)"
  post_send
  _is 0 "01 posted unchanged"
  _resume
  _is 0 ""
  [ "$(_snap)" = "$before" ]
  [ "$(post_posts)" -eq 1 ]
}

@test "resume: a refused release holds again, and only the second answer acts" {
  local before
  _hit
  post_send
  _reply 01 release
  _resume
  _is 3 "01 held names-hit
$(_ask_block 02)"
  [ "$(post_state 01 Question)" = 02 ]
  [ "$(post_state 01 Cause)" = "names-hit hits=1 lines=3" ]
  [ ! -e "$D/posts/01-comment.pending" ]
  before="$(_snap)"
  _resume
  _is 3 "01 held names-hit
$(_ask_block 02)"
  [ "$(_snap)" = "$before" ]
  _reply 02 drop
  _resume
  _is 0 "01 closed dropped"
  [ "$(_acted_n)" -eq 2 ]
  [ "$(post_posts)" -eq 0 ]
  post_clean
}

@test "resume: recompose closes the post and the rewritten text is sent once" {
  _hit
  post_send
  _reply 01 recompose
  _resume
  _is 0 "01 closed superseded"
  [ "$(post_state 01 State)" = superseded ]
  pg_post; pg_record
  post_send
  _is 0 "02 posted $POST_URL"
  [ "$(post_posts)" -eq 1 ]
}

@test "resume: a declined text is not sent again until it is reviewed afresh" {
  _held 01 denylist-missing 01
  _pq 01 01 "(none)" "Do not post this one."
  _resume
  _is 0 "01 closed superseded"
  # a session that lost that line sends the same file and record
  local before
  before="$(_snap)"
  post_send
  _is 0 "01 closed superseded"
  [ "$stderr" = "post.sh: the operator wants another text than post 01's; the answer is in $D/questions/01-improve.md; read it" ] \
    || { echo "$stderr" >&2; false; }
  [ "$(_snap)" = "$before" ]
  [ "$(pg_gh_calls)" -eq 0 ]
  # declined at an earlier step: the answer is that step's record
  sed -i 's/^Step:.*/Step:        draft/' "$D/posts/01-comment.state"
  mv "$D/questions/01-improve.md" "$D/questions/01-draft.md"
  post_send
  _is 0 "01 closed superseded"
  [[ "$stderr" == *"the answer is in $D/questions/01-draft.md; read it" ]] || { echo "$stderr" >&2; false; }
  # the same text under a new record is a new post
  printf -- '- One word could go.\n' >> "$RECORD"
  sed -i 's/^### Recommended (0)$/### Recommended (1)/' "$RECORD"
  post_send
  _is 0 "02 posted $POST_URL"
  # stderr names the answer it goes past
  [[ "$stderr" == *"the operator wants another text than post 01's; the answer is in $D/questions/01-draft.md; read it
post.sh: post 02 has the same text under another review record, and goes on"* ]] || { echo "$stderr" >&2; false; }
  # and from then on that post decides, under either record
  RECORD="$D/posts/01-comment.review.md" post_send
  _is 0 "02 posted unchanged"
  [ -z "$stderr" ] || { echo "$stderr" >&2; false; }
  [ "$(post_posts)" -eq 1 ]
}

@test "resume: the send form names --resume only where it would act" {
  local hint="run post.sh alpha Issue-7 --resume"
  _held 01 names-hit 01
  _pq 01 01 release
  post_send
  _is "$(pg_held)" "01 held names-hit"
  [[ "$stderr" == *"question 01 is answered; $hint to act on it"* ]]
  # held by a step that is no longer the current one
  sed -i 's/^Step:.*/Step:        draft/' "$D/posts/01-comment.state"
  mv "$D/questions/01-improve.md" "$D/questions/01-draft.md"
  post_send
  _is "$(pg_held)" "01 held names-hit"
  [[ "$stderr" == *"step draft holds post 01 and the current step is improve"* && "$stderr" != *--resume* ]] \
    || { echo "$stderr" >&2; false; }
  # with no question, --resume asks one
  post_reset
  _held 01 names-hit
  post_send
  _is "$(pg_held)" "01 held names-hit"
  [[ "$stderr" == *"post 01 is held with no question; $hint to ask one"* ]]
  sed -i 's/^Step:.*/Step:        draft/' "$D/posts/01-comment.state"
  post_send
  _is 1 "01 held names-hit"
  [[ "$stderr" != *--resume* ]]
  # nor for an edit of the current step: --resume leaves edits alone
  post_reset
  post_edit_texts
  _seed 01 held
  printf '%-13s%s\n' Cause: names-hit Base-sha256: "$("$PG" hash "$BASE")" >> "$D/posts/01-comment.state"
  sed 's/^Kind:.*/Kind:        edit-body/' "$D/posts/01-comment.state" > "$D/posts/01-edit-body.state"
  rm "$D"/posts/01-comment.*
  post_edit
  _is 1 "01 held names-hit"
  [[ "$stderr" == *"held with no question"* && "$stderr" != *--resume* ]] || { echo "$stderr" >&2; false; }
}

@test "resume: posted-by-hand closes an unowned post unsent" {
  printf '%s\n' '{"name":"widgets","owner":{"login":"acme","id":2002}}' > "$GH_STUB_GATE_DIR/repo.json"
  post_send
  _is 3 "01 held unowned
$(_ask_block 01)"
  _reply 01 posted-by-hand
  _resume
  _is 0 "01 closed posted-by-hand"
  [ "$(post_state 01 State)" = posted-by-hand ]
  [ "$(post_posts)" -eq 0 ]
}

@test "resume: drop closes the post and it stays dropped" {
  _hit
  post_send
  _reply 01 drop
  _resume
  _is 0 "01 closed dropped"
  [ "$(grep -cE 'improve: post 01 closed dropped$' "$CK")" -eq 1 ]
  post_send
  _is 0 "01 dropped unchanged"
  [ "$(find "$D/questions" -name '*.md' | wc -l | tr -d ' ')" -eq 1 ]
  [ "$(post_posts)" -eq 0 ]
}

@test "resume: the bound question decides, and text is passed on" {
  local rec="$D/questions/01-improve.md"
  # newer done answers of the step: another post's, and the step's own
  _held 01 names-hit 01
  _pq 01 01 drop
  _pq 02 09 release
  _pq 03 01 release
  sed -i 's|^posts/01-comment.md$|analysis/x.md|' "$D/questions/03-improve.md"
  _resume
  _is 0 "01 closed dropped"
  [ "$(_acted_n)" -eq 1 ]
  [ -z "$stderr" ]
  # a text alone
  post_reset
  _held 01 names-hit 01
  _pq 01 01 "(none)" "Say it in one line."
  _resume
  _is 0 "01 closed superseded"
  grep -qE 'improve: acted on question 01 \(text\)$' "$CK"
  [ "$stderr" = "post.sh: the operator's text is in $rec; read it" ]
  [ "$(pg_gh_calls)" -eq 0 ]
  # an option with a text
  post_reset
  _held 01 names-hit 01
  _pq 01 01 release "It is public now."
  _resume
  _is 0 "01 posted $POST_URL"
  [[ "$stderr" == *"post.sh: the operator's text is in $rec; read it"* ]]
}

@test "resume: two posts, one live question, each its own answer" {
  _hit
  _seed 01 held
  printf '%-13s%s\n' Cause: 'names-hit hits=1 lines=3' Question: 01 >> "$D/posts/01-comment.state"
  _pq 01 01 release
  _held 02 names-hit 02
  _pq 02 02
  _resume
  _is 3 "01 held names-hit
02 held names-hit
$(_ask_block 02)"
  [ -z "$(post_state 01 Question)" ]
  _done "$D/questions/02-improve.md" drop
  _resume
  _is 3 "01 held names-hit
02 closed dropped
$(_ask_block 03)"
  [ "$(post_state 01 State)" = held ]
  [ "$(post_state 01 Question)" = 03 ]
  [ "$(post_posts)" -eq 0 ]
}

@test "resume: answer-for-step passes over a post held twice, before and after" {
  local own="$D/questions/01-improve.md"
  _door() {
    run --separate-stderr "$PLUGIN_ROOT/scripts/answer-for-step.sh" alpha Issue-7 improve --blocking
    _is 0 "$own"$'\t'a || { echo "$1" >&2; return 1; }
  }
  _own 01
  _done "$own" a
  _hit
  post_send
  _reply 02 release
  _door "first answer"
  [[ "$stderr" == *"question 02 is a held comment's"* ]]
  _resume
  _is 3 "01 held names-hit
$(_ask_block 03)"
  _door "held again"
  [ -z "$stderr" ]
  _reply 03 drop
  _door "second answer"
  _resume
  _is 0 "01 closed dropped"
  _door "closed"
  [ -z "$stderr" ]
}

# ---- the order of each act ---------------------------------------------------------

@test "resume: an answer that cannot be logged is not acted on" {
  _held 01 names-hit 01
  _pq 01 01 release
  _shim mv "[[ \"\${@: -1}\" != */checklist.md ]] || exit 1"
  PATH="$SHIM:$PATH" _resume
  _is 1 ""
  [ "$(pg_gh_calls)" -eq 0 ]
  [ "$(post_state 01 State)" = held ]
  [ ! -e "$D/posts/01-comment.pending" ]
  [ "$(_acted_n)" -eq 0 ]
  # nothing was used up: the same answer still acts
  _resume
  _is 0 "01 posted $POST_URL"
}

@test "resume: an answer another session used is not used again" {
  _held 01 names-hit 01
  _pq 01 01 release
  _shim mkdir "[[ \"\${@: -1}\" != */questions ]] || grep -q 'acted on question' '$CK' || echo '- 2026-12-29 10:00  improve: acted on question 01 (release)' >> '$CK'"
  PATH="$SHIM:$PATH" _resume
  _is 1 ""
  [ "$(pg_gh_calls)" -eq 0 ]
  [ "$(_acted_n)" -eq 1 ]
  [ "$(post_state 01 State)" = held ]
}

@test "resume: the marker is taken under the lock and the sidecar says held during the call" {
  local seen="$BATS_TEST_TMPDIR/seen" opt
  _stub_verb "cp '$D/posts/01-comment.state' '$seen/state'; kill -0 \"\$(sed -n 's/^pid //p' '$D/posts/01-comment.pending')\" && : > '$seen/alive'; [ -e '$D/questions/.lock' ] || : > '$seen/unlocked'; echo '$POST_URL'; exit 0"
  _shim ln "[[ \"\${@: -1}\" != *.pending ]] || [ ! -e '$D/questions/.lock' ] || : > '$seen/locked'"
  for opt in release resend; do
    post_reset
    rm -rf "$seen"; mkdir "$seen"
    _held 01 post-unconfirmed 01
    _pq 01 01 "$opt"
    [ "$opt" = release ] || _dead_marker 01
    PATH="$SHIM:$PATH" POST_SH="$TREE/scripts/post.sh" _resume
    _is 0 "01 posted $POST_URL" || { echo "$opt" >&2; false; }
    [ -e "$seen/locked" ] && [ -e "$seen/alive" ] && [ -e "$seen/unlocked" ] || { ls "$seen" >&2; echo "$opt" >&2; false; }
    grep -qE '^State: +held$' "$seen/state"
  done
}

@test "resume: a close is recorded before its marker is removed" {
  _held 01 post-unconfirmed 01
  _pq 01 01 drop
  _dead_marker 01
  _shim rm "[[ \"\${@: -1}\" != *.pending ]] || cp '$D/posts/01-comment.state' '$BATS_TEST_TMPDIR/at-rm'"
  PATH="$SHIM:$PATH" _resume
  _is 0 "01 closed dropped"
  grep -qE '^State: +dropped$' "$BATS_TEST_TMPDIR/at-rm"
  [ ! -e "$D/posts/01-comment.pending" ]
}

@test "resume: a trust code from the verb leaves the post held and is the exit" {
  _held 01 denylist-missing 01
  _pq 01 01 release
  _stub_verb "exit $(_code host)"
  POST_SH="$TREE/scripts/post.sh" _resume
  _is "$(_code host)" "01 held denylist-missing"
  [ "$(post_state 01 State)" = held ]
  [ ! -e "$D/posts/01-comment.pending" ]
  [ "$(_acted_n)" -eq 1 ]
  POST_SH="$TREE/scripts/post.sh" _resume
  _is 3 "01 held denylist-missing
$(_ask_block 02)"
}
