"""Tests for //dev/lint:nested_comprehensions."""

from __future__ import annotations

import pytest

from dev.lint import nested_comprehensions


@pytest.mark.parametrize(
    "source",
    [
        "x = [a for a in b]",
        "x = {k: v for k, v in d.items() if v}",
        "x = sorted([a for a in b])",
        "x = [f(a) for a in b]\ny = [c for c in d]",
    ],
)
def test_allows_simple_comprehensions(source):
    assert nested_comprehensions.find_nested_comprehensions(source) == []


@pytest.mark.parametrize(
    "source",
    [
        "x = [a for b in c for a in b]",
        "x = {k: [v for v in vs] for k, vs in d.items()}",
        "x = [a for a in sorted({b: None for b in c})]",
        "x = [a for a in b if a in [c for c in d]]",
    ],
)
def test_reports_nested_comprehensions(source):
    assert nested_comprehensions.find_nested_comprehensions(source) == [1]


def test_reports_only_the_outermost_comprehension():
    source = "x = [\n    [[a for a in c] for c in b]\n    for b in d\n]\n"
    assert nested_comprehensions.find_nested_comprehensions(source) == [1]


def test_allow_comment():
    same_line = (
        "x = [  # lint: allow-nested-comprehension\n    a for b in c for a in b\n]\n"
    )
    line_before = "# lint: allow-nested-comprehension\nx = [a for b in c for a in b]\n"
    assert nested_comprehensions.find_nested_comprehensions(same_line) == []
    assert nested_comprehensions.find_nested_comprehensions(line_before) == []


def test_check_files(tmp_path):
    good = tmp_path / "good.bzl"
    good.write_text("x = [a for a in b]\n")
    bad = tmp_path / "bad.bzl"
    bad.write_text('"""Doc."""\n\nx = [a for b in c for a in b]\n')
    broken = tmp_path / "broken.bzl"
    broken.write_text("x = [\n")

    errors = nested_comprehensions.check_files([str(good), str(bad), str(broken)])

    assert len(errors) == 2
    assert errors[0].startswith(f"{bad}:3: nested comprehension")
    assert errors[1].startswith(f"{broken}: cannot be parsed")
