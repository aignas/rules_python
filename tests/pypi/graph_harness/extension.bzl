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
# `pkg_aliases`.
_WHL_TARGETS = [
    "data",
    "dist_info",
    "extracted_whl_files",
    "srcs",
    "whl_file",
]

_DUMMY_WHL_BUILD = """\
# A dummy whl repository of the graph harness, see
# //tests/pypi/graph_harness:README.md.

[
    filegroup(
        name = name,
        visibility = ["//visibility:public"],
    )
    for name in {targets}
]
"""

def _dummy_whl_library_impl(rctx):
    rctx.file("BUILD.bazel", _DUMMY_WHL_BUILD.format(
        targets = repr(rctx.attr.targets),
    ))

_dummy_whl_library = repository_rule(
    implementation = _dummy_whl_library_impl,
    attrs = {
        "targets": attr.string_list(mandatory = True),
    },
    doc = "A whl repository with empty targets.",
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

def _graph_harness_impl(module_ctx):
    mods = parse_modules(
        module_ctx,
        enable_pipstar_extract = rp_config.bazel_8_or_later,
    )

    for name in mods.whl_libraries:
        _dummy_whl_library(name = name, targets = _WHL_TARGETS)

    cases = {}
    for hub_name in mods.hub_whl_map:
        hub_repository(**hub_repository_args(mods, hub_name))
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
    doc = """\
The `pip` extension with dummy whl repositories, see
//tests/pypi/graph_harness:README.md.
""",
)
