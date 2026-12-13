"""Tests for watch_pr_comments.py."""

from __future__ import annotations

import contextlib
import io
import json
import subprocess
import tempfile
import unittest
from pathlib import Path

import watch_pr_comments

_SINCE = "2026-01-01T00:00:00Z"


def _item(item_id, login, at="2026-01-02T00:00:00Z", body="Please fix.", **extra):
    return {
        "id": item_id,
        "user": {"login": login},
        "created_at": at,
        "body": body,
        "html_url": f"https://example.com/{item_id}",
        **extra,
    }


class SelectNewTest(unittest.TestCase):
    def _ids(self, items, seen=frozenset()):
        found = watch_pr_comments.select_new(1, items, _SINCE, {"me"}, set(seen))
        return [item["id"] for item in found]

    def test_skips_old_own_seen_and_empty(self) -> None:
        items = [
            ("comment", _item(1, "bob")),
            ("comment", _item(2, "bob", at="2025-12-31T00:00:00Z")),
            ("comment", _item(3, "me")),
            ("comment", _item(4, "bob", body=" ")),
            ("comment", _item(5, "bob")),
        ]

        self.assertEqual(self._ids(items, seen={5}), [1])

    def test_skips_coderabbit_status_but_not_thread_replies(self) -> None:
        reply = "<!-- This is an auto-generated reply by CodeRabbit --> Agreed."
        items = [
            ("comment", _item(1, "coderabbitai[bot]", body=reply)),
            ("review_comment", _item(2, "coderabbitai[bot]", body=reply)),
            (
                "comment",
                _item(3, "coderabbitai[bot]", body="<!-- walkthrough_start -->"),
            ),
        ]

        self.assertEqual(self._ids(items), [2])

    def test_review_uses_submitted_at(self) -> None:
        review = _item(1, "bob", at=None)
        review["submitted_at"] = "2026-01-03T00:00:00Z"

        found = watch_pr_comments.select_new(
            1, [("review", review)], _SINCE, set(), set()
        )

        self.assertEqual(found[0]["at"], "2026-01-03T00:00:00Z")
        self.assertEqual(found[0]["kind"], "review")


class WatchTest(unittest.TestCase):
    def setUp(self) -> None:
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.state = Path(tmp.name) / "seen.json"
        self.now = 0.0

    def _clock(self) -> float:
        return self.now

    def _sleep(self, seconds: float) -> None:
        self.now += seconds

    def _watch(self, fetch, deadline=1000.0):
        out = io.StringIO()
        with contextlib.redirect_stdout(out), contextlib.redirect_stderr(io.StringIO()):
            code = watch_pr_comments.watch(
                {7: "me"},
                fetch,
                _SINCE,
                set(),
                self.state,
                deadline,
                300,
                clock=self._clock,
                sleep=self._sleep,
            )
        lines = [json.loads(line) for line in out.getvalue().splitlines()]
        return code, lines

    def test_reports_first_batch_and_saves_state(self) -> None:
        polls = []

        def fetch(number):
            polls.append(number)
            if len(polls) < 2:
                return []
            return [("review_comment", _item(11, "bob", path="a.py", line=3))]

        code, lines = self._watch(fetch)

        self.assertEqual(code, 0)
        self.assertEqual(len(polls), 2)
        self.assertEqual(
            [(x["pr"], x["id"], x["path"], x["line"]) for x in lines],
            [(7, 11, "a.py", 3)],
        )
        self.assertEqual(json.loads(self.state.read_text()), [11])

    def test_does_not_repeat_reported_items(self) -> None:
        self.state.write_text("[11]")

        code, lines = self._watch(
            lambda number: [("comment", _item(11, "bob"))], deadline=900.0
        )

        self.assertEqual(code, 3)
        self.assertEqual(lines, [])

    def test_retries_after_gh_errors(self) -> None:
        calls = []

        def fetch(number):
            calls.append(number)
            if len(calls) == 1:
                raise subprocess.CalledProcessError(1, ["gh"], "", "HTTP 502")
            return [("comment", _item(12, "bob"))]

        code, lines = self._watch(fetch)

        self.assertEqual(code, 0)
        self.assertEqual([x["id"] for x in lines], [12])


class MainTest(unittest.TestCase):
    def test_requires_prs_or_author(self) -> None:
        with contextlib.redirect_stderr(io.StringIO()), self.assertRaises(SystemExit):
            watch_pr_comments.main(["--repo", "o/r"])

    def test_rejects_bad_login(self) -> None:
        with self.assertRaises(ValueError):
            watch_pr_comments.validate_login("-x")


if __name__ == "__main__":
    unittest.main()
