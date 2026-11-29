"""Tests for #716's provenance fold (scripts/lib/provenance.py): from tracker
history alone, did a trusted approver approve the current statement of work?

ROWS is the table: one row per history, and each asserts the whole record
line. The cast: approvers 2002 and 2003, reporter 3003, worker 1001, outsider
4004. Every history starts with created(3003) at C unless the row gives
another creator (None: no `created` record); the first approval is at A.

This file stays ASCII: every non-ASCII character is built with chr(0xXXXX).
"""
import ast
import importlib.util
import json
import re
import shutil
import subprocess
import sys
from pathlib import Path

import pytest

REPO = Path(__file__).resolve().parent.parent
PROV = REPO / "scripts" / "lib" / "provenance.py"
SOW = REPO / "scripts" / "lib" / "sow.py"

# The record grammar, verbatim. scripts/lib/provenance.sh keeps a copy of
# the same bytes and checks it against the `grammar` verb.
RECORD_RE = (
    r"^(PASS|QUARANTINE) (pass|fail|unknown)"
    r" approval=(pass|fail|unknown)"
    r" unedited=(pass|fail:(title|body|comment-edit|comment-new|comment-deleted)|unknown|na)"
    r" independence=(pass|fail|unknown|off|na)"
    r" reporter=(pass|fail|unknown|off)"
    r" steering=(pass|fail|unknown|na)"
    r" via=(label|status|release|-)"
    r" at=([0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z|-)"
    r" by=([A-Za-z0-9:._-]+|\?|-)"
    r" cause=(read|coverage|actor|history|created|-)"
    r" mode=(required|optional)( fallback=reporter)?$"
)


def _load(path=PROV):
    spec = importlib.util.spec_from_file_location("provenance", str(path))
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


@pytest.fixture(scope="module")
def prov():
    return _load()


def _cli(*args, script=PROV):
    return subprocess.run([sys.executable, "-I", "-X", "utf8", str(script)] + [str(a) for a in args],
                          capture_output=True, check=False)


# ---- the cast, the clock and the records -----------------------------------------

APPROVERS = ("2002", "2003")
REPORTERS = ("3003",)
LONG = "a" * 100                                         # a 100-character account id
JIRA_USER = "712020:0f1e2d3c-4b5a-6978-8695-a4b3c2d1e0f9"   # a JIRA-shaped account id

LABEL = {"kind": "label", "id": "LA_ready"}
STATUS = {"kind": "status", "id": "10001"}
READY, BACKLOG, DOING = "10001 Ready", "10000 Backlog", "10002 In Progress"


def t(minute, second=0):
    return "2026-11-02T10:%02d:%02dZ" % (minute, second)


C, A = t(0), t(10)    # the issue is created; the first approval


def rec(kind, when, actor, detail="", seq="?", atype="user"):
    """A parsed event record: detail split on its first space into id and rest."""
    parts = detail.split(" ") if detail else []
    return {"time": when, "seq": seq, "actor": actor, "atype": atype, "kind": kind, "detail": detail,
            "id": parts[0] if parts else None,
            "rest": " ".join(parts[1:]) if len(parts) > 1 else None}


def created(actor="3003", when=C):
    return rec("created", when, actor)


def labeled(actor, when=A, label="LA_ready ready", seq="?"):
    return rec("labeled", when, actor, label, seq)


def unlabeled(actor, when, label="LA_ready ready", seq="?"):
    return rec("unlabeled", when, actor, label, seq)


def moved(actor, when, to, seq="?"):
    return rec("transitioned", when, actor, to, seq)


def body(actor, when):
    return rec("edited-body", when, actor)


def title(actor, when):
    return rec("edited-title", when, actor)


def tier(when, actor="4004"):
    return labeled(actor, when, "LA_tier tier:check-haiku")


def deleted(when, author):
    return rec("deleted-comment", when, "6006", "? " + author)


def meta(cid, created=t(5), last_edited="", granted=True, kind="plain"):
    return {"id": cid, "granted": granted, "created": created, "last_edited": last_edited,
            "kind": kind, "trusted": granted and kind == "plain" and not last_edited}


def cdoc(*rows):
    """A comments.json document (sow.py classify's shape); 2002 is the granted author."""
    return {"total": len(rows), "granted": ["2002"], "trusted": [], "meta": list(rows)}


# The form comments.json takes when the comment records could not be read
# (sow.sh): the fold refuses it, so a row that holds it shows it was not read.
UNREAD = {"total": None, "granted": [], "trusted": [], "meta": []}


def release(actor, when=t(30)):
    return {"time": when, "actor": actor}


# ---- the kinds tables ------------------------------------------------------------

# The GitHub `events --kinds` table (scripts/issue/github.sh).
GH = {"created": "full", "edited-title": "full", "edited-body": "full",
      "edited-comment": "full", "deleted-comment": "detail-unknown", "labeled": "full",
      "unlabeled": "full", "transitioned": "full", "assigned": "full",
      "unassigned": "full", "commented": "full"}
# JIRA-shaped: statuses, no deletion kind, comments by last edit only.
JIRA = {"created": "full", "edited-title": "full", "edited-body": "full",
        "edited-comment": "last-edit-only", "labeled": "full", "unlabeled": "full",
        "transitioned": "full", "assigned": "full", "commented": "full"}
# JIRA_KINDS of tests/human-pass.bats, verbatim: no editor on a title or body
# edit, and no `labeled` kind.
JIRA_LAST_EDIT_ONLY = {"created": "full", "edited-title": "last-edit-only",
                       "edited-body": "last-edit-only", "edited-comment": "last-edit-only",
                       "transitioned": "full", "assigned": "full", "commented": "full"}


def cov(kinds, kind, coverage):
    return dict(kinds, **{kind: coverage})


def without(kinds, *names):
    return {k: v for k, v in kinds.items() if k not in names}


BODY_NOT_FULL = cov(GH, "edited-body", "actor-unknown")

# ---- the rows --------------------------------------------------------------------


def params(**over):
    p = {"approval": LABEL, "revoking": [], "approver_not_author": True,
         "require_trusted_reporter": False, "mode": "required", "read": "ok", "release": None}
    p.update(over)
    return p


def want(head="PASS pass", fallback=False, **over):
    """The whole record line: the clean pass at A by 2002, with these fields changed."""
    f = dict(approval="pass", unedited="pass", independence="pass", reporter="off", steering="pass",
             via="label", at=A, by="2002", cause="-", mode="required")
    assert set(over) <= set(f), over
    f.update(over)
    return ("%s approval=%s unedited=%s independence=%s reporter=%s steering=%s"
            " via=%s at=%s by=%s cause=%s mode=%s%s") % (
                head, f["approval"], f["unedited"], f["independence"], f["reporter"], f["steering"],
                f["via"], f["at"], f["by"], f["cause"], f["mode"],
                " fallback=reporter" if fallback else "")


# No effective approval: nothing to anchor the three rules that start at it.
NONE = dict(unedited="na", independence="na", steering="na", via="-", at="-", by="-")
NO_APPROVAL = want("QUARANTINE fail", approval="fail", **NONE)
# A status approval on a JIRA-shaped tracker, Backlog revoking.
JIRA_STATUS = dict(approval=STATUS, revoking=["10000"], kinds=JIRA)
BY_RELEASE = dict(via="release", at=t(30), by="2003")
# The kinds table could not be read: an approval is seen at A, no fail is.
KINDS_FAILED = dict(approval="unknown", unedited="unknown", independence="unknown",
                    steering="unknown", cause="read")


def row(name, history, line, creator="3003", kinds=GH, comments=None,
        approvers=APPROVERS, reporters=REPORTERS, **over):
    recs = ([created(creator)] if creator is not None else []) + list(history)
    return pytest.param(params(**over), recs, kinds, cdoc() if comments is None else comments,
                        approvers, reporters, line, id=name)


ROWS = [
    # -- the approval and what revokes it
    row("approved", [labeled("2002")], want()),
    row("approve, unlabel", [labeled("2002"), unlabeled("4004", t(20))], NO_APPROVAL),
    row("re-approve", [labeled("2002"), unlabeled("4004", t(20)), labeled("2002", t(30))],
        want(at=t(30))),
    row("second approver after an edit",
        [labeled("2002"), body("4004", t(20)), labeled("2003", t(30))], want(at=t(30), by="2003")),
    row("unlabel in the approval's second, lower seq",
        [unlabeled("4004", A, seq="3"), labeled("2002", A, seq="7")], NO_APPROVAL),
    row("another label's unlabel revokes nothing",
        [labeled("2002"), unlabeled("4004", t(20), "LA_other other")], want()),
    row("a label named like the approval id is no approval",
        [labeled("2002", A, "LA_other LA_ready")], NO_APPROVAL),
    row("unlisted approver", [labeled("4004")], NO_APPROVAL),
    row("unknown approver", [labeled("?")],
        want("QUARANTINE unknown", approval="unknown", cause="actor", **NONE)),
    row("unknown approver, unlabelled since", [labeled("?"), unlabeled("4004", t(20))], NO_APPROVAL),
    row("unknown approver, then a listed one", [labeled("?"), labeled("2002", t(20))],
        want(at=t(20))),
    row("two approvals in one second", [labeled("2002", A, seq="5"), labeled("2003", A, seq="9")],
        want(by="2003")),
    row("two approvals in one second, written the other way round",
        [labeled("2003", A, seq="9"), labeled("2002", A, seq="5")], want(by="2003")),
    row("seq compares as a number", [labeled("2003", A, seq="10"), labeled("2002", A, seq="9")],
        want(by="2003")),
    row("an unknown seq sorts lowest", [labeled("2003", A, seq="5"), labeled("2002", A, seq="?")],
        want(by="2003")),
    row("100-character approver id", [labeled(LONG)], want(by=LONG), approvers=(LONG,)),

    # -- a status approval (JIRA-shaped)
    row("claim moves the status", [moved("2002", A, READY), moved("1001", t(20), DOING)],
        want(via="status"), **JIRA_STATUS),
    row("Backlog and back",
        [moved("2002", A, READY), moved("4004", t(20), BACKLOG), moved("4004", t(30), READY)],
        NO_APPROVAL, **JIRA_STATUS),
    row("Backlog and back by an approver",
        [moved("2002", A, READY), moved("4004", t(20), BACKLOG), moved("2003", t(30), READY)],
        want(via="status", at=t(30), by="2003"), **JIRA_STATUS),
    row("a revoking move in the approval's second, lower seq",
        [moved("4004", A, BACKLOG, seq="3"), moved("2002", A, READY, seq="7")],
        NO_APPROVAL, **JIRA_STATUS),
    row("a status approval never revokes itself", [moved("2002", A, READY)], want(via="status"),
        **dict(JIRA_STATUS, revoking=["10000", "10001"])),
    row("a label approval, moved to a revoking status",
        [labeled("2002"), moved("4004", t(20), BACKLOG)], NO_APPROVAL, revoking=["10000"]),
    row("JIRA-shaped account id", [moved(JIRA_USER, A, READY)],
        want(via="status", by=JIRA_USER), approvers=(JIRA_USER,), **JIRA_STATUS),
    row("never-edited approver comment, JIRA-shaped kinds", [moved("2002", A, READY)],
        want(via="status"), comments=cdoc(meta("501")), **JIRA_STATUS),

    # -- a release counts as an approval at its own time
    row("release", [labeled("2002"), body("4004", t(20))], want(**BY_RELEASE),
        release=release("2003")),
    row("a release in an approval's second is the later one", [labeled("2002", t(30), seq="9")],
        want(**BY_RELEASE), release=release("2003")),
    row("an approval after the release is the later one",
        [body("4004", t(35)), labeled("2002", t(40))], want(at=t(40)), release=release("2003")),
    row("a release revoked later", [labeled("2002"), unlabeled("4004", t(40))], NO_APPROVAL,
        release=release("2003")),
    row("release, a revoking move in its second",
        [moved("2002", A, READY), moved("4004", t(30), BACKLOG)], NO_APPROVAL,
        release=release("2003"), **JIRA_STATUS),
    row("release, a revoking move just before it",
        [moved("2002", A, READY), moved("4004", t(29, 59), BACKLOG)], NO_APPROVAL,
        release=release("2003"), **JIRA_STATUS),
    row("release, no revoking move", [moved("2002", A, READY)], want(**BY_RELEASE),
        release=release("2003"), **JIRA_STATUS),
    row("release, moved to Backlog and out again before it",
        [moved("2002", A, READY), moved("4004", t(20), BACKLOG), moved("4004", t(25), DOING)],
        want(**BY_RELEASE), release=release("2003"), **JIRA_STATUS),
    row("release, the moves before it written out of order",
        [moved("2002", A, READY), moved("4004", t(20), DOING, seq="12"),
         moved("4004", t(20), BACKLOG, seq="9")],
        want(**BY_RELEASE), release=release("2003"), **JIRA_STATUS),
    row("release, moved out of Backlog only in its own second",
        [moved("2002", A, READY), moved("4004", t(20), BACKLOG), moved("4004", t(30), DOING)],
        NO_APPROVAL, release=release("2003"), **JIRA_STATUS),
    row("a release by an unknown actor approves nothing", [labeled("4004")],
        want("QUARANTINE unknown", approval="unknown", cause="actor", **NONE),
        release=release("?")),
    row("a release actor outside the charset is by=?", [labeled("2002")],
        want(via="release", at=t(30), by="?"), release=release("j.doe@example.com")),

    # -- what a release clears, and what it does not
    row("edited after approval", [labeled("2002"), body("4004", t(20))],
        want("QUARANTINE fail", unedited="fail:body")),
    row("a release clears fail unedited", [labeled("2002"), body("4004", t(20))],
        want(**BY_RELEASE), release=release("2003")),
    row("a release clears fail steering", [labeled("2002"), tier(t(20))], want(**BY_RELEASE),
        release=release("2003")),
    row("a release does not clear fail reporter", [labeled("2002")],
        want("QUARANTINE fail", reporter="fail", **BY_RELEASE), creator="4004",
        require_trusted_reporter=True, release=release("2003")),

    # -- independence: the approver is neither the creator nor an earlier editor
    row("creator approves", [labeled("2002")], want("QUARANTINE fail", independence="fail"),
        creator="2002"),
    row("creator approves, approver_not_author off", [labeled("2002")], want(independence="off"),
        creator="2002", approver_not_author=False),
    row("earlier body editor approves", [body("2002", t(5)), labeled("2002")],
        want("QUARANTINE fail", independence="fail")),
    row("earlier title editor releases", [labeled("2002"), title("2003", t(20))],
        want("QUARANTINE fail", independence="fail", **BY_RELEASE), release=release("2003")),
    row("unknown earlier editor", [body("?", t(5)), labeled("2002")],
        want("QUARANTINE unknown", independence="unknown", cause="actor")),
    row("unknown creator", [labeled("2002")],
        want("QUARANTINE unknown", independence="unknown", cause="actor"), creator="?"),

    # -- unedited since the approval (sow.py's fold)
    row("same-second edit", [labeled("2002"), body("4004", A)],
        want("QUARANTINE fail", unedited="fail:body")),
    row("the approver's own edit in the approval's second", [labeled("2002"), body("2002", A)],
        want("QUARANTINE fail", unedited="fail:body")),
    row("renamed after approval", [labeled("2002"), title("4004", t(20))],
        want("QUARANTINE fail", unedited="fail:title")),
    row("? editor after approval", [labeled("2002"), body("?", t(20))],
        want("QUARANTINE fail", unedited="fail:body")),
    row("comment edited", [labeled("2002")], want("QUARANTINE fail", unedited="fail:comment-edit"),
        comments=cdoc(meta("501", last_edited=t(20)))),
    row("comment deleted", [labeled("2002"), deleted(t(20), "2002")],
        want("QUARANTINE fail", unedited="fail:comment-deleted")),
    row("comment added", [labeled("2002")], want("QUARANTINE fail", unedited="fail:comment-new"),
        comments=cdoc(meta("501", created=t(20)))),
    row("an outsider's comment added", [labeled("2002")], want(),
        comments=cdoc(meta("501", created=t(20), granted=False))),

    # -- steering: no tier label at or after the approval
    row("tier label after approval", [labeled("2002"), tier(t(20))],
        want("QUARANTINE fail", steering="fail")),
    row("tier label in the approval's second", [labeled("2002"), tier(A)],
        want("QUARANTINE fail", steering="fail")),
    row("tier label before approval", [tier(t(5)), labeled("2002")], want()),
    # Only a tier label applied after the approval steers; its removal does not.
    row("tier label removed after approval",
        [tier(t(5)), labeled("2002"), unlabeled("4004", t(20), "LA_tier tier:check-haiku")], want()),
    row("a later label that is no tier label",
        [labeled("2002"), labeled("4004", t(20), "LA_x not tier:check-haiku"),
         labeled("4004", t(20), "tier:x priority:P1")], want()),

    # -- the reporter rule
    row("trusted reporter", [labeled("2002")], want(reporter="pass"),
        require_trusted_reporter=True),
    row("untrusted reporter", [labeled("2002")], want("QUARANTINE fail", reporter="fail"),
        creator="4004", require_trusted_reporter=True),
    row("unknown reporter", [labeled("2002")],
        want("QUARANTINE unknown", independence="off", reporter="unknown", cause="actor"),
        creator="?", require_trusted_reporter=True, approver_not_author=False),

    # -- coverage: absence is not evidence
    row("edited-body not full", [labeled("2002")],
        want("QUARANTINE unknown", independence="unknown", cause="coverage"), kinds=BODY_NOT_FULL),
    row("edited-body not listed", [labeled("2002")],
        want("QUARANTINE unknown", unedited="unknown", independence="unknown", cause="coverage"),
        kinds=without(GH, "edited-body")),
    row("edited-body not full, approver_not_author off", [labeled("2002")],
        want(independence="off"), kinds=BODY_NOT_FULL, approver_not_author=False),
    row("created not full", [labeled("2002")],
        want("QUARANTINE unknown", independence="unknown", reporter="unknown", cause="coverage"),
        kinds=cov(GH, "created", "actor-unknown"), require_trusted_reporter=True),
    row("unlabeled not full", [labeled("2002")],
        want("QUARANTINE unknown", approval="unknown", cause="coverage"),
        kinds=cov(GH, "unlabeled", "detail-unknown")),
    row("labeled not listed", [labeled("2002")],
        want("QUARANTINE unknown", approval="unknown", steering="unknown", cause="coverage"),
        kinds=without(GH, "labeled")),
    row("a label approval without revoking needs no transitioned", [labeled("2002")], want(),
        kinds=without(GH, "transitioned")),
    row("a label approval with revoking needs transitioned", [labeled("2002")],
        want("QUARANTINE unknown", approval="unknown", cause="coverage"),
        kinds=without(GH, "transitioned"), revoking=["10000"]),
    row("a status approval needs no unlabeled", [moved("2002", A, READY)], want(via="status"),
        **dict(JIRA_STATUS, kinds=without(JIRA, "unlabeled"))),
    row("a status approval, transitioned not full", [moved("2002", A, READY)],
        want("QUARANTINE unknown", approval="unknown", via="status", cause="coverage"),
        **dict(JIRA_STATUS, kinds=cov(JIRA, "transitioned", "detail-unknown"))),
    row("a status approval, labeled not listed", [moved("2002", A, READY)],
        want("QUARANTINE unknown", steering="unknown", via="status", cause="coverage"),
        **dict(JIRA_STATUS, kinds=without(JIRA, "labeled", "unlabeled"))),
    row("the last-edit-only JIRA kinds of tests/human-pass.bats", [moved("2002", A, READY)],
        want("QUARANTINE unknown", independence="unknown", steering="unknown", via="status",
             cause="coverage"),
        **dict(JIRA_STATUS, kinds=JIRA_LAST_EDIT_ONLY)),

    row("the first unknown rule gives the cause", [moved("2002", A, READY)],
        want("QUARANTINE unknown", independence="unknown", steering="unknown", via="status",
             cause="actor"),
        creator="?", **dict(JIRA_STATUS, kinds=without(JIRA, "labeled", "unlabeled"))),

    # -- optional: an unknown result falls back to the reporter rule
    row("optional, nothing unknown", [labeled("2002")], want(mode="optional"), mode="optional"),
    row("optional fallback, trusted reporter", [labeled("2002")],
        want("PASS unknown", fallback=True, independence="unknown", reporter="pass",
             cause="coverage", mode="optional"),
        kinds=BODY_NOT_FULL, mode="optional", require_trusted_reporter=True),
    row("optional fallback runs with require_trusted_reporter off", [labeled("2002")],
        want("PASS unknown", fallback=True, independence="unknown", reporter="pass",
             cause="coverage", mode="optional"),
        kinds=BODY_NOT_FULL, mode="optional"),
    row("optional fallback, untrusted reporter", [labeled("2002")],
        want("QUARANTINE unknown", fallback=True, independence="unknown", reporter="fail",
             cause="coverage", mode="optional"),
        kinds=BODY_NOT_FULL, mode="optional", reporters=("4004",)),
    row("optional, a required reporter fails outright", [labeled("2002")],
        want("QUARANTINE fail", independence="unknown", reporter="fail", mode="optional"),
        kinds=BODY_NOT_FULL, mode="optional", reporters=("4004",), require_trusted_reporter=True),
    row("optional fallback, unknown reporter", [labeled("2002")],
        want("QUARANTINE unknown", fallback=True, independence="unknown", reporter="unknown",
             cause="coverage", mode="optional"),
        kinds=BODY_NOT_FULL, mode="optional", creator="?"),
    row("optional fallback, the unknown reporter comes before an unknown steering",
        [moved("2002", A, READY)],
        want("QUARANTINE unknown", fallback=True, independence="off", reporter="unknown",
             steering="unknown", via="status", cause="actor", mode="optional"),
        creator="?", mode="optional", approver_not_author=False,
        **dict(JIRA_STATUS, kinds=without(JIRA, "labeled", "unlabeled"))),
    row("optional never rescues a fail", [labeled("2002"), unlabeled("4004", t(20))],
        want("QUARANTINE fail", approval="fail", mode="optional", **NONE), mode="optional"),

    # -- nothing to judge
    row("empty history", [], want("QUARANTINE unknown", approval="unknown", cause="history", **NONE),
        creator=None),
    row("a release over an empty history", [],
        want("QUARANTINE unknown", approval="unknown", independence="unknown", cause="history",
             **BY_RELEASE),
        creator=None, release=release("2003")),
    row("no created record", [labeled("2002")],
        want("QUARANTINE unknown", approval="unknown", independence="unknown", cause="created"),
        creator=None),
    row("fail outranks unknown", [labeled("2002"), body("4004", t(20))],
        want("QUARANTINE fail", unedited="fail:body", independence="unknown"), creator="?"),

    # -- a failed post-fetch read
    row("read none", [labeled("2002")],
        want("QUARANTINE unknown", approval="unknown", cause="read", **NONE), read="none"),
    row("read none, reporter required", [labeled("2002")],
        want("QUARANTINE unknown", approval="unknown", reporter="unknown", cause="read", **NONE),
        read="none", require_trusted_reporter=True),
    row("read none, optional", [labeled("2002")],
        want("QUARANTINE unknown", fallback=True, approval="unknown", reporter="unknown",
             cause="read", mode="optional", **NONE),
        read="none", mode="optional"),
    # kinds-failed: what the events show is still judged; what needs coverage is unknown.
    row("read kinds-failed", [labeled("2002")], want("QUARANTINE unknown", **KINDS_FAILED),
        read="kinds-failed"),
    row("read kinds-failed, nothing approved", [],
        want("QUARANTINE unknown", approval="unknown", cause="read", **NONE), read="kinds-failed"),
    row("read kinds-failed, unlabelled", [labeled("2002"), unlabeled("4004", t(20))],
        want("QUARANTINE unknown", approval="unknown", cause="read", **NONE), read="kinds-failed"),
    row("read kinds-failed, edited after approval", [labeled("2002"), body("4004", t(20))],
        want("QUARANTINE fail", **dict(KINDS_FAILED, unedited="fail:body", cause="-")),
        read="kinds-failed"),
    row("read kinds-failed, optional, edited after approval", [labeled("2002"), body("4004", t(20))],
        want("QUARANTINE fail", **dict(KINDS_FAILED, unedited="fail:body", cause="-", mode="optional")),
        read="kinds-failed", mode="optional"),
    row("read kinds-failed, renamed in the approval's second", [labeled("2002"), title("4004", A)],
        want("QUARANTINE fail", **dict(KINDS_FAILED, unedited="fail:title", cause="-")),
        read="kinds-failed"),
    row("read kinds-failed, edited before approval", [body("4004", t(5)), labeled("2002")],
        want("QUARANTINE unknown", **KINDS_FAILED), read="kinds-failed"),
    row("read kinds-failed leaves the comments unread", [labeled("2002"), deleted(t(20), "?")],
        want("QUARANTINE unknown", **KINDS_FAILED), read="kinds-failed", comments=UNREAD),
    row("read kinds-failed, creator approves", [labeled("2002")],
        want("QUARANTINE fail", **dict(KINDS_FAILED, independence="fail", cause="-")),
        read="kinds-failed", creator="2002"),
    row("read kinds-failed, earlier body editor approves", [body("2002", t(5)), labeled("2002")],
        want("QUARANTINE fail", **dict(KINDS_FAILED, independence="fail", cause="-")),
        read="kinds-failed"),
    row("read kinds-failed, tier label after approval", [labeled("2002"), tier(t(20))],
        want("QUARANTINE fail", **dict(KINDS_FAILED, steering="fail", cause="-")),
        read="kinds-failed"),
    row("read kinds-failed, tier label before approval", [tier(t(5)), labeled("2002")],
        want("QUARANTINE unknown", **KINDS_FAILED), read="kinds-failed"),
    row("read kinds-failed, an edit and a tier label still fail",
        [labeled("2002"), body("4004", t(20)), tier(t(20))],
        want("QUARANTINE fail", **dict(KINDS_FAILED, unedited="fail:body", independence="off",
                                       steering="fail", cause="-")),
        read="kinds-failed", approver_not_author=False),
    row("read kinds-failed, optional, trusted reporter", [labeled("2002")],
        want("PASS unknown", fallback=True, **dict(KINDS_FAILED, reporter="pass", mode="optional")),
        read="kinds-failed", mode="optional"),
    row("read kinds-failed, optional, trusted reporter, nothing approved", [],
        want("PASS unknown", fallback=True, approval="unknown", reporter="pass", cause="read",
             mode="optional", **NONE),
        read="kinds-failed", mode="optional"),
    row("read kinds-failed, optional, untrusted reporter", [labeled("2002")],
        want("QUARANTINE unknown", fallback=True,
             **dict(KINDS_FAILED, reporter="fail", mode="optional")),
        read="kinds-failed", mode="optional", reporters=("4004",)),
    row("read kinds-failed, optional, unknown reporter", [labeled("2002")],
        want("QUARANTINE unknown", fallback=True,
             **dict(KINDS_FAILED, reporter="unknown", mode="optional")),
        read="kinds-failed", mode="optional", creator="?"),
    row("read kinds-failed, optional, no created record", [labeled("2002")],
        want("QUARANTINE unknown", fallback=True,
             **dict(KINDS_FAILED, reporter="unknown", mode="optional")),
        read="kinds-failed", mode="optional", creator=None),
    row("read kinds-failed, optional, empty history", [],
        want("QUARANTINE unknown", fallback=True, approval="unknown", reporter="unknown",
             cause="read", mode="optional", **NONE),
        read="kinds-failed", mode="optional", creator=None),
    row("read kinds-failed, a required reporter is judged without coverage", [labeled("2002")],
        want("QUARANTINE unknown", **dict(KINDS_FAILED, reporter="pass")),
        read="kinds-failed", require_trusted_reporter=True),
    row("read kinds-failed, a required reporter fails", [labeled("2002")],
        want("QUARANTINE fail", **dict(KINDS_FAILED, reporter="fail", cause="-")),
        read="kinds-failed", require_trusted_reporter=True, creator="4004"),
    row("read partial", [labeled("2002")],
        want("QUARANTINE unknown", unedited="unknown", cause="read"), read="partial"),
    row("read partial leaves the comments unread", [labeled("2002"), deleted(t(20), "?")],
        want("QUARANTINE unknown", unedited="unknown", cause="read"), read="partial",
        comments=UNREAD),
    row("read partial, optional, trusted reporter", [labeled("2002")],
        want("PASS unknown", fallback=True, unedited="unknown", reporter="pass", cause="read",
             mode="optional"),
        read="partial", mode="optional"),
    row("read partial, edited after approval", [labeled("2002"), body("4004", t(20))],
        want("QUARANTINE fail", unedited="fail:body", mode="optional"),
        read="partial", mode="optional"),
    row("read partial, unlabelled", [labeled("2002"), unlabeled("4004", t(20))],
        want("QUARANTINE fail", approval="fail", mode="optional", **NONE),
        read="partial", mode="optional"),
    row("read partial, tier label after approval", [labeled("2002"), tier(t(20))],
        want("QUARANTINE fail", unedited="unknown", steering="fail"), read="partial"),
    row("read partial, creator approves", [labeled("2002")],
        want("QUARANTINE fail", unedited="unknown", independence="fail"), read="partial",
        creator="2002"),
    row("read partial, edited-body not listed", [labeled("2002")],
        want("QUARANTINE unknown", unedited="unknown", independence="unknown", cause="coverage"),
        read="partial", kinds=without(GH, "edited-body")),
]

ARGS = "p, recs, kinds, comments, approvers, reporters, line"


def test_want_builds_the_whole_line():
    assert want() == (
        "PASS pass approval=pass unedited=pass independence=pass reporter=off steering=pass"
        " via=label at=2026-11-02T10:10:00Z by=2002 cause=- mode=required")
    assert want("QUARANTINE unknown", fallback=True, approval="unknown", cause="read",
                mode="optional", **NONE) == (
        "QUARANTINE unknown approval=unknown unedited=na independence=na reporter=off steering=na"
        " via=- at=- by=- cause=read mode=optional fallback=reporter")
    assert NO_APPROVAL == (
        "QUARANTINE fail approval=fail unedited=na independence=na reporter=off steering=na"
        " via=- at=- by=- cause=- mode=required")


@pytest.mark.parametrize(ARGS, ROWS)
def test_row(prov, p, recs, kinds, comments, approvers, reporters, line):
    assert prov.decide(p, recs, kinds, comments, approvers, reporters) == line


def test_every_row_matches_record_re(prov):
    assert prov.RECORD_RE == RECORD_RE
    grammar = re.compile(RECORD_RE)
    for r in ROWS:
        assert grammar.fullmatch(r.values[-1]), r.id
    assert len({r.id for r in ROWS}) == len(ROWS)
    # Each cause, and each value of each field, is some row's.
    lines = [r.values[-1] for r in ROWS]
    for cause in ("read", "coverage", "actor", "history", "created", "-"):
        assert any(" cause=%s " % cause in line for line in lines), cause
    for word in ("steering=unknown", "steering=na", "independence=off", "independence=na",
                 "reporter=unknown", "via=status", "via=release", "by=?", "by=" + LONG + " "):
        assert any(word in line for line in lines), word
    # The grammar is no rubber stamp.
    good = want()
    for bad in (good + "\n", good + " ", good.replace(" cause=-", ""), good.replace("by=2002", "by="),
                good.replace("by=2002", "by=j doe"), good.replace("cause=-", "cause=policy"),
                good.replace("steering=pass", "steering=off"), good.replace(A, "2026-11-02"),
                good.replace("mode=required", "mode=required fallback=approver"),
                good.replace("PASS pass", "PASS"), "QUARANTINE"):
        assert not grammar.fullmatch(bad), bad


def test_decide_returns_only_lines_of_the_grammar(prov, monkeypatch):
    """A row name the fold does not have is refused, never written into a record."""
    monkeypatch.setattr(prov._sow, "fold", lambda *a, **k: "body\nPASS")
    with pytest.raises(ValueError):
        prov.decide(params(), [created(), labeled("2002")], GH, cdoc(), APPROVERS, REPORTERS)


# ---- the fold and the readers are sow.py's ---------------------------------------

def test_no_copy_of_the_fold(prov, monkeypatch):
    clean = (params(), [created(), labeled("2002")], GH, cdoc(), APPROVERS, REPORTERS)
    assert prov.decide(*clean) == want()
    seen = []

    def fold(records, kinds, comments, anchor, comment_anchor=None):
        seen.append((records, kinds, comments, anchor, comment_anchor))
        return "title"

    monkeypatch.setattr(prov._sow, "fold", fold)
    assert prov.decide(*clean) == want("QUARANTINE fail", unedited="fail:title")
    assert seen == [(clean[1], GH, cdoc(), A, None)]
    # The module is the sibling file, and nothing here redefines its names.
    assert Path(prov._sow.__file__).resolve() == SOW.resolve()
    defined = {n.name for n in ast.walk(ast.parse(PROV.read_text(encoding="utf-8")))
               if isinstance(n, (ast.FunctionDef, ast.ClassDef))}
    assert not defined & {"fold", "classify", "_fold_meta", "_jsonl", "_kinds", "_lines",
                          "_load_object", "_no_repeats"}


def test_the_strict_readers_are_sows(prov, monkeypatch, tmp_path):
    files = _files(tmp_path, params(), [created(), labeled("2002")])
    assert prov.main(["decide"] + [str(f) for f in files]) == 0

    def refuse(path):
        raise ValueError("planted")

    for reader in ("_jsonl", "_kinds", "_load_object"):
        with monkeypatch.context() as m:
            m.setattr(prov._sow, reader, refuse)
            assert prov.main(["decide"] + [str(f) for f in files]) == 3, reader
    with monkeypatch.context() as m:
        m.setattr(prov._sow, "_jsonl", refuse)
        assert prov.main(["actors", str(files[1])]) == 3


# ---- actors ----------------------------------------------------------------------

E_ACUTE = chr(0xE9)


def test_actors_are_the_distinct_creators_labelers_and_movers(prov):
    recs = [created("3003"), labeled("2002"), moved("1001", t(20), DOING),
            labeled("2002", t(21)), moved("3003", t(22), READY),
            # No other kind's actor is asked about.
            body("7007", t(5)), title("7008", t(5)), unlabeled("7009", t(6)), deleted(t(7), "7010"),
            rec("commented", t(8), "7011", "501"), rec("edited-comment", t(9), "7012", "501"),
            rec("assigned", t(9), "7013", "1001")]
    assert prov.actors(recs) == [("1001", "user"), ("2002", "user"), ("3003", "user")]
    assert prov.actors([]) == []


def test_actors_leaves_out_who_is_never_asked_about(prov):
    """_sow_accounts' rule (scripts/lib/sow.sh): `?`, the literal `whoami` and an
    id outside the actor charset are never asked about; an atype outside the
    contract is asked about as `?`; the first record of an id gives its atype."""
    recs = [labeled("?"), labeled("whoami"), labeled("j doe"), labeled(""), labeled("jos" + E_ACUTE),
            labeled("a/b"), labeled("2002\n"), dict(labeled("x"), actor=5), dict(labeled("x"), actor=None),
            labeled("who.am-i:_9"), labeled(LONG), labeled(JIRA_USER),
            rec("labeled", A, "5005", "LA_ready ready", atype="robot"),
            rec("labeled", A, "5006", "LA_ready ready", atype=""),
            dict(labeled("5007"), atype=None),
            {k: v for k, v in labeled("5008").items() if k != "atype"},
            rec("created", C, "6001", atype="bot"), rec("labeled", A, "6001", "LA_ready ready"),
            rec("labeled", A, "6002", "LA_ready ready", atype="app"),
            rec("transitioned", A, "6003", READY, atype="customer"),
            rec("labeled", A, "6004", "LA_ready ready", atype="?")]
    assert prov.actors(recs) == [
        ("5005", "?"), ("5006", "?"), ("5007", "?"), ("5008", "?"),
        ("6001", "bot"), ("6002", "app"), ("6003", "customer"), ("6004", "?"),
        (JIRA_USER, "user"), (LONG, "user"), ("who.am-i:_9", "user")]


def test_actors_never_prints_an_empty_field(tmp_path):
    recs = [created("3003"), labeled("2002"), labeled(""), labeled("?"), labeled("whoami"),
            rec("labeled", A, "5005", "LA_ready ready", atype=""),
            rec("transitioned", A, "5006", READY, atype="robot"),
            rec("created", C, "", atype=""), labeled("j doe"), labeled("\t"), labeled("5007\t")]
    events = tmp_path / "events.jsonl"
    events.write_bytes(_jsonl(recs))
    r = _cli("actors", events)
    assert (r.returncode, r.stderr) == (0, b"")
    assert r.stdout == b"2002\tuser\n3003\tuser\n5005\t?\n5006\t?\n"
    for line in r.stdout.split(b"\n")[:-1]:
        fields = line.split(b"\t")
        assert len(fields) == 2 and all(fields), line
        assert re.fullmatch(rb"[A-Za-z0-9:._-]+\t(user|bot|app|customer|\?)", line), line
    events.write_bytes(b"")
    r = _cli("actors", events)
    assert (r.returncode, r.stdout, r.stderr) == (0, b"", b"")


# ---- the CLI ---------------------------------------------------------------------

def _jsonl(objs):
    return b"".join(json.dumps(o).encode("ascii") + b"\n" for o in objs)


def _tsv(kinds):
    return b"".join(("%s\t%s\n" % kv).encode("ascii") for kv in kinds.items())


def _ids(ids):
    return b"".join(i.encode("ascii") + b"\n" for i in ids)


def _files(d, p, recs, kinds=GH, comments=None, approvers=APPROVERS, reporters=REPORTERS):
    """decide's six files in d, in argument order."""
    d.mkdir(exist_ok=True)
    data = (("params.json", json.dumps(p).encode("ascii") + b"\n"),
            ("events.jsonl", _jsonl(recs)),
            ("kinds.tsv", _tsv(kinds)),
            ("comments.json", json.dumps(cdoc() if comments is None else comments).encode("ascii") + b"\n"),
            ("approvers", _ids(approvers)),
            ("reporters", _ids(reporters)))
    out = []
    for name, content in data:
        (d / name).write_bytes(content)
        out.append(d / name)
    return out


def test_cli_agrees_with_the_callable_on_every_row(tmp_path):
    for n, r in enumerate(ROWS):
        p, recs, kinds, comments, approvers, reporters, line = r.values
        got = _cli("decide", *_files(tmp_path / ("r%d" % n), p, recs, kinds, comments,
                                     approvers, reporters))
        assert (got.returncode, got.stdout, got.stderr) == (0, line.encode("ascii") + b"\n", b""), r.id


def test_cli_grammar_prints_record_re():
    r = _cli("grammar")
    assert (r.returncode, r.stdout, r.stderr) == (0, RECORD_RE.encode("ascii") + b"\n", b"")


def test_cli_opens_only_the_files_its_read_needs(tmp_path):
    """A failed read leaves files unwritten: decide must not need them."""
    recs = [created(), labeled("2002")]
    gone = tmp_path / "gone"

    def run(read, missing, **over):
        d = tmp_path / ("%s-%s" % (read, "-".join(str(i) for i in missing) or "all"))
        f = _files(d, params(read=read, **over), recs)
        return _cli("decide", *[gone if i in missing else path for i, path in enumerate(f)])

    # params.json events.jsonl kinds.tsv comments.json approvers reporters
    r = run("none", (1, 2, 3, 4, 5))
    assert (r.returncode, r.stdout) == (0, want("QUARANTINE unknown", approval="unknown", cause="read",
                                                 **NONE).encode() + b"\n")
    r = run("kinds-failed", (2, 3))
    assert (r.returncode, r.stdout) == (0, want(
        "QUARANTINE unknown", approval="unknown", unedited="unknown", independence="unknown",
        steering="unknown", cause="read").encode() + b"\n")
    r = run("partial", (3,))
    assert (r.returncode, r.stdout) == (0, want("QUARANTINE unknown", unedited="unknown",
                                                 cause="read").encode() + b"\n")
    assert run("ok", ()).stdout == want().encode() + b"\n"
    # What a read does need is read strictly: missing is could-not-run.
    for read, missing in (("none", (0,)), ("kinds-failed", (1,)), ("kinds-failed", (4,)),
                          ("kinds-failed", (5,)), ("partial", (1,)), ("partial", (2,)),
                          ("partial", (4,)), ("ok", (1,)), ("ok", (2,)), ("ok", (3,)),
                          ("ok", (4,)), ("ok", (5,))):
        r = run(read, missing)
        assert (r.returncode, r.stdout, r.stderr) == (3, b"", b"provenance: could not run\n"), (read, missing)


def test_cli_exit_codes(tmp_path):
    """Usage is 2; an unreadable or malformed file is 3; never 1."""
    recs = [created(), labeled("2002")]
    good = _files(tmp_path / "good", params(), recs)
    assert _cli("decide", *good).returncode == 0
    for args in ((), ("fold",), ("decide",), ("decide", *good[:5]), ("decide", *good, good[0]),
                 ("actors",), ("actors", good[1], good[1]), ("grammar", "x"), ("--help",)):
        r = _cli(*args)
        assert (r.returncode, r.stdout) == (2, b""), args
        assert r.stderr.startswith(b"usage: provenance.py "), args

    def bad(n, **files):
        """decide over the good files, these replaced by raw bytes."""
        f = _files(tmp_path / ("bad%d" % n), params(), recs)
        names = ("params", "events", "kinds", "comments", "approvers", "reporters")
        for name, raw in files.items():
            f[names.index(name)].write_bytes(raw)
        return _cli("decide", *f)

    def p(**over):
        return json.dumps(params(**over)).encode("ascii")

    def less(key):
        return json.dumps({k: v for k, v in params().items() if k != key}).encode("ascii")

    cases = [
        dict(params=b"not json"), dict(params=b"[]"), dict(params=b"\xff"), dict(params=b""),
        dict(params=b'{"mode":"required","mode":"required"}'), dict(params=b"[" * 100000),
        dict(params=less("approval")), dict(params=less("revoking")),
        dict(params=less("approver_not_author")), dict(params=less("require_trusted_reporter")),
        dict(params=less("mode")), dict(params=less("read")), dict(params=less("release")),
        dict(params=p(approval="LA_ready")), dict(params=p(approval={"kind": "label"})),
        dict(params=p(approval={"kind": "name", "id": "LA_ready"})),
        dict(params=p(approval={"kind": "label", "id": 7})),
        dict(params=p(approval={"kind": "label", "id": "LA ready"})),
        dict(params=p(approval={"kind": "label", "id": "?"})),
        dict(params=p(revoking="10000")), dict(params=p(revoking=[10000])),
        dict(params=p(revoking=["?"])), dict(params=p(revoking=[""])),
        dict(params=p(approver_not_author="true")), dict(params=p(approver_not_author=1)),
        dict(params=p(require_trusted_reporter=None)),
        dict(params=p(mode="strict")), dict(params=p(mode=None)),
        dict(params=p(read="failed")), dict(params=p(read=None)),
        dict(params=p(release="2003")), dict(params=p(release={"time": t(30)})),
        dict(params=p(release={"time": "soon", "actor": "2003"})),
        dict(params=p(release={"time": t(30), "actor": 2003})),
        dict(params=p(release={"time": t(30), "actor": ""})),
        dict(events=b"x\n"), dict(events=b"[]\n"), dict(events=_jsonl(recs)[:-1]),
        dict(events=_jsonl(recs) + b"\n"), dict(events=b"\xff\n"),
        dict(events=_jsonl([{"kind": 5}])),
        dict(events=_jsonl([dict(labeled("2002"), time="soon")])),
        dict(events=_jsonl([dict(labeled("2002"), actor=2002)])),
        dict(events=_jsonl([{k: v for k, v in labeled("2002").items() if k != "actor"}])),
        dict(events=_jsonl([dict(labeled("2002"), seq="x")])),
        dict(events=_jsonl([dict(labeled("2002"), seq=-1)])),
        dict(events=_jsonl([dict(labeled("2002"), seq=None)])),
        dict(events=_jsonl([dict(labeled("2002"), id=7)])),
        dict(events=_jsonl([dict(labeled("2002"), rest=7)])),
        dict(events=_jsonl([dict(deleted(t(20), "2002"), rest=7)])),
        dict(kinds=b"labeled full\n"), dict(kinds=b"\n"), dict(kinds=b"labeled\tfull\nlabeled\tfull\n"),
        dict(comments=b"not json"), dict(comments=b"[]"),
        dict(comments=b'{"total":null,"granted":[],"trusted":[],"meta":[]}'),
        dict(approvers=b"2002\n\n"), dict(approvers=b"2002"), dict(approvers=b"\xff\n"),
        dict(reporters=b"3003\n\n"), dict(reporters=b"3003"),
    ]
    for n, case in enumerate(cases):
        r = bad(n, **case)
        assert (r.returncode, r.stdout, r.stderr) == (3, b"", b"provenance: could not run\n"), case
    # comments.json is checked even when no approval calls the fold.
    f = _files(tmp_path / "unapproved", params(), [created(), labeled("4004")])
    assert _cli("decide", *f).stdout == NO_APPROVAL.encode("ascii") + b"\n"
    f[3].write_bytes(b'{"total":null,"granted":[],"trusted":[],"meta":[]}')
    r = _cli("decide", *f)
    assert (r.returncode, r.stdout, r.stderr) == (3, b"", b"provenance: could not run\n")
    # actors reads its one file as strictly.
    for n, raw in enumerate((b"x\n", _jsonl(recs)[:-1], _jsonl([{"kind": 5}]), _jsonl([{"actor": "2002"}]))):
        events = tmp_path / ("a%d.jsonl" % n)
        events.write_bytes(raw)
        r = _cli("actors", events)
        assert (r.returncode, r.stdout, r.stderr) == (3, b"", b"provenance: could not run\n"), raw
    r = _cli("actors", tmp_path / "missing")
    assert (r.returncode, r.stdout) == (3, b"")


def test_cli_without_sow_is_exit_3(tmp_path):
    """sow.py is loaded by path from the module's own directory: a copy
    without it could not run (3), and still never exits 1."""
    lib = tmp_path / "lib"
    lib.mkdir()
    alone = lib / "provenance.py"
    shutil.copy(str(PROV), str(alone))
    good = _files(tmp_path / "good", params(), [created(), labeled("2002")])
    r = _cli("decide", *good, script=alone)
    assert (r.returncode, r.stdout, r.stderr) == (3, b"", b"provenance: could not run\n")
    r = _cli("actors", good[1], script=alone)
    assert (r.returncode, r.stdout) == (3, b"")
    assert _cli("decide", script=alone).returncode == 2
    r = _cli("grammar", script=alone)
    assert (r.returncode, r.stdout) == (0, RECORD_RE.encode("ascii") + b"\n")
    # With the sibling beside it, the copy runs.
    shutil.copy(str(SOW), str(lib / "sow.py"))
    r = _cli("decide", *good, script=alone)
    assert (r.returncode, r.stdout) == (0, want().encode("ascii") + b"\n")


# ---- the callables' own contract -------------------------------------------------

def test_decide_ignores_what_its_read_does_not_cover(prov):
    recs = [created(), labeled("2002")]
    assert prov.decide(params(read="none"), None, None, None, None, None) == want(
        "QUARANTINE unknown", approval="unknown", cause="read", **NONE)
    assert prov.decide(params(read="kinds-failed"), recs, None, None, APPROVERS, REPORTERS) == want(
        "QUARANTINE unknown", approval="unknown", unedited="unknown", independence="unknown",
        steering="unknown", cause="read")
    assert prov.decide(params(read="partial"), recs, GH, None, APPROVERS, REPORTERS) == want(
        "QUARANTINE unknown", unedited="unknown", cause="read")


def test_decide_malformed_is_value_error(prov):
    """In-process callers get ValueError, never KeyError or TypeError."""
    recs = [created(), labeled("2002")]
    good = (params(), recs, GH, cdoc(), APPROVERS, REPORTERS)
    assert prov.decide(*good) == want()

    def swap(i, value):
        return good[:i] + (value,) + good[i + 1:]

    for args in (swap(0, None), swap(0, []), swap(0, {}), swap(0, params(mode="strict")),
                 swap(0, params(read="failed")), swap(0, params(release={"time": "soon", "actor": "2003"})),
                 swap(0, params(approval={"kind": "label", "id": "?"})),
                 swap(1, None), swap(1, "records"), swap(1, [None]), swap(1, [{"kind": "created"}]),
                 swap(1, [dict(labeled("2002"), seq=True)]), swap(1, [dict(labeled("2002"), seq=1.5)]),
                 swap(2, None), swap(2, []),
                 swap(3, None), swap(3, {"meta": None}), swap(3, dict(cdoc(), total=None)),
                 swap(4, None), swap(4, [2002]), swap(4, "2002"), swap(5, None), swap(5, [None])):
        with pytest.raises(ValueError):
            prov.decide(*args)
    with pytest.raises(ValueError):
        prov.actors(None)
    with pytest.raises(ValueError):
        prov.actors([None])
    with pytest.raises(ValueError):
        prov.actors([{"actor": "2002"}])


def test_sources_parse_at_python_3_8():
    for path in (PROV, Path(__file__)):
        ast.parse(path.read_text(encoding="utf-8"), feature_version=(3, 8))
