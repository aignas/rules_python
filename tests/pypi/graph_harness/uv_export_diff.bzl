"""A differential test of a hub of the graph harness and `uv export`.

See README.md.
"""

load("//python:py_info.bzl", "PyInfo")
load("//python:py_test.bzl", "py_test")
load("//python/private:common_labels.bzl", "labels")  # buildifier: disable=bzl-visibility

_PLATFORMS = "//command_line_option:platforms"

def _platform_transition_impl(_settings, attr):
    return {
        _PLATFORMS: [str(attr.platform)],
        labels.PYTHON_VERSION: attr.python_version,
    }

_platform_transition = transition(
    implementation = _platform_transition_impl,
    inputs = [],
    outputs = [_PLATFORMS, labels.PYTHON_VERSION],
)

def _runfiles_path(f):
    """Return the runfiles path of a file, see `$(rlocationpath)`."""
    if f.short_path.startswith("../"):
        return f.short_path.removeprefix("../")
    return "{}/{}".format(f.owner.workspace_name or "_main", f.short_path)

def _hub_sources_impl(ctx):
    sources = depset(transitive = [
        t[PyInfo].transitive_sources
        for t in ctx.attr.targets
    ])
    manifest = ctx.actions.declare_file(ctx.label.name + ".json")
    ctx.actions.write(manifest, json.encode({
        "platform": ctx.attr.platform_name,
        "python_version": ctx.attr.python_version,
        "sources": sorted([_runfiles_path(f) for f in sources.to_list()]),
    }))
    return [DefaultInfo(
        files = depset([manifest]),
        runfiles = ctx.runfiles(
            files = [manifest],
            transitive_files = sources,
        ),
    )]

_hub_sources = rule(
    implementation = _hub_sources_impl,
    attrs = {
        "platform": attr.label(mandatory = True),
        # The name of the platform in the test, e.g. `linux_x86_64`.
        "platform_name": attr.string(mandatory = True),
        "python_version": attr.string(mandatory = True),
        "targets": attr.label_list(
            cfg = _platform_transition,
            providers = [PyInfo],
        ),
    },
    doc = """\
The Python sources of the hub targets for a platform and a JSON manifest of
them.
""",
)

def uv_export_diff_test(*, name, uv_lock, targets, platforms, python_version):
    """Compare the packages of hub targets and of `uv export` per platform.

    Args:
        name: {type}`str` the name of the test.
        uv_lock: {type}`Label` the `uv.lock` file of the hub.
        targets: {type}`list[str]` the hub targets of the dependencies of the
            workspace root of the `uv.lock` file.
        platforms: {type}`dict[str, Label]` the platforms by their name in
            `uv_export_diff_test.py`.
        python_version: {type}`str` the Python version of the hub.
    """
    manifests = []
    for platform_name, platform in platforms.items():
        sources = "_{}_{}".format(name, platform_name)
        _hub_sources(
            name = sources,
            targets = targets,
            platform = platform,
            platform_name = platform_name,
            python_version = python_version,
            tags = ["manual"],
        )
        manifests.append(sources)

    py_test(
        name = name,
        srcs = ["uv_export_diff_test.py"],
        main = "uv_export_diff_test.py",
        env = {
            "MANIFESTS": " ".join([
                "$(rlocationpath :{})".format(m)
                for m in manifests
            ]),
            "UV": "$(rlocationpath @uv//:uv)",
            "UV_LOCK": "$(rlocationpath {})".format(uv_lock),
        },
        data = [
            "@uv//:uv",
            uv_lock,
        ] + [":" + m for m in manifests],
        # It runs `uv`, so it is not in `--config=fast-tests`.
        tags = ["integration-test"],
        deps = [
            "//python/runfiles",
            "@pypi__packaging//:lib",
        ],
    )
