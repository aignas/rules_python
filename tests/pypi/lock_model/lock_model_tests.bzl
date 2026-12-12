"""Tests for the lock model."""

load("@rules_testing//lib:test_suite.bzl", "test_suite")
load("//python/private/pypi:lock_model.bzl", "lock_dist", "lock_entry", "lock_find_files", "lock_format", "lock_requirements")  # buildifier: disable=bzl-visibility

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

def _test_lock_format(env):
    for lock, want in {
        "//:pdm.lock": "pdm",
        "//:poetry.lock": "poetry",
        "//:poetry.lock.toml": None,
        "//:uv.lock": "uv",
        "//foo:pylock.toml": "pylock",
        "pylock..toml": None,
        "pylock.dev.toml": "pylock",
        "requirements.txt": None,
    }.items():
        env.expect.where(lock = lock).that_bool(lock_format(lock) == want).equals(True)

_tests.append(_test_lock_format)

def _index_dist(filename, digest):
    return struct(
        filename = filename,
        url = "https://files.example.org/" + filename,
        digest = digest,
        yanked = None,
    )

def _get_index_urls(calls):
    def get_index_urls(ctx, distributions, *, index_url = None):
        calls.append((ctx, distributions, index_url))
        return {
            "foo": struct(
                index_url = "https://pypi.org/simple/foo/",
                whls = {
                    "sha256:deadb00f": _index_dist("foo-1.0-cp313-cp313-manylinux_2_17_x86_64.whl", "sha256:deadb00f"),
                    "sha256:deadbeef": _index_dist("foo-1.0-py3-none-any.whl", "sha256:deadbeef"),
                },
                sdists = {
                    "sha256:deadbaaf": _index_dist("foo-1.0.tar.gz", "sha256:deadbaaf"),
                },
                hashes_by_version = {},
            ),
        }

    return get_index_urls

def _test_find_files(env):
    calls = []
    failures = []
    got = lock_find_files(
        "ctx",
        [
            lock_entry(
                name = "Foo",
                version = "1.0",
                target_platforms = ["linux_x86_64"],
                wheels = [
                    lock_dist(filename = "foo-1.0-py3-none-any.whl", url = "", digest = "sha256:deadbeef"),
                    # The hash of another algorithm is not compared
                    lock_dist(filename = "foo-1.0-cp313-cp313-manylinux_2_17_x86_64.whl", url = "", digest = "md5:abc"),
                ],
                sdist = lock_dist(filename = "foo-1.0.tar.gz", url = "", digest = ""),
            ),
            # Not used on any platform, so it is not looked up
            lock_entry(
                name = "bar",
                version = "2.0",
                target_platforms = [],
                wheels = [lock_dist(filename = "bar-2.0-py3-none-any.whl", url = "", digest = "")],
            ),
        ],
        get_index_urls = _get_index_urls(calls),
        lock_name = "pdm.lock",
        _fail = failures.append,
    )

    env.expect.that_collection(failures).contains_exactly([])
    env.expect.that_collection(calls).contains_exactly([("ctx", {"foo": ["1.0"]}, None)])
    env.expect.that_collection([
        (e.name, e.index_url, [(d.filename, d.url, d.digest) for d in e.wheels + ([e.sdist] if e.sdist else [])])
        for e in got
    ]).contains_exactly([
        ("Foo", "https://pypi.org/simple/foo/", [
            ("foo-1.0-py3-none-any.whl", "https://files.example.org/foo-1.0-py3-none-any.whl", "sha256:deadbeef"),
            ("foo-1.0-cp313-cp313-manylinux_2_17_x86_64.whl", "https://files.example.org/foo-1.0-cp313-cp313-manylinux_2_17_x86_64.whl", "md5:abc"),
            ("foo-1.0.tar.gz", "https://files.example.org/foo-1.0.tar.gz", "sha256:deadbaaf"),
        ]),
        ("bar", "", [("bar-2.0-py3-none-any.whl", "", "")]),
    ])

_tests.append(_test_find_files)

def _test_find_files_errors(env):
    entries = [
        lock_entry(
            name = "foo",
            version = "1.0",
            target_platforms = ["linux_x86_64"],
            wheels = [
                lock_dist(filename = "foo-1.0-py3-none-any.whl", url = "", digest = "sha256:0bad"),
                lock_dist(filename = "foo-1.0-py2-none-any.whl", url = "", digest = "sha256:deadbeef"),
            ],
        ),
    ]

    failures = []
    got = lock_find_files(
        "ctx",
        entries,
        get_index_urls = _get_index_urls([]),
        lock_name = "pdm.lock",
        _fail = failures.append,
    )
    env.expect.that_bool(got == None).equals(True)
    env.expect.that_collection(failures).contains_exactly([
        "The pdm.lock files without a URL were not found with the same hash on the index, check 'experimental_index_url', 'experimental_index_url_overrides' and 'simpleapi_skip':\n    foo-1.0-py3-none-any.whl (sha256:0bad)\n    foo-1.0-py2-none-any.whl (sha256:deadbeef)",
    ])

    failures = []
    got = lock_find_files(
        "ctx",
        entries,
        get_index_urls = None,
        lock_name = "pdm.lock",
        _fail = failures.append,
    )
    env.expect.that_bool(got == None).equals(True)
    env.expect.that_collection(failures).contains_exactly([
        "The pdm.lock has files without a URL, which are found on the index, but the index is not used because of 'simpleapi_skip = [\"*\"]': [\"foo\"]",
    ])

_tests.append(_test_find_files_errors)

def lock_model_test_suite(name):
    """Create the test suite.

    Args:
        name: the name of the test suite
    """
    test_suite(name = name, basic_tests = _tests)
