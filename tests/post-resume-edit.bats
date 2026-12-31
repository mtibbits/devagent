#!/usr/bin/env bats
# #1374: scripts/post.sh --resume on a held edit-body post, which acts once on
# the operator's answer and never writes over a body that is not the edit's
# stored base. Untagged: the Git Bash shard runs tests/post.bats only. Every test
# runs under post_setup (tests/lib/post-fixture.bash): its own DA_HOME and HOME, a
# fixture denylist, the gh-stub first on PATH. No test edits a real issue.

bats_require_minimum_version 1.5.0   # run --separate-stderr
load 'lib/bats-helpers'
load 'lib/post-fixture'

setup() {
  post_setup
}

MADE='an earlier attempt was never confirmed, so the edit may already have been made'

# _eq <NN>: improve's question <NN>.
_eq() { printf '%s\n' "$D/questions/$1-improve.md"; }

# _estate <Key>: a header value of edit 01's sidecar.
_estate() { post_state 01 "$1" edit-body; }

# _base_sum: the checksum of edit 01's stored base.
_base_sum() { sha256sum < "$D/posts/01-edit-body.base.md"; }

# _no_calls: forget the gh calls made so far.
_no_calls() { rm -f "$GH_STUB_ARGV_LOG"; }

# _named_held: the edit whose name is on the denylist, sent and held on question
# 01.
_named_held() {
  _edit_named
  post_edit
  _is 3 "01 held names-hit
$(_ask_block 01)"
}

# _unconfirmed_held: an edit whose write failed after the tracker took it, held on
# question 01.
_unconfirmed_held() {
  post_edit_texts
  echo 1 > "$GH_STUB_GATE_DIR/issue.patch.rc"
  post_edit
  _is 3 "01 held post-unconfirmed
$(_ask_block 01)"
  rm "$GH_STUB_GATE_DIR/issue.patch.rc"
  [ "$(pg_patches)" -eq 1 ]
}

# _held_edit <NN> <cause> [<QQ>]: a held edit made by hand, with its staged copies.
_held_edit() {
  local p="$D/posts/$1-edit-body"
  post_edit_texts
  mkdir -p "$D/posts"
  printf '%-13s%s\n' State: held Step: improve Kind: edit-body Target: "$POST_TARGET" \
    Sha256: "$("$PG" hash "$POST")" Base-sha256: "$("$PG" hash "$BASE")" Cause: "$2" > "$p.state"
  [ -z "${3:-}" ] || printf '%-13s%s\n' Question: "$3" >> "$p.state"
  cp "$POST" "$p.md"
  cp "$RECORD" "$p.review.md"
  cp "$BASE" "$p.base.md"
}

# _peq <the arguments of _pq>: _pq's record, about an edit.
_peq() {
  _pq "$@"
  sed -i "s|^posts/$2-comment.md\$|posts/$2-edit-body.md|" "$(_eq "$1")"
}

@test "edit: a release over a changed body asks again and writes nothing" {
  local sum
  _named_held
  sum="$(_base_sum)"
  _public
  _edit_other
  _reply 01 release
  _resume
  _is 3 "01 held body-changed
$(_ask_block 02)"
  [ "$(_ids "$(_eq 02)")" = 'recompose* drop' ]
  if grep -qF 'may already have been made' "$(_eq 02)"; then cat "$(_eq 02)" >&2; false; fi
  [ -z "$(_estate Unconfirmed)" ]
  [ "$(pg_patches)" -eq 0 ]
  [ "$(_base_sum)" = "$sum" ]
  _reply 02 drop
  _resume
  _is 0 "01 closed dropped"
  _no_calls
  post_edit
  _is 0 "01 dropped unchanged"
  [ "$(pg_gh_calls)" -eq 0 ]
  [ ! -e "$(_eq 03)" ]
  [ "$(pg_patches)" -eq 0 ]
}

@test "edit: an edit already on the issue closes as posted" {
  local sum
  # nothing is written, so the name that is still private does not matter
  _named_held
  sum="$(_base_sum)"
  pg_issue_body "$POST"
  _reply 01 release
  _resume
  _is 0 "01 posted $POST_EDIT_URL"
  [ "$(pg_patches)" -eq 0 ]
  [ "$(_base_sum)" = "$sum" ]
  # the first attempt landed
  post_reset
  _unconfirmed_held
  sum="$(_base_sum)"
  _reply 01 resend
  _resume
  _is 0 "01 posted $POST_EDIT_URL"
  [ "$(pg_patches)" -eq 1 ]
  [ "$(_base_sum)" = "$sum" ]
  [ ! -e "$D/posts/01-edit-body.pending" ]
}

@test "edit: over a marker only resend may write" {
  local leg
  for leg in release recompose text; do
    post_reset
    _named_held
    _dead_marker 01 edit-body
    if [ "$leg" = text ]; then _done "$(_eq 01)" "(none)" "I am not sure."; else _reply 01 "$leg"; fi
    _no_calls
    _resume
    _is 3 "01 held post-unconfirmed
$(_ask_block 02)" || { echo "$leg" >&2; false; }
    [ "$(_ids "$(_eq 02)")" = 'posted-by-hand* resend drop' ]
    [ "$(pg_gh_calls)" -eq 0 ]
    [ -e "$D/posts/01-edit-body.pending" ]
    [ "$(_acted_n)" -eq 1 ]
  done
}

# _says_made <QQ>: the edit is held body-changed on question <QQ>, which says that
# it may already have been made and offers posted-by-hand; nothing was written but
# the first attempt, and the answer posted-by-hand closes the edit.
_says_made() {
  _is 3 "01 held body-changed
$(_ask_block "$1")"
  [ "$(_ids "$(_eq "$1")")" = 'recompose* posted-by-hand drop' ] || { _ids "$(_eq "$1")" >&2; return 1; }
  grep -qF "Post 01, an edit of the body of acme/widgets#7, was not sent again: body-changed; $MADE. What should" "$(_eq "$1")" \
    || { cat "$(_eq "$1")" >&2; return 1; }
  grep -qF 'The edit was made; the post closes as posted-by-hand.' "$(_eq "$1")"
  [ "$(_estate Unconfirmed)" = yes ]
  [ "$(pg_patches)" -eq 1 ]
  _reply "$1" posted-by-hand
  _resume
  _is 0 "01 closed posted-by-hand"
}

@test "edit: after an unconfirmed attempt a changed body says so" {
  _unconfirmed_held
  _edit_other
  _reply 01 resend
  _resume
  _says_made 02
  # another cause in between does not lose it
  post_reset
  _unconfirmed_held
  _edit_other
  echo 1 > "$GH_STUB_GATE_DIR/issue.rc"
  _reply 01 resend
  _resume
  _is 3 "01 held tracker-unavailable
$(_ask_block 02)"
  [ "$(_ids "$(_eq 02)")" = 'release* drop' ]
  if grep -qF 'may already have been made' "$(_eq 02)"; then cat "$(_eq 02)" >&2; false; fi
  rm "$GH_STUB_GATE_DIR/issue.rc"
  _reply 02 release
  _resume
  _says_made 03
}

@test "edit: recompose closes the edit and the rebuilt one is sent once" {
  post_edit_texts
  _edit_other
  post_edit
  _is 3 "01 held body-changed
$(_ask_block 01)"
  _reply 01 recompose
  _resume
  _is 0 "01 closed superseded"
  _no_calls
  post_edit
  _is 0 "01 closed superseded"
  [ "$(pg_gh_calls)" -eq 0 ]
  BASE="$OTHER"
  sed 's/old line/new line/' "$BASE" > "$POST"
  pg_record
  post_edit
  _is 0 "02 posted $POST_EDIT_URL"
  [ "$(pg_patches)" -eq 1 ]
  cmp "$POST" "$GH_STUB_GATE_DIR/issue.body"
}

@test "edit: a damaged base sends nothing and names the file" {
  local leg base="$D/posts/01-edit-body.base.md" q
  q="$(_eq 03)"
  for leg in deleted changed; do
    post_reset
    _named_held
    _reply 01 release
    _held 02 names-hit 02
    _pq 02 02 drop
    if [ "$leg" = deleted ]; then rm "$base"; else sed -i 's/old line/odd line/' "$base"; fi
    _no_calls
    _resume
    _is 3 "01 held base-damaged
02 closed dropped
$(_ask_block 03)" || { echo "$leg" >&2; false; }
    [[ "$stderr" == *"post.sh: $base is not the base this edit was made from; edit 01 is not sent"* ]]
    [ "$(pg_gh_calls)" -eq 0 ]
    [ ! -e "$D/posts/01-edit-body.pending" ]
    # shellcheck disable=SC2016  # the backticks are the question's markdown
    grep -qxF 'The stored base of this edit is missing, or is not the body the edit was made from: `posts/01-edit-body.base.md` (`base-damaged`).' "$q"
    grep -qF 'Read the body again, rebuild the edit, review it afresh and post it as a new post; this post closes as superseded.' "$q"
    # its Evidence is the post's text alone, so it is still read as a post's
    [ "$( _lib; question_post "$q"; printf '%s' "$_QP_PATH" )" = posts/01-edit-body.md ]
    [ "$(_ids "$q")" = 'recompose* drop' ]
    _reply 03 recompose
    _resume
    _is 0 "01 closed superseded"
  done
  # a resend: the marker goes, so that recompose can close the post
  post_reset
  _unconfirmed_held
  sed -i 's/old line/odd line/' "$base"
  _reply 01 resend
  _no_calls
  _resume
  _is 3 "01 held base-damaged
$(_ask_block 02)"
  [ "$(pg_gh_calls)" -eq 0 ]
  [ ! -e "$D/posts/01-edit-body.pending" ]
  [ "$(_estate Unconfirmed)" = yes ]
  _reply 02 recompose
  _resume
  _is 0 "01 closed superseded"
}

@test "edit: an identical rebuild needs a record of its own" {
  _named_held
  _public
  _reply 01 release
  rm "$D/posts/01-edit-body.base.md"
  _resume
  _is 3 "01 held base-damaged
$(_ask_block 02)"
  _reply 02 recompose
  _resume
  _is 0 "01 closed superseded"
  post_edit
  _is 0 "01 closed superseded"
  [ "$(pg_patches)" -eq 0 ]
  printf 'Base-read: 2026-12-30T10:00:00Z\n' >> "$RECORD"
  post_edit
  _is 0 "02 posted $POST_EDIT_URL"
  [ "$(pg_patches)" -eq 1 ]
}

@test "edit: a comment and an edit are each acted on by their own answer" {
  _hit
  _seed 01 held
  printf '%-13s%s\n' Cause: 'names-hit hits=1 lines=3' Question: 01 >> "$D/posts/01-comment.state"
  _pq 01 01 release
  _held_edit 02 names-hit 02
  _peq 02 02
  _resume
  _is 3 "01 held names-hit
02 held names-hit
$(_ask_block 02)"
  [ -z "$(post_state 01 Question)" ]
  _done "$(_eq 02)" drop
  _resume
  _is 3 "01 held names-hit
02 closed dropped
$(_ask_block 03)"
  [ "$(post_state 02 State edit-body)" = dropped ]
  [ "$(post_state 01 State)" = held ]
  grep -qxF 'posts/01-comment.md' "$(_eq 03)"
  [ "$(post_posts)" -eq 0 ]
  [ "$(pg_patches)" -eq 0 ]
}

@test "edit: the release sends the staged copies" {
  local args="$BATS_TEST_TMPDIR/args"
  _named_held
  _reply 01 release
  rm "$POST" "$RECORD" "$BASE"
  _stub_verb "printf '%s\n' \"\$@\" > '$args'; echo '$POST_EDIT_URL'; exit 0" edit-body
  POST_SH="$TREE/scripts/post.sh" _resume
  _is 0 "01 posted $POST_EDIT_URL"
  [ "$(cat "$args")" = "edit-body
acme/widgets
7
--project
alpha
--issue
Issue-7
--file
$D/posts/01-edit-body.md
--base
$D/posts/01-edit-body.base.md
--review
$D/posts/01-edit-body.review.md" ] || { cat "$args" >&2; false; }
}

@test "edit: a sidecar with no usable Base-sha256 fails and changes nothing" {
  local how before sc="$D/posts/01-edit-body.state"
  for how in missing malformed; do
    post_reset
    _held_edit 01 names-hit 05
    _held 02 names-hit 01
    _pq 01 02
    if [ "$how" = missing ]; then sed -i '/^Base-sha256:/d' "$sc"; else sed -i 's/^Base-sha256:.*/Base-sha256: frob/' "$sc"; fi
    before="$(_snap)"
    _resume
    _is 1 "02 held names-hit" || { echo "$how" >&2; false; }
    [[ "$stderr" == *"$sc has no usable Base-sha256; the post is left alone"* ]] || { echo "$how: $stderr" >&2; false; }
    [ "$(_snap)" = "$before" ]
  done
}

@test "edit: another step's edit is left alone" {
  local before
  _held_edit 01 names-hit 01
  sed -i 's/^Step:.*/Step:        draft/' "$D/posts/01-edit-body.state"
  before="$(_snap)"
  _resume
  _is 0 ""
  [ "$stderr" = "post.sh: edit 01 is held by step draft, not by improve; left alone" ] || { echo "$stderr" >&2; false; }
  [ "$(_snap)" = "$before" ]
}

@test "edit: the send form names --resume for a held edit" {
  local hint="run post.sh alpha Issue-7 --resume" sc="$D/posts/01-edit-body.state"
  _held_edit 01 names-hit 01
  _peq 01 01 release
  post_edit
  _is "$(pg_held)" "01 held names-hit"
  [[ "$stderr" == *"question 01 is answered; $hint to act on it"* ]] || { echo "$stderr" >&2; false; }
  # held by a step that is no longer the current one
  sed -i 's/^Step:.*/Step:        draft/' "$sc"
  mv "$(_eq 01)" "$D/questions/01-draft.md"
  post_edit
  _is "$(pg_held)" "01 held names-hit"
  [[ "$stderr" == *"step draft holds edit 01 and the current step is improve"* && "$stderr" != *--resume* ]] \
    || { echo "$stderr" >&2; false; }
  # with no question, --resume asks one
  post_reset
  _held_edit 01 names-hit
  post_edit
  _is "$(pg_held)" "01 held names-hit"
  [[ "$stderr" == *"edit 01 is held with no question; $hint to ask one"* ]] || { echo "$stderr" >&2; false; }
  sed -i 's/^Step:.*/Step:        draft/' "$sc"
  post_edit
  _is 1 "01 held names-hit"
  [[ "$stderr" != *--resume* ]]
}

# ---- the two readers ---------------------------------------------------------------

@test "edit: answer-for-step passes over an edit's answers" {
  local own
  own="$(_eq 01)"
  _door() {
    run --separate-stderr "$PLUGIN_ROOT/scripts/answer-for-step.sh" alpha Issue-7 improve --blocking
    _is 0 "$own"$'\t'a || { echo "$1" >&2; return 1; }
    [ "$stderr" = "${2:-}" ] || { echo "$1: $stderr" >&2; return 1; }
  }
  _own 01
  _done "$own" a
  _edit_named
  post_edit
  _is 3 "01 held names-hit
$(_ask_block 02)"
  _door "before the first answer"
  _reply 02 release
  _door "first answer" "answer-for-step.sh: question 02 is a held edit's (posts/01-edit-body.md) and is answered; run post.sh alpha Issue-7 --resume first"
  _resume
  _is 3 "01 held names-hit
$(_ask_block 03)"
  _door "held again"
  _reply 03 drop
  _resume
  _is 0 "01 closed dropped"
  _door "closed"
}

# _staged <base> <text> <status> <stdout>: post-staged.sh's answer for the two
# files; it writes nothing.
_staged() {
  local before
  before="$(_snap)"
  run --separate-stderr "$PLUGIN_ROOT/scripts/post-staged.sh" alpha Issue-7 --base "$1" --file "$2"
  _is "$3" "$4" || return 1
  [ "$(_snap)" = "$before" ] || { echo "post-staged.sh wrote something" >&2; return 1; }
}

@test "post-staged: prints staged, superseded or none" {
  local n
  _edit_named
  [ ! -e "$D/posts" ]
  _staged "$BASE" "$POST" 0 none
  post_edit
  _staged "$BASE" "$POST" 0 "staged 01 held"
  # both files count: a newer base, or a newer text, was never staged
  _edit_other
  _staged "$OTHER" "$POST" 0 none
  _staged "$BASE" "$OTHER" 0 none
  _reply 01 drop
  _resume
  _staged "$BASE" "$POST" 0 "staged 01 dropped"
  post_reset
  _named_held
  _reply 01 recompose
  _resume
  _staged "$BASE" "$POST" 0 "superseded 01"
  # a live post beside a superseded one, whichever is newer
  sed 's/^State:.*/State:       posted/' "$D/posts/01-edit-body.state" > "$D/posts/02-edit-body.state"
  _staged "$BASE" "$POST" 0 "staged 02 posted"
  cp "$D/posts/01-edit-body.state" "$D/posts/03-edit-body.state"
  _staged "$BASE" "$POST" 0 "staged 02 posted"
  # the newest is by number: the names sort 100 before 99
  for n in 100 99; do cp "$D/posts/02-edit-body.state" "$D/posts/$n-edit-body.state"; done
  _staged "$BASE" "$POST" 0 "staged 100 posted"
  sed -i 's/^State:.*/State:       superseded/' "$D"/posts/*.state
  _staged "$BASE" "$POST" 0 "superseded 100"
}

@test "post-staged: a rebuild that was cut short is told of the operator's answer" {
  local want="the operator wants another text than edit 01's; the answer is in $D/questions/01-improve.md; read it"
  _named_held
  _staged "$BASE" "$POST" 0 "staged 01 held"
  [ -z "$stderr" ]
  echo "Leave the second line out altogether." > "$BATS_TEST_TMPDIR/words"
  env -u DEVAGENT_UNATTENDED bash "$PLUGIN_ROOT/scripts/answer.sh" alpha Issue-7 01 --text-file "$BATS_TEST_TMPDIR/words"
  _resume
  _is 0 "01 closed superseded"
  # before the files are written again
  _staged "$BASE" "$POST" 0 "superseded 01"
  [ "$stderr" = "post-staged.sh: $want" ] || { echo "$stderr" >&2; false; }
  # after: the new text was never staged, and the answer still stands
  _edit_other
  _staged "$BASE" "$OTHER" 0 none
  [ "$stderr" = "post-staged.sh: $want" ] || { echo "$stderr" >&2; false; }
  # a newer edit took its place
  sed 's/^State:.*/State:       posted/' "$D/posts/01-edit-body.state" > "$D/posts/02-edit-body.state"
  _staged "$BASE" "$OTHER" 0 none
  [ -z "$stderr" ] || { echo "$stderr" >&2; false; }
}

@test "post-staged: what it cannot tell is exit 1 with an empty stdout" {
  local key sc="$D/posts/01-edit-body.state"
  _edit_named
  _staged "$BATS_TEST_TMPDIR/no-such" "$POST" 1 ""
  [[ "$stderr" == *"cannot tell: cannot hash $BATS_TEST_TMPDIR/no-such"* ]] || { echo "$stderr" >&2; false; }
  _staged "$BASE" "$BATS_TEST_TMPDIR/no-such" 1 ""
  # the sidecar is another edit's, which does not make it less unreadable
  for key in State Sha256 Base-sha256; do
    post_reset
    _held_edit 01 names-hit
    sed -i "/^$key:/d" "$sc"
    _staged "$POST" "$POST" 1 ""
    [[ "$stderr" == *"cannot tell: $sc has no usable $key"* ]] || { echo "$key: $stderr" >&2; false; }
  done
  rm "$sc"
  mkdir "$sc"
  _staged "$BASE" "$POST" 1 ""
  [[ "$stderr" == *"cannot tell: cannot read $sc"* ]] || { echo "$stderr" >&2; false; }
  rm -r "$D/posts"
  : > "$D/posts"
  _staged "$BASE" "$POST" 1 ""
}

@test "post-staged: a wrong call is exit 2" {
  local -a call
  local c
  _edit_named
  for c in "" "alpha Issue-7" "alpha Issue-7 --base $BASE" "alpha Issue-7 --file $POST" "alpha --base $BASE --file $POST" \
           "alpha Issue-7 x --base $BASE --file $POST" "alpha Issue-7 --base $BASE --base $BASE --file $POST" \
           "alpha Issue-7 --base $BASE --file $POST --file $POST" "alpha Issue-7 --base $BASE --file" \
           "alpha Issue-7 --base $BASE --file $POST --frob" "nosuch Issue-7 --base $BASE --file $POST" \
           "alpha ../Issue-7 --base $BASE --file $POST" "alpha Issue-9 --base $BASE --file $POST"; do
    read -ra call <<<"$c"
    run --separate-stderr "$PLUGIN_ROOT/scripts/post-staged.sh" "${call[@]}"
    _is 2 "" || { echo "call: $c" >&2; false; }
    [ "$stderr" = 'post-staged.sh: usage: post-staged.sh <project> <issue> --base <base> --file <text>' ] || { echo "call: $c: $stderr" >&2; false; }
  done
}

# ---- the page (skills/next/references/tracker-posts.md) ------------------------------

@test "edit: the page's own commands, run in order, send an edit" {
  local page="$PLUGIN_ROOT/skills/next/references/tracker-posts.md" a="$D/analysis" i c
  local -a cmd
  mapfile -t cmd < <(sed -n "/^## Sending an edit of an issue's body\$/,/^## Entering/p" "$page" | sed -nE 's/^       (bash|printf) /\1 /p')
  [ "${#cmd[@]}" -eq 4 ] || { printf '%s\n' "${cmd[@]}" >&2; false; }
  for i in 0 1 2 3; do
    c="${cmd[$i]}"
    c="${c//<project>/alpha}" c="${c//<issue>/Issue-7}" c="${c//<repo>/acme/widgets}" c="${c//<n>/7}"
    c="${c//<base>/$a/edit-improve-7.base.md}" c="${c//<post>/$a/edit-improve-7.md}" c="${c//<record>/$a/edit-improve-7-review.md}"
    [[ "$c" != *\<* ]] || { echo "a placeholder is left: $c" >&2; false; }
    cmd[i]="$c"
  done
  export CLAUDE_PLUGIN_ROOT="$PLUGIN_ROOT"
  post_edit_texts
  mkdir -p "$a"
  # 2: the base is the issue's body as it is
  pg_run bash -c "${cmd[1]}"
  _is 0 ""
  cmp "$BASE" "$a/edit-improve-7.base.md"
  # 3
  sed 's/old line/new line/' "$a/edit-improve-7.base.md" > "$a/edit-improve-7.md"
  # 4: the record, then the lines the template makes the reviewer return
  pg_run bash -c "${cmd[2]}"
  _is 0 ""
  sed -n 's/^    //p' "$PLUGIN_ROOT/templates/redteam_post.md" | sed -e 's/<Light|Standard>/Light/' -e 's/<N>/0/' \
    >> "$a/edit-improve-7-review.md"
  # 1: all three are there and were never staged
  pg_run bash -c "${cmd[0]}"
  _is 0 none
  # 5
  pg_run bash -c "${cmd[3]}"
  _is 0 "01 posted $POST_EDIT_URL"
  [ "$(pg_patches)" -eq 1 ]
  cmp "$a/edit-improve-7.md" "$GH_STUB_GATE_DIR/issue.body"
  # entered again
  pg_run bash -c "${cmd[0]}"
  _is 0 "staged 01 posted"
  pg_run bash -c "${cmd[3]}"
  _is 0 "01 posted unchanged"
  [ "$(pg_patches)" -eq 1 ]
}
