#!/usr/bin/env python3
"""List the open review findings of pull requests.

Usage:
  list_findings.py --repo OWNER/NAME [--author LOGIN] [--all] [--json] PR...

A finding is one of:

* `thread`: an unresolved inline review thread whose last comment is not by
  the author;
* `review_body`: a CodeRabbit finding posted in the review body instead of
  inline, e.g. under "Additional findings" or "Outside diff range comments";
* `review`: a review by someone else with a body;
* `comment`: a PR comment by someone else, except CodeRabbit status comments.

Review and comment findings count only when posted after the last activity of
the author: a commit, comment, review, or thread reply. `--all` lists them
regardless. The author defaults to the PR author.

The text output prints `#<PR>: <count>` and one entry per finding. `--json`
prints one JSON object per finding instead.
"""

from __future__ import annotations

import argparse
import dataclasses
import json
import re
import subprocess
import sys
import time
from collections.abc import Sequence

_REPO_SLUG_RE = re.compile(r"^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+\Z")

_QUERY = """
query($owner:String!,$name:String!,$num:Int!){
  repository(owner:$owner,name:$name){
    pullRequest(number:$num){
      author{login}
      reviewThreads(first:100){nodes{isResolved isOutdated path line
        comments(last:20){nodes{author{login} createdAt body url}}}}
      reviews(last:50){nodes{author{login} state submittedAt body url}}
      comments(last:50){nodes{author{login} createdAt body url}}
      commits(last:1){nodes{commit{committedDate}}}
    }
  }
}
"""

# Markers of CodeRabbit summary and status comments.
_STATUS_MARKERS = (
    "<!-- This is an auto-generated comment: summarize by coderabbit",
    "<!-- walkthrough_start -->",
    "<!-- This is an auto-generated reply by CodeRabbit -->",
    "review_stack_entry_start",
    "Review triggered",
    "rate limited by coderabbit",
    "Actions performed",
    "paused automatic reviews",
)

_SECTION_RE = re.compile(
    r"(Additional findings|Outside diff range comments|Additional comments"
    r"|Other comments|Nitpick comments|Duplicate comments)"
    r"\s*(?:\(\d+\)|:\s*\d+)"
)
_FINDING_END_RE = re.compile(r"<!-- cr-comment:v1:([0-9a-f]+) -->")
_FILE_SUMMARY_RE = re.compile(r"<summary>([^\s<>]+): \d+</summary>")
_LOCATIONS = (
    re.compile(r"<code>([^<\s]+)</code>, lines? <code>([^<]+)</code>"),
    re.compile(r"`([^`\s]*[./][^`\s]*):(\d+(?:[-–]\d+)?)`"),
)
_LINES_ONLY_RE = re.compile(r"`(\d+(?:[-–]\d+)?)`:")
_HTML_TITLE_RE = re.compile(r"<strong>([^<]+)</strong>(?:</summary>|</div>)")
_BOLD_LINE_RE = re.compile(r"^\*\*([^*]+)\*\*\s*$", re.MULTILINE)
_MARKUP_RE = re.compile(r"<!--.*?-->|<[^>]+>", re.DOTALL)


@dataclasses.dataclass(frozen=True)
class Finding:
    """One open review finding."""

    # Pull request number.
    pr: int
    # One of `thread`, `review_body`, `review`, `comment`.
    kind: str
    # Login of the reviewer.
    user: str
    # Creation time in ISO 8601.
    at: str
    # Link to the comment or review.
    url: str
    # Title of the finding, or the start of its text.
    title: str
    # Full comment text; empty for `review_body` findings.
    body: str
    # File path, if the finding points at a file.
    path: str | None = None
    # Line or line range, if the finding points at lines.
    line: str | None = None
    # Review body section of a `review_body` finding.
    section: str | None = None
    # Whether an inline thread is outdated.
    outdated: bool = False


@dataclasses.dataclass(frozen=True)
class BodyFinding:
    """A finding parsed from a CodeRabbit review body."""

    # CodeRabbit comment id.
    id: str
    # Review body section, e.g. "Outside diff range comments".
    section: str
    # File path.
    path: str | None
    # Line or line range.
    line: str | None
    # Title of the finding.
    title: str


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


def parse_review_body(body: str) -> list[BodyFinding]:
    """Parses the findings of a CodeRabbit review body.

    Each finding ends with a `<!-- cr-comment:v1:<id> -->` marker. The section
    is the last section heading before the marker.

    Args:
        body: Markdown body of the review.

    Returns:
        The findings in body order.
    """
    text = re.sub(r"(?m)^> ?", "", body)
    sections = [(m.start(), m.group(1)) for m in _SECTION_RE.finditer(text)]
    files = [(m.start(), m.group(1)) for m in _FILE_SUMMARY_RE.finditer(text)]
    findings = []
    start = 0
    for marker in _FINDING_END_RE.finditer(text):
        chunk = text[start : marker.start()]
        section = ""
        for pos, name in sections:
            if pos < marker.start():
                section = name
        path, line = None, None
        for location in _LOCATIONS:
            m = location.search(chunk)
            if m:
                path, line = m.group(1), m.group(2)
                break
        if path is None:
            m = _LINES_ONLY_RE.search(chunk)
            if m:
                line = m.group(1)
                for pos, name in files:
                    if pos < marker.start():
                        path = name
        m = _HTML_TITLE_RE.search(chunk)
        title = m.group(1).strip() if m else title_of(chunk)
        findings.append(
            BodyFinding(
                id=marker.group(1),
                section=section,
                path=path,
                line=line,
                title=title,
            )
        )
        start = marker.end()
    return findings


def title_of(text: str) -> str:
    """Returns the title of a review comment.

    Args:
        text: Markdown of the comment.

    Returns:
        The last line that is bold as a whole, or the text without markup,
        shortened to 220 characters.
    """
    bold = _BOLD_LINE_RE.findall(text)
    if bold:
        return bold[-1].strip()
    plain = " ".join(_MARKUP_RE.sub(" ", text).split())
    if len(plain) > 220:
        plain = plain[:220] + "…"
    return plain


def _login(node: dict) -> str:
    return (node.get("author") or {}).get("login") or "ghost"


def _is_coderabbit(login: str) -> bool:
    return login.removesuffix("[bot]") == "coderabbitai"


def collect(
    number: int, pr: dict, author: str | None, all_reviews: bool
) -> list[Finding]:
    """Collects the open findings of one pull request.

    Args:
        number: Pull request number.
        pr: The `pullRequest` object of the GraphQL query.
        author: Login whose replies address findings; defaults to the PR author.
        all_reviews: List reviews and comments regardless of their time.

    Returns:
        The open findings.
    """
    author = author or _login(pr)
    threads = pr["reviewThreads"]["nodes"]
    reviews = pr["reviews"]["nodes"]
    comments = pr["comments"]["nodes"]
    found = []
    author_times = []
    for thread in threads:
        nodes = thread["comments"]["nodes"]
        author_times += [c["createdAt"] for c in nodes if _login(c) == author]
        if thread["isResolved"] or not nodes or _login(nodes[-1]) == author:
            continue
        last = nodes[-1]
        found.append(
            Finding(
                pr=number,
                kind="thread",
                user=_login(last),
                at=last["createdAt"],
                url=last["url"],
                title=title_of(last["body"]),
                body=last["body"],
                path=thread["path"],
                line=None if thread["line"] is None else str(thread["line"]),
                outdated=thread["isOutdated"],
            )
        )
    author_times += [c["createdAt"] for c in comments if _login(c) == author]
    author_times += [
        r["submittedAt"] for r in reviews if _login(r) == author and r["submittedAt"]
    ]
    for commit in pr["commits"]["nodes"]:
        author_times.append(commit["commit"]["committedDate"])
    since = "" if all_reviews or not author_times else max(author_times)
    seen_ids = set()
    for review in reviews:
        user = _login(review)
        at = review["submittedAt"] or ""
        if user == author or not review["body"].strip() or at <= since:
            continue
        if not _is_coderabbit(user):
            found.append(
                Finding(
                    pr=number,
                    kind="review",
                    user=user,
                    at=at,
                    url=review["url"],
                    title=title_of(review["body"]),
                    body=review["body"],
                )
            )
            continue
        for body_finding in parse_review_body(review["body"]):
            if body_finding.id in seen_ids:
                continue
            seen_ids.add(body_finding.id)
            found.append(
                Finding(
                    pr=number,
                    kind="review_body",
                    user=user,
                    at=at,
                    url=review["url"],
                    title=body_finding.title,
                    body="",
                    path=body_finding.path,
                    line=body_finding.line,
                    section=body_finding.section,
                )
            )
    for comment in comments:
        user = _login(comment)
        if user == author or comment["createdAt"] <= since:
            continue
        if any(marker in comment["body"] for marker in _STATUS_MARKERS):
            continue
        found.append(
            Finding(
                pr=number,
                kind="comment",
                user=user,
                at=comment["createdAt"],
                url=comment["url"],
                title=title_of(comment["body"]),
                body=comment["body"],
            )
        )
    return found


def format_finding(finding: Finding) -> str:
    """Formats a finding as two indented lines."""
    kind = finding.kind
    if finding.outdated:
        kind += " (outdated)"
    if finding.section:
        kind += f" ({finding.section})"
    where = ""
    if finding.path:
        where = (
            f" {finding.path}:{finding.line}" if finding.line else f" {finding.path}"
        )
    return f"  {kind}{where} [{finding.user} {finding.at}] {finding.title}\n    {finding.url}"


def fetch_pr(repo: str, number: int, attempts: int = 3) -> dict:
    """Fetches the review data of a pull request with `gh api graphql`.

    Args:
        repo: Repository slug in `owner/name` format.
        number: Pull request number.
        attempts: Tries before giving up on transient API errors.

    Returns:
        The `pullRequest` object of the GraphQL query.
    """
    owner, name = repo.split("/")
    args = [
        "gh",
        "api",
        "graphql",
        "--raw-field",
        "query=" + _QUERY,
        "--raw-field",
        "owner=" + owner,
        "--raw-field",
        "name=" + name,
        "--field",
        f"num={number}",
    ]
    for attempt in range(attempts):
        result = subprocess.run(args, capture_output=True, text=True, check=False)
        if result.returncode == 0:
            return json.loads(result.stdout)["data"]["repository"]["pullRequest"]
        if attempt + 1 < attempts:
            time.sleep(10)
    error = subprocess.CalledProcessError(
        result.returncode, args, result.stdout, result.stderr
    )
    error.add_note(
        "==================== STDERR BEGIN ====================\n"
        f"{result.stderr}"
        "==================== STDERR END ===================="
    )
    raise error


def main(argv: Sequence[str] | None = None) -> int:
    """Runs the CLI."""
    parser = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    parser.add_argument("prs", type=int, nargs="+", help="PR numbers")
    parser.add_argument(
        "--repo", required=True, type=validate_repo_slug, help="Owner/repo slug"
    )
    parser.add_argument(
        "--author", help="Login of the author; defaults to the PR author"
    )
    parser.add_argument(
        "--all",
        action="store_true",
        help="List reviews and comments posted before the last author activity",
    )
    parser.add_argument("--json", action="store_true", help="Print JSON lines")
    args = parser.parse_args(argv)
    for number in args.prs:
        findings = collect(number, fetch_pr(args.repo, number), args.author, args.all)
        if args.json:
            for finding in findings:
                print(json.dumps(dataclasses.asdict(finding)))
            continue
        print(f"#{number}: {len(findings)}")
        for finding in findings:
            print(format_finding(finding))
    return 0


if __name__ == "__main__":
    sys.exit(main())
