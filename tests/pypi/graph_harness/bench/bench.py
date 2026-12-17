"""Benchmark the uv.lock hubs of git refs, see README.md.

For each run, ref and fixture, on a cold Bazel server:

1. `bazel query @bench_<fixture>//:BUILD.bazel`: the module extension.
2. `bazel query @bench_<fixture>//...`: the loading of the hub packages.
3. `bazel build --nobuild @bench_<fixture>//...`: the analysis.

The results are written to OUT/results.jsonl and summarized as a table.

Usage:

    bench.py [--runs=N] [--out=DIR] [--startup=FLAG]... --fixture=NAME... REF...
"""

import argparse
import gzip
import json
import os
import statistics
import subprocess
import sys
import tempfile

_EXTENSION = (
    "evaluate module extension: @@//tests/pypi/graph_harness:extension.bzl%bench_"
)
_PYTHON_VERSION = "--//python/config_settings:python_version=3.12"

# The measured values and their labels in the summary.
_COLUMNS = [
    ("extension_ms", "extension ms"),
    ("extension_peak_mb", "extension peak MB"),
    ("loading_ms", "loading ms"),
    ("analysis_ms", "analysis ms"),
]


def _profile(path):
    """Return the event durations in ms and the peak memory in MB."""
    with gzip.open(path) as f:
        events = json.load(f)["traceEvents"]
    durations = {}
    peak = 0.0
    for e in events:
        name = e.get("name", "")
        if e.get("ph") == "X":
            durations[name] = max(
                durations.get(name, 0.0),
                e.get("dur", 0) / 1000.0,
            )
        elif e.get("ph") == "C" and name == "Memory usage (Bazel)":
            for value in e.get("args", {}).values():
                peak = max(peak, float(value))
    return durations, peak


class _Bazel:
    def __init__(self, repo, startup, tmp):
        self.repo = repo
        self.startup = startup
        self.tmp = tmp

    def run(self, command, *args):
        """Run a command with a profile, return the result and the profile."""
        profile = os.path.join(self.tmp, "profile.json.gz")
        cmd = ["bazel"] + self.startup + [command, "--lockfile_mode=off"]
        cmd += ["--profile=" + profile] + list(args)
        result = subprocess.run(
            cmd,
            cwd=self.repo,
            capture_output=True,
            text=True,
        )
        if result.returncode:
            sys.stderr.write(
                " ".join(cmd) + "\n" + result.stderr[-2000:] + "\n",
            )
            return result, ({}, 0.0)
        return result, _profile(profile)

    def shutdown(self):
        subprocess.run(["bazel"] + self.startup + ["shutdown"], cwd=self.repo)


def _measure(bazel, fixture):
    hub = "bench_" + fixture
    bazel.shutdown()
    row = {"ok": False}
    result, (durations, peak) = bazel.run(
        "query",
        "@{}//:BUILD.bazel".format(hub),
    )
    if result.returncode:
        return row
    row["extension_ms"] = durations.get(_EXTENSION + fixture, 0.0)
    row["extension_peak_mb"] = peak

    result, (durations, _) = bazel.run("query", "@{}//...".format(hub))
    if result.returncode:
        return row
    row["loading_ms"] = durations.get("queryEnv.evaluateQuery", 0.0)
    row["targets"] = len(result.stdout.splitlines())

    # Analyze the toolchains first, so that the measured analysis is mostly
    # the analysis of the hub.
    bazel.run(
        "build",
        "--nobuild",
        _PYTHON_VERSION,
        "//tests/pypi/graph_harness:normalize_graph",
    )
    result, (durations, _) = bazel.run(
        "build",
        "--nobuild",
        _PYTHON_VERSION,
        "@{}//...".format(hub),
    )
    if result.returncode:
        return row
    row["analysis_ms"] = durations.get("runAnalysisPhase", 0.0)
    row["ok"] = True
    return row


def _summary(rows):
    """Return the markdown table of the median and min of the results."""
    by_key = {}
    for row in rows:
        by_key.setdefault((row["fixture"], row["ref"]), []).append(row)
    head = ["fixture", "ref", "ok runs"]
    head += [label + " (median / min)" for _, label in _COLUMNS]
    head.append("targets")
    lines = ["| " + " | ".join(head) + " |", "|" + "---|" * len(head)]
    for (fixture, ref), runs in by_key.items():
        ok = [r for r in runs if r["ok"]]
        cells = [fixture, ref, "{}/{}".format(len(ok), len(runs))]
        for key, _ in _COLUMNS:
            values = [r[key] for r in ok]
            if values:
                cells.append(
                    "{:.0f} / {:.0f}".format(
                        statistics.median(values),
                        min(values),
                    ),
                )
            else:
                cells.append("-")
        cells.append(str(ok[0]["targets"]) if ok else "-")
        lines.append("| " + " | ".join(cells) + " |")
    return "\n".join(lines)


def _git(repo, *args):
    return subprocess.run(
        ["git"] + list(args),
        cwd=repo,
        check=True,
        capture_output=True,
        text=True,
    ).stdout.strip()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("refs", nargs="+", help="the git refs to compare")
    parser.add_argument(
        "--fixture",
        action="append",
        required=True,
        help="the benchmark, e.g. `synth` for `@bench_synth`, repeatable",
    )
    parser.add_argument("--runs", type=int, default=3)
    parser.add_argument(
        "--out",
        default=".",
        help="the directory of the results",
    )
    parser.add_argument(
        "--startup",
        action="append",
        default=[],
        help="a Bazel startup flag, repeatable",
    )
    args = parser.parse_args()

    repo = _git(
        os.path.dirname(os.path.abspath(__file__)),
        "rev-parse",
        "--show-toplevel",
    )
    if _git(repo, "status", "--porcelain"):
        sys.exit(
            "The working tree of {} has changes or untracked files".format(repo),
        )
    head = _git(repo, "rev-parse", "--abbrev-ref", "HEAD")
    if head == "HEAD":
        head = _git(repo, "rev-parse", "HEAD")

    os.makedirs(args.out, exist_ok=True)
    rows = []
    with tempfile.TemporaryDirectory() as tmp, open(
        os.path.join(args.out, "results.jsonl"), "w"
    ) as results:
        bazel = _Bazel(repo, args.startup, tmp)
        try:
            for run in range(args.runs):
                for ref in args.refs:
                    _git(repo, "checkout", "-q", ref)
                    for fixture in args.fixture:
                        row = {"run": run, "ref": ref, "fixture": fixture}
                        row.update(_measure(bazel, fixture))
                        rows.append(row)
                        results.write(json.dumps(row) + "\n")
                        results.flush()
                        print(json.dumps(row), flush=True)
        finally:
            _git(repo, "checkout", "-q", head)
            bazel.shutdown()

    print(_summary(rows))


if __name__ == "__main__":
    main()
