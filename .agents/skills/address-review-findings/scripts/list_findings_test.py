"""Tests for list_findings.py."""

from __future__ import annotations

import unittest

import list_findings
from list_findings import BodyFinding

# The layout of CodeRabbit review bodies since late 2026.
_FINDINGS_LAYOUT = """\
<!-- coderabbit-ai-generated:v1 -->

### Additional findings (2)

<details>
<summary><sub><picture><img alt="Minor" /></picture></sub> \
<strong>Shorten the news entry.</strong></summary>

<div><code>news/x.fixed.md</code>, lines <code>1–3</code> · \
<strong>📐 Maintainability</strong> · <strong>💤 Low value</strong></div>
<div>Remove the example; see <code>a/b.py</code>, lines <code>9</code>.</div>

<!-- cr-comment:v1:fbe309083f3602ef15e597bf -->

</details>

<details>
<summary><sub><picture><img alt="Trivial" /></picture></sub> 1</summary>
<ol>
<li><div><strong>Use an explicit loop.</strong></div>
<div><code>python/private/a.bzl</code>, lines <code>100–107</code> · \
<strong>⚡ Quick win</strong></div>
<!-- cr-comment:v1:9eb1b14d05b3c73f9bed80d8 --></li>
</ol>
</details>
"""

# The older layout with quoted outside-diff comments and per-file groups.
_QUOTED_LAYOUT = """\
<!-- coderabbit-ai-generated:v1 -->

**Actionable comments posted: 27**

> [!CAUTION]
> **⚠️ Outside diff range comments (1)**
>
> <details>
> <summary><strong><picture></picture> Minor</strong> · Use the layout. · \
<code>rewriter.py:48</code></summary><blockquote>
>
> `python/private/rewriter.py:48`
> **<picture></picture> Minor** · **Data Integrity** · **Quick win**
>
> **Use the action artifact layout.**
>
> <!-- cr-comment:v1:2e17867dacb6c4b4997459fe -->
> </blockquote></details>

<details>
<summary><picture></picture> Nitpick comments: 1</summary><blockquote>
<details>
<summary>python/private/deps.bzl: 1</summary><blockquote>

`179-180`: **<picture></picture> Trivial** · *

**Use one result type.**

<!-- cr-comment:v1:d12d4b25caad9356843f92fb -->
</blockquote></details>
</blockquote></details>
"""


def _thread(path, comments, resolved=False):
    return {
        "isResolved": resolved,
        "isOutdated": False,
        "path": path,
        "line": 3,
        "comments": {"nodes": comments},
    }


def _node(login, at, body="**Fix it.**", key="createdAt"):
    return {"author": {"login": login}, key: at, "body": body, "url": "u"}


def _pr(threads=(), reviews=(), comments=(), committed="2026-01-02T00:00:00Z"):
    return {
        "author": {"login": "me"},
        "reviewThreads": {"nodes": list(threads)},
        "reviews": {"nodes": list(reviews)},
        "comments": {"nodes": list(comments)},
        "commits": {"nodes": [{"commit": {"committedDate": committed}}]},
    }


class ParseReviewBodyTest(unittest.TestCase):
    def test_findings_layout(self) -> None:
        self.assertEqual(
            list_findings.parse_review_body(_FINDINGS_LAYOUT),
            [
                BodyFinding(
                    id="fbe309083f3602ef15e597bf",
                    section="Additional findings",
                    path="news/x.fixed.md",
                    line="1–3",
                    title="Shorten the news entry.",
                ),
                BodyFinding(
                    id="9eb1b14d05b3c73f9bed80d8",
                    section="Additional findings",
                    path="python/private/a.bzl",
                    line="100–107",
                    title="Use an explicit loop.",
                ),
            ],
        )

    def test_quoted_layout(self) -> None:
        self.assertEqual(
            list_findings.parse_review_body(_QUOTED_LAYOUT),
            [
                BodyFinding(
                    id="2e17867dacb6c4b4997459fe",
                    section="Outside diff range comments",
                    path="python/private/rewriter.py",
                    line="48",
                    title="Use the action artifact layout.",
                ),
                BodyFinding(
                    id="d12d4b25caad9356843f92fb",
                    section="Nitpick comments",
                    path="python/private/deps.bzl",
                    line="179-180",
                    title="Use one result type.",
                ),
            ],
        )

    def test_no_findings(self) -> None:
        self.assertEqual(
            list_findings.parse_review_body("**Actionable comments posted: 2**"), []
        )


class CollectTest(unittest.TestCase):
    def test_threads(self) -> None:
        pr = _pr(
            threads=[
                _thread("open.py", [_node("coderabbitai", "2026-01-01T00:00:00Z")]),
                _thread(
                    "replied.py",
                    [
                        _node("coderabbitai", "2026-01-01T00:00:00Z"),
                        _node("me", "2026-01-01T01:00:00Z"),
                    ],
                ),
                _thread(
                    "resolved.py",
                    [_node("bob", "2026-01-01T00:00:00Z")],
                    resolved=True,
                ),
            ]
        )

        findings = list_findings.collect(1, pr, None, all_reviews=False)

        self.assertEqual(
            [(f.kind, f.path, f.title) for f in findings],
            [
                ("thread", "open.py", "Fix it."),
            ],
        )

    def test_reviews_after_last_activity(self) -> None:
        pr = _pr(
            reviews=[
                _node("bob", "2026-01-01T00:00:00Z", "old", key="submittedAt"),
                _node("bob", "2026-01-03T00:00:00Z", "new", key="submittedAt"),
                _node(
                    "coderabbitai",
                    "2026-01-03T00:00:00Z",
                    _FINDINGS_LAYOUT,
                    key="submittedAt",
                ),
                _node(
                    "coderabbitai",
                    "2026-01-04T00:00:00Z",
                    _FINDINGS_LAYOUT,
                    key="submittedAt",
                ),
            ],
            comments=[
                _node("alice", "2026-01-03T00:00:00Z", "Why?"),
                _node(
                    "coderabbitai",
                    "2026-01-03T00:00:00Z",
                    "<!-- walkthrough_start --> summary",
                ),
            ],
        )

        findings = list_findings.collect(1, pr, None, all_reviews=False)

        self.assertEqual(
            [(f.kind, f.user, f.title) for f in findings],
            [
                ("review", "bob", "new"),
                ("review_body", "coderabbitai", "Shorten the news entry."),
                ("review_body", "coderabbitai", "Use an explicit loop."),
                ("comment", "alice", "Why?"),
            ],
        )

    def test_all_reviews(self) -> None:
        pr = _pr(
            reviews=[_node("bob", "2026-01-01T00:00:00Z", "old", key="submittedAt")]
        )

        findings = list_findings.collect(1, pr, None, all_reviews=True)

        self.assertEqual([f.title for f in findings], ["old"])

    def test_author_override(self) -> None:
        pr = _pr(comments=[_node("me", "2026-01-03T00:00:00Z", "ping")])

        findings = list_findings.collect(1, pr, "maintainer", all_reviews=False)

        self.assertEqual([f.user for f in findings], ["me"])


class FormatTest(unittest.TestCase):
    def test_format_finding(self) -> None:
        finding = list_findings.Finding(
            pr=1,
            kind="review_body",
            user="coderabbitai",
            at="2026-01-01T00:00:00Z",
            url="https://example.com/r",
            title="Use one result type.",
            body="",
            path="a.bzl",
            line="3",
            section="Nitpick comments",
        )

        self.assertEqual(
            list_findings.format_finding(finding),
            "  review_body (Nitpick comments) a.bzl:3 "
            "[coderabbitai 2026-01-01T00:00:00Z] Use one result type.\n"
            "    https://example.com/r",
        )

    def test_title_without_bold_line(self) -> None:
        self.assertEqual(
            list_findings.title_of("<!-- x --><p>Plain   text</p>"), "Plain text"
        )


if __name__ == "__main__":
    unittest.main()
