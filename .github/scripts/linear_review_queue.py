#!/usr/bin/env python3
"""Put era-contracts PRs into the Linear review queue (the "Linear Review Queue" section of AGENTS.md).

The queue is the Protocol (EVM) team's open issues with the `era-contracts PR` label. For each PR:

- every EVM issue the PR is attached to, or that its branch name or title names (EVM-123), gets the label;
- if there is none (and no issue of another team is attached either), a new EVM issue is created with the label,
  the PR linked, and status "In Progress" for a draft or "Code review" otherwise, placed at the end of that status.

Usage (LINEAR_API_KEY in the environment):
    linear_review_queue.py [--dry-run] --event <event.json>     the PR of a pull_request_target event
    linear_review_queue.py [--dry-run] --open-prs <prs.json>    every PR in `gh pr list --json
                                                                url,title,headRefName,isDraft,author` output
--dry-run only reads from Linear and prints what it would change.
"""
import json
import os
import re
import sys
import urllib.error
import urllib.request

API = "https://api.linear.app/graphql"
TEAM_KEY = "EVM"
LABEL = "era-contracts PR"
DRAFT_STATE = "In Progress"
READY_STATE = "Code review"
# Gap left between the last issue of a status and a new one, in Linear's manual order (sortOrder).
SORT_ORDER_STEP = 1000.0
ISSUE_KEY = re.compile(rf"\b{TEAM_KEY}-\d+\b", re.IGNORECASE)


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


ISSUE_FIELDS = "id identifier title team{key} labels{nodes{name}} attachments{nodes{url}}"


def team():
    t = gql(
        "query($key:String!,$label:String!){teams(filter:{key:{eq:$key}}){nodes{id"
        " labels(filter:{name:{eq:$label}}){nodes{id}} states{nodes{id name}}}}}",
        {"key": TEAM_KEY, "label": LABEL},
    )["teams"]["nodes"]
    if not t or not t[0]["labels"]["nodes"]:
        sys.exit(f"Linear team {TEAM_KEY} or its label {LABEL!r} not found")
    t = t[0]
    return t["id"], t["labels"]["nodes"][0]["id"], {s["name"]: s["id"] for s in t["states"]["nodes"]}


def linked_issues(_pr_url, _branch, _title):
    """Issues attached to the PR, plus the EVM issues its branch name or title names."""
    found = {}
    q = "query($url:String!){attachmentsForURL(url:$url){nodes{issue{%s}}}}" % ISSUE_FIELDS
    for a in gql(q, {"url": _pr_url})["attachmentsForURL"]["nodes"]:
        if a.get("issue"):
            found[a["issue"]["identifier"]] = a["issue"]
    # The PR body is left out on purpose: it often mentions related tickets that aren't this PR's.
    for key in sorted({k.upper() for k in ISSUE_KEY.findall(f"{_branch} {_title}")} - set(found)):
        issue = gql("query($id:String!){issue(id:$id){%s}}" % ISSUE_FIELDS, {"id": key})["issue"]
        if issue:
            found[key] = issue
    return list(found.values())


def end_of_state(_team_id, _label_id, _state_id):
    """A sortOrder that puts a new issue after every queue issue already in that status (higher is lower down)."""
    q = (
        "query($team:ID!,$label:ID!,$state:ID!,$after:String){issues(first:250,after:$after,filter:"
        "{team:{id:{eq:$team}},labels:{id:{eq:$label}},state:{id:{eq:$state}}})"
        "{pageInfo{hasNextPage endCursor} nodes{sortOrder}}}"
    )
    orders, after = [], None
    while True:
        page = gql(q, {"team": _team_id, "label": _label_id, "state": _state_id, "after": after})["issues"]
        orders += [n["sortOrder"] for n in page["nodes"]]
        if not page["pageInfo"]["hasNextPage"]:
            return max(orders, default=0.0) + SORT_ORDER_STEP
        after = page["pageInfo"]["endCursor"]


def queue(_pr, _team, _dry):
    url, title, branch, draft, author = _pr
    team_id, label_id, states = _team
    print(f"PR {url} ({'draft' if draft else 'ready'}, branch {branch}): {title}")
    issues = linked_issues(url, branch, title)
    ours = [i for i in issues if i["team"]["key"] == TEAM_KEY]
    others = [i["identifier"] for i in issues if i["team"]["key"] != TEAM_KEY]
    if others:
        print(f"Attached to issues of other teams, left alone: {', '.join(others)}")

    for i in ours:
        attached = any(a["url"] == url for a in i["attachments"]["nodes"])
        labelled = LABEL in [l["name"] for l in i["labels"]["nodes"]]
        print(f"{i['identifier']}: {'has the label' if labelled else 'adding the label'}, "
              f"{'PR attached' if attached else 'attaching the PR'}")
        if _dry:
            continue
        if not labelled:
            gql("mutation($id:String!,$label:String!){issueAddLabel(id:$id,labelId:$label){success}}",
                {"id": i["id"], "label": label_id})
        if not attached:
            gql("mutation($id:String!,$url:String!){attachmentLinkGitHubPR(issueId:$id,url:$url){success}}",
                {"id": i["id"], "url": url})

    if ours or others:
        return

    state = DRAFT_STATE if draft else READY_STATE
    sort_order = end_of_state(team_id, label_id, states[state])
    print(f"No issue yet: creating one in {TEAM_KEY} with the label, status {state!r}, sortOrder {sort_order}")
    if _dry:
        return
    created = gql(
        "mutation($input:IssueCreateInput!){issueCreate(input:$input){issue{id identifier url}}}",
        {"input": {
            "teamId": team_id,
            "title": title,
            "labelIds": [label_id],
            "stateId": states[state],
            "sortOrder": sort_order,
            "description": f"Review-queue ticket for {url}, opened by @{author} on GitHub.",
        }},
    )["issueCreate"]["issue"]
    gql("mutation($id:String!,$url:String!){attachmentLinkGitHubPR(issueId:$id,url:$url){success}}",
        {"id": created["id"], "url": url})
    print(f"Created {created['identifier']}: {created['url']}")


def main(_argv):
    dry = "--dry-run" in _argv
    args = [a for a in _argv if a != "--dry-run"]
    if len(args) != 2 or args[0] not in ("--event", "--open-prs"):
        sys.exit(__doc__)
    with open(args[1]) as f:
        data = json.load(f)
    if args[0] == "--event":
        p = data["pull_request"]
        prs = [(p["html_url"], p["title"], p["head"]["ref"], p["draft"], p["user"]["login"])]
    else:
        prs = [(p["url"], p["title"], p["headRefName"], p["isDraft"], p["author"]["login"]) for p in data]
    t = team()
    for pr in prs:
        queue(pr, t, dry)


if __name__ == "__main__":
    main(sys.argv[1:])
