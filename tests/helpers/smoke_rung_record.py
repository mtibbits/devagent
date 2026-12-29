"""#1220: well-formedness of the disallowed-tools-enforced rung's probe record.

    python3 smoke_rung_record.py <smoke.json>

Exits 0 when the rung's baseline is well formed; else prints one line per
problem on stderr and exits 1. Shared by tests/evals-structure.bats so the
guard and its synthetic self-checks run one predicate (register Issue-585).
"""
import json
import os
import re
import sys

# Keep in step with WRITE_TOOL_ERE in tests/agents.bats.
WRITE = {"Write", "Edit", "NotebookEdit"}
CEILING = {"Artifact", "Agent", "Skill", "PowerShell"}
AGENTS = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "..", "agents")
PROBE = {"matcher": ("started", "not started"), "general_purpose": ("refused", "started")}
UUID_RE = re.compile(r"[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-")
PASS_RATE_RE = re.compile(r"^\d+/\d+$")


def own_tools(agent_type):
    """The names on the agent's own tools: line (pinned by tests/agents.bats); none for an unknown agent."""
    name = str(agent_type or "").removeprefix("devagent:")
    if not re.fullmatch(r"[a-z-]+", name):
        return set()
    try:
        with open(os.path.join(AGENTS, f"{name}.md"), encoding="utf-8") as f:
            line = next((ln for ln in f.read().split("\n---", 1)[0].split("\n") if ln.startswith("tools:")), "")
    except OSError:
        return set()
    return {t.strip() for t in line[len("tools:"):].split(",")}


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
        # A bare label: no path separator, drive colon or session id (#1220 privacy).
        ev = str(run.get("evidence", ""))
        if any(c in ev for c in "/\\:") or UUID_RE.search(ev):
            errs.append(f"{where}: evidence is a path or session id, not a bare label")
        # #1358: what the agent got when it called the matcher and general-purpose.
        if "agent_probe" in run:
            probe = run["agent_probe"]
            if not isinstance(probe, dict) or set(probe) != set(PROBE) or any(probe[k] not in PROBE[k] for k in PROBE):
                errs.append(f"{where}: agent_probe {probe!r}")
            elif "Agent" not in own_tools(run.get("agent_type")):
                errs.append(f"{where}: agent_probe on an agent without the Agent tool")
            elif run.get("verdict") == "PASS" and probe != {"matcher": "started", "general_purpose": "refused"}:
                errs.append(f"{where}: PASS with agent_probe {probe!r}")
        return True

    runs = baseline.get("runs")
    if not isinstance(runs, list) or not runs:
        errs.append("baseline.runs is empty")
        runs = []
    background_hosts = set()
    for i, r in enumerate(runs):
        if not shape(r, f"runs[{i}]"):
            continue
        interactive_bg = r.get("mode") == "interactive" and r.get("request_shape") == "background"
        if interactive_bg:
            background_hosts.add(r.get("host"))
        if r.get("verdict") != "PASS":
            continue
        tools = set(r.get("resolved_tools") or [])
        own = own_tools(r.get("agent_type"))
        if tools & (WRITE - own):
            errs.append(f"runs[{i}]: PASS with a write tool")
        for need in ("Bash", "Read"):
            if need not in tools:
                errs.append(f"runs[{i}]: PASS without {need}")
        if interactive_bg:
            bad = tools & (CEILING - own)
            if bad:
                errs.append(f"runs[{i}]: interactive background PASS carries {sorted(bad)}")
            # An Agent-tool dispatch gets the session's hand-back tool; the rc-2
            # skill fork (dispatch: skill-fork) does not, by measurement.
            if r.get("dispatch", "agent") == "agent" and "SubagentHandback" not in tools:
                errs.append(f"runs[{i}]: interactive Agent-tool background PASS lacks SubagentHandback")
    if "linux" not in background_hosts:
        errs.append("no linux interactive background run")
    for i, c in enumerate(baseline.get("controls", []) or []):
        shape(c, f"controls[{i}]", with_verdict=False)
    pr = baseline.get("pass_rate")
    if not isinstance(pr, dict) or not pr:
        errs.append("baseline.pass_rate is not an object keyed by host")
    else:
        if set(pr) != background_hosts:
            errs.append(f"baseline.pass_rate keys {sorted(pr)} != hosts with interactive "
                        f"background runs {sorted(background_hosts)}")
        for host, rate in pr.items():
            if not isinstance(rate, str) or not PASS_RATE_RE.match(rate):
                errs.append(f"baseline.pass_rate[{host!r}] {rate!r} is not n/m")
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
