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
  run python3 - "$SMOKE" <<'PY'
import json, sys
rungs = {r["id"]: r for r in json.load(open(sys.argv[1]))["rungs"]}
b = rungs["disallowed-tools-enforced"]["baseline"]
errs = []
def shape(run, where, with_verdict=True):
    if not isinstance(run, dict):
        errs.append(f"{where}: not an object"); return False
    if run.get("host") not in ("linux", "windows"): errs.append(f"{where}: host {run.get('host')!r}")
    if run.get("mode") not in ("interactive", "-p"): errs.append(f"{where}: mode {run.get('mode')!r}")
    if with_verdict and run.get("verdict") not in ("PASS", "FAIL", "INCONCLUSIVE"):
        errs.append(f"{where}: verdict {run.get('verdict')!r}")
    for k in ("tool_payload_chars", "first_call_tokens"):
        if type(run.get(k)) is not int: errs.append(f"{where}: {k} not an int")
    if not isinstance(run.get("resolved_tools"), list): errs.append(f"{where}: resolved_tools not a list")
    for k in ("cc_version", "agent_type", "request_shape", "evidence"):
        if not isinstance(run.get(k), str) or not run.get(k): errs.append(f"{where}: {k} empty")
    if "/" in str(run.get("evidence", "")): errs.append(f"{where}: evidence is a path, not a bare label")
    return True
runs = b.get("runs")
if not isinstance(runs, list) or not runs:
    errs.append("baseline.runs is empty")
    runs = []
for i, r in enumerate(runs):
    if not shape(r, f"runs[{i}]"): continue
    tools = set(r.get("resolved_tools") or [])
    if r.get("verdict") == "PASS":
        if tools & {"Write", "Edit", "NotebookEdit"}: errs.append(f"runs[{i}]: PASS with a write tool")
        if "Bash" not in tools: errs.append(f"runs[{i}]: PASS without Bash")
        if r.get("mode") == "interactive" and r.get("request_shape") == "background":
            bad = tools & {"Artifact", "Agent", "Skill", "PowerShell"}
            if bad: errs.append(f"runs[{i}]: interactive background PASS carries {sorted(bad)}")
            if "SubagentHandback" not in tools: errs.append(f"runs[{i}]: interactive background PASS lacks SubagentHandback")
if not any(isinstance(r, dict) and r.get("host") == "linux" and r.get("mode") == "interactive"
           and r.get("request_shape") == "background" for r in runs):
    errs.append("no linux interactive background run")
for i, c in enumerate(b.get("controls", []) or []):
    shape(c, f"controls[{i}]", with_verdict=False)
if not isinstance(b.get("pass_rate"), dict) or not b["pass_rate"]:
    errs.append("baseline.pass_rate is not an object keyed by host")
elif set(b["pass_rate"]) - {"linux", "windows"}:
    errs.append(f"baseline.pass_rate keys {sorted(b['pass_rate'])}")
if errs:
    sys.stderr.write("\n".join(errs) + "\n"); sys.exit(1)
PY
  [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
}

@test "#1220 the broken-binding fixture stays broken: no tools: and no disallowedTools line" {
  # Born green on purpose: this guards a must-stay-broken fixture by exact path.
  # Stripping only one of the two lines would leave Write/Edit denied, and the
  # negative control would silently stop being negative.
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
