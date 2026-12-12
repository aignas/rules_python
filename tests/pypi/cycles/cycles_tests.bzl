"""Tests for finding the dependency cycles in a `uv.lock` file."""

load("@rules_testing//lib:test_suite.bzl", "test_suite")
load("//python/private/pypi:cycles.bzl", "add_graph", "member_closures", "requirement_cycles", "strongly_connected_components", "uv_lock_graph")  # buildifier: disable=bzl-visibility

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
        "The groups 'one', 'two' of 'circular_dependencies' are merged into 'one', because the uv.lock file has a dependency cycle between their packages: a, b, c",
    ])

_tests.append(_test_cycle_spanning_user_groups)

def _closures(edges, packages, deps_without_extras = True, **kwargs):
    return member_closures(
        _graph(edges),
        {p: None for p in packages},
        deps_without_extras = deps_without_extras,
        **kwargs
    )

def _test_closures_of_a_chain_on_some_platforms(env):
    # The cycle is a chain `a -> b -> c` on the platforms other than Linux.
    got = _closures(
        ["a -> b", "b -> c", "c -> a; sys_platform == 'linux'", "c -> leaf"],
        ["a", "b", "c"],
    )
    env.expect.that_dict(got).contains_exactly({
        "a": ["b", "c"],
        "b": ["a; sys_platform == 'linux'", "c"],
        "c": ["a; sys_platform == 'linux'", "b; sys_platform == 'linux'"],
    })

_tests.append(_test_closures_of_a_chain_on_some_platforms)

def _test_closures_and_or_the_markers_of_the_paths(env):
    got = _closures(
        [
            "a -> b; os_name == 'nt'",
            "a -> c; sys_platform == 'linux'",
            "b -> d",
            "c -> d; python_version == '3.12'",
            "d -> a",
        ],
        ["a", "b", "c", "d"],
    )
    env.expect.that_dict(got).contains_exactly({
        "a": [
            "b; os_name == 'nt'",
            "c; sys_platform == 'linux'",
            "d; ((python_version == '3.12') and (sys_platform == 'linux')) or (os_name == 'nt')",
        ],
        "b": [
            "a",
            "c; sys_platform == 'linux'",
            "d",
        ],
        "c": [
            "a; python_version == '3.12'",
            "b; (os_name == 'nt') and (python_version == '3.12')",
            "d; python_version == '3.12'",
        ],
        "d": [
            "a",
            "b; os_name == 'nt'",
            "c; sys_platform == 'linux'",
        ],
    })

_tests.append(_test_closures_and_or_the_markers_of_the_paths)

def _test_closures_through_extras(env):
    # The targets of `a[x]` have the dependencies of `a`, so only the nodes
    # of the other packages are members.
    got = _closures(
        ["a[x] -> a", "a[x] -> b", "b -> a[x]", "a -> c", "c -> a[x]; os_name == 'nt'"],
        ["a", "b", "c"],
    )
    env.expect.that_dict(got).contains_exactly({
        "a": ["a[x]; os_name == 'nt'", "b; os_name == 'nt'", "c"],
        "a[x]": ["b", "c"],
        "b": ["a[x]", "c"],
        "c": ["a[x]; os_name == 'nt'", "b; os_name == 'nt'"],
    })

_tests.append(_test_closures_through_extras)

def _test_closures_with_all_extras(env):
    # Without `deps_without_extras` a dependency on `a` uses all of its
    # extras.
    got = _closures(
        ["a[x] -> b", "b -> a"],
        ["a", "b"],
        deps_without_extras = False,
    )
    env.expect.that_dict(got).contains_exactly({
        "a": [],
        # The targets of `a[x]` already have `a`, which is harmless.
        "a[x]": ["a", "b"],
        "b": ["a", "a[x]"],
    })

_tests.append(_test_closures_with_all_extras)

def _test_closures_with_too_many_paths(env):
    # With more paths than `max_terms` the members have the markers of the
    # edges to them, which match on more platforms than needed.
    edges = [
        "a -> b; os_name == 'nt'",
        "a -> c; os_name == 'posix'",
        "b -> d; sys_platform == 'linux'",
        "c -> d; sys_platform == 'win32'",
        "d -> a",
    ]
    packages = ["a", "b", "c", "d"]
    env.expect.that_collection(_closures(edges, packages)["a"]).contains_exactly([
        "b; os_name == 'nt'",
        "c; os_name == 'posix'",
        "d; ((os_name == 'nt') and (sys_platform == 'linux')) or ((os_name == 'posix') and (sys_platform == 'win32'))",
    ])
    env.expect.that_collection(_closures(edges, packages, max_terms = 1)["a"]).contains_exactly([
        "b; os_name == 'nt'",
        "c; os_name == 'posix'",
        "d; (sys_platform == 'linux') or (sys_platform == 'win32')",
    ])

_tests.append(_test_closures_with_too_many_paths)

def cycles_test_suite(name):
    """Create the test suite.

    Args:
        name: the name of the test suite
    """
    test_suite(name = name, basic_tests = _tests)
