"""Analysis tests for the targets that `whl_library_targets` creates.

The `testdata/` packages are laid out like extracted `whl_library`
repositories and call the real macro, so these tests check what its `glob()`
calls match on real files. The unit tests in `//tests/pypi/whl_library_srcs`
cover the same macro with a mocked `glob()`.
"""

load("@rules_testing//lib:analysis_test.bzl", "analysis_test")
load("@rules_testing//lib:test_suite.bzl", "test_suite")
load("//python:py_info.bzl", "PyInfo")
load("//python/private:common_labels.bzl", "labels")  # buildifier: disable=bzl-visibility
load("//tests/support:py_info_subject.bzl", "py_info_subject")
load("//tests/support/platforms:platforms.bzl", "platform_targets")

_WHEEL = "//tests/pypi/whl_library_targets/testdata/wheel"
_SDIST = "//tests/pypi/whl_library_targets/testdata/sdist"

# `venv_rewrite_shebang` adds a `.bat` suffix to its output on Windows, so the
# tests use a fixed target platform to have the same outputs everywhere.
_CONFIG_SETTINGS = {
    "//command_line_option:platforms": [platform_targets.LINUX_X86_64],
}

_tests = []

def _test_srcs(name):
    analysis_test(
        name = name,
        impl = _test_srcs_impl,
        target = _WHEEL + ":pkg",
        config_settings = _CONFIG_SETTINGS,
    )

def _test_srcs_impl(env, target):
    py_info = env.expect.that_target(target).provider(
        PyInfo,
        factory = py_info_subject,
    )

    # `excluded_src.py` is dropped by `srcs_exclude` and the `__init__.py`
    # files of the `nspkg` namespace package are generated.
    py_info.transitive_sources().contains_exactly([
        "{package}/site-packages/example/__init__.py",
        "{package}/site-packages/example/module.py",
        "{package}/site-packages/nspkg/__init__.py",
        "{package}/site-packages/nspkg/sub/__init__.py",
        "{package}/site-packages/nspkg/sub/mod.py",
    ])
    py_info.imports().contains_exactly([
        "{}/{}/site-packages".format(
            env.ctx.workspace_name,
            target.label.package,
        ),
    ])

_tests.append(_test_srcs)

def _test_namespace_pkgs_venvs_site_packages(name):
    analysis_test(
        name = name,
        impl = _test_namespace_pkgs_venvs_site_packages_impl,
        target = _WHEEL + ":pkg",
        config_settings = _CONFIG_SETTINGS | {
            labels.VENVS_SITE_PACKAGES: "yes",
        },
    )

def _test_namespace_pkgs_venvs_site_packages_impl(env, target):
    # No `__init__.py` files are generated for the namespace packages.
    env.expect.that_target(target).provider(
        PyInfo,
        factory = py_info_subject,
    ).transitive_sources().contains_exactly([
        "{package}/site-packages/example/__init__.py",
        "{package}/site-packages/example/module.py",
        "{package}/site-packages/nspkg/sub/mod.py",
    ])

_tests.append(_test_namespace_pkgs_venvs_site_packages)

def _test_pyi_srcs(name):
    analysis_test(
        name = name,
        impl = _test_pyi_srcs_impl,
        target = _WHEEL + ":pkg",
        config_settings = _CONFIG_SETTINGS,
    )

def _test_pyi_srcs_impl(env, target):
    env.expect.that_target(target).provider(
        PyInfo,
        factory = py_info_subject,
    ).direct_pyi_files().contains_exactly([
        "{package}/site-packages/example/module.pyi",
        "{package}/site-packages/example/py.typed",
    ])

_tests.append(_test_pyi_srcs)

def _test_runfiles(name):
    analysis_test(
        name = name,
        impl = _test_runfiles_impl,
        target = _WHEEL + ":pkg",
        config_settings = _CONFIG_SETTINGS,
    )

def _test_runfiles_impl(env, target):
    # Not included: `excluded_data.txt` (`data_exclude`), `excluded_src.py`
    # (`srcs_exclude`), `rewrite-bin/tool` (shadowed by `bin/tool`), the
    # sources in `rewrite-bin/` and `rewrite-record/`, the wheel and the
    # `BUILD.bazel` file.
    env.expect.that_target(target).runfiles().contains_exactly([
        # The `data` filegroup.
        "{workspace}/{package}/bin/rewritten",
        "{workspace}/{package}/bin/tool",
        "{workspace}/{package}/data/share/example.txt",
        "{workspace}/{package}/include/example.h",
        # The RECORD generated from `rewrite-record/`.
        "{workspace}/{package}/site-packages/example-1.0.dist-info/RECORD",
        # The `site-packages` data, including the `pyi_srcs`.
        "{workspace}/{package}/site-packages/example-1.0.dist-info/INSTALLER",
        "{workspace}/{package}/site-packages/example-1.0.dist-info/METADATA",
        "{workspace}/{package}/site-packages/example-1.0.dist-info/WHEEL",
        "{workspace}/{package}/site-packages/example/module.pyi",
        "{workspace}/{package}/site-packages/example/py.typed",
        "{workspace}/{package}/site-packages/example/resource.txt",
        # The `srcs`.
        "{workspace}/{package}/site-packages/example/__init__.py",
        "{workspace}/{package}/site-packages/example/module.py",
        "{workspace}/{package}/site-packages/nspkg/__init__.py",
        "{workspace}/{package}/site-packages/nspkg/sub/__init__.py",
        "{workspace}/{package}/site-packages/nspkg/sub/mod.py",
    ])

_tests.append(_test_runfiles)

def _test_filegroups(name):
    analysis_test(
        name = name,
        impl = _test_filegroups_impl,
        targets = {
            "data": _WHEEL + ":data",
            "dist_info": _WHEEL + ":dist_info",
            "extracted_whl_files": _WHEEL + ":extracted_whl_files",
            "whl": _WHEEL + ":whl",
        },
        config_settings = _CONFIG_SETTINGS,
    )

def _test_filegroups_impl(env, targets):
    env.expect.that_target(targets.data).default_outputs().contains_exactly([
        "{package}/bin/rewritten",
        "{package}/bin/tool",
        "{package}/data/share/example.txt",
        "{package}/include/example.h",
    ])
    env.expect.that_target(targets.dist_info).default_outputs().contains_exactly([
        "{package}/site-packages/example-1.0.dist-info/INSTALLER",
        "{package}/site-packages/example-1.0.dist-info/METADATA",
        "{package}/site-packages/example-1.0.dist-info/RECORD",
        "{package}/site-packages/example-1.0.dist-info/WHEEL",
    ])

    # Everything except the `BUILD.bazel` file.
    env.expect.that_target(targets.extracted_whl_files).default_outputs().contains_exactly([
        "{package}/bin/tool",
        "{package}/data/share/example.txt",
        "{package}/example-1.0-py3-none-any.whl",
        "{package}/include/example.h",
        "{package}/rewrite-bin/rewritten",
        "{package}/rewrite-bin/tool",
        "{package}/rewrite-record/example-1.0.dist-info/RECORD",
        "{package}/site-packages/example-1.0.dist-info/INSTALLER",
        "{package}/site-packages/example-1.0.dist-info/METADATA",
        "{package}/site-packages/example-1.0.dist-info/WHEEL",
        "{package}/site-packages/example/__init__.py",
        "{package}/site-packages/example/excluded_data.txt",
        "{package}/site-packages/example/excluded_src.py",
        "{package}/site-packages/example/module.py",
        "{package}/site-packages/example/module.pyi",
        "{package}/site-packages/example/py.typed",
        "{package}/site-packages/example/resource.txt",
        "{package}/site-packages/nspkg/sub/mod.py",
    ])
    env.expect.that_target(targets.whl).default_outputs().contains_exactly([
        "{package}/example-1.0-py3-none-any.whl",
    ])

_tests.append(_test_filegroups)

def _test_sdist(name):
    analysis_test(
        name = name,
        impl = _test_sdist_impl,
        targets = {
            "dist_info": _SDIST + ":dist_info",
            "extracted_whl_files": _SDIST + ":extracted_whl_files",
            "pkg": _SDIST + ":pkg",
        },
        config_settings = _CONFIG_SETTINGS,
    )

def _test_sdist_impl(env, targets):
    # With `sdist_filename` set, the RECORD is not a runfile of the library.
    env.expect.that_target(targets.pkg).runfiles().contains_exactly([
        "{workspace}/{package}/site-packages/example-1.0.dist-info/METADATA",
        "{workspace}/{package}/site-packages/example/__init__.py",
    ])
    env.expect.that_target(targets.dist_info).default_outputs().contains_exactly([
        "{package}/site-packages/example-1.0.dist-info/METADATA",
        "{package}/site-packages/example-1.0.dist-info/RECORD",
    ])

    # The sdist and the `BUILD.bazel` file are excluded.
    env.expect.that_target(targets.extracted_whl_files).default_outputs().contains_exactly([
        "{package}/example-1.0-py3-none-any.whl",
        "{package}/site-packages/example-1.0.dist-info/METADATA",
        "{package}/site-packages/example-1.0.dist-info/RECORD",
        "{package}/site-packages/example/__init__.py",
    ])

_tests.append(_test_sdist)

def whl_library_targets_test_suite(name):
    """Create the test suite.

    Args:
        name: the name of the test suite
    """
    test_suite(name = name, tests = _tests)
