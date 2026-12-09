#!/usr/bin/env bats
# #1279: `_toml.py where-read <config> <project> <state>` — the session-start
# hook's reads (project's devdoc_dir, the state's active_issue, issue_dir and
# parked keys) in ONE spawn. Six TAB-separated records on rc 0; rc 4 (defer to
# where.sh) on anything the records cannot frame; rc 2 on usage. Every leg
# asserts rc and exact stdout bytes (files compared with cmp).
. "${BATS_TEST_DIRNAME}/lib/hermetic-env.bash"

TOML="$BATS_TEST_DIRNAME/../scripts/lib/_toml.py"

setup() {
  d="$BATS_TEST_TMPDIR"
  cfg="$d/config.toml"
  st="$d/state.toml"
}

# _wr <args...>: run where-read; rc in WR_RC, stdout in $d/out.
_wr() {
  WR_RC=0
  python3 "$TOML" where-read "$@" > "$d/out" 2> "$d/err" || WR_RC=$?
}

# _ok_is <format> [args...]: rc 0 and stdout byte-equal to printf's output.
_ok_is() {
  # shellcheck disable=SC2059
  printf "$@" > "$d/exp"
  [ "$WR_RC" -eq 0 ] || { echo "rc $WR_RC, want 0; stderr:"; cat "$d/err"; return 1; }
  cmp "$d/exp" "$d/out" || { echo "want:"; od -c "$d/exp"; echo "got:"; od -c "$d/out"; return 1; }
}

# _deferred <what>: rc 4 and nothing on stdout.
_deferred() {
  [ "$WR_RC" -eq 4 ] || { echo "$1: rc $WR_RC, want 4"; od -c "$d/out"; return 1; }
  [ ! -s "$d/out" ] || { echo "$1: stdout not empty"; od -c "$d/out"; return 1; }
}

# _rec <label> <file> <dotted>: the record get implies: <label>\t0\t<text> on
# get's rc 0 (its stdout minus the LF), <label>\t1 on its rc 1.
_rec() {
  local rc=0 val
  val="$(python3 "$TOML" get "$2" "$3" 2>/dev/null)" || rc=$?
  case "$rc" in
    0) printf '%s\t0\t%s\n' "$1" "$val" ;;
    1) printf '%s\t1\n' "$1" ;;
    *) echo "get rc $rc for $3" >&2; return 1 ;;
  esac
}

@test "where-read: a configured project with a parsed state prints six records" {
  cat > "$cfg" <<'EOF'
[project.p]
devdoc_dir = "/d/p"
[project.q]
devdoc_dir = "/d/q"
EOF
  cat > "$st" <<'EOF'
active_issue = "Issue-7"
issue_dir = "/d/p/Issue-7"
[parked]
c = true
a = true
b = true
EOF
  _wr "$cfg" p "$st"
  _ok_is 'project\tp\ndevdoc\t0\t/d/p\nstate\tok\nactive\t0\tIssue-7\nissue_dir\t0\t/d/p/Issue-7\nparked\tc\ta\tb\n'
  _wr "$cfg" q "$st"
  _ok_is 'project\tq\ndevdoc\t0\t/d/q\nstate\tok\nactive\t0\tIssue-7\nissue_dir\t0\t/d/p/Issue-7\nparked\tc\ta\tb\n'
}

@test "where-read: each text equals get's and list-keys' stdout" {
  local v want got
  for v in '"/x y"' '5' 'true' 'ABSENT' 'TABLE'; do
    case "$v" in
      ABSENT) printf '[project.p]\nsource_dir = "/s"\n' > "$cfg" ;;
      TABLE) printf '[project.p.devdoc_dir]\nsub = 1\n' > "$cfg" ;;
      *) printf '[project.p]\ndevdoc_dir = %s\n' "$v" > "$cfg" ;;
    esac
    printf 'active_issue = "Issue-1"\n' > "$st"
    _wr "$cfg" p "$st"
    [ "$WR_RC" -eq 0 ] || { echo "devdoc $v: rc $WR_RC"; cat "$d/err"; return 1; }
    want="$(_rec devdoc "$cfg" project.p.devdoc_dir)"
    got="$(sed -n 2p "$d/out")"
    [ "$got" = "$want" ] || { echo "devdoc $v: got [$got] want [$want]"; return 1; }
  done
  printf '[project.p]\ndevdoc_dir = "/d"\n' > "$cfg"
  for v in '"Issue-9 x"' '12' 'false' 'ABSENT' 'TABLE'; do
    case "$v" in
      ABSENT) printf 'other = 1\n' > "$st" ;;
      TABLE) printf '[active_issue]\nx = 1\n[issue_dir]\ny = 2\n' > "$st" ;;
      *) printf 'active_issue = %s\nissue_dir = %s\n' "$v" "$v" > "$st" ;;
    esac
    _wr "$cfg" p "$st"
    [ "$WR_RC" -eq 0 ] || { echo "state $v: rc $WR_RC"; cat "$d/err"; return 1; }
    want="$(_rec active "$st" active_issue)"
    got="$(sed -n 4p "$d/out")"
    [ "$got" = "$want" ] || { echo "active $v: got [$got] want [$want]"; return 1; }
    want="$(_rec issue_dir "$st" issue_dir)"
    got="$(sed -n 5p "$d/out")"
    [ "$got" = "$want" ] || { echo "issue_dir $v: got [$got] want [$want]"; return 1; }
  done
  printf '[parked]\nIssue-3 = true\nIssue-1 = "x"\n"Issue 2" = 4\n[parked.sub]\nk = 1\n' > "$st"
  _wr "$cfg" p "$st"
  [ "$WR_RC" -eq 0 ]
  want="$(python3 "$TOML" list-keys "$st" parked | awk 'BEGIN { s = "parked" } { s = s "\t" $0 } END { print s }')"
  got="$(sed -n 6p "$d/out")"
  [ "$got" = "$want" ] || { echo "parked: got [$got] want [$want]"; return 1; }
  [ "$got" = "$(printf 'parked\tIssue-3\tIssue-1\tIssue 2')" ]
}

@test "where-read: state - prints state none and empty reads" {
  printf '[project.p]\ndevdoc_dir = "/d/p"\n' > "$cfg"
  _wr "$cfg" p -
  _ok_is 'project\tp\ndevdoc\t0\t/d/p\nstate\tnone\nactive\t1\nissue_dir\t1\nparked\n'
}

@test "where-read: an unparseable state prints state bad" {
  printf '[project.p]\ndevdoc_dir = "/d/p"\n' > "$cfg"
  printf 'active_issue = "Issue-1\n[parked\n' > "$st"
  _wr "$cfg" p "$st"
  _ok_is 'project\tp\ndevdoc\t0\t/d/p\nstate\tbad\nactive\t1\nissue_dir\t1\nparked\n'
  # a named state path that is missing is get's rc 2 too
  _wr "$cfg" p "$d/no-such-state.toml"
  _ok_is 'project\tp\ndevdoc\t0\t/d/p\nstate\tbad\nactive\t1\nissue_dir\t1\nparked\n'
}

@test "where-read: parked absent or not a table prints the bare word" {
  printf '[project.p]\ndevdoc_dir = "/d/p"\n' > "$cfg"
  printf 'active_issue = "Issue-1"\nparked = true\n' > "$st"
  _wr "$cfg" p "$st"
  _ok_is 'project\tp\ndevdoc\t0\t/d/p\nstate\tok\nactive\t0\tIssue-1\nissue_dir\t1\nparked\n'
  printf 'active_issue = "Issue-1"\n' > "$st"
  _wr "$cfg" p "$st"
  _ok_is 'project\tp\ndevdoc\t0\t/d/p\nstate\tok\nactive\t0\tIssue-1\nissue_dir\t1\nparked\n'
  printf 'active_issue = "Issue-1"\n[parked]\n' > "$st"
  _wr "$cfg" p "$st"
  _ok_is 'project\tp\ndevdoc\t0\t/d/p\nstate\tok\nactive\t0\tIssue-1\nissue_dir\t1\nparked\n'
}

@test "where-read: defers (rc 4, empty stdout)" {
  printf 'active_issue = "Issue-1"\n' > "$st"
  _wr "$d/no-such-config.toml" p "$st"; _deferred "config missing"
  printf '[project.p\n' > "$cfg"
  _wr "$cfg" p "$st"; _deferred "config unparseable"
  printf '[project.p]\ndevdoc_dir = "/d/p"\n' > "$cfg"
  _wr "$cfg" zz "$st"; _deferred "project unconfigured"
  _wr "$cfg" "" "$st"; _deferred "empty project"
  printf '[project.a.b]\ndevdoc_dir = "/d/ab"\n' > "$cfg"
  _wr "$cfg" a.b "$st"; _deferred "project a.b"
  printf '[project.p]\ndevdoc_dir = "/d/\\np"\n' > "$cfg"
  _wr "$cfg" p "$st"; _deferred "devdoc_dir holding LF"
  printf '[project.p]\ndevdoc_dir = "/d/\\tp"\n' > "$cfg"
  _wr "$cfg" p "$st"; _deferred "devdoc_dir holding TAB"
  printf '[project.p]\ndevdoc_dir = "/d/\\u0000p"\n' > "$cfg"
  _wr "$cfg" p "$st"; _deferred "devdoc_dir holding NUL"
  printf '[project.p]\ndevdoc_dir = "/d/p"\n[project."a\\nb"]\nx = 1\n' > "$cfg"
  _wr "$cfg" p "$st"; _deferred "table path holding LF"
  printf '[project.p]\ndevdoc_dir = "/d/p"\n["x\\ty"]\nk = 1\n' > "$cfg"
  _wr "$cfg" p "$st"; _deferred "table path holding TAB"
  printf '[project.p]\ndevdoc_dir = "/d/p"\n' > "$cfg"
  printf 'active_issue = "Issue-\\r1"\n' > "$st"
  _wr "$cfg" p "$st"; _deferred "active_issue holding CR"
  printf 'issue_dir = "/d/\\tI"\n' > "$st"
  _wr "$cfg" p "$st"; _deferred "issue_dir holding TAB"
  printf '[parked]\n"" = true\n' > "$st"
  _wr "$cfg" p "$st"; _deferred "empty parked key"
  printf '[parked]\n"a\\tb" = true\n' > "$st"
  _wr "$cfg" p "$st"; _deferred "parked key holding TAB"
  printf '[parked]\n"a\\nb" = true\n' > "$st"
  _wr "$cfg" p "$st"; _deferred "parked key holding LF"
}

@test "where-read: usage is rc 2" {
  printf '[project.p]\ndevdoc_dir = "/d/p"\n' > "$cfg"
  local rc
  rc=0; python3 "$TOML" where-read > "$d/out" 2>/dev/null || rc=$?
  [ "$rc" -eq 2 ]
  [ ! -s "$d/out" ]
  rc=0; python3 "$TOML" where-read "$cfg" p > "$d/out" 2>/dev/null || rc=$?
  [ "$rc" -eq 2 ]
  [ ! -s "$d/out" ]
  rc=0; python3 "$TOML" where-read "$cfg" p - extra > "$d/out" 2>/dev/null || rc=$?
  [ "$rc" -eq 2 ]
  [ ! -s "$d/out" ]
}
