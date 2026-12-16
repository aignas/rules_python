"""Deterministic fuzz tests for the dependency cycles between the PyPI packages.

Small random graphs of packages with extras and markers are created with a
seeded generator. The packages of each strongly connected component of the
union of the dependencies are put in a group, or the hub finds the groups like
the `uv.lock` hubs do, and the targets are expected to have no cycles, no
dangling labels and to bring at least what an installer installs.
"""

load("@rules_testing//lib:test_suite.bzl", "test_suite")
load(
    ":graph.bzl",
    "PLATFORMS",
    "build_graph",
    "closure",
    "expect_contains_installed",
    "expect_no_cycle",
    "pkg",
)

# The number of the graphs that each test creates. It is enough to have
# cycles through the markers and the locked extras in each mode, while each
# graph is created at analysis time, so the test stays fast with
# `--config=fast-tests`.
_GRAPHS = 100

# The markers that the requirements may have.
_MARKERS = [
    # keep-sorted start
    "",
    "python_version < '3.12'",
    "sys_platform == 'linux'",
    # keep-sorted end
]

# The requirements of a package on its own extras, see `_package_graph`.
_SELF_EXTRAS = [
    [],
    ["[y]; extra == 'x'"],
    ["[x]; extra == 'y'"],
    ["[y]; extra == 'x'", "[x]; extra == 'y'"],
    ["[y]; sys_platform == 'linux'"],
    ["[x]", "[y]; extra == 'x'"],
]

_tests = []

def _rand(state, n):
    """Return the next LCG state and a value in `[0, n)`.

    Args:
        state: {type}`int` current generator state.
        n: {type}`int` exclusive upper bound for the generated value.

    Returns:
        {type}`tuple[int, int]` next state and random integer below `n`.
    """
    state = (state * 1103515245 + 12345) % 2147483648
    return state, (state // 65536) % n

def _package_graph(state, self_extras = False):
    """Generate a random package graph, lock table, and cycle groups.

    Args:
        state: {type}`int` current generator state.
        self_extras: {type}`bool` the packages with extras have two extras,
            which may depend on each other, and the package without extras
            may depend on them.

    Returns:
        {type}`tuple` of `(state, packages, lock, groups)` where `state` is
        `int`, `packages` is `dict[str, struct]`, `lock` is
        `dict[str, dict[str, str]]`, and `groups` is `dict[str, list[str]]`.
    """
    state, n = _rand(state, 3)
    names = ["p{}".format(i) for i in range(n + 2)]

    provides = {}
    for name in names:
        state, has_extra = _rand(state, 2)
        provides[name] = ["x"] if has_extra else []
        if has_extra and self_extras:
            provides[name].append("y")

    requires = {name: [] for name in names}
    if self_extras:
        for name in names:
            if not provides[name]:
                continue
            state, kind = _rand(state, len(_SELF_EXTRAS))
            for line in _SELF_EXTRAS[kind]:
                requires[name].append(name + line)
    edges = {name: {} for name in names}
    for name in names:
        for dep in names:
            if dep == name:
                continue
            state, kind = _rand(state, 4)
            if kind == 0:
                continue
            line = dep
            if kind == 2 and provides[dep]:
                line += "[x]"
            state, marker = _rand(state, len(_MARKERS) + 1)
            if marker == len(_MARKERS):
                # Only the extra of the package uses the dependency.
                if not provides[name]:
                    continue
                line += "; extra == 'x'"
            elif _MARKERS[marker]:
                line += "; " + _MARKERS[marker]
            requires[name].append(line)
            edges[name][dep] = None

    packages = {
        name: pkg(
            requires_dist = requires[name],
            provides_extra = provides[name],
        )
        for name in names
    }

    # The extras of the packages of a group are members as well, so that
    # their dependencies are in the group library.
    groups = {}
    for group_name, group in _groups(names, edges).items():
        groups[group_name] = []
        for name in group:
            groups[group_name].append(name)
            groups[group_name].extend(["{}[{}]".format(name, e) for e in provides[name]])

    lock = {}
    for platform in PLATFORMS:
        lock[platform] = {}
        for name in names:
            state, with_extra = _rand(state, 2)
            if with_extra and provides[name]:
                lock[platform][name] = "[x]"
            else:
                lock[platform][name] = ""

    return state, packages, lock, groups

def _reachable(edges, start):
    """Return the nodes reachable from `start`.

    Args:
        edges: {type}`dict[str, dict[str, None]]` adjacency mapping of nodes.
        start: {type}`str` starting node name.

    Returns:
        {type}`dict[str, None]` set of reachable node names.
    """
    seen = {start: None}
    queue = [start]
    for _ in range(len(edges) + 1):
        next_queue = []
        for node in queue:
            for dep in edges[node]:
                if dep not in seen:
                    seen[dep] = None
                    next_queue.append(dep)
        queue = next_queue
    return seen

def _groups(names, edges):
    """Return strongly connected components with more than one package.

    Args:
        names: {type}`list[str]` package names in the graph.
        edges: {type}`dict[str, dict[str, None]]` adjacency mapping of nodes.

    Returns:
        {type}`dict[str, list[str]]` group names mapped to member lists.
    """
    reachable = {name: _reachable(edges, name) for name in names}
    groups = {}
    done = {}
    for name in names:
        if name in done:
            continue
        members = [
            other
            for other in names
            if other in reachable[name] and name in reachable[other]
        ]
        for member in members:
            done[member] = None
        if len(members) > 1:
            groups["g_" + name] = members
    return groups

def _test_fuzz(
        env,
        legacy,
        hub_graph_mode = False,
        self_extras = False,
        auto_groups = False):
    state = 42
    for _ in range(_GRAPHS):
        state, packages, lock, groups = _package_graph(state, self_extras)
        graph = build_graph(
            packages = packages,
            lock = lock,
            groups = {} if auto_groups else groups,
            legacy = legacy,
            hub_graph_mode = hub_graph_mode,
            auto_groups = auto_groups,
        )
        expect_no_cycle(env, graph)
        for name in packages:
            expect_contains_installed(env, graph, name)

def _test_fuzz_hub(env):
    _test_fuzz(env, legacy = False)

_tests.append(_test_fuzz_hub)

def _test_fuzz_hub_graph(env):
    # The hub has the dependency graph like the `uv.lock` hubs.
    _test_fuzz(env, legacy = False, hub_graph_mode = True)

_tests.append(_test_fuzz_hub_graph)

def _test_fuzz_hub_graph_self_extras(env):
    # The extras depend on each other and the package without extras depends
    # on them, which the hub graph resolves.
    _test_fuzz(env, legacy = False, hub_graph_mode = True, self_extras = True)

_tests.append(_test_fuzz_hub_graph_self_extras)

def _test_fuzz_hub_graph_self_extras_auto_groups(env):
    # The cycles between the extras of a package are not groups.
    _test_fuzz(
        env,
        legacy = False,
        hub_graph_mode = True,
        self_extras = True,
        auto_groups = True,
    )

_tests.append(_test_fuzz_hub_graph_self_extras_auto_groups)

def _test_fuzz_hub_graph_auto_groups(env):
    # The hub finds the groups of the cycles like the `uv.lock` hubs.
    _test_fuzz(env, legacy = False, hub_graph_mode = True, auto_groups = True)

_tests.append(_test_fuzz_hub_graph_auto_groups)

def _reversed_packages(packages):
    """The same packages in the reverse order, with reversed deps."""
    ret = {}
    for name in reversed(packages.keys()):
        version = packages[name].versions["1.0"]
        ret[name] = pkg(
            requires_dist = list(reversed(version.requires_dist)),
            provides_extra = version.provides_extra,
        )
    return ret

def _test_fuzz_hub_graph_invariants(env):
    state = 42
    for i in range(_GRAPHS):
        state, packages, lock, groups = _package_graph(state)
        graph = build_graph(
            packages = packages,
            lock = lock,
            groups = groups,
            hub_graph_mode = True,
        )
        reordered = build_graph(
            packages = _reversed_packages(packages),
            lock = lock,
            groups = groups,
            hub_graph_mode = True,
        )
        grouped = {}
        for members in groups.values():
            for member in members:
                grouped[member.partition("[")[0]] = None

        for name in packages:
            # The order of the lock file does not matter.
            for platform in PLATFORMS:
                env.expect.where(
                    graph = i,
                    package = name,
                    platform = platform,
                ).that_collection(
                    closure(reordered, "@pypi//{}:pkg".format(name), platform),
                ).contains_exactly(
                    closure(graph, "@pypi//{}:pkg".format(name), platform),
                )

            # The target of an extra builds on the package without extras.
            extra = "@pypi//{}:[x]".format(name)
            if extra in graph.edges and name not in grouped:
                env.expect.where(graph = i, package = name).that_collection(
                    [e.label for e in graph.edges[extra]],
                ).contains("@pypi//{}:[]".format(name))

_tests.append(_test_fuzz_hub_graph_invariants)

def _test_fuzz_legacy(env):
    _test_fuzz(env, legacy = True)

_tests.append(_test_fuzz_legacy)

def fuzz_test_suite(name):
    """Create the test suite.

    Args:
        name: the name of the test suite
    """
    test_suite(name = name, basic_tests = _tests)
