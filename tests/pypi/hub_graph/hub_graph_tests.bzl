"""Tests for the dependencies of the packages of the hub."""

load("@rules_testing//lib:test_suite.bzl", "test_suite")
load("//python/private/pypi:hub_graph.bzl", "hub_graph")  # buildifier: disable=bzl-visibility
load("//python/private/pypi:lock_model.bzl", "lock_dep")  # buildifier: disable=bzl-visibility

_tests = []

def _graph(packages, extras = {}, **kwargs):
    lock_deps = {}
    for name, deps in packages.items():
        lock_deps[name] = {
            "repo_" + name: struct(version = "1.0", deps = deps),
        }
    return hub_graph(lock_deps = lock_deps, extras = extras, **kwargs)

def _test_requires_dist(env):
    linux = "sys_platform == 'linux'"
    graph = _graph(
        {
            "bar": {},
            "baz": {"": [lock_dep(name = "local")]},
            "foo": {
                "": [
                    lock_dep(name = "bar", marker = linux),
                    lock_dep(name = "foo", extras = ["x"]),
                ],
                "x": [lock_dep(name = "baz", extras = ["a", "b"])],
                "y": [lock_dep(name = "bar")],
            },
        },
        extras = {"bar": ["z"]},
    )

    # The extras of the lock file have the `extra` markers, like in the
    # `Requires-Dist` of a wheel, and the dependencies on the packages that
    # are not in the hub are dropped.
    env.expect.that_dict(graph.packages).contains_exactly({
        "bar": {
            "provides_extra": ["z"],
            "requires_dist": [],
            "tags": ["pypi_version=1.0"],
        },
        "baz": {
            "provides_extra": ["a", "b"],
            "requires_dist": [],
            "tags": ["pypi_version=1.0"],
        },
        "foo": {
            "provides_extra": ["x", "y"],
            "requires_dist": [
                "bar; extra == \"y\"",
                "bar; sys_platform == 'linux'",
                "baz[a,b]; extra == \"x\"",
                "foo[x]",
            ],
            "tags": ["pypi_version=1.0"],
        },
    })
    env.expect.that_collection(graph.dropped).contains_exactly(["baz -> local"])

    # The graph of the cycles has the nodes of the extras.
    env.expect.that_dict(graph.graph["foo[x]"]).contains_exactly({
        "baz[a]": {"": None},
        "baz[b]": {"": None},
        "foo": {"": None},
    })

_tests.append(_test_requires_dist)

def _test_simplified_markers(env):
    graph = _graph(
        {
            "bar": {},
            "foo": {
                "": [lock_dep(name = "bar", marker = "python_version >= '3'")],
                "x": [lock_dep(name = "bar", marker = "os_name == 'nt'")],
            },
        },
        simplify = lambda m: "" if m == "python_version >= '3'" else m.upper(),
    )

    env.expect.that_collection(graph.packages["foo"]["requires_dist"]).contains_exactly([
        "bar",
        "bar; (OS_NAME == 'NT') and (extra == \"x\")",
    ])

_tests.append(_test_simplified_markers)

def _test_conflict_markers(env):
    graph = _graph({
        "bar": {},
        "foo": {"": [
            lock_dep(name = "bar", marker = "platform_release == 'extra'"),
            lock_dep(name = "bar", marker = "extra == 'extra-3-foo-cpu'"),
        ]},
    })

    # The quoted values are not the `extra` variable.
    env.expect.that_collection(graph.conflicts).contains_exactly([
        "foo -> bar; extra == 'extra-3-foo-cpu'",
    ])

_tests.append(_test_conflict_markers)

def _test_versions(env):
    linux = "sys_platform == 'linux'"
    graph = hub_graph(
        lock_deps = {
            "bar": {"repo_bar": struct(version = "1.0", deps = {})},
            "foo": {
                "repo_1": struct(version = "1.0", deps = {
                    "": [lock_dep(name = "bar", marker = linux)],
                }),
                "repo_2": struct(version = "2.0", deps = {}),
            },
        },
        extras = {},
    )

    # The edges of the versions have the markers of their platforms, see
    # `uv_lock`, so they are used together and there is no version tag.
    env.expect.that_dict(graph.packages["foo"]).contains_exactly({
        "provides_extra": [],
        "requires_dist": ["bar; sys_platform == 'linux'"],
        "tags": [],
    })

_tests.append(_test_versions)

def hub_graph_test_suite(name):
    """Create the test suite.

    Args:
        name: the name of the test suite
    """
    test_suite(name = name, basic_tests = _tests)
