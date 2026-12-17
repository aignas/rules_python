"""Compare the packages of hub targets with the packages of `uv export`.

`uv export` writes the packages of the workspace root of a `uv.lock` file with
their environment markers. The markers are evaluated with `packaging` for each
platform and the packages are compared with the whl repositories in the Python
sources of the hub targets for that platform, see README.md.

The environment variables have the runfiles paths of the `uv` binary in `UV`,
of the `uv.lock` file in `UV_LOCK` and of the JSON manifests of the sources of
the hub targets for each platform in `MANIFESTS`, see `uv_export_diff.bzl`.
"""

import json
import os
import pathlib
import re
import shutil
import subprocess
import tempfile
import unittest

from packaging.requirements import Requirement
from packaging.utils import canonicalize_name, parse_wheel_filename

from python.runfiles import runfiles

# The name of the workspace root in the uv.lock files of the graph harness.
_ROOT = "root"

_PYPROJECT = f"""\
[project]
name = "{_ROOT}"
version = "0.0.0"
"""

# The environment markers of the platforms of the hub, see
# https://packaging.python.org/en/latest/specifications/dependency-specifiers/#environment-markers
_PLATFORMS = {
    "linux_aarch64": {
        "os_name": "posix",
        "platform_machine": "aarch64",
        "platform_system": "Linux",
        "sys_platform": "linux",
    },
    "linux_x86_64": {
        "os_name": "posix",
        "platform_machine": "x86_64",
        "platform_system": "Linux",
        "sys_platform": "linux",
    },
    "osx_aarch64": {
        "os_name": "posix",
        "platform_machine": "arm64",
        "platform_system": "Darwin",
        "sys_platform": "darwin",
    },
    "windows_x86_64": {
        "os_name": "nt",
        "platform_machine": "AMD64",
        "platform_system": "Windows",
        "sys_platform": "win32",
    },
}

# The comment of the source file of a dummy whl repository, see extension.bzl.
_WHEEL = re.compile(r"^# wheel: (\S+)$", re.MULTILINE)


def _rlocation(rf, path):
    """Return the path of a runfile."""
    location = rf.Rlocation(path)
    if location is None:
        raise AssertionError(f"no runfile {path}")
    return pathlib.Path(location)


def _env(platform, python_version):
    return _PLATFORMS[platform] | {
        "implementation_name": "cpython",
        "platform_python_implementation": "CPython",
        "python_full_version": python_version + ".0",
        "python_version": python_version,
    }


def _uv_export(uv, uv_lock):
    """Return the requirements of `uv export` of the uv.lock file."""
    with tempfile.TemporaryDirectory() as tmp:
        project = pathlib.Path(tmp) / "project"
        project.mkdir()
        shutil.copyfile(uv_lock, project / "uv.lock")
        (project / "pyproject.toml").write_text(_PYPROJECT)
        env = os.environ | {
            "HOME": tmp,
            "UV_CACHE_DIR": str(pathlib.Path(tmp) / "cache"),
            "UV_NO_CONFIG": "1",
            "UV_OFFLINE": "1",
            "UV_PYTHON_DOWNLOADS": "never",
        }
        out = subprocess.run(
            [
                uv,
                "export",
                "--frozen",
                "--no-emit-workspace",
                "--no-hashes",
                "--no-header",
                "--no-annotate",
                "--format=requirements.txt",
            ],
            cwd=project,
            env=env,
            check=True,
            capture_output=True,
            text=True,
        ).stdout
    return [Requirement(line) for line in out.splitlines() if line.strip()]


def _uv_packages(requirements, env):
    """Return the `name==version` of the requirements that match the env."""
    ret = set()
    for req in requirements:
        if req.marker and not req.marker.evaluate(env):
            continue
        (spec,) = req.specifier
        ret.add(f"{canonicalize_name(req.name)}=={spec.version}")
    return ret


def _hub_packages(rf, sources):
    """Return the `name==version` of the whl repositories of the sources."""
    ret = set()
    for source in sources:
        text = _rlocation(rf, source).read_text()
        match = _WHEEL.search(text)
        if not match:
            raise AssertionError(f"no wheel filename in {source}: {text!r}")
        name, version, _, _ = parse_wheel_filename(match.group(1))
        ret.add(f"{name}=={version}")
    return ret


class UvExportDiffTest(unittest.TestCase):
    def test_same_packages_as_uv_export(self):
        rf = runfiles.Create()
        assert rf is not None
        requirements = _uv_export(
            _rlocation(rf, os.environ["UV"]),
            _rlocation(rf, os.environ["UV_LOCK"]),
        )
        self.assertTrue(requirements, "uv export wrote no requirements")
        for manifest_path in os.environ["MANIFESTS"].split():
            manifest = json.loads(_rlocation(rf, manifest_path).read_text())
            platform = manifest["platform"]
            with self.subTest(platform=platform):
                env = _env(platform, manifest["python_version"])
                self.assertEqual(
                    sorted(_hub_packages(rf, manifest["sources"])),
                    sorted(_uv_packages(requirements, env)),
                )


if __name__ == "__main__":
    unittest.main()
