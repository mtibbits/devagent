#!/usr/bin/env python3
"""The report of /devagent:devdoc-commit (#1414), read from #1388's records.

    records <list|commit> <machine>   the records on stdin, as a report on stdout
    refused                           a run that never started (its reason on stdin)

Exit status: 0 done, 3 incomplete, 4 failed and the last line says so. Any other status
means that this program broke, and scripts/devdoc-commit.sh then prints the last line.

Only an `end` or a `failed` record ends a run. Without one, or after a line that is no
record of version 1, the run was cut off and is reported as failed. Fields, record types,
notes and holds this version does not know are not errors. Python 3.8 or later, stdlib
only; started as `python3 -I`.
"""
import importlib.util
import json
import os
import signal
import sys

# By path: under -I this folder is not on the import path.
_spec = importlib.util.spec_from_file_location(
    "_devdoc_commit", os.path.join(os.path.dirname(os.path.abspath(__file__)),
                                   "devdoc_commit.py"))
_rules = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(_rules)
sanitize = _rules.sanitize

FAILED = 4                      # not 1, which is also what a Python crash gives
CUT = "the run stopped before it said that it had finished"
MAY = "; some items may have been committed"
NOTES = {"off": "left out", "bad-repo": "not read", "unseen": "not read"}
COUNTS = ("committed", "quiet", "held", "still being edited", "switched off", "not read")


class Report:
    def __init__(self, mode, machine):
        self.mode, self.machine = mode, machine
        self.started = False
        self.first = True
        self.counts = dict.fromkeys(COUNTS, 0)

    def out(self, line):
        """One line, at once: the next item may be committed right after it."""
        try:
            print(line, flush=True)
        except OSError:             # nobody reads the report: end without a traceback
            os.dup2(os.open(os.devnull, os.O_WRONLY), sys.stdout.fileno())
            sys.exit(1)

    def header(self, text=""):
        if not self.started:
            self.started = True
            self.out("devdoc-commit" + text)

    def row(self, state, name, reasons):
        self.header()
        machine = self.machine if self.first else " " * len(self.machine)
        self.first = False
        line = "  %s   %-9s  %s" % (machine, state, sanitize(name))
        if reasons:
            line += "   " + sanitize("; ".join(reasons))
        self.out(line)

    def item(self, r):
        state, name = r["state"] + "", r["name"] + ""
        holds = [(h["why"], h["text"] + "") for h in r["holds"]]
        why = [w for w, _ in holds]
        texts = [t for _, t in holds]
        if self.mode == "list":
            # A busy item's own text is its age: computed again from the record's whole
            # seconds it can differ.
            if "busy" in why:
                texts.insert(0, texts.pop(why.index("busy")))
            else:
                age = r["age"]
                texts.insert(0, "age unknown" if age is None else _rules.ago(age))
            if r.get("flight"):
                texts.append("in flight")
        self.row(state, name, texts)
        if state in ("committed", "quiet"):
            self.counts[state] += 1
        elif "busy" in why:
            self.counts["still being edited"] += 1
        else:
            self.counts["switched off" if why == ["off"] else "held"] += 1

    def note(self, r):
        why = r["why"]
        self.row(NOTES.get(why, "note"), r["name"] + "", [r["text"] + ""])
        if why != "off":
            self.counts["not read"] += 1

    def last(self, result, reason=None):
        self.header()
        if reason is None:
            reason = ", ".join("%d %s" % (self.counts[what], what)
                               for what in COUNTS if self.counts[what])
        self.out("  %s: %s" % (result, sanitize(reason or "nothing to commit")))
        return FAILED if result == "failed" else _rules.RESULT[result]

    def record(self, r):
        """Print one record; the exit status when it is the last one, else None."""
        if r["v"] != _rules.VERSION:
            raise ValueError("another version")
        kind = r["type"]
        if kind == "begin":
            self.mode = r["mode"]
            self.header("%s (quiet for %d min)"
                        % (" listing" if self.mode == "list" else "", r["quiet"]))
        elif kind == "item":
            self.item(r)
        elif kind == "note":
            self.note(r)
        elif kind == "failed":
            return self.last("failed", r["text"] + "")
        elif kind == "end":
            if r["result"] not in ("done", "incomplete"):
                raise ValueError("an unknown result")
            return self.last(r["result"])
        return None


def records(mode, machine):
    report = Report(mode, machine)
    while True:
        try:
            status = report.record(json.loads(sys.stdin.buffer.readline()))
        except Exception:       # any fault in a record, an empty or torn line included
            return report.last("failed", CUT + (MAY if report.mode == "commit" else ""))
        if status is not None:
            return status


def main(argv):
    # A Ctrl-C reaches the whole pipeline. The script that commits ends on it, and this
    # program then still has to say so.
    signal.signal(signal.SIGINT, signal.SIG_IGN)
    signal.signal(signal.SIGTERM, signal.SIG_IGN)
    _rules._hosts.utf8_streams()
    if argv[0] == "refused":
        text = sys.stdin.buffer.read().decode("utf-8", "surrogateescape")
        return Report("commit", "").last("failed", text)
    return records(*argv[1:])


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
