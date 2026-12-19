# uv.lock hub graph benchmarks

A dev tool to measure how long the hubs of `pip.parse(uv_lock = ...)` take
to create, load and analyze, e.g. to compare two branches. Nothing here runs
in CI: the benchmark hubs are only created when a command uses them.

## Fixtures

Each fixture is a hub `@bench_<fixture>` with its own module extension in
`MODULE.bazel`, so that each one is evaluated on its own. The hubs are
created like the `pip` hubs, with the dummy whl repositories of the graph
harness (see `../README.md`), for Python 3.12 and four platforms, so nothing
is downloaded.

| Fixture | uv.lock |
|---------|---------|
| `dev` | `dev/uv.lock` |
| `examples_bzlmod` | `examples/bzlmod/uv.lock` |
| `sphinxdocs` | `sphinxdocs/dev/uv.lock` |
| `lerobot`, `litellm`, `pydantic_ai` | the graph harness cases |
| `synth` | `gen_synth_lock.py 1000` |
| `synth_forks` | `gen_synth_lock.py 200 --forks-list-both` |

The `@bench_locks` repository reads the repository `uv.lock` files and runs
`gen_synth_lock.py` with the `python3` of the `PATH`. The synthetic lock has
extras on every third package, cycles between the extras of a package, a
cycle of three packages every 25 packages and a package forked per platform
every 10 packages. With `--forks-list-both`, the forks depend on both
versions of the forked packages with contradictory markers, which uv does
not write, but which stresses the markers of the hub graph.

## Running

`bench.py` checks out each git ref, and for each fixture measures on a cold
Bazel server the module extension, the loading of the hub packages and the
analysis of the hub, with `--lockfile_mode=off`. Run it in a dedicated git
worktree, because the working tree must have no changes and no untracked
files. The refs must have the benchmark files, e.g. this commit cherry-picked
on top, and the original branch is checked out at the end.

```
python3 tests/pypi/graph_harness/bench/bench.py \
    --runs=5 --out=/tmp/bench \
    --fixture=dev --fixture=synth \
    main-with-bench my-branch-with-bench
```

It prints a markdown table with the median and the minimum of each value,
the peak memory of Bazel during the module extension, and the number of the
targets of the hub. The raw results are in `<out>/results.jsonl`. Use
`--startup=<flag>` for Bazel startup flags, e.g. a smaller `--host_jvm_args`
heap to look for the memory limits.
