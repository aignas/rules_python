"""The uv.lock hubs have the dependency graph of the packages."""

import hashlib
import io
import os
import pathlib
import unittest
import zipfile

from tests.integration import runner

_LOCK = """\
version = 1

[[package]]
name = "root"
version = "0.0.0"
source = {{ virtual = "." }}
dependencies = [{{ name = "a" }}]

[[package]]
name = "a"
version = "1.0"
source = {{ registry = "https://example.org/simple" }}
dependencies = [{{ name = "b" }}]
wheels = [{a}]

[[package]]
name = "b"
version = "1.0"
source = {{ registry = "https://example.org/simple" }}
wheels = [{b_linux}, {b_osx}]
"""


def _wheel(directory: pathlib.Path, name: str, tag: str) -> str:
    """Write a wheel of version 1.0 and return its uv.lock entry."""
    filename = f"{name}-1.0-{tag}.whl"
    dist_info = f"{name}-1.0.dist-info"
    buf = io.BytesIO()
    with zipfile.ZipFile(buf, "w") as zf:
        zf.writestr(f"{name}/__init__.py", "")
        zf.writestr(
            f"{dist_info}/METADATA",
            f"Metadata-Version: 2.1\nName: {name}\nVersion: 1.0\n",
        )
        zf.writestr(
            f"{dist_info}/WHEEL",
            f"Wheel-Version: 1.0\nRoot-Is-Purelib: true\nTag: {tag}\n",
        )
        zf.writestr(f"{dist_info}/RECORD", "")
    data = buf.getvalue()
    path = directory / filename
    path.write_bytes(data)
    digest = hashlib.sha256(data).hexdigest()
    return f'{{ url = "{path.as_uri()}", hash = "sha256:{digest}" }}'


class UvLockHubGraphTest(runner.TestCase):
    def setUp(self):
        super().setUp()
        self.make_workspace_files_writable("uv.lock")
        wheels = pathlib.Path(os.environ["TEST_TMPDIR"]) / "wheels"
        wheels.mkdir(exist_ok=True)
        lock = _LOCK.format(
            a=_wheel(wheels, "a", "py3-none-any"),
            b_linux=_wheel(wheels, "b", "py3-none-manylinux_2_17_x86_64"),
            b_osx=_wheel(wheels, "b", "py3-none-macosx_11_0_arm64"),
        )
        (self.repo_root / "uv.lock").write_text(lock)
        output_base = self.run_bazel("info", "output_base").stdout.strip()
        self.external = pathlib.Path(output_base) / "external"

    def _whl_repos(self):
        return sorted(
            p.name
            for p in self.external.iterdir()
            if "pypi_313_" in p.name and p.is_dir()
        )

    def test_fetch_only_the_selected_wheels(self):
        result = self.run_bazel("query", "labels(deps, @pypi//a:[])")

        # The dependencies are known from the hub alone.
        self.assertIn("//b:[]", result.stdout)
        self.assertEqual(self._whl_repos(), [])

        self.run_bazel(
            "cquery",
            "deps(@pypi//a)",
            "--platforms=//:linux_x86_64",
        )

        repos = self._whl_repos()
        self.assertTrue(
            [r for r in repos if "manylinux" in r],
            "the linux wheel of b is fetched: {}".format(repos),
        )
        self.assertFalse(
            [r for r in repos if "macosx" in r],
            "the osx wheel of b is not fetched: {}".format(repos),
        )


if __name__ == "__main__":
    unittest.main()
