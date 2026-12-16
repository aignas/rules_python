"""Check that the dependencies with markers follow the target platform."""

import importlib.util
import sys
import unittest


class MarkersTest(unittest.TestCase):
    def test_markers(self):
        import click

        self.assertTrue(click.__name__)

        # click depends on colorama only on Windows.
        want = sys.platform == "win32"
        self.assertEqual(importlib.util.find_spec("colorama") is not None, want)


if __name__ == "__main__":
    unittest.main()
