"""The release tag at the start of a PR title: `[v36]`, `[v34-era]`, or `[infra]` for work into main that isn't tied to
a release.

Shared by pr_release_tag.py (the title check) and linear_review_queue.py (the Linear project choice).
"""
import re

INFRA = "infra"
# No space needed after the tag: `[v35]feat: ...` is tagged [v35], not a title still to tag.
TAG = re.compile(r"^\[(v\d+(?:-era)?|infra)\]", re.IGNORECASE | re.ASCII)
# A release line's own branch (draft/v0.36.0, release/v0.33.0-atomic-interop, the Era line's draft/v0.35.0-era) and the
# older Era side lines (draft-v34-era-only).
RELEASE_BRANCH = re.compile(r"^(?:draft|release)/v?0\.(\d+)[\d.]*(-era\b)?", re.ASCII)
ERA_BRANCH = re.compile(r"^draft-v(\d+)-era", re.ASCII)


def title_tag(_title):
    """The tag the title starts with, lowercased, or None."""
    m = TAG.match(_title)
    return m and m.group(1).lower()


def branch_tag(_branch):
    """The release a branch belongs to, as a tag, or None for main and feature branches."""
    m = RELEASE_BRANCH.match(_branch)
    if m:
        return f"v{m.group(1)}{m.group(2) or ''}"
    m = ERA_BRANCH.match(_branch)
    return m and f"v{m.group(1)}-era"


def derived_tag(_head, _base):
    """The release a PR's branches say it ships in: its head if that's a release branch (a release merge PR, or the next
    release line stacked on the current one), else its base. Pass "" as the head of a fork's PR: a fork names its
    branches as it likes."""
    return branch_tag(_head) or branch_tag(_base)


def conflict(_tag, _derived, *, _from_head=False):
    """Why a title tag contradicts the release its branches say, or None. A release head takes its own tag; a later
    tag is allowed only when the base supplies the release (work stacked on the current line for the next one). An
    earlier tag, the other flavour, or [infra] conflicts with a release branch."""
    if not _derived or _tag == _derived:
        return None
    if _from_head or _tag == INFRA:
        return f"the title says [{_tag}], but the branches say [{_derived}]"
    t, d = re.fullmatch(r"v(\d+)(-era)?", _tag), re.fullmatch(r"v(\d+)(-era)?", _derived)
    if t.group(2) == d.group(2) and int(t.group(1)) > int(d.group(1)):
        return None
    return f"the title says [{_tag}], but the branches say [{_derived}]"
