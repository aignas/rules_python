#!/usr/bin/env python3

"""Fails if a newly added file has a copyright header.

Usage:
    ./dev/lint/new_file_copyright.py [FILE...]

New files must not have a copyright header, see `AGENTS.md`. A file is new if
it is added in the git index compared to `HEAD` (the pre-commit case) or, when
`GITHUB_EVENT_PATH` points to a `pull_request` event, if the pull request adds
it (the CI case). If files are given, only those of them are checked.

A copyright header is a line with `Copyright` and a year in the first lines of
the file. Files under `testdata` directories and license files are skipped.
"""

from __future__ import annotations

import argparse
import json
import os
import re
import subprocess
import sys
from pathlib import Path, PurePosixPath

# The number of lines at the start of a file that are searched.
HEADER_LINES = 30

_COPYRIGHT = re.compile(r"\bcopyright\b.*\b(19|20)\d\d\b", re.IGNORECASE)


def has_copyright_header(text: str) -> bool:
    """Tells if the text has a copyright line in its first lines."""
    for line in text.splitlines()[:HEADER_LINES]:
        if _COPYRIGHT.search(line):
            return True
    return False


def is_skipped(path: str) -> bool:
    """Tells if the file is not checked, e.g. test data or a license."""
    p = PurePosixPath(path)
    if "testdata" in p.parts:
        return True
    return p.name.upper().startswith(("LICENSE", "COPYING", "NOTICE"))


def added_files() -> list[str]:
    """Returns the files that are added according to git."""
    cmd = ["git", "diff", "--name-only", "--diff-filter=A", "-z"]
    event_path = os.environ.get("GITHUB_EVENT_PATH")
    if event_path:
        event = json.loads(Path(event_path).read_text())
        cmd.append(f"{event['pull_request']['base']['sha']}...HEAD")
    else:
        cmd.append("--cached")
    out = subprocess.run(cmd, check=True, capture_output=True, text=True).stdout
    return [f for f in out.split("\0") if f]


def check_files(paths: list[str]) -> list[str]:
    """Returns the error messages for the files."""
    errors = []
    for path in paths:
        if is_skipped(path):
            continue
        try:
            text = Path(path).read_text(encoding="utf-8")
        except (FileNotFoundError, IsADirectoryError, UnicodeDecodeError):
            # Deleted after staging, a submodule or a binary file.
            continue
        if has_copyright_header(text):
            errors.append(f"{path}: new files must not have a copyright header")
    return errors


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("files", nargs="*")
    args = parser.parse_args()

    added = added_files()
    if args.files:
        wanted = {Path(f).as_posix() for f in args.files}
        added = [f for f in added if f in wanted]

    errors = check_files(added)
    for error in errors:
        print(error, file=sys.stderr)
    return 1 if errors else 0


if __name__ == "__main__":
    sys.exit(main())
