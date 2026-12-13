"""Tests for the parsing of the uv `conflicts`."""

load("@rules_testing//lib:test_suite.bzl", "test_suite")
load("//python/private/pypi:pep508_evaluate.bzl", "evaluate")  # buildifier: disable=bzl-visibility
load("//python/private/pypi:uv_conflicts.bzl", "uv_conflicts")  # buildifier: disable=bzl-visibility

_tests = []

# The conflicts of a project with two overlapping sets: a CPU and a CUDA
# extra, and the CUDA extra and a test group.
_CONFLICTS = [
    [
        {"extra": "cpu", "package": "My_Project"},
        {"extra": "cu124", "package": "My_Project"},
    ],
    [
        {"extra": "cu124", "package": "My_Project"},
        {"group": "Test.Cpu", "package": "My_Project"},
    ],
    [
        {"package": "app-a"},
        {"package": "app-b"},
    ],
]

def _test_parse(env):
    got = uv_conflicts.parse(_CONFLICTS)

    env.expect.that_collection(got.sets).contains_exactly([
        ["extra_my-project_cpu", "extra_my-project_cu124"],
        ["extra_my-project_cu124", "group_my-project_test-cpu"],
        ["package_app-a", "package_app-b"],
    ]).in_order()
    env.expect.that_dict(got.rivals).contains_exactly({
        "extra_my-project_cpu": ["extra_my-project_cu124"],
        "extra_my-project_cu124": ["extra_my-project_cpu", "group_my-project_test-cpu"],
        "group_my-project_test-cpu": ["extra_my-project_cu124"],
        "package_app-a": ["package_app-b"],
        "package_app-b": ["package_app-a"],
    })

    # The uv encoding has the length of the canonical name of the package.
    env.expect.that_dict({
        qname: item.token
        for qname, item in got.items.items()
    }).contains_exactly({
        "extra_my-project_cpu": "extra-10-my-project-cpu",
        "extra_my-project_cu124": "extra-10-my-project-cu124",
        "group_my-project_test-cpu": "group-10-my-project-test-cpu",
        "package_app-a": "project-5-app-a",
        "package_app-b": "project-5-app-b",
    })

    item = got.items["group_my-project_test-cpu"]
    env.expect.that_str(item.kind).equals("group")
    env.expect.that_str(item.package).equals("my-project")
    env.expect.that_str(item.name).equals("test-cpu")
    env.expect.that_str(got.items["package_app-a"].kind).equals("project")
    env.expect.that_str(got.items["package_app-a"].name).equals("")

_tests.append(_test_parse)

def _test_parse_empty(env):
    env.expect.that_bool(uv_conflicts.parse(None) == None).equals(True)
    env.expect.that_bool(uv_conflicts.parse([]) == None).equals(True)

_tests.append(_test_parse_empty)

def _test_default_selection(env):
    conflicts = uv_conflicts.parse([
        [
            {"group": "dj52", "package": "proj"},
            {"group": "dj61", "package": "proj"},
        ],
        [
            {"group": "dev", "package": "proj"},
            {"group": "lint", "package": "proj"},
        ],
        [
            {"extra": "cpu", "package": "proj"},
            {"extra": "gpu", "package": "proj"},
        ],
        [
            {"group": "dev", "package": "other"},
            {"group": "docs", "package": "other"},
        ],
    ])

    # Nothing is enabled, if no item of a set is a default group of the owner.
    env.expect.that_collection(uv_conflicts.default_selection(
        conflicts,
        owner = "proj",
        default_groups = [],
    )).contains_exactly([])

    # The uv default is the `dev` group, only the groups of the owner count.
    env.expect.that_collection(uv_conflicts.default_selection(
        conflicts,
        owner = "Proj",
        default_groups = ["dev"],
    )).contains_exactly(["group_proj_dev"])

    # A set with two default groups has no default.
    env.expect.that_collection(uv_conflicts.default_selection(
        conflicts,
        owner = "proj",
        default_groups = ["dev", "lint", "DJ52"],
    )).contains_exactly(["group_proj_dj52"])

    # The extras are never enabled by default.
    env.expect.that_collection(uv_conflicts.default_selection(
        conflicts,
        owner = "proj",
        default_groups = "all",
    )).contains_exactly([])

    # A workspace without a root project has no defaults.
    env.expect.that_collection(uv_conflicts.default_selection(
        conflicts,
        owner = None,
        default_groups = ["dev"],
    )).contains_exactly([])

_tests.append(_test_default_selection)

def _test_default_selection_overlapping(env):
    conflicts = uv_conflicts.parse([
        [
            {"group": "a", "package": "proj"},
            {"group": "x", "package": "proj"},
        ],
        [
            {"group": "b", "package": "proj"},
            {"group": "y", "package": "proj"},
        ],
        [
            {"group": "a", "package": "proj"},
            {"group": "b", "package": "proj"},
        ],
    ])

    # `a` and `b` are the defaults of the first two sets, but they cannot be
    # enabled together.
    env.expect.that_collection(uv_conflicts.default_selection(
        conflicts,
        owner = "proj",
        default_groups = ["a", "b"],
    )).contains_exactly([])

    env.expect.that_collection(uv_conflicts.default_selection(
        conflicts,
        owner = "proj",
        default_groups = ["a", "y"],
    )).contains_exactly(["group_proj_a", "group_proj_y"])

_tests.append(_test_default_selection_overlapping)

def _test_check_selection(env):
    conflicts = uv_conflicts.parse(_CONFLICTS)

    env.expect.that_bool(uv_conflicts.check_selection(conflicts, []) == None).equals(True)
    env.expect.that_bool(uv_conflicts.check_selection(
        conflicts,
        ["extra_my-project_cpu", "group_my-project_test-cpu", "package_app-a"],
    ) == None).equals(True)
    env.expect.that_str(uv_conflicts.check_selection(
        conflicts,
        ["extra_my-project_cpu", "extra_my-project_cu124"],
    )).equals(
        "Only one item of a conflict set can be enabled at a time, got " +
        "extra_my-project_cpu, extra_my-project_cu124 of the set " +
        "extra_my-project_cpu, extra_my-project_cu124",
    )
    env.expect.that_str(uv_conflicts.check_selection(
        conflicts,
        ["extra_my-project_gpu"],
    )).equals(
        "Unknown conflict items extra_my-project_gpu, the valid ones are: " +
        "extra_my-project_cpu, extra_my-project_cu124, " +
        "group_my-project_test-cpu, package_app-a, package_app-b",
    )

_tests.append(_test_check_selection)

def _test_active_tokens_and_inactive_tables(env):
    conflicts = uv_conflicts.parse(_CONFLICTS)
    selection = ["extra_my-project_cu124", "package_app-a"]

    env.expect.that_collection(uv_conflicts.active_tokens(conflicts, selection)).contains_exactly([
        "extra-10-my-project-cu124",
        "project-5-app-a",
    ]).in_order()

    # The workspace members are not tables of the lock file.
    env.expect.that_dict(uv_conflicts.inactive_tables(conflicts, selection)).contains_exactly({
        ("my-project", "extra", "cpu"): None,
        ("my-project", "group", "test-cpu"): None,
    })

_tests.append(_test_active_tokens_and_inactive_tables)

def _test_markers(env):
    """The uv markers evaluate with the tokens as the `extra` values."""
    conflicts = uv_conflicts.parse(_CONFLICTS)
    cpu = "extra == 'extra-10-my-project-cpu'"
    not_cpu = "extra != 'extra-10-my-project-cpu'"

    # uv also writes the impossible combinations, they are false.
    both = "(extra == 'extra-10-my-project-cpu' and extra == 'extra-10-my-project-cu124')"
    linux = "sys_platform == 'linux'"
    cases = [
        ([], cpu, False),
        ([], not_cpu, True),
        ([], both, False),
        (["extra_my-project_cpu"], cpu, True),
        (["extra_my-project_cpu"], not_cpu, False),
        (["extra_my-project_cpu"], both, False),
        (["extra_my-project_cpu"], "{} and {}".format(linux, cpu), True),
        (["extra_my-project_cu124"], "{} or {}".format(cpu, both), False),
    ]
    for selection, marker, want in cases:
        got = evaluate(
            marker,
            env = {
                "extra": uv_conflicts.active_tokens(conflicts, selection),
                "sys_platform": "linux",
            },
        )
        env.expect.where(
            selection = selection,
            marker = marker,
        ).that_bool(got).equals(want)

_tests.append(_test_markers)

def _test_resolve(env):
    conflicts = uv_conflicts.parse(_CONFLICTS)

    # The defaults apply unless they conflict with an enabled item.
    env.expect.that_collection(uv_conflicts.resolve(
        conflicts,
        explicit = ["package_app-b"],
        defaults = ["group_my-project_test-cpu"],
    )).contains_exactly(["group_my-project_test-cpu", "package_app-b"]).in_order()
    env.expect.that_collection(uv_conflicts.resolve(
        conflicts,
        explicit = ["extra_my-project_cu124"],
        defaults = ["group_my-project_test-cpu"],
    )).contains_exactly(["extra_my-project_cu124"])

_tests.append(_test_resolve)

def _test_variants(env):
    conflicts = uv_conflicts.parse(_CONFLICTS)

    # All of the combinations without two items of one set, the default
    # first.
    got = uv_conflicts.variants(conflicts, defaults = ["group_my-project_test-cpu"])
    env.expect.that_collection(got[0]).contains_exactly(["group_my-project_test-cpu"])
    env.expect.that_collection([",".join(v) for v in got]).contains_exactly([
        "group_my-project_test-cpu",
        "",
        "extra_my-project_cpu",
        "extra_my-project_cpu,group_my-project_test-cpu",
        "extra_my-project_cpu,group_my-project_test-cpu,package_app-a",
        "extra_my-project_cpu,group_my-project_test-cpu,package_app-b",
        "extra_my-project_cpu,package_app-a",
        "extra_my-project_cpu,package_app-b",
        "extra_my-project_cu124",
        "extra_my-project_cu124,package_app-a",
        "extra_my-project_cu124,package_app-b",
        "group_my-project_test-cpu,package_app-a",
        "group_my-project_test-cpu,package_app-b",
        "package_app-a",
        "package_app-b",
    ])

def _test_variants_many(env):
    # 2^7 combinations are too many, so there is one variant per item.
    conflicts = uv_conflicts.parse([
        [
            {"group": "a{}".format(i), "package": "proj"},
            {"group": "b{}".format(i), "package": "proj"},
        ]
        for i in range(7)
    ])
    got = uv_conflicts.variants(
        conflicts,
        defaults = ["group_proj_a0"],
        venvs = {"both": ["group_proj_b1", "group_proj_b2"]},
    )
    env.expect.that_collection([",".join(v) for v in got]).contains_exactly(
        ["group_proj_a0"] +
        ["group_proj_a0,group_proj_a{}".format(i) for i in range(1, 7)] +
        ["group_proj_a0,group_proj_b{}".format(i) for i in range(1, 7)] +
        ["group_proj_b0", "group_proj_b1,group_proj_b2"],
    )

_tests.append(_test_variants)
_tests.append(_test_variants_many)

def _test_flags(env):
    conflicts = uv_conflicts.parse(_CONFLICTS + [[
        {"extra": "cpu", "package": "other"},
        {"extra": "gpu", "package": "other"},
    ]])
    env.expect.that_dict(uv_conflicts.flags(conflicts)).contains_exactly({
        "extra_cpu": ["extra_my-project_cpu", "extra_other_cpu"],
        "extra_cu124": ["extra_my-project_cu124"],
        "extra_gpu": ["extra_other_gpu"],
        "extra_my-project_cpu": ["extra_my-project_cpu"],
        "extra_my-project_cu124": ["extra_my-project_cu124"],
        "extra_other_cpu": ["extra_other_cpu"],
        "extra_other_gpu": ["extra_other_gpu"],
        "group_my-project_test-cpu": ["group_my-project_test-cpu"],
        "group_test-cpu": ["group_my-project_test-cpu"],
        "package_app-a": ["package_app-a"],
        "package_app-b": ["package_app-b"],
    })

_tests.append(_test_flags)

def uv_conflicts_test_suite(name):
    """Create the test suite.

    Args:
        name: the name of the test suite
    """
    test_suite(name = name, basic_tests = _tests)
