"""Tests for grouping the dependency cycles automatically."""

load("@rules_testing//lib:test_suite.bzl", "test_suite")
load("//python/private/pypi:cycles.bzl", "automatic_requirement_cycles", "lock_file_graphs", "pylock_graph", "strongly_connected_components", "uv_lock_graph")  # buildifier: disable=bzl-visibility

_tests = []

def _test_scc(env):
    env.expect.that_collection(strongly_connected_components({
        "a": ["b"],
        "b": ["c", "missing"],
        "c": ["a"],
        "d": ["d"],  # a self loop is not a group
        "e": ["f"],
        "f": ["g"],
        "g": ["f", "e"],
        "h": ["a"],
    })).contains_exactly([
        ["a", "b", "c"],
        ["e", "f", "g"],
    ])

    # A long chain does not need recursion
    chain = {"n{}".format(i): ["n{}".format(i + 1)] for i in range(500)}
    chain["n500"] = ["n0"]
    got = strongly_connected_components(chain)
    env.expect.that_int(len(got)).equals(1)
    env.expect.that_int(len(got[0])).equals(501)

_tests.append(_test_scc)

def _test_graphs(env):
    env.expect.that_dict(uv_lock_graph({"package": [
        # The workspace members are not in the hub
        {"dependencies": [{"name": "sphinx"}], "name": "my-project", "source": {"virtual": "."}},
        {
            "dependencies": [{"name": "sphinxcontrib-serializinghtml"}, {"name": "my-project"}],
            # The development dependencies are not used
            "dev-dependencies": {"dev": [{"name": "bar"}]},
            "name": "Sphinx",
            "optional-dependencies": {"Docs": [{"extra": ["bar"], "name": "Foo"}]},
        },
        {"dependencies": [{"name": "sphinx"}], "name": "sphinxcontrib-serializinghtml"},
    ]})).contains_exactly({
        "sphinx": ["sphinxcontrib_serializinghtml"],
        "sphinx[docs]": ["sphinx", "foo", "foo[bar]"],
        "sphinxcontrib_serializinghtml": ["sphinx"],
    })
    env.expect.that_dict(pylock_graph({"packages": [
        {"dependencies": [{"name": "b"}, {"url": "https://example.org/x.whl"}], "name": "a"},
        {"name": "b"},
        {"directory": {"path": "."}, "name": "my-project"},
    ]})).contains_exactly({
        "a": ["b"],
        "b": [],
    })

_tests.append(_test_graphs)

def _test_automatic_requirement_cycles(env):
    graphs = [
        {"a": ["b"], "b": ["a"], "x": ["y"], "y": []},
        # The graphs of the other lock files are merged
        {"p": ["q"], "q": ["p", "r"], "r": ["q"], "x": ["y"], "y": ["x"]},
    ]

    env.expect.that_dict(automatic_requirement_cycles(graphs)).contains_exactly({
        "auto_a": ["a", "b"],
        "auto_p": ["p", "q", "r"],
        "auto_x": ["x", "y"],
    })

    # The user groups take in the cycles that have their packages and a
    # package and its extras are in one group, so `p[extra]` takes in the
    # cycle of `p` and with it the other user groups of the cycle.
    env.expect.that_dict(automatic_requirement_cycles(graphs, {
        "mine": ["P[extra]", "z"],
        "other": ["r"],
        "third": ["q"],
    })).contains_exactly({
        "auto_a": ["a", "b"],
        "auto_x": ["x", "y"],
        "mine": ["p[extra]", "z", "r", "q", "p"],
    })

    # A cycle through an extra groups the extra explicitly
    env.expect.that_dict(automatic_requirement_cycles([
        {"a": [], "a[x]": ["a", "b"], "b": ["a[x]"]},
    ])).contains_exactly({
        "auto_a_x": ["a[x]", "b"],
    })

    # The cycles that share a package are one group
    env.expect.that_dict(automatic_requirement_cycles([
        {"a": ["c"], "a[x]": ["a", "b"], "b": ["a[x]"], "c": ["a"], "d": ["e"], "e": ["d"]},
    ])).contains_exactly({
        "auto_a": ["a", "c", "a[x]", "b"],
        "auto_d": ["d", "e"],
    })

    # The requested extras are added for the packages whose extras are not
    # in the graph, e.g. with a pylock.toml
    env.expect.that_dict(automatic_requirement_cycles(
        [{"a": ["b"], "a[x]": ["a"], "b": ["a", "c"], "c": ["b"]}],
        requested_extras = {"a": ["y"], "b": ["Socks"], "d": ["z"]},
    )).contains_exactly({
        "auto_a": ["a", "b", "c", "b[socks]"],
    })

_tests.append(_test_automatic_requirement_cycles)

def _attr(*, automatic = True, uv_lock = None, pylock = None):
    return struct(
        experimental_automatic_requirement_cycles = automatic,
        hub_name = "pypi",
        pylock = pylock,
        uv_lock = uv_lock,
    )

def _test_lock_file_graphs(env):
    files = {
        "empty.lock": {"package": [{"name": "a"}]},
        "pylock.toml": {"packages": [{"dependencies": [{"name": "b"}], "name": "a"}, {"name": "b"}]},
        "uv.lock": {"package": [{"dependencies": [{"name": "b"}], "name": "a"}, {"name": "b"}]},
    }
    warnings = []

    got = lock_file_graphs(
        [
            _attr(uv_lock = "uv.lock"),
            # The same lock file is read once
            _attr(uv_lock = "uv.lock"),
            _attr(pylock = "pylock.toml"),
            _attr(uv_lock = "empty.lock"),
            _attr(),
            _attr(automatic = False, uv_lock = "other.lock"),
        ],
        read = lambda f: f,
        toml_decode = lambda f: files[f],
        warn = warnings.append,
    )
    env.expect.that_collection(got).contains_exactly([
        {"a": ["b"], "b": []},
        {"a": ["b"], "b": []},
    ])
    env.expect.that_int(len(warnings)).equals(2)
    env.expect.that_str(warnings[0]).contains("has no dependency graph")

_tests.append(_test_lock_file_graphs)

def cycles_test_suite(name):
    """Create the test suite.

    Args:
        name: the name of the test suite
    """
    test_suite(name = name, basic_tests = _tests)
