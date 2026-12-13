#!/usr/bin/env python3
"""Resolve the conflict hunks of a file with one choice per hunk.

Usage:
  resolve_hunks.py FILE CHOICES

FILE holds Git conflict markers (`<<<<<<<`, `|||||||`, `=======`,
`>>>>>>>`). CHOICES has one letter per hunk, in file order:

* `o`: ours (HEAD);
* `t`: theirs;
* `b`: ours, then theirs;
* `r`: theirs, then ours.

The script rewrites FILE in place and fails when the number of hunks and
choices differ. It drops the base section of `diff3` style hunks.
"""

from __future__ import annotations

import argparse
import sys
from collections.abc import Sequence
from pathlib import Path

_CHOICES = "otbr"


class HunkCountError(Exception):
    """The number of hunks and choices differ."""


def resolve(lines: Sequence[str], choices: str) -> list[str]:
    """Resolves the conflict hunks in `lines`.

    Args:
        lines: Lines of the file, with line endings.
        choices: One letter of `otbr` per hunk.

    Returns:
        The resolved lines.

    Raises:
        HunkCountError: The number of hunks and choices differ.
    """
    out = []
    ours, base, theirs = [], [], []
    state = None
    hunk = 0
    for line in lines:
        if line.startswith("<<<<<<< ") and state is None:
            state = "ours"
            ours, base, theirs = [], [], []
        elif line.startswith("||||||| ") and state == "ours":
            state = "base"
        elif line.startswith("=======") and state in ("ours", "base"):
            state = "theirs"
        elif line.startswith(">>>>>>> ") and state == "theirs":
            if hunk >= len(choices):
                raise HunkCountError(f"more hunks than the {len(choices)} choices")
            out.extend(
                {
                    "o": ours,
                    "t": theirs,
                    "b": ours + theirs,
                    "r": theirs + ours,
                }[choices[hunk]]
            )
            hunk += 1
            state = None
        elif state == "ours":
            ours.append(line)
        elif state == "base":
            base.append(line)
        elif state == "theirs":
            theirs.append(line)
        else:
            out.append(line)
    if hunk != len(choices):
        raise HunkCountError(f"{hunk} hunks, {len(choices)} choices")
    return out


def _choices(value: str) -> str:
    if not value or set(value) - set(_CHOICES):
        raise argparse.ArgumentTypeError(f"use only the letters {_CHOICES}")
    return value


def main(argv: Sequence[str] | None = None) -> int:
    """Runs the CLI."""
    parser = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    parser.add_argument("file", type=Path, help="File with conflict markers")
    parser.add_argument("choices", type=_choices, help="One of o, t, b, r per hunk")
    args = parser.parse_args(argv)
    lines = args.file.read_text().splitlines(keepends=True)
    try:
        resolved = resolve(lines, args.choices)
    except HunkCountError as e:
        print(f"{args.file}: {e}", file=sys.stderr)
        return 1
    args.file.write_text("".join(resolved))
    return 0


if __name__ == "__main__":
    sys.exit(main())
