""

load("@rules_testing//lib:test_suite.bzl", "test_suite")
load("//python/private/pypi:metadata_graph.bzl", "metadata_fact", "metadata_graph")  # buildifier: disable=bzl-visibility

_tests = []

# Recorded from https://pypi.org/simple/requests/, with the description
# shortened.
_REQUESTS_METADATA = """\
Metadata-Version: 2.1
Name: requests
Version: 2.32.3
Summary: Python HTTP for Humans.
Home-page: https://requests.readthedocs.io
Author: Kenneth Reitz
Author-email: me@kennethreitz.org
License: Apache-2.0
Project-URL: Documentation, https://requests.readthedocs.io
Project-URL: Source, https://github.com/psf/requests
Classifier: Development Status :: 5 - Production/Stable
Requires-Python: >=3.8
Description-Content-Type: text/markdown
License-File: LICENSE
Requires-Dist: charset-normalizer<4,>=2
Requires-Dist: idna<4,>=2.5
Requires-Dist: urllib3<3,>=1.21.1
Requires-Dist: certifi>=2017.4.17
Provides-Extra: security
Provides-Extra: socks
Requires-Dist: PySocks!=1.5.7,>=1.5.6; extra == "socks"
Provides-Extra: use-chardet-on-py3
Requires-Dist: chardet<6,>=3.0.2; extra == "use-chardet-on-py3"

# Requests

Requires-Dist: this is a part of the description
"""

_REQUESTS_FACT = {
    "name": "requests",
    "provides_extra": ["security", "socks", "use_chardet_on_py3"],
    "requires_dist": [
        "charset-normalizer",
        "idna",
        "urllib3",
        "certifi",
        "pysocks; extra == \"socks\"",
        "chardet; extra == \"use-chardet-on-py3\"",
    ],
    "version": "2.32.3",
}

def _test_metadata_fact(env):
    env.expect.that_dict(metadata_fact(_REQUESTS_METADATA)).contains_exactly(_REQUESTS_FACT)

_tests.append(_test_metadata_fact)

def _test_metadata_fact_continuation_lines(env):
    got = metadata_fact("""\
Metadata-Version: 2.1
Name: Foo.Bar
Version: 1.0
Requires-Dist: Baz[Y,x] >=1.0 ;
\textra == "Some.Extra"
Requires-Dist: qux
""")
    env.expect.that_dict(got).contains_exactly({
        "name": "Foo.Bar",
        "requires_dist": ["baz[x,y]; extra == \"Some.Extra\"", "qux"],
        "version": "1.0",
    })

    # The names and the extras are normalized in the graph.
    env.expect.that_dict(metadata_graph([got], packages = ["baz", "foo_bar", "qux"])).contains_exactly({
        "foo_bar": {"qux": ""},
        "foo_bar[some_extra]": {
            "baz": "",
            "baz[x]": "",
            "baz[y]": "",
            "foo_bar": "",
        },
    })

_tests.append(_test_metadata_fact_continuation_lines)

def _test_metadata_fact_invalid(env):
    env.expect.that_bool(metadata_fact("Version: 1.0\n") == None).equals(True)
    env.expect.that_bool(metadata_fact("Name: foo\n") == None).equals(True)
    env.expect.that_bool(metadata_fact("") == None).equals(True)

_tests.append(_test_metadata_fact_invalid)

def _test_metadata_graph_requests(env):
    got = metadata_graph(
        [metadata_fact(_REQUESTS_METADATA)],
        # `chardet` is not in the hub.
        packages = {
            "certifi": None,
            "charset_normalizer": None,
            "idna": None,
            "pysocks": None,
            "requests": None,
            "urllib3": None,
        },
    )
    env.expect.that_dict(got).contains_exactly({
        "requests": {
            "certifi": "",
            "charset_normalizer": "",
            "idna": "",
            "urllib3": "",
        },
        "requests[security]": {"requests": ""},
        "requests[socks]": {"pysocks": "", "requests": ""},
        "requests[use_chardet_on_py3]": {"requests": ""},
    })

_tests.append(_test_metadata_graph_requests)

def _test_metadata_graph_markers(env):
    # NOTE: no `Provides-Extra`, the extras are only in the markers.
    fact = metadata_fact("""\
Name: foo
Version: 1.0
Requires-Dist: bar; sys_platform == "win32"
Requires-Dist: bar; sys_platform == "darwin"
Requires-Dist: baz[x]; extra == "all" and python_version < "3.11"
Requires-Dist: foo[test]; extra == "all"
Requires-Dist: qux; extra == "test" or sys_platform == "linux"
Requires-Dist: not-in-hub; extra == "all"
""")
    got = metadata_graph(
        [fact],
        packages = ["bar", "baz", "foo", "qux"],
    )
    env.expect.that_dict(got).contains_exactly({
        "foo": {
            "bar": "(sys_platform == \"darwin\") or (sys_platform == \"win32\")",
            "qux": "sys_platform == \"linux\"",
        },
        "foo[all]": {
            "baz": "python_version < \"3.11\"",
            "baz[x]": "python_version < \"3.11\"",
            "foo": "",
            "foo[test]": "",
        },
        "foo[test]": {
            "foo": "",
            "qux": "",
        },
    })

_tests.append(_test_metadata_graph_markers)

def _test_metadata_graph_merges_wheels(env):
    """The wheels of a package for different platforms are merged."""
    got = metadata_graph(
        [
            {"name": "foo", "requires_dist": ["bar"], "version": "1.0"},
            {
                "name": "foo",
                "requires_dist": ["bar; python_version < \"3.9\"", "baz; os_name == \"nt\""],
                "version": "1.0",
            },
            {"name": "bar", "version": "1.0"},
        ],
        packages = ["bar", "baz", "foo"],
    )
    env.expect.that_dict(got).contains_exactly({
        "bar": {},
        "foo": {
            "bar": "",
            "baz": "os_name == \"nt\"",
        },
    })

_tests.append(_test_metadata_graph_merges_wheels)

def metadata_graph_test_suite(name):
    """Create the test suite.

    Args:
        name: the name of the test suite
    """
    test_suite(name = name, basic_tests = _tests)
