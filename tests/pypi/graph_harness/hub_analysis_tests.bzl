"""Analysis tests of the hubs of the graph harness for each platform.

Each whl repository of the graph harness has a `py_library` with one file
named after the repository, so the transitive sources of a hub target tell
which whl repositories the target uses on a platform, see README.md.
"""

load("@rules_testing//lib:analysis_test.bzl", "analysis_test")
load("//python:py_info.bzl", "PyInfo")
load("//python/private:common_labels.bzl", "labels")  # buildifier: disable=bzl-visibility
load("//tests/support/platforms:platforms.bzl", "platform_targets")

def _case(*, target, platform, expected):
    """Return a test case.

    Args:
        target: {type}`str` the hub target.
        platform: {type}`Label` the target platform.
        expected: {type}`list[str]` the whl repositories in the sources of
            the target.

    Returns:
        {type}`struct` the case.
    """
    config_settings = {
        "//command_line_option:platforms": [str(platform)],
        labels.PYTHON_VERSION: "3.12",
    }
    return struct(
        # dict[str, Any]: the `config_settings` of the analysis test.
        config_settings = config_settings,
        # list[str]: the expected whl repositories.
        expected = expected,
        # str: the hub target.
        target = target,
    )

# dict[str name, struct]: the hub target, the platform and the expected whl
# repositories of each test. The whl repositories are named
# `graph_harness_<case>_312_<package>_<wheel tags>_<sha256 prefix>`.
_CASES = {
    # The cycle `c -> d[x] -> d -> c` is in a group that the hub finds.
    "cycle_group_found": _case(
        target = "@graph_harness_cycle_group//c:[]",
        platform = platform_targets.LINUX_X86_64,
        expected = [
            "graph_harness_cycle_group_312_c_py3_none_any_33333333",
            "graph_harness_cycle_group_312_d_py3_none_any_44444444",
            "graph_harness_cycle_group_312_e_py3_none_any_55555555",
        ],
    ),
    "cycle_group_group": _case(
        target = "@graph_harness_cycle_group//a:[]",
        platform = platform_targets.LINUX_X86_64,
        expected = [
            "graph_harness_cycle_group_312_a_py3_none_any_11111111",
            "graph_harness_cycle_group_312_b_py3_none_any_22222222",
        ],
    ),
    "extras_chain_extra": _case(
        target = "@graph_harness_extras_chain//a:[x]",
        platform = platform_targets.LINUX_X86_64,
        expected = [
            "graph_harness_extras_chain_312_a_py3_none_any_11111111",
            "graph_harness_extras_chain_312_b_py3_none_any_22222222",
            "graph_harness_extras_chain_312_c_py3_none_any_33333333",
            "graph_harness_extras_chain_312_d_py3_none_any_44444444",
        ],
    ),
    "extras_chain_no_extra": _case(
        target = "@graph_harness_extras_chain//b:[]",
        platform = platform_targets.LINUX_X86_64,
        expected = [
            "graph_harness_extras_chain_312_b_py3_none_any_22222222",
            "graph_harness_extras_chain_312_c_py3_none_any_33333333",
        ],
    ),
    "forked_versions_linux_x86_64": _case(
        target = "@graph_harness_forked_versions//a:[]",
        platform = platform_targets.LINUX_X86_64,
        expected = [
            "graph_harness_forked_versions_312_a_py3_none_any_11111111",
            "graph_harness_forked_versions_312_b_py3_none_any_22222222_linux_aarch64_linux_x86_64",
            "graph_harness_forked_versions_312_c_py3_none_any_44444444",
        ],
    ),
    "forked_versions_osx_aarch64": _case(
        target = "@graph_harness_forked_versions//a:[]",
        platform = platform_targets.MAC_AARCH64,
        expected = [
            "graph_harness_forked_versions_312_a_py3_none_any_11111111",
            "graph_harness_forked_versions_312_b_py3_none_any_33333333_osx_aarch64_windows_x86_64",
        ],
    ),
    "markers_linux_aarch64": _case(
        target = "@graph_harness_markers//a:[]",
        platform = platform_targets.LINUX_AARCH64,
        expected = [
            "graph_harness_markers_312_a_py3_none_any_11111111",
            "graph_harness_markers_312_b_py3_none_any_22222222",
            "graph_harness_markers_312_c_py3_none_any_33333333",
            "graph_harness_markers_312_d_py3_none_any_44444444",
            "graph_harness_markers_312_f_py3_none_any_66666666",
        ],
    ),
    "markers_linux_x86_64": _case(
        target = "@graph_harness_markers//a:[]",
        platform = platform_targets.LINUX_X86_64,
        expected = [
            "graph_harness_markers_312_a_py3_none_any_11111111",
            "graph_harness_markers_312_b_py3_none_any_22222222",
            "graph_harness_markers_312_c_py3_none_any_33333333",
            "graph_harness_markers_312_d_py3_none_any_44444444",
        ],
    ),
    "markers_osx_aarch64": _case(
        target = "@graph_harness_markers//a:[]",
        platform = platform_targets.MAC_AARCH64,
        expected = [
            "graph_harness_markers_312_a_py3_none_any_11111111",
            "graph_harness_markers_312_d_py3_none_any_44444444",
        ],
    ),
    "markers_windows_x86_64": _case(
        target = "@graph_harness_markers//a:[]",
        platform = platform_targets.WINDOWS_X86_64,
        expected = [
            "graph_harness_markers_312_a_py3_none_any_11111111",
            "graph_harness_markers_312_d_py3_none_any_44444444",
            "graph_harness_markers_312_g_py3_none_any_77777777",
        ],
    ),
    "mixed_platforms_linux_x86_64": _case(
        target = "@graph_harness_mixed_platforms//b:[]",
        platform = platform_targets.LINUX_X86_64,
        expected = [
            "graph_harness_mixed_platforms_312_a_py3_none_manylinux_2_17_x86_64_11111111",
            "graph_harness_mixed_platforms_312_b_py3_none_any_22222222",
            "graph_harness_mixed_platforms_312_c_py3_none_any_33333333",
        ],
    ),
    "mixed_platforms_osx_aarch64": _case(
        target = "@graph_harness_mixed_platforms//d:[]",
        platform = platform_targets.MAC_AARCH64,
        expected = [
            "graph_harness_mixed_platforms_312_d_py3_none_macosx_11_0_arm64_44444444",
        ],
    ),
    "self_extras_all": _case(
        target = "@graph_harness_self_extras//p:[all]",
        platform = platform_targets.MAC_AARCH64,
        expected = [
            "graph_harness_self_extras_312_p_py3_none_any_11111111",
            "graph_harness_self_extras_312_q_py3_none_any_22222222",
            "graph_harness_self_extras_312_r_py3_none_any_33333333",
            "graph_harness_self_extras_312_s_py3_none_any_44444444",
        ],
    ),
    "self_extras_core": _case(
        target = "@graph_harness_self_extras//p:[core]",
        platform = platform_targets.MAC_AARCH64,
        expected = [
            "graph_harness_self_extras_312_p_py3_none_any_11111111",
            "graph_harness_self_extras_312_q_py3_none_any_22222222",
        ],
    ),
}

def _whl_repos(target):
    """Return the sorted whl repositories in the sources of the target."""
    repos = {}
    for f in target[PyInfo].transitive_sources.to_list():
        repos[f.basename.removesuffix(".py")] = None
    return sorted(repos)

def _hub_test_impl(env, target):
    env.expect.that_collection(
        _whl_repos(target),
    ).contains_exactly(env.ctx.attr.expected)

def _hub_tests(name):
    """Create a test for each of the `_CASES`.

    Args:
        name: {type}`str` the name of the `test_suite`.
    """
    tests = []
    for test_name, case in _CASES.items():
        analysis_test(
            name = test_name,
            impl = _hub_test_impl,
            target = case.target,
            config_settings = case.config_settings,
            attrs = {"expected": attr.string_list()},
            attr_values = {"expected": case.expected},
        )
        tests.append(test_name)
    native.test_suite(name = name, tests = tests)

def hub_analysis_test_suite(name):
    """Create the analysis tests of the hubs.

    Args:
        name: {type}`str` the name of the `test_suite`.
    """
    _hub_tests(name)
