"""Tests for the version ranges of the version specifiers."""

load("@pypackaging.bzl", "pypackaging")
load("@rules_testing//lib:test_suite.bzl", "test_suite")
load("//python/private/pypi:version_ranges.bzl", "ranges")  # buildifier: disable=bzl-visibility

_tests = []

_VERSIONS = [
    "3.13",
    "3.13.0",
    "3.13.0rc1",
    "3.13.0.dev0",
    "3.13.0.post1",
    "3.13.0+local",
    "3.12.9",
    "3.14",
    "3.13.0rc1.post1",
    "3.13.0.post1.dev0",
    "3.13.1",
    "3.13.0.post1+local",
    "1!3.13.0",
]

_PARSED = {v: pypackaging.version.parse(v) for v in _VERSIONS}

# The versions of `_VERSIONS` that each specifier contains, computed with
# `packaging.specifiers.Specifier(spec).contains(v, prereleases=True)` from
# packaging 26.4.
_CONTAINS = {
    "!=3.13": ["3.13.0rc1", "3.13.0.dev0", "3.13.0.post1", "3.12.9", "3.14", "3.13.0rc1.post1", "3.13.0.post1.dev0", "3.13.1", "3.13.0.post1+local", "1!3.13.0"],
    "!=3.13.*": ["3.12.9", "3.14", "1!3.13.0"],
    "!=3.13.0+local": ["3.13", "3.13.0", "3.13.0rc1", "3.13.0.dev0", "3.13.0.post1", "3.12.9", "3.14", "3.13.0rc1.post1", "3.13.0.post1.dev0", "3.13.1", "3.13.0.post1+local", "1!3.13.0"],
    "<1!3.13": ["3.13", "3.13.0", "3.13.0rc1", "3.13.0.dev0", "3.13.0.post1", "3.13.0+local", "3.12.9", "3.14", "3.13.0rc1.post1", "3.13.0.post1.dev0", "3.13.1", "3.13.0.post1+local"],
    "<3.13": ["3.12.9"],
    "<3.13.0": ["3.12.9"],
    "<3.13.0.post1": ["3.13", "3.13.0", "3.13.0rc1", "3.13.0.dev0", "3.13.0+local", "3.12.9", "3.13.0rc1.post1"],
    "<3.13.0rc1": ["3.13.0.dev0", "3.12.9"],
    "<=3.13": ["3.13", "3.13.0", "3.13.0rc1", "3.13.0.dev0", "3.13.0+local", "3.12.9", "3.13.0rc1.post1"],
    "<=3.13.0rc1": ["3.13.0rc1", "3.13.0.dev0", "3.12.9"],
    "==3.12.*": ["3.12.9"],
    "==3.13": ["3.13", "3.13.0", "3.13.0+local"],
    "==3.13.*": ["3.13", "3.13.0", "3.13.0rc1", "3.13.0.dev0", "3.13.0.post1", "3.13.0+local", "3.13.0rc1.post1", "3.13.0.post1.dev0", "3.13.1", "3.13.0.post1+local"],
    "==3.13.0+local": ["3.13.0+local"],
    ">3.13": ["3.14", "3.13.1", "1!3.13.0"],
    ">3.13.0.dev0": ["3.13", "3.13.0", "3.13.0rc1", "3.13.0.post1", "3.13.0+local", "3.14", "3.13.0rc1.post1", "3.13.0.post1.dev0", "3.13.1", "3.13.0.post1+local", "1!3.13.0"],
    ">3.13.0.post1": ["3.14", "3.13.1", "1!3.13.0"],
    ">3.13.0rc1": ["3.13", "3.13.0", "3.13.0.post1", "3.13.0+local", "3.14", "3.13.0.post1.dev0", "3.13.1", "3.13.0.post1+local", "1!3.13.0"],
    ">=1!0": ["1!3.13.0"],
    ">=3.13": ["3.13", "3.13.0", "3.13.0.post1", "3.13.0+local", "3.14", "3.13.0.post1.dev0", "3.13.1", "3.13.0.post1+local", "1!3.13.0"],
    ">=3.13.0rc1": ["3.13", "3.13.0", "3.13.0rc1", "3.13.0.post1", "3.13.0+local", "3.14", "3.13.0rc1.post1", "3.13.0.post1.dev0", "3.13.1", "3.13.0.post1+local", "1!3.13.0"],
    "~=3.12": ["3.13", "3.13.0", "3.13.0rc1", "3.13.0.dev0", "3.13.0.post1", "3.13.0+local", "3.12.9", "3.14", "3.13.0rc1.post1", "3.13.0.post1.dev0", "3.13.1", "3.13.0.post1+local"],
    "~=3.13.0": ["3.13", "3.13.0", "3.13.0.post1", "3.13.0+local", "3.13.0.post1.dev0", "3.13.1", "3.13.0.post1+local"],
}

def _to_ranges(spec):
    version = spec.lstrip("!<=>~")
    return ranges.to_ranges(spec[:len(spec) - len(version)], version)

def _mismatches(name, got, want):
    """The versions for which a range does not match the expected versions.

    Args:
        name: {type}`str` the name of the range in the result.
        got: {type}`list[tuple]` the range.
        want: {type}`list[str]` the versions that the range contains.

    Returns:
        {type}`list[str]` the versions that do not match.
    """
    result = []
    for version in _VERSIONS:
        contains = ranges.contains(got, _PARSED[version])
        if contains != (version in want):
            result.append("{}: {}".format(name, version))
    return result

def _test_contains_like_packaging(env):
    mismatches = []
    for spec, want in _CONTAINS.items():
        mismatches.extend(_mismatches(spec, _to_ranges(spec), want))

    env.expect.that_collection(mismatches).contains_exactly([])

_tests.append(_test_contains_like_packaging)

def _test_set_operations(env):
    mismatches = []
    for spec, want in _CONTAINS.items():
        got = _to_ranges(spec)
        not_want = [v for v in _VERSIONS if v not in want]
        mismatches.extend(_mismatches(
            "not " + spec,
            ranges.complement(got),
            not_want,
        ))
        for other, other_want in _CONTAINS.items():
            other_got = _to_ranges(other)
            name = "{} {} " + other
            mismatches.extend(_mismatches(
                name.format(spec, "and"),
                ranges.intersection(got, other_got),
                [v for v in want if v in other_want],
            ))
            mismatches.extend(_mismatches(
                name.format(spec, "or"),
                ranges.union(got, other_got),
                want + other_want,
            ))

    env.expect.that_collection(mismatches).contains_exactly([])

_tests.append(_test_set_operations)

def _test_is_subset(env):
    for spec, other, want in [
        ("<3.13", "<3.13.0rc1", True),
        ("<3.13.0rc1", "<3.13", False),
        ("==3.13", "<=3.13", True),
        ("==3.13", "==3.13.*", True),
        ("==3.13.0+local", "==3.13", True),
        (">3.13", ">=3.13", True),
        (">=3.13", ">3.13", False),
        ("~=3.13.0", "==3.13.*", True),
    ]:
        env.expect.where(spec = spec, other = other).that_bool(
            ranges.is_subset(_to_ranges(spec), _to_ranges(other)),
        ).equals(want)

_tests.append(_test_is_subset)

def _test_complementary_ranges(env):
    for spec, other in [
        ("<3.13.0rc1", ">=3.13.0rc1"),
        ("==3.13", "!=3.13"),
        ("==3.13.*", "!=3.13.*"),
    ]:
        got = ranges.union(_to_ranges(spec), _to_ranges(other))
        env.expect.where(spec = spec, other = other).that_collection(
            got,
        ).contains_exactly(ranges.FULL)

_tests.append(_test_complementary_ranges)

def _test_invalid_specifiers(env):
    for op, version in [
        ("<", "3.13+local"),
        ("<", "foo"),
        ("===", "3.13"),
        ("==", "3.13rc1.*"),
        (">=", "3.13.*"),
        ("~=", "3"),
    ]:
        env.expect.where(op = op, version = version).that_bool(
            ranges.to_ranges(op, version) == None,
        ).equals(True)

_tests.append(_test_invalid_specifiers)

def version_ranges_test_suite(name):  # buildifier: disable=function-docstring
    test_suite(
        name = name,
        basic_tests = _tests,
    )
