#!/usr/bin/env bats
# bats file_tags=gitbash
# #1098 Task 3: scripts/lib/issue-resolve.sh, the one rule that turns a bare
# issue number into the one existing full id. Every function is a setter called
# bare (register Issue-120/282); each leg runs in a child bash that sources the
# libs and prints the globals, so a die or exit cannot end the test shell.
# Test names stay ASCII (register Issue-1234).

bats_require_minimum_version 1.5.0   # run --separate-stderr
load 'lib/bats-helpers'
. "$BATS_TEST_DIRNAME/lib/python3-spawn-log.bash"

setup() {
  setup_tmp_devagent_home
  export HOME="$BATS_TEST_TMPDIR/home"
  mkdir -p "$HOME"
  unset DEVAGENT_UNATTENDED DEVAGENT_TEST_DEVDOC
  export DEVDOC="$BATS_TEST_TMPDIR/devDoc/wid"
  mkdir -p "$DEVDOC"
  _cfg origin
  export LOG="$BATS_TEST_TMPDIR/py.log"
  python3_spawn_log_install "$BATS_TEST_TMPDIR/shim" "$LOG"
}

teardown() { teardown_tmp_devagent_home; }

# _cfg <origin|both|none|fork-noprefix> [extra project line...]: the config.
_cfg() {
  local shape="$1"
  shift
  {
    printf '[project.wid]\ndevdoc_dir = "%s"\n' "$DEVDOC"
    local l
    for l in "$@"; do printf '%s\n' "$l"; done
    case "$shape" in
      origin|both|fork-noprefix)
        printf '\n[project.wid.issue_source]\nbackend = "github"\nrepo = "acme/widgets"\ndir_prefix = "Issue-"\n' ;;
      none)
        printf '\n[project.wid.issue_source]\nbackend = "github"\nrepo = "acme/widgets"\n' ;;
    esac
    case "$shape" in
      both) printf '\n[project.wid.issue_source_fork]\nbackend = "github"\nrepo = "me/widgets"\ndir_prefix = "Issue-Fork-"\n' ;;
      fork-noprefix) printf '\n[project.wid.issue_source_fork]\nbackend = "github"\nrepo = "me/widgets"\n' ;;
    esac
  } > "$DA_HOME/config.toml"
}

LIBS='source "$PLUGIN_ROOT/scripts/lib/paths.sh"; source "$PLUGIN_ROOT/scripts/lib/io.sh"; source "$PLUGIN_ROOT/scripts/lib/config.sh"; source "$PLUGIN_ROOT/scripts/lib/state.sh"; source "$PLUGIN_ROOT/scripts/lib/issue-resolve.sh"'

# _res <args of issue_resolve after <project> <devdoc>...>: run it in a child
# bash; stdout `rc=<rc>`, `id=`, `flag=`, `took=`, `tried=`, `found=`; IRES_ERR
# on stderr.
_res() {
  run --separate-stderr env PATH="$BATS_TEST_TMPDIR/shim:$PATH" bash -c "$LIBS"'
    rc=0; issue_resolve wid "$DEVDOC" "$@" || rc=$?
    printf "rc=%s\nid=%s\nflag=%s\ntook=%s\ntried=%s\nfound=%s\n" "$rc" "$IRES_ID" "$IRES_FLAG" "$IRES_TOOK_FLAG" "${IRES_TRIED[*]}" "${IRES_FOUND[*]}"
    printf "%s" "$IRES_ERR" >&2' _ "$@"
}

_get() { sed -n "s/^$1=//p" <<<"$output"; }

_class() {
  env PATH="$BATS_TEST_TMPDIR/shim:$PATH" bash -c "$LIBS"'
    rc=0; issue_token_class wid "$1" || rc=$?
    printf "%s %s\n" "$rc" "$IRES_CLASS"' _ "$1"
}

_codes() { bash -c 'source "$PLUGIN_ROOT/scripts/lib/refusals.sh"; trust_exit_code "$1"' _ "$1"; }

@test "digits: only ASCII digits" {
  source "$PLUGIN_ROOT/scripts/lib/issue-resolve.sh"
  local t n=0
  for t in 42 0 007; do issue_token_digits "$t" || { echo "rejected $t"; false; }; n=$((n + 1)); done
  for t in '' '4 2' -1 '４２' 42a; do
    if issue_token_digits "$t"; then echo "accepted '$t'"; false; fi
    n=$((n + 1))
  done
  [ "$n" -eq 8 ]
}

@test "resolve: a non-digits token is returned unchanged" {
  local t
  for t in Issue-7 local-1 ../x fix; do
    _res "$t"
    [ "$(_get rc)" = 0 ] && [ "$(_get id)" = "$t" ] || { echo "$t: $output"; false; }
  done
}

@test "resolve: a non-digits token starts no python3 (#1098 AC)" {
  local t
  for t in Issue-7 local-1 ../x fix; do
    : > "$LOG"
    _res "$t"
    [ "$(_get rc)" = 0 ]
    [ "$(grep -c '^py' "$LOG" || true)" -eq 0 ] || { echo "$t:"; cat "$LOG"; false; }
  done
  # control (U2): a bare number on an unprimed shell reads the config once.
  mkdir "$DEVDOC/Issue-42"
  : > "$LOG"
  _res 42
  [ "$(_get id)" = Issue-42 ]
  [ "$(grep -c '^py' "$LOG")" -eq 1 ]
  grep -q $'\tdump\t' "$LOG"
}

@test "resolve: spawn count per domain" {
  mkdir "$DEVDOC/Issue-42"
  # dir: one dump unprimed, none primed
  : > "$LOG"; _res 42 '' dir
  [ "$(grep -c '^py' "$LOG")" -eq 1 ] && [ "$(grep -c $'\tdump\t' "$LOG")" -eq 1 ]
  run env PATH="$BATS_TEST_TMPDIR/shim:$PATH" bash -c "$LIBS"'
    config_is_project wid; : > "$LOG"; issue_resolve wid "$DEVDOC" 42; grep -c "^py" "$LOG" || true'
  [ "$output" = 0 ]
  # parked: the same config cost, plus the one list-keys read of the state file
  printf '[parked]\nIssue-42 = true\n' > "$DA_HOME/state/wid.toml"
  : > "$LOG"; _res 42 '' parked
  [ "$(_get id)" = Issue-42 ]
  [ "$(grep -c $'\tdump\t' "$LOG")" -eq 1 ] && [ "$(grep -c $'\tlist-keys\t' "$LOG")" -eq 1 ] && [ "$(grep -c '^py' "$LOG")" -eq 2 ]
  # default, found locally: one dump
  : > "$LOG"; _res 42 '' default
  [ "$(grep -c '^py' "$LOG")" -eq 1 ]
  # default, nothing local, default_issue_source unset: dump + get-list
  : > "$LOG"; _res 43 '' default
  [ "$(_get id)" = Issue-43 ]
  [ "$(grep -c $'\tdump\t' "$LOG")" -eq 1 ] && [ "$(grep -c $'\tget-list\t' "$LOG")" -eq 1 ] && [ "$(grep -c '^py' "$LOG")" -eq 2 ] || { cat "$LOG"; false; }
}

@test "resolve: origin-only, the dir exists -> Issue-42" {
  mkdir "$DEVDOC/Issue-42"
  _res 42
  [ "$(_get rc)" = 0 ] && [ "$(_get id)" = Issue-42 ] && [ "$(_get found)" = Issue-42 ]
}

@test "resolve: both sources, only the fork dir -> Issue-Fork-42" {
  _cfg both
  mkdir "$DEVDOC/Issue-Fork-42"
  _res 42
  [ "$(_get rc)" = 0 ] && [ "$(_get id)" = Issue-Fork-42 ]
  [ "$(_get tried)" = "Issue-42 Issue-Fork-42" ]
}

@test "resolve: both dirs -> rc 15, IRES_FOUND holds both; --fork and --origin each pick one" {
  _cfg both
  mkdir "$DEVDOC/Issue-42" "$DEVDOC/Issue-Fork-42"
  _res 42
  [ "$(_get rc)" = "$(_codes issue-ambiguous)" ] && [ "$(_get rc)" = 15 ]
  [ "$(_get found)" = "Issue-42 Issue-Fork-42" ] && [ "$(_get id)" = "" ]
  [[ "$stderr" == "'42' is ambiguous for wid: Issue-42 and Issue-Fork-42 both exist. Add --origin or --fork after the number, or pass the full id."$'\n'* ]] || { echo "$stderr"; false; }
  _res 42 --fork
  [ "$(_get rc)" = 0 ] && [ "$(_get id)" = Issue-Fork-42 ] && [ "$(_get flag)" = fork ] && [ "$(_get took)" = 1 ]
  _res 42 --origin
  [ "$(_get rc)" = 0 ] && [ "$(_get id)" = Issue-42 ] && [ "$(_get flag)" = origin ] && [ "$(_get took)" = 1 ]
  # a non-flag next word is not taken
  _res 42 hello
  [ "$(_get took)" = 0 ]
}

@test "resolve: none exists -> rc 14 and IRES_TRIED names each id" {
  _cfg both
  _res 42
  [ "$(_get rc)" = 14 ] && [ "$(_get rc)" = "$(_codes issue-not-found)" ]
  [ "$(_get tried)" = "Issue-42 Issue-Fork-42" ]
  [ "$stderr" = "'42' names no issue for wid (tried: Issue-42, Issue-Fork-42)" ]
  _res 42 --fork
  [ "$(_get rc)" = 14 ] && [ "$(_get tried)" = Issue-Fork-42 ]
  [ "$stderr" = "'42' names no issue for wid (tried: Issue-Fork-42)" ]
  _res 007
  [ "$(_get rc)" = 14 ] && [ "$(_get tried)" = "Issue-007 Issue-Fork-007" ]
  local big
  big="$(printf '9%.0s' $(seq 300))"
  _res "$big"
  [ "$(_get rc)" = 14 ] && [ "$(_get tried)" = "Issue-$big Issue-Fork-$big" ]
}

@test "resolve: no dir_prefix -> rc 14; a flag naming a source with no prefix -> rc 2" {
  _cfg none
  _res 42
  [ "$(_get rc)" = 14 ]
  [ "$stderr" = "'42' names no issue for wid (no dir_prefix is configured, so a bare number names nothing)" ]
  _cfg fork-noprefix
  _res 42 --fork
  [ "$(_get rc)" = 2 ]
  [[ "$stderr" == *"--fork"*"dir_prefix"* ]] || { echo "$stderr"; false; }
}

@test "resolve: parked counts only [parked] entries" {
  _cfg both
  mkdir "$DEVDOC/Issue-42" "$DEVDOC/Issue-Fork-42"
  # dir present but nothing parked -> 14
  printf 'active_issue = "Issue-7"\n' > "$DA_HOME/state/wid.toml"
  _res 42 '' parked
  [ "$(_get rc)" = 14 ]
  [ "$stderr" = "'42' names no parked issue for wid (tried: Issue-42, Issue-Fork-42)" ]
  # no state file at all -> 14
  rm "$DA_HOME/state/wid.toml"
  _res 42 '' parked
  [ "$(_get rc)" = 14 ]
  # fork parked, origin only on disk -> the fork id
  printf '[parked]\nIssue-Fork-42 = true\n' > "$DA_HOME/state/wid.toml"
  _res 42 '' parked
  [ "$(_get rc)" = 0 ] && [ "$(_get id)" = Issue-Fork-42 ]
}

@test "resolve: unreadable [parked] (invalid TOML, non-table) -> rc 2" {
  printf 'parked = [\n' > "$DA_HOME/state/wid.toml"
  _res 42 '' parked
  [ "$(_get rc)" = 2 ] || { echo "$output $stderr"; false; }
  printf 'parked = "x"\n' > "$DA_HOME/state/wid.toml"
  _res 42 '' parked
  [ "$(_get rc)" = 2 ] || { echo "$output $stderr"; false; }
}

@test "resolve: missing devdoc root -> rc 2" {
  run --separate-stderr bash -c "$LIBS"'
    rc=0; issue_resolve wid "$1" 42 || rc=$?; echo "$rc"; printf "%s" "$IRES_ERR" >&2' _ "$BATS_TEST_TMPDIR/nope"
  [ "$output" = 2 ]
  [[ "$stderr" == *"$BATS_TEST_TMPDIR/nope"* ]]
  : > "$BATS_TEST_TMPDIR/afile"
  run bash -c "$LIBS"'
    rc=0; issue_resolve wid "$1" 42 || rc=$?; echo "$rc"' _ "$BATS_TEST_TMPDIR/afile"
  [ "$output" = 2 ]
}

@test "resolve: default domain falls back to the default source" {
  _cfg both 'default_issue_source = "fork"'
  _res 42 '' default
  [ "$(_get rc)" = 0 ] && [ "$(_get id)" = Issue-Fork-42 ]
  _res 42 --origin default
  [ "$(_get rc)" = 0 ] && [ "$(_get id)" = Issue-42 ]
  _cfg origin
  _res 42 '' default
  [ "$(_get rc)" = 0 ] && [ "$(_get id)" = Issue-42 ]
  _cfg both 'default_issue_source = "sideways"'
  _res 42 '' default
  [ "$(_get rc)" = 2 ] && [[ "$stderr" == *default_issue_source* ]]
  # a local dir still wins over the default source
  _cfg both 'default_issue_source = "fork"'
  mkdir "$DEVDOC/Issue-42"
  _res 42 '' default
  [ "$(_get id)" = Issue-42 ]
}

@test "resolve: default source without dir_prefix -> rc 2" {
  _cfg fork-noprefix 'default_issue_source = "fork"'
  _res 42 '' default
  [ "$(_get rc)" = 2 ] || { echo "$output $stderr"; false; }
}

@test "resolve: flag misuse is rc 2" {
  local exp="--origin and --fork apply only to a bare issue number, got"
  _res Issue-42 --fork
  [ "$(_get rc)" = 2 ] && [ "$stderr" = "$exp 'Issue-42'" ]
  _res local-1 --origin
  [ "$(_get rc)" = 2 ] && [ "$stderr" = "$exp 'local-1'" ]
  _res '' --fork
  [ "$(_get rc)" = 2 ] && [ "$stderr" = "$exp ''" ]
  _res 42 --fork=x
  [ "$(_get rc)" = 2 ] && [[ "$stderr" == *"take no value"* ]]
}

@test "resolve: strict refuses --frok after a number; without strict it is ignored" {
  mkdir "$DEVDOC/Issue-42"
  _res 42 --frok dir strict
  [ "$(_get rc)" = 2 ]
  [ "$stderr" = "unknown option '--frok' after a bare issue number (expected --origin or --fork)" ]
  _res 42 --frok dir
  [ "$(_get rc)" = 0 ] && [ "$(_get id)" = Issue-42 ] && [ "$(_get took)" = 0 ]
  # strict is about a bare number only: a full id passes the next word through
  _res Issue-42 --frok dir strict
  [ "$(_get rc)" = 0 ]
  # a lone -- is the end of options, not an unknown one (as after a full id)
  _res 42 -- dir strict
  [ "$(_get rc)" = 0 ] && [ "$(_get id)" = Issue-42 ]
}

@test "resolve: an unreadable config is rc 2, never 14" {
  printf '[project.wid\n' > "$DA_HOME/config.toml"
  _res 42
  [ "$(_get rc)" = 2 ] || { echo "$output $stderr"; false; }
}

@test "resolve: the ambiguity text follows devagent_unattended" {
  _cfg both
  mkdir "$DEVDOC/Issue-42" "$DEVDOC/Issue-Fork-42"
  _res 42
  [ "$(sed -n 2p <<<"$stderr")" = "Ask the operator which issue was meant; do not guess." ]
  DEVAGENT_UNATTENDED=1 _res 42
  [ "$(sed -n 2p <<<"$stderr")" = "Unattended session: stop here. No issue was resolved, so write no STUCK." ]
}

@test "resolve_or_exit: prints <caller>: IRES_ERR and exits the rc; a hit returns" {
  _cfg both
  run --separate-stderr bash -c "$LIBS"'
    issue_resolve_or_exit park wid "$DEVDOC" 42; echo "unreached"'
  [ "$status" -eq 14 ] && [ "$output" = "" ]
  [ "$stderr" = "park: '42' names no issue for wid (tried: Issue-42, Issue-Fork-42)" ]
  mkdir "$DEVDOC/Issue-42"
  run --separate-stderr bash -c "$LIBS"'
    issue_resolve_or_exit park wid "$DEVDOC" 42; echo "$IRES_ID"'
  [ "$status" -eq 0 ] && [ "$output" = Issue-42 ]
}

@test "class: table" {
  _cfg both
  local t want n=0
  while read -r t want; do
    [ "$(_class "$t")" = "0 $want" ] || { echo "$t: $(_class "$t") want $want"; false; }
    n=$((n + 1))
  done <<'EOF'
42 digits
Issue-7 full
Issue-Fork-7 full
local-1 other
fix other
-- other
./Issue-7 other
--fork flag
--origin flag
Issue-x other
EOF
  [ "$n" -eq 10 ]
  [ "$(_class '')" = "0 other" ]
  # a configured non-legacy prefix
  cat > "$DA_HOME/config.toml" <<EOF
[project.wid]
devdoc_dir = "$DEVDOC"
[project.wid.issue_source]
backend = "github"
dir_prefix = "GH-"
EOF
  [ "$(_class GH-7)" = "0 full" ]
  [ "$(_class GH-x)" = "0 other" ]
  # the legacy shape stays full though no source carries Issue- (D6)
  [ "$(_class Issue-9)" = "0 full" ]
}

@test "class: custom backend, Issue-tracker-sync -> other, Issue-7 -> full" {
  cat > "$DA_HOME/config.toml" <<EOF
[project.wid]
devdoc_dir = "$DEVDOC"
[project.wid.issue_source]
backend = "custom"
dir_prefix = "Issue-"
EOF
  [ "$(_class Issue-tracker-sync)" = "0 other" ]
  [ "$(_class Issue-7)" = "0 full" ]
  # jira takes a key rest
  cat > "$DA_HOME/config.toml" <<EOF
[project.wid]
devdoc_dir = "$DEVDOC"
[project.wid.issue_source]
backend = "jira"
dir_prefix = "J-"
EOF
  [ "$(_class J-ABC-12)" = "0 full" ]
  [ "$(_class J-12)" = "0 full" ]
  [ "$(_class J-abc-12)" = "0 other" ]
}

@test "class: an unreadable config is rc 2 with IRES_ERR, never other" {
  printf '[project.wid\n' > "$DA_HOME/config.toml"
  run --separate-stderr bash -c "$LIBS"'
    rc=0; issue_token_class wid GH-7 || rc=$?; echo "$rc $IRES_CLASS"; printf "%s" "$IRES_ERR" >&2'
  [ "$output" = "2 " ] && [ -n "$stderr" ]
}

# U3: the bash classifier and wbs-tracker.py's parse_leaf agree, but for the
# stated superset (a digits rest on any backend, jira without a key prefix
# included; the legacy Issue-N / Issue-Fork-N shape) and the stated narrowing
# (a backend with no rest rule takes only a digits rest).
@test "class: agrees with parse_leaf" {
  local gen="$BATS_TEST_TMPDIR/gen.py"
  cat > "$gen" <<'PY'
import importlib.util, itertools, sys
spec = importlib.util.spec_from_file_location("wt", sys.argv[1])
wt = importlib.util.module_from_spec(spec); spec.loader.exec_module(wt)
prefixes = ["Issue-", "Issue-F", "GH-"]
rests = ["7", "42", "x", "ABC-1", "abc-1", "F-7", "FOO-1", "-1", ""]
backends = ["github", "jira", "custom"]
for pa, ba, pb, bb in itertools.product(prefixes, backends, prefixes, backends):
    if pa == pb:
        continue
    srcs = [{"prefix": pa, "backend": ba, "keyprefix": ""}, {"prefix": pb, "backend": bb, "keyprefix": ""}]
    for p, r in itertools.product(prefixes, rests):
        tok = p + r
        hit = wt.parse_leaf(srcs, tok)
        if hit is None:
            out = "none"
        else:
            src, rec = hit
            out = "hit:" + src["backend"] + ":" + tok[len(src["prefix"]):]
        print("\t".join([pa, ba, pb, bb, tok, out]))
PY
  python3 "$gen" "$PLUGIN_ROOT/scripts/lib/wbs-tracker.py" > "$BATS_TEST_TMPDIR/cases.tsv"
  local n
  n="$(wc -l < "$BATS_TEST_TMPDIR/cases.tsv")"
  [ "$n" -eq 1458 ]
  run bash -c "$LIBS"'
    bad=0; seen=0; last=""
    while IFS=$'"'\t'"' read -r pa ba pb bb tok out; do
      if [ "$pa$ba$pb$bb" != "$last" ]; then
        printf "[project.wid]\ndevdoc_dir = \"%s\"\n[project.wid.issue_source]\nbackend = \"%s\"\ndir_prefix = \"%s\"\n[project.wid.issue_source_fork]\nbackend = \"%s\"\ndir_prefix = \"%s\"\n" "$DEVDOC" "$ba" "$pa" "$bb" "$pb" > "$DA_HOME/config.toml"
        last="$pa$ba$pb$bb"
      fi
      issue_token_class wid "$tok" || { echo "rc: $tok"; bad=1; continue; }
      seen=$((seen + 1))
      legacy=0; [[ "$tok" =~ ^Issue(-Fork)?-[0-9]+$ ]] && legacy=1
      case "$out" in
        hit:custom:*)
          rest="${out#hit:custom:}"
          if [[ "$rest" =~ ^[0-9]+$ ]] || [ "$legacy" = 1 ]; then
            [ "$IRES_CLASS" = full ] || { echo "custom digits not full: $pa $ba $pb $bb $tok"; bad=1; }
          fi ;;
        hit:*)
          [ "$IRES_CLASS" = full ] || { echo "parse_leaf hit, class $IRES_CLASS: $pa $ba $pb $bb $tok"; bad=1; } ;;
        none)
          if [ "$IRES_CLASS" = full ] && [ "$legacy" = 0 ]; then
            ok=0
            for p in "$pa" "$pb"; do
              case "$tok" in "$p"*) [[ "${tok#"$p"}" =~ ^[0-9]+$ ]] && ok=1 ;; esac
            done
            [ "$ok" = 1 ] || { echo "full beyond the superset: $pa $ba $pb $bb $tok"; bad=1; }
          fi ;;
      esac
    done < "$BATS_TEST_TMPDIR/cases.tsv"
    echo "seen=$seen"; exit "$bad"'
  [ "$status" -eq 0 ] || { echo "$output" | head -20; false; }
  [ "${lines[-1]}" = "seen=1458" ]
}

# An empty <devdoc> reads project_devdoc_dir itself, on the digits path only, so
# a caller need not read the devdoc before its guard (the ordering census).
@test "resolve: an empty devdoc reads project_devdoc_dir (DEVAGENT_TEST_DEVDOC honoured)" {
  mkdir "$DEVDOC/Issue-42"
  run --separate-stderr bash -c "$LIBS"'
    rc=0; issue_resolve wid "" 42 || rc=$?; echo "$rc $IRES_ID"'
  [ "$output" = "0 Issue-42" ]
  local alt="$BATS_TEST_TMPDIR/alt"
  mkdir -p "$alt/Issue-43"
  run --separate-stderr env DEVAGENT_TEST_DEVDOC="$alt" bash -c "$LIBS"'
    rc=0; issue_resolve wid "" 43 || rc=$?; echo "$rc $IRES_ID"'
  [ "$output" = "0 Issue-43" ]
  # no devdoc_dir configured: rc 2, never a die
  printf '[project.wid]\n[project.wid.issue_source]\ndir_prefix = "Issue-"\n' > "$DA_HOME/config.toml"
  run --separate-stderr bash -c "$LIBS"'
    rc=0; issue_resolve wid "" 42 || rc=$?; echo "rc=$rc"'
  [ "$output" = "rc=2" ] && [[ "$stderr" != *"cannot resolve devdoc_dir"* ]]
  # a non-digits token never reads it
  run --separate-stderr bash -c "$LIBS"'
    rc=0; issue_resolve wid "" fix || rc=$?; echo "$rc $IRES_ID"'
  [ "$output" = "0 fix" ]
}

@test "scope words: an id the grammar reads back is carried, any other is left out (#884)" {
  local id want n=0
  while IFS='|' read -r id want; do
    run bash -c "$LIBS"'; IRES_SCOPE=stale; issue_scope_words wid "$1"; printf "%s" "$IRES_SCOPE"' _ "$id"
    [ "$status" -eq 0 ] && [ "$output" = "$want" ] || { echo "$id: rc=$status '$output'" >&2; return 1; }
    n=$((n + 1))
  done <<'ROWS'
Issue-7|wid Issue-7
Issue-Fork-7|wid Issue-Fork-7
Issue-Fork-empty-shortform|wid
round-2|wid
|wid
ROWS
  [ "$n" -eq 5 ]
}
