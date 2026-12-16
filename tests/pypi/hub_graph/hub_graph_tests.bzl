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

def _test_self_extras_chain(env):
    linux = "sys_platform == 'linux'"
    graph = _graph({
        "boto": {},
        "foo": {
            "all": [lock_dep(name = "foo", extras = ["aws"])],
            "aws": [
                lock_dep(name = "boto"),
                lock_dep(name = "foo", extras = ["s3"], marker = linux),
            ],
            "s3": [lock_dep(name = "s3lib")],
        },
        "s3lib": {},
    })

    # The extras depend on the targets of the other extras and keep the
    # markers of the edges.
    env.expect.that_dict(_deps(graph, "foo")).contains_exactly({
        "all": {"foo[aws]": ""},
        "aws": {"boto": "", "foo[s3]": linux},
        "s3": {"s3lib": ""},
    })

_tests.append(_test_self_extras_chain)

def _test_self_extras_cycle(env):
    linux = "sys_platform == 'linux'"
    osx = "sys_platform == 'darwin'"
    graph = _graph({
        "bar": {},
        "baz": {},
        "foo": {
            "a": [
                lock_dep(name = "foo", extras = ["b"], marker = osx),
                lock_dep(name = "bar"),
            ],
            "b": [
                lock_dep(name = "foo", extras = ["a"]),
                lock_dep(name = "baz", marker = linux),
            ],
            "c": [lock_dep(name = "foo", extras = ["b"], marker = linux)],
        },
    })

    # The extras of a cycle have the union of the dependencies of the cycle,
    # the markers of the edges in the cycle are not used. The other targets
    # depend on the first extra of the cycle.
    env.expect.that_dict(_deps(graph, "foo")).contains_exactly({
        "a": {"bar": "", "baz": linux},
        "b": {"bar": "", "baz": linux},
        "c": {"foo[a]": linux},
    })

_tests.append(_test_self_extras_cycle)

def _test_self_extras_of_the_base(env):
    linux = "sys_platform == 'linux'"
    graph = _graph({
        "bar": {},
        "baz": {},
        "foo": {
            "": [
                lock_dep(name = "foo", extras = ["y"], marker = linux),
                lock_dep(name = "bar"),
            ],
            "x": [lock_dep(name = "foo", extras = ["y"])],
            "y": [lock_dep(name = "baz", marker = linux)],
        },
    })

    # The package without extras depends on its extra, so the extra has no
    # dependencies of its own and the targets that depend on it use the
    # package without extras.
    env.expect.that_dict(_deps(graph, "foo")).contains_exactly({
        "": {"bar": "", "baz": linux},
        "x": {},
        "y": {},
    })

_tests.append(_test_self_extras_of_the_base)

def _test_self_extras_dense(env):
    # Every extra reaches every other extra through many paths, so they are
    # one component and none of them depends on another one.
    reqs = {
        "a": ["b", "c", "d", "e"],
        "b": ["a", "c", "d"],
        "c": ["b", "d", "e"],
        "d": ["a", "c"],
        "e": ["c"],
    }
    deps = {}
    for table, extras in reqs.items():
        deps[table] = [lock_dep(name = "foo", extras = [e]) for e in extras]
    deps["e"].append(lock_dep(name = "bar"))
    graph = _graph({"bar": {}, "foo": deps})

    env.expect.that_dict(_deps(graph, "foo")).contains_exactly({
        e: {"bar": ""}
        for e in reqs
    })

_tests.append(_test_self_extras_dense)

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

def hub_graph_test_suite(name):
    """Create the test suite.

    Args:
        name: the name of the test suite
    """
    test_suite(name = name, basic_tests = _tests)
