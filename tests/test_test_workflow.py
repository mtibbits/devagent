"""#1266, #1034: pins on the bats shard jobs and the `bats shards` gate of .github/workflows/test.yml.

The one `bats shards` job is the repository ruleset's required status context for
every shard (#1034), so the shard jobs' names are free to follow the shard count;
they render from the matrix as `bats shard <k> of <SHARDS>`. These pins hold the
gate's shape and bounds, the shard count, the selection block (scripts/ci/suite-shard.sh
over every tests/*.bats file and the checked-in weights table), the partition of
tests/*.bats, the flags that decide scheduling, the log lines the CI readers parse,
and a host step that can never fail the job.

The selection and the partition are checked by EXECUTING the workflow's own `run`
text under bash with a stub `bats` first on PATH, never by grepping the file.
"""
import os
import re
import stat
import subprocess

import pytest
import yaml

_REPO = os.path.normpath(os.path.join(os.path.dirname(__file__), ".."))
_WF = os.path.join(_REPO, ".github", "workflows", "test.yml")
_README = os.path.join(_REPO, "README.md")

# The shard count. Its other homes, changed together: the matrix list, the gate's first
# argument, and the prose that quotes it (test.yml's header, README.md, CONTRIBUTING.md,
# tests/README.md, the changelog).
SHARDS = 14

SELECTION = (
    "mapfile -t all < <(find tests -maxdepth 1 -name '*.bats' | sort)\n"
    "list=\"$(scripts/ci/suite-shard.sh \"$SHARD\" \"$SHARDS\" scripts/ci/suite-weights.txt \"${all[@]}\")\" \\\n"
    "  || { echo \"shard $SHARD/$SHARDS: no file list\" >&2; exit 1; }\n"
    "mapfile -t files <<<\"$list\"\n"
)

GATE_RE = re.compile(r"^[ \t]*scripts/ci/suite-gate\.sh (\d+) (\d+) (\d+) (\d+)[ \t]*$", re.M)


@pytest.fixture(scope="module")
def text():
    with open(_WF, encoding="utf-8") as fh:
        return fh.read()


@pytest.fixture(scope="module")
def jobs(text):
    return yaml.safe_load(text)["jobs"]


@pytest.fixture(scope="module")
def job(jobs):
    return jobs["bats"]


@pytest.fixture(scope="module")
def gate(jobs):
    return jobs["gate"]


def _step(job, name):
    steps = [s for s in job["steps"] if s.get("name") == name]
    assert len(steps) == 1, f"expected one {name!r} step, found {len(steps)}"
    return steps[0]


@pytest.fixture(scope="module")
def run_step(job):
    return _step(job, "Run bats shard")


@pytest.fixture(scope="module")
def shard_stdout(run_step, tmp_path_factory):
    """{k: stdout lines} from executing the run text per shard under a stub bats."""
    tmp = str(tmp_path_factory.mktemp("stub"))
    stub = os.path.join(tmp, "bats")
    with open(stub, "w", encoding="utf-8") as fh:
        fh.write('#!/usr/bin/env bash\nfor a; do printf "ARG:%s\\n" "$a"; done\n')
    os.chmod(stub, os.stat(stub).st_mode | stat.S_IXUSR)
    out = {}
    for k in range(1, SHARDS + 1):
        env = dict(os.environ)
        env.update({key: str(v) for key, v in run_step["env"].items()})
        env["SHARD"] = str(k)
        env["SHARDS"] = str(SHARDS)   # ${{ strategy.job-total }} on the runner
        env["PATH"] = tmp + os.pathsep + env["PATH"]
        res = subprocess.run(["bash", "-c", run_step["run"]], cwd=_REPO, env=env,
                             capture_output=True, text=True, check=False)
        assert res.returncode == 0, res.stderr
        out[k] = res.stdout.splitlines()
    return out


@pytest.fixture(scope="module")
def shard_args(shard_stdout):
    """{k: [argv words of the stub bats call]}."""
    return {k: [ln[4:] for ln in lines if ln.startswith("ARG:")] for k, lines in shard_stdout.items()}


def _name_for(template, shard, total):
    name = re.sub(r"\$\{\{\s*matrix\.shard\s*\}\}", str(shard), template)
    return re.sub(r"\$\{\{\s*strategy\.job-total\s*\}\}", str(total), name)


def test_bats_job_names_render_from_the_matrix(job, run_step):
    shards = job["strategy"]["matrix"]["shard"]
    assert shards == list(range(1, SHARDS + 1))
    names = [_name_for(job["name"], k, len(shards)) for k in shards]
    assert names == [f"bats shard {k} of {SHARDS}" for k in range(1, SHARDS + 1)]
    assert job["strategy"]["fail-fast"] is False
    assert run_step["env"]["SHARDS"] == "${{ strategy.job-total }}"


def _gate_call(gate):
    steps = [s for s in gate["steps"] if GATE_RE.search(s.get("run", ""))]
    assert len(steps) == 1, "expected exactly one suite-gate.sh call in the gate job"
    return steps[0], tuple(int(x) for x in GATE_RE.search(steps[0]["run"]).groups())


def test_gate_is_the_one_required_context(gate):
    assert gate["name"] == "bats shards"
    assert "needs" not in gate, "a needs: job has no check run until its needs finish (#1197)"
    assert "strategy" not in gate
    assert gate["permissions"] == {"actions": "read", "contents": "read"}
    step, (count, _, _, _) = _gate_call(gate)
    assert step["run"].strip() == f"scripts/ci/suite-gate.sh {count} 30 2100 1800"
    assert count == SHARDS
    assert step["env"]["GH_TOKEN"] == "${{ github.token }}"


def test_gate_bounds_cover_a_full_shard(job, gate):
    _, (_, interval, run_secs, start_secs) = _gate_call(gate)
    assert run_secs > job["timeout-minutes"] * 60, "a shard's own cancel must land before the gate's run bound"
    assert gate["timeout-minutes"] * 60 >= start_secs + run_secs + 300
    assert 0 < interval <= 60


def test_selection_block_text(run_step):
    assert SELECTION in run_step["run"]
    assert run_step["env"]["LC_ALL"] == "C.UTF-8"
    assert run_step["env"]["LANG"] == "C.UTF-8"


def test_shards_partition_tests_bats(shard_args):
    glob = sorted(f"tests/{n}" for n in os.listdir(os.path.join(_REPO, "tests")) if n.endswith(".bats"))
    assert glob, "tests/*.bats is empty"
    files = []
    for k in range(1, SHARDS + 1):
        mine = [a for a in shard_args[k] if a.endswith(".bats")]
        assert mine, f"shard {k} got no files"
        files += mine
    assert len(files) == len(set(files)), "a file runs in two shards"
    assert sorted(files) == glob


def _bats_line(run_step):
    return [ln for ln in run_step["run"].splitlines() if ln.strip()][-1]


def test_bats_call_flags_and_verdict(run_step, shard_args):
    for k in range(1, SHARDS + 1):
        flags = [a for a in shard_args[k] if not a.endswith(".bats")]
        assert flags == ["--timing", "--jobs", "2", "--no-parallelize-within-files"]
    assert _bats_line(run_step).strip().startswith("bats ")
    assert "continue-on-error" not in run_step


def test_shard_log_lines_the_ci_readers_parse(shard_stdout, shard_args):
    """suite-timing.sh ci-shards and ci-files read "shard k/K: N files" and the two-space
    list, in the order bats gets the files."""
    assert sorted(shard_stdout) == list(range(1, SHARDS + 1))
    for k, lines in shard_stdout.items():
        files = [a for a in shard_args[k] if a.endswith(".bats")]
        i = lines.index(f"shard {k}/{SHARDS}: {len(files)} files")
        assert lines[i + 1 : i + 1 + len(files)] == [f"  {f}" for f in files]


def test_a_table_error_fails_the_shard_before_bats_runs(run_step, tmp_path):
    """A malformed weights table stops the shard with no bats call (never an empty run)."""
    tree = tmp_path / "tree"
    (tree / "tests").mkdir(parents=True)
    (tree / "scripts" / "ci").mkdir(parents=True)
    (tree / "tests" / "one.bats").write_text('@test "x" { true; }\n', encoding="utf-8")
    shard = os.path.join(_REPO, "scripts", "ci", "suite-shard.sh")
    with open(shard, encoding="utf-8") as fh:
        (tree / "scripts" / "ci" / "suite-shard.sh").write_text(fh.read(), encoding="utf-8")
    os.chmod(tree / "scripts" / "ci" / "suite-shard.sh", 0o755)
    (tree / "scripts" / "ci" / "suite-weights.txt").write_text("one.bats x\n", encoding="utf-8")
    bin_dir = tmp_path / "bin"
    bin_dir.mkdir()
    marker = tmp_path / "bats-ran"
    (bin_dir / "bats").write_text(f'#!/usr/bin/env bash\ntouch "{marker}"\n', encoding="utf-8")
    os.chmod(bin_dir / "bats", 0o755)
    env = dict(os.environ)
    env.update({key: str(v) for key, v in run_step["env"].items()})
    env.update({"SHARD": "1", "SHARDS": "1", "PATH": str(bin_dir) + os.pathsep + env["PATH"]})
    res = subprocess.run(["bash", "-c", run_step["run"]], cwd=tree, env=env,
                         capture_output=True, text=True, check=False)
    assert res.returncode != 0
    assert not marker.exists(), "bats ran after the table error"
    assert "shard 1/1: no file list" in res.stderr
    assert "suite-shard: bad weights line 1: one.bats x" in res.stderr


def test_host_facts_step_is_observational(job):
    names = [s.get("name", s.get("uses")) for s in job["steps"]]
    assert names == ["actions/checkout@v4", "Install dependencies", "Run bats shard", "Host facts"]
    host = _step(job, "Host facts")
    assert host["if"] == "always()"
    assert host["continue-on-error"] is True
    assert host["run"].strip() == "scripts/ci/suite-timing.sh host"


def _norm(s):
    return " ".join(s.split())


def test_quoted_bats_command_matches_the_run_line(text, run_step):
    """A consistency pin: every place that quotes the CI bats command quotes the run line."""
    cmd = _norm(_bats_line(run_step).replace('"${files[@]}"', ""))
    header = []
    for ln in text.splitlines():
        if not ln.startswith("#"):
            break
        header.append(re.sub(r"^# ?", "", ln))
    assert cmd in _norm(" ".join(header)), "test.yml's header does not quote the run line"
    with open(_README, encoding="utf-8") as fh:
        paras = fh.read().split("\n\n")
    para = [p for p in paras if p.startswith("CI (`.github/workflows/test.yml`)")]
    assert len(para) == 1
    assert cmd in _norm(para[0]), "README.md's CI paragraph does not quote the run line"
