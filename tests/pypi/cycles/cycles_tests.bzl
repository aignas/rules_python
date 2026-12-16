"""Tests for finding the dependency cycles in a `uv.lock` file."""

load("@rules_testing//lib:test_suite.bzl", "test_suite")
load("//python/private/pypi:cycles.bzl", "add_graph", "hub_graph_cycles", "requirement_cycles", "strongly_connected_components", "uv_lock_graph")  # buildifier: disable=bzl-visibility

_tests = []

def _test_uv_lock_graph(env):
    graph = uv_lock_graph({"package": [
        {
            "dependencies": [{"extra": ["Bar"], "name": "foo"}],
            "dev-dependencies": {"dev": [{"name": "Tool"}]},
            "name": "project",
            "source": {"editable": "."},
        },
        {
            "dependencies": [
                {"marker": "sys_platform == 'linux'", "name": "baz"},
                # The workspace members are not in the hub.
                {"name": "project"},
            ],
            "name": "Foo",
            "optional-dependencies": {"bar": [{"name": "qux"}]},
            "resolution-markers": ["python_full_version >= '3.12'"],
            "version": "2.0",
        },
        {
            "dependencies": [{"name": "baz"}],
            "name": "foo",
            "resolution-markers": ["python_full_version < '3.12'"],
            "version": "1.0",
        },
        {"name": "baz", "version": "1.0"},
        {"name": "qux", "version": "1.0"},
        {"name": "tool", "version": "1.0"},
    ]})

    env.expect.that_dict(graph).contains_exactly({
        "baz": {},
        "foo": {
            "baz": {
                "(python_full_version >= '3.12') and (sys_platform == 'linux')": None,
                "python_full_version < '3.12'": None,
            },
        },
        "foo[bar]": {
            "foo": {"": None},
            "qux": {"python_full_version >= '3.12'": None},
        },
        "project": {
            "foo[bar]": {"": None},
            "tool": {"": None},
        },
        "qux": {},
        "tool": {},
    })

_tests.append(_test_uv_lock_graph)

def _test_add_graph(env):
    graph = {"a": {"b": {"": None}}}
    add_graph(graph, {"a": {"b": {"m": None}, "c": {}}, "d": {}})
    env.expect.that_dict(graph).contains_exactly({
        "a": {"b": {"": None, "m": None}, "c": {}},
        "d": {},
    })

_tests.append(_test_add_graph)

def _test_strongly_connected_components(env):
    got = strongly_connected_components({
        "a": ["b"],
        "b": ["c", "missing"],
        "c": ["a", "d"],
        "d": ["e"],
        "e": ["d"],
        "f": ["f"],
        "g": ["a"],
    })
    env.expect.that_collection(got).contains_exactly([
        ["a", "b", "c"],
        ["d", "e"],
    ]).in_order()

_tests.append(_test_strongly_connected_components)

def _graph(edges):
    """Create a graph from `node -> dep[; marker]` edges."""
    graph = {}
    for edge in edges:
        node, _, dep = edge.partition(" -> ")
        dep, _, marker = dep.partition("; ")
        add_graph(graph, {node: {dep: {marker: None}}, dep: {}})
    return graph

def _test_self_extras_are_not_a_cycle(env):
    got = requirement_cycles(
        _graph(["a -> a[x]", "a[x] -> a"]),
        {},
        deps_without_extras = True,
    )
    env.expect.that_dict(got.groups).contains_exactly({})

_tests.append(_test_self_extras_are_not_a_cycle)

def _test_markers_of_the_members(env):
    got = requirement_cycles(
        _graph([
            "a -> b; os_name == 'nt'",
            "a -> b; os_name == 'posix'",
            "b -> a; os_name == 'nt'",
            "c -> a",
            "b -> c; sys_platform == 'linux'",
        ]),
        {},
        deps_without_extras = True,
    )
    env.expect.that_dict(got.groups).contains_exactly({
        "a": [
            "a",
            "b; (os_name == 'nt') or (os_name == 'posix')",
            "c; sys_platform == 'linux'",
        ],
    })

_tests.append(_test_markers_of_the_members)

def _test_deps_with_all_extras(env):
    # Without `deps_without_extras` a dependency on `a` uses all of the
    # extras of `a`, so `b -> a -> a[x] -> b` is a cycle.
    graph = _graph(["a[x] -> b", "b -> a"])
    env.expect.that_dict(requirement_cycles(
        graph,
        {},
        deps_without_extras = True,
    ).groups).contains_exactly({})
    env.expect.that_dict(requirement_cycles(
        graph,
        {},
        deps_without_extras = False,
    ).groups).contains_exactly({"a": ["a", "a[x]", "b"]})

_tests.append(_test_deps_with_all_extras)

def _test_name_suffixes(env):
    got = requirement_cycles(
        _graph(["a -> b", "b -> a", "c -> d", "d -> c"]),
        {"a": ["x"], "a_2": ["y"], "c": ["z"]},
        deps_without_extras = True,
    )
    env.expect.that_dict(got.groups).contains_exactly({
        "a": ["x"],
        "a_2": ["y"],
        "a_3": ["a", "b"],
        "c": ["z"],
        "c_2": ["c", "d"],
    })

_tests.append(_test_name_suffixes)

def _test_cycle_spanning_user_groups(env):
    # The cycle goes through `c`, which is not in any group.
    got = requirement_cycles(
        _graph(["a -> b", "b -> c", "c -> a"]),
        {"one": ["a"], "other": ["d"], "two": ["b"]},
        deps_without_extras = True,
    )
    env.expect.that_dict(got.groups).contains_exactly({
        "one": ["a", "b", "c"],
        "other": ["d"],
    })
    env.expect.that_collection(got.warnings).contains_exactly([
        "The groups 'one', 'two' of 'experimental_requirement_cycles' are merged into 'one', because the uv.lock file has a dependency cycle between their packages: a, b, c",
    ])

_tests.append(_test_cycle_spanning_user_groups)

def _test_cycle_extending_a_user_group(env):
    got = requirement_cycles(
        _graph(["a -> b", "b -> a"]),
        {"one": ["a"]},
        deps_without_extras = True,
    )
    env.expect.that_dict(got.groups).contains_exactly({"one": ["a", "b"]})
    env.expect.that_collection(got.warnings).contains_exactly([
        "The group 'one' of 'experimental_requirement_cycles' gets the packages b, because the uv.lock file has a dependency cycle between them and the packages of the group: a, b",
    ])

_tests.append(_test_cycle_extending_a_user_group)

def _hub_package(variants, extras = []):
    return {
        "extras": extras,
        "variants": [
            {"deps": deps, "repos": [repo], "version": "1.0"}
            for repo, deps in variants.items()
        ],
    }

def _test_hub_graph_cycles(env):
    packages = {
        # The extra of `c` depends on the package without extras.
        "c": _hub_package({"c_linux": {"": {"d[x]": ""}}, "c_osx": {}}),
        "d": _hub_package({"d": {"": {"c": ""}, "x": {"e": ""}}}, ["x"]),
        "e": _hub_package({"e": {}}),
        # A dependency on `f` is not a dependency on the extras of `f`.
        "f": _hub_package({"f": {"x": {"g": ""}}}, ["x"]),
        "g": _hub_package({"g": {"": {"f": "os_name == \"nt\""}}}),
    }
    got = hub_graph_cycles(
        packages,
        {},
        variant_marker = lambda name, variant: {
            "c_linux": "sys_platform == \"linux\"",
        }.get(variant["repos"][0], ""),
    )
    env.expect.that_dict(got.groups).contains_exactly({
        # `d[x]` is only a member where the variant of `c` that depends on it
        # is used.
        "c": ["c", "d[x]; sys_platform == \"linux\""],
    })
    env.expect.that_collection(got.warnings).contains_exactly([])

_tests.append(_test_hub_graph_cycles)

def cycles_test_suite(name):
    """Create the test suite.

    Args:
        name: the name of the test suite
    """
    test_suite(name = name, basic_tests = _tests)
