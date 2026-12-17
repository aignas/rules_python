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
# `whl_<package>_<wheel tags>_<sha256 prefix>__shared` and the cases with the
# same wheel share them.
_CASES = {
    # The cycle `c -> d[x] -> d -> c` is in a group that the hub finds.
    "cycle_group_found": _case(
        target = "@graph_harness_cycle_group//c:[]",
        platform = platform_targets.LINUX_X86_64,
        expected = [
            "whl_c_py3_none_any_33333333__shared",
            "whl_d_py3_none_any_44444444__shared",
            "whl_e_py3_none_any_55555555__shared",
        ],
    ),
    "cycle_group_group": _case(
        target = "@graph_harness_cycle_group//a:[]",
        platform = platform_targets.LINUX_X86_64,
        expected = [
            "whl_a_py3_none_any_11111111__shared",
            "whl_b_py3_none_any_22222222__shared",
        ],
    ),
    "extras_chain_extra": _case(
        target = "@graph_harness_extras_chain//a:[x]",
        platform = platform_targets.LINUX_X86_64,
        expected = [
            "whl_a_py3_none_any_11111111__shared",
            "whl_b_py3_none_any_22222222__shared",
            "whl_c_py3_none_any_33333333__shared",
            "whl_d_py3_none_any_44444444__shared",
        ],
    ),
    "extras_chain_no_extra": _case(
        target = "@graph_harness_extras_chain//b:[]",
        platform = platform_targets.LINUX_X86_64,
        expected = [
            "whl_b_py3_none_any_22222222__shared",
            "whl_c_py3_none_any_33333333__shared",
        ],
    ),
    "forked_versions_linux_x86_64": _case(
        target = "@graph_harness_forked_versions//a:[]",
        platform = platform_targets.LINUX_X86_64,
        expected = [
            "whl_a_py3_none_any_11111111__shared",
            "whl_b_py3_none_any_22222222_linux_aarch64_linux_x86_64__shared",
            "whl_c_py3_none_any_44444444__shared",
        ],
    ),
    "forked_versions_osx_aarch64": _case(
        target = "@graph_harness_forked_versions//a:[]",
        platform = platform_targets.MAC_AARCH64,
        expected = [
            "whl_a_py3_none_any_11111111__shared",
            "whl_b_py3_none_any_33333333_osx_aarch64_windows_x86_64__shared",
        ],
    ),
    "markers_linux_aarch64": _case(
        target = "@graph_harness_markers//a:[]",
        platform = platform_targets.LINUX_AARCH64,
        expected = [
            "whl_a_py3_none_any_11111111__shared",
            "whl_b_py3_none_any_22222222__shared",
            "whl_c_py3_none_any_33333333__shared",
            "whl_d_py3_none_any_44444444__shared",
            "whl_f_py3_none_any_66666666__shared",
        ],
    ),
    "markers_linux_x86_64": _case(
        target = "@graph_harness_markers//a:[]",
        platform = platform_targets.LINUX_X86_64,
        expected = [
            "whl_a_py3_none_any_11111111__shared",
            "whl_b_py3_none_any_22222222__shared",
            "whl_c_py3_none_any_33333333__shared",
            "whl_d_py3_none_any_44444444__shared",
        ],
    ),
    "markers_osx_aarch64": _case(
        target = "@graph_harness_markers//a:[]",
        platform = platform_targets.MAC_AARCH64,
        expected = [
            "whl_a_py3_none_any_11111111__shared",
            "whl_d_py3_none_any_44444444__shared",
        ],
    ),
    "markers_windows_x86_64": _case(
        target = "@graph_harness_markers//a:[]",
        platform = platform_targets.WINDOWS_X86_64,
        expected = [
            "whl_a_py3_none_any_11111111__shared",
            "whl_d_py3_none_any_44444444__shared",
            "whl_g_py3_none_any_77777777__shared",
        ],
    ),
    "mixed_platforms_linux_x86_64": _case(
        target = "@graph_harness_mixed_platforms//b:[]",
        platform = platform_targets.LINUX_X86_64,
        expected = [
            "whl_a_py3_none_manylinux_2_17_x86_64_11111111__shared",
            "whl_b_py3_none_any_22222222__shared",
            "whl_c_py3_none_any_33333333__shared",
        ],
    ),
    "mixed_platforms_osx_aarch64": _case(
        target = "@graph_harness_mixed_platforms//d:[]",
        platform = platform_targets.MAC_AARCH64,
        expected = [
            "whl_d_py3_none_macosx_11_0_arm64_44444444__shared",
        ],
    ),
    "self_extras_all": _case(
        target = "@graph_harness_self_extras//p:[all]",
        platform = platform_targets.MAC_AARCH64,
        expected = [
            "whl_p_py3_none_any_11111111__shared",
            "whl_q_py3_none_any_22222222__shared",
            "whl_r_py3_none_any_33333333__shared",
            "whl_s_py3_none_any_44444444__shared",
        ],
    ),
    "self_extras_core": _case(
        target = "@graph_harness_self_extras//p:[core]",
        platform = platform_targets.MAC_AARCH64,
        expected = [
            "whl_p_py3_none_any_11111111__shared",
            "whl_q_py3_none_any_22222222__shared",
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
