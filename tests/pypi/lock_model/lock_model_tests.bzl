"""Tests for the lock model."""

load("@rules_testing//lib:test_suite.bzl", "test_suite")
load("//python/private:repo_utils.bzl", "repo_utils")  # buildifier: disable=bzl-visibility
load("//python/private/pypi:lock_model.bzl", "lock_dist", "lock_entry", "lock_requirements")  # buildifier: disable=bzl-visibility
load("//python/private/pypi:uv_lock.bzl", "uv_lock_entries")  # buildifier: disable=bzl-visibility

_tests = []

_PLATFORMS = {
    "linux_x86_64": struct(
        env = {"implementation_name": "cpython", "python_full_version": "3.13.0"},
        whl_abi_tags = ["cp313", "abi3", "none"],
        whl_platform_tags = ["manylinux_*_x86_64", "any"],
    ),
    "osx_aarch64": struct(
        env = {"implementation_name": "cpython", "python_full_version": "3.13.0"},
        whl_abi_tags = ["cp313", "abi3", "none"],
        whl_platform_tags = ["macosx_*_arm64", "any"],
    ),
}

def _requirements(entries):
    return lock_requirements(
        entries,
        all_platforms = sorted(_PLATFORMS),
        platforms = _PLATFORMS,
        logger = repo_utils.logger(struct(getenv = {}.get), "unit-test"),
    )

def _test_direct_requirement(env):
    got = _requirements([
        lock_entry(
            name = "foo",
            version = "1.0",
            target_platforms = ["linux_x86_64", "osx_aarch64"],
            extras = ["bar"],
            direct_requirement = "git+https://example.org/foo@abc",
        ),
        lock_entry(
            name = "baz",
            version = "2.0",
            target_platforms = ["linux_x86_64"],
            # A URL without a file name is still pinned to the version
            sdist = lock_dist(filename = "", url = "https://example.org/baz/", digest = ""),
        ),
    ])

    env.expect.that_collection([
        (r.name, r.is_exposed, [(s.requirement_line, s.target_platforms, s.url) for s in r.srcs])
        for r in got
    ]).contains_exactly([
        ("baz", False, [("baz==2.0", ["linux_x86_64"], "https://example.org/baz/")]),
        ("foo", True, [("foo[bar] @ git+https://example.org/foo@abc", ["linux_x86_64", "osx_aarch64"], "")]),
    ])

_tests.append(_test_direct_requirement)

def _test_local_project_without_version(env):
    got = _requirements([
        lock_entry(name = "my-project", version = "", target_platforms = []),
    ])

    env.expect.that_collection([
        (r.name, r.is_exposed, r.is_multiple_versions, r.srcs)
        for r in got
    ]).contains_exactly([
        ("my_project", False, False, []),
    ])

_tests.append(_test_local_project_without_version)

def _whl_files(requirements):
    ret = []
    for r in requirements:
        for s in r.srcs:
            # Only the local wheels have the label of the file.
            whl_file = s.whl_file if hasattr(s, "whl_file") else None
            ret.append((s.filename, s.target_platforms, whl_file))
    return ret

def _test_local_wheels(env):
    failures = []
    got = uv_lock_entries(
        {"package": [
            {"name": "foo", "version": "1.0.0", "wheels": [{"url": "https://example.org/foo-1.0.0-py3-none-any.whl"}]},
            {"name": "bar", "version": "2.0"},
        ]},
        all_platforms = sorted(_PLATFORMS),
        platforms = _PLATFORMS,
        local_wheels = [
            Label("//:foo-1.0-py3-none-any.whl"),
            Label("//:bar-3.0-py3-none-any.whl"),
        ],
        _fail = failures.append,
    )

    env.expect.that_collection([(e.name, [w.file for w in e.local_wheels]) for e in got]).contains_exactly([
        ("foo", [str(Label("//:foo-1.0-py3-none-any.whl"))]),
        ("bar", []),
    ])
    env.expect.that_collection(failures).contains_exactly([
        "The local wheel '{}' does not match the version of any package in the lock file".format(Label("//:bar-3.0-py3-none-any.whl")),
    ])

    # The local wheel is preferred over the locked wheels
    env.expect.that_collection(_whl_files(_requirements(got))).contains_exactly([
        ("foo-1.0-py3-none-any.whl", ["linux_x86_64", "osx_aarch64"], str(Label("//:foo-1.0-py3-none-any.whl"))),
    ])

_tests.append(_test_local_wheels)

def _test_local_wheels_per_platform(env):
    failures = []
    entries = uv_lock_entries(
        {"package": [
            {"name": "foo", "version": "1.0", "wheels": [
                {"url": "https://example.org/foo-1.0-py3-none-any.whl"},
                # A `path` source has no URL and is ignored
                {"path": "dist/foo-1.0-cp313-cp313-manylinux_2_17_x86_64.whl"},
            ]},
        ]},
        all_platforms = sorted(_PLATFORMS),
        platforms = _PLATFORMS,
        # The label may be in a subdirectory of the package
        local_wheels = [Label("//:dist/foo-1.0-cp313-cp313-manylinux_2_17_x86_64.whl")],
        _fail = failures.append,
    )
    env.expect.that_collection(failures).contains_exactly([])

    # The local wheel is only used on the platforms that it supports
    env.expect.that_collection(_whl_files(_requirements(entries))).contains_exactly([
        ("foo-1.0-cp313-cp313-manylinux_2_17_x86_64.whl", ["linux_x86_64"], str(Label("//:dist/foo-1.0-cp313-cp313-manylinux_2_17_x86_64.whl"))),
        ("foo-1.0-py3-none-any.whl", ["osx_aarch64"], None),
    ])

_tests.append(_test_local_wheels_per_platform)

def _test_build_mode_always(env):
    failures = []
    got = lock_requirements(
        [
            lock_entry(
                name = "foo",
                version = "1.0",
                target_platforms = ["linux_x86_64"],
                wheels = [lock_dist(filename = "foo-1.0-py3-none-any.whl", url = "https://example.org/foo-1.0-py3-none-any.whl", digest = "")],
                sdist = lock_dist(filename = "foo-1.0.tar.gz", url = "https://example.org/foo-1.0.tar.gz", digest = ""),
            ),
            lock_entry(
                name = "bar",
                version = "1.0",
                target_platforms = ["linux_x86_64"],
                wheels = [lock_dist(filename = "bar-1.0-py3-none-any.whl", url = "https://example.org/bar-1.0-py3-none-any.whl", digest = "")],
            ),
        ],
        all_platforms = sorted(_PLATFORMS),
        platforms = _PLATFORMS,
        logger = repo_utils.logger(struct(getenv = {}.get), "unit-test", printer = lambda _, message: failures.append(message)),
        build_mode = lambda _: "always",
    )
    env.expect.that_collection([(r.name, [s.filename for s in r.srcs]) for r in got]).contains_exactly([
        ("bar", []),
        ("foo", ["foo-1.0.tar.gz"]),
    ])
    env.expect.that_collection(failures).contains_exactly([
        "The package 'bar' has 'build_mode = \"always\"', but there is no sdist in the lock file",
    ])

_tests.append(_test_build_mode_always)

def _sdist_entry(name, version, platforms):
    return lock_entry(
        name = name,
        version = version,
        target_platforms = platforms,
        sdist = lock_dist(
            filename = "{}-{}.tar.gz".format(name, version),
            url = "https://example.org/{}-{}.tar.gz".format(name, version),
            digest = "",
        ),
    )

def _test_sdists(env):
    failures = []
    sdists = {}
    lock_requirements(
        [
            # The entry that is not used on any platform is ignored
            _sdist_entry("foo", "1.0", []),
            _sdist_entry("foo", "2.0", ["linux_x86_64", "osx_aarch64"]),
            # An ambiguous sdist is left out
            _sdist_entry("bar", "1.0", ["linux_x86_64"]),
            _sdist_entry("bar", "2.0", ["osx_aarch64"]),
        ],
        all_platforms = sorted(_PLATFORMS),
        platforms = _PLATFORMS,
        logger = repo_utils.logger(struct(getenv = {}.get), "unit-test", printer = lambda _, message: failures.append(message)),
        sdists = sdists,
    )
    env.expect.that_dict(sdists).contains_exactly({
        "bar": None,
        "foo": struct(
            index_url = "",
            sdist = lock_dist(filename = "foo-2.0.tar.gz", url = "https://example.org/foo-2.0.tar.gz", digest = ""),
        ),
    })
    env.expect.that_collection(failures).contains_exactly([
        "The lock file has more than one sdist for 'bar', the ':sdist' target is not created",
    ])

_tests.append(_test_sdists)

def lock_model_test_suite(name):
    """Create the test suite.

    Args:
        name: the name of the test suite
    """
    test_suite(name = name, basic_tests = _tests)
