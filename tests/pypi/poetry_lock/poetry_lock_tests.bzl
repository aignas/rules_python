"""Tests for reading the poetry.lock files."""

load("@rules_testing//lib:test_suite.bzl", "test_suite")
load("@toml.bzl", "toml")
load("//python/private:repo_utils.bzl", "repo_utils")  # buildifier: disable=bzl-visibility
load("//python/private/pypi:lock_model.bzl", "lock_requirements")  # buildifier: disable=bzl-visibility
load("//python/private/pypi:pep508_env.bzl", pep508_env = "env")  # buildifier: disable=bzl-visibility
load("//python/private/pypi:poetry_lock.bzl", "poetry_lock_entries")  # buildifier: disable=bzl-visibility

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
    return poetry_lock_entries(
        toml.decode(contents),
        all_platforms = sorted(_PLATFORMS),
        platforms = _PLATFORMS,
        logger = _logger(failures),
        _fail = failures.append,
        **kwargs
    )

def _deps(entry):
    return sorted([(d.name, tuple(d.extras), d.marker, d.extra) for d in entry.dependencies])

# An excerpt of the poetry.lock of python-poetry/poetry at commit
# 3e3f1827b91d1c9b11be8fe6a8bcdb59732d2bfe (lock-version 2.1, the markers
# of each group).
_POETRY = """\
[[package]]
name = "colorama"
version = "0.4.6"
description = "Cross-platform colored terminal text."
optional = false
python-versions = "!=3.0.*,!=3.1.*,!=3.2.*,!=3.3.*,!=3.4.*,!=3.5.*,!=3.6.*,>=2.7"
groups = ["main", "github-actions", "test"]
files = [
    {file = "colorama-0.4.6-py2.py3-none-any.whl", hash = "sha256:4f1d9991f5acc0ca119f9d443620b77f9d6b33703e51011c16baf57afb285fc6"},
    {file = "colorama-0.4.6.tar.gz", hash = "sha256:08695f5cb7ed6e0531a20572697297273c47b8cae5a63ffc6d6ed5c201be6e44"},
]
markers = {main = "os_name == \\"nt\\"", github-actions = "sys_platform == \\"win32\\"", test = "sys_platform == \\"win32\\""}

[[package]]
name = "requests"
version = "2.34.2"
description = "Python HTTP for Humans."
optional = false
python-versions = ">=3.10"
groups = ["main", "test"]
files = [
    {file = "requests-2.34.2-py3-none-any.whl", hash = "sha256:2a0d60c172f83ac6ab31e4554906c0f3b3588d37b5cb939b1c061f4907e278e0"},
    {file = "requests-2.34.2.tar.gz", hash = "sha256:f288924cae4e29463698d6d60bc6a4da69c89185ad1e0bcc4104f584e960b9ed"},
]

[package.dependencies]
certifi = ">=2023.5.7"
charset_normalizer = ">=2,<4"
idna = ">=2.5,<4"
urllib3 = ">=1.26,<3"

[package.extras]
socks = ["PySocks (>=1.5.6,!=1.5.7)"]
use-chardet-on-py3 = ["chardet (>=3.0.2,<8)"]

[metadata]
lock-version = "2.1"
python-versions = ">=3.11,<4"
content-hash = "dd3a1e0a282cca44ef59adb72d66894b6322574e4e2c5c74e1cbc1c698404754"
"""

def _test_poetry(env):
    failures = []
    lock = _entries(_POETRY, failures)
    env.expect.that_collection(failures).contains_exactly([])
    env.expect.that_collection(lock.platforms).contains_exactly(sorted(_PLATFORMS))
    env.expect.that_dict(lock.index_urls).contains_exactly({})

    # The `main` group is selected, colorama has a marker for it
    env.expect.that_collection([(e.name, e.target_platforms) for e in lock.entries]).contains_exactly([
        ("colorama", ["windows_x86_64"]),
        ("requests", sorted(_PLATFORMS)),
    ])

    requests = lock.entries[1]
    env.expect.that_collection(_deps(requests)).contains_exactly([
        ("certifi", (), "", ""),
        ("chardet", (), "", "use_chardet_on_py3"),
        ("charset_normalizer", (), "", ""),
        ("idna", (), "", ""),
        ("pysocks", (), "", "socks"),
        ("urllib3", (), "", ""),
    ])

    # The files without a URL are found on the index later
    env.expect.that_collection([
        (d.filename, d.url, d.digest)
        for d in requests.wheels + [requests.sdist]
    ]).contains_exactly([
        ("requests-2.34.2-py3-none-any.whl", "", "sha256:2a0d60c172f83ac6ab31e4554906c0f3b3588d37b5cb939b1c061f4907e278e0"),
        ("requests-2.34.2.tar.gz", "", "sha256:f288924cae4e29463698d6d60bc6a4da69c89185ad1e0bcc4104f584e960b9ed"),
    ])

_tests.append(_test_poetry)

# An excerpt of the poetry.lock of nautobot/nautobot at commit
# d0fc22fc9fce37212e3429ac720790552f3c1063 (lock-version 2.1, the extras
# of the project, a group without a marker and a directory source).
_NAUTOBOT = """\
[[package]]
name = "django-auth-ldap"
version = "5.4.0"
description = "Django LDAP authentication backend"
optional = true
python-versions = ">=3.11"
groups = ["main"]
markers = "extra == \\"all\\" or extra == \\"ldap\\""
files = [
    {file = "django_auth_ldap-5.4.0-py3-none-any.whl", hash = "sha256:8a8e38add49be404e885e94216ff8e7611e11e55bf6cb6576c3b560a6a25dc20"},
    {file = "django_auth_ldap-5.4.0.tar.gz", hash = "sha256:66740dbfba0f41ea6c030bc53974787cbc2f27ed1f3796ebf9fe0cbc9917605e"},
]

[package.dependencies]
Django = ">=5.2"
python-ldap = ">=3.1"

[[package]]
name = "example-app"
version = "1.0.0"
description = "Nautobot example app that does a whole lot of nothing."
optional = false
python-versions = ">=3.11,<3.15"
groups = ["dev"]
files = []
develop = true

[package.source]
type = "directory"
url = "examples/example_app"

[[package]]
name = "tzdata"
version = "2026.6"
description = "Provider of IANA time zone data"
optional = false
python-versions = ">=2"
groups = ["main", "dev"]
files = [
    {file = "tzdata-2026.6-py2.py3-none-any.whl", hash = "sha256:0a10eec6e13ef16b627fabed9a5f2ba61a62b1c67f327305f4e7e412a70b4aec"},
    {file = "tzdata-2026.6.tar.gz", hash = "sha256:85d2cd9c09f81f0bb29db27759fc83af4f1e620efb814f8c5bf8b4cc4feece6d"},
]
markers = {dev = "sys_platform == \\"win32\\" or platform_system == \\"Windows\\""}

[extras]
all = ["django-auth-ldap", "django-storages", "mysqlclient", "napalm", "social-auth-core"]
ldap = ["django-auth-ldap"]
mysql = ["mysqlclient"]
napalm = ["napalm"]
remote-storage = ["django-storages"]
sso = ["social-auth-core"]

[metadata]
lock-version = "2.1"
python-versions = ">=3.11,<3.15"
content-hash = "cd1447afc52aea032760e25825ca38c65e135479fff69748b0a2908082f4853a"
"""

def _test_nautobot(env):
    failures = []
    lock = _entries(_NAUTOBOT, failures)
    env.expect.that_collection(failures).contains_exactly([])

    # The directory source is ignored and the optional package needs an extra
    env.expect.that_collection([(e.name, e.target_platforms) for e in lock.entries]).contains_exactly([
        ("django-auth-ldap", []),
        ("tzdata", sorted(_PLATFORMS)),
    ])
    env.expect.that_collection(_deps(lock.entries[0])).contains_exactly([
        ("django", (), "", ""),
        ("python_ldap", (), "", ""),
    ])

    # The configured dependency groups replace the `main` group
    for select, want in {
        ("default", "optional:LDAP"): ["django-auth-ldap", "tzdata"],
        ("default", "optional:all"): ["django-auth-ldap", "tzdata"],
        ("default", "optional:mysql"): ["tzdata"],
        # The extras of the project need the `main` group
        ("optional:ldap",): [],
        # tzdata is only used on Windows in the `dev` group
        ("group:dev",): [],
    }.items():
        lock = _entries(_NAUTOBOT, failures, dependency_groups = list(select))
        env.expect.where(select = select).that_collection([
            e.name
            for e in lock.entries
            if e.target_platforms == sorted(_PLATFORMS)
        ]).contains_exactly(want)
    env.expect.that_collection(failures).contains_exactly([])

_tests.append(_test_nautobot)

_SOURCES = """\
[[package]]
name = "private"
version = "1.0"
groups = ["main"]
files = [{file = "private-1.0-py3-none-any.whl", hash = "sha256:deadbeef"}]

[package.source]
type = "legacy"
url = "https://example.org/simple"
reference = "private"

[[package]]
name = "from-wheel-url"
version = "3.0"
groups = ["main"]
files = [{file = "from_wheel_url-3.0-py3-none-any.whl", hash = "sha256:deadb00f"}]

[package.source]
type = "url"
url = "https://example.org/from_wheel_url-3.0-py3-none-any.whl"

[[package]]
name = "from-archive"
version = "2.0"
groups = ["main"]
files = [{file = "mono.zip", hash = "sha256:deadbaaf"}]

[package.source]
type = "url"
url = "https://example.org/mono.zip"
subdirectory = "pkg"

[[package]]
name = "from-git"
version = "0.1"
groups = ["main"]
files = []

[package.source]
type = "git"
url = "https://github.com/org/repo.git"
reference = "main"
resolved_reference = "0123abcd"
subdirectory = "python"

[[package]]
name = "local-wheel"
version = "1.0"
groups = ["main"]
files = [{file = "local_wheel-1.0-py3-none-any.whl", hash = "sha256:deadb11f"}]

[package.source]
type = "file"
url = "wheels/local_wheel-1.0-py3-none-any.whl"

[metadata]
lock-version = "2.1"
python-versions = ">=3.8,<3.11 || ^3.12"
"""

def _test_sources(env):
    failures = []
    lock = _entries(_SOURCES, failures)
    env.expect.that_collection(failures).contains_exactly([])

    # The local file is ignored
    env.expect.that_collection([e.name for e in lock.entries]).contains_exactly([
        "private",
        "from-wheel-url",
        "from-archive",
        "from-git",
    ])
    env.expect.that_dict(lock.index_urls).contains_exactly({"private": "https://example.org/simple"})

    # The files of the package from the legacy source are found on the index
    # later.
    entries = [e for e in lock.entries if e.name != "private"]
    got = lock_requirements(entries, all_platforms = lock.platforms, platforms = _PLATFORMS, logger = _logger(failures))
    env.expect.that_collection([
        (r.name, [(s.requirement_line, s.filename, s.url, s.digest) for s in r.srcs])
        for r in got
    ]).contains_exactly([
        ("from_archive", [("from-archive @ https://example.org/mono.zip#sha256=deadbaaf&subdirectory=pkg", "", "", "")]),
        ("from_git", [("from-git @ git+https://github.com/org/repo.git@0123abcd#subdirectory=python", "", "", "")]),
        ("from_wheel_url", [("from-wheel-url==3.0", "from_wheel_url-3.0-py3-none-any.whl", "https://example.org/from_wheel_url-3.0-py3-none-any.whl", "sha256:deadb00f")]),
    ])

_tests.append(_test_sources)

def _test_errors(env):
    for contents, select, want in [
        ('[metadata]\nlock-version = "2.0"', None, "Only the poetry.lock 'lock-version' 2.1 and newer 2.x versions are supported, got: '2.0'; lock it again with Poetry 2"),
        ('[metadata]\nlock-version = "2.1"\npython-versions = "^3.13"', None, "The poetry.lock 'python-versions = \"^3.13\"' does not match the Python version 3.12.4 of the 'linux_x86_64' platform"),
        ('[metadata]\nlock-version = "2.1"\npython-versions = "~3.11"', None, "The poetry.lock 'python-versions = \"~3.11\"' does not match the Python version 3.12.4 of the 'linux_x86_64' platform"),
        ('[metadata]\nlock-version = "2.1"\n[extras]\nsocks = ["pysocks"]', ["optional:dev"], "The poetry.lock does not have 'optional:dev' from the 'pip.configure' 'dependency_groups', it has: [\"optional:socks\"]"),
        ('[metadata]\nlock-version = "2.1"\n[[package]]\nname = "foo"', None, "The poetry.lock package 'foo' has no 'version'"),
        ('[metadata]\nlock-version = "2.1"\n[[package]]\nname = "foo"\nversion = "1.0"\nfiles = []', None, "The poetry.lock package 'foo' has no 'files'"),
        ('[metadata]\nlock-version = "2.1"\n[[package]]\nname = "foo"\nversion = "1.0"\n[package.source]\ntype = "git"\nurl = "https://example.org/foo.git"', None, "The poetry.lock package 'foo' needs a 'git' source with a 'url' and a 'resolved_reference'"),
        ('[metadata]\nlock-version = "2.1"\n[[package]]\nname = "foo"\nversion = "1.0"\n[package.source]\ntype = "hg"', None, "The poetry.lock package 'foo' has a 'hg' source, which is not supported"),
    ]:
        failures = []
        _entries(contents, failures, dependency_groups = select)
        env.expect.where(contents = contents).that_collection(failures).contains_exactly([want])

_tests.append(_test_errors)

def poetry_lock_test_suite(name):
    """Create the test suite.

    Args:
        name: the name of the test suite
    """
    test_suite(name = name, basic_tests = _tests)
