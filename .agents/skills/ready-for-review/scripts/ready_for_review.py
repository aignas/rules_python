#!/usr/bin/env python3
"""Mark a draft pull request ready once CI is green and report the review.

Usage:
  ready_for_review.py --repo OWNER/NAME [--timeout SECONDS] \\
      [--assign LOGIN] PR

Steps:

1. Wait until the checks of the PR head are registered and none is pending.
   A new push restarts the wait for the new head.
2. Stop with exit code 1 when a check failed.
3. Mark the PR ready for review.
4. Wait for the CodeRabbit review of the ready PR.
5. Print the open findings with
   `.agents/skills/address-review-findings/scripts/list_findings.py`,
   including the findings in the review body.
6. With `--assign`, request a review from that login only when there are no
   findings.

A PR that is already ready skips steps 3 and 4. The script exits 3 at the
timeout.
"""

from __future__ import annotations

import argparse
import json
import re
import subprocess
import sys
import time
from collections.abc import Callable, Sequence
from datetime import datetime, timezone
from pathlib import Path

_REPO_SLUG_RE = re.compile(r"^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+\Z")
_LOGIN_RE = re.compile(r"^[A-Za-z0-9][A-Za-z0-9-]*\Z")
_CODERABBIT = "coderabbitai[bot]"
_FAILED_EXIT_CODE = 1
_TIMEOUT_EXIT_CODE = 3
_LIST_FINDINGS = (
    Path(__file__).resolve().parents[2]
    / "address-review-findings"
    / "scripts"
    / "list_findings.py"
)

Runner = Callable[[Sequence[str]], subprocess.CompletedProcess]


class Timeout(Exception):
    """The deadline passed."""


def validate_repo_slug(repo: str) -> str:
    """Validates an `owner/name` repository slug.

    Args:
        repo: Repository slug in `owner/name` format.

    Returns:
        The validated slug.

    Raises:
        ValueError: The slug is malformed.
    """
    owner, _, name = repo.partition("/")
    if (
        not _REPO_SLUG_RE.match(repo)
        or owner in {".", ".."}
        or name in {".", ".."}
        or owner.startswith("-")
        or name.startswith("-")
    ):
        raise ValueError(f"Invalid repository slug: {repo!r}")
    return repo


def validate_login(login: str) -> str:
    """Validates a GitHub user login.

    Args:
        login: GitHub user login.

    Returns:
        The validated login.

    Raises:
        ValueError: The login is malformed.
    """
    if not _LOGIN_RE.match(login):
        raise ValueError(f"Invalid login: {login!r}")
    return login


def run(args: Sequence[str]) -> subprocess.CompletedProcess:
    """Runs a command and captures its output without checking the exit code."""
    return subprocess.run(list(args), capture_output=True, text=True, check=False)


def _checked(result: subprocess.CompletedProcess) -> str:
    if result.returncode != 0:
        error = subprocess.CalledProcessError(
            result.returncode, result.args, result.stdout, result.stderr
        )
        error.add_note(
            "==================== STDERR BEGIN ====================\n"
            f"{result.stderr}"
            "==================== STDERR END ===================="
        )
        raise error
    return result.stdout


class ReadyForReview:
    """Waits for CI, marks a PR ready, and waits for the CodeRabbit review."""

    def __init__(
        self,
        repo: str,
        number: int,
        deadline: float,
        interval: float,
        settle: float,
        runner: Runner = run,
        clock: Callable[[], float] = time.time,
        sleep: Callable[[float], None] = time.sleep,
    ) -> None:
        """Initializes the waiter.

        Args:
            repo: Repository slug in `owner/name` format.
            number: PR number.
            deadline: Epoch seconds to give up at.
            interval: Seconds between polls.
            settle: Seconds to let checks register after a push and to let
                CodeRabbit finish posting.
            runner: Runs a command; refer to `run`.
            clock: Returns the current epoch seconds.
            sleep: Sleeps for the given seconds.
        """
        self.repo = repo
        self.number = number
        self.deadline = deadline
        self.interval = interval
        self.settle = settle
        self.runner = runner
        self.clock = clock
        self.sleep = sleep

    def _wait(self, seconds: float) -> None:
        if self.clock() + seconds > self.deadline:
            raise Timeout()
        self.sleep(seconds)

    def _gh(self, *args: str) -> str:
        return _checked(self.runner(["gh", *args]))

    def pr_state(self) -> tuple[str, bool]:
        """Returns the head SHA of the PR and whether it is a draft."""
        data = json.loads(
            self._gh(
                "pr",
                "view",
                str(self.number),
                "--repo",
                self.repo,
                "--json",
                "headRefOid,isDraft",
            )
        )
        return data["headRefOid"], data["isDraft"]

    def checks(self) -> list[dict]:
        """Returns the checks of the PR head.

        `gh pr checks` exits non-zero while checks are pending or failed, and
        when none are registered yet; the JSON output tells them apart.
        """
        result = self.runner(
            [
                "gh",
                "pr",
                "checks",
                str(self.number),
                "--repo",
                self.repo,
                "--json",
                "name,bucket,link",
            ]
        )
        if not result.stdout.strip():
            return []
        return json.loads(result.stdout)

    def wait_for_checks(self) -> tuple[str, list[dict]]:
        """Waits until the checks of the PR head are registered and done.

        Returns:
            The head SHA and its failed checks.

        Raises:
            Timeout: The deadline passed.
        """
        head, _ = self.pr_state()
        self._wait(self.settle)
        while True:
            checks = self.checks()
            current, _ = self.pr_state()
            if current != head:
                print(f"#{self.number}: new head {current}", file=sys.stderr)
                head = current
                self._wait(self.settle)
                continue
            pending = [c for c in checks if c["bucket"] == "pending"]
            if checks and not pending:
                failed = [c for c in checks if c["bucket"] in ("fail", "cancel")]
                return head, failed
            self._wait(self.interval)

    def _coderabbit_posted(self, since: str) -> bool:
        reviews = json.loads(
            self._gh(
                "api",
                f"repos/{self.repo}/pulls/{self.number}/reviews?per_page=100",
            )
        )
        for review in reviews:
            if (
                review["user"]["login"] == _CODERABBIT
                and (review.get("submitted_at") or "") >= since
            ):
                return True
        comments = json.loads(
            self._gh(
                "api",
                f"repos/{self.repo}/issues/{self.number}/comments?per_page=100",
            )
        )
        for comment in comments:
            if (
                comment["user"]["login"] == _CODERABBIT
                and comment["updated_at"] >= since
            ):
                return True
        return False

    def wait_for_review(self, since: str) -> None:
        """Waits for a CodeRabbit review or comment posted at or after `since`.

        Raises:
            Timeout: The deadline passed.
        """
        while not self._coderabbit_posted(since):
            self._wait(self.interval)
        # CodeRabbit posts the inline comments and the review body in turn.
        self._wait(self.settle)

    def findings(self) -> list[dict]:
        """Returns the open findings as listed by `list_findings.py --json`."""
        out = _checked(
            self.runner(
                [
                    str(_LIST_FINDINGS),
                    "--repo",
                    self.repo,
                    "--json",
                    str(self.number),
                ]
            )
        )
        return [json.loads(line) for line in out.splitlines() if line]

    def main(self, assign: str | None) -> int:
        """Runs all steps and prints the progress.

        Args:
            assign: Login to request a review from when there are no findings.

        Returns:
            The exit code of the script.
        """
        try:
            head, failed = self.wait_for_checks()
            if failed:
                names = ", ".join(c["name"] for c in failed)
                print(f"#{self.number}: {head} failed: {names}")
                return _FAILED_EXIT_CODE
            print(f"#{self.number}: {head} green")
            _, draft = self.pr_state()
            if draft:
                since = datetime.fromtimestamp(self.clock(), timezone.utc).strftime(
                    "%Y-%m-%dT%H:%M:%SZ"
                )
                self._gh("pr", "ready", str(self.number), "--repo", self.repo)
                print(f"#{self.number}: marked ready")
                self.wait_for_review(since)
                print(f"#{self.number}: CodeRabbit reviewed")
        except Timeout:
            print(f"#{self.number}: timed out")
            return _TIMEOUT_EXIT_CODE
        findings = self.findings()
        print(f"#{self.number}: {len(findings)} open findings")
        for finding in findings:
            where = finding["path"] or ""
            if where and finding["line"]:
                where += f":{finding['line']}"
            print(
                f"  {finding['kind']} {where} {finding['title']}\n    {finding['url']}"
            )
        if assign and not findings:
            self._gh(
                "pr",
                "edit",
                str(self.number),
                "--repo",
                self.repo,
                "--add-reviewer",
                assign,
            )
            print(f"#{self.number}: requested a review from {assign}")
        return 0


def main(argv: Sequence[str] | None = None) -> int:
    """Runs the CLI."""
    parser = argparse.ArgumentParser(
        description=__doc__.split("\n\n")[0],
        formatter_class=argparse.ArgumentDefaultsHelpFormatter,
    )
    parser.add_argument("pr", type=int, help="PR number")
    parser.add_argument(
        "--repo", required=True, type=validate_repo_slug, help="Owner/repo slug"
    )
    parser.add_argument(
        "--assign",
        type=validate_login,
        help="Request a review from this login when there are no findings",
    )
    parser.add_argument(
        "--timeout", type=float, default=4 * 3600, help="Seconds to wait"
    )
    parser.add_argument(
        "--interval", type=float, default=120, help="Seconds between polls"
    )
    parser.add_argument(
        "--settle",
        type=float,
        default=120,
        help="Seconds for checks to register and for CodeRabbit to finish posting",
    )
    args = parser.parse_args(argv)
    waiter = ReadyForReview(
        args.repo,
        args.pr,
        time.time() + args.timeout,
        args.interval,
        args.settle,
    )
    return waiter.main(args.assign)


if __name__ == "__main__":
    sys.exit(main())
