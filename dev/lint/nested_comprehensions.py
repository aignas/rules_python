#!/usr/bin/env python3

"""Fails on nested comprehensions in Starlark and Python files.

Usage:
    ./dev/lint/nested_comprehensions.py [--output FILE] FILE...

A comprehension is reported if it has more than one `for` clause or if it
contains another comprehension, e.g. `[x for y in z for x in y]` or
`{k: [v for v in vs] for k, vs in d.items()}`. Use explicit `for` loops
instead, see `.agents/rules/starlark.md`.

A comprehension is allowed if its first line, or the line before it, has the
comment `# lint: allow-nested-comprehension`.

Exits with status 1 if anything is reported. If `--output` is given, the file
is written when there is nothing to report, so that the check can be a Bazel
action.
"""

from __future__ import annotations

import argparse
import ast
import sys
from pathlib import Path

ALLOW_COMMENT = "lint: allow-nested-comprehension"

_COMPREHENSIONS = (ast.ListComp, ast.SetComp, ast.DictComp, ast.GeneratorExp)


def _has_comprehension(node: ast.AST) -> bool:
    """Tells if any node below `node` is a comprehension."""
    stack = list(ast.iter_child_nodes(node))
    while stack:
        child = stack.pop()
        if isinstance(child, _COMPREHENSIONS):
            return True
        stack.extend(ast.iter_child_nodes(child))
    return False


def _is_allowed(lines: list[str], lineno: int) -> bool:
    """Tells if the comprehension starting at `lineno` (1-based) is allowed."""
    for index in (lineno - 1, lineno - 2):
        if 0 <= index < len(lines) and ALLOW_COMMENT in lines[index]:
            return True
    return False


def find_nested_comprehensions(source: str) -> list[int]:
    """Returns the 1-based line numbers of the reported comprehensions.

    Only the outermost comprehension of a nested one is reported.

    Raises:
        SyntaxError: if the source cannot be parsed.
    """
    lines = source.splitlines()
    found = []
    stack = [ast.parse(source)]
    while stack:
        node = stack.pop()
        if not isinstance(node, _COMPREHENSIONS):
            stack.extend(ast.iter_child_nodes(node))
            continue
        if len(node.generators) == 1 and not _has_comprehension(node):
            continue
        # Do not descend: the inner comprehensions are not reported again.
        if not _is_allowed(lines, node.lineno):
            found.append(node.lineno)
    return sorted(found)


def check_files(paths: list[str]) -> list[str]:
    """Returns the error messages for the files."""
    errors = []
    for path in paths:
        try:
            source = Path(path).read_text(encoding="utf-8")
            linenos = find_nested_comprehensions(source)
        except (SyntaxError, UnicodeDecodeError, ValueError) as e:
            errors.append(f"{path}: cannot be parsed: {e}")
            continue
        for lineno in linenos:
            errors.append(
                f"{path}:{lineno}: nested comprehension, use explicit `for` "
                f"loops or add `# {ALLOW_COMMENT}`"
            )
    return errors


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument(
        "--output", help="the file to write if there is nothing to report"
    )
    parser.add_argument("files", nargs="*")
    args = parser.parse_args()

    errors = check_files(args.files)
    for error in errors:
        print(error, file=sys.stderr)
    if errors:
        return 1

    if args.output:
        Path(args.output).write_text("")
    return 0


if __name__ == "__main__":
    sys.exit(main())
