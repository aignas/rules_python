# uv.lock hub graph golden tests

The tests check the dependency graph that a `pip.parse(uv_lock = ...)` hub
creates for a `uv.lock` file. Each case is a `uv.lock` file and a golden file
with the graph of the hub:

```
cases/<case>/uv.lock    # the input
cases/<case>/graph.txt  # the expected graph of the hub
```

The tests are fast and need no network, so they run with
`--config=fast-tests`.

## How it works

* `extension.bzl` is a module extension with the same tag classes as `pip`. It
  calls `parse_modules` and creates the hubs with `hub_repository_args`, the
  same code that the `pip` extension uses. Instead of `whl_library`, each
  whl repository is a local repository with empty targets, so no wheel or
  Simple API page is downloaded.
* The root `MODULE.bazel` has one `graph_harness.parse` per case in
  `_GRAPH_HARNESS_CASES`. The hub of `<case>` is `graph_harness_<case>`, it
  is configured for `linux_aarch64`, `linux_x86_64`, `osx_aarch64` and
  `windows_x86_64`, so the graph does not depend on the host.
* The extension also creates `@graph_harness_cases` with a `genquery` per hub.
  It queries the `deps` of the `[]` and `[<extra>]` targets of all packages of
  the hub with `--output=graph`, without the `srcs` aliases and the `_config`
  settings.
* `normalize_graph.py` drops the repository name of the hub and sorts the
  graph: each target is followed by its dependencies. A dependency from a
  `select()` has its config setting after `if`, e.g. the `//_markers` setting
  of an environment marker. The libraries of the packages (`//_libs/<name>`)
  and the cycle groups (`//_groups`) are in the graph when the hub has them.
* `diff_test` compares the result with `cases/<case>/graph.txt`.

## Metamorphic variants

A case `<case>__<variant>` is a change of the `uv.lock` file of `<case>` that
must not change the graph, so its test compares the graph with the golden file
of `<case>` and `update` does not write a file for it:

| Variant | Change |
|---------|--------|
| `extras_chain__reordered` | the packages, dependencies and extras in another order |
| `extras_chain__unrelated_package` | a package that nothing depends on, its targets are dropped from the graph with `_ADDED_PACKAGES` in `graph_harness.bzl` |
| `markers__spellings` | the same markers with other quotes, spaces and parentheses |
| `markers__renamed_hub` | the `uv.lock` file of `markers` in a hub with another name |

To add a variant, add `cases/<case>__<variant>/uv.lock` and
`"<case>__<variant>": {}` to `_GRAPH_HARNESS_CASES`, or reuse the `uv.lock`
file of another case with `uv_lock`.

## Analysis tests for each platform

The golden files show the edges and their conditions, but not which packages
a target gets on a platform. Each whl repository of the harness has a
`py_library` named `srcs` with one empty file named after the repository, so
the `PyInfo.transitive_sources` of a hub target list the whl repositories that
it uses.

`hub_analysis_tests.bzl` has a table of hub targets of the synthetic cases,
e.g. an extra, a dependency with a marker, a forked package and a package with
the wheels of one platform, with a target platform from
`//tests/support/platforms` and the whl repositories that the target must
use. The analysis tests set `--platforms` and the Python version flag, so they
check the `select()` of the hub on platforms other than the host.

The hubs of the analysis tests are in the `use_repo` of `graph_harness` in the
root `MODULE.bazel`.

## Differential test with uv

`markers_uv_export_diff_test` compares the hub with `uv export` of the same
`uv.lock` file. `uv export --frozen --no-emit-workspace` of the `uv` toolchain
writes the packages of the workspace root with their environment markers. It
works offline, but it has no `--python-platform` option, so the test evaluates
the markers with `packaging` for each platform. For the hub side,
`uv_export_diff.bzl` builds the hub targets of the dependencies of the root for
each platform with a transition and writes the whl repositories in their
Python sources to a manifest. The source file of each whl repository has the
filename of its wheel, so the test compares the names and versions of the
packages on each platform.

The test runs `uv`, so it is tagged `integration-test` and is not in
`--config=fast-tests`:

```shell
bazel test //tests/pypi/graph_harness:markers_uv_export_diff_test
```

The workspace root of the `uv.lock` file must be named `root`, as in the
synthetic cases.

## Run the tests

```shell
bazel test --config=fast-tests //tests/pypi/graph_harness/...
```

## Update the golden files

```shell
bazel run //tests/pypi/graph_harness:update
```

Review the diff of the golden files before committing it.

## Add a case

1. Add `cases/<case>/uv.lock`, e.g. a synthesized one or one trimmed with
   `trim_uv_lock.py` (see below).
2. Add `"<case>": {}` to `_GRAPH_HARNESS_CASES` in the root `MODULE.bazel`.
   The dict can set the `experimental_requirement_cycles` of the hub and a
   `uv_lock` other than `cases/<case>/uv.lock`. All of the hubs are for
   Python 3.12.
3. Run `bazel run //tests/pypi/graph_harness:update` to create
   `cases/<case>/graph.txt` and review it.

## Trim a uv.lock file

The real `uv.lock` files are large. `trim_uv_lock.py` keeps one workspace root,
its selected dependencies, extras and dependency groups and their closure,
including the extras that the kept edges request, the forks and the markers.
`--python-tag` drops the wheels for the other Python versions.

```shell
bazel run //tests/pypi/graph_harness:trim_uv_lock -- \
    /path/to/uv.lock $PWD/tests/pypi/graph_harness/cases/<case>/uv.lock \
    --root <workspace member> --dep <name> --extra <name> --python-tag cp312
```

## Synthetic cases

These cases have small hand-written `uv.lock` files, the comment at the top of
each file says what it is for:

| Case | What it covers |
|------|----------------|
| `extras_chain` | a chain of extras `a[x] -> b[y] -> c[z] -> d` and an extra that nothing requests |
| `self_extras` | extras that request the extras of their own package, a cycle `p[a] <-> p[b]` and a base that requests its own extra |
| `cycle_group` | a cycle in an `experimental_requirement_cycles` group and a cycle that the hub groups |
| `markers` | one marker written in two ways, a marker that is always true and one that is always false |
| `forked_versions` | `resolution-markers` with two versions of a package, whose markers are added to the dependencies |
| `mixed_platforms` | packages with the wheels of only one platform |

The cycle `c <-> d[x]` of `cycle_group` is not in a group of the user, so the
hub finds it and puts it in the group `c`, which is named after its first
package.

## Sources of the trimmed cases

The cases are trimmed from the `uv.lock` files of these projects:

| Case | Source | Trimmed with |
|------|--------|--------------|
| `lerobot` | [huggingface/lerobot@712d75a](https://github.com/huggingface/lerobot/blob/712d75a8ae62b1ddb9219992ad10c118241eb13a/uv.lock) | `--root lerobot --dep torch --dep numpy --extra av-dep --python-tag cp312` |
| `litellm` | [BerriAI/litellm@f77bd93](https://github.com/BerriAI/litellm/blob/f77bd937f7805486e0a6daa94e880e28de74a33e/uv.lock) | `--root litellm --dep httpx --dep pydantic --dep filelock --dep aiohttp --dep typing-extensions --extra mcp --python-tag cp312` |
| `pydantic_ai` | [pydantic/pydantic-ai@682bb8e](https://github.com/pydantic/pydantic-ai/blob/682bb8e332e6949841235c2a36722cf17e7079d2/uv.lock) | `--root pydantic-ai-slim --dep pydantic --dep httpx2 --dep opentelemetry-api --extra cli --extra anthropic --python-tag cp312` |

## Limitations

* The golden files show the structure of the graph, not the environment
  marker expressions: the name of a `//_markers` setting is a shortened form
  of the marker with a hash.
* Only the `[]` and `[<extra>]` targets and what they depend on are in the
  graph. The `_whl[...]` filegroups, the `pkg`/`whl` aliases and which wheel
  each platform gets are not.
* The whl repositories are empty, so the tests cannot build or run anything.
* The hub does not yet treat the reversed operands of a comparison, e.g.
  `'linux' == sys_platform`, or another order of the operands of `and` as the
  same marker, so `markers__spellings` does not have them.
* A target that uses a package without a wheel for the platform is
  incompatible, so its analysis test is skipped instead of checked. With
  `--@rules_python//python/config_settings:unavailable_package_mode=fail_at_execution`
  the analysis of the `[]` target of such a package fails, because its `srcs`
  are the `_no_wheel_for_current_config` target without Python files.
