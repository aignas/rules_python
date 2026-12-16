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
  of an environment marker. The variants (`_v<n>`) and the cycle groups
  (`//_groups`) are in the graph when the hub has them.
* `diff_test` compares the result with `cases/<case>/graph.txt`.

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
2. Add `"<case>": "<python_version>"` to `_GRAPH_HARNESS_CASES` in the root
   `MODULE.bazel`.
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

## Sources of the cases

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
