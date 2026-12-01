#!/usr/bin/env python3
"""Put era-contracts PRs into the Linear review queue (the "Linear Review Queue" section of AGENTS.md).

The queue is the Protocol (EVM) team's open issues with the `era-contracts PR` label. For each PR:

- every open EVM issue the PR is attached to, or that its branch name or title names (EVM-123), gets the label,
  unless the PR's author can't push to the repo (below);
- if there is none (and no issue of another team is attached either), a new EVM issue is created with the label,
  the PR linked, and status "In Progress" for a draft or "Code review" otherwise, placed at the end of that status.
  Its id is derived from the PR's URL, so a run that races another, or retries after the PR link failed, finds that
  issue instead of creating a second one;
- a PR whose author can't push to the repo (a fork PR from outside the team) changes no existing issue: its title and
  branch are the author's to write, and Linear's GitHub integration attaches a PR to the issues they name. Its title
  and branch aren't read for keys, and an issue attached to it keeps it from getting one of its own only if that issue
  is in the queue and open, so the PR is in the queue either way;
- an EVM issue with no label of the "Area" group gets one, from the PR's title (conventional-commit type and scope)
  or else from the files it changes (none when GitHub doesn't list them all);
- an EVM issue with no project gets the project of the PR's release tag (release_tag.py: the title's `[v36]`,
  `[v34-era]` or `[infra]`, else what its branches say): the one in LINEAR_RELEASE_PROJECTS (a JSON object of tag ->
  Linear project id, a repo variable) if the tag is there, else the one active project of the team with `v36` in its
  name. No tag, or no single match: no project, and the morning review-queue task picks one.
An Area or a project that is already set is never changed.

Usage (LINEAR_API_KEY in the environment; GH_TOKEN to read the author's permission, whether a head branch named like a
release is a fork's, and, when the title doesn't decide the Area, the PR's files; LINEAR_RELEASE_PROJECTS optional):
    linear_review_queue.py [--dry-run] --event <event.json>     the PR of a pull_request_target event
    linear_review_queue.py [--dry-run] --open-prs <prs.json>    every PR in `gh pr list --json
                                                                url,title,headRefName,baseRefName,isDraft,author`
--dry-run only reads from Linear and GitHub and prints what it would change.
"""
import functools
import hashlib
import json
import os
import re
import sys
import urllib.error
import urllib.parse
import urllib.request
import uuid

from release_tag import branch_tag, conflict, derived_tag, title_tag

API = "https://api.linear.app/graphql"
TEAM_KEY = "EVM"
LABEL = "era-contracts PR"
AREA_GROUP = "Area"
DRAFT_STATE = "In Progress"
READY_STATE = "Code review"
# Linear's status types of an issue that is still worked on (not completed, canceled or a duplicate).
OPEN = ("triage", "backlog", "unstarted", "started")
# Gap left between the last issue of a status and a new one, in Linear's manual order (sortOrder).
SORT_ORDER_STEP = 1000.0
# Pages of 100 files read from GitHub per PR, for the Area fallback: GitHub lists no more than 3000 files.
MAX_FILE_PAGES = 30
ISSUE_KEY = re.compile(rf"\b{TEAM_KEY}-\d+\b", re.IGNORECASE)

# Area from the title: `type(scope): ...`, after any leading ticket keys or `[v37]` tags.
TITLE = re.compile(r"^(?:\s*(?:\[[^\]]*\]|[A-Z]+-\d+))*\s*(\w+)(?:\(([^)]*)\))?!?:")
TYPE_AREAS = {"ci": "CI", "docs": "Docs", "test": "Test-only"}
SCOPE_AREAS = [
    (r"verifiers?|zisk|airbender", "Verifier"),
    (r"protocol-ops", "protocol-ops"),
    (r"zkip|poc|research", "Research"),
    (r"deploy-scripts|scripts|deploy", "Scripts"),
    (r"bootloader|interop|atomic-interop|state-transition|l1|l2|bridge|l1-contracts|system-contracts", "Contracts"),
]
# Area from the changed files, first match wins. Tests don't count, and generated files only when nothing else changed.
TESTS = re.compile(
    r"(^|/)(tests?|test-contracts|testdata)/|\.(test|spec)\.[cm]?[jt]s$|\.t\.sol$|(^|/)(tests\.rs|test_[^/]*\.py)$")
GENERATED = re.compile(r"(^|/)((zkstack-out|output)/|selectors$)|AllContractsHashes|^configs/")
PATH_AREAS = [
    (r"^zkip-poc/", "Research"),
    (r"(^|/)verifiers?/|[Vv]erifier[^/]*\.sol$|^tools/verifier-gen/", "Verifier"),
    (r"^tools/upgrade-readiness-checker/", "Upgrade"),
    (r"^(l1|l2|da|system)-contracts/(contracts|bootloader)/", "Contracts"),
    (r"(^|/)upgrade-envs/", "Upgrade"),
    (r"^protocol-ops/", "protocol-ops"),
    (r"^(?!\.github/)(.*/)?(deploy-scripts|scripts)/", "Scripts"),
    (r"^\.github/", "CI"),
    (r"^(docs|protocol-docs|audits|\.oss-scanner)/|\.md$", "Docs"),
]
RELEASE_LIKE_BRANCH = re.compile(r"^(?:draft|release)[/-]")
PR_URL = re.compile(r"https://github\.com/([^/]+/[^/]+)/pull/(\d+)")
WRITE_PERMISSIONS = ("admin", "write")


class LinearError(Exception):
    pass


def gql(_query, _variables=None):
    req = urllib.request.Request(
        API,
        data=json.dumps({"query": _query, "variables": _variables or {}}).encode(),
        headers={"Authorization": os.environ["LINEAR_API_KEY"], "Content-Type": "application/json"},
    )
    try:
        with urllib.request.urlopen(req, timeout=30) as r:
            out = json.loads(r.read())
    except urllib.error.HTTPError as e:
        raise LinearError(f"HTTP {e.code}: {e.read().decode(errors='replace')[:500]}")
    if out.get("errors"):
        raise LinearError("; ".join(str(x.get("message")) for x in out["errors"])[:500])
    return out["data"]


def github(_path):
    req = urllib.request.Request(
        f"https://api.github.com/{_path}",
        headers={"Authorization": f"Bearer {os.environ['GH_TOKEN']}", "Accept": "application/vnd.github+json"},
    )
    with urllib.request.urlopen(req, timeout=30) as r:
        return json.loads(r.read())


def pr_files(_url):
    """The files a PR changes, or None when GitHub doesn't list them all."""
    repo, number = PR_URL.match(_url).groups()
    files = []
    for page in range(1, MAX_FILE_PAGES + 1):
        batch = [f["filename"] for f in github(f"repos/{repo}/pulls/{number}/files?per_page=100&page={page}")]
        files += batch
        if len(batch) < 100:
            return files
    return None


def head_in_repo(_pr):
    """Whether the PR's head branch is in the repo itself: a fork names its branches as it likes."""
    if _pr["fork"] is None:
        repo, number = PR_URL.match(_pr["url"]).groups()
        _pr["fork"] = (github(f"repos/{repo}/pulls/{number}")["head"]["repo"] or {}).get("full_name") != repo
    return not _pr["fork"]


@functools.lru_cache(maxsize=None)
def can_push(_repo, _login):
    """Whether a GitHub user can push to the repo. Bots and deleted users aren't users: 404."""
    try:
        permission = github(f"repos/{_repo}/collaborators/{urllib.parse.quote(_login, safe='')}/permission")
    except urllib.error.HTTPError as e:
        if e.code == 404:
            return False
        raise
    return permission["permission"] in WRITE_PERMISSIONS


def area(_pr):
    """The Area label for a PR: a release branch, else its title's type and scope, else the files it changes."""
    release_head = RELEASE_LIKE_BRANCH.match(_pr["branch"]) and head_in_repo(_pr)
    if release_head or (re.search(r"\b(sync|merge)\b", _pr["title"], re.IGNORECASE)
                        and re.search(r"\b(draft|release)/", _pr["title"])):
        return "Release"
    m = TITLE.match(_pr["title"])
    if m:
        kind, scope = m.group(1).lower(), (m.group(2) or "").lower()
        if kind in TYPE_AREAS:
            return TYPE_AREAS[kind]
        for rx, name in SCOPE_AREAS:
            if re.fullmatch(rf"(?:{rx})", scope):
                return name
    files = pr_files(_pr["url"])
    if files is None:
        return None
    untested = [f for f in files if not TESTS.search(f)]
    generated = [f for f in untested if GENERATED.search(f)]
    for group in ([f for f in untested if f not in generated], generated):
        for rx, name in PATH_AREAS:
            if any(re.search(rx, f) for f in group):
                return name
    return "Test-only" if files and not untested else None


def release(_pr):
    """The release tag of a PR ("v36", "v34-era", "infra"): its title's, else what its branches say, else None. None
    also when the title's contradicts the branches: the title check fails until the author fixes it, and a project set
    meanwhile would stay."""
    head = _pr["branch"] if branch_tag(_pr["branch"]) and head_in_repo(_pr) else ""
    tag, derived = title_tag(_pr["title"]), derived_tag(head, _pr["base"])
    return None if tag and conflict(tag, derived) else tag or derived


ISSUE_FIELDS = ("id identifier team{key} state{type} project{name} labels{nodes{name parent{name}}} "
                "attachments{nodes{url}}")
LINK_PR = "mutation($id:String!,$url:String!){attachmentLinkGitHubPR(issueId:$id,url:$url){success}}"


def team():
    t = gql(
        "query($key:String!,$label:String!,$group:String!){teams(filter:{key:{eq:$key}}){nodes{id"
        " label:labels(filter:{name:{eq:$label}}){nodes{id}}"
        " areas:labels(filter:{parent:{name:{eq:$group}}}){nodes{id name}}"
        " states{nodes{id name}}}}}",
        {"key": TEAM_KEY, "label": LABEL, "group": AREA_GROUP},
    )["teams"]["nodes"]
    if not t or not t[0]["label"]["nodes"]:
        sys.exit(f"Linear team {TEAM_KEY} or its label {LABEL!r} not found")
    t = t[0]
    # A separate query: together with the labels and states it exceeds Linear's query complexity limit.
    t["projects"] = gql(
        "query($id:String!){team(id:$id){projects(first:100,"
        "filter:{status:{type:{nin:[\"completed\",\"canceled\"]}}}){nodes{id name}}}}",
        {"id": t["id"]},
    )["team"]["projects"]
    return {
        "id": t["id"],
        "label": t["label"]["nodes"][0]["id"],
        "areas": {a["name"]: a["id"] for a in t["areas"]["nodes"]},
        "states": {s["name"]: s["id"] for s in t["states"]["nodes"]},
        "projects": t["projects"]["nodes"],
    }


def release_project(_tag, _team):
    """The project for a release tag: LINEAR_RELEASE_PROJECTS's, else the one active project named after it (v36)."""
    if not _tag:
        return None
    by_id = {p["id"]: p for p in _team["projects"]}
    chosen = json.loads(os.environ.get("LINEAR_RELEASE_PROJECTS") or "{}").get(_tag)
    if chosen:
        return by_id.get(chosen)
    if not re.fullmatch(r"v\d+", _tag):
        return None
    hits = [p for p in _team["projects"] if re.search(rf"\b{_tag}\b", p["name"], re.IGNORECASE)]
    return hits[0] if len(hits) == 1 else None


def attached_issues(_url):
    q = "query($url:String!){attachmentsForURL(url:$url){nodes{issue{%s}}}}" % ISSUE_FIELDS
    return [a["issue"] for a in gql(q, {"url": _url})["attachmentsForURL"]["nodes"] if a.get("issue")]


def linked_issues(_pr):
    """Issues attached to the PR, plus the EVM issues its branch name or title names."""
    found = {i["identifier"]: i for i in attached_issues(_pr["url"])}
    # The PR body is left out on purpose: it often mentions related tickets that aren't this PR's.
    q = "query($team:String!,$n:Float!){issues(filter:{team:{key:{eq:$team}},number:{eq:$n}}){nodes{%s}}}" % (
        ISSUE_FIELDS)
    for key in sorted({k.upper() for k in ISSUE_KEY.findall(f"{_pr['branch']} {_pr['title']}")} - set(found)):
        for issue in gql(q, {"team": TEAM_KEY, "n": int(key.split("-")[1])})["issues"]["nodes"]:
            found[issue["identifier"]] = issue
    return list(found.values())


def pr_issue_id(_url, _team):
    """The id of the issue created for a PR: a UUID v4 made from its URL, so every run picks the same one. The team's
    id goes in too, so nobody outside the workspace can take a future PR's id first."""
    return str(uuid.UUID(bytes=hashlib.sha256(f"{_team['id']} {_url}".encode()).digest()[:16], version=4))


def created_issue(_id):
    """The issue created for a PR, archived or deleted ones included, or None."""
    q = "query($id:ID!){issues(filter:{id:{eq:$id}},includeArchived:true){nodes{id identifier url archivedAt}}}"
    nodes = gql(q, {"id": _id})["issues"]["nodes"]
    return nodes[0] if nodes else None


def mutate(_query, _variables):
    """Run a mutation, and fail unless Linear says it succeeded: it can answer `success: false` without errors."""
    (name, result), = gql(_query, _variables).items()
    if not result["success"]:
        raise LinearError(f"{name} failed")
    return result


def link_pr(_issue_id, _url):
    try:
        mutate(LINK_PR, {"id": _issue_id, "url": _url})
    except LinearError:
        # A run racing this one linked it first.
        if _issue_id not in [i["id"] for i in attached_issues(_url)]:
            raise


def end_of_state(_team, _state_id):
    """A sortOrder that puts a new issue after every queue issue already in that status (higher is lower down)."""
    q = (
        "query($team:ID!,$label:ID!,$state:ID!,$after:String){issues(first:250,after:$after,filter:"
        "{team:{id:{eq:$team}},labels:{id:{eq:$label}},state:{id:{eq:$state}}})"
        "{pageInfo{hasNextPage endCursor} nodes{sortOrder}}}"
    )
    orders, after = [], None
    while True:
        page = gql(q, {"team": _team["id"], "label": _team["label"], "state": _state_id, "after": after})["issues"]
        orders += [n["sortOrder"] for n in page["nodes"]]
        if not page["pageInfo"]["hasNextPage"]:
            return max(orders, default=0.0) + SORT_ORDER_STEP
        after = page["pageInfo"]["endCursor"]


def add_label(_issue_id, _label_id):
    try:
        mutate("mutation($id:String!,$label:String!){issueAddLabel(id:$id,labelId:$label){success}}",
               {"id": _issue_id, "label": _label_id})
    except LinearError:
        # A run racing this one added it first.
        q = "query($id:String!){issue(id:$id){labels{nodes{id}}}}"
        if _label_id not in [l["id"] for l in gql(q, {"id": _issue_id})["issue"]["labels"]["nodes"]]:
            raise


def queue(_pr, _team, _dry):
    print(f"PR {_pr['url']} ({'draft' if _pr['draft'] else 'ready'}, {_pr['branch']} -> {_pr['base']}): {_pr['title']}")
    trusted = can_push(PR_URL.match(_pr["url"]).group(1), _pr["author"])
    issue_id = pr_issue_id(_pr["url"], _team)
    issues = linked_issues(_pr) if trusted else attached_issues(_pr["url"])
    if not trusted:
        theirs = [i for i in issues if i["id"] != issue_id]
        issues = [i for i in issues if i["id"] == issue_id]
        if theirs:
            print(f"  @{_pr['author']} can't push to the repo: attached issues left alone: "
                  + ", ".join(i["identifier"] for i in theirs))
        queued = [i["identifier"] for i in theirs if i["team"]["key"] == TEAM_KEY and i["state"]["type"] in OPEN
                  and LABEL in [l["name"] for l in i["labels"]["nodes"]]]
        if queued and not issues:
            print(f"  in the queue through {', '.join(queued)}: no issue of its own")
            return
    ours = [i for i in issues if i["team"]["key"] == TEAM_KEY]
    # A closed issue isn't in the queue, and one from an earlier release mustn't get this PR's project. The PR's own
    # issue stays even closed: someone closed it on purpose, so the PR gets no second one.
    closed = [i["identifier"] for i in ours if i["state"]["type"] not in OPEN and i["id"] != issue_id]
    if closed:
        print(f"  closed issues left alone: {', '.join(closed)}")
    ours = [i for i in ours if i["identifier"] not in closed]
    others = [i["identifier"] for i in issues if i["team"]["key"] != TEAM_KEY]
    if others:
        print(f"  attached to issues of other teams, left alone: {', '.join(others)}")
    pr_area, project = None, release_project(release(_pr), _team)

    for i in ours:
        changes = []
        if LABEL not in [l["name"] for l in i["labels"]["nodes"]]:
            changes.append(("label", LABEL))
        if not any(a["url"] == _pr["url"] for a in i["attachments"]["nodes"]):
            changes.append(("attach", _pr["url"]))
        if not any((l["parent"] or {}).get("name") == AREA_GROUP for l in i["labels"]["nodes"]):
            pr_area = pr_area or area(_pr)
            if pr_area in _team["areas"]:
                changes.append(("area", pr_area))
        if not i["project"] and project:
            changes.append(("project", project["name"]))
        print(f"  {i['identifier']}: " + (", ".join(f"{k} {v!r}" for k, v in changes) or "nothing to do"))
        if _dry:
            continue
        for kind, value in changes:
            if kind == "label":
                add_label(i["id"], _team["label"])
            elif kind == "area":
                add_label(i["id"], _team["areas"][value])
            elif kind == "attach":
                link_pr(i["id"], value)
            elif kind == "project":
                mutate("mutation($id:String!,$p:String!){issueUpdate(id:$id,input:{projectId:$p}){success}}",
                       {"id": i["id"], "p": project["id"]})

    if ours or others:
        return

    created = created_issue(issue_id)
    if created and created["archivedAt"]:
        print(f"  {created['identifier']}, created for it earlier, is archived or deleted: left alone")
        return
    if created:
        print(f"  {created['identifier']}, created for it earlier, isn't linked: linking it")
    else:
        state = DRAFT_STATE if _pr["draft"] else READY_STATE
        sort_order = end_of_state(_team, _team["states"][state])
        pr_area = area(_pr)
        labels = [_team["label"]] + ([_team["areas"][pr_area]] if pr_area in _team["areas"] else [])
        print(f"  no issue yet: creating one in {TEAM_KEY}, status {state!r}, area {pr_area!r}, "
              f"project {project and project['name']!r}, sortOrder {sort_order}")
    if _dry:
        return
    if not created:
        try:
            created = mutate(
                "mutation($input:IssueCreateInput!){issueCreate(input:$input){success issue{id identifier url}}}",
                {"input": {
                    "id": issue_id,
                    "teamId": _team["id"],
                    "title": _pr["title"],
                    "labelIds": labels,
                    "stateId": _team["states"][state],
                    "sortOrder": sort_order,
                    "preserveSortOrderOnCreate": True,
                    "description": f"Review-queue ticket for {_pr['url']}, opened by @{_pr['author']} on GitHub.",
                    **({"projectId": project["id"]} if project else {}),
                }},
            )["issue"]
        except LinearError:
            # A run racing this one created it first.
            created = created_issue(issue_id)
            if not created:
                raise
        print(f"  created {created['identifier']}: {created['url']}")
    link_pr(created["id"], _pr["url"])


def main(_argv):
    dry = "--dry-run" in _argv
    args = [a for a in _argv if a != "--dry-run"]
    if len(args) != 2 or args[0] not in ("--event", "--open-prs"):
        sys.exit(__doc__)
    with open(args[1]) as f:
        data = json.load(f)
    if args[0] == "--event":
        p = data["pull_request"]
        prs = [{"url": p["html_url"], "title": p["title"], "branch": p["head"]["ref"], "base": p["base"]["ref"],
                "draft": p["draft"], "author": p["user"]["login"],
                "fork": (p["head"]["repo"] or {}).get("full_name") != p["base"]["repo"]["full_name"]}]
    else:
        prs = [{"url": p["url"], "title": p["title"], "branch": p["headRefName"], "base": p["baseRefName"],
                "draft": p["isDraft"], "author": p["author"]["login"], "fork": None} for p in data]
    t = team()
    failed = 0
    for pr in prs:
        try:
            queue(pr, t, dry)
        except Exception as e:
            print(f"::error title=Linear review queue::{pr['url']}: {e}")
            failed += 1
    if failed:
        sys.exit(f"{failed} of {len(prs)} PRs failed")


if __name__ == "__main__":
    main(sys.argv[1:])
