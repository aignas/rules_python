:::{default-domain} bzl
:::

(uv-conflicts)=
# uv conflicts

uv can lock the extras, the dependency groups or the workspace members that
cannot be installed together, e.g. a CPU and a CUDA build of `torch`, with the
[`[tool.uv] conflicts`](https://docs.astral.sh/uv/concepts/projects/config/#conflicting-dependencies)
setting. The `uv.lock` then has more than one version of a package for the
same platform, one for each item of the conflict.

A {obj}`pip.parse` hub with such a `uv_lock` has the packages of all of the
items, and the flags of the `_variants` package of the hub select which of
them are used. The flags have the same names and meaning as the flags of
[`rules_pycross`](https://github.com/jvolkman/rules_pycross/blob/v2.3.0/README.md#uv-conflicts-and-variants),
so the `.bazelrc` files, the `platform` targets and the `select` statements
keep working.

## The default

Without any flag, no item of a conflict is enabled, like `uv sync
--no-default-groups` without `--extra` and `--group`, except that a conflict
set defaults to its only group that is in the `[tool.uv] default-groups` of the
project, as in `rules_pycross`. The default groups are read from
{attr}`pip.parse.pyproject_toml`. Without them no group is a default, which
differs from `uv sync`, whose default is `["dev"]`. Extras are never enabled by
default.

A package that only the items that are not enabled use is incompatible, so
`bazel build //...` skips the targets that depend on it, and building one of
them fails with an error that names the items that use the package. With
{flag}`--unavailable_package_mode` set to `fail_at_execution` they fail when
they are built instead, see [](unavailable-packages).

## Selecting the items

For a hub named `pypi`, the `@pypi//_variants` package has:

| Label | Kind | Meaning |
|---|---|---|
| `@pypi//_variants` | `string_flag`, default `""` | comma separated flag names, e.g. `extra_cu124,group_test` |
| `@pypi//_variants:extra_<name>`, `:group_<name>` | `bool_flag` | the extra or the group in every workspace member that has it |
| `@pypi//_variants:extra_<project>_<name>`, `:group_<project>_<name>` | `bool_flag` | the extra or the group of one workspace member |
| `@pypi//_variants:package_<project>` | `bool_flag` | a workspace member of a `{ package = ... }` conflict |
| `@pypi//_variants:is_<flag>` | `config_setting` | whether the item of the flag is enabled |

The names use the normalized names of the projects and the items, with `-`,
e.g. `group_django-polymorphic_dj52`. The sets without an enabled item use
their default, and only one item of each conflict set can be enabled at a
time.

```shell
bazel build //... --@pypi//_variants:extra_cu124
bazel build //... --@pypi//_variants=extra_cu124,group_test
```

The flags can be set for a platform:

```starlark
platform(
    name = "linux_cuda",
    parents = ["@platforms//host"],
    flags = ["--@pypi//_variants:extra_cu124=True"],
)
```

Or for one binary or test with the `config_settings` transition of the
Python rules, which needs the flag to be registered in the `MODULE.bazel`:

```starlark
# MODULE.bazel
config = use_extension("@rules_python//python/extensions:config.bzl", "config")
config.add_transition_setting(setting = "@pypi//_variants")

# BUILD.bazel
py_test(
    name = "test_cuda",
    srcs = ["test_cuda.py"],
    config_settings = {"@pypi//_variants": "extra_cu124"},
    deps = ["@pypi//torch"],
)
```

With several hubs, each hub with conflicts has its own `_variants` package.
The [unified `@pypi` hub](unified-pypi-hub) has a `@pypi//_variants` package
with aliases of the flags only if exactly one hub has conflicts.

## Combinations and venvs

The hub has the packages of every combination of the items of the conflict
sets, or, if there are more than 64 of them, of the default and of each item
on its own. A combination that the hub does not have fails with an error that
asks for a venv with the items:

```starlark
pip.configure(
    hub_name = "pypi",
    venv = "cuda_test",
    dependency_groups = ["default", "optional:cu124", "group:test"],
)
```

The conflict items in the `dependency_groups` of a {attr}`pip.configure.venv`
select the packages of the hub when the venv is selected with
{flag}`--venv`, e.g. with
`config_settings = {"@rules_python//python/config_settings:venv": "cuda_test"}`
on a binary. A venv set on a target wins over the `_variants` flags.

## Migrating from `rules_pycross`

| `rules_pycross` | `rules_python` |
|---|---|
| `uv.workspace(name = "pypi", lock_file = "//:uv.lock")` | `pip.parse(hub_name = "pypi", uv_lock = "//:uv.lock", pyproject_toml = "//:pyproject.toml")` |
| `uv.repo(workspace = "pypi", dependency_groups = [...])` | `pip.configure(hub_name = "pypi", dependency_groups = [...])` for the public packages; the conflict items are selected with the flags |
| `--@pypi//_variants:extra_cu124=True`, `--@pypi//_variants=extra_cu124` | the same |
| `@pypi//_variants:is_extra_cu124` in a `select` | the same |
| `config.add_transition_setting(setting = "@pypi//_variants")` and `config_settings` on a binary | the same |
| `uv.repo(flags = ..., settings = ..., platform = ...)` | not supported, use `config_settings` on the binary, `platform(flags = ...)` or `.bazelrc` |
| a repo that requests one item of a set selects it automatically | not supported, a hub has all of the items: set the flag or a default group |
| no item of a requested set is enabled: an analysis error | the packages of the items are incompatible, see above |
| `--@rules_pycross//pycross/settings:unavailable_package_mode` | {flag}`--unavailable_package_mode` |
| `[tool.uv] default-groups` of the selected `pyproject.toml` | the same, from {attr}`pip.parse.pyproject_toml`; no default without it |

:::{versionadded} VERSION_NEXT_FEATURE
:::
