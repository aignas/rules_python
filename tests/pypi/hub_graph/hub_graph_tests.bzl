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

    # The extras depend on the targets of the other extras.
    env.expect.that_dict(_deps(graph, "foo")).contains_at_least({
        "x": {"foo[y]": linux, "foo[z]": ""},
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

def _test_versions_are_variants(env):
    graph = hub_graph(
        lock_deps = {"foo": {
            "repo_1": struct(version = "1.0", deps = {}),
            "repo_2": struct(version = "2.0", deps = {}),
        }},
        extras = {},
    )

    # The same dependencies of different versions are separate variants, so
    # that the targets have the version in the tags.
    env.expect.that_collection(graph.packages["foo"]["variants"]).contains_exactly([
        {"deps": {}, "repos": ["repo_1"], "version": "1.0"},
        {"deps": {}, "repos": ["repo_2"], "version": "2.0"},
    ])

_tests.append(_test_versions_are_variants)

def _test_self_extras_dense_cycles(env):
    # The extras reach each other through many paths.
    edges = {
        "": ["a", "b", "c", "d"],
        "a": ["b", "c", "d", "e"],
        "b": ["a", "c", "d"],
        "c": ["b", "d", "e"],
        "d": ["a", "c"],
        "e": ["c"],
    }
    deps = {}
    for table, extras in edges.items():
        deps[table] = [lock_dep(name = "foo", extras = [e]) for e in extras]
    graph = _graph({"foo": deps})

    # All of the extras reach each other, so none depends on another.
    for extra, targets in _deps(graph, "foo").items():
        env.expect.where(extra = extra).that_collection(targets.keys()).contains_exactly([])

_tests.append(_test_self_extras_dense_cycles)

def hub_graph_test_suite(name):
    """Create the test suite.

    Args:
        name: the name of the test suite
    """
    test_suite(name = name, basic_tests = _tests)
