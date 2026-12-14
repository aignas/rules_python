#!/usr/bin/env python3
"""Merge a new parent down a stack of pull requests, child by child.

Usage:
  restack_pr_stack.py --repo OWNER/NAME --remote REMOTE --onto REF PR [PR...]
  restack_pr_stack.py --repo OWNER/NAME --remote REMOTE --onto REF \\
      --old-parent SHA PR [PR...]

List the PRs bottom first. `--onto` is the new parent of the bottom PR, e.g.
`upstream/main`. `--remote` is the Git remote of `--repo`; the script fetches
`refs/pull/<N>/head` of each PR from it. Pass `--old-parent` when the old
parent of the bottom PR is not an ancestor of the current base, e.g. the head
SHA of a parent PR that was squash-merged.

For each child the script:

* lists its own files: the diff between its old parent and its old head;
* merges the new parent into its old head in a detached worktree;
* takes the new parent's side for every file the child does not change;
* stops when one of its own files conflicts, leaving the worktree for a
  manual resolution;
* checks that the diff against the new parent lists only its own files.

The merge commit of each child becomes the new parent of the next child. The
script does not push. It prints the new head SHA and branch of each PR and the
Bazel packages to test.
"""

from __future__ import annotations

import argparse
import dataclasses
import json
import re
import subprocess
import sys
import tempfile
from collections.abc import Iterable, Sequence
from pathlib import Path

_REPO_SLUG_RE = re.compile(r"^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+\Z")
_REF_RE = re.compile(r"^[A-Za-z0-9_./@^~{}-]+\Z")


class RestackError(Exception):
    """A child cannot be restacked without manual work."""

    def __init__(self, message: str) -> None:
        super().__init__(message)
        # The results of the children restacked before the failing one.
        self.results: list[RestackResult] = []


@dataclasses.dataclass(frozen=True)
class StackEntry:
    """One pull request of the stack."""

    # Pull request number.
    number: int
    # Head branch name of the pull request.
    branch: str
    # Owner of the repository that holds the head branch.
    owner: str
    # Head commit SHA before the restack.
    old_head: str


@dataclasses.dataclass(frozen=True)
class RestackResult:
    """The outcome of restacking one child."""

    # The restacked stack entry.
    entry: StackEntry
    # Head commit SHA after the restack.
    new_head: str
    # Files the child changes, relative to the repository root.
    own_files: tuple[str, ...]
    # Files outside `own_files` that took the new parent's side.
    took_parent: tuple[str, ...]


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


def validate_ref(ref: str) -> str:
    """Validates a Git ref or SHA passed on the command line.

    Args:
        ref: Git ref name or commit SHA.

    Returns:
        The validated ref.

    Raises:
        ValueError: The ref is malformed.
    """
    if not _REF_RE.match(ref) or ref.startswith("-") or ".." in ref:
        raise ValueError(f"Invalid Git ref: {ref!r}")
    return ref


def git(cwd: Path, *args: str, check: bool = True) -> subprocess.CompletedProcess:
    """Runs `git` in `cwd` and captures its output.

    Args:
        cwd: Working directory of the command.
        *args: Arguments passed to `git`.
        check: Raise on a non-zero exit code.

    Returns:
        The completed process.
    """
    result = subprocess.run(
        ["git", *args], cwd=cwd, capture_output=True, text=True, check=False
    )
    if check and result.returncode != 0:
        error = subprocess.CalledProcessError(
            result.returncode, result.args, result.stdout, result.stderr
        )
        error.add_note(
            "==================== STDOUT BEGIN ====================\n"
            f"{result.stdout}"
            "==================== STDOUT END ====================\n"
            "==================== STDERR BEGIN ====================\n"
            f"{result.stderr}"
            "==================== STDERR END ===================="
        )
        raise error
    return result


def _names(output: str) -> set[str]:
    return {line for line in output.splitlines() if line}


def diff_names(cwd: Path, old: str, new: str) -> set[str]:
    """Returns the files that differ between two commits."""
    return _names(git(cwd, "diff", "--name-only", old, new, "--").stdout)


def restack_one(
    repo_dir: Path,
    worktree: Path,
    old_parent: str,
    entry: StackEntry,
    new_parent: str,
    parent_name: str,
) -> RestackResult:
    """Merges `new_parent` into the old head of `entry` in a new worktree.

    Args:
        repo_dir: Directory of the Git repository.
        worktree: Path of the detached worktree to create.
        old_parent: Commit the child was stacked on.
        entry: The child to restack.
        new_parent: Commit to merge into the child.
        parent_name: Ref or branch name of `new_parent` for the merge message.

    Returns:
        The restack result. The worktree is removed on success.

    Raises:
        RestackError: Own files conflict or the diff has foreign files. The
            worktree stays for a manual resolution.
    """
    own = diff_names(repo_dir, old_parent, entry.old_head)
    git(repo_dir, "worktree", "add", "--detach", str(worktree), entry.old_head)
    took_parent = []
    up_to_date = (
        git(
            worktree,
            "merge-base",
            "--is-ancestor",
            new_parent,
            entry.old_head,
            check=False,
        ).returncode
        == 0
    )
    if up_to_date:
        new_head = entry.old_head
    else:
        # A conflicting merge exits non-zero; the index tells what is left.
        git(worktree, "merge", "--no-ff", "--no-commit", new_parent, check=False)
        changed = _names(git(worktree, "diff", "--name-only", new_parent).stdout)
        changed |= _names(
            git(worktree, "diff", "--cached", "--name-only", new_parent).stdout
        )
        for path in sorted(changed - own):
            in_parent = (
                git(
                    worktree, "cat-file", "-e", f"{new_parent}:{path}", check=False
                ).returncode
                == 0
            )
            if in_parent:
                git(worktree, "checkout", new_parent, "--", path)
            else:
                git(
                    worktree, "rm", "--quiet", "--force", "--ignore-unmatch", "--", path
                )
                (worktree / path).unlink(missing_ok=True)
            took_parent.append(path)
        unmerged = _names(
            git(worktree, "diff", "--name-only", "--diff-filter=U").stdout
        )
        if unmerged:
            raise RestackError(
                f"#{entry.number}: own files conflict in {worktree}: "
                + ", ".join(sorted(unmerged))
            )
        git(
            worktree,
            "commit",
            "--no-verify",
            "--message",
            f"Merge {parent_name} into {entry.branch}",
        )
        new_head = git(worktree, "rev-parse", "HEAD").stdout.strip()
    extra = diff_names(worktree, new_parent, new_head) - own
    if extra:
        raise RestackError(
            f"#{entry.number}: the diff against the new parent has foreign "
            f"files in {worktree}: " + ", ".join(sorted(extra))
        )
    git(repo_dir, "worktree", "remove", "--force", str(worktree))
    return RestackResult(
        entry=entry,
        new_head=new_head,
        own_files=tuple(sorted(own)),
        took_parent=tuple(took_parent),
    )


def restack(
    repo_dir: Path,
    worktree_root: Path,
    entries: Sequence[StackEntry],
    first_old_parent: str,
    onto: str,
) -> list[RestackResult]:
    """Restacks `entries` bottom first onto `onto`.

    Args:
        repo_dir: Directory of the Git repository.
        worktree_root: Directory for the per-child worktrees.
        entries: The stack, bottom first.
        first_old_parent: Commit the bottom entry was stacked on.
        onto: New parent of the bottom entry.

    Returns:
        One result per entry.

    Raises:
        RestackError: Refer to `restack_one`. Its `results` hold the children
            that were restacked before.
    """
    results = []
    new_parent = git(repo_dir, "rev-parse", "--verify", f"{onto}^{{commit}}").stdout
    new_parent = new_parent.strip()
    parent_name = onto
    previous = None
    for entry in entries:
        if previous is None:
            old_parent = first_old_parent
        else:
            old_parent = git(
                repo_dir, "merge-base", previous.old_head, entry.old_head
            ).stdout.strip()
            parent_name = previous.branch
        try:
            result = restack_one(
                repo_dir,
                worktree_root / f"restack-{entry.number}",
                old_parent,
                entry,
                new_parent,
                parent_name,
            )
        except RestackError as e:
            e.results = results
            raise
        results.append(result)
        new_parent = result.new_head
        previous = entry
    return results


def test_packages(repo_dir: Path, commit: str, files: Iterable[str]) -> list[str]:
    """Returns the Bazel packages that hold `files` at `commit`.

    Args:
        repo_dir: Directory of the Git repository.
        commit: Commit to look up `BUILD` files in.
        files: Paths relative to the repository root.

    Returns:
        Sorted `//pkg/...` patterns, and `//:all` for the root package.
    """
    packages = set()
    for path in files:
        parts = Path(path).parts[:-1]
        for depth in range(len(parts), -1, -1):
            package = "/".join(parts[:depth])
            found = False
            for build in ("BUILD.bazel", "BUILD"):
                spec = f"{commit}:{package}/{build}" if package else f"{commit}:{build}"
                if git(repo_dir, "cat-file", "-e", spec, check=False).returncode == 0:
                    found = True
                    break
            if found:
                # Keep `//...` out: it would test the whole repository.
                packages.add(f"//{package}/..." if package else "//:all")
                break
    return sorted(packages)


def gh_json(args: Sequence[str]) -> dict:
    """Runs `gh` and parses its JSON output."""
    result = subprocess.run(["gh", *args], capture_output=True, text=True, check=True)
    return json.loads(result.stdout)


def load_stack(repo: str, numbers: Sequence[int]) -> tuple[list[StackEntry], str]:
    """Reads the stack entries from GitHub.

    Args:
        repo: Repository slug in `owner/name` format.
        numbers: Pull request numbers, bottom first.

    Returns:
        The entries and the base SHA of the bottom pull request.
    """
    entries = []
    base_oid = ""
    for number in numbers:
        data = gh_json(
            [
                "pr",
                "view",
                str(number),
                "--repo",
                repo,
                "--json",
                "number,headRefName,headRefOid,headRepositoryOwner,baseRefOid",
            ]
        )
        if not base_oid:
            base_oid = data["baseRefOid"]
        entries.append(
            StackEntry(
                number=data["number"],
                branch=data["headRefName"],
                owner=data["headRepositoryOwner"]["login"],
                old_head=data["headRefOid"],
            )
        )
    return entries, base_oid


def build_parser() -> argparse.ArgumentParser:
    """Builds the CLI argument parser."""
    parser = argparse.ArgumentParser(
        description=__doc__.split("\n\n")[0],
        formatter_class=argparse.ArgumentDefaultsHelpFormatter,
    )
    parser.add_argument("prs", type=int, nargs="+", help="PR numbers, bottom first")
    parser.add_argument(
        "--repo", required=True, type=validate_repo_slug, help="Owner/repo slug"
    )
    parser.add_argument(
        "--remote", required=True, type=validate_ref, help="Git remote of --repo"
    )
    parser.add_argument(
        "--onto",
        required=True,
        type=validate_ref,
        help="New parent of the bottom PR, e.g. upstream/main",
    )
    parser.add_argument(
        "--old-parent",
        type=validate_ref,
        help="Old parent of the bottom PR; defaults to the merge base of its "
        "head and base",
    )
    parser.add_argument(
        "--worktree-root",
        type=Path,
        help="Directory for the worktrees; defaults to a new temporary directory",
    )
    return parser


def _print_results(results: Iterable[RestackResult]) -> None:
    for result in results:
        entry = result.entry
        print(f"#{entry.number} {entry.owner}:{entry.branch}")
        print(f"  {entry.old_head} -> {result.new_head}")
        for path in result.took_parent:
            print(f"  took parent: {path}")


def main(argv: Sequence[str] | None = None) -> int:
    """Runs the CLI."""
    args = build_parser().parse_args(argv)
    repo_dir = Path(git(Path.cwd(), "rev-parse", "--show-toplevel").stdout.strip())
    entries, base_oid = load_stack(args.repo, args.prs)
    refspecs = [f"refs/pull/{entry.number}/head" for entry in entries]
    git(repo_dir, "fetch", "--no-tags", "--", args.remote, *refspecs, base_oid)
    if args.old_parent:
        first_old_parent = args.old_parent
    else:
        first_old_parent = git(
            repo_dir, "merge-base", base_oid, entries[0].old_head
        ).stdout.strip()
    worktree_root = args.worktree_root or Path(tempfile.mkdtemp(prefix="restack-"))
    try:
        results = restack(repo_dir, worktree_root, entries, first_old_parent, args.onto)
    except RestackError as e:
        # The restacked children are needed to push them and to rerun the
        # script for the rest of the stack.
        _print_results(e.results)
        print(f"STOP: {e}", file=sys.stderr)
        return 1
    files = set()
    for result in results:
        files.update(result.own_files)
    _print_results(results)
    packages = test_packages(repo_dir, results[-1].new_head, files)
    print("Test with:")
    print("  bazel test --config=fast-tests " + " ".join(packages))
    return 0


if __name__ == "__main__":
    sys.exit(main())
