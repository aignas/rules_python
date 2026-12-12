"""Tests for reading the pdm.lock files."""

load("@rules_testing//lib:test_suite.bzl", "test_suite")
load("@toml.bzl", "toml")
load("//python/private:repo_utils.bzl", "repo_utils")  # buildifier: disable=bzl-visibility
load("//python/private/pypi:lock_model.bzl", "lock_requirements")  # buildifier: disable=bzl-visibility
load("//python/private/pypi:pdm_lock.bzl", "pdm_lock_entries")  # buildifier: disable=bzl-visibility
load("//python/private/pypi:pep508_env.bzl", pep508_env = "env")  # buildifier: disable=bzl-visibility

_tests = []

def _platform(os, arch, whl_platform_tags):
    return struct(
        env = pep508_env(python_version = "3.12.4", os = os, arch = arch),
        whl_abi_tags = ["cp312", "abi3", "none"],
        whl_platform_tags = whl_platform_tags + ["any"],
    )

_PLATFORMS = {
    "linux_x86_64": _platform("linux", "x86_64", ["manylinux_*_x86_64"]),
    "osx_aarch64": _platform("osx", "aarch64", ["macosx_*_arm64", "macosx_*_universal2"]),
    "windows_x86_64": _platform("windows", "x86_64", ["win_amd64"]),
}

def _logger(failures):
    return repo_utils.logger(struct(getenv = {}.get), "unit-test", printer = lambda _, message: failures.append(message))

def _entries(contents, failures, **kwargs):
    return pdm_lock_entries(
        toml.decode(contents),
        all_platforms = sorted(_PLATFORMS),
        platforms = _PLATFORMS,
        logger = _logger(failures),
        _fail = failures.append,
        **kwargs
    )

def _deps(entry):
    return sorted([(d.name, tuple(d.extras), d.marker, d.extra) for d in entry.dependencies])

# An excerpt of the pdm.lock of pdm-project/pdm at commit
# 626c6aa6edba5eacf89dc0694cf5c3e5a666cc39 (lock_version 4.5.1, the
# `inherit_metadata` strategy, the files without URLs).
_PDM_4_5 = """\
[metadata]
groups = ["default", "all", "doc", "keyring", "pytest", "test", "tox", "workflow"]
strategy = ["inherit_metadata"]
lock_version = "4.5.1"
content_hash = "sha256:f8a7737a165f3e9183532b842b0727596b0e72e720a709266bbca2458727db6a"

[[metadata.targets]]
requires_python = ">=3.10"

[[package]]
name = "colorama"
version = "0.4.6"
requires_python = "!=3.0.*,!=3.1.*,!=3.2.*,!=3.3.*,!=3.4.*,!=3.5.*,!=3.6.*,>=2.7"
summary = "Cross-platform colored terminal text."
groups = ["doc", "pytest", "test", "tox", "workflow"]
files = [
    {file = "colorama-0.4.6-py2.py3-none-any.whl", hash = "sha256:4f1d9991f5acc0ca119f9d443620b77f9d6b33703e51011c16baf57afb285fc6"},
    {file = "colorama-0.4.6.tar.gz", hash = "sha256:08695f5cb7ed6e0531a20572697297273c47b8cae5a63ffc6d6ed5c201be6e44"},
]

[[package]]
name = "coverage"
version = "7.13.5"
requires_python = ">=3.10"
summary = "Code coverage measurement for Python"
groups = ["test"]
files = [
    {file = "coverage-7.13.5-cp312-cp312-manylinux1_x86_64.manylinux_2_28_x86_64.manylinux_2_5_x86_64.whl", hash = "sha256:03ccc709a17a1de074fb1d11f217342fb0d2b1582ed544f554fc9fc3f07e95f5"},
    {file = "coverage-7.13.5-py3-none-any.whl", hash = "sha256:34b02417cf070e173989b3db962f7ed56d2f644307b2cf9d5a0f258e13084a61"},
    {file = "coverage-7.13.5.tar.gz", hash = "sha256:c81f6515c4c40141f83f502b07bbfa5c240ba25bbe73da7b33f1e5b6120ff179"},
]

[[package]]
name = "coverage"
version = "7.13.5"
extras = ["toml"]
requires_python = ">=3.10"
summary = "Code coverage measurement for Python"
groups = ["test"]
dependencies = [
    "coverage==7.13.5",
    "tomli; python_full_version <= \\"3.11.0a6\\"",
]
files = [
    {file = "coverage-7.13.5-cp312-cp312-manylinux1_x86_64.manylinux_2_28_x86_64.manylinux_2_5_x86_64.whl", hash = "sha256:03ccc709a17a1de074fb1d11f217342fb0d2b1582ed544f554fc9fc3f07e95f5"},
    {file = "coverage-7.13.5-py3-none-any.whl", hash = "sha256:34b02417cf070e173989b3db962f7ed56d2f644307b2cf9d5a0f258e13084a61"},
    {file = "coverage-7.13.5.tar.gz", hash = "sha256:c81f6515c4c40141f83f502b07bbfa5c240ba25bbe73da7b33f1e5b6120ff179"},
]

[[package]]
name = "tomli"
version = "2.5.0"
requires_python = ">=3.8"
summary = "A lil' TOML parser"
groups = ["default", "doc", "pytest", "test", "tox", "workflow"]
files = [
    {file = "tomli-2.5.0-py3-none-any.whl", hash = "sha256:32a7b79ac57a2e83670ce329ccf675798bc5a2094783a63676866b70503f2e2b"},
    {file = "tomli-2.5.0.tar.gz", hash = "sha256:264507556cd8b8c8e7c6ee037cdf443a463f03f4c958e57195e3d369711b8ff6"},
]
"""

def _test_pdm_4_5(env):
    failures = []
    lock = _entries(_PDM_4_5, failures)
    env.expect.that_collection(failures).contains_exactly([])
    env.expect.that_collection(lock.platforms).contains_exactly(sorted(_PLATFORMS))

    # Only the `default` group is selected
    env.expect.that_collection([(e.name, e.target_platforms) for e in lock.entries]).contains_exactly([
        ("colorama", []),
        ("coverage", []),
        ("tomli", sorted(_PLATFORMS)),
    ])

    lock = _entries(_PDM_4_5, failures, dependency_groups = ["group:test"])
    env.expect.that_collection(failures).contains_exactly([])
    env.expect.that_collection([e.name for e in lock.entries if e.target_platforms]).contains_exactly([
        "colorama",
        "coverage",
        "tomli",
    ])

    # The entry with the extras is merged into the package
    coverage = lock.entries[1]
    env.expect.that_collection(_deps(coverage)).contains_exactly([
        ("tomli", (), "python_full_version <= \"3.11.0a6\"", "toml"),
    ])

    # The files without a URL are found on the index later
    env.expect.that_collection([
        (d.filename, d.url, d.digest)
        for d in coverage.wheels + [coverage.sdist]
    ]).contains_exactly([
        ("coverage-7.13.5-cp312-cp312-manylinux1_x86_64.manylinux_2_28_x86_64.manylinux_2_5_x86_64.whl", "", "sha256:03ccc709a17a1de074fb1d11f217342fb0d2b1582ed544f554fc9fc3f07e95f5"),
        ("coverage-7.13.5-py3-none-any.whl", "", "sha256:34b02417cf070e173989b3db962f7ed56d2f644307b2cf9d5a0f258e13084a61"),
        ("coverage-7.13.5.tar.gz", "", "sha256:c81f6515c4c40141f83f502b07bbfa5c240ba25bbe73da7b33f1e5b6120ff179"),
    ])

_tests.append(_test_pdm_4_5)

# An excerpt of the pdm.lock of fishaudio/fish-diffusion at commit
# 8e8f8cd849717f2db561e6c194df1a320c910e62 (lock_version 4.3, without the
# groups and the markers of the packages).
_PDM_4_3 = """\
[metadata]
groups = ["default", "dev", "docs"]
cross_platform = true
static_urls = false
lock_version = "4.3"
content_hash = "sha256:854cfbb310f56a8a727680fe4d49f415cd3295fa3a1903c066df8d7c2a370f9f"

[[package]]
name = "absl-py"
version = "2.0.0"
requires_python = ">=3.7"
summary = "Abseil Python Common Libraries, see https://github.com/abseil/abseil-py."
files = [
    {file = "absl-py-2.0.0.tar.gz", hash = "sha256:d9690211c5fcfefcdd1a45470ac2b5c5acd45241c3af71eed96bc5441746c0d5"},
    {file = "absl_py-2.0.0-py3-none-any.whl", hash = "sha256:9a28abb62774ae4e8edbe2dd4c49ffcd45a6a848952a5eccc6a49f3f0fc1e2f3"},
]

[[package]]
name = "fsspec"
version = "2023.6.0"
requires_python = ">=3.8"
summary = "File-system specification"
files = [
    {file = "fsspec-2023.6.0-py3-none-any.whl", hash = "sha256:1cbad1faef3e391fba6dc005ae9b5bdcbf43005c9167ce78c915549c352c869a"},
    {file = "fsspec-2023.6.0.tar.gz", hash = "sha256:d0b2f935446169753e7a5c5c55681c54ea91996cc67be93c39a154fb3a2742af"},
]

[[package]]
name = "fsspec"
version = "2023.6.0"
extras = ["http"]
requires_python = ">=3.8"
summary = "File-system specification"
dependencies = [
    "aiohttp!=4.0.0a0,!=4.0.0a1",
    "fsspec==2023.6.0",
    "requests",
]
files = [
    {file = "fsspec-2023.6.0-py3-none-any.whl", hash = "sha256:1cbad1faef3e391fba6dc005ae9b5bdcbf43005c9167ce78c915549c352c869a"},
    {file = "fsspec-2023.6.0.tar.gz", hash = "sha256:d0b2f935446169753e7a5c5c55681c54ea91996cc67be93c39a154fb3a2742af"},
]
"""

def _test_pdm_4_3(env):
    failures = []
    lock = _entries(_PDM_4_3, failures)
    env.expect.that_bool(lock == None).equals(True)
    env.expect.that_collection(failures).contains_exactly([
        "The pdm.lock does not record the groups of its packages, lock it again with 'pdm lock --strategy inherit_metadata', set the 'pyproject_toml' of the 'pip.parse' or select all of its groups with 'pip.configure(dependency_groups = [\"*\"])', it has: [\"default\", \"dev\", \"docs\"]",
    ])

    failures = []
    lock = _entries(_PDM_4_3, failures, dependency_groups = ["*"])
    env.expect.that_collection(failures).contains_exactly([
        "The pdm.lock does not record the groups and the markers of its packages, all of them are used on all platforms; lock it again with 'pdm lock --strategy inherit_metadata'",
    ])
    env.expect.that_collection([(e.name, e.target_platforms) for e in lock.entries]).contains_exactly([
        ("absl-py", sorted(_PLATFORMS)),
        ("fsspec", sorted(_PLATFORMS)),
    ])
    env.expect.that_collection(_deps(lock.entries[1])).contains_exactly([
        ("aiohttp", (), "", "http"),
        ("requests", (), "", "http"),
    ])

_tests.append(_test_pdm_4_3)

_PYPROJECT = """\
[project]
name = "my-project"
dependencies = ["absl-py", "fsspec[http]; sys_platform == 'linux'"]

[project.optional-dependencies]
http = ["fsspec[http]"]

[dependency-groups]
dev = [{include-group = "docs"}]
docs = ["my-project[http]"]
"""

def _test_pdm_4_3_pyproject(env):
    # The groups are found from the pyproject.toml like rules_pycross does
    for groups, want in [
        (None, [("absl-py", sorted(_PLATFORMS)), ("fsspec", ["linux_x86_64"])]),
        (["group:dev"], [("absl-py", []), ("fsspec", sorted(_PLATFORMS))]),
    ]:
        failures = []
        lock = _entries(
            _PDM_4_3,
            failures,
            dependency_groups = groups,
            pyproject = toml.decode(_PYPROJECT),
        )
        env.expect.where(groups = groups).that_collection(failures).contains_exactly([])
        env.expect.where(groups = groups).that_collection([
            (e.name, e.target_platforms)
            for e in lock.entries
        ]).contains_exactly(want)

_tests.append(_test_pdm_4_3_pyproject)

_PDM_4_6 = """\
[metadata]
groups = ["default", "dev", "socks"]
strategy = ["inherit_metadata", "static_urls"]
lock_version = "4.6.0"

[[metadata.targets]]
requires_python = ">=3.12"

[[package]]
name = "my-project"
version = "0.1.0"
path = "."
editable = true
groups = ["default"]

[[package]]
name = "requests"
version = "2.32.3"
groups = ["default", "socks"]
dependencies = ["urllib3<3,>=1.21.1"]
files = [{url = "https://files.pythonhosted.org/packages/requests-2.32.3-py3-none-any.whl", hash = "sha256:deadbeef"}]

[[package]]
name = "requests"
version = "2.32.3"
extras = ["socks", "use-chardet-on-py3"]
groups = ["socks"]
dependencies = [
    "requests==2.32.3",
    "PySocks!=1.5.7,>=1.5.6; extra == \\"socks\\"",
    "chardet<6,>=3.0.2; extra == \\"use-chardet-on-py3\\" and python_version < \\"3.13\\"",
]
files = [{url = "https://files.pythonhosted.org/packages/requests-2.32.3-py3-none-any.whl", hash = "sha256:deadbeef"}]

[[package]]
name = "pysocks"
version = "1.7.1"
groups = ["socks"]
files = [{url = "https://files.pythonhosted.org/packages/PySocks-1.7.1-py3-none-any.whl", hash = "sha256:deadb00f"}]

[[package]]
name = "uvloop"
version = "0.21.0"
groups = ["dev"]
marker = "sys_platform != \\"win32\\""
files = [
    {url = "https://files.pythonhosted.org/packages/uvloop-0.21.0-cp312-cp312-manylinux_2_17_x86_64.whl", hash = "sha256:deadb22f"},
    {url = "https://files.pythonhosted.org/packages/uvloop-0.21.0-cp312-cp312-macosx_10_13_universal2.whl", hash = "sha256:deadb33f"},
]

[[package]]
name = "from-git"
version = "0.1"
groups = ["default"]
git = "https://github.com/org/repo.git"
ref = "main"
revision = "0123abcd"
subdirectory = "python"
"""

def _test_pdm_4_6(env):
    failures = []
    lock = _entries(_PDM_4_6, failures, dependency_groups = ["default", "optional:socks", "group:dev"])
    env.expect.that_collection(failures).contains_exactly([])

    # The local project is ignored
    env.expect.that_collection([(e.name, e.target_platforms) for e in lock.entries]).contains_exactly([
        ("requests", sorted(_PLATFORMS)),
        ("pysocks", sorted(_PLATFORMS)),
        ("uvloop", ["linux_x86_64", "osx_aarch64"]),
        ("from-git", sorted(_PLATFORMS)),
    ])

    # The `extra` markers of lock_version 4.6 split the edges by the extra
    env.expect.that_collection(_deps(lock.entries[0])).contains_exactly([
        ("chardet", (), "python_version < \"3.13\"", "use_chardet_on_py3"),
        ("pysocks", (), "", "socks"),
        ("urllib3", (), "", ""),
    ])

    got = lock_requirements(
        lock.entries,
        all_platforms = lock.platforms,
        platforms = _PLATFORMS,
        logger = _logger(failures),
    )
    env.expect.that_collection([
        (r.name, r.is_exposed, [(s.requirement_line, s.url, s.digest, s.target_platforms) for s in r.srcs])
        for r in got
    ]).contains_exactly([
        ("from_git", True, [("from-git @ git+https://github.com/org/repo.git@0123abcd#subdirectory=python", "", "", sorted(_PLATFORMS))]),
        ("pysocks", True, [("pysocks==1.7.1", "https://files.pythonhosted.org/packages/PySocks-1.7.1-py3-none-any.whl", "sha256:deadb00f", sorted(_PLATFORMS))]),
        ("requests", True, [("requests==2.32.3", "https://files.pythonhosted.org/packages/requests-2.32.3-py3-none-any.whl", "sha256:deadbeef", sorted(_PLATFORMS))]),
        ("uvloop", False, [
            ("uvloop==0.21.0", "https://files.pythonhosted.org/packages/uvloop-0.21.0-cp312-cp312-manylinux_2_17_x86_64.whl", "sha256:deadb22f", ["linux_x86_64"]),
            ("uvloop==0.21.0", "https://files.pythonhosted.org/packages/uvloop-0.21.0-cp312-cp312-macosx_10_13_universal2.whl", "sha256:deadb33f", ["osx_aarch64"]),
        ]),
    ])

_tests.append(_test_pdm_4_6)

def _test_errors(env):
    for contents, select, want in [
        ('[metadata]\nlock_version = "3.0"', None, "Only the pdm.lock 'lock_version' 4.x is supported, got: '3.0'"),
        ('[metadata]\nlock_version = "4.5.0"\ngroups = ["default"]', ["group:dev"], "The pdm.lock does not have 'group:dev' from the 'pip.configure' 'dependency_groups', it has: [\"group:default\", \"optional:default\"]"),
        ('[metadata]\nlock_version = "4.5.0"\nstrategy = ["inherit_metadata"]\n[[package]]\nname = "foo"', None, "The pdm.lock package 'foo' has no 'version'"),
        ('[metadata]\nlock_version = "4.5.0"\nstrategy = ["inherit_metadata"]\n[[package]]\nname = "foo"\nversion = "1.0"', None, "The pdm.lock package 'foo' has no 'files'"),
        ('[metadata]\nlock_version = "4.5.0"\nstrategy = ["inherit_metadata"]\n[[package]]\nname = "foo"\nversion = "1.0"\ngit = "https://example.org/foo.git"', None, "The pdm.lock package 'foo' from 'git' has no 'revision'"),
    ]:
        failures = []
        _entries(contents, failures, dependency_groups = select)
        env.expect.where(contents = contents).that_collection(failures).contains_exactly([want])

    # The platforms that do not match the targets are ignored
    failures = []
    lock = _entries('[metadata]\nlock_version = "4.5.0"\nstrategy = ["inherit_metadata"]\n[[metadata.targets]]\nrequires_python = ">=3.13"', failures)
    env.expect.that_collection(lock.platforms).contains_exactly([])
    env.expect.that_collection(failures).contains_exactly([
        "The pdm.lock 'targets' do not match the Python version 3.12.4 of the '{}' platform, ignoring it".format(p)
        for p in sorted(_PLATFORMS)
    ])

_tests.append(_test_errors)

def pdm_lock_test_suite(name):
    """Create the test suite.

    Args:
        name: the name of the test suite
    """
    test_suite(name = name, basic_tests = _tests)
