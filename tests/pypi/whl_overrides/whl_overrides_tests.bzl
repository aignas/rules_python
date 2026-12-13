"""Tests for parsing the `pip.override` tags."""

load("@rules_testing//lib:test_suite.bzl", "test_suite")
load("//python/private/pypi:whl_overrides.bzl", "build_mode_for_hub", "encode_whl_patches", "package_settings_for_hub", "parse_whl_overrides", "unmatched_whl_overrides", "whl_overrides_for_hub")  # buildifier: disable=bzl-visibility

_tests = []

def _override(
        *,
        file = "",
        package = "",
        hub_name = "",
        patches = [],
        patch_strip = 0,
        ignore_dependencies = [],
        extra_dependencies = [],
        tags = [],
        build_mode = ""):
    return struct(
        build_mode = build_mode,
        extra_dependencies = extra_dependencies,
        file = file,
        hub_name = hub_name,
        ignore_dependencies = ignore_dependencies,
        package = package,
        patch_strip = patch_strip,
        patches = patches,
        tags = tags,
    )

def _mod(*overrides, is_root = True):
    return struct(
        is_root = is_root,
        tags = struct(override = list(overrides)),
    )

def _parse(*modules):
    failures = []
    got = parse_whl_overrides(list(modules), _fail = failures.append)
    return got, failures

def _hub(packages, *, declared_name = "", is_partial = False):
    return struct(
        declared_name = declared_name,
        is_partial = is_partial,
        packages = packages,
    )

def _encode(overrides):
    """Make the result comparable."""
    ret = {}
    for whl, patches in overrides.items():
        ret[whl] = {
            patch: json.decode(args)
            for patch, args in encode_whl_patches(patches).items()
        }
    return ret

def _test_file_and_package(env):
    got, failures = _parse(
        _mod(
            _override(file = "foo-1.0-py3-none-any.whl", patches = ["//:file.patch"], patch_strip = 1),
            _override(package = "Foo", patches = ["//:all.patch"]),
            _override(package = "foo@2.0", hub_name = "pypi", patches = ["//:all.patch", "//:v2.patch"]),
            _override(package = "bar", hub_name = "other", patches = ["//:bar.patch"]),
        ),
        # Overrides from other modules are ignored
        _mod(_override(package = "baz", patches = ["//:baz.patch"]), is_root = False),
    )
    env.expect.that_collection(failures).contains_exactly([])

    env.expect.that_dict(_encode(whl_overrides_for_hub(got, ["pypi"]))).contains_exactly({
        "foo": {
            "//:all.patch": {"patch_strip": 0, "versions": ["*", "2.0"]},
            "//:file.patch": {"patch_strip": 1, "whls": ["foo-1.0-py3-none-any.whl"]},
            "//:v2.patch": {"patch_strip": 0, "versions": ["2.0"]},
        },
    })
    env.expect.that_dict(_encode(whl_overrides_for_hub(got, ["other"]))).contains_exactly({
        "bar": {
            "//:bar.patch": {"patch_strip": 0, "versions": ["*"]},
        },
        "foo": {
            "//:all.patch": {"patch_strip": 0, "versions": ["*"]},
            "//:file.patch": {"patch_strip": 1, "whls": ["foo-1.0-py3-none-any.whl"]},
        },
    })

    env.expect.that_collection(unmatched_whl_overrides(got, {
        "other": _hub({"bar": ["1.0"]}),
        "pypi": _hub({"foo": ["2.0.0"]}),
    })).contains_exactly([])
    env.expect.that_collection(unmatched_whl_overrides(got, {
        "other": _hub({"foo": ["1.0"]}),
    })).contains_exactly([
        "pip.override(package = 'bar') does not match any package in hub 'other'",
        "pip.override(hub_name = 'pypi') refers to a hub that does not exist",
    ])

_tests.append(_test_file_and_package)

def _test_unmatched(env):
    got, failures = _parse(_mod(
        _override(package = "foo@1.2", patches = ["//:a.patch"]),
        _override(package = "bar@1!2.0", hub_name = "pypi", patches = ["//:b.patch"]),
    ))
    env.expect.that_collection(failures).contains_exactly([])

    # The package can be in any of the hubs that the override applies to.
    env.expect.that_collection(unmatched_whl_overrides(got, {
        "a_pypi": _hub({"foo": ["1.2.0+cpu"]}, declared_name = "pypi"),
        "b_pypi": _hub({"bar": ["1!2"]}, declared_name = "pypi"),
    })).contains_exactly([])

    env.expect.that_collection(unmatched_whl_overrides(got, {
        "pypi": _hub({"bar": ["2.0", "2.1"], "foo": ["1.3"]}),
    })).contains_exactly([
        "pip.override(package = 'foo@1.2') does not match any version of the package, got: 1.3",
        "pip.override(package = 'bar@1!2.0') does not match any version of the package in hub 'pypi', got: 2.0, 2.1",
    ]).in_order()

    # A version that is not known may match.
    env.expect.that_collection(unmatched_whl_overrides(got, {
        "pypi": _hub({"bar": ["", "2.0"], "foo": [""]}),
    })).contains_exactly([])

    # The skipped part of a hub may have the package.
    env.expect.that_collection(unmatched_whl_overrides(got, {
        "pypi": _hub({}, is_partial = True),
    })).contains_exactly([])

    # The hubs that are fully evaluated are still checked.
    env.expect.that_collection(unmatched_whl_overrides(got, {
        "other": _hub({}, is_partial = True),
        "pypi": _hub({"foo": ["1.2"]}),
    })).contains_exactly([
        "pip.override(package = 'bar') does not match any package in hub 'pypi'",
    ])

_tests.append(_test_unmatched)

def _test_renamed_hub(env):
    got, failures = _parse(_mod(
        _override(package = "foo", hub_name = "a_pypi", patches = ["//:a.patch"]),
        _override(package = "bar", hub_name = "pypi", patches = ["//:b.patch"]),
    ))
    env.expect.that_collection(failures).contains_exactly([])

    hubs = {
        "a_pypi": _hub({"bar": ["1.0"], "foo": ["1.0"]}, declared_name = "pypi"),
        "b_pypi": _hub({"baz": ["1.0"]}, declared_name = "pypi"),
    }
    env.expect.that_collection(unmatched_whl_overrides(got, hubs)).contains_exactly([])

    # The hub can be referred to by both names.
    env.expect.that_dict(_encode(whl_overrides_for_hub(got, ["a_pypi", "pypi"]))).contains_exactly({
        "bar": {"//:b.patch": {"patch_strip": 0, "versions": ["*"]}},
        "foo": {"//:a.patch": {"patch_strip": 0, "versions": ["*"]}},
    })
    env.expect.that_dict(_encode(whl_overrides_for_hub(got, ["b_pypi", "pypi"]))).contains_exactly({
        "bar": {"//:b.patch": {"patch_strip": 0, "versions": ["*"]}},
    })

    got, failures = _parse(_mod(
        _override(package = "foo", hub_name = "b_pypi", patches = ["//:a.patch"]),
        _override(package = "foo", hub_name = "c_pypi", patches = ["//:a.patch"]),
    ))
    env.expect.that_collection(failures).contains_exactly([])
    env.expect.that_collection(unmatched_whl_overrides(got, hubs)).contains_exactly([
        "pip.override(package = 'foo') does not match any package in hub 'b_pypi'",
        "pip.override(hub_name = 'c_pypi') refers to a hub that does not exist",
    ])

_tests.append(_test_renamed_hub)

def _test_errors(env):
    for overrides, want in [
        ([_override(patches = ["//:a.patch"])], "pip.override needs exactly one of 'file' or 'package'"),
        ([_override(file = "foo-1.0-py3-none-any.whl", package = "foo")], "pip.override needs exactly one of 'file' or 'package'"),
        ([_override(file = "foo-1.0-py3-none-any.whl", hub_name = "pypi", patches = ["//:a.patch"])], "does not support 'hub_name'"),
        ([_override(file = "foo-1.0.tar.gz", patches = ["//:a.patch"])], "Only whl overrides are supported"),
        ([_override(file = "foo-1.0-py3-none-any.whl")], "needs 'patches'"),
        ([_override(file = "foo-1.0-py3-none-any.whl", patches = ["//:a.patch"], tags = ["a"])], "only supports 'patches'"),
        ([_override(package = "foo")], "does not set anything"),
        ([_override(package = "foo", ignore_dependencies = ["bar[x]"])], "ignore_dependencies needs the names of other packages, got: [\"bar[x]\"]"),
        ([_override(package = "foo", ignore_dependencies = ["Foo"])], "ignore_dependencies needs the names of other packages, got: [\"Foo\"]"),
        ([_override(package = "foo@1.0", tags = ["a"])], "cannot set 'ignore_dependencies', 'extra_dependencies' or 'tags' for a single version"),
        ([_override(package = "foo@", patches = ["//:a.patch"])], "needs to be a package name or '<name>@<version>'"),
        ([_override(package = "foo==1.0", patches = ["//:a.patch"])], "needs to be a package name or '<name>@<version>'"),
        ([_override(package = "foo!@1.0", patches = ["//:a.patch"])], "needs to be a package name or '<name>@<version>'"),
        ([_override(package = "foo@1.2.*", patches = ["//:a.patch"])], "needs a valid PEP 440 version, got '1.2.*'; wildcards and version specifiers are not supported"),
        ([_override(package = "foo@>=1.2", patches = ["//:a.patch"])], "needs a valid PEP 440 version, got '>=1.2'"),
        ([_override(package = "foo@latest", patches = ["//:a.patch"])], "needs a valid PEP 440 version, got 'latest'"),
        (
            [_override(package = "foo@1.2", patches = ["//:a.patch"]), _override(package = "Foo@1.2.0", patches = ["//:b.patch"])],
            "Duplicate module overrides for package 'Foo@1.2.0'",
        ),
        (
            [_override(package = "foo", patches = ["//:a.patch"]), _override(package = "foo", patches = ["//:b.patch"])],
            "Duplicate module overrides for package 'foo'",
        ),
        (
            [
                _override(package = "foo", patches = ["//:a.patch"]),
                _override(package = "foo@1.0", patches = ["//:a.patch"], patch_strip = 1),
            ],
            "The patch '//:a.patch' for package 'foo@1.0' is used with different 'patch_strip' values",
        ),
    ]:
        _, failures = _parse(_mod(*overrides))
        env.expect.where(overrides = overrides).that_collection(failures).has_size(1)
        if failures:
            env.expect.that_str(failures[0]).contains(want)

    # The strip level of the same patch for a file and a package must match
    got, failures = _parse(_mod(
        _override(file = "foo-1.0-py3-none-any.whl", patches = ["//:a.patch"], patch_strip = 1),
        _override(package = "foo", patches = ["//:a.patch"]),
    ))
    env.expect.that_collection(failures).contains_exactly([])
    whl_overrides_for_hub(got, ["pypi"], _fail = failures.append)
    env.expect.that_collection(failures).contains_exactly([
        "The patch '//:a.patch' for package 'foo' is used with different 'patch_strip' values, use a copy of the patch file",
    ])

_tests.append(_test_errors)

def _test_package_settings(env):
    got, failures = _parse(_mod(
        _override(package = "foo", ignore_dependencies = ["Bar"], tags = ["all"]),
        _override(package = "foo", hub_name = "pypi", extra_dependencies = ["baz[x]; sys_platform == 'linux'"]),
        _override(package = "qux", hub_name = "other", ignore_dependencies = ["missing"]),
    ))
    env.expect.that_collection(failures).contains_exactly([])

    # The settings for a hub are added to the settings for all hubs
    env.expect.that_dict(package_settings_for_hub(got, ["pypi"])).contains_exactly({
        "foo": {
            "extra_dependencies": ["baz[x]; sys_platform == 'linux'"],
            "extra_tags": ["all"],
            "ignore_dependencies": ["Bar"],
        },
    })

    # A renamed hub can be referred to by both names
    env.expect.that_dict(package_settings_for_hub(got, ["my_other", "other"])).contains_exactly({
        "foo": {
            "extra_dependencies": [],
            "extra_tags": ["all"],
            "ignore_dependencies": ["Bar"],
        },
        "qux": {
            "extra_dependencies": [],
            "extra_tags": [],
            "ignore_dependencies": ["missing"],
        },
    })

    env.expect.that_collection(unmatched_whl_overrides(got, {
        "my_other": _hub({"bar": ["1.0"], "foo": ["1.0"], "qux": ["1.0"]}, declared_name = "other"),
        "pypi": _hub({"bar": ["1.0"], "foo": ["1.0"]}),
    })).contains_exactly([
        "pip.override(package = 'foo').extra_dependencies refers to 'baz', which is not in hub 'pypi'",
        "pip.override(package = 'qux').ignore_dependencies refers to 'missing', which is not in hub 'my_other'",
    ])

    # The skipped part of a hub may have the dependencies.
    env.expect.that_collection(unmatched_whl_overrides(got, {
        "other": _hub({"bar": ["1.0"], "foo": ["1.0"], "qux": ["1.0"]}, is_partial = True),
        "pypi": _hub({"bar": ["1.0"], "baz": ["1.0"], "foo": ["1.0"]}),
    })).contains_exactly([])

_tests.append(_test_package_settings)

def _test_build_modes(env):
    got, failures = _parse(_mod(
        _override(package = "*", build_mode = "never"),
        _override(package = "foo", build_mode = "always"),
        _override(package = "bar", hub_name = "pypi", build_mode = "auto"),
        _override(package = "*", hub_name = "third", build_mode = "auto"),
    ))
    env.expect.that_collection(failures).contains_exactly([])

    # The hub settings take precedence over the settings for all hubs
    for hub, want in {
        "other": {"bar": "never", "baz": "never", "foo": "always"},
        "pypi": {"bar": "auto", "baz": "never", "foo": "always"},
        "third": {"bar": "auto", "baz": "auto", "foo": "auto"},
    }.items():
        build_mode = build_mode_for_hub(got, [hub])
        env.expect.where(hub = hub).that_dict({
            name: build_mode(name)
            for name in want
        }).contains_exactly(want)

    # A renamed hub can be referred to by both names
    build_mode = build_mode_for_hub(got, ["my_pypi", "pypi"])
    env.expect.that_str(build_mode("bar")).equals("auto")

    env.expect.that_collection(unmatched_whl_overrides(got, {
        "pypi": _hub({"foo": ["1.0"]}),
    })).contains_exactly([
        "pip.override(package = 'bar') does not match any package in hub 'pypi'",
        "pip.override(hub_name = 'third') refers to a hub that does not exist",
    ])

    for overrides, want in [
        ([_override(package = "*", patches = ["//:a.patch"])], "pip.override(package = '*') only supports 'build_mode'"),
        ([_override(package = "*@1.0", build_mode = "never")], "needs to be a package name or '<name>@<version>'"),
        ([_override(package = "foo@1.0", build_mode = "never")], "cannot set 'build_mode' for a single version"),
        ([_override(file = "foo-1.0-py3-none-any.whl", patches = ["//:a.patch"], build_mode = "never")], "only supports 'patches'"),
    ]:
        _, failures = _parse(_mod(*overrides))
        env.expect.where(overrides = overrides).that_int(len(failures)).equals(1)
        env.expect.that_str(failures[0]).contains(want)

_tests.append(_test_build_modes)

def whl_overrides_test_suite(name):
    """Create the test suite.

    Args:
        name: the name of the test suite
    """
    test_suite(name = name, basic_tests = _tests)
