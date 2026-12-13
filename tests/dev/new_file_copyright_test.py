"""Tests for //dev/lint:new_file_copyright."""

from __future__ import annotations

import pytest

from dev.lint import new_file_copyright

# Split, so that this new file does not have a copyright header itself.
_COPYRIGHT = "Copy" + "right"


@pytest.mark.parametrize(
    "text",
    [
        f"# {_COPYRIGHT} 2026 The Bazel Authors. All rights reserved.\nx = 1\n",
        f'"""Doc."""\n# {_COPYRIGHT} (c) 2019 Someone\n',
        f"// {_COPYRIGHT.lower()} 2024 Example Inc.\n",
    ],
)
def test_has_copyright_header(text):
    assert new_file_copyright.has_copyright_header(text)


@pytest.mark.parametrize(
    "text",
    [
        "x = 1\n",
        "# The copyright notice is in the LICENSE file.\n",
        "\n" * new_file_copyright.HEADER_LINES + f"# {_COPYRIGHT} 2026 Someone\n",
    ],
)
def test_has_no_copyright_header(text):
    assert not new_file_copyright.has_copyright_header(text)


@pytest.mark.parametrize(
    ("path", "skipped"),
    [
        ("LICENSE", True),
        ("third_party/foo/LICENSE.txt", True),
        ("tests/pypi/testdata/foo.py", True),
        ("python/private/foo.bzl", False),
    ],
)
def test_is_skipped(path, skipped):
    assert new_file_copyright.is_skipped(path) == skipped


def test_check_files(tmp_path):
    new = tmp_path / "new.bzl"
    new.write_text(f"# {_COPYRIGHT} 2026 The Bazel Authors.\n")
    clean = tmp_path / "clean.bzl"
    clean.write_text('"""Doc."""\n')

    errors = new_file_copyright.check_files(
        [str(new), str(clean), str(tmp_path / "deleted.bzl")]
    )

    assert errors == [f"{new}: new files must not have a copyright header"]
