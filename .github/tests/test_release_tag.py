"""Tests for the PR title release tag (.github/scripts/release_tag.py and pr_release_tag.py).

Run from the repo root: python3 -m unittest discover -s .github/tests -p 'test_*.py'
"""
import contextlib
import io
import json
import os
import sys
import tempfile
import unittest
from unittest import mock

sys.path.insert(0, os.path.join(os.path.dirname(__file__), "..", "scripts"))

import pr_release_tag  # noqa: E402
from release_tag import conflict, derived_tag, title_tag  # noqa: E402


class TitleTag(unittest.TestCase):
    def test_reads_the_leading_tag(self):
        self.assertEqual(title_tag("[v36] feat(interop): x"), "v36")
        self.assertEqual(title_tag("[V34-ERA] fix: x"), "v34-era")
        self.assertEqual(title_tag("[infra] ci: x"), "infra")

    def test_reads_a_tag_with_no_space_after_it(self):
        # Else the title check would tag `[v35]feat: ...` again, as `[v36] [v35]feat: ...`, and pass it.
        self.assertEqual(title_tag("[v35]feat: x"), "v35")

    def test_ignores_other_brackets_and_later_tags(self):
        self.assertIsNone(title_tag("[WIP] feat: x"))
        self.assertIsNone(title_tag("feat: [v36] x"))
        self.assertIsNone(title_tag("[v36x] feat: x"))


class DerivedTag(unittest.TestCase):
    def test_release_branches(self):
        self.assertEqual(derived_tag("kl/feature", "draft/v0.36.0"), "v36")
        self.assertEqual(derived_tag("kl/feature", "release/v0.33.0-atomic-interop"), "v33")
        self.assertEqual(derived_tag("kl/feature", "draft-v34-era-only"), "v34-era")

    def test_head_wins_for_release_merges(self):
        self.assertEqual(derived_tag("draft/v0.35.0", "main"), "v35")
        self.assertEqual(derived_tag("draft/v0.35.0", "draft/v0.34.0"), "v35")

    def test_main_and_feature_branches_say_nothing(self):
        self.assertIsNone(derived_tag("kl/feature", "main"))


class Conflict(unittest.TestCase):
    def test_same_later_or_infra_is_fine(self):
        self.assertIsNone(conflict("v36", "v36"))
        self.assertIsNone(conflict("v37", "v36"))
        self.assertIsNone(conflict("infra", "v36"))
        self.assertIsNone(conflict("v35", None))

    def test_earlier_or_other_flavour_conflicts(self):
        self.assertIn("[v35]", conflict("v35", "v36"))
        self.assertIn("[v36-era]", conflict("v36-era", "v36"))
        self.assertIn("[v36]", conflict("v36", "v34-era"))


class TitleCheck(unittest.TestCase):
    """pr_release_tag.main on a pull_request_target event. set_title is replaced so no PR on GitHub is renamed."""

    def run_check(self, _title, _head, _base):
        event = {"pull_request": {"title": _title, "head": {"ref": _head}, "base": {"ref": _base},
                                  "url": "https://api.github.com/repos/o/r/pulls/1"}}
        with tempfile.NamedTemporaryFile("w", suffix=".json", delete=False) as f:
            json.dump(event, f)
        self.addCleanup(os.unlink, f.name)
        out = io.StringIO()
        with mock.patch.object(pr_release_tag, "set_title") as set_title, contextlib.redirect_stdout(out):
            try:
                pr_release_tag.main([f.name])
                code = 0
            except SystemExit as e:
                code = e.code
        return code, out.getvalue(), set_title

    def test_tags_an_untagged_title_from_the_base(self):
        code, _, set_title = self.run_check("feat: x", "kl/f", "draft/v0.36.0")
        self.assertEqual(code, 0)
        set_title.assert_called_once()
        self.assertEqual(set_title.call_args.args[1], "[v36] feat: x")

    def test_fails_an_untagged_title_on_main(self):
        code, out, set_title = self.run_check("feat: x", "kl/f", "main")
        self.assertEqual(code, 1)
        self.assertIn("::error", out)
        set_title.assert_not_called()

    def test_fails_an_earlier_release(self):
        code, out, set_title = self.run_check("[v35] feat: x", "kl/f", "draft/v0.36.0")
        self.assertEqual(code, 1)
        self.assertIn("the title says [v35], but the branches say [v36]", out)
        set_title.assert_not_called()

    def test_fails_an_earlier_release_with_no_space_after_it(self):
        code, _, set_title = self.run_check("[v35]feat: x", "kl/f", "draft/v0.36.0")
        self.assertEqual(code, 1)
        set_title.assert_not_called()

    def test_passes_a_later_release_and_infra(self):
        for title in ("[v37] feat: x", "[infra] ci: x"):
            code, _, set_title = self.run_check(title, "kl/f", "draft/v0.36.0")
            self.assertEqual(code, 0, title)
            set_title.assert_not_called()


if __name__ == "__main__":
    unittest.main()
