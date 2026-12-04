"""#1266: pins on the bats shard job of .github/workflows/test.yml.

The four `bats shard <k> of 4` job names are the required status contexts of the
repository's ruleset, so a rename strands every PR. #1266 added observation only:
`--timing` on the one `bats` call and a non-gating `Host facts` step. These pins
hold that line: the names, the selection rule, the partition of tests/*.bats, the
flags that decide scheduling, and a host step that can never fail the job.

The selection rule and the partition are checked by EXECUTING the workflow's own
`run` text under bash with a stub `bats` first on PATH, never by grepping the file.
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

# The ruleset's required contexts, written out (not derived from the workflow).
CONTEXTS = ["bats shard 1 of 4", "bats shard 2 of 4", "bats shard 3 of 4", "bats shard 4 of 4"]

SELECTION = (
    "mapfile -t files < <(find tests -maxdepth 1 -name '*.bats' | sort \\\n"
    "  | awk -v n=\"$SHARDS\" -v k=\"$SHARD\" 'NR % n == k % n')\n"
    "[ \"${#files[@]}\" -gt 0 ] || { echo \"shard $SHARD/$SHARDS selected no files\" >&2; exit 1; }\n"
)


@pytest.fixture(scope="module")
def text():
    with open(_WF, encoding="utf-8") as fh:
        return fh.read()


@pytest.fixture(scope="module")
def job(text):
    return yaml.safe_load(text)["jobs"]["bats"]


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
    for k in range(1, 5):
        env = dict(os.environ)
        env.update({key: str(v) for key, v in run_step["env"].items()})
        env["SHARD"] = str(k)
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


def _name_for(template, shard):
    return re.sub(r"\$\{\{\s*matrix\.shard\s*\}\}", str(shard), template)


def test_bats_job_names_are_the_ruleset_contexts(job, run_step):
    names = [_name_for(job["name"], k) for k in job["strategy"]["matrix"]["shard"]]
    assert names == CONTEXTS
    assert job["strategy"]["fail-fast"] is False
    assert str(run_step["env"]["SHARDS"]) == "4"


def test_selection_rule_text_is_unchanged(run_step):
    assert SELECTION in run_step["run"]
    assert run_step["env"]["LC_ALL"] == "C.UTF-8"
    assert run_step["env"]["LANG"] == "C.UTF-8"


def test_four_shards_partition_tests_bats(shard_args):
    glob = sorted(f"tests/{n}" for n in os.listdir(os.path.join(_REPO, "tests")) if n.endswith(".bats"))
    assert glob, "tests/*.bats is empty"
    files = []
    for k in range(1, 5):
        mine = [a for a in shard_args[k] if a.endswith(".bats")]
        assert mine, f"shard {k} got no files"
        files += mine
    assert len(files) == len(set(files)), "a file runs in two shards"
    assert sorted(files) == glob


def _bats_line(run_step):
    return [ln for ln in run_step["run"].splitlines() if ln.strip()][-1]


def test_bats_call_flags_and_verdict(run_step, shard_args):
    for k in range(1, 5):
        flags = [a for a in shard_args[k] if not a.endswith(".bats")]
        assert flags == ["--timing", "--jobs", "2", "--no-parallelize-within-files"]
    assert _bats_line(run_step).strip().startswith("bats ")
    assert "continue-on-error" not in run_step


def test_shard_log_lines_the_ci_readers_parse(shard_stdout, shard_args):
    """suite-timing.sh ci-shards and ci-files read "shard k/4: N files" and the two-space list."""
    for k, lines in shard_stdout.items():
        files = [a for a in shard_args[k] if a.endswith(".bats")]
        i = lines.index(f"shard {k}/4: {len(files)} files")
        assert lines[i + 1 : i + 1 + len(files)] == [f"  {f}" for f in files]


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
