#!/usr/bin/env python3
"""Wait for new comments, review comments, and reviews on pull requests.

Usage:
  watch_pr_comments.py --repo OWNER/NAME [--since ISO] [--timeout SECONDS] \\
      [--state-file PATH] PR [PR...]
  watch_pr_comments.py --repo OWNER/NAME --author LOGIN [...]

Polls the PRs every `--interval` seconds. Without PR numbers, it watches the
open PRs of `--author`. It reports the items created after `--since` (default:
start time) by anyone but the PR author and `--ignore-user`:

* `review_comment`: an inline review comment or thread reply;
* `review`: a review with a body;
* `comment`: a PR comment, except CodeRabbit summary and status comments.

It prints the new items as JSON lines and exits 0 after the first poll that
finds any. It exits 3 at the timeout. The state file keeps the IDs of the
reported items, so that a rerun does not report them again.
"""

from __future__ import annotations

import argparse
import json
import re
import subprocess
import sys
import time
from collections.abc import Callable, Iterable, Sequence
from datetime import datetime, timezone
from pathlib import Path

_REPO_SLUG_RE = re.compile(r"^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+\Z")
_LOGIN_RE = re.compile(r"^[A-Za-z0-9][A-Za-z0-9-]*(\[bot\])?\Z")
_TIMEOUT_EXIT_CODE = 3
_BODY_LIMIT = 600

# Markers of CodeRabbit summary and status comments and reviews.
_SKIP_MARKERS = (
    "<!-- This is an auto-generated comment: summarize by coderabbit",
    "<!-- walkthrough_start -->",
    "<!-- This is an auto-generated reply by CodeRabbit -->",
    "review_stack_entry_start",
    "Actions performed",
    "rate limited by coderabbit",
    "Review triggered",
    "paused automatic reviews",
)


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
    """Validates a GitHub login.

    Args:
        login: GitHub user or bot login.

    Returns:
        The validated login.

    Raises:
        ValueError: The login is malformed.
    """
    if not _LOGIN_RE.match(login):
        raise ValueError(f"Invalid login: {login!r}")
    return login


def gh_json(args: Sequence[str]) -> object:
    """Runs `gh` and parses its JSON output.

    Raises:
        subprocess.CalledProcessError: `gh` failed.
    """
    result = subprocess.run(["gh", *args], capture_output=True, text=True, check=True)
    return json.loads(result.stdout or "null")


def api_pages(path: str) -> list[dict]:
    """Returns all items of a paginated REST list endpoint."""
    pages = gh_json(["api", "--paginate", "--slurp", path])
    items = []
    for page in pages:
        items.extend(page)
    return items


def list_prs(repo: str, numbers: Sequence[int], author: str | None) -> dict[int, str]:
    """Returns the PRs to watch with the login of their authors.

    Args:
        repo: Repository slug in `owner/name` format.
        numbers: PR numbers; when empty, the open PRs of `author`.
        author: Author login whose open PRs to watch.

    Returns:
        A mapping from PR number to author login.
    """
    if numbers:
        prs = {}
        for number in numbers:
            data = gh_json(
                ["pr", "view", str(number), "--repo", repo, "--json", "author"]
            )
            prs[number] = data["author"]["login"]
        return prs
    data = gh_json(
        [
            "pr",
            "list",
            "--repo",
            repo,
            "--author",
            author,
            "--state",
            "open",
            "--limit",
            "200",
            "--json",
            "number",
        ]
    )
    return {pr["number"]: author for pr in data}


def fetch_items(repo: str, number: int) -> list[tuple[str, dict]]:
    """Returns the comments, review comments, and reviews of a PR."""
    items = []
    for kind, path in (
        ("review_comment", f"repos/{repo}/pulls/{number}/comments"),
        ("review", f"repos/{repo}/pulls/{number}/reviews"),
        ("comment", f"repos/{repo}/issues/{number}/comments"),
    ):
        for item in api_pages(path):
            items.append((kind, item))
    return items


def select_new(
    number: int,
    items: Iterable[tuple[str, dict]],
    since: str,
    ignore: set[str],
    seen: set[int],
) -> list[dict]:
    """Selects the items to report.

    Args:
        number: PR number.
        items: `(kind, item)` pairs from the GitHub REST API.
        since: ISO 8601 time; older items are skipped.
        ignore: Logins whose items are skipped.
        seen: IDs of items reported before.

    Returns:
        The items to report, as JSON-ready dicts.
    """
    found = []
    for kind, item in items:
        login = (item.get("user") or {}).get("login", "")
        at = item.get("submitted_at") or item.get("created_at") or ""
        body = item.get("body") or ""
        if item["id"] in seen or login in ignore or at <= since or not body.strip():
            continue
        if kind != "review_comment" and any(m in body for m in _SKIP_MARKERS):
            continue
        found.append(
            {
                "pr": number,
                "kind": kind,
                "id": item["id"],
                "user": login,
                "at": at,
                "path": item.get("path"),
                "line": item.get("line"),
                "in_reply_to": item.get("in_reply_to_id"),
                "url": item.get("html_url"),
                "body": body[:_BODY_LIMIT],
            }
        )
    return found


def load_seen(state_file: Path | None) -> set[int]:
    """Reads the reported IDs from the state file."""
    if state_file is None or not state_file.exists():
        return set()
    return set(json.loads(state_file.read_text()))


def save_seen(state_file: Path | None, seen: set[int]) -> None:
    """Writes the reported IDs to the state file."""
    if state_file is not None:
        state_file.write_text(json.dumps(sorted(seen)))


def watch(
    prs: dict[int, str],
    fetch: Callable[[int], list[tuple[str, dict]]],
    since: str,
    ignore: set[str],
    state_file: Path | None,
    deadline: float,
    interval: float,
    clock: Callable[[], float] = time.time,
    sleep: Callable[[float], None] = time.sleep,
) -> int:
    """Polls `prs` until new items appear or the deadline passes.

    Args:
        prs: Mapping from PR number to author login.
        fetch: Returns the `(kind, item)` pairs of a PR.
        since: ISO 8601 time; older items are skipped.
        ignore: Logins to skip besides the PR authors.
        state_file: File with the IDs reported before.
        deadline: Epoch seconds to give up at.
        interval: Seconds between polls.
        clock: Returns the current epoch seconds.
        sleep: Sleeps for the given seconds.

    Returns:
        0 after printing new items, 3 at the deadline.
    """
    seen = load_seen(state_file)
    while clock() < deadline:
        new = []
        for number, author in prs.items():
            try:
                items = fetch(number)
            except subprocess.CalledProcessError as e:
                # Network and API errors are transient; retry on the next poll.
                print(f"#{number}: gh failed: {e.stderr}", file=sys.stderr)
                continue
            new.extend(select_new(number, items, since, ignore | {author}, seen))
        if new:
            for item in new:
                print(json.dumps(item))
            save_seen(state_file, seen | {item["id"] for item in new})
            return 0
        sleep(max(0.0, min(interval, deadline - clock())))
    return _TIMEOUT_EXIT_CODE


def main(argv: Sequence[str] | None = None) -> int:
    """Runs the CLI."""
    parser = argparse.ArgumentParser(
        description=__doc__.split("\n\n")[0],
        formatter_class=argparse.ArgumentDefaultsHelpFormatter,
    )
    parser.add_argument("prs", type=int, nargs="*", help="PR numbers to watch")
    parser.add_argument(
        "--repo", required=True, type=validate_repo_slug, help="Owner/repo slug"
    )
    parser.add_argument(
        "--author", type=validate_login, help="Watch the open PRs of this login"
    )
    parser.add_argument(
        "--ignore-user",
        action="append",
        default=[],
        type=validate_login,
        help="Login to skip besides the PR author; repeatable",
    )
    parser.add_argument(
        "--since",
        default=datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"),
        help="Report items created after this ISO 8601 UTC time",
    )
    parser.add_argument("--timeout", type=float, default=3600, help="Seconds to wait")
    parser.add_argument(
        "--interval", type=float, default=300, help="Seconds between polls"
    )
    parser.add_argument("--state-file", type=Path, help="JSON file of reported IDs")
    args = parser.parse_args(argv)
    if not args.prs and not args.author:
        parser.error("pass PR numbers or --author")
    prs = list_prs(args.repo, args.prs, args.author)
    return watch(
        prs,
        lambda number: fetch_items(args.repo, number),
        args.since,
        set(args.ignore_user),
        args.state_file,
        time.time() + args.timeout,
        args.interval,
    )


if __name__ == "__main__":
    sys.exit(main())
