---
name: restack-pr-stack
description: Merge a new parent (main or the parent PR's branch) down a stack of
  pull requests, child by child, and resolve the conflicts in files the child
  does not change
---

Use this skill when the base of a PR stack moved: `main` advanced, or a parent
PR changed or was squash-merged. Merge only. Never rebase a PR branch.

## Run

Run the script from any worktree of the repository. List the PRs bottom first:

```bash
./.agents/skills/restack-pr-stack/scripts/restack_pr_stack.py \
  --repo bazel-contrib/rules_python --remote upstream \
  --onto upstream/main 4601 4602 4603
```

* `--remote` is the Git remote of `--repo`. The script fetches
  `refs/pull/<N>/head` of each PR from it.
* `--onto` is the new parent of the bottom PR. Fetch it first.
* `--old-parent <sha>` overrides the old parent of the bottom PR. Pass the
  last head SHA of a squash-merged parent PR
  (`gh pr view <N> --json headRefOid`).

For each child the script:

1. Lists its own files: the diff between its old parent and its old head.
2. Merges the new parent in a detached worktree.
3. Takes the new parent's side for every changed file outside its own files.
4. Stops when its own files conflict and prints the worktree path.
5. Checks that the diff against the new parent lists only its own files.

The merge commit of each child becomes the new parent of the next child. The
script does not push. It prints the new head SHA of each PR and a
`bazel test --config=fast-tests` command for the packages of the changed files.
Add the matching `tests/` packages when the files live outside `tests/`.

## Resolve own-file conflicts

When the script stops, it still prints the new heads of the PRs that it
restacked before. Resolve the conflicts in the printed worktree, then commit
and rerun the script for the rest of the stack with `--onto` set to the
resolved commit. `scripts/resolve_hunks.py` resolves the hunks of a file with
one letter per hunk: `o` ours, `t` theirs, `b` ours then theirs, `r` theirs
then ours.

```bash
./.agents/skills/restack-pr-stack/scripts/resolve_hunks.py BUILD.bazel otb
```

## Push

Push each new head to the branch of its PR, bottom first, without force:

```bash
git push origin <sha>:refs/heads/<branch>
```

Run the printed tests before pushing.

## Pitfalls

* GitHub refuses to change the base of a PR in a native stack. Unstack the PR
  with `.agents/scripts/gh_pr_stack.py unstack` first, change the base, then
  add it back.
* A branch in a fork cannot be the base of an upstream PR. Base the child on
  `main` and add a `DO NOT MERGE: awaiting #<N>` line to its description.
* After a squash merge of the parent PR, the child still holds the parent's
  original commits. They conflict with the squashed commit on `main`. Pass the
  parent's last head SHA as `--old-parent`, so that the script takes the
  `main` side for them.
* Merge only. A rebase rewrites the commits that review threads point to.
