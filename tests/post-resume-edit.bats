#!/usr/bin/env bats
# #1374: scripts/post.sh --resume on a held edit-body post, which acts once on
# the operator's answer and never writes over a body that is not the edit's
# stored base, and scripts/post-draft.sh, which writes a post's draft files.
# Untagged: the Git Bash shard has one test of each in tests/post.bats. Every test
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

# _held_edit <NN> [<QQ>]: an edit held on names-hit, made by hand, with its staged
# copies.
_held_edit() {
  local p="$D/posts/$1-edit-body"
  post_edit_texts
  _seed "$1" held "" "" edit-body
  printf '%-13s%s\n' Base-sha256: "$("$PG" hash "$BASE")" Cause: names-hit >> "$p.state"
  [ -z "${2:-}" ] || printf '%-13s%s\n' Question: "$2" >> "$p.state"
  cp "$BASE" "$p.base.md"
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
    _held_edit 01 01
    if [ "$leg" = text ]; then _pq 01 01 "(none)" "I am not sure." edit-body; else _pq 01 01 "$leg" "" edit-body; fi
    _dead_marker 01 edit-body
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
    _held_edit 01 01
    _pq 01 01 release "" edit-body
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
  grep -qF "was not sent again: base-damaged; $MADE." "$(_eq 02)"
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
  _held_edit 02 02
  _pq 02 02 "" "" edit-body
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
    _held_edit 01 05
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
  _held_edit 01 01
  sed -i 's/^Step:.*/Step:        draft/' "$D/posts/01-edit-body.state"
  before="$(_snap)"
  _resume
  _is 0 ""
  [ "$stderr" = "post.sh: edit 01 is held by step draft, not by improve; left alone" ] || { echo "$stderr" >&2; false; }
  [ "$(_snap)" = "$before" ]
}

@test "edit: the send form names --resume for a held edit" {
  local hint="run post.sh alpha Issue-7 --resume" sc="$D/posts/01-edit-body.state"
  _held_edit 01 01
  _pq 01 01 release "" edit-body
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
  _held_edit 01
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

# ---- the drafts (scripts/post-draft.sh) ---------------------------------------------

# _draft <status> <stdout> [<arg>...]: post-draft.sh, through pg_run; with no
# argument, its edit form for the fixture's target.
_draft() {
  local want="$1" out="$2"
  shift 2
  [ $# -gt 0 ] || set -- --edit "$NAME" --target "$POST_TARGET"
  pg_run "$PLUGIN_ROOT/scripts/post-draft.sh" alpha Issue-7 "$@"
  _is "$want" "$out"
}

# _drafts: the edit of post_edit_texts as a step holds it, in analysis/, and BASE,
# POST and RECORD name those files.
_drafts() {
  local a="$D/analysis"
  NAME=edit-improve-7
  mkdir -p "$a"
  cp "$BASE" "$a/$NAME.base.md"; cp "$POST" "$a/$NAME.md"; cp "$RECORD" "$a/$NAME-review.md"
  BASE="$a/$NAME.base.md" POST="$a/$NAME.md" RECORD="$a/$NAME-review.md"
}

# _set_state <NN> <state>
_set_state() { sed -i "s/^State:.*/State:       $2/" "$D/posts/$1-edit-body.state"; }

@test "post-draft: a staged edit is left alone, and any other starts afresh" {
  local before st n
  _edit_named
  _drafts
  post_edit
  _is 3 "01 held names-hit
$(_ask_block 01)"
  _no_calls
  before="$(_snap)"
  for st in held posted posted-by-hand dropped staged; do
    _set_state 01 "$st"
    _draft 0 "staged 01 $st"
  done
  _set_state 01 held
  [ "$(_snap)" = "$before" ]
  [ "$(pg_gh_calls)" -eq 0 ]
  # the newest is by number: the names sort 100 before 99
  for n in 100 99; do cp "$D/posts/01-edit-body.state" "$D/posts/$n-edit-body.state"; done
  _draft 0 "staged 100 held"
  rm "$D"/posts/100-* "$D"/posts/99-*
  # another repo's issue of the same number is another edit
  sed -i 's/^Target:.*/Target:      other\/repo#7/' "$D/posts/01-edit-body.state"
  _draft 0 fresh
  [ ! -e "$RECORD" ]
  cmp "$BASE" "$POST"
  grep -qF 'The old line.' "$POST"
}

@test "post-draft: both files count, and a missing one starts afresh" {
  _edit_named
  _drafts
  post_edit
  _is 3 "01 held names-hit
$(_ask_block 01)"
  # a text that was never staged
  echo 'one more line' >> "$POST"
  _draft 0 fresh
  cmp "$BASE" "$POST"
  # the staged text beside a newer base
  cp "$D/posts/01-edit-body.md" "$POST"
  echo 'a newer line' >> "$BASE"
  _draft 0 fresh
  # a missing file, and no draft at all
  cp "$D/posts/01-edit-body.md" "$POST"
  rm "$BASE"
  _draft 0 fresh
  rm -r "$D/analysis"
  _draft 0 fresh
  cmp "$BASE" "$POST"
  [ ! -e "$RECORD" ]
  [ "$(pg_patches)" -eq 0 ]
}

@test "post-draft: the operator's answer reaches a rebuild cut short at any point" {
  local want
  _edit_named
  _drafts
  post_edit
  _is 3 "01 held names-hit
$(_ask_block 01)"
  echo "Leave the second line out altogether." > "$BATS_TEST_TMPDIR/words"
  env -u DEVAGENT_UNATTENDED bash "$PLUGIN_ROOT/scripts/answer.sh" alpha Issue-7 01 --text-file "$BATS_TEST_TMPDIR/words"
  _resume
  _is 0 "01 closed superseded"
  want="fresh
answer $D/questions/01-improve.md"
  _draft 0 "$want"
  # ended with the new text written and no record; with a record; with no text;
  # with no base; with nothing left
  echo 'half a text' >> "$POST"
  _draft 0 "$want"
  _draft 0 "" --record "$NAME"
  _draft 0 "$want"
  rm "$POST"; _draft 0 "$want"
  rm "$BASE"; _draft 0 "$want"
  rm -r "$D/analysis"; _draft 0 "$want"
  # an edit of another issue is not the rebuild; the rebuilt one is
  sed -e 's/^State:.*/State:       posted/' -e 's/^Target:.*/Target:      acme\/widgets#9/' \
    "$D/posts/01-edit-body.state" > "$D/posts/02-edit-body.state"
  _draft 0 "$want"
  sed 's/^State:.*/State:       posted/' "$D/posts/01-edit-body.state" > "$D/posts/03-edit-body.state"
  echo 'another edit' >> "$POST"
  _draft 0 fresh
}

@test "post-draft: --record starts the record the gate reads" {
  local sha
  post_edit_texts
  _drafts
  sha="$("$PG" hash "$POST")"
  _draft 0 "" --record "$NAME"
  [ "$(sed -n 1p "$RECORD")" = "Reviewed-sha256: $sha" ]
  [[ "$(sed -n 2p "$RECORD")" =~ ^Base-read:\ [0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9:]{8}Z$ ]]
  [ "$(wc -l < "$RECORD")" -eq 2 ]
  # a comment has no base
  cp "$POST" "$D/analysis/post-improve-7-2.md"
  _draft 0 "" --record post-improve-7-2
  [ "$(cat "$D/analysis/post-improve-7-2-review.md")" = "Reviewed-sha256: $sha" ]
  _draft 1 "" --record post-improve-8
  [[ "$stderr" == *"cannot read $D/analysis/post-improve-8.md"* ]]
  [ ! -e "$D/analysis/post-improve-8-review.md" ]
}

@test "post-draft: when it cannot tell or cannot read the issue, no draft is touched" {
  local key before sc="$D/posts/01-edit-body.state"
  _edit_named
  _drafts
  post_edit
  echo 'one more line' >> "$POST"
  cp "$sc" "$BATS_TEST_TMPDIR/sc"
  for key in Sha256 Base-sha256; do
    sed -i "/^$key:/d" "$sc"
    before="$(_snap)"
    _draft 1 ""
    [[ "$stderr" == *"cannot tell: $sc has no usable $key"* ]] || { echo "$key: $stderr" >&2; false; }
    [ "$(_snap)" = "$before" ]
    cp "$BATS_TEST_TMPDIR/sc" "$sc"
  done
  # what it would name is checked first: a sidecar is no place for a path
  _set_state 01 superseded
  sed -i 's|^Question:.*|Question:    ../../etc/passwd; go on|' "$sc"
  before="$(_snap)"
  _draft 1 ""
  [[ "$stderr" == *"has no usable Question"* && "$stderr" != *passwd* ]] || { echo "$stderr" >&2; false; }
  [ "$(_snap)" = "$before" ]
  # the tracker cannot be read
  rm -r "$D/posts"
  echo 1 > "$GH_STUB_GATE_DIR/issue.rc"
  before="$(_snap)"
  _draft 1 ""
  [ "$(_snap)" = "$before" ]
  rm "$GH_STUB_GATE_DIR/issue.rc"
  : > "$D/posts"
  _draft 1 ""
  [[ "$stderr" == *"cannot tell: cannot list $D/posts"* ]]
}

@test "post-draft: a sidecar that is still being written is passed over, as in post.sh" {
  _edit_named
  _drafts
  mkdir -p "$D/posts"
  : > "$D/posts/01-edit-body.state"
  _draft 0 fresh
}

@test "post-draft: a wrong call is exit 2" {
  local -a call
  local c
  post_edit_texts
  _drafts
  local before
  before="$(_snap)"
  for c in "" "alpha Issue-7" "alpha Issue-7 --edit $NAME" "alpha Issue-7 --target $POST_TARGET" "alpha --record $NAME" \
           "alpha Issue-7 x --record $NAME" "alpha Issue-7 --record $NAME --record $NAME" "alpha Issue-7 --record" \
           "alpha Issue-7 --record $NAME --target $POST_TARGET" "alpha Issue-7 --edit $NAME --record $NAME --target $POST_TARGET" \
           "alpha Issue-7 --edit $NAME --target acme/widgets#8" "alpha Issue-7 --edit post-improve-7 --target $POST_TARGET" \
           "alpha Issue-7 --edit ../$NAME --target $POST_TARGET" "alpha Issue-7 --record ../../x-7" "alpha Issue-7 --record notes" \
           "alpha Issue-7 --edit $NAME --target acme/widgets" "nosuch Issue-7 --record $NAME" "alpha ../Issue-7 --record $NAME"; do
    read -ra call <<<"$c"
    run --separate-stderr "$PLUGIN_ROOT/scripts/post-draft.sh" "${call[@]}"
    _is 2 "" || { echo "call: $c" >&2; false; }
    [ "$stderr" = 'post-draft.sh: usage: post-draft.sh <project> <issue> (--edit <name> --target <repo>#<n> | --record <name>)' ] || { echo "call: $c: $stderr" >&2; false; }
  done
  [ "$(_snap)" = "$before" ]
}

# ---- the page (skills/next/references/tracker-posts.md) ------------------------------

@test "edit: the page's own commands, run in order, send an edit" {
  local page="$PLUGIN_ROOT/skills/next/references/tracker-posts.md" a="$D/analysis" i c
  local -a cmd
  mapfile -t cmd < <(sed -n "/^## Sending an edit of an issue's body\$/,/^## Entering/p" "$page" | sed -nE 's/^       (bash) /\1 /p')
  [ "${#cmd[@]}" -eq 3 ] || { printf '%s\n' "${cmd[@]}" >&2; false; }
  for i in 0 1 2; do
    c="${cmd[$i]}"
    c="${c//<project>/alpha}" c="${c//<issue>/Issue-7}" c="${c//<repo>/acme/widgets}" c="${c//<n>/7}" c="${c//<name>/edit-improve-7}"
    c="${c//<base>/$a/edit-improve-7.base.md}" c="${c//<post>/$a/edit-improve-7.md}" c="${c//<record>/$a/edit-improve-7-review.md}"
    [[ "$c" != *\<* ]] || { echo "a placeholder is left: $c" >&2; false; }
    cmd[i]="$c"
  done
  export CLAUDE_PLUGIN_ROOT="$PLUGIN_ROOT"
  post_edit_texts
  # 1: the base is the issue's body as it is
  pg_run bash -c "${cmd[0]}"
  _is 0 fresh
  cmp "$BASE" "$a/edit-improve-7.base.md"
  # 2
  sed -i 's/old line/new line/' "$a/edit-improve-7.md"
  # 3: the record, then the lines the template makes the reviewer return
  pg_run bash -c "${cmd[1]}"
  _is 0 ""
  sed -n 's/^    //p' "$PLUGIN_ROOT/templates/redteam_post.md" | sed -e 's/<Light|Standard>/Light/' -e 's/<N>/0/' \
    >> "$a/edit-improve-7-review.md"
  # 4
  pg_run bash -c "${cmd[2]}"
  _is 0 "01 posted $POST_EDIT_URL"
  [ "$(pg_patches)" -eq 1 ]
  cmp "$a/edit-improve-7.md" "$GH_STUB_GATE_DIR/issue.body"
  # entered again
  pg_run bash -c "${cmd[0]}"
  _is 0 "staged 01 posted"
  pg_run bash -c "${cmd[2]}"
  _is 0 "01 posted unchanged"
  [ "$(pg_patches)" -eq 1 ]
}

@test "edit: every command of the page is a plain call of a plugin script" {
  local page="$PLUGIN_ROOT/skills/next/references/tracker-posts.md" cmds
  # a step's grant covers `bash "<plugin>/scripts/…" …` and nothing with a
  # redirect or a command substitution: an unattended session is refused those
  cmds="$(grep -E '^ {4,}[^ ]' "$page")"
  [ "$(grep -cE '^ +bash "\$\{CLAUDE_PLUGIN_ROOT\}/scripts/' <<<"$cmds")" -ge 8 ] || { echo "$cmds" >&2; false; }
  run grep -nE '\$\(|[^>]>>? |^ +(printf|sed|cp|mv|rm|date|cat) ' <<<"$(sed -E 's/<[^<> ][^<>]*>//g' <<<"$cmds")"
  [ "$status" -eq 1 ] || { echo "not a plain call: $output" >&2; false; }
  # the pattern does see one
  grep -qE '\$\(|[^>]>>? ' <<<'    printf x "$(y)" > z'
}
