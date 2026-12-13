"""Checks that a package from an isolated `pip` extension usage imports."""

import unittest

import six


class TestIsolated(unittest.TestCase):
    def test_import(self):
        self.assertTrue(hasattr(six, "PY3"))


if __name__ == "__main__":
    unittest.main()
