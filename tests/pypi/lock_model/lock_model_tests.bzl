"""Tests for the lock model."""

load("@rules_testing//lib:test_suite.bzl", "test_suite")
load("//python/private:repo_utils.bzl", "repo_utils")  # buildifier: disable=bzl-visibility
load("//python/private/pypi:lock_model.bzl", "lock_dist", "lock_entry", "lock_requirements")  # buildifier: disable=bzl-visibility

_tests = []

_PLATFORMS = {
    "linux_x86_64": struct(
        env = {"implementation_name": "cpython", "python_full_version": "3.13.0"},
        whl_abi_tags = ["cp313", "abi3"],
        whl_platform_tags = ["manylinux_*_x86_64"],
    ),
    "osx_aarch64": struct(
        env = {"implementation_name": "cpython", "python_full_version": "3.13.0"},
        whl_abi_tags = ["cp313", "abi3"],
        whl_platform_tags = ["macosx_*_arm64"],
    ),
}

def _requirements(entries):
    return lock_requirements(
        entries,
        all_platforms = sorted(_PLATFORMS),
        platforms = _PLATFORMS,
        logger = None,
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

def _test_sdist_requirement(env):
    got = _requirements([
        lock_entry(
            name = "foo",
            version = "1.0",
            target_platforms = ["linux_x86_64", "osx_aarch64"],
            extras = ["bar"],
            sdist = lock_dist(
                filename = "foo-1.0.tar.gz",
                url = "https://example.org/archive/abc.tar.gz",
                digest = "sha256:deadbeef",
                requirement = "https://example.org/archive/abc.tar.gz --hash=sha256:deadbeef",
            ),
        ),
    ])

    env.expect.that_collection([
        (s.requirement_line, s.target_platforms, s.filename, s.url, s.digest)
        for r in got
        for s in r.srcs
    ]).contains_exactly([
        (
            "foo[bar] @ https://example.org/archive/abc.tar.gz --hash=sha256:deadbeef",
            ["linux_x86_64", "osx_aarch64"],
            "foo-1.0.tar.gz",
            "https://example.org/archive/abc.tar.gz",
            "sha256:deadbeef",
        ),
    ])

_tests.append(_test_sdist_requirement)

def _sdist_entry(name, version, platforms, **kwargs):
    kwargs.setdefault("filename", "{}-{}.tar.gz".format(name, version))
    kwargs.setdefault("url", "https://example.org/{}-{}.tar.gz".format(name, version))
    return lock_entry(
        name = name,
        version = version,
        target_platforms = platforms,
        sdist = lock_dist(digest = "", **kwargs),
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
            # An sdist that Bazel cannot download is left out
            _sdist_entry("baz", "1.0", ["linux_x86_64"], filename = "", url = "", requirement = "https://example.org/baz"),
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

def lock_model_test_suite(name):
    """Create the test suite.

    Args:
        name: the name of the test suite
    """
    test_suite(name = name, basic_tests = _tests)
