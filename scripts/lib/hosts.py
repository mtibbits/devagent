#!/usr/bin/env python3
"""Read and validate the [hosts.<name>] and [launch] config tables (#1152).

    hosts.py resolve <config> <this-hostname>

Exit 0 prints the records, LF-terminated:

    P<TAB><[launch] ssh_program, or an empty field when absent>
    H<TAB><name><TAB><local|ssh|none><TAB><ssh destination, or ->

The first H record is always this machine: the entry whose hostname equals
<this-hostname> ignoring case and surrounding space, else `local`. The other
entries follow in config order. A missing config file reads as no [hosts]
table. Exits: 2 bad argv; 3 one or more invalid values (one stderr line per
violation, in config order; nothing on stdout); 4 config unreadable or not
valid TOML; 5 no TOML parser (tomllib or tomli); 1 a crash.

Walks data["hosts"] itself rather than through _toml.py list-tables, which
drops a quoted [hosts."a.b"] name. Unknown keys in an entry are ignored.
"""

import importlib.util
import os
import pathlib
import re
import sys

USAGE = "usage: hosts.py resolve <config> <this-hostname>"

NAME_RE = r"[A-Za-z0-9][A-Za-z0-9._-]{0,63}"
SSH_RE = r"[A-Za-z0-9._@-]{1,255}"

# D3: C0 (TAB, LF and CR included), DEL, C1, the bidi controls, and lone UTF-16
# surrogates (a JSON "\ud83d" escape decodes to one, and it cannot be written as
# UTF-8). Spelled with escapes so this file holds no raw bidi control. Deliberately
# not chars.py: that module judges pulled text and can fail to load, while a
# table must always print.
_CONTROL = re.compile(
    r"[\x00-\x1f\x7f-\x9f\u061c\u200e\u200f\u202a-\u202e\u2066-\u2069\ud800-\udfff]")

# _toml.py imports tomllib (or tomli) at load: a missing parser is exit 5, not
# a crash.
_LOAD_ERROR = None
try:
    _spec = importlib.util.spec_from_file_location(
        "_hosts_toml", os.path.join(os.path.dirname(os.path.abspath(__file__)), "_toml.py"))
    _toml = importlib.util.module_from_spec(_spec)
    _spec.loader.exec_module(_toml)
except ImportError as _e:  # ModuleNotFoundError included
    _toml = None
    _LOAD_ERROR = _e


class _ConfigError(Exception):
    """Config unreadable or not valid TOML: exit 4 with this line."""


def sanitize(text):
    """Replace every D3 control code point with '?'."""
    return _CONTROL.sub("?", text)


def _has_control(text):
    return _CONTROL.search(text) is not None


def _say(line):
    print("launch: " + line, file=sys.stderr)


def _load(path):
    if not os.path.lexists(path):
        return {}
    try:
        return _toml._load(pathlib.Path(path), retry=True)
    except OSError:
        raise _ConfigError("config not readable: " + path)
    except Exception:
        # Any parse failure, including an integer past the int-conversion limit.
        raise _ConfigError("config is not valid TOML: " + path)


def _key(hostname):
    return hostname.strip().lower()


def _check_entry(name, entry):
    """(errors, hostname or None, ssh or None) for one [hosts.<name>] value."""
    shown = sanitize(name)
    if not isinstance(entry, dict):
        return ["config: [hosts.%s] is not a table" % shown], None, None
    errors = []
    if not re.fullmatch(NAME_RE, name):
        errors.append("config: [hosts.%s]: the name must match %s" % (shown, NAME_RE))
    if name.lower() == "local":
        errors.append("config: [hosts.%s]: 'local' is reserved for this machine's rows "
                      "when no entry matches it" % shown)
    hostname = entry.get("hostname")
    if hostname is None or (isinstance(hostname, str) and not hostname.strip()):
        if hostname is None and any(isinstance(v, dict) for v in entry.values()):
            errors.append("config: [hosts.%s] has no hostname (a name holding '.' must "
                          "be quoted: [hosts.\"a.b\"])" % shown)
        else:
            errors.append("config: [hosts.%s] has no hostname" % shown)
        hostname = None
    elif not isinstance(hostname, str) or _has_control(hostname):
        errors.append("config: [hosts.%s]: hostname must be a non-empty string without "
                      "control characters" % shown)
        hostname = None
    ssh = entry.get("ssh")
    if ssh is not None:
        if isinstance(ssh, str) and ssh.startswith("-"):
            errors.append("config: [hosts.%s]: ssh must not start with '-'" % shown)
        elif not isinstance(ssh, str) or not re.fullmatch(SSH_RE, ssh):
            errors.append("config: [hosts.%s]: ssh may hold only letters, digits, '.', '_', "
                          "'-' and '@' (1 to 255)" % shown)
    return errors, hostname, ssh


def validate(data, this_host):
    """(errors, records). records = {"ssh_program": str or None,
    "hosts": [(name, mode, dest or None)]}, this machine first."""
    errors = []
    entries = []  # (name, hostname, ssh) of entries with no violation
    hosts = data.get("hosts", {})
    if not isinstance(hosts, dict):
        errors.append("config: [hosts] is not a table")
        hosts = {}
    seen = {}  # hostname key -> (name, hostname) of the first entry holding it
    for name, entry in hosts.items():
        entry_errors, hostname, ssh = _check_entry(name, entry)
        errors.extend(entry_errors)
        if hostname is not None:
            key = _key(hostname)
            if key in seen:
                first, first_value = seen[key]
                errors.append("config: [hosts.%s] and [hosts.%s] have the same hostname '%s'"
                              % (sanitize(first), sanitize(name), sanitize(first_value)))
            else:
                seen[key] = (name, hostname)
        if not entry_errors:
            entries.append((name, hostname, ssh))
    ssh_program = None
    launch = data.get("launch", {})
    if not isinstance(launch, dict):
        errors.append("config: [launch] is not a table")
    elif "ssh_program" in launch:
        ssh_program = launch["ssh_program"]
        if not isinstance(ssh_program, str) or not ssh_program or _has_control(ssh_program):
            errors.append("config: [launch] ssh_program must be a non-empty string without "
                          "control characters")
        elif ssh_program.startswith("-"):
            errors.append("config: [launch] ssh_program must not start with '-'")
    if errors:
        return errors, None
    me = _key(this_host)
    first = ("local", "local", None)
    others = []
    for name, hostname, ssh in entries:
        if _key(hostname) == me:
            first = (name, "local", None)
        else:
            others.append((name, "ssh" if ssh is not None else "none", ssh))
    return [], {"ssh_program": ssh_program, "hosts": [first] + others}


def format_records(records):
    lines = ["P\t" + (records["ssh_program"] or "")]
    for name, mode, dest in records["hosts"]:
        lines.append("H\t%s\t%s\t%s" % (name, mode, dest or "-"))
    return "".join(line + "\n" for line in lines)


def parse_records(text):
    """The [(name, mode, dest or None)] of format_records' H lines."""
    hosts = []
    for line in text.split("\n"):
        parts = line.split("\t")
        if parts[0] == "H" and len(parts) == 4:
            hosts.append((parts[1], parts[2], None if parts[3] == "-" else parts[3]))
    return hosts


def utf8_streams():
    """As _toml.py main(): UTF-8 and no newline translation on both streams
    (#294), keeping each stream's errors handler; identity on POSIX."""
    for s in (sys.stdout, sys.stderr):
        try:
            s.reconfigure(newline="", encoding="utf-8", errors=s.errors)
        except (AttributeError, ValueError, OSError):
            pass


def main(argv):
    utf8_streams()
    if len(argv) != 3 or argv[0] != "resolve":
        print(USAGE, file=sys.stderr)
        return 2
    if _LOAD_ERROR is not None:
        _say("python3 with tomllib (3.11+) or tomli is required")
        return 5
    try:
        data = _load(argv[1])
    except _ConfigError as e:
        _say(str(e))
        return 4
    errors, records = validate(data, argv[2])
    for line in errors:
        _say(line)
    if errors:
        return 3
    sys.stdout.write(format_records(records))
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
