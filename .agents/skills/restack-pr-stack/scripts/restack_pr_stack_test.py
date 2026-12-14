"""Tests for restack_pr_stack.py against real temporary Git repositories."""

from __future__ import annotations

import os
import tempfile
import unittest
from pathlib import Path
from unittest import mock

import restack_pr_stack
from restack_pr_stack import RestackError, StackEntry, git

_GIT_ENV = {
    "GIT_AUTHOR_NAME": "Test",
    "GIT_AUTHOR_EMAIL": "test@example.com",
    "GIT_COMMITTER_NAME": "Test",
    "GIT_COMMITTER_EMAIL": "test@example.com",
    "GIT_CONFIG_GLOBAL": os.devnull,
    "GIT_CONFIG_NOSYSTEM": "1",
}


class RestackTest(unittest.TestCase):
    def setUp(self) -> None:
        patcher = mock.patch.dict(os.environ, _GIT_ENV)
        patcher.start()
        self.addCleanup(patcher.stop)
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.repo = Path(tmp.name) / "repo"
        self.worktrees = Path(tmp.name) / "worktrees"
        self.repo.mkdir()
        git(self.repo, "init", "--quiet", "--initial-branch=main")
        self._commit(
            {
                "a.txt": "a\n",
                "BUILD.bazel": "",
                "shared.txt": "base\n",
                "pkg/BUILD.bazel": "",
                "pkg/lib.py": "lib\n",
            }
        )

    def _commit(self, files: dict[str, str | None], branch: str = "main") -> str:
        current = git(self.repo, "symbolic-ref", "--short", "HEAD").stdout.strip()
        if current != branch:
            git(self.repo, "checkout", "--quiet", branch)
        for path, content in files.items():
            full = self.repo / path
            if content is None:
                git(self.repo, "rm", "--quiet", "--", path)
                continue
            full.parent.mkdir(parents=True, exist_ok=True)
            full.write_text(content)
            git(self.repo, "add", "--", path)
        git(self.repo, "commit", "--quiet", "--message", "change")
        return git(self.repo, "rev-parse", "HEAD").stdout.strip()

    def _branch(self, name: str, start: str) -> None:
        git(self.repo, "branch", name, start)

    def _entry(self, number: int, branch: str) -> StackEntry:
        head = git(self.repo, "rev-parse", branch).stdout.strip()
        return StackEntry(number=number, branch=branch, owner="me", old_head=head)

    def _diff(self, old: str, new: str) -> set[str]:
        return restack_pr_stack.diff_names(self.repo, old, new)

    def test_takes_parent_side_after_squash_merge(self) -> None:
        base = git(self.repo, "rev-parse", "HEAD").stdout.strip()
        self._branch("parent", base)
        parent_head = self._commit(
            {"shared.txt": "parent\n", "p.txt": "p\n"}, branch="parent"
        )
        self._branch("child", parent_head)
        self._commit({"c.txt": "c\n", "pkg/lib.py": "child\n"}, branch="child")
        # The parent lands squashed and with a review change.
        onto = self._commit({"shared.txt": "parent reviewed\n", "p.txt": "p\n"})
        entry = self._entry(2, "child")

        results = restack_pr_stack.restack(
            self.repo, self.worktrees, [entry], parent_head, "main"
        )

        result = results[0]
        self.assertEqual(result.own_files, ("c.txt", "pkg/lib.py"))
        self.assertIn("shared.txt", result.took_parent)
        self.assertEqual(self._diff(onto, result.new_head), {"c.txt", "pkg/lib.py"})
        self.assertFalse((self.worktrees / "restack-2").exists())

    def test_stops_on_own_file_conflict(self) -> None:
        base = git(self.repo, "rev-parse", "HEAD").stdout.strip()
        self._branch("child", base)
        self._commit({"a.txt": "child\n"}, branch="child")
        self._commit({"a.txt": "main\n"})
        entry = self._entry(1, "child")

        with self.assertRaisesRegex(RestackError, r"#1: own files conflict .*a\.txt"):
            restack_pr_stack.restack(self.repo, self.worktrees, [entry], base, "main")
        self.assertTrue((self.worktrees / "restack-1").is_dir())

    def test_stop_keeps_the_restacked_children(self) -> None:
        base = git(self.repo, "rev-parse", "HEAD").stdout.strip()
        self._branch("one", base)
        one = self._commit({"one.txt": "1\n"}, branch="one")
        self._branch("two", one)
        self._commit({"a.txt": "two\n"}, branch="two")
        self._commit({"a.txt": "main\n"})
        entries = [self._entry(1, "one"), self._entry(2, "two")]

        with self.assertRaisesRegex(RestackError, r"#2: own files conflict") as ctx:
            restack_pr_stack.restack(self.repo, self.worktrees, entries, base, "main")

        self.assertEqual([r.entry.number for r in ctx.exception.results], [1])

    def test_restacks_each_child_on_the_new_parent(self) -> None:
        base = git(self.repo, "rev-parse", "HEAD").stdout.strip()
        self._branch("one", base)
        one = self._commit({"one.txt": "1\n"}, branch="one")
        self._branch("two", one)
        self._commit({"two.txt": "2\n", "pkg/lib.py": "two\n"}, branch="two")
        onto = self._commit({"main.txt": "m\n"})
        entries = [self._entry(1, "one"), self._entry(2, "two")]

        results = restack_pr_stack.restack(
            self.repo, self.worktrees, entries, base, "main"
        )

        self.assertEqual(self._diff(onto, results[0].new_head), {"one.txt"})
        self.assertEqual(
            self._diff(results[0].new_head, results[1].new_head),
            {"two.txt", "pkg/lib.py"},
        )
        self.assertEqual(results[1].own_files, ("pkg/lib.py", "two.txt"))
        messages = [
            git(self.repo, "log", "-1", "--format=%s", r.new_head).stdout.strip()
            for r in results
        ]
        self.assertEqual(messages, ["Merge main into one", "Merge one into two"])

    def test_keeps_head_when_up_to_date(self) -> None:
        base = git(self.repo, "rev-parse", "HEAD").stdout.strip()
        self._branch("child", base)
        self._commit({"c.txt": "c\n"}, branch="child")
        entry = self._entry(1, "child")

        results = restack_pr_stack.restack(
            self.repo, self.worktrees, [entry], base, "main"
        )

        self.assertEqual(results[0].new_head, entry.old_head)

    def test_packages(self) -> None:
        head = git(self.repo, "rev-parse", "HEAD").stdout.strip()

        packages = restack_pr_stack.test_packages(
            self.repo, head, ["pkg/lib.py", "pkg/sub/x.py", "a.txt"]
        )

        self.assertEqual(packages, ["//:all", "//pkg/..."])

    def test_rejects_bad_refs(self) -> None:
        for ref in ("--upload-pack=x", "a..b", "a b"):
            with self.subTest(ref=ref), self.assertRaises(ValueError):
                restack_pr_stack.validate_ref(ref)
        with self.assertRaises(ValueError):
            restack_pr_stack.validate_repo_slug("../x")


if __name__ == "__main__":
    unittest.main()
