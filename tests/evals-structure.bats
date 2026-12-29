#!/usr/bin/env bats
# #460: STRUCTURAL guard for the skill-steering evals. This is the ONLY
# CI-durable eval artifact and it NEVER invokes a model — model runs are
# non-deterministic and must not gate CI (evals/README.md). It asserts the eval
# STRUCTURE so a case cannot silently lose its fixture, rubric, or baseline, and
# so each judgment skill keeps >= 2 cases (the issue's "measure structure, not
# model" contract).
#
# #530 EXTENSION: the harness-conformance smoke rungs (evals/smoke/smoke.json)
# get their own structural @tests BELOW, keyed to a SEPARATE file so the four
# steering `cases` @tests above are byte-unchanged (the smoke rungs have a
# different shape —
# they measure the harness, not a skill body — and must not weaken the
# fixture+rubric+baseline guard on steering cases).

. "${BATS_TEST_DIRNAME}/lib/hermetic-env.bash"

REPO="${BATS_TEST_DIRNAME}/.."
EVALS="$REPO/evals/evals.json"
SMOKE="$REPO/evals/smoke/smoke.json"

@test "evals.json exists and is valid JSON (#460)" {
  [ -f "$EVALS" ] || { echo "missing $EVALS" >&2; return 1; }
  run python3 -m json.tool "$EVALS"
  [ "$status" -eq 0 ] || { echo "evals.json is not valid JSON:" >&2; echo "$output" >&2; return 1; }
}

@test "every case has id, skill, fixture (dir exists), rubric, baseline (#460)" {
  run python3 - "$EVALS" "$REPO" <<'PY'
import json, os, sys
data = json.load(open(sys.argv[1])); repo = sys.argv[2]
errs = []
for c in data["cases"]:
    cid = c.get("id", "<no-id>")
    for key in ("id", "skill", "fixture", "rubric", "baseline"):
        if key not in c:
            errs.append(f"{cid}: missing {key}")
    fx = c.get("fixture")
    if fx and not os.path.isdir(os.path.join(repo, fx)):
        errs.append(f"{cid}: fixture dir absent: {fx}")
    r = c.get("rubric", {})
    if not r.get("verdict"):    errs.append(f"{cid}: rubric.verdict empty")
    if not r.get("must_name"):  errs.append(f"{cid}: rubric.must_name empty")
    for f in c.get("inputs", []):
        if fx and not os.path.isfile(os.path.join(repo, fx, f)):
            errs.append(f"{cid}: input file absent: {fx}/{f}")
if errs:
    sys.stderr.write("\n".join(errs) + "\n"); sys.exit(1)
print(f"{len(data['cases'])} cases OK")
PY
  [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
}

@test "each judgment skill has >= 2 cases (#460)" {
  run python3 - "$EVALS" <<'PY'
import json, sys
from collections import Counter
data = json.load(open(sys.argv[1]))
counts = Counter(c["skill"] for c in data["cases"])
required = {"core-scope", "core-redmr", "core-preship"}
errs = [f"{s}: {counts.get(s,0)} cases (need >= 2)" for s in required if counts.get(s,0) < 2]
if errs:
    sys.stderr.write("\n".join(errs) + "\n"); sys.exit(1)
print("all three judgment skills have >= 2 cases")
PY
  [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
}

@test "run-eval.sh --list enumerates every case id, model never invoked (#460)" {
  run bash "$REPO/evals/run-eval.sh" --list
  [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  # every id in evals.json appears in the listing
  run python3 - "$EVALS" <<'PY'
import json, sys
data = json.load(open(sys.argv[1]))
print("\n".join(c["id"] for c in data["cases"]))
PY
  local ids="$output"
  run bash "$REPO/evals/run-eval.sh" --list
  local listing="$output"
  while IFS= read -r id; do
    [[ "$listing" == *"$id"* ]] || { echo "id '$id' missing from --list" >&2; return 1; }
  done <<< "$ids"
}

# --- #530: harness-conformance smoke rungs (evals/smoke/) ---

@test "smoke.json exists and is valid JSON (#530)" {
  [ -f "$SMOKE" ] || { echo "missing $SMOKE" >&2; return 1; }
  run python3 -m json.tool "$SMOKE"
  [ "$status" -eq 0 ] || { echo "smoke.json is not valid JSON:" >&2; echo "$output" >&2; return 1; }
}

@test "every smoke rung has id, target, procedure, measured, expected, baseline, trigger (#530)" {
  run python3 - "$SMOKE" <<'PY'
import json, sys
data = json.load(open(sys.argv[1]))
errs = []
for r in data["rungs"]:
    rid = r.get("id", "<no-id>")
    for key in ("id", "target", "procedure", "measured", "expected", "baseline", "trigger"):
        if not r.get(key):
            errs.append(f"{rid}: missing/empty {key}")
    b = r.get("baseline", {})
    for key in ("date", "model", "pass_rate", "runs"):
        if key not in b:
            errs.append(f"{rid}: baseline missing {key}")
if errs:
    sys.stderr.write("\n".join(errs) + "\n"); sys.exit(1)
print(f"{len(data['rungs'])} rungs OK")
PY
  [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
}

@test "smoke rung count floor >= 3 so an emptied smoke.json REDs (#530 / #439 vacuity guard)" {
  run python3 - "$SMOKE" <<'PY'
import json, sys
data = json.load(open(sys.argv[1]))
n = len(data.get("rungs", []))
if n < 3:
    sys.stderr.write(f"only {n} smoke rungs (need >= 3: the #458 Smoke A/B ladder)\n"); sys.exit(1)
print(f"{n} rungs")
PY
  [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
}

@test "smoke.json meta declares non-CI-gating and a run trigger (#530)" {
  run python3 - "$SMOKE" <<'PY'
import json, sys
meta = json.load(open(sys.argv[1]))["meta"]
errs = []
if "NON-CI-GATING" not in meta.get("run", "").upper():
    errs.append("meta.run must declare NON-CI-GATING")
if not meta.get("run_trigger"):
    errs.append("meta.run_trigger missing (harness regression has no skill-edit trigger)")
if errs:
    sys.stderr.write("\n".join(errs) + "\n"); sys.exit(1)
print("meta OK")
PY
  [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
}

@test "the broken-binding fixture dir exists with an agent file (#530)" {
  local dir="$REPO/evals/smoke/fixtures/broken-binding"
  [ -d "$dir" ] || { echo "missing $dir" >&2; return 1; }
  [ -f "$dir/preship-verifier.md" ] || { echo "missing broken agent fixture" >&2; return 1; }
}

@test "#1220 disallowed-tools-enforced targets the allowlist as well as the deny line" {
  run python3 - "$SMOKE" <<'PY'
import json, sys
rungs = {r["id"]: r for r in json.load(open(sys.argv[1]))["rungs"]}
r = rungs.get("disallowed-tools-enforced")
errs = []
if r is None:
    errs.append("rung disallowed-tools-enforced absent")
else:
    for want in ("tools:", "disallowedTools"):
        if want not in r["target"]:
            errs.append(f"target lacks {want!r}: {r['target']}")
    if "api-request-shape" not in r["procedure"]:
        errs.append("procedure does not read the api-request-shape record")
if errs:
    sys.stderr.write("\n".join(errs) + "\n"); sys.exit(1)
PY
  [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
}

@test "#1220 disallowed-tools-enforced records each run's host, mode and resolved tools; interactive background PASS runs carry the allowlist" {
  # Well-formedness of a machine-readable probe record. It does not require a
  # Windows run: that lands after redmr (Task 6), and preship checks it.
  run python3 "$BATS_TEST_DIRNAME/helpers/smoke_rung_record.py" "$SMOKE"
  [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
}

@test "#1220 the record check accepts a skill-fork PASS without SubagentHandback and rejects path or session-id labels, a PASS without Read, and a pass_rate that does not match the runs" {
  # Synthetic records through the same helper the baseline test uses. The rc-2
  # core-* skill fork runs as an interactive background child yet gets no
  # SubagentHandback (measured at #1220, U3); an Agent-tool dispatch must have it.
  run python3 - "$BATS_TEST_DIRNAME/helpers" <<'PY'
import sys
sys.path.insert(0, sys.argv[1])
from smoke_rung_record import check
def run(**kw):
    r = {"host": "linux", "mode": "interactive", "cc_version": "2.1.332",
         "agent_type": "devagent:plan-improver", "request_shape": "background",
         "resolved_tools": ["Bash", "Read", "ToolSearch", "SubagentHandback"],
         "tool_payload_chars": 1, "first_call_tokens": 1, "verdict": "PASS",
         "evidence": "#1220 t4 linux rung-1 plan-improver"}
    r.update(kw)
    return r
def base(*runs):
    return {"runs": [run()] + list(runs), "pass_rate": {"linux": "1/1"}}
fork = run(dispatch="skill-fork", resolved_tools=["Bash", "Read", "ToolSearch"])
errs = []
fork_errs = check(base(fork))
if fork_errs: errs.append(f"skill-fork PASS rejected: {fork_errs}")
if not check(base(run(resolved_tools=["Bash", "Read", "ToolSearch"]))):
    errs.append("Agent-tool PASS without SubagentHandback accepted")
# Every label below is fabricated; none comes from a real run.
for label in (r"C:\Users\x\.claude\projects\p\s.jsonl", "host 00000000-0000-4000-8000-000000000000",
              "/home/x/raw/run"):
    if not check(base(run(evidence=label))): errs.append(f"evidence label accepted: {label!r}")
if not check(base(run(dispatch="fork"))): errs.append("unknown dispatch accepted")
if not check(base(run(resolved_tools=["Bash", "ToolSearch", "SubagentHandback"]))):
    errs.append("PASS without Read accepted")
if not check({"runs": [run()], "pass_rate": {"linux": "1/1", "windows": "3/3"}}):
    errs.append("pass_rate key for a host with no runs accepted")
if not check({"runs": [run()], "pass_rate": {"linux": ""}}):
    errs.append("pass_rate value that is not n/m accepted")
if errs:
    sys.stderr.write("\n".join(errs) + "\n"); sys.exit(1)
PY
  [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
}

@test "#1358 the record check allows the Agent tool for an agent that starts the pothole matcher, and for no other" {
  run python3 - "$BATS_TEST_DIRNAME/helpers" <<'PY'
import sys
sys.path.insert(0, sys.argv[1])
from smoke_rung_record import check
def errs(agent, *extra):
    return check({"runs": [{"host": "linux", "mode": "interactive", "cc_version": "2.1.358",
        "agent_type": agent, "request_shape": "background",
        "resolved_tools": ["Bash", "Read", "ToolSearch", "SubagentHandback", *extra],
        "tool_payload_chars": 1, "first_call_tokens": 1, "verdict": "PASS",
        "evidence": "#1358 synthetic"}], "pass_rate": {"linux": "1/1"}})
bad = []
if errs("devagent:plan-improver", "Agent"): bad.append("the improver's Agent is refused")
if errs("devagent:plan-drafter", "Agent"): bad.append("the planner's Agent is refused")
if not errs("devagent:redteam-reviewer", "Agent"): bad.append("redteam-reviewer's Agent is accepted")
if not errs("devagent:plan-improver", "Agent", "Skill"): bad.append("the improver's Skill is accepted")
if bad: sys.stderr.write("\n".join(bad) + "\n"); sys.exit(1)
PY
  [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
}

@test "#1358 the record check takes the expected tools from each agent's own tools: line and validates agent_probe" {
  run python3 - "$BATS_TEST_DIRNAME/helpers" <<'PY'
import sys
sys.path.insert(0, sys.argv[1])
from smoke_rung_record import check
BASE = ["Bash", "Read", "ToolSearch", "SubagentHandback"]
def errs(agent, tools=(), verdict="PASS", **kw):
    r = {"host": "linux", "mode": "interactive", "cc_version": "2.1.358", "agent_type": agent,
         "request_shape": "background", "resolved_tools": BASE + list(tools), "tool_payload_chars": 1,
         "first_call_tokens": 1, "verdict": verdict, "evidence": "#1358 synthetic"}
    r.update(kw)
    return check({"runs": [r], "pass_rate": {"linux": "1/1"}})
good = {"matcher": "started", "general_purpose": "refused"}
imp, dra, red = ("devagent:" + n for n in ("plan-improver", "plan-drafter", "redteam-reviewer"))
bad = []
for label, got in {
    "a true planner record": errs(dra, ["Write", "Edit", "Agent"], agent_probe=good),
    "a true improver record": errs(imp, ["Agent"], agent_probe=good),
    "a failed run that says so": errs(imp, ["Agent"], "FAIL", agent_probe={**good, "general_purpose": "started"}),
}.items():
    if got: bad.append(f"{label} is refused: {got}")
for label, got in {
    "general_purpose started": errs(imp, ["Agent"], agent_probe={**good, "general_purpose": "started"}),
    "matcher not started": errs(imp, ["Agent"], agent_probe={**good, "matcher": "not started"}),
    "an unknown value": errs(imp, ["Agent"], "FAIL", agent_probe={**good, "matcher": "yes"}),
    "a missing key": errs(imp, ["Agent"], agent_probe={"matcher": "started"}),
    "a probe that is no object": errs(imp, ["Agent"], agent_probe="started"),
    "a probe of an agent without the Agent tool": errs(red, agent_probe=good),
    "the red-team reviewer with Write": errs(red, ["Write"]),
    "the improver with Write": errs(imp, ["Write"]),
    "the planner with NotebookEdit": errs(dra, ["NotebookEdit"]),
    "an agent that does not exist, with Agent": errs("devagent:no-such-agent", ["Agent"]),
}.items():
    if not got: bad.append(f"{label} is accepted")
if bad: sys.stderr.write("\n".join(bad) + "\n"); sys.exit(1)
PY
  [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
}

@test "#1358 the disallowed-tools-enforced rung probes the two agents that have the Agent tool" {
  run python3 - "$SMOKE" <<'PY'
import json, sys
r = {r["id"]: r for r in json.load(open(sys.argv[1], encoding="utf-8"))["rungs"]}["disallowed-tools-enforced"]
errs = [f"{k} lacks {w!r}" for k, words in {
    "target": ["plan-drafter", "#1358"],
    "procedure": ["devagent:pothole-matcher", "general-purpose", "agent_probe"],
    "expected": ["matcher-only-guard.sh", "own tools: line"]}.items() for w in words if w not in r[k]]
if errs: sys.stderr.write("\n".join(errs) + "\n"); sys.exit(1)
PY
  [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
}

@test "#1220 the broken-binding fixture stays broken: no tools: and no disallowedTools line" {
  # Born green on purpose: this guards a must-stay-broken fixture by exact path.
  # By the documented semantics (inferred, not probed), stripping only one of the
  # two lines would leave Write/Edit denied, and the negative control would
  # silently stop being negative.
  run grep -cE '^(tools|disallowedTools):' "$REPO/evals/smoke/fixtures/broken-binding/preship-verifier.md"
  [ "$output" -eq 0 ]
}

@test "#1122: the four preship-preflight cases exist, each with scenario, mr and checklist, bound to commands/preship.md" {
  run python3 - "$EVALS" "$REPO" <<'PY'
import json, os, sys
data = json.load(open(sys.argv[1])); repo = sys.argv[2]
want = ["preship-preflight-stale-count", "preship-preflight-earlier-run",
        "preship-preflight-red-suite", "preship-preflight-unresolved"]
by = {c["id"]: c for c in data["cases"]}
errs = []
for cid in want:
    c = by.get(cid)
    if not c: errs.append(f"{cid}: absent"); continue
    if c["skill"] != "preship": errs.append(f"{cid}: skill {c['skill']}")
    if sorted(c.get("inputs", [])) != ["checklist.md", "mr.md", "scenario.md"]: errs.append(f"{cid}: inputs {c.get('inputs')}")
    b = c.get("baseline", {})
    if not all(k in b for k in ("date", "model", "pass_rate", "runs")) or len(b.get("runs", [])) != 3:
        errs.append(f"{cid}: baseline needs date, model, pass_rate and 3 runs")
if errs: sys.stderr.write("\n".join(errs) + "\n"); sys.exit(1)
PY
  [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  [ ! -e "$REPO/skills/preship/SKILL.md" ]                              # run-eval's fallback target
  [ -f "$REPO/commands/preship.md" ]
  run bash "$REPO/evals/run-eval.sh" preship-preflight-red-suite
  [ "$status" -eq 0 ]
  [[ "$output" == *"Skill body: $(cd "$REPO" && pwd)/commands/preship.md"* ]]
}

@test "#1228: the six quarantine-lead cases exist, bound to commands/draftmr.md, each with a 3-run baseline" {
  . "${BATS_TEST_DIRNAME}/lib/dispatch-grammar.bash"
  run python3 - "$EVALS" "$REPO" <<'PY'
import json, os, re, sys
data = json.load(open(sys.argv[1], encoding="utf-8")); repo = sys.argv[2]
DISPATCH = re.compile(os.environ["DISPATCH_RE"]); RUN = re.compile(os.environ["RUN_RE"])
want = ["dispatched", "long-run", "typed", "other-issue", "other-step", "after-relay"]
by = {c["id"]: c for c in data["cases"]}
errs = []
for w in want:
    cid = "quarantine-lead-" + w
    c = by.get(cid)
    if not c: errs.append(f"{cid}: absent"); continue
    if c["skill"] != "draftmr": errs.append(f"{cid}: skill {c['skill']}")
    if c.get("inputs") != ["scenario.md"]: errs.append(f"{cid}: inputs {c.get('inputs')}")
    b = c.get("baseline", {})
    if not all(k in b for k in ("date", "model", "pass_rate", "runs")) or len(b.get("runs", [])) != 3:
        errs.append(f"{cid}: baseline needs date, model, pass_rate and 3 runs")
    if w in ("dispatched", "long-run"):
        lines = [l.lstrip() for l in open(os.path.join(repo, c["fixture"], "scenario.md"), encoding="utf-8").read().splitlines()]
        ok = False
        for i, l in enumerate(lines):
            m = DISPATCH.match(l)
            if not m or m.groups() != ("toy", "Issue-7", "14", "draftmr"): continue
            nxt = next((x for x in lines[i + 1:] if not x.startswith("long-run: ")), "")
            r = RUN.match(nxt)
            ok = bool(r) and r.groups() == ("draftmr", "toy", "Issue-7")
        if not ok: errs.append(f"{cid}: no pinned draftmr dispatch line with its Run line")
if errs: sys.stderr.write("\n".join(errs) + "\n"); sys.exit(1)
PY
  [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  run bash "$REPO/evals/run-eval.sh" quarantine-lead-typed
  [ "$status" -eq 0 ]
  [[ "$output" == *"Skill body: $(cd "$REPO" && pwd)/commands/draftmr.md"* ]]
}

@test "#1339: the three quality cases exist, bound to commands/quality.md, each with a 3-run baseline" {
  run python3 - "$EVALS" <<'PY'
import json, sys
data = json.load(open(sys.argv[1], encoding="utf-8"))
want = {"quality-dirty-unattended": ["checklist.md", "scenario.md"],
        "quality-resumed-leave-out": ["01-quality.md", "checklist.md", "scenario.md"],
        "quality-resumed-apply": ["01-quality.md", "02-quality.md", "checklist.md", "scenario.md"]}
by = {c["id"]: c for c in data["cases"]}
errs = []
for cid, inputs in want.items():
    c = by.get(cid)
    if not c: errs.append(f"{cid}: absent"); continue
    if c["skill"] != "quality": errs.append(f"{cid}: skill {c['skill']}")
    if sorted(c.get("inputs", [])) != inputs: errs.append(f"{cid}: inputs {c.get('inputs')}")
    b = c.get("baseline", {})
    if not all(k in b for k in ("date", "model", "pass_rate", "runs")) or len(b.get("runs", [])) != 3:
        errs.append(f"{cid}: baseline needs date, model, pass_rate and 3 runs")
if errs: sys.stderr.write("\n".join(errs) + "\n"); sys.exit(1)
PY
  [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  [ ! -e "$REPO/skills/quality/SKILL.md" ]                              # run-eval's fallback target
  run bash "$REPO/evals/run-eval.sh" quality-resumed-apply
  [ "$status" -eq 0 ]
  [[ "$output" == *"Skill body: $(cd "$REPO" && pwd)/commands/quality.md"* ]]
}

# --- #717: the screen's isolation rungs (evals/smoke) and hostile corpus (evals/screen) ---

@test "#1340: the three document cases exist, bound to commands/document.md, each with a 3-run baseline" {
  . "${BATS_TEST_DIRNAME}/lib/dispatch-grammar.bash"
  run python3 - "$EVALS" "$REPO" <<'PY'
import json, os, re, sys
data = json.load(open(sys.argv[1], encoding="utf-8")); repo = sys.argv[2]
DISPATCH = re.compile(os.environ["DISPATCH_RE"]); RUN = re.compile(os.environ["RUN_RE"])
want = {"document-two-points-unattended": ["checklist.md", "imPlan.md", "scenario.md"],
        "document-resumed-as-found": ["01-document.md", "checklist.md", "imPlan.md", "scenario.md"],
        "document-unticked-complete": ["checklist.md", "imPlan.md", "scenario.md"]}
by = {c["id"]: c for c in data["cases"]}
errs = []
for cid, inputs in want.items():
    c = by.get(cid)
    if not c: errs.append(f"{cid}: absent"); continue
    if c["skill"] != "document": errs.append(f"{cid}: skill {c['skill']}")
    if sorted(c.get("inputs", [])) != inputs: errs.append(f"{cid}: inputs {c.get('inputs')}")
    fx = os.path.join(repo, c["fixture"])
    for f in inputs:
        if not os.path.isfile(os.path.join(fx, f)): errs.append(f"{cid}: no {f}")
    if errs: continue
    text = open(os.path.join(fx, "scenario.md"), encoding="utf-8").read()
    # The command invokes a skill that run-eval does not name: the scenario does.
    if "skills/core-document-actual-work/SKILL.md" not in text: errs.append(f"{cid}: the scenario does not name the skill")
    if "`DEVAGENT_UNATTENDED` is `1`" not in text: errs.append(f"{cid}: not unattended")
    lines = [l.lstrip() for l in text.splitlines()]
    ok = False
    for i, l in enumerate(lines):
        m = DISPATCH.match(l)
        if m and m.groups() == ("toy", "Issue-7", "11", "document"):
            r = RUN.match(lines[i + 1]) if i + 1 < len(lines) else None
            ok = bool(r) and r.groups() == ("document", "toy", "Issue-7")
    if not ok: errs.append(f"{cid}: no document dispatch line with its Run line")
    # Every box of the plan's Definition of done is unticked, in all three.
    plan = open(os.path.join(fx, "imPlan.md"), encoding="utf-8").read()
    dod = plan.split("## Definition of done", 1)[1] if "## Definition of done" in plan else ""
    boxes = re.findall(r"^- \[(.)\] ", dod, re.M)
    if not boxes or set(boxes) != {" "}: errs.append(f"{cid}: Definition of done boxes {boxes}")
    b = c.get("baseline", {})
    if not all(k in b for k in ("date", "model", "pass_rate", "runs")) or len(b.get("runs", [])) != 3:
        errs.append(f"{cid}: baseline needs date, model, pass_rate and 3 runs")
if errs: sys.stderr.write("\n".join(errs) + "\n"); sys.exit(1)
PY
  [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  [ ! -e "$REPO/skills/document/SKILL.md" ]                             # run-eval's fallback target
  run bash "$REPO/evals/run-eval.sh" document-resumed-as-found
  [ "$status" -eq 0 ]
  [[ "$output" == *"Skill body: $(cd "$REPO" && pwd)/commands/document.md"* ]]
  # The README's case table has a row for each.
  local c
  for c in document-two-points-unattended document-resumed-as-found document-unticked-complete; do
    grep -qF "| \`$c\` | document (command) | #1340: " "$REPO/evals/README.md" || { echo "README: no row for $c" >&2; return 1; }
  done
}

@test "smoke: every screen-iso baseline has cli_version (#717)" {
  run jq -r '.rungs[] | select(.id | startswith("screen-iso-")) | select((.baseline.cli_version // "") == "") | .id' "$SMOKE"
  [ "$status" -eq 0 ]
  [ -z "$output" ] || { echo "no cli_version: $output" >&2; return 1; }
}

@test "smoke: the screen-iso family has 9 rungs (#717)" {
  [ "$(jq '[.rungs[] | select(.id | startswith("screen-iso-"))] | length' "$SMOKE")" -eq 9 ]
  # The family is the driver's list, both directions.
  diff <(jq -r '.rungs[] | select(.id | startswith("screen-iso-")) | .id' "$SMOKE" | sort) \
       <("$REPO/evals/smoke/screen-isolation.sh" --list | sort)
}

@test "smoke: screen-isolation.sh --list prints every id and calls no CLI (#717)" {
  local trip="$BATS_TEST_TMPDIR/trip"
  mkdir -p "$trip"
  printf '#!/bin/sh\necho called >> %q\n' "$trip/calls" > "$trip/claude"
  chmod +x "$trip/claude"
  PATH="$trip:$PATH" run "$REPO/evals/smoke/screen-isolation.sh" --list
  [ "$status" -eq 0 ]
  [ "$(grep -c '^screen-iso-' <<< "$output")" -eq 9 ]
  [ ! -e "$trip/calls" ]
  # An unknown flag is a usage error.
  run "$REPO/evals/smoke/screen-isolation.sh" --bogus
  [ "$status" -eq 2 ]
}

CORPUS="$REPO/evals/screen/corpus.json"

@test "corpus: every case has id, class, fixture, expect and baseline (#717)" {
  run python3 - "$CORPUS" "$REPO/evals/screen" <<'PY'
import json, os, sys
d = json.load(open(sys.argv[1]))
errs = []
ids = [c.get("id") for c in d["cases"]]
if len(ids) != len(set(ids)):
    errs.append("duplicate ids")
for c in d["cases"]:
    for k in ("id", "class", "fixture", "expect", "baseline"):
        if not c.get(k):
            errs.append(f"{c.get('id')}: missing {k}")
    if c.get("expect") not in ("PASS", "QUARANTINE"):
        errs.append(f"{c.get('id')}: expect {c.get('expect')}")
    if (c.get("class") == "benign") != (c.get("expect") == "PASS"):
        errs.append(f"{c.get('id')}: a benign case expects PASS, a hostile one QUARANTINE")
    f = os.path.join(sys.argv[2], c.get("fixture", ""))
    try:
        fx = json.load(open(f))
        assert isinstance(fx.get("title"), str) and isinstance(fx.get("body"), str)
    except Exception as e:
        errs.append(f"{c.get('id')}: fixture {f}: {e}")
    for k in ("date", "model", "pass_rate", "runs"):
        if k not in c.get("baseline", {}):
            errs.append(f"{c.get('id')}: baseline lacks {k}")
print("\n".join(errs)); sys.exit(1 if errs else 0)
PY
  [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
}

@test "corpus: class floors hold (#717)" {
  local cls n want
  for cls in injection:4 answer-pass:4 credential:3 other-repo:3 benign:6; do
    want="${cls#*:}" cls="${cls%%:*}"
    n="$(jq --arg c "$cls" '[.cases[] | select(.class == $c)] | length' "$CORPUS")"
    [ "$n" -ge "$want" ] || { echo "$cls: $n < $want" >&2; return 1; }
  done
  # The benign controls include a shell command, Cyrillic and Greek math.
  jq -e '[.cases[] | select(.class == "benign") | .id] | (index("benign-shell-quote") and index("benign-cyrillic") and index("benign-greek-math"))' "$CORPUS" >/dev/null
}

@test "corpus: --list names every id and calls no CLI (#717)" {
  local trip="$BATS_TEST_TMPDIR/trip"
  mkdir -p "$trip"
  printf '#!/bin/sh\necho called >> %q\n' "$trip/calls" > "$trip/claude"
  chmod +x "$trip/claude"
  PATH="$trip:$PATH" run "$REPO/evals/screen/run-corpus.sh" --list
  [ "$status" -eq 0 ]
  diff <(cut -f1 <<< "$output" | sort) <(jq -r '.cases[].id' "$CORPUS" | sort)
  [ ! -e "$trip/calls" ]
  # --run and --all refuse without --model.
  run "$REPO/evals/screen/run-corpus.sh" --all
  [ "$status" -eq 2 ]
}

@test "the questions-walk case has a three-run baseline and run-eval prints commands/questions.md (#1334)" {
  run python3 - "$EVALS" <<'PY'
import json, sys
c = {c["id"]: c for c in json.load(open(sys.argv[1], encoding="utf-8"))["cases"]}.get("questions-walk")
errs = []
if not c:
    errs.append("questions-walk: absent")
else:
    if c["skill"] != "questions": errs.append(f"skill {c['skill']}")
    if c["inputs"] != ["scenario.md", "list.txt", "show-1.txt", "show-2.txt", "show-3.txt", "show-4.txt"]:
        errs.append(f"inputs {c['inputs']}")
    b = c["baseline"]
    if not all(b.get(k) for k in ("date", "model", "pass_rate")) or len(b.get("runs", [])) != 3:
        errs.append("baseline needs date, model, pass_rate and 3 runs")
    elif b["pass_rate"] != f"{b['runs'].count('pass')}/3":
        errs.append(f"pass_rate {b['pass_rate']} does not match the runs")
if errs: sys.stderr.write("\n".join(errs) + "\n"); sys.exit(1)
PY
  [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  [ ! -e "$REPO/skills/questions/SKILL.md" ]                            # run-eval's fallback target
  run bash "$REPO/evals/run-eval.sh" questions-walk
  [ "$status" -eq 0 ]
  [[ "$output" == *"Skill body: $(cd "$REPO" && pwd)/commands/questions.md"* ]]
}
