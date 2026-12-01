#!/usr/bin/env python3
"""Check that a PR title starts with its release tag (see release_tag.py), and add the tag when the branches say it.

- No tag, and the base branch, or a head branch in this repo (not a fork's), is a release branch: the title gets that
  tag (GH_TOKEN with pull-requests: write).
- No tag, and the branches don't say (main, a feature branch): fail, asking for one.
- A tag that contradicts the branches (an earlier release, Era vs. ZKsync OS, or [infra] into a release branch): fail.
  A release head in this repo requires its own tag; a later tag is allowed only for work stacked on a release base.

Usage: pr_release_tag.py [--dry-run] <event.json>   (--dry-run prints the new title instead of setting it)
"""
import json
import os
import sys
import urllib.request

from release_tag import INFRA, branch_tag, conflict, derived_tag, title_tag

HELP = (
    "Start the PR title with the release it ships in: [v36], [v34-era], ..., or [infra] for work into main that isn't "
    f"tied to a release (CI, tooling, docs). For example: `[v36] feat(interop): ...` or `[{INFRA}] ci: ...`."
)


def set_title(_pr, _title):
    req = urllib.request.Request(
        _pr["url"],  # the API URL of the PR
        data=json.dumps({"title": _title}).encode(),
        method="PATCH",
        headers={"Authorization": f"Bearer {os.environ['GH_TOKEN']}", "Accept": "application/vnd.github+json"},
    )
    urllib.request.urlopen(req, timeout=30).close()


def main(_argv):
    dry = "--dry-run" in _argv
    paths = [a for a in _argv if a != "--dry-run"]
    if len(paths) != 1:
        sys.exit(__doc__)
    with open(paths[0]) as f:
        pr = json.load(f)["pull_request"]
    fork = (pr["head"]["repo"] or {}).get("full_name") != pr["base"]["repo"]["full_name"]
    title, tag = pr["title"], title_tag(pr["title"])
    head = "" if fork else pr["head"]["ref"]
    derived = derived_tag(head, pr["base"]["ref"])
    print(f"title: {title!r}; tag: {tag}; branches {pr['head']['ref']} -> {pr['base']['ref']} say: {derived}"
          + (" (a fork's head doesn't count)" if fork else ""))

    if tag:
        why = conflict(tag, derived, _from_head=bool(branch_tag(head)))
        if why:
            print(f"::error title=PR title release tag::{why}. {HELP}")
            sys.exit(1)
        print("ok")
        return
    if not derived:
        print(f"::error title=PR title release tag::No release tag, and the branches don't say which release. {HELP}")
        sys.exit(1)
    new = f"[{derived}] {title}"
    print(f"adding the tag the branches say: {new!r}")
    if not dry:
        set_title(pr, new)


if __name__ == "__main__":
    main(sys.argv[1:])
