"""Tests for ready_for_review.py with a fake `gh`."""

from __future__ import annotations

import contextlib
import io
import json
import subprocess
import unittest
from collections.abc import Sequence

import ready_for_review

_START = 1_800_000_000.0  # 2027-01-15T08:00:00Z


def _done(stdout: object = "", code: int = 0) -> subprocess.CompletedProcess:
    if not isinstance(stdout, str):
        stdout = json.dumps(stdout)
    return subprocess.CompletedProcess([], code, stdout, "")


class FakeGitHub:
    """Answers the commands of the script from scripted state."""

    def __init__(self) -> None:
        self.now = _START
        self.heads = ["abc"]
        self.draft = True
        # Lists of checks returned by consecutive `gh pr checks` calls.
        self.checks = [[{"name": "ci", "bucket": "pass", "link": "l"}]]
        self.reviews = []
        # Epoch seconds at which CodeRabbit submits its review, if ever.
        self.review_at: float | None = None
        self.findings = []
        self.commands = []

    def clock(self) -> float:
        return self.now

    def sleep(self, seconds: float) -> None:
        self.now += seconds
        if (
            self.review_at is not None
            and self.now >= self.review_at
            and not self.reviews
        ):
            self.reviews.append(
                {
                    "user": {"login": "coderabbitai[bot]"},
                    "submitted_at": "2027-01-15T09:00:00Z",
                }
            )

    def run(self, args: Sequence[str]) -> subprocess.CompletedProcess:
        args = list(args)
        self.commands.append(args)
        if args[0].endswith("list_findings.py"):
            return _done("".join(json.dumps(f) + "\n" for f in self.findings))
        command = args[1:3]
        if command == ["pr", "view"]:
            head = self.heads[0] if len(self.heads) == 1 else self.heads.pop(0)
            return _done({"headRefOid": head, "isDraft": self.draft})
        if command == ["pr", "checks"]:
            checks = self.checks[0] if len(self.checks) == 1 else self.checks.pop(0)
            return _done(checks if checks else "", 8 if not checks else 0)
        if command == ["pr", "ready"]:
            self.draft = False
            return _done()
        if command == ["pr", "edit"]:
            return _done()
        if args[1] == "api" and args[2].endswith("/reviews?per_page=100"):
            return _done(self.reviews)
        if args[1] == "api" and args[2].endswith("/comments?per_page=100"):
            return _done([])
        raise AssertionError(f"unexpected command {args}")

    def ran(self, *prefix: str) -> bool:
        return any(c[1 : 1 + len(prefix)] == list(prefix) for c in self.commands)


class ReadyForReviewTest(unittest.TestCase):
    def setUp(self) -> None:
        self.gh = FakeGitHub()

    def _main(self, assign=None, timeout=3600.0):
        waiter = ready_for_review.ReadyForReview(
            "o/r",
            5,
            _START + timeout,
            interval=60,
            settle=120,
            runner=self.gh.run,
            clock=self.gh.clock,
            sleep=self.gh.sleep,
        )
        out = io.StringIO()
        with contextlib.redirect_stdout(out), contextlib.redirect_stderr(io.StringIO()):
            code = waiter.main(assign)
        return code, out.getvalue()

    def test_waits_for_registered_checks_then_marks_ready(self) -> None:
        pending = [{"name": "ci", "bucket": "pending", "link": "l"}]
        passed = [{"name": "ci", "bucket": "pass", "link": "l"}]
        self.gh.checks = [[], pending, passed]
        self.gh.review_at = _START + 600

        code, out = self._main(assign="reviewer")

        self.assertEqual(code, 0)
        self.assertIn("#5: abc green", out)
        self.assertIn("#5: marked ready", out)
        self.assertIn("#5: 0 open findings", out)
        self.assertTrue(self.gh.ran("pr", "edit"))
        self.assertEqual(self.gh.commands[-1][-2:], ["--add-reviewer", "reviewer"])

    def test_failed_check_stops(self) -> None:
        self.gh.checks = [[{"name": "lint", "bucket": "fail", "link": "l"}]]

        code, out = self._main()

        self.assertEqual(code, 1)
        self.assertIn("#5: abc failed: lint", out)
        self.assertFalse(self.gh.ran("pr", "ready"))

    def test_new_head_restarts_the_wait(self) -> None:
        self.gh.heads = ["abc", "def", "def"]
        self.gh.draft = False

        code, out = self._main()

        self.assertEqual(code, 0)
        self.assertIn("#5: def green", out)

    def test_findings_block_the_assignment(self) -> None:
        self.gh.draft = False
        self.gh.findings = [
            {
                "kind": "review_body",
                "path": "a.bzl",
                "line": "3",
                "title": "Use one type.",
                "url": "https://example.com/r",
            }
        ]

        code, out = self._main(assign="reviewer")

        self.assertEqual(code, 0)
        self.assertIn("#5: 1 open findings", out)
        self.assertIn("  review_body a.bzl:3 Use one type.", out)
        self.assertFalse(self.gh.ran("pr", "edit"))
        self.assertFalse(self.gh.ran("pr", "ready"))

    def test_timeout_without_review(self) -> None:
        code, out = self._main(timeout=900)

        self.assertEqual(code, 3)
        self.assertIn("#5: marked ready", out)
        self.assertIn("#5: timed out", out)

    def test_rejects_bad_login(self) -> None:
        with self.assertRaises(ValueError):
            ready_for_review.validate_login("coderabbitai[bot]")


if __name__ == "__main__":
    unittest.main()
