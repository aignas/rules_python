"""Tests for the dependency graph of the hub."""

load("@rules_testing//lib:test_suite.bzl", "test_suite")
load("//python/private/pypi:hub_graph.bzl", "hub_graph")  # buildifier: disable=bzl-visibility
load("//python/private/pypi:lock_model.bzl", "lock_dep")  # buildifier: disable=bzl-visibility

_tests = []

def _graph(packages, extras = {}):
    lock_deps = {}
    for name, deps in packages.items():
        lock_deps[name] = {
            "repo_" + name: struct(version = "1.0", deps = deps),
        }
    return hub_graph(lock_deps = lock_deps, extras = extras)

def _deps(graph, name):
    return graph.packages[name]["variants"][0]["deps"]

def _test_self_extras_without_tables(env):
    # The extras without a table do not use up the visits of the tables.
    graph = _graph({
        "bar": {},
        "foo": {
            "": [
                lock_dep(name = "foo", extras = ["c"]),
                lock_dep(name = "foo", extras = ["a"]),
                lock_dep(name = "foo", extras = ["b"]),
            ],
            "c": [lock_dep(name = "bar")],
        },
    })

    env.expect.that_dict(_deps(graph, "foo")).contains_exactly({
        "": {"bar": ""},
        "c": {},
    })

_tests.append(_test_self_extras_without_tables)

def _test_self_extras_markers_are_widened(env):
    linux = "sys_platform == 'linux'"
    graph = _graph({
        "bar": {},
        "foo": {
            "x": [
                lock_dep(name = "foo", extras = ["y"], marker = linux),
                lock_dep(name = "foo", extras = ["z"]),
            ],
            "y": [lock_dep(name = "bar")],
            "z": [lock_dep(name = "foo", extras = ["y"])],
        },
    })

    # `y` is reached on all of the platforms through `z`.
    env.expect.that_dict(_deps(graph, "foo")).contains_at_least({
        "x": {"bar": ""},
    })

_tests.append(_test_self_extras_markers_are_widened)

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

def _test_versions_are_one_variant(env):
    graph = hub_graph(
        lock_deps = {"foo": {
            "repo_1": struct(version = "1.0", deps = {}),
            "repo_2": struct(version = "2.0", deps = {}),
        }},
        extras = {},
    )

    # The same dependencies of different versions are one variant, which has
    # no version.
    env.expect.that_collection(graph.packages["foo"]["variants"]).contains_exactly([
        {"deps": {}, "repos": ["repo_1", "repo_2"], "version": ""},
    ])

_tests.append(_test_versions_are_one_variant)

def _test_same_versions_keep_the_version(env):
    graph = hub_graph(
        lock_deps = {"foo": {
            "repo_1": struct(version = "1.0", deps = {}),
            "repo_2": struct(version = "1.0", deps = {}),
        }},
        extras = {},
    )

    env.expect.that_collection(graph.packages["foo"]["variants"]).contains_exactly([
        {"deps": {}, "repos": ["repo_1", "repo_2"], "version": "1.0"},
    ])

_tests.append(_test_same_versions_keep_the_version)

def _test_merged_and_separate_variants(env):
    bar = {"": [lock_dep(name = "bar")]}
    graph = hub_graph(
        lock_deps = {
            "bar": {"repo_bar": struct(version = "1.0", deps = {})},
            "foo": {
                "repo_1": struct(version = "1.0", deps = {}),
                "repo_2": struct(version = "2.0", deps = {}),
                "repo_3": struct(version = "3.0", deps = bar),
            },
        },
        extras = {},
    )

    # The entries with equal deps are one variant, the other is separate.
    env.expect.that_collection(graph.packages["foo"]["variants"]).contains_exactly([
        {"deps": {}, "repos": ["repo_1", "repo_2"], "version": ""},
        {"deps": {"": {"bar": ""}}, "repos": ["repo_3"], "version": "3.0"},
    ])

_tests.append(_test_merged_and_separate_variants)

def hub_graph_test_suite(name):
    """Create the test suite.

    Args:
        name: the name of the test suite
    """
    test_suite(name = name, basic_tests = _tests)
