"""Tests for the resolver of the uv `conflicts` variants of a hub."""

load("@bazel_skylib//rules:common_settings.bzl", "bool_flag", "string_flag")
load("@rules_testing//lib:analysis_test.bzl", "analysis_test")
load("@rules_testing//lib:test_suite.bzl", "test_suite")
load("@rules_testing//lib:truth.bzl", "matching")
load("//python/private:common_labels.bzl", "labels")  # buildifier: disable=bzl-visibility
load("//python/private/pypi:variants.bzl", "variant_item_setting", "variant_resolver")  # buildifier: disable=bzl-visibility

_tests = []

# A CPU and a CUDA extra, and a dev and a docs group, where the `dev` group is
# enabled by default and conflicts with the CUDA extra.
_FLAGS = {
    "extra_cpu": ["extra_proj_cpu"],
    "extra_cu": ["extra_proj_cu"],
    "extra_proj_cpu": ["extra_proj_cpu"],
    "extra_proj_cu": ["extra_proj_cu"],
    "group_dev": ["group_proj_dev"],
    "group_docs": ["group_proj_docs"],
}
_SETS = [
    "extra_proj_cpu,extra_proj_cu",
    "group_proj_dev,group_proj_docs",
    "extra_proj_cu,group_proj_dev",
]
_VARIANTS = {
    "0": ["group_proj_dev"],
    "1": [],
    "2": ["extra_proj_cpu", "group_proj_dev"],
    "3": ["extra_proj_cu"],
    "4": ["group_proj_docs"],
}

def _flag(name):
    return str(Label(":" + name))

def _resolver(name, **kwargs):
    variant_resolver(
        name = name,
        bool_flags = {_flag(flag): flag for flag in _FLAGS},
        defaults = ["group_proj_dev"],
        flags = _FLAGS,
        hub = "pypi",
        sets = _SETS,
        string_flag = _flag("_variants"),
        variants = _VARIANTS,
        venvs = {"my_venv": "4"},
        **kwargs
    )

def _variant_test(name, *, want, config_settings):
    def _impl(env, target):
        env.expect.that_str(target[config_common.FeatureFlagInfo].value).equals(want)

    _resolver(name = name + "_subject")
    analysis_test(
        name = name,
        impl = _impl,
        target = name + "_subject",
        config_settings = config_settings,
    )

def _failure_test(name, *, want, config_settings):
    def _impl(env, target):
        env.expect.that_target(target).failures().contains_predicate(
            matching.str_matches(want),
        )

    _resolver(name = name + "_subject", tags = ["manual"])
    analysis_test(
        name = name,
        impl = _impl,
        target = name + "_subject",
        config_settings = config_settings,
        expect_failure = True,
    )

def _test_default(name):
    _variant_test(name, want = "0", config_settings = {})

_tests.append(_test_default)

def _test_bool_flag(name):
    # The CUDA extra conflicts with the default group.
    _variant_test(name, want = "3", config_settings = {_flag("extra_cu"): True})

_tests.append(_test_bool_flag)

def _test_string_flag(name):
    _variant_test(name, want = "2", config_settings = {_flag("_variants"): "extra_proj_cpu"})

_tests.append(_test_string_flag)

def _test_string_and_bool_flags(name):
    # The same item through both flags is fine.
    _variant_test(name, want = "3", config_settings = {
        _flag("_variants"): " extra_cu,",
        _flag("extra_proj_cu"): True,
    })

_tests.append(_test_string_and_bool_flags)

def _test_venv_wins(name):
    _variant_test(name, want = "4", config_settings = {
        _flag("extra_cu"): True,
        labels.VENV: "my_venv",
    })

_tests.append(_test_venv_wins)

def _test_other_venv(name):
    # The venvs of the other hubs are ignored.
    _variant_test(name, want = "3", config_settings = {
        _flag("extra_cu"): True,
        labels.VENV: "other_venv",
    })

_tests.append(_test_other_venv)

def _test_conflicting_flags(name):
    _failure_test(
        name,
        want = "*Conflicting variants are active simultaneously: --@pypi//_variants:extra_cpu and --@pypi//_variants=extra_cu. Only one variant from each conflict set may be enabled at a time.*",
        config_settings = {
            _flag("extra_cpu"): True,
            _flag("_variants"): "extra_cu",
        },
    )

_tests.append(_test_conflicting_flags)

def _test_conflicting_overlapping_sets(name):
    _failure_test(
        name,
        want = "*Conflicting variants are active simultaneously: --@pypi//_variants:group_dev and --@pypi//_variants=extra_cu.*",
        config_settings = {
            _flag("_variants"): "extra_cu",
            _flag("group_dev"): True,
        },
    )

_tests.append(_test_conflicting_overlapping_sets)

def _test_unknown_token(name):
    _failure_test(
        name,
        want = "*@pypi//_variants selects unknown variant 'extra_gpu' (expected one of: extra_cpu, extra_cu, *",
        config_settings = {_flag("_variants"): "extra_gpu"},
    )

_tests.append(_test_unknown_token)

def _test_no_variant(name):
    # The hub has no variant with both of the items.
    _failure_test(
        name,
        want = "*The uv conflicts items extra_proj_cpu, group_proj_docs of the hub 'pypi' are not one of the variants*",
        config_settings = {
            _flag("extra_cpu"): True,
            _flag("group_docs"): True,
        },
    )

_tests.append(_test_no_variant)

def _test_item_setting(name):
    def _impl(env, target):
        env.expect.that_str(target[config_common.FeatureFlagInfo].value).equals("true")

    _resolver(name = name + "_resolver")
    variant_item_setting(
        name = name + "_subject",
        resolver = name + "_resolver",
        variants = ["2", "3"],
    )
    analysis_test(
        name = name,
        impl = _impl,
        target = name + "_subject",
        config_settings = {_flag("extra_cu"): True},
    )

_tests.append(_test_item_setting)

def variants_test_suite(name):
    """Create the test suite.

    Args:
        name: the name of the test suite
    """
    string_flag(name = "_variants", build_setting_default = "")
    for flag in _FLAGS:
        bool_flag(name = flag, build_setting_default = False)
    test_suite(name = name, tests = _tests)
