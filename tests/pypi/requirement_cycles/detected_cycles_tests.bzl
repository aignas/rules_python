"""Tests for the groups of the dependency cycles found in a `uv.lock` file.

The groups are found in the `uv.lock` file of the packages and then the
targets are created with them, see `graph.bzl`. The targets must not have
dependency cycles in any branch of the `select` expressions and the `pkg`
target of each package must bring what an installer installs on each
platform.
"""

load("@rules_testing//lib:test_suite.bzl", "test_suite")
load("//python/private/pypi:cycles.bzl", "member_closures", "requirement_cycles", "uv_lock_graph")  # buildifier: disable=bzl-visibility
load("//python/private/pypi:labels.bzl", "group_nodes")  # buildifier: disable=bzl-visibility
load(
    ":graph.bzl",
    "build_graph",
    "expect_contains_installed",
    "expect_cycle",
    "expect_exact_member_closures",
    "expect_installed",
    "expect_no_cycle",
    "pkg",
    "uv_lock",
)

_tests = []

def _all_platforms(packages):
    """Lock the packages with the same version and extras everywhere."""
    return {
        platform: dict(packages)
        for platform in ["linux", "linux_py311", "osx", "windows"]
    }

def _detect(env, *, packages, lock = None, groups = {}, want = None, warnings = [], imprecise = [], legacy = True):
    """Find the groups, create the targets with them and check them.

    Args:
        env: the test env.
        packages: the packages, see `build_graph`.
        lock: the locked packages, see `build_graph`.
        groups: the groups of the user.
        want: {type}`dict[str, list[str]]` the expected groups.
        warnings: {type}`list[str]` the expected warnings.
        imprecise: {type}`list[str]` the packages whose `pkg` target can
            bring more than an installer installs, because the group library
            is shared by all of the packages of the group. Their closures
            of the members are checked to be exact.
        legacy: {type}`bool` whether to check the targets of the vendored
            `requirements.bzl` of `WORKSPACE` too.

    Returns:
        The groups.
    """
    lock_graph = uv_lock_graph(uv_lock(packages, lock))
    got = requirement_cycles(
        lock_graph,
        groups,
        deps_without_extras = True,
    )
    if want != None:
        env.expect.that_dict(got.groups).contains_exactly(want)
    env.expect.that_collection(got.warnings).contains_exactly(warnings)

    # The hub of a `uv.lock` file.
    graph = build_graph(
        packages = packages,
        lock = lock,
        groups = got.groups,
        deps_without_extras = True,
    )
    expect_no_cycle(env, graph)
    env.expect.that_collection(graph.warnings).contains_exactly([])
    for name in packages:
        if name in imprecise:
            expect_contains_installed(env, graph, name)
        else:
            expect_installed(env, graph, name)

    # The members that each package of a group needs are exact, also for
    # the `imprecise` packages.
    for members in got.groups.values():
        group_packages = sorted(group_nodes(members))
        expect_exact_member_closures(
            env,
            graph,
            member_closures(
                lock_graph,
                {p: None for p in group_packages},
                deps_without_extras = True,
            ),
            group_packages,
        )

    if not legacy:
        return got.groups

    # The vendored `requirements.bzl` of `WORKSPACE`, which does not use the
    # markers of the members.
    legacy = build_graph(
        packages = packages,
        lock = lock,
        groups = got.groups,
        legacy = True,
        deps_without_extras = True,
    )
    expect_no_cycle(env, legacy)
    for name in packages:
        expect_contains_installed(env, legacy, name)
    return got.groups

def _test_detected_two_packages(env):
    packages = {
        "a": pkg(requires_dist = ["b"]),
        "b": pkg(requires_dist = ["a"]),
    }
    expect_cycle(env, build_graph(packages = packages, deps_without_extras = True))
    _detect(env, packages = packages, want = {"a": ["a", "b"]})

_tests.append(_test_detected_two_packages)

def _test_detected_three_packages(env):
    _detect(
        env,
        packages = {
            "a": pkg(requires_dist = ["b", "leaf"]),
            "b": pkg(requires_dist = ["c"]),
            "c": pkg(requires_dist = ["a"]),
            "leaf": pkg(),
            "user": pkg(requires_dist = ["b"]),
        },
        want = {"a": ["a", "b", "c"]},
    )

_tests.append(_test_detected_three_packages)

def _test_detected_cycle_through_an_extra(env):
    packages = {
        "a": pkg(requires_dist = ["b; extra == 'x'"], provides_extra = ["x"]),
        "b": pkg(requires_dist = ["a[x]"]),
    }
    lock = _all_platforms({"a": "[x]", "b": ""})
    expect_cycle(env, build_graph(packages = packages, lock = lock, deps_without_extras = True))
    _detect(env, packages = packages, lock = lock, want = {"a": ["a[x]", "b"]})

_tests.append(_test_detected_cycle_through_an_extra)

def _test_detected_no_cycle_through_the_package_without_extras(env):
    # `b` depends on `a` without extras, which does not depend on `b`.
    _detect(
        env,
        packages = {
            "a": pkg(requires_dist = ["b; extra == 'x'"], provides_extra = ["x"]),
            "b": pkg(requires_dist = ["a"]),
        },
        lock = _all_platforms({"a": "[x]", "b": ""}),
        want = {},
    )

_tests.append(_test_detected_no_cycle_through_the_package_without_extras)

def _test_detected_cycle_across_extras_of_two_packages(env):
    _detect(
        env,
        packages = {
            "a": pkg(requires_dist = ["b[y]; extra == 'x'"], provides_extra = ["x"]),
            "b": pkg(requires_dist = ["a[x]; extra == 'y'"], provides_extra = ["y"]),
            "user": pkg(requires_dist = ["a[x]"]),
        },
        lock = _all_platforms({"a": "[x]", "b": "[y]", "user": ""}),
        want = {"a": ["a[x]", "b[y]"]},
        # TODO: in the vendored `requirements.bzl` the `whl` target of `user`
        # does not have the wheel of `b`, because the `_whl[x]` target of
        # `a` does not include the group, which is the same with the groups
        # of `circular_dependencies`.
        legacy = False,
    )

_tests.append(_test_detected_cycle_across_extras_of_two_packages)

def _test_detected_cycle_only_on_linux(env):
    _detect(
        env,
        packages = {
            "a": pkg(requires_dist = ["b"]),
            "b": pkg(requires_dist = ["a; sys_platform == 'linux'"]),
        },
        want = {"a": ["a; sys_platform == 'linux'", "b"]},
    )

_tests.append(_test_detected_cycle_only_on_linux)

def _test_detected_cycle_only_for_one_python_version(env):
    # Only the version of `a` that is locked for Python 3.11 depends on `b`.
    lock = {
        "linux": {"a": "2.0", "b": ""},
        "linux_py311": {"a": "1.0", "b": ""},
        "osx": {"a": "2.0", "b": ""},
        "windows": {"a": "2.0", "b": ""},
    }
    _detect(
        env,
        packages = {
            "a": {
                "1.0": pkg(requires_dist = ["b"]),
                "2.0": pkg(),
            },
            "b": pkg(requires_dist = ["a"]),
        },
        lock = lock,
        want = {"a": [
            "a",
            "b; sys_platform == 'linux' and python_version == '3.11'",
        ]},
    )

_tests.append(_test_detected_cycle_only_for_one_python_version)

def _test_detected_disjoint_cycles(env):
    _detect(
        env,
        packages = {
            "a": pkg(requires_dist = ["b"]),
            "b": pkg(requires_dist = ["a"]),
            "c": pkg(requires_dist = ["d"]),
            "d": pkg(requires_dist = ["c"]),
        },
        want = {"a": ["a", "b"], "c": ["c", "d"]},
    )

_tests.append(_test_detected_disjoint_cycles)

def _test_detected_cross_platform_marker_cycle(env):
    # There is no cycle on any platform, but there is one in the union of the
    # branches of the `select` expressions.
    packages = {
        "a": pkg(requires_dist = ["b; sys_platform == 'linux'"]),
        "b": pkg(requires_dist = ["a; sys_platform == 'win32'"]),
    }
    expect_cycle(env, build_graph(packages = packages, deps_without_extras = True))
    _detect(
        env,
        packages = packages,
        want = {"a": [
            "a; sys_platform == 'win32'",
            "b; sys_platform == 'linux'",
        ]},
    )

_tests.append(_test_detected_cross_platform_marker_cycle)

def _test_detected_cycle_through_the_group_library(env):
    # `z` is not in the cycle of `a[x]` and `b`, but the targets of `a`
    # include the group library, so `b -> z -> a -> group -> b` is a cycle.
    _detect(
        env,
        packages = {
            "a": pkg(requires_dist = ["b; extra == 'x'"], provides_extra = ["x"]),
            "b": pkg(requires_dist = ["a[x]", "z"]),
            "z": pkg(requires_dist = ["a"]),
        },
        lock = _all_platforms({"a": "[x]", "b": "", "z": ""}),
        want = {"a": ["a", "a[x]", "b", "z"]},
        # `z` only needs `a` without extras, but gets the whole group.
        imprecise = ["z"],
    )

_tests.append(_test_detected_cycle_through_the_group_library)

def _test_detected_chain_on_other_platforms(env):
    # On the platforms other than Linux the cycle is a chain `a -> b -> c`,
    # the group library has `b` and `c`, which `c` does not need.
    _detect(
        env,
        packages = {
            "a": pkg(requires_dist = ["b"]),
            "b": pkg(requires_dist = ["c"]),
            "c": pkg(requires_dist = ["a; sys_platform == 'linux'"]),
        },
        want = {"a": ["a; sys_platform == 'linux'", "b", "c"]},
        imprecise = ["c"],
    )

_tests.append(_test_detected_chain_on_other_platforms)

def _test_detected_merged_into_the_user_group(env):
    _detect(
        env,
        packages = {
            "a": pkg(requires_dist = ["b"]),
            "b": pkg(requires_dist = ["a"]),
            "c": pkg(),
        },
        groups = {"mine": ["b", "c"]},
        want = {"mine": ["b", "c", "a"]},
        # The user bundled `c` with the packages of the cycle.
        imprecise = ["a", "b", "c"],
    )

_tests.append(_test_detected_merged_into_the_user_group)

def _test_detected_user_groups_merged(env):
    _detect(
        env,
        packages = {
            "a": pkg(requires_dist = ["b"]),
            "b": pkg(requires_dist = ["a"]),
        },
        groups = {"one": ["a"], "two": ["b"]},
        want = {"one": ["a", "b"]},
        warnings = [
            "The groups 'one', 'two' of 'circular_dependencies' are merged into 'one', because the uv.lock file has a dependency cycle between their packages: a, b",
        ],
    )

_tests.append(_test_detected_user_groups_merged)

def _test_detected_user_group_is_unchanged(env):
    _detect(
        env,
        packages = {
            "a": pkg(requires_dist = ["b"]),
            "b": pkg(requires_dist = ["a; sys_platform == 'linux'"]),
        },
        groups = {"mine": ["a", "b"]},
        want = {"mine": ["a", "b"]},
        imprecise = ["b"],
    )

_tests.append(_test_detected_user_group_is_unchanged)

def _test_detected_name_clash(env):
    _detect(
        env,
        packages = {
            "a": pkg(requires_dist = ["b"]),
            "b": pkg(requires_dist = ["a"]),
            "c": pkg(),
        },
        groups = {"A": ["c"]},
        want = {"A": ["c"], "a_2": ["a", "b"]},
    )

_tests.append(_test_detected_name_clash)

def detected_cycles_test_suite(name):
    """Create the test suite.

    Args:
        name: the name of the test suite
    """
    test_suite(name = name, basic_tests = _tests)
