#!/usr/bin/env python3
"""The split rules at scope: thresholds and the R1/R2/T1 decision (#1318; spec §13.9).

R1 fires when the production midpoint is over split_r1_prod_lines, R2 when the
production plus tests midpoints are at or over split_r2_code_lines. T1 flags a
split candidate when the agent-hours midpoint is over split_t1_hours, and never
holds. Docs and other lines enter no rule. The bins and the hours come from the
plan's checked size line (plan-estimate.py).

Each threshold is read from [project.<name>], then [defaults], then SHIPPED; the
first layer that has the key decides. A value is a TOML integer or float, or a
string in the same form: over 0, at most VALUE_MAX, at most 20 decimal places.
Anything else is malformed. A malformed R1 or R2 is a fault, never skipped and
never replaced by the next layer; a malformed T1 warns and the next layer applies.

API: `resolve(cfg, project) -> (values, faults, warnings)`,
`decide(issue_dir, resolved, waived) -> (code, lines)`.
CLI (scripts/scope-rules.sh is the entry point; doctor runs `thresholds`):
  decide --config <f> --project <p> --issue-dir <d> [--waived R1=<relpath>]...
      0 complete, 3 size line absent or incomplete, 5 hold (a rule fired with no
      waiver), 6 a malformed R1 or R2
  thresholds --config <f> [--project <p>]
      one row per split_* key of one table (the project's, or [defaults]):
      tab-separated `ok <key>` or `fail <key> <message>`; 0 all ok, else 3
Both: 1 the config or the plan cannot be read, 2 usage, 4 internal error. Reads
only; stdlib only, Python 3.8.
"""
from __future__ import annotations

import argparse
import importlib.util
import json
import re
import sys
from decimal import Decimal
from pathlib import Path


def _load(name: str, filename: str):
    path = Path(__file__).resolve().parent / filename
    spec = importlib.util.spec_from_file_location(name, path)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


try:
    toml = _load("_scope_rules_toml", "_toml.py")
    plan_estimate = _load("_scope_rules_plan_estimate", "plan-estimate.py")
    _LOAD_ERROR: BaseException | None = None
except BaseException as exc:  # reported as exit 4 by main(); a library import raises
    if __name__ != "__main__":
        raise
    toml = plan_estimate = None
    _LOAD_ERROR = exc

R1, R2, T1 = "split_r1_prod_lines", "split_r2_code_lines", "split_t1_hours"
SHIPPED = {R1: Decimal(1000), R2: Decimal(1500), T1: Decimal(7)}
RULES = ("R1", "R2")
VALUE_RE = re.compile(r"[0-9]{1,7}(?:\.[0-9]{1,20})?")
VALUE_MAX = 9999999
DECIMALS_MAX = 20  # with VALUE_MAX, keeps a hold's reason inside hold.sh's 200 bytes
SHOWN_MAX = 40


class Unreadable(Exception):
    """The config or the plan cannot be read: exit 1, never a default."""


def _number(value):
    """The threshold as a Decimal, or None when it is malformed."""
    if isinstance(value, bool):
        return None
    if isinstance(value, str):
        if VALUE_RE.fullmatch(value) is None:
            return None
        number = Decimal(value)
    elif isinstance(value, (int, float)):
        number = Decimal(repr(value))
        if not number.is_finite() or number.as_tuple().exponent < -DECIMALS_MAX:
            return None
    else:
        return None
    return number if 0 < number <= VALUE_MAX else None


def _shown(value) -> str:
    return json.dumps(value, default=str)[:SHOWN_MAX]


def _text(number) -> str:
    return plan_estimate.mid_text(number, number)


def _table(cfg: dict, project):
    """(name, table) of one layer; the table is {} when the config has none."""
    if project is None:
        name, table = "defaults", cfg.get("defaults", {})
    else:
        name, projects = f"project.{project}", cfg.get("project", {})
        table = projects.get(project, {}) if isinstance(projects, dict) else projects
    if not isinstance(table, dict):
        raise Unreadable(f"the config: [{name}] is not a table")
    return name, table


def resolve(cfg: dict, project: str):
    """(values, faults, warnings): `values[key]` is (Decimal, layer), `faults` the
    malformed R1 and R2 values as (key, layer, value), `warnings` T1's lines."""
    layers = [(f"[{name}]", table)
              for name, table in (_table(cfg, project), _table(cfg, None))]
    values, faults, bad_t1 = {}, [], []
    for key in SHIPPED:
        values[key] = (SHIPPED[key], "shipped")
        for layer, table in layers:
            if key not in table:
                continue
            number = _number(table[key])
            if number is not None:
                values[key] = (number, layer)
                break
            if key != T1:
                faults.append((key, layer, table[key]))
                break
            bad_t1.append((layer, table[key]))
    used, source = values[T1]
    warnings = [f"warning: {T1} in {layer} is malformed: {_shown(value)}; "
                f"using {_text(used)} ({source})" for layer, value in bad_t1]
    return values, faults, warnings


def decide(issue_dir, resolved, waived: dict):
    """(exit code, record lines) for one plan. `waived` maps a rule to the record
    that waives it. The size line is checked before the thresholds."""
    issue_dir = Path(issue_dir)
    values, faults, warnings = resolved
    try:
        plan = plan_estimate.read_file(issue_dir / "imPlan.md")
    except OSError as e:
        raise Unreadable(f"the plan {issue_dir / 'imPlan.md'}: {e.strerror or e}") from e
    code, size = plan_estimate.size_check(plan)
    if code != 0:
        return 3, [size]
    if faults:
        return 6, [f"threshold: {key} in {layer} is malformed: {_shown(value)}"
                   for key, layer, value in faults] + [
                  "reason: scope: malformed threshold " + ", ".join(f[0] for f in faults)]

    prod, tests, hours = (
        plan_estimate.mid(v["low"], v["high"])
        for v in (plan_estimate.classify_lines(plan["meta"]["prod"]),
                  plan_estimate.classify_lines(plan["meta"]["tests"]), plan["est"]))
    r1, r2, t1 = (values[k][0] for k in (R1, R2, T1))
    code_lines = prod + tests
    p, s, h = _text(prod), _text(code_lines), _text(hours)
    fired = {}
    if prod > r1:
        fired["R1"] = f"production {p} > {_text(r1)}"
    if code_lines >= r2:
        fired["R2"] = f"production+tests {s} >= {_text(r2)}"
    flagged = hours > t1

    lines = ["thresholds: " + " ".join(
        f"{rule}={_text(values[k][0])} ({values[k][1]})"
        for rule, k in (("R1", R1), ("R2", R2), ("T1", T1)))]
    lines += warnings
    lines.append(f"R1: fired, {fired['R1']}" if "R1" in fired
                 else f"R1: clear, production {p} <= {_text(r1)}")
    lines.append(f"R2: fired, {fired['R2']}" if "R2" in fired
                 else f"R2: clear, production+tests {s} < {_text(r2)}")
    lines.append(f"T1: flagged, hours {h} > {_text(t1)}: split candidate" if flagged
                 else f"T1: clear, hours {h} <= {_text(t1)}")
    covered = [rule for rule in RULES if rule in fired and rule in waived]
    lines += [f"waived: {rule} ({waived[rule]})" for rule in covered]
    flags = ",".join([f"{rule}:waived" for rule in covered] + (["T1"] if flagged else []))
    flags = flags or "none"
    lines.append(f"flags: {flags}")
    holding = [f"{rule} fired, {fired[rule]}" for rule in RULES
               if rule in fired and rule not in waived]
    # A stored format: scope_waivers (scope-rules.sh) reads `scope: `, `; ` and
    # `<rule> fired, ` back out of old records, so a rewording ends their waivers.
    if holding:
        if "none" in waived:
            lines.append(f"warning: {waived['none']} answers keep-whole, but its Reason: "
                         "names no fired rule, so it waives nothing")
        return 5, lines + ["reason: scope: " + "; ".join(holding)]
    # size_check's figures, so the log line and the gate never disagree.
    return 0, lines + [f"log: size={size[len('size: '):]}, flags={flags}"]


def threshold_rows(cfg: dict, project):
    """(exit code, rows) over one table's split_* keys, for doctor."""
    name, table = _table(cfg, project)
    rows, code = [], 0
    for key, value in table.items():
        if not key.startswith("split_"):
            continue
        shown = key if re.fullmatch(r"[A-Za-z0-9_-]+", key) else json.dumps(key)
        if key not in SHIPPED:
            rows.append(f"fail\t{name}.{shown}\tunknown key; the split thresholds are "
                        f"{R1}, {R2} and {T1}")
        elif _number(value) is None:
            rows.append(f"fail\t{name}.{shown}\tmust be a number above 0 and at most {VALUE_MAX}, "
                        f"with at most {DECIMALS_MAX} decimal places, got {_shown(value)}")
        else:
            rows.append(f"ok\t{name}.{shown}")
            continue
        code = 3
    return code, rows


def _config(path) -> dict:
    try:
        return toml._load(Path(path), retry=True)
    except (OSError, ValueError) as e:  # TOMLDecodeError and a bad encoding are ValueErrors
        raise Unreadable(f"the config {path}: {' '.join(str(e).split())}") from e


def _waiver(text: str):
    rule, sep, path = text.partition("=")
    if rule not in (*RULES, "none") or not sep or not path:
        raise argparse.ArgumentTypeError(f"'{text}' is not <R1|R2|none>=<record>")
    return rule, path


def _parse_args(argv):
    ap = argparse.ArgumentParser(prog="scope-rules",
                                 description="Evaluate scope's split rules.")
    sub = ap.add_subparsers(dest="mode", metavar="decide|thresholds")
    sub.required = True
    d = sub.add_parser("decide", help="decide R1, R2 and T1 for one plan")
    d.add_argument("--config", required=True)
    d.add_argument("--project", required=True)
    d.add_argument("--issue-dir", required=True)
    d.add_argument("--waived", action="append", type=_waiver, default=[])
    t = sub.add_parser("thresholds", help="check one table's split_* keys")
    t.add_argument("--config", required=True)
    t.add_argument("--project")
    return ap.parse_args(argv)


def main(argv=None) -> int:
    try:
        if _LOAD_ERROR is not None:
            raise _LOAD_ERROR
        args = _parse_args(argv)
        cfg = _config(args.config)
        if args.mode == "thresholds":
            code, lines = threshold_rows(cfg, args.project)
        else:
            code, lines = decide(args.issue_dir, resolve(cfg, args.project),
                                 dict(args.waived))
        sys.stdout.reconfigure(encoding="utf-8", newline="\n")
        sys.stdout.write("".join(line + "\n" for line in lines))
        sys.stdout.flush()
        return code
    except Unreadable as e:
        sys.stderr.write(f"scope-rules: cannot read {e}\n")
        return 1
    except SystemExit as e:
        if _LOAD_ERROR is None:
            raise
        sys.stderr.write(f"scope-rules: internal error: SystemExit: {e}\n")
        return 4
    except BaseException as e:  # never let a crash read as an answer
        sys.stderr.write(f"scope-rules: internal error: {type(e).__name__}: {e}\n")
        return 4


if __name__ == "__main__":
    sys.exit(main())
