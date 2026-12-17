"""Tests for the dependencies of the packages of the hub."""

load("@rules_testing//lib:test_suite.bzl", "test_suite")
load("//python/private:normalize_name.bzl", "normalize_name")  # buildifier: disable=bzl-visibility
load("//python/private/pypi:hub_graph.bzl", "hub_graph")  # buildifier: disable=bzl-visibility
load("//python/private/pypi:lock_model.bzl", "lock_dep")  # buildifier: disable=bzl-visibility
load("//python/private/pypi:pep508_env.bzl", pep508_env = "env")  # buildifier: disable=bzl-visibility
load("//python/private/pypi:uv_lock.bzl", "uv_lock_entries")  # buildifier: disable=bzl-visibility

_tests = []

def _graph(packages, extras = {}, **kwargs):
    lock_deps = {}
    for name, deps in packages.items():
        lock_deps[name] = {
            "repo_" + name: struct(version = "1.0", deps = deps, marker = ""),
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
            "bar": {
                "repo_bar": struct(version = "1.0", deps = {}, marker = ""),
            },
            "foo": {
                "repo_1": struct(
                    version = "1.0",
                    deps = {"": [
                        lock_dep(name = "bar", marker = "python_version < '4'"),
                    ]},
                    marker = linux,
                ),
                "repo_2": struct(version = "2.0", deps = {}, marker = "os_name == 'nt'"),
            },
        },
        extras = {},
    )

    # The edges of each version get the marker of its platforms, so the
    # versions are used together and there is no version tag.
    env.expect.that_dict(graph.packages["foo"]).contains_exactly({
        "provides_extra": [],
        "requires_dist": [
            "bar; (sys_platform == 'linux') and (python_version < '4')",
        ],
        "tags": [],
    })

_tests.append(_test_versions)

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
            "a": {"provides_extra": ["x"], "requires_dist": ["a[x]", "b; extra == \"x\""], "tags": ["pypi_version=1.0"]},
            "b": {"provides_extra": [], "requires_dist": [], "tags": ["pypi_version=1.0"]},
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
            "a": {"provides_extra": ["x"], "requires_dist": ["b[y]; extra == \"x\""], "tags": ["pypi_version=1.0"]},
            "b": {"provides_extra": ["y"], "requires_dist": ["c; extra == \"y\""], "tags": ["pypi_version=1.0"]},
            "c": {"provides_extra": [], "requires_dist": [], "tags": ["pypi_version=1.0"]},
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
            "a": {"provides_extra": [], "requires_dist": [
                "b; sys_platform == 'linux'",
            ], "tags": []},
            "b": {"provides_extra": [], "requires_dist": [], "tags": ["pypi_version=1.0"]},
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
            "a": {"provides_extra": [], "requires_dist": [
                "b; sys_platform == 'linux'",
                "c; sys_platform == 'darwin'",
            ], "tags": ["pypi_version=1.0"]},
            "b": {"provides_extra": [], "requires_dist": [], "tags": ["pypi_version=1.0"]},
            "c": {"provides_extra": [], "requires_dist": [], "tags": ["pypi_version=1.0"]},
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
            "a": {"provides_extra": ["p", "q"], "requires_dist": [
                "a[p]; extra == \"q\"",
                "a[q]; extra == \"p\"",
                "b; extra == \"q\"",
            ], "tags": ["pypi_version=1.0"]},
            "b": {"provides_extra": [], "requires_dist": [], "tags": ["pypi_version=1.0"]},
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
            "a": {"provides_extra": ["all", "x"], "requires_dist": [
                "a[x]; extra == \"all\"",
                "b; extra == \"x\"",
            ], "tags": ["pypi_version=1.0"]},
            "b": {"provides_extra": [], "requires_dist": [], "tags": ["pypi_version=1.0"]},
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
