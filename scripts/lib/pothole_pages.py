"""Paging and checking for scripts/pothole-pages.sh (#1358), its only caller.

    pothole_pages.py write <issue id> <state dir> <parent dir> <register> <issue.md> [<plan>]
    pothole_pages.py check <run> <state dir>        (the result line is on stdin)

A run's codes and the register text it was cut from are kept in <state dir>/<run>.json,
apart from the pages, so the matcher never sees the codes together and the answer is the
text it read even when the register has changed since. Standard library only; Python 3.10.
"""
import hashlib
import json
import os
import re
import secrets
import sys
import time

PAGE_CHARS = 28000              # a page the Read tool returns whole (#1358, spike U5)
KEEP_SECONDS = 24 * 3600
RUN_FILE = re.compile(r"(issue|plan|page-\d+|match-\d+)\.md")
FENCE = re.compile(r" {0,3}(`{3,}(?=[^`]*$)|~{3,})(.*)")
ANSWERS = re.compile(r"## +(Potholes considered|Scope evaluation|Improvements)\b")
ENTRY_ID = re.compile(r"[0-9]{2,}\.[0-9]{2,}-[0-9a-f]{4}")
RESULT = re.compile(r"matched ([0-9]{1,6})((?: \S+)*?) pages ([0-9]{1,6})((?: [0-9a-f]{8})*)")
RETRY = ("Start the matcher again once, from write. "
         "After a second refusal the pothole check stops.")


class Failure(Exception):
    """Exit 1: nothing was refused, but the work cannot be done."""


def read_text(path):
    with open(path, encoding="utf-8", newline="") as f:
        text = f.read().replace("\r\n", "\n")
    return text if text.endswith("\n") or not text else text + "\n"


def write_text(path, text):
    with open(path, "w", encoding="utf-8", newline="\n") as f:
        f.write(text)


def register_hash(text):
    """The register's identity on any host: the `# source:` lines name local paths."""
    kept = [ln for ln in text.split("\n") if not ln.startswith("# source:")]
    return hashlib.sha256("\n".join(kept).encode()).hexdigest()[:12]


def blocks(text):
    """(line number, is an entry, text) for each entry with the indented lines right
    after it, and for each other line."""
    out = []
    for number, line in enumerate(text.split("\n")[:-1], 1):
        if out and out[-1][1] and line[:1] in (" ", "\t") and line.strip():
            out[-1][2] += line + "\n"
        else:
            out.append([number, line.startswith("- "), line + "\n"])
    return out


def cut(register, codes):
    """The pages without their trailers, and the entries as [id, text]. `codes` is the
    number of digits the page count may take: it is part of every trailer's length."""
    pages, entries, page, place = [], [], "", 0

    def room():
        return PAGE_CHARS - len(f"PAGE {len(pages) + 1}/{'9' * codes} 01234567\n")

    def tagged(text):
        digest = hashlib.sha1(text.split("\n")[0].encode()).hexdigest()[:4]
        entry_id = f"{len(pages) + 1:02d}.{place + 1:02d}-{digest}"
        return entry_id, f"- [{entry_id}] {text[2:]}"

    for number, is_entry, text in blocks(register):
        entry_id, shown = tagged(text) if is_entry else (None, text)
        if page and len(page) + len(shown) > room():
            pages.append(page)
            page, place = "", 0
            entry_id, shown = tagged(text) if is_entry else (None, text)
        if len(shown) > room():
            raise Failure(f"line {number} of the register is too long for a page "
                          f"({len(shown)} characters, {room()} fit)")
        page += shown
        if is_entry:
            place += 1
            entries.append([entry_id, text])
    pages.append(page)
    return pages, entries


def without_answers(plan):
    """The plan without the sections where an earlier step wrote down its own matches."""
    out, fence, dropping = [], None, False
    for line in plan.split("\n"):
        mark = FENCE.fullmatch(line)
        if fence:
            if mark and mark[1].startswith(fence) and not mark[2].strip():
                fence = None
        elif mark:
            fence = mark[1]
        elif re.match(r"##? ", line):
            dropping = bool(ANSWERS.match(line))
        if not dropping:
            out.append(line)
    text = "\n".join(out)
    return text if text.endswith("\n") else text + "\n"


def remove_run_files(directory, keep=lambda name: False):
    """Only names this script writes: --dir may be a directory with other files."""
    try:
        names = os.listdir(directory)
    except OSError:
        return
    for name in names:
        if RUN_FILE.fullmatch(name) and not keep(name):
            os.unlink(f"{directory}/{name}")


def remove_run(directory):
    remove_run_files(directory)
    try:
        os.rmdir(directory)
    except OSError:
        pass                    # already gone, or someone else's file is in it


def sweep(state_dir):
    """Remove the runs older than KEEP_SECONDS, found through their state files only, and
    the state files of that age that a killed save_state never finished."""
    for name in os.listdir(state_dir):
        path = f"{state_dir}/{name}"
        try:
            if (not name.endswith((".json", ".json.tmp"))
                    or time.time() - os.stat(path).st_mtime < KEEP_SECONDS):
                continue
            if name.endswith(".json"):
                with open(path, encoding="utf-8") as f:
                    directory = json.load(f)["dir"]
                remove_run(directory)
            os.unlink(path)
        except (OSError, ValueError, KeyError, TypeError):
            pass                # another session's sweep, or not a run's state


def save_state(path, state):
    try:
        write_text(path + ".tmp", json.dumps(state))
        os.replace(path + ".tmp", path)
    except OSError:
        if os.path.exists(path + ".tmp"):
            os.unlink(path + ".tmp")
        raise


def new_codes(count, texts):
    codes = []
    while len(codes) < count:
        code = secrets.token_hex(4)
        if code not in codes and not any(code in text for text in texts):
            codes.append(code)
    return codes


def write(issue_id, state_dir, parent, register_path, issue_path, plan_path=None):
    register, issue = read_text(register_path), read_text(issue_path)
    files = {"issue.md": issue}
    if plan_path:
        files["plan.md"] = without_answers(read_text(plan_path))
    digits = 1
    while True:
        pages, entries = cut(register, digits)
        if len(str(len(pages))) <= digits:
            break
        digits += 1
    if not entries:
        raise Failure("the register has no entries")
    codes = new_codes(len(pages), [register, *files.values()])
    count = len(pages)
    names = [f"page-{i:02d}.md" for i in range(1, count + 1)]
    for i, name in enumerate(names):
        files[name] = f"{pages[i]}PAGE {i + 1}/{count} {codes[i]}\n"

    sweep(state_dir)
    run = f"{time.strftime('%Y%m%d-%H%M%S', time.gmtime())}-{secrets.token_hex(4)}"
    directory = f"{parent}/{run}"
    digest = register_hash(register)
    # The state comes first: a run without one would never be found and removed.
    state_path = f"{state_dir}/{run}.json"
    save_state(state_path, {
        "dir": directory, "register": digest, "codes": codes, "entries": entries})
    try:
        os.mkdir(directory)
        for name, text in files.items():
            write_text(f"{directory}/{name}", text)
    except OSError:
        remove_run(directory)
        os.unlink(state_path)
        raise
    inputs = "issue.md and plan.md" if plan_path else "issue.md"
    span = names[0] if count == 1 else f"{names[0]} to {names[-1]}"
    print(f"run={run}")
    print(f"pages={count} entries={len(entries)} register={digest}")
    print(f"prompt=Match the pothole register to {issue_id}. Run directory: {directory} . "
          f"Read {inputs}, then {span}, {count} page{'s' if count > 1 else ''} in all.")


def named(entry_id, known):
    """The entries an id stands for: itself, or, when its place and its hash name two
    entries of one page, both. The matcher at times writes an entry's place with a
    neighbour's hash, and returning both never loses the one it meant."""
    if entry_id in known:
        return {entry_id}
    place, digest = entry_id.split("-")
    page = place.split(".")[0] + "."
    at_place = {k for k in known if k.startswith(place + "-")}
    with_hash = {k for k in known if k.startswith(page) and k.endswith("-" + digest)}
    return at_place | with_hash if at_place and with_hash else set()


def faults(line, state):
    """The (fault id, detail) pairs of a result line, and the entries it returns."""
    if not line:
        return [("empty-reply", "the matcher gave no result line")], set()
    if line.split(" ")[0] == "FAILED":
        reason = re.sub(r"[^0-9A-Za-z.,:/ -]", "", line[len("FAILED"):]).strip()
        return [("failed", reason[:200].strip() or "no reason given")], set()
    parsed = RESULT.fullmatch(line)
    ids = parsed[2].split() if parsed else []
    if not parsed or not all(ENTRY_ID.fullmatch(i) for i in ids):
        return [("bad-line", "not of the form: matched <M> <ids> pages <K> <codes>")], set()
    codes, real = parsed[4].split(), state["codes"]
    found = []
    if int(parsed[1]) != len(ids):
        found.append(("count", f"it says {int(parsed[1])} entries and names {len(ids)}"))
    if int(parsed[3]) != len(real) or len(codes) > len(real):
        found.append(("count", f"it says {int(parsed[3])} pages with {len(codes)} codes; "
                               f"the register has {len(real)} pages"))
    if len(codes) < len(real):
        found += [("missing-code", f"page {n} was not returned")
                  for n, code in enumerate(real, 1) if code not in codes]
        found += [("wrong-code", f"{code} is on no page") for code in codes if code not in real]
    elif len(codes) == len(real):
        found += [("wrong-code", f"page {n} does not end in {code}")
                  for n, (code, want) in enumerate(zip(codes, real), 1) if code != want]
    known = {entry_id for entry_id, _ in state["entries"]}
    returned = set()
    for entry_id in dict.fromkeys(ids):
        meant = named(entry_id, known)
        returned |= meant
        if not meant:
            found.append(("unknown-entry", f"{entry_id} is on no page"))
        elif ids.count(entry_id) > 1:
            found.append(("repeated-entry", f"{entry_id} is named {ids.count(entry_id)} times"))
    return found, returned


def check(run, state_dir):
    state_path = f"{state_dir}/{run}.json"
    try:
        with open(state_path, encoding="utf-8") as f:
            state = json.load(f)
    except FileNotFoundError:
        raise Failure(f"no run {run}") from None
    if "codes" not in state:
        raise Failure(f"run {run} was already checked")
    found, returned = faults(sys.stdin.read().strip(), state)
    if found:
        for fault, detail in found:
            print(f"pothole-pages: refused ({fault}): {detail}", file=sys.stderr)
        print(RETRY, file=sys.stderr)
        return 3
    files = []
    for entry_id, text in state["entries"]:
        if entry_id not in returned:
            continue
        if not files or len(files[-1]) + len(text) > PAGE_CHARS:
            files.append("")
        files[-1] += text
    directory = state["dir"]
    paths = [f"{directory}/match-{n:02d}.md" for n in range(1, len(files) + 1)]
    for path, text in zip(paths, files):
        write_text(path, text)
    # The stub lets a later write find and remove the match files.
    save_state(state_path, {"dir": directory})
    remove_run_files(directory, keep=lambda name: name.startswith("match-"))
    total = len(state["entries"])
    print(f"matched={len(returned)} of {total}")
    for path in paths:
        print(f"read={path}")
    print(f"line=Pothole register: matched, {len(returned)} of {total} entries, "
          f"every page returned, sha256 {state['register']}")
    return 0


def main(argv):
    for stream in (sys.stdout, sys.stderr):
        stream.reconfigure(encoding="utf-8", newline="\n")
    try:
        return {"write": write, "check": check}[argv[0]](*argv[1:]) or 0
    except (Failure, OSError, ValueError) as error:
        print(f"pothole-pages: {error}", file=sys.stderr)
        return 1


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
