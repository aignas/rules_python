---
name: ready-for-review
description: Wait for green CI on a draft pull request, mark it ready, wait for
  the CodeRabbit review, and report the open findings
---

Use this skill when a draft PR should leave draft as soon as CI passes. Mark
only PRs ready that are based directly on `main`; keep stacked PRs drafts.

## Run

Start the script as a background task:

```bash
./.agents/skills/ready-for-review/scripts/ready_for_review.py \
  --repo bazel-contrib/rules_python 4601
```

The script:

1. Waits until the checks of the PR head SHA are registered and none is
   pending. A new push restarts the wait for the new head.
2. Stops with exit code `1` and lists the failed checks when a check failed.
3. Marks the PR ready for review.
4. Waits for the CodeRabbit review of the ready PR.
5. Prints the open findings, including the CodeRabbit findings in the review
   body, with the `address-review-findings` skill's `list_findings.py`.
6. With `--assign <login>`, requests a review from that login only when there
   are no findings.

A PR that is already ready skips steps 3 and 4. The script exits `3` at the
`--timeout`. `--interval` sets the seconds between polls; `--settle` sets the
seconds to wait for checks to register after a push and for CodeRabbit to
finish posting.

## Next steps

* Failed checks: use the `analyze-ci-failure` and `retry-ci-job` skills.
* Open findings: use the `address-review-findings` skill.
