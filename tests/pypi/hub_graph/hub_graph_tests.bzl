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
            "repo_" + name: struct(version = "1.0", deps = deps),
        }
    return hub_graph(lock_deps = lock_deps, extras = extras)

def _deps(graph, name):
    return graph.packages[name]["variants"][0]["deps"]

def _test_self_extras_without_tables(env):
    # The extras without a table add no dependencies.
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

def _test_self_extras_direct_edges(env):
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

_tests.append(_test_self_extras_direct_edges)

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

def _test_self_extras_dense_with_base(env):
    # The package without extras depends on most of the extras, so all of
    # the targets are one component with the package without extras, which
    # has all of the dependencies.
    reqs = {
        "": ["a", "b", "c", "d"],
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
    deps["a"].append(lock_dep(name = "baz", marker = "sys_platform == 'linux'"))
    graph = _graph({"bar": {}, "baz": {}, "foo": deps})

    want = {e: {} for e in reqs}
    want[""] = {"bar": "", "baz": "sys_platform == 'linux'"}
    env.expect.that_dict(_deps(graph, "foo")).contains_exactly(want)

_tests.append(_test_self_extras_dense_with_base)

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
        # `[all]` depends on the target of `[x]`.
        want = {
            "a": {"extras": ["all", "x"], "variants": [
                _variant("a-1.0", {"all": {"a[x]": ""}, "x": {"b": ""}}),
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
