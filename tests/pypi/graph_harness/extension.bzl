"""A `pip` extension that creates the hubs with dummy whl repositories.

The hubs are created with the same code as the `pip` extension, but each whl
repository is a local repository with empty targets, so no wheels are
downloaded and the dependency graph of the hubs can be queried quickly.
"""

load("@rules_python_internal//:rules_python_config.bzl", rp_config = "config")
load(
    "//python/private/pypi:extension.bzl",  # buildifier: disable=bzl-visibility
    "PIP_TAG_CLASSES",
    "hub_repository_args",
    "parse_modules",
)
load(
    "//python/private/pypi:hub_repository.bzl",  # buildifier: disable=bzl-visibility
    "hub_repository",
)

# The targets of a whl repository that the hub aliases point to, see
# `pkg_aliases`. The `srcs` target is a `py_library`, see `_DUMMY_WHL_BUILD`.
_WHL_TARGETS = [
    "data",
    "dist_info",
    "extracted_whl_files",
    "whl_file",
]

_DUMMY_WHL_BUILD = """\
# A dummy whl repository of the graph harness, see
# //tests/pypi/graph_harness:README.md.

load("{py_library}", "py_library")

[
    filegroup(
        name = name,
        visibility = ["//visibility:public"],
    )
    for name in {targets}
]

# The file is named after the repository, so that the analysis tests can tell
# which whl repositories a target depends on.
py_library(
    name = "srcs",
    srcs = ["{repo}.py"],
    visibility = ["//visibility:public"],
)
"""

_DUMMY_WHL_PY = """\
# The source of a dummy whl repository of the graph harness, see
# tests/pypi/graph_harness/README.md.
# wheel: {filename}
"""

def _dummy_whl_library_impl(rctx):
    rctx.file("BUILD.bazel", _DUMMY_WHL_BUILD.format(
        py_library = str(Label("//python:py_library.bzl")),
        repo = rctx.attr.repo,
        targets = repr(_WHL_TARGETS),
    ))
    rctx.file(
        rctx.attr.repo + ".py",
        _DUMMY_WHL_PY.format(filename = rctx.attr.filename),
    )

_dummy_whl_library = repository_rule(
    implementation = _dummy_whl_library_impl,
    attrs = {
        # The filename of the wheel, e.g. `foo-1.0-py3-none-any.whl`.
        "filename": attr.string(),
        # The apparent name of the repository.
        "repo": attr.string(mandatory = True),
    },
    doc = "A whl repository with empty targets and an empty `py_library`.",
)

_CASES_BZL = """\
\"\"\"The hubs of the graph harness, see tests/pypi/graph_harness.\"\"\"

# list[str]: the hubs that have a `genquery` target in this repo.
HUBS = {hubs}
"""

# The targets of the packages that are not part of the graph: the `srcs`
# alias of each package and the `_config` settings of the platforms.
_EXCLUDE_REGEX = ":(srcs|_no_wheel_for_current_config_error)$|//_config:"

_GENQUERY = """
genquery(
    name = {name},
    expression = {expression},
    opts = [
        "--noimplicit_deps",
        "--notool_deps",
        "--output=graph",
        "--nograph:factored",
    ],
    scope = {scope},
)
"""

def _genquery(hub_name, packages):
    """Render the `genquery` of the dependency graph of a hub.

    Args:
        hub_name: {type}`str` the name of the hub.
        packages: {type}`dict[str, list[str]]` the packages of the hub and the
            extras that the hub has targets for.

    Returns:
        {type}`str` the `genquery` target.
    """
    scope = []
    for pkg, extras in packages.items():
        scope.append("@{}//{}:[]".format(hub_name, pkg))
        for extra in extras:
            scope.append("@{}//{}:[{}]".format(hub_name, pkg, extra))

    expression = (
        "let t = filter('{hub}//', deps(set({scope}))) " +
        "in $t except filter('{exclude}', $t)"
    ).format(
        hub = hub_name,
        scope = " ".join(["'{}'".format(s) for s in scope]),
        exclude = _EXCLUDE_REGEX,
    )
    return _GENQUERY.format(
        name = repr(hub_name),
        expression = repr(expression),
        scope = repr(scope),
    )

def _cases_repo_impl(rctx):
    hubs = json.decode(rctx.attr.hubs)
    build = ['package(default_visibility = ["//visibility:public"])']
    for hub_name in sorted(hubs):
        build.append(_genquery(hub_name, hubs[hub_name]))
    rctx.file("BUILD.bazel", "\n".join(build))
    rctx.file("cases.bzl", _CASES_BZL.format(hubs = repr(sorted(hubs))))

_cases_repo = repository_rule(
    implementation = _cases_repo_impl,
    attrs = {
        # JSON of dict[str hub, dict[str package, list[str extra]]].
        "hubs": attr.string(mandatory = True),
    },
    doc = "The `genquery` targets of the dependency graphs of the hubs.",
)

def _create_hubs(module_ctx):
    """Create the hubs and their dummy whl repositories."""
    mods = parse_modules(
        module_ctx,
        enable_pipstar_extract = rp_config.bazel_8_or_later,
    )
    for name, args in mods.whl_libraries.items():
        _dummy_whl_library(
            name = name,
            filename = args.get("filename", ""),
            repo = name,
        )
    for hub_name in mods.hub_whl_map:
        hub_repository(**hub_repository_args(mods, hub_name))
    return mods

def _graph_harness_impl(module_ctx):
    mods = _create_hubs(module_ctx)
    cases = {}
    for hub_name in mods.hub_whl_map:
        graph = mods.hub_package_deps[hub_name]
        cases[hub_name] = {
            pkg: graph[pkg]["extras"] if pkg in graph else []
            for pkg in sorted(mods.hub_whl_map[hub_name])
        }

    _cases_repo(name = "graph_harness_cases", hubs = json.encode(cases))
    return module_ctx.extension_metadata(reproducible = True)

graph_harness = module_extension(
    implementation = _graph_harness_impl,
    tag_classes = PIP_TAG_CLASSES,
    doc = """The `pip` extension with dummy whl repositories, see
//tests/pypi/graph_harness:README.md.
""",
)

def _bench_impl(module_ctx):
    _create_hubs(module_ctx)
    return module_ctx.extension_metadata(reproducible = True)

def _bench_extension():
    return module_extension(_bench_impl, tag_classes = PIP_TAG_CLASSES)

# One extension for each benchmark, so that each is evaluated on its own, see
# //tests/pypi/graph_harness/bench:README.md.
bench_dev = _bench_extension()
bench_examples_bzlmod = _bench_extension()
bench_lerobot = _bench_extension()
bench_litellm = _bench_extension()
bench_pydantic_ai = _bench_extension()
bench_sphinxdocs = _bench_extension()
bench_synth = _bench_extension()
bench_synth_forks = _bench_extension()

def _bench_locks_impl(rctx):
    build = []
    for name, path in rctx.attr.files.items():
        out = name + "/uv.lock"
        rctx.symlink(rctx.workspace_root.get_child(path), out)
        build.append(out)

    python = rctx.which("python3")
    if rctx.attr.synth and not python:
        fail("The synthetic uv.lock files need python3 on the PATH")
    script = rctx.path(rctx.attr._gen_synth_lock)
    rctx.watch(script)
    for name, args in rctx.attr.synth.items():
        out = name + "/uv.lock"
        result = rctx.execute([python, script] + args)
        if result.return_code:
            fail("Generating '{}' failed:\n{}".format(out, result.stderr))
        rctx.file(out, result.stdout)
        build.append(out)

    rctx.file("BUILD.bazel", "exports_files({})\n".format(repr(sorted(build))))

bench_locks = repository_rule(
    implementation = _bench_locks_impl,
    attrs = {
        "files": attr.string_dict(
            doc = "The names to the uv.lock files relative to the workspace.",
        ),
        "synth": attr.string_list_dict(
            doc = "The names to the arguments of `gen_synth_lock.py`.",
        ),
        "_gen_synth_lock": attr.label(
            default = "//tests/pypi/graph_harness/bench:gen_synth_lock.py",
        ),
    },
    doc = """The uv.lock files of the benchmarks as `<name>/uv.lock`, see
//tests/pypi/graph_harness/bench:README.md.
""",
)
