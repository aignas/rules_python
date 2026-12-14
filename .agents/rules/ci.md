---
trigger: model_decision
description: Watching, retrying, and diagnosing CI runs on Buildkite and GitHub
---

# CI Runs

* After a push, wait until checks for the new head SHA register before treating
  CI as green; an empty check list is not a pass.
* Do not delete a branch while a Buildkite build of it runs. The cancelled
  build posts a failed status on the commit, which other branches share.
* Buildkite cannot retry a passed job. To refresh a stale status, rebuild the
  whole build with `retry_ci_jobs.py --rebuild` (`.agents/skills/retry-ci-job`).
* Never run a bare `pkill -f <pattern>`; it kills other agents' watchers and
  sleep inhibitors. Stop processes you started by PID or task ID.
* Retry these macOS agent flakes:
  * The git checkout fails on a broken Xcode (`xcrun ... libxcrun.dylib`,
    errno 5).
  * The Bazel server crashes with exit code 37.
