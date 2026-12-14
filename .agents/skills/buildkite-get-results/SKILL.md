---
name: buildkite-get-results
description: Gets buildkite build results
---

Pass the PR number, Build URL, or Build ID to the `scripts/get_buildkite_results.py` script.

The `--commit <sha>` flag lists the builds of a commit, one per line with
state, URL, and branch, instead of showing one build. Use it to find every
build that posts a status on a shared commit, e.g. merge queue builds.

The `--jobs` flag can do glob-style filtering of jobs.

The `--download` flag will download job logs.

For quick checks with the `bk` CLI, `bk job log <job_id> --no-timestamps`
prints a job's log (it doesn't take `--build`). The output keeps a stray
`ESC _` prefix, cursor and color codes, and carriage returns; strip them
before grepping:
`sed 's/\x1b\[[0-9;]*[A-Za-z]//g; s/\x1b_//g; s/\r//g'`.

`bk api` may return non-JSON output, so parsing it as JSON can fail. Use the
script instead; it is the reliable path.
