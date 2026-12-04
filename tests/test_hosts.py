"""Tests for scripts/lib/hosts.py (#1152): the [hosts]/[launch] reader and validator.

The module is loaded by path (importlib) for the sanitize legs; every config leg
runs the CLI from tmp_path with a relative config path, as capacity.bats does
for Git Bash. Expected text is literal, never derived from the code under test.
"""
import importlib.util
import os
import subprocess
import sys
from pathlib import Path

import pytest

REPO = Path(__file__).resolve().parent.parent
HOSTS = REPO / "scripts" / "lib" / "hosts.py"

NAME_MSG = "the name must match [A-Za-z0-9][A-Za-z0-9._-]{0,63}"
SSH_CHARS_MSG = "ssh may hold only letters, digits, '.', '_', '-' and '@' (1 to 255)"


def _module():
    spec = importlib.util.spec_from_file_location("hosts_under_test", HOSTS)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


def _run(tmp_path, toml, this_host="lap", env=None, write=True):
    if write:
        (tmp_path / "config.toml").write_bytes(toml.encode("utf-8"))
    proc = subprocess.run(
        [sys.executable, str(HOSTS), "resolve", "config.toml", this_host],
        cwd=str(tmp_path), capture_output=True,
        env=dict(os.environ, **(env or {})))
    return proc.returncode, proc.stdout.decode("utf-8"), proc.stderr.decode("utf-8")


def _err_lines(err):
    return err.splitlines()


def _refused(tmp_path, toml, this_host="lap"):
    rc, out, err = _run(tmp_path, toml, this_host)
    assert rc == 3, (rc, out, err)
    assert out == ""
    return _err_lines(err)


# --- names --------------------------------------------------------------------

@pytest.mark.parametrize("name", ["a", "nuc-1", "a.b_c", "a" * 64])
def test_name_rule_accepts(tmp_path, name):
    rc, out, err = _run(tmp_path, '[hosts."%s"]\nhostname = "h1"\nssh = "d"\n' % name)
    assert (rc, err) == (0, "")
    assert out == "P\t\nH\tlocal\tlocal\t-\nH\t%s\tssh\td\n" % name


@pytest.mark.parametrize("name,shown", [
    ("-a", "-a"), (".a", ".a"), ("a b", "a b"), ("a" * 65, "a" * 65),
    ("a\\n", "a?"), ("\u00fc", "\u00fc"),
])
def test_name_rule(tmp_path, name, shown):
    lines = _refused(tmp_path, '[hosts."%s"]\nhostname = "h1"\n' % name)
    assert lines == ["launch: config: [hosts.%s]: %s" % (shown, NAME_MSG)]


@pytest.mark.parametrize("name", ["local", "LOCAL"])
def test_local_name_refused(tmp_path, name):
    lines = _refused(tmp_path, '[hosts.%s]\nhostname = "h1"\nssh = "d"\n' % name)
    assert lines == ["launch: config: [hosts.%s]: 'local' is reserved for this "
                     "machine's rows when no entry matches it" % name]


# --- hostname -----------------------------------------------------------------

@pytest.mark.parametrize("body", ["", 'hostname = ""\n', 'hostname = "  "\n'])
def test_hostname_missing_empty(tmp_path, body):
    lines = _refused(tmp_path, "[hosts.nuc]\nssh = \"d\"\n" + body)
    assert lines == ["launch: config: [hosts.nuc] has no hostname"]


@pytest.mark.parametrize("body", ["hostname = 3\n", 'hostname = "a\\u001bb"\n',
                                  'hostname = "a\\tb"\n'])
def test_hostname_wrongtype_or_control(tmp_path, body):
    lines = _refused(tmp_path, "[hosts.nuc]\n" + body)
    assert lines == ["launch: config: [hosts.nuc]: hostname must be a non-empty "
                     "string without control characters"]


def test_unquoted_dotted_name_hint(tmp_path):
    lines = _refused(tmp_path, '[hosts.nuc.lan]\nhostname = "h1"\n')
    assert lines == ["launch: config: [hosts.nuc] has no hostname (a name holding "
                     "'.' must be quoted: [hosts.\"a.b\"])"]


def test_duplicate_hostname_ignoring_case(tmp_path):
    lines = _refused(tmp_path, '[hosts.a]\nhostname = "NUC"\n[hosts.b]\nhostname = "nuc"\n')
    assert lines == ["launch: config: [hosts.a] and [hosts.b] have the same hostname 'NUC'"]


# --- ssh ----------------------------------------------------------------------

@pytest.mark.parametrize("dest", ["nuc;id", "a b", "x/y", "h:22", "a" * 256, ""])
def test_ssh_chars_refused(tmp_path, dest):
    lines = _refused(tmp_path, '[hosts.nuc]\nhostname = "h1"\nssh = "%s"\n' % dest)
    assert lines == ["launch: config: [hosts.nuc]: " + SSH_CHARS_MSG]


def test_ssh_wrong_type_refused(tmp_path):
    lines = _refused(tmp_path, '[hosts.nuc]\nhostname = "h1"\nssh = 22\n')
    assert lines == ["launch: config: [hosts.nuc]: " + SSH_CHARS_MSG]


@pytest.mark.parametrize("dest", ["-nuc", "-oProxyCommand=x"])
def test_ssh_leading_dash_refused(tmp_path, dest):
    lines = _refused(tmp_path, '[hosts.nuc]\nhostname = "h1"\nssh = "%s"\n' % dest)
    assert lines == ["launch: config: [hosts.nuc]: ssh must not start with '-'"]


def test_ssh_accepts_user_at_host(tmp_path):
    rc, out, err = _run(tmp_path, '[hosts.nuc]\nhostname = "h1"\nssh = "me@nuc.lan"\n')
    assert (rc, err) == (0, "")
    assert out.splitlines()[2] == "H\tnuc\tssh\tme@nuc.lan"


# --- every violation, one line each -------------------------------------------

def test_one_line_per_violation(tmp_path):
    lines = _refused(tmp_path, '[hosts.x1]\nssh = "a;b"\n[hosts.x2]\nhostname = "h2"\nssh = "-z"\n')
    assert lines == [
        "launch: config: [hosts.x1] has no hostname",
        "launch: config: [hosts.x1]: " + SSH_CHARS_MSG,
        "launch: config: [hosts.x2]: ssh must not start with '-'",
    ]


def test_two_violations_one_entry(tmp_path):
    # [hosts."a b"]: no other keys, so a bad name and no hostname.
    lines = _refused(tmp_path, '[hosts."a b"]\n')
    assert lines == ["launch: config: [hosts.a b]: " + NAME_MSG,
                     "launch: config: [hosts.a b] has no hostname"]


def test_hosts_not_a_table(tmp_path):
    assert _refused(tmp_path, "hosts = 3\n") == ["launch: config: [hosts] is not a table"]


def test_entry_not_a_table(tmp_path):
    lines = _refused(tmp_path, "[hosts]\nnuc = 3\n")
    assert lines == ["launch: config: [hosts.nuc] is not a table"]


def test_unknown_keys_ignored(tmp_path):
    rc, out, err = _run(tmp_path, '[hosts.nuc]\nhostname = "h1"\nssh = "d"\nport = 22\n')
    assert (rc, err) == (0, "")


# --- records ------------------------------------------------------------------

def test_records_match_case_insensitively(tmp_path):
    rc, out, err = _run(tmp_path, '[hosts.nuc]\nhostname = "nuc-1"\nssh = "nuc"\n'
                                  '[hosts.desk]\nhostname = "desk"\nssh = "d@desk"\n',
                        this_host=" NUC-1 ")
    assert (rc, err) == (0, "")
    assert out == "P\t\nH\tnuc\tlocal\t-\nH\tdesk\tssh\td@desk\n"


def test_matching_entry_listed_first_whatever_its_position(tmp_path):
    rc, out, err = _run(tmp_path, '[hosts.desk]\nhostname = "desk"\nssh = "desk"\n'
                                  '[hosts.lap]\nhostname = "LAP"\n',
                        this_host="lap")
    assert out == "P\t\nH\tlap\tlocal\t-\nH\tdesk\tssh\tdesk\n"


def test_no_match_adds_local_first(tmp_path):
    rc, out, err = _run(tmp_path, '[hosts.nuc]\nhostname = "nuc-1"\nssh = "nuc"\n')
    assert (rc, err) == (0, "")
    assert out == "P\t\nH\tlocal\tlocal\t-\nH\tnuc\tssh\tnuc\n"


def test_no_hosts_table_is_local_only(tmp_path):
    rc, out, err = _run(tmp_path, '[other]\nx = 1\n')
    assert (rc, out, err) == (0, "P\t\nH\tlocal\tlocal\t-\n", "")


def test_empty_hosts_table_is_local_only(tmp_path):
    rc, out, err = _run(tmp_path, '[hosts]\n')
    assert (rc, out, err) == (0, "P\t\nH\tlocal\tlocal\t-\n", "")


def test_missing_config_is_local_only(tmp_path):
    rc, out, err = _run(tmp_path, "", write=False)
    assert (rc, out, err) == (0, "P\t\nH\tlocal\tlocal\t-\n", "")


def test_entry_without_ssh(tmp_path):
    toml = '[hosts.win]\nhostname = "winlap"\n[hosts.nuc]\nhostname = "nuc"\nssh = "nuc"\n'
    rc, out, _ = _run(tmp_path, toml, this_host="nuc")
    assert out == "P\t\nH\tnuc\tlocal\t-\nH\twin\tnone\t-\n"
    rc, out, _ = _run(tmp_path, toml, this_host="winlap")
    assert out == "P\t\nH\twin\tlocal\t-\nH\tnuc\tssh\tnuc\n"


def test_quoted_dotted_name_kept(tmp_path):
    rc, out, err = _run(tmp_path, '[hosts."nuc.lan"]\nhostname = "h1"\nssh = "nuc"\n')
    assert (rc, err) == (0, "")
    assert out == "P\t\nH\tlocal\tlocal\t-\nH\tnuc.lan\tssh\tnuc\n"


# --- [launch] ssh_program -----------------------------------------------------

def test_ssh_program_line(tmp_path):
    rc, out, err = _run(tmp_path, '[launch]\nssh_program = "C:/x y/ssh.exe"\n')
    assert (rc, out, err) == (0, "P\tC:/x y/ssh.exe\nH\tlocal\tlocal\t-\n", "")


@pytest.mark.parametrize("body", ["ssh_program = true\n", 'ssh_program = ""\n',
                                  'ssh_program = "a\\nb"\n'])
def test_ssh_program_refused(tmp_path, body):
    lines = _refused(tmp_path, "[launch]\n" + body)
    assert lines == ["launch: config: [launch] ssh_program must be a non-empty "
                     "string without control characters"]


def test_ssh_program_leading_dash_refused(tmp_path):
    lines = _refused(tmp_path, '[launch]\nssh_program = "-oProxyCommand=x"\n')
    assert lines == ["launch: config: [launch] ssh_program must not start with '-'"]


def test_launch_not_a_table(tmp_path):
    assert _refused(tmp_path, "launch = 1\n") == ["launch: config: [launch] is not a table"]


# --- exit 4, exit 5, argv -----------------------------------------------------

def test_unreadable_and_invalid_toml_exit_4(tmp_path):
    (tmp_path / "config.toml").mkdir()
    rc, out, err = _run(tmp_path, "", write=False)
    assert (rc, out, err) == (4, "", "launch: config not readable: config.toml\n")
    (tmp_path / "config.toml").rmdir()
    rc, out, err = _run(tmp_path, "[hosts\n")
    assert (rc, out, err) == (4, "", "launch: config is not valid TOML: config.toml\n")


def test_no_toml_parser_exit_5(tmp_path):
    (tmp_path / "config.toml").write_text("[hosts]\n")
    code = ("import sys, runpy; sys.modules['tomllib'] = None; sys.modules['tomli'] = None; "
            "sys.argv = ['hosts.py', 'resolve', 'config.toml', 'lap']; "
            "runpy.run_path(%r, run_name='__main__')" % str(HOSTS))
    proc = subprocess.run([sys.executable, "-c", code], cwd=str(tmp_path), capture_output=True)
    assert proc.returncode == 5
    assert proc.stdout == b""
    assert proc.stderr == b"launch: python3 with tomllib (3.11+) or tomli is required\n"


@pytest.mark.parametrize("argv", [[], ["resolve"], ["resolve", "c"], ["bogus", "c", "h"],
                                  ["resolve", "c", "h", "x"]])
def test_bad_argv_exit_2(tmp_path, argv):
    proc = subprocess.run([sys.executable, str(HOSTS)] + argv, cwd=str(tmp_path),
                          capture_output=True)
    assert proc.returncode == 2
    assert proc.stdout == b""
    assert proc.stderr.startswith(b"usage: hosts.py resolve <config> <this-hostname>")


# --- output encoding ----------------------------------------------------------

def test_utf8_lf_output_under_a_legacy_codec(tmp_path):
    env = {"PYTHONIOENCODING": "cp1252"}
    rc, out, err = _run(tmp_path, '[launch]\nssh_program = "C:/\u0142/ssh.exe"\n', env=env)
    assert (rc, out) == (0, "P\tC:/\u0142/ssh.exe\nH\tlocal\tlocal\t-\n")
    rc, out, err = _run(tmp_path, '[hosts."\u0142"]\nhostname = "h"\n', env=env)
    assert rc == 3
    assert err == "launch: config: [hosts.\u0142]: %s\n" % NAME_MSG


# --- sanitize (D3) ------------------------------------------------------------

@pytest.mark.parametrize("ch", ["\x00", "\t", "\n", "\r", "\x1b", "\x1f", "\x7f", "\x80",
                                "\x9f", "\u061c", "\u200e", "\u200f", "\u202a", "\u202e",
                                "\u2066", "\u2069", "\ud800", "\udbff", "\udc00", "\udfff"])
def test_sanitize_replaces_the_class(ch):
    assert _module().sanitize("a" + ch + "b") == "a?b"


@pytest.mark.parametrize("text", [" ", "\u00a0", "\u00e9", "\u200d", "\u2070", "\u202f",
                                  "\u2065", "plain ascii"])
def test_sanitize_keeps_the_rest(text):
    assert _module().sanitize(text) == text
