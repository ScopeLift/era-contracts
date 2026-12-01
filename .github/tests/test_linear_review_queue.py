"""Tests for the Linear review queue (.github/scripts/linear_review_queue.py).

The script only talks to Linear's GraphQL API and GitHub's REST API. These tests replace both with in-memory fakes
(FakeLinear, FakeGitHub), so they run without credentials and never change the live Linear workspace; what they check
is what the script asks Linear to change.

Run from the repo root: python3 -m unittest discover -s .github/tests -p 'test_*.py'
"""
import contextlib
import io
import json
import os
import re
import sys
import tempfile
import unittest
import urllib.error
from unittest import mock

sys.path.insert(0, os.path.join(os.path.dirname(__file__), "..", "scripts"))

import linear_review_queue as lrq  # noqa: E402

REPO = "matter-labs/era-contracts"
PR_URL = f"https://github.com/{REPO}/pull/1"
# Label ids -> (name, label group).
LABELS = {
    "lbl-queue": (lrq.LABEL, None),
    "lbl-contracts": ("Contracts", lrq.AREA_GROUP),
    "lbl-upgrade": ("Upgrade", lrq.AREA_GROUP),
    "lbl-scripts": ("Scripts", lrq.AREA_GROUP),
    "lbl-ci": ("CI", lrq.AREA_GROUP),
    "lbl-test-only": ("Test-only", lrq.AREA_GROUP),
}
TEAM = {
    "id": "team-evm",
    "label": "lbl-queue",
    "areas": {name: i for i, (name, group) in LABELS.items() if group},
    "states": {lrq.DRAFT_STATE: "st-progress", lrq.READY_STATE: "st-review"},
    "projects": [{"id": "prj-36", "name": "v36 release"}, {"id": "prj-35", "name": "v35 release"}],
}


# Status ids the fake knows as closed; any other counts as "started".
STATE_TYPES = {"st-done": "completed", "st-canceled": "canceled", "st-duplicate": "duplicate"}


class FakeLinear:
    """Linear's issues, labels and PR attachments, answering the queries and mutations the script sends."""

    def __init__(self):
        self.issues = {}
        self.mutations = []
        self.fail = set()  # mutation names that fail once
        self.raced = set()  # mutation names a racing run makes first, so this one fails
        self.looked_up = []  # issue keys read from titles and branches
        self.before_create = None  # runs inside issueCreate, before the id check (a racing run)

    def add(self, _identifier, _labels=(), _attached=(), _project=None, _state="st-review", _sort=0.0, _id=None,
            _archived=False):
        team, number = _identifier.split("-")
        issue = {"id": _id or f"id-{_identifier}", "identifier": _identifier, "number": int(number), "team": team,
                 "labels": list(_labels), "attachments": list(_attached), "project": _project, "state": _state,
                 "sortOrder": _sort, "archivedAt": "2026-11-01T00:00:00Z" if _archived else None}
        self.issues[issue["id"]] = issue
        return issue

    def by_identifier(self, _identifier):
        return next(i for i in self.issues.values() if i["identifier"] == _identifier)

    def view(self, _issue):
        """An issue as ISSUE_FIELDS selects it."""
        return {
            "id": _issue["id"], "identifier": _issue["identifier"], "team": {"key": _issue["team"]},
            "state": {"type": STATE_TYPES.get(_issue["state"], "started")},
            "project": _issue["project"] and {"name": _issue["project"]},
            "labels": {"nodes": [{"name": LABELS[l][0], "parent": LABELS[l][1] and {"name": LABELS[l][1]}}
                                 for l in _issue["labels"]]},
            "attachments": {"nodes": [{"url": u} for u in _issue["attachments"]]},
        }

    def gql(self, _query, _variables=None):
        v = _variables or {}
        name = re.search(r"\{(\w+)[({]", _query).group(1)
        if _query.startswith("mutation"):
            self.mutations.append((name, v))
            if name in self.fail:
                self.fail.discard(name)
                raise lrq.LinearError(f"{name} failed")
            if name in self.raced:
                self.raced.discard(name)
                self.issues[v["id"]]["attachments"].append(v["url"])
                raise lrq.LinearError("already linked")
        live = [i for i in self.issues.values() if not i["archivedAt"]]
        if name == "attachmentsForURL":
            return {name: {"nodes": [{"issue": self.view(i)} for i in live if v["url"] in i["attachments"]]}}
        if name == "issues" and "number:" in _query:
            self.looked_up.append(f"{v['team']}-{v['n']}")
            return {name: {"nodes": [self.view(i) for i in live if i["team"] == v["team"] and i["number"] == v["n"]]}}
        if name == "issues" and "includeArchived:true" in _query:
            hit = self.issues.get(v["id"])
            return {name: {"nodes": [{"id": hit["id"], "identifier": hit["identifier"], "url": "u",
                                      "archivedAt": hit["archivedAt"]}] if hit else []}}
        if name == "issues":  # end_of_state
            nodes = [{"sortOrder": i["sortOrder"]} for i in live
                     if v["label"] in i["labels"] and i["state"] == v["state"]]
            return {name: {"pageInfo": {"hasNextPage": False, "endCursor": None}, "nodes": nodes}}
        if name == "issueCreate":
            if self.before_create:
                self.before_create()
            inp = v["input"]
            if inp["id"] in self.issues:
                raise lrq.LinearError("Entity already exists")
            number = 1 + max((i["number"] for i in self.issues.values()), default=0)
            issue = self.add(f"EVM-{number}", inp["labelIds"], (), _id=inp["id"], _state=inp["stateId"],
                             _sort=inp["sortOrder"],
                             _project=next((p["name"] for p in TEAM["projects"] if p["id"] == inp.get("projectId")),
                                           None))
            return {name: {"issue": {"id": issue["id"], "identifier": issue["identifier"], "url": "u"}}}
        if name == "attachmentLinkGitHubPR":
            self.issues[v["id"]]["attachments"].append(v["url"])
        elif name == "issueAddLabel":
            self.issues[v["id"]]["labels"].append(v["label"])
        elif name == "issueUpdate":
            self.issues[v["id"]]["project"] = next(p["name"] for p in TEAM["projects"] if p["id"] == v["p"])
        else:
            raise AssertionError(f"unexpected query: {_query}")
        return {name: {"success": True}}

    def calls(self, _name):
        return [v for n, v in self.mutations if n == _name]


class FakeGitHub:
    """GitHub's REST API: who can push to the repo, and each PR's changed files."""

    def __init__(self, _permissions=None, _files=()):
        self.permissions = _permissions or {}
        self.files = list(_files)

    def get(self, _path):
        m = re.fullmatch(rf"repos/{REPO}/collaborators/([^/]+)/permission", _path)
        if m:
            permission = self.permissions.get(m.group(1))
            if permission in (None, "error"):
                raise urllib.error.HTTPError(_path, 500 if permission else 404, "", {}, None)
            return {"permission": permission}
        m = re.fullmatch(rf"repos/{REPO}/pulls/\d+/files\?per_page=100&page=(\d+)", _path)
        if m:
            page = int(m.group(1))
            return [{"filename": f} for f in self.files[(page - 1) * 100:page * 100]]
        raise AssertionError(f"unexpected GitHub call: {_path}")


def pr(_title="[v36] fix(l1): x", _branch="kl/fix", _base="draft/v0.36.0", _author="member", _draft=False, _url=PR_URL):
    return {"url": _url, "title": _title, "branch": _branch, "base": _base, "draft": _draft, "author": _author}


class QueueTest(unittest.TestCase):
    def setUp(self):
        self.linear = FakeLinear()
        self.github = FakeGitHub({"member": "write", "admin": "admin", "reader": "read", "flaky": "error"},
                                 ["l1-contracts/contracts/bridge/X.sol"])
        lrq.can_push.cache_clear()
        for target, fake in (("gql", self.linear.gql), ("github", self.github.get)):
            patcher = mock.patch.object(lrq, target, side_effect=fake)
            patcher.start()
            self.addCleanup(patcher.stop)
        self.addCleanup(lrq.can_push.cache_clear)

    def queue(self, _pr, _dry=False):
        with contextlib.redirect_stdout(io.StringIO()) as out:
            lrq.queue(_pr, TEAM, _dry)
        return out.getvalue()

    def created(self, _url=PR_URL):
        return self.linear.issues.get(lrq.pr_issue_id(_url, TEAM))


class NamedIssues(QueueTest):
    def test_member_pr_naming_a_ticket_queues_it(self):
        self.linear.add("EVM-5")
        self.queue(pr("[v36] EVM-5 fix(l1): x"))
        issue = self.linear.by_identifier("EVM-5")
        self.assertEqual(issue["labels"], ["lbl-queue", "lbl-contracts"])
        self.assertEqual(issue["attachments"], [PR_URL])
        self.assertEqual(issue["project"], "v36 release")
        self.assertEqual(self.linear.calls("issueCreate"), [])

    def test_member_pr_naming_a_ticket_in_its_branch_queues_it(self):
        self.linear.add("EVM-5")
        self.queue(pr(_branch="kl/evm-5-fix"))
        self.assertEqual(self.linear.by_identifier("EVM-5")["attachments"], [PR_URL])
        self.assertEqual(self.linear.calls("issueCreate"), [])

    def test_area_and_project_already_set_are_kept(self):
        self.linear.add("EVM-5", ["lbl-scripts"], _project="v35 release")
        self.queue(pr("[v36] EVM-5 fix(l1): x"))
        issue = self.linear.by_identifier("EVM-5")
        self.assertEqual(issue["labels"], ["lbl-scripts", "lbl-queue"])
        self.assertEqual(issue["project"], "v35 release")

    def test_a_key_with_no_issue_is_skipped(self):
        # Linear's issue(id:) fails for a missing key; one PR naming one must not stop the sweep.
        self.queue(pr("[v36] EVM-99999 fix(l1): x"))
        self.assertIsNotNone(self.created())

    def test_dry_run_changes_nothing(self):
        self.linear.add("EVM-5")
        out = self.queue(pr("[v36] EVM-5 fix(l1): x"), _dry=True)
        self.assertIn("EVM-5: label", out)
        out = self.queue(pr("[v36] fix(l1): x", _url=f"{PR_URL}0"), _dry=True)
        self.assertIn("no issue yet: creating one", out)
        self.assertEqual(self.linear.mutations, [])


class OutsideAuthors(QueueTest):
    """A PR's title and branch are its author's to write, and Linear's GitHub integration attaches a PR to the issues
    they name: an author who can't push to the repo must not get to change existing tickets."""

    def test_named_ticket_is_left_alone(self):
        self.linear.add("EVM-5")
        self.queue(pr("[v36] EVM-5 fix(l1): x", _branch="evm-5", _author="outsider"))
        self.assertEqual(self.linear.by_identifier("EVM-5")["labels"], [])
        self.assertEqual(self.linear.by_identifier("EVM-5")["attachments"], [])
        self.assertEqual(self.created()["attachments"], [PR_URL])
        self.assertEqual(self.linear.looked_up, [])

    def test_attached_ticket_is_left_alone(self):
        self.linear.add("EVM-5", _attached=[PR_URL])
        self.queue(pr(_author="outsider"))
        self.assertEqual(self.linear.by_identifier("EVM-5")["labels"], [])
        self.assertIsNotNone(self.created())

    def test_read_access_and_bots_are_outsiders(self):
        self.linear.add("EVM-5")
        for n, author in enumerate(("reader", "app/dependabot", "dependabot[bot]")):
            self.queue(pr("[v36] EVM-5 fix(l1): x", _author=author, _url=f"{PR_URL}{n}"))
        self.assertEqual(self.linear.by_identifier("EVM-5")["labels"], [])
        self.assertEqual(len(self.linear.calls("issueCreate")), 3)

    def test_admin_is_a_member(self):
        self.linear.add("EVM-5")
        self.queue(pr("[v36] EVM-5 fix(l1): x", _author="admin"))
        self.assertIn("lbl-queue", self.linear.by_identifier("EVM-5")["labels"])

    def test_open_queued_ticket_attached_keeps_it_in_the_queue(self):
        # A member filed EVM-6 for the PR (or the author named it): the PR is in the queue through it.
        self.linear.add("EVM-6", ["lbl-queue"], _attached=[PR_URL], _state="st-hold")
        self.queue(pr("[v36] fix(l1): x", _author="outsider"))
        self.assertEqual(self.linear.mutations, [])

    def test_closed_or_unqueued_ticket_does_not_keep_it_out_of_the_queue(self):
        for n, (key, labels, state) in enumerate((("EVM-60", ["lbl-queue"], "st-done"), ("EVM-70", [], "st-review"),
                                                  ("SEC-4", ["lbl-queue"], "st-review"))):
            url = f"{PR_URL}{n}"
            self.linear.add(key, labels, _attached=[url], _state=state)
            self.queue(pr(f"[v36] {key} fix(l1): x", _author="outsider", _url=url))
            self.assertEqual(self.linear.by_identifier(key)["labels"], labels)
            self.assertEqual(self.created(url)["attachments"], [url])

    def test_own_ticket_follows_the_pr(self):
        self.queue(pr("fix(l1): x", _base="main", _author="outsider"))
        self.assertIsNone(self.created()["project"])
        self.queue(pr("[v36] fix(l1): x", _base="main", _author="outsider"))
        self.assertEqual(self.created()["project"], "v36 release")
        self.assertEqual(len(self.linear.calls("issueCreate")), 1)

    def test_permission_errors_other_than_404_fail(self):
        with self.assertRaises(urllib.error.HTTPError):
            self.queue(pr(_author="flaky"))
        self.assertEqual(self.linear.mutations, [])


class Creation(QueueTest):
    def test_creates_a_queue_ticket_at_the_end_of_its_status(self):
        self.linear.add("EVM-1", ["lbl-queue"], _state="st-review", _sort=5000.0)
        self.linear.add("EVM-2", ["lbl-queue"], _state="st-progress", _sort=9000.0)
        self.linear.add("EVM-3", [], _state="st-review", _sort=7000.0)
        self.queue(pr())
        [create] = self.linear.calls("issueCreate")
        self.assertEqual(create["input"]["sortOrder"], 6000.0)
        self.assertIs(create["input"]["preserveSortOrderOnCreate"], True)
        issue = self.created()
        self.assertEqual(issue["state"], "st-review")
        self.assertEqual(issue["labels"], ["lbl-queue", "lbl-contracts"])
        self.assertEqual(issue["project"], "v36 release")
        self.assertEqual(issue["attachments"], [PR_URL])

    def test_draft_goes_to_in_progress(self):
        self.queue(pr(_draft=True))
        self.assertEqual(self.created()["state"], "st-progress")

    def test_no_ticket_when_another_team_tracks_it(self):
        self.linear.add("SEC-4", _attached=[PR_URL])
        self.queue(pr())
        self.assertEqual(self.linear.mutations, [])

    def test_rerun_creates_nothing_more(self):
        self.queue(pr())
        self.queue(pr())
        self.assertEqual(len(self.linear.calls("issueCreate")), 1)

    def test_failed_link_is_recovered_by_the_next_run(self):
        self.linear.fail.add("attachmentLinkGitHubPR")
        with self.assertRaises(lrq.LinearError):
            self.queue(pr())
        self.assertEqual(self.created()["attachments"], [])
        self.queue(pr())
        self.assertEqual(len(self.linear.calls("issueCreate")), 1)
        self.assertEqual(self.created()["attachments"], [PR_URL])

    def test_racing_run_creates_one_ticket(self):
        def other_run_creates_it():
            self.linear.before_create = None
            self.linear.add("EVM-7", ["lbl-queue"], _id=lrq.pr_issue_id(PR_URL, TEAM))

        self.linear.before_create = other_run_creates_it
        self.queue(pr())
        self.assertEqual(len(self.linear.issues), 1)
        self.assertEqual(self.created()["attachments"], [PR_URL])

    def test_racing_link_is_fine(self):
        self.linear.raced.add("attachmentLinkGitHubPR")
        self.queue(pr())
        self.assertEqual(self.created()["attachments"], [PR_URL])

    def test_archived_or_deleted_ticket_is_not_recreated(self):
        self.linear.add("EVM-7", ["lbl-queue"], _id=lrq.pr_issue_id(PR_URL, TEAM), _archived=True)
        self.queue(pr())
        self.assertEqual(self.linear.mutations, [])

    def test_ids_are_stable_per_pr(self):
        self.assertEqual(lrq.pr_issue_id(PR_URL, TEAM), lrq.pr_issue_id(PR_URL, TEAM))
        self.assertNotEqual(lrq.pr_issue_id(PR_URL, TEAM), lrq.pr_issue_id(f"{PR_URL}0", TEAM))
        self.assertNotEqual(lrq.pr_issue_id(PR_URL, TEAM), lrq.pr_issue_id(PR_URL, {"id": "another-team"}))
        self.assertRegex(lrq.pr_issue_id(PR_URL, TEAM),
                         r"^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$")


class Main(QueueTest):
    def main(self, _flag, _data):
        with tempfile.NamedTemporaryFile("w", suffix=".json", delete=False) as f:
            json.dump(_data, f)
        self.addCleanup(os.unlink, f.name)
        out = io.StringIO()
        with mock.patch.object(lrq, "team", return_value=TEAM), contextlib.redirect_stdout(out):
            try:
                lrq.main([_flag, f.name])
                code = 0
            except SystemExit as e:
                code = e.code
        return code, out.getvalue()

    def test_event_author_decides_trust(self):
        self.linear.add("EVM-5")
        event = {"pull_request": {"html_url": PR_URL, "title": "[v36] fix(l1): x", "head": {"ref": "evm-5"},
                                  "base": {"ref": "draft/v0.36.0"}, "draft": True, "user": {"login": "outsider"}}}
        self.assertEqual(self.main("--event", event)[0], 0)
        self.assertEqual(self.linear.by_identifier("EVM-5")["labels"], [])
        self.assertEqual(self.created()["state"], "st-progress")
        event["pull_request"]["user"]["login"] = "member"
        self.assertEqual(self.main("--event", event)[0], 0)
        self.assertIn("lbl-queue", self.linear.by_identifier("EVM-5")["labels"])

    def test_a_failing_pr_does_not_stop_the_others(self):
        prs = [{"url": f"{PR_URL}{n}", "title": "[v36] fix(l1): x", "headRefName": "kl/x", "baseRefName": "main",
                "isDraft": False, "author": {"login": "member"}} for n in (1, 2)]
        self.linear.fail.add("issueCreate")
        code, out = self.main("--open-prs", prs)
        self.assertEqual(code, "1 of 2 PRs failed")
        self.assertIsNone(self.created(f"{PR_URL}1"))
        self.assertEqual(self.created(f"{PR_URL}2")["state"], "st-review")
        self.assertIn(f"::error title=Linear review queue::{PR_URL}1: issueCreate failed", out)

    def test_a_github_error_does_not_stop_the_others(self):
        prs = [{"url": f"{PR_URL}{n}", "title": "[v36] fix(l1): x", "headRefName": "kl/x", "baseRefName": "main",
                "isDraft": False, "author": {"login": login}} for n, login in ((1, "flaky"), (2, "member"))]
        code, out = self.main("--open-prs", prs)
        self.assertEqual(code, "1 of 2 PRs failed")
        self.assertIn(f"::error title=Linear review queue::{PR_URL}1: HTTP Error 500", out)
        self.assertEqual(self.created(f"{PR_URL}2")["state"], "st-review")
        self.assertEqual([c["url"] for c in self.linear.calls("attachmentLinkGitHubPR")], [f"{PR_URL}2"])


class Area(QueueTest):
    def area(self, _files, _title="[v36] feat: x", _branch="kl/x"):
        self.github.files = _files
        return lrq.area(pr(_title, _branch=_branch))

    def test_title_type_and_scope(self):
        self.assertEqual(self.area([], "[v36] ci: x"), "CI")
        self.assertEqual(self.area([], "[v36] EVM-3 fix(bootloader)!: x"), "Contracts")
        self.assertEqual(self.area([], "[v36] fix(deploy-scripts): x"), "Scripts")
        self.assertEqual(self.area([], "feat: x", _branch="draft/v0.36.0"), "Release")

    def test_tests_never_decide(self):
        self.assertEqual(self.area(["system-contracts/bootloader/tests/bootloader/bootloader_test.yul"]), "Test-only")
        self.assertEqual(self.area(["l1-contracts/test/foundry/l1/X.t.sol",
                                    "l1-contracts/deploy-scripts/X.s.sol"]), "Scripts")

    def test_generated_files_decide_only_alone(self):
        output = "l1-contracts/upgrade-envs/v0.31.0-interopB/output/mainnet/transactions.txt"
        self.assertEqual(self.area([output, "l1-contracts/deploy-scripts/X.s.sol"]), "Scripts")
        self.assertEqual(self.area([output]), "Upgrade")
        self.assertEqual(self.area(["l1-contracts/selectors", "l1-contracts/zkstack-out/X.json",
                                    "l1-contracts/contracts/bridge/X.sol"]), "Contracts")

    def test_github_scripts_are_ci(self):
        self.assertEqual(self.area([".github/scripts/linear_review_queue.py"]), "CI")
        self.assertEqual(self.area(["scripts/selectors.ts", ".github/workflows/x.yaml"]), "Scripts")

    def test_unknown_files_set_no_area(self):
        self.assertIsNone(self.area(["package.json"]))
        self.assertIsNone(self.area([]))

    def test_title_regex_is_linear(self):
        # CodeQL flagged the earlier form as exponential on `[]` repeats.
        self.assertIsNone(lrq.TITLE.match("[]" + " []" * 5000 + " x"))


class Gql(unittest.TestCase):
    """Linear's errors become LinearError, so main reports the PR and goes on to the next. urlopen is replaced, so no
    request leaves the machine."""

    def setUp(self):
        patcher = mock.patch.dict(os.environ, {"LINEAR_API_KEY": "test"})
        patcher.start()
        self.addCleanup(patcher.stop)

    def test_graphql_errors(self):
        response = mock.MagicMock()
        response.__enter__.return_value.read.return_value = b'{"errors":[{"message":"Entity not found"}]}'
        with mock.patch.object(lrq.urllib.request, "urlopen", return_value=response):
            with self.assertRaisesRegex(lrq.LinearError, "Entity not found"):
                lrq.gql("query{x}")

    def test_http_errors(self):
        error = urllib.error.HTTPError(lrq.API, 400, "Bad Request", {}, io.BytesIO(b"bad query"))
        with mock.patch.object(lrq.urllib.request, "urlopen", side_effect=error):
            with self.assertRaisesRegex(lrq.LinearError, "HTTP 400: bad query"):
                lrq.gql("query{x}")


class ReleaseProject(unittest.TestCase):
    def project(self, _tag, _variable=None):
        with mock.patch.dict(os.environ, {"LINEAR_RELEASE_PROJECTS": json.dumps(_variable or {})}):
            return (lrq.release_project(_tag, TEAM) or {}).get("id")

    def test_variable_first_else_the_one_project_named_after_it(self):
        self.assertEqual(self.project("v34-era", {"v34-era": "prj-35"}), "prj-35")
        self.assertEqual(self.project("v36", {"v34-era": "prj-35"}), "prj-36")
        self.assertIsNone(self.project("v34-era"))
        self.assertIsNone(self.project("v37"))
        self.assertIsNone(self.project(None))

    def test_variable_naming_no_active_project(self):
        self.assertIsNone(self.project("v36", {"v36": "prj-gone"}))


class Release(unittest.TestCase):
    def test_tag_contradicting_the_branches_sets_no_project(self):
        # The title check fails such a PR until it's fixed, and a project set meanwhile would stay.
        self.assertIsNone(lrq.release(pr("[v35] feat: x")))
        self.assertIsNone(lrq.release(pr("[v35]feat: x")))

    def test_tag_else_branches(self):
        self.assertEqual(lrq.release(pr("[v37] feat: x")), "v37")
        self.assertEqual(lrq.release(pr("feat: x")), "v36")
        self.assertEqual(lrq.release(pr("[infra] ci: x")), "infra")
        self.assertIsNone(lrq.release(pr("feat: x", _base="main")))


if __name__ == "__main__":
    unittest.main()
