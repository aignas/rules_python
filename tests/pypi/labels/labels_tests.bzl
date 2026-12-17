"""Tests for the label helpers."""

load("@rules_testing//lib:test_suite.bzl", "test_suite")
load("//python:pip.bzl", "pip_utils")
load(
    "//python/private/pypi:labels.bzl",
    "extra_label",
    "group_member",
    "requirement_label",
)  # buildifier: disable=bzl-visibility

_tests = []

_TMPL = "@@pypi//{}:{}"

def _test_requirement_label(env):
    for requirement, want in {
        "Foo.Bar": "@@pypi//foo_bar:pkg",
        "foo[ grpc ]": "@@pypi//foo:[grpc]",
        "foo[Async-Rest]": "@@pypi//foo:[async_rest]",
        "foo[]": "@@pypi//foo:[]",
        "foo[grpc,Grpc]": "@@pypi//foo:[grpc]",
        "foo[grpc]": "@@pypi//foo:[grpc]",
    }.items():
        env.expect.where(requirement = requirement).that_str(
            requirement_label(_TMPL, requirement),
        ).equals(want)

_tests.append(_test_requirement_label)

def _test_requirement_label_is_public(env):
    # The generated `requirements.bzl` files use the public symbol.
    env.expect.that_str(
        pip_utils.requirement_label(_TMPL, "Foo[Bar]"),
    ).equals("@@pypi//foo:[bar]")

_tests.append(_test_requirement_label_is_public)

def _test_requirement_label_multiple_extras_fails(env):
    errors = []
    got = requirement_label(
        _TMPL,
        "google-api-core[grpc,async_rest]",
        _fail = lambda msg: errors.append(msg),
    )
    env.expect.that_bool(got == None).equals(True)
    env.expect.that_collection(errors).has_size(1)
    env.expect.that_str(errors[0]).contains(
        "got 'google-api-core[grpc,async_rest]'",
    )

_tests.append(_test_requirement_label_multiple_extras_fails)

def _test_requirement_label_version_fails(env):
    errors = []
    got = requirement_label(
        _TMPL,
        "foo[bar]==1.0",
        _fail = lambda msg: errors.append(msg),
    )
    env.expect.that_bool(got == None).equals(True)
    env.expect.that_collection(errors).contains_exactly([
        "Only the name and an extra are supported by 'requirement', got 'foo[bar]==1.0'.",
    ])

_tests.append(_test_requirement_label_version_fails)

def _test_requirement_label_unclosed_extra_fails(env):
    errors = []
    got = requirement_label(
        _TMPL,
        "foo[bar",
        _fail = lambda msg: errors.append(msg),
    )
    env.expect.that_bool(got == None).equals(True)
    env.expect.that_collection(errors).contains_exactly([
        "Only the name and an extra are supported by 'requirement', got 'foo[bar'.",
    ])

_tests.append(_test_requirement_label_unclosed_extra_fails)

def _test_extra_label(env):
    env.expect.that_str(extra_label("foo")).equals("[foo]")

    # The base package without any extras
    env.expect.that_str(extra_label("")).equals("[]")

_tests.append(_test_extra_label)

def _test_group_member(env):
    for spec, want in {
        "Foo": "foo",
        "Foo [ Bar ]": "foo[bar]",
        "Foo.Bar[A-b]": "foo_bar[a_b]",
        "foo[]": "foo",
        "foo[bar]": "foo[bar]",
    }.items():
        env.expect.where(spec = spec).that_str(group_member(spec)).equals(want)

_tests.append(_test_group_member)

def _test_group_member_failures(env):
    for spec, want_substr in [
        ("foo[a, b]", "Expected at most one extra"),
        ("foo[a][b]", "Invalid group member syntax"),
        ("foo[a]bar", "Invalid group member syntax"),
        ("foo[a", "Invalid group member syntax"),
        ("foo]", "Invalid group member syntax"),
        ("foo[[a]]", "Invalid group member syntax"),
    ]:
        failures = []
        got = group_member(spec, _fail = failures.append)
        env.expect.where(spec = spec).that_str(got).equals(None)
        env.expect.where(spec = spec).that_collection(failures).has_size(1)
        if failures:
            env.expect.where(spec = spec).that_str(failures[0]).contains(
                want_substr,
            )

_tests.append(_test_group_member_failures)

def labels_test_suite(name):
    """Create the test suite.

    Args:
        name: the name of the test suite
    """
    test_suite(name = name, basic_tests = _tests)
