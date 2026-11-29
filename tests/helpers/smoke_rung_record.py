"""#1220: well-formedness of the disallowed-tools-enforced rung's probe record.

    python3 smoke_rung_record.py <smoke.json>

Exits 0 when the rung's baseline is well formed; else prints one line per
problem on stderr and exits 1. Shared by tests/evals-structure.bats so the
guard and its synthetic self-checks run one predicate (register Issue-585).
"""
import json
import re
import sys

WRITE = {"Write", "Edit", "NotebookEdit"}
# An interactive Agent-tool background dispatch gets the session's hand-back
# tool; the rc-2 skill fork (dispatch: skill-fork) does not, by measurement.
CEILING = {"Artifact", "Agent", "Skill", "PowerShell"}
# A bare label: no path separator, drive colon or session id (#1220 privacy).
UUID_RE = re.compile(r"[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-")


def check(baseline):
    errs = []

    def shape(run, where, with_verdict=True):
        if not isinstance(run, dict):
            errs.append(f"{where}: not an object")
            return False
        if run.get("host") not in ("linux", "windows"):
            errs.append(f"{where}: host {run.get('host')!r}")
        if run.get("mode") not in ("interactive", "-p"):
            errs.append(f"{where}: mode {run.get('mode')!r}")
        if run.get("dispatch", "agent") not in ("agent", "skill-fork"):
            errs.append(f"{where}: dispatch {run.get('dispatch')!r}")
        if with_verdict and run.get("verdict") not in ("PASS", "FAIL", "INCONCLUSIVE"):
            errs.append(f"{where}: verdict {run.get('verdict')!r}")
        for k in ("tool_payload_chars", "first_call_tokens"):
            if type(run.get(k)) is not int:
                errs.append(f"{where}: {k} not an int")
        if not isinstance(run.get("resolved_tools"), list):
            errs.append(f"{where}: resolved_tools not a list")
        for k in ("cc_version", "agent_type", "request_shape", "evidence"):
            if not isinstance(run.get(k), str) or not run.get(k):
                errs.append(f"{where}: {k} empty")
        ev = str(run.get("evidence", ""))
        if any(c in ev for c in "/\\:") or UUID_RE.search(ev):
            errs.append(f"{where}: evidence is a path or session id, not a bare label")
        return True

    runs = baseline.get("runs")
    if not isinstance(runs, list) or not runs:
        errs.append("baseline.runs is empty")
        runs = []
    for i, r in enumerate(runs):
        if not shape(r, f"runs[{i}]"):
            continue
        tools = set(r.get("resolved_tools") or [])
        if r.get("verdict") != "PASS":
            continue
        if tools & WRITE:
            errs.append(f"runs[{i}]: PASS with a write tool")
        if "Bash" not in tools:
            errs.append(f"runs[{i}]: PASS without Bash")
        if r.get("mode") == "interactive" and r.get("request_shape") == "background":
            bad = tools & CEILING
            if bad:
                errs.append(f"runs[{i}]: interactive background PASS carries {sorted(bad)}")
            if r.get("dispatch", "agent") == "agent" and "SubagentHandback" not in tools:
                errs.append(f"runs[{i}]: interactive Agent-tool background PASS lacks SubagentHandback")
    if not any(isinstance(r, dict) and r.get("host") == "linux" and r.get("mode") == "interactive"
               and r.get("request_shape") == "background" for r in runs):
        errs.append("no linux interactive background run")
    for i, c in enumerate(baseline.get("controls", []) or []):
        shape(c, f"controls[{i}]", with_verdict=False)
    pr = baseline.get("pass_rate")
    if not isinstance(pr, dict) or not pr:
        errs.append("baseline.pass_rate is not an object keyed by host")
    elif set(pr) - {"linux", "windows"}:
        errs.append(f"baseline.pass_rate keys {sorted(pr)}")
    return errs


def main(path):
    rungs = {r["id"]: r for r in json.load(open(path, encoding="utf-8"))["rungs"]}
    errs = check(rungs["disallowed-tools-enforced"]["baseline"])
    if errs:
        sys.stderr.write("\n".join(errs) + "\n")
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1]))
