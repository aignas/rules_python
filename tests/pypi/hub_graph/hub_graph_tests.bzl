"""Tests for the dependency graph of the hub."""

load("@rules_testing//lib:test_suite.bzl", "test_suite")
load("//python/private:normalize_name.bzl", "normalize_name")  # buildifier: disable=bzl-visibility
load("//python/private/pypi:hub_graph.bzl", "hub_graph")  # buildifier: disable=bzl-visibility
load("//python/private/pypi:lock_model.bzl", "lock_dep")  # buildifier: disable=bzl-visibility
load("//python/private/pypi:pep508_env.bzl", pep508_env = "env")  # buildifier: disable=bzl-visibility
load("//python/private/pypi:uv_lock.bzl", "uv_lock_entries")  # buildifier: disable=bzl-visibility

_tests = []

def _graph(packages, extras = {}):
    lock_deps = {}
    for name, deps in packages.items():
        lock_deps[name] = {
            "repo_" + name: struct(version = "1.0", deps = deps, marker = ""),
        }
    return hub_graph(lock_deps = lock_deps, extras = extras)

def _deps(graph, name):
    return graph.packages[name]["variants"][0]["deps"]

def _test_self_extras_without_tables(env):
    # The extras without a table are not visited.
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

def _test_self_extras_markers_of_cycles(env):
    linux = "sys_platform == 'linux'"
    other = "sys_platform != 'linux'"
    graph = _graph({
        "bar": {},
        "foo": {
            "x": [
                lock_dep(name = "foo", extras = ["y"], marker = linux),
                lock_dep(name = "foo", extras = ["y"], marker = other),
            ],
            "y": [
                lock_dep(name = "bar"),
                lock_dep(name = "foo", extras = ["z"], marker = linux),
                lock_dep(name = "foo", extras = ["z"], marker = other),
            ],
            "z": [
                lock_dep(name = "foo", extras = ["y"], marker = linux),
                lock_dep(name = "foo", extras = ["y"], marker = other),
            ],
        },
    })

    # The cycle between `y` and `z` does not widen the markers again.
    env.expect.that_dict(_deps(graph, "foo")).contains_exactly({
        "x": {"bar": "({}) or ({})".format(other, linux)},
        "y": {"bar": ""},
        "z": {"bar": "({}) or ({})".format(other, linux)},
    })

_tests.append(_test_self_extras_markers_of_cycles)

def _test_self_extras_markers_of_forks(env):
    # A forked package whose extras depend on the extras of both of its fork
    # versions, like in a synthetic lock, has the markers of both forks on
    # every edge between its extras. The markers stay small.
    linux = "sys_platform == 'linux'"
    other = "sys_platform != 'linux'"

    def _self(extra):
        return [
            lock_dep(name = "foo", extras = [extra], marker = linux),
            lock_dep(name = "foo", extras = [extra], marker = other),
        ]

    graph = _graph({
        "bar": {},
        "foo": {
            "": _self("e0"),
            "all": _self("e1") + _self("e2"),
            "e0": [lock_dep(name = "bar")],
            "e1": _self("e2") + _self("e3"),
            "e2": _self("e1") + _self("e3"),
            "e3": _self("e0") + _self("e1") + _self("e2"),
        },
    })

    either = "({}) or ({})".format(other, linux)
    env.expect.that_dict(_deps(graph, "foo")).contains_exactly({
        "": {"bar": either},
        "all": {"bar": either},
        "e0": {"bar": ""},
        "e1": {"bar": either},
        "e2": {"bar": either},
        "e3": {"bar": either},
    })

_tests.append(_test_self_extras_markers_of_forks)

def _test_self_extras_markers_are_dep_order_independent(env):
    a = "sys_platform == 'linux'"
    b = "platform_machine == 'x86_64'"
    graph = _graph({
        "bar": {},
        "foo": {
            "p": [lock_dep(name = "foo", extras = ["y"], marker = b)],
            "q": [lock_dep(name = "foo", extras = ["r"])],
            "r": [lock_dep(name = "foo", extras = ["y"], marker = a)],
            "x": [
                lock_dep(name = "foo", extras = ["q"]),
                lock_dep(name = "foo", extras = ["p"], marker = a),
            ],
            "y": [lock_dep(name = "bar")],
        },
    })

    # `y` is reached with `a` through `q` and `r`, which includes the path
    # through `p` with `a` and `b`.
    env.expect.that_dict(_deps(graph, "foo")["x"]).contains_exactly({
        "bar": a,
    })

_tests.append(_test_self_extras_markers_are_dep_order_independent)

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
            "repo_1": struct(version = "1.0", deps = {}, marker = ""),
            "repo_2": struct(version = "2.0", deps = {}, marker = ""),
        }},
        extras = {},
    )

    # The same dependencies of different versions are separate variants, so
    # that the targets have the version in the tags.
    env.expect.that_collection(
        graph.packages["foo"]["variants"],
    ).contains_exactly([
        {"deps": {}, "repos": ["repo_1"], "version": "1.0"},
        {"deps": {}, "repos": ["repo_2"], "version": "2.0"},
    ])

_tests.append(_test_versions_are_variants)

_PLATFORMS = {
    "linux_x86_64": struct(env = pep508_env(
        os = "linux",
        arch = "x86_64",
        python_version = "3.12.0",
    )),
    "osx_aarch64": struct(env = pep508_env(
        os = "osx",
        arch = "aarch64",
        python_version = "3.12.0",
    )),
}

def _pkg(name, version = "1.0", **kwargs):
    return {"name": name, "version": version} | kwargs

def _lock_graph(packages):
    """Build the graph of a uv.lock like the hub does."""
    entries = uv_lock_entries(
        {"package": packages},
        all_platforms = sorted(_PLATFORMS),
        platforms = _PLATFORMS,
        logger = None,
    )
    lock_deps = {}
    for entry in entries:
        if not entry.target_platforms:
            continue
        repos = lock_deps.setdefault(normalize_name(entry.name), {})
        repos["{}-{}".format(entry.name, entry.version)] = struct(
            version = entry.version,
            deps = entry.deps,
            marker = entry.marker,
        )
    return hub_graph(lock_deps = lock_deps, extras = {}).packages

def _variant(repo, deps, version = "1.0"):
    return {"deps": deps, "repos": [repo], "version": version}

# The cases of the graph of a lock file: the packages of the uv.lock and the
# graph that the hub gets. A bug that is found later is a new case.
_CASES = {
    "base_depends_on_own_extra": struct(
        packages = [
            _pkg("a", dependencies = [{"extra": ["x"], "name": "a"}], **{
                "optional-dependencies": {"x": [{"name": "b"}]},
            }),
            _pkg("b"),
        ],
        # `[x]` has nothing that `[]` does not have.
        want = {
            "a": {"extras": ["x"], "variants": [
                _variant("a-1.0", {"": {"b": ""}, "x": {}}),
            ]},
            "b": {"extras": [], "variants": [_variant("b-1.0", {})]},
        },
    ),
    "extras_chain": struct(
        packages = [
            _pkg("a", **{"optional-dependencies": {
                "x": [{"extra": ["y"], "name": "b"}],
            }}),
            _pkg("b", **{"optional-dependencies": {"y": [{"name": "c"}]}}),
            _pkg("c"),
        ],
        want = {
            "a": {"extras": ["x"], "variants": [
                _variant("a-1.0", {"x": {"b[y]": ""}}),
            ]},
            "b": {"extras": ["y"], "variants": [
                _variant("b-1.0", {"y": {"c": ""}}),
            ]},
            "c": {"extras": [], "variants": [_variant("c-1.0", {})]},
        },
    ),
    "forked_versions": struct(
        packages = [
            _pkg(
                "a",
                dependencies = [{"name": "b"}],
                **{"resolution-markers": ["sys_platform == 'linux'"]}
            ),
            _pkg(
                "a",
                version = "2.0",
                **{"resolution-markers": ["sys_platform == 'darwin'"]}
            ),
            _pkg("b"),
        ],
        want = {
            "a": {"extras": [], "variants": [
                _variant("a-1.0", {"": {"b": ""}}),
                _variant("a-2.0", {}, version = "2.0"),
            ]},
            "b": {"extras": [], "variants": [_variant("b-1.0", {})]},
        },
    ),
    "markers": struct(
        packages = [
            _pkg("a", dependencies = [
                {"marker": "sys_platform == 'linux'", "name": "b"},
                {"marker": "sys_platform == 'darwin'", "name": "c"},
            ]),
            _pkg("b"),
            _pkg("c"),
        ],
        want = {
            "a": {"extras": [], "variants": [_variant("a-1.0", {"": {
                "b": "sys_platform == 'linux'",
                "c": "sys_platform == 'darwin'",
            }})]},
            "b": {"extras": [], "variants": [_variant("b-1.0", {})]},
            "c": {"extras": [], "variants": [_variant("c-1.0", {})]},
        },
    ),
    "mutual_own_extras": struct(
        packages = [
            _pkg("a", **{"optional-dependencies": {
                "p": [{"extra": ["q"], "name": "a"}],
                "q": [{"extra": ["p"], "name": "a"}, {"name": "b"}],
            }}),
            _pkg("b"),
        ],
        want = {
            "a": {"extras": ["p", "q"], "variants": [
                _variant("a-1.0", {"p": {"b": ""}, "q": {"b": ""}}),
            ]},
            "b": {"extras": [], "variants": [_variant("b-1.0", {})]},
        },
    ),
    "own_extra": struct(
        packages = [
            _pkg("a", **{"optional-dependencies": {
                "all": [{"extra": ["x"], "name": "a"}],
                "x": [{"name": "b"}],
            }}),
            _pkg("b"),
        ],
        want = {
            "a": {"extras": ["all", "x"], "variants": [
                _variant("a-1.0", {"all": {"b": ""}, "x": {"b": ""}}),
            ]},
            "b": {"extras": [], "variants": [_variant("b-1.0", {})]},
        },
    ),
}

def _test_cases(env):
    for name, case in _CASES.items():
        env.expect.where(case = name).that_dict(
            _lock_graph(case.packages),
        ).contains_exactly(case.want)

_tests.append(_test_cases)

def hub_graph_test_suite(name):
    """Create the test suite.

    Args:
        name: the name of the test suite
    """
    test_suite(name = name, basic_tests = _tests)
