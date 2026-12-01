#!/usr/bin/env python3
"""Put era-contracts PRs into the Linear review queue (the "Linear Review Queue" section of AGENTS.md).

The queue is the Protocol (EVM) team's open issues with the `era-contracts PR` label. For each PR:

- every EVM issue the PR is attached to, or that its branch name or title names (EVM-123), gets the label;
- if there is none (and no issue of another team is attached either), a new EVM issue is created with the label,
  the PR linked, and status "In Progress" for a draft or "Code review" otherwise, placed at the end of that status;
- an EVM issue with no label of the "Area" group gets one, from the PR's title (conventional-commit type and scope)
  or else from the files it changes;
- an EVM issue with no project gets the project of the PR's release tag (release_tag.py: the title's `[v36]`,
  `[v34-era]` or `[infra]`, else what its branches say): the one in LINEAR_RELEASE_PROJECTS (a JSON object of tag ->
  Linear project id, a repo variable) if the tag is there, else the one active project of the team with `v36` in its
  name. No tag, or no single match: no project, and the morning review-queue task picks one.
An Area or a project that is already set is never changed.

Usage (LINEAR_API_KEY in the environment; GH_TOKEN to read a PR's files when its title doesn't decide its Area;
LINEAR_RELEASE_PROJECTS optional):
    linear_review_queue.py [--dry-run] --event <event.json>     the PR of a pull_request_target event
    linear_review_queue.py [--dry-run] --open-prs <prs.json>    every PR in `gh pr list --json
                                                                url,title,headRefName,baseRefName,isDraft,author`
--dry-run only reads from Linear and GitHub and prints what it would change.
"""
import json
import os
import re
import sys
import urllib.error
import urllib.request

from release_tag import derived_tag, title_tag

API = "https://api.linear.app/graphql"
TEAM_KEY = "EVM"
LABEL = "era-contracts PR"
AREA_GROUP = "Area"
DRAFT_STATE = "In Progress"
READY_STATE = "Code review"
# Gap left between the last issue of a status and a new one, in Linear's manual order (sortOrder).
SORT_ORDER_STEP = 1000.0
# Pages of 100 files read from GitHub per PR, for the Area fallback.
MAX_FILE_PAGES = 5
ISSUE_KEY = re.compile(rf"\b{TEAM_KEY}-\d+\b", re.IGNORECASE)

# Area from the title: `type(scope): ...`, after any leading ticket keys or `[v37]` tags.
TITLE = re.compile(r"^(?:\s*(?:\[[^\]]*\]|[A-Z]+-\d+)\s*)*(\w+)(?:\(([^)]*)\))?!?:")
TYPE_AREAS = {"ci": "CI", "docs": "Docs", "test": "Test-only"}
SCOPE_AREAS = [
    (r"verifiers?|zisk|airbender", "Verifier"),
    (r"protocol-ops", "protocol-ops"),
    (r"zkip|poc|research", "Research"),
    (r"deploy-scripts|scripts|deploy", "Scripts"),
    (r"bootloader|interop|atomic-interop|state-transition|l1|l2|bridge|l1-contracts|system-contracts", "Contracts"),
]
# Area from the changed files, first match wins. Tests and generated files don't count unless nothing else changed.
GENERATED = re.compile(r"(^|/)(test|selectors|zkstack-out)/|AllContractsHashes|^configs/")
PATH_AREAS = [
    (r"^zkip-poc/", "Research"),
    (r"(^|/)verifiers?/|[Vv]erifier[^/]*\.sol$|^tools/", "Verifier"),
    (r"^(l1|l2|da|system)-contracts/(contracts|bootloader)/", "Contracts"),
    (r"(^|/)upgrade-envs/", "Upgrade"),
    (r"^protocol-ops/", "protocol-ops"),
    (r"(^|/)(deploy-scripts|scripts)/", "Scripts"),
    (r"^\.github/", "CI"),
    (r"^(docs|protocol-docs|audits|\.oss-scanner)/|\.md$", "Docs"),
]
RELEASE_LIKE_BRANCH = re.compile(r"^(?:draft|release)[/-]")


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
        sys.exit(f"Linear returned HTTP {e.code}: {e.read().decode(errors='replace')[:500]}")
    if out.get("errors"):
        sys.exit("Linear: " + "; ".join(str(x.get("message")) for x in out["errors"])[:500])
    return out["data"]


def pr_files(_url):
    owner, repo, number = re.match(r"https://github\.com/([^/]+)/([^/]+)/pull/(\d+)", _url).groups()
    files = []
    for page in range(1, MAX_FILE_PAGES + 1):
        req = urllib.request.Request(
            f"https://api.github.com/repos/{owner}/{repo}/pulls/{number}/files?per_page=100&page={page}",
            headers={"Authorization": f"Bearer {os.environ['GH_TOKEN']}", "Accept": "application/vnd.github+json"},
        )
        with urllib.request.urlopen(req, timeout=30) as r:
            batch = [f["filename"] for f in json.loads(r.read())]
        files += batch
        if len(batch) < 100:
            break
    return files


def area(_pr):
    """The Area label for a PR: a release branch, else its title's type and scope, else the files it changes."""
    if RELEASE_LIKE_BRANCH.match(_pr["branch"]) or (re.search(r"\b(sync|merge)\b", _pr["title"], re.IGNORECASE)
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
    source = [f for f in files if not GENERATED.search(f)]
    for rx, name in PATH_AREAS:
        if any(re.search(rx, f) for f in source):
            return name
    return "Test-only" if files else None


def release(_pr):
    """The release tag of a PR ("v36", "v34-era", "infra"): its title's, else what its branches say, else None."""
    return title_tag(_pr["title"]) or derived_tag(_pr["branch"], _pr["base"])


ISSUE_FIELDS = "id identifier title team{key} project{name} labels{nodes{name parent{name}}} attachments{nodes{url}}"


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


def linked_issues(_pr):
    """Issues attached to the PR, plus the EVM issues its branch name or title names."""
    found = {}
    q = "query($url:String!){attachmentsForURL(url:$url){nodes{issue{%s}}}}" % ISSUE_FIELDS
    for a in gql(q, {"url": _pr["url"]})["attachmentsForURL"]["nodes"]:
        if a.get("issue"):
            found[a["issue"]["identifier"]] = a["issue"]
    # The PR body is left out on purpose: it often mentions related tickets that aren't this PR's.
    for key in sorted({k.upper() for k in ISSUE_KEY.findall(f"{_pr['branch']} {_pr['title']}")} - set(found)):
        issue = gql("query($id:String!){issue(id:$id){%s}}" % ISSUE_FIELDS, {"id": key})["issue"]
        if issue:
            found[key] = issue
    return list(found.values())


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
    gql("mutation($id:String!,$label:String!){issueAddLabel(id:$id,labelId:$label){success}}",
        {"id": _issue_id, "label": _label_id})


def queue(_pr, _team, _dry):
    print(f"PR {_pr['url']} ({'draft' if _pr['draft'] else 'ready'}, {_pr['branch']} -> {_pr['base']}): {_pr['title']}")
    issues = linked_issues(_pr)
    ours = [i for i in issues if i["team"]["key"] == TEAM_KEY]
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
                gql("mutation($id:String!,$url:String!){attachmentLinkGitHubPR(issueId:$id,url:$url){success}}",
                    {"id": i["id"], "url": value})
            elif kind == "project":
                gql("mutation($id:String!,$p:String!){issueUpdate(id:$id,input:{projectId:$p}){success}}",
                    {"id": i["id"], "p": project["id"]})

    if ours or others:
        return

    state = DRAFT_STATE if _pr["draft"] else READY_STATE
    sort_order = end_of_state(_team, _team["states"][state])
    pr_area = area(_pr)
    labels = [_team["label"]] + ([_team["areas"][pr_area]] if pr_area in _team["areas"] else [])
    print(f"  no issue yet: creating one in {TEAM_KEY}, status {state!r}, area {pr_area!r}, "
          f"project {project and project['name']!r}, sortOrder {sort_order}")
    if _dry:
        return
    created = gql(
        "mutation($input:IssueCreateInput!){issueCreate(input:$input){issue{id identifier url}}}",
        {"input": {
            "teamId": _team["id"],
            "title": _pr["title"],
            "labelIds": labels,
            "stateId": _team["states"][state],
            "sortOrder": sort_order,
            "description": f"Review-queue ticket for {_pr['url']}, opened by @{_pr['author']} on GitHub.",
            **({"projectId": project["id"]} if project else {}),
        }},
    )["issueCreate"]["issue"]
    gql("mutation($id:String!,$url:String!){attachmentLinkGitHubPR(issueId:$id,url:$url){success}}",
        {"id": created["id"], "url": _pr["url"]})
    print(f"  created {created['identifier']}: {created['url']}")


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
                "draft": p["draft"], "author": p["user"]["login"]}]
    else:
        prs = [{"url": p["url"], "title": p["title"], "branch": p["headRefName"], "base": p["baseRefName"],
                "draft": p["isDraft"], "author": p["author"]["login"]} for p in data]
    t = team()
    for pr in prs:
        queue(pr, t, dry)


if __name__ == "__main__":
    main(sys.argv[1:])
