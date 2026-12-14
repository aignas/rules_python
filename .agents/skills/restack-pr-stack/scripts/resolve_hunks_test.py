"""Tests for resolve_hunks.py."""

from __future__ import annotations

import tempfile
import unittest
from pathlib import Path

import resolve_hunks

_TEXT = """\
head
<<<<<<< HEAD
ours 1
=======
theirs 1
>>>>>>> main
middle
<<<<<<< HEAD
ours 2
||||||| base
base 2
=======
theirs 2
>>>>>>> main
tail
"""


class ResolveHunksTest(unittest.TestCase):
    def _resolve(self, choices: str) -> str:
        lines = _TEXT.splitlines(keepends=True)
        return "".join(resolve_hunks.resolve(lines, choices))

    def test_ours_and_theirs(self) -> None:
        self.assertEqual(self._resolve("ot"), "head\nours 1\nmiddle\ntheirs 2\ntail\n")

    def test_both_orders(self) -> None:
        self.assertEqual(
            self._resolve("br"),
            "head\nours 1\ntheirs 1\nmiddle\ntheirs 2\nours 2\ntail\n",
        )

    def test_count_mismatch(self) -> None:
        for choices in ("o", "ooo"):
            with self.subTest(choices=choices):
                with self.assertRaises(resolve_hunks.HunkCountError):
                    self._resolve(choices)

    def test_main_rewrites_file(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "f.txt"
            path.write_text(_TEXT)

            self.assertEqual(resolve_hunks.main([str(path), "to"]), 0)

            self.assertEqual(path.read_text(), "head\ntheirs 1\nmiddle\nours 2\ntail\n")

    def test_main_rejects_unknown_choice(self) -> None:
        with self.assertRaises(SystemExit):
            resolve_hunks.main(["f.txt", "ox"])


if __name__ == "__main__":
    unittest.main()
