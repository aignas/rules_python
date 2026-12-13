# Copyright 2023 The Bazel Authors. All rights reserved.
#
# Licensed under the Apache License, Version 2.0 (the "License");
# you may not use this file except in compliance with the License.
# You may obtain a copy of the License at
#
#     http://www.apache.org/licenses/LICENSE-2.0
#
# Unless required by applicable law or agreed to in writing, software
# distributed under the License is distributed on an "AS IS" BASIS,
# WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
# See the License for the specific language governing permissions and
# limitations under the License.

"""The wheels of the legacy tools that rules_python uses.

The wheels are locked in `//dev/legacy_tools:uv.lock`.
"""

load("@bazel_tools//tools/build_defs/repo:http.bzl", "http_archive")
load("@bazel_tools//tools/build_defs/repo:utils.bzl", "maybe")
load(":legacy_tools.bzl", "GROUPS", "WHEELS")

# Mirrors the `lib` target that `whl_archive` gets via the
# `legacy_tools_annotation.json` annotation.
_GENERIC_WHEEL = """\
package(default_visibility = ["//visibility:public"])

load("@rules_python//python:py_library.bzl", "py_library")

py_library(
    name = "lib",
    srcs = glob(["site-packages/**/*.py"]),
    data = glob(["site-packages/**/*"], exclude=[
        # These entries include those put into user-installed dependencies by
        # data_exclude to avoid non-determinism.
        "**/*.py",
        "**/*.pyc",
        "**/*.pyc.*",  # During pyc creation, temp files named *.pyc.NNN are created
        "**/*.dist-info/RECORD",
    ]),
    # This makes this directory a top-level in the python import
    # search path for anything that depends on this.
    imports = ["site-packages"],
)
"""

def legacy_tool_labels(group):
    """Return the `lib` targets of the wheels of a group in `legacy_tools.bzl`.

    Args:
        group: {type}`str` the dependency group name, e.g. `pip-compile`.

    Returns:
        {type}`list[Label]` the `py_library` targets.
    """
    return [
        Label("@pypi__{}//:lib".format(name))
        for name in GROUPS[group]
    ]

def legacy_tool_metadata_files(group):
    """Return the `METADATA` files of the wheels of a group.

    The wheels are extracted into the `site-packages` directory of each
    repository, which is the parent directory of the `.dist-info` directory.

    Args:
        group: {type}`str` the dependency group name, e.g. `sdist-build`.

    Returns:
        {type}`list[Label]` the `METADATA` files.
    """
    return [
        Label("@pypi__{}//:site-packages/{}/METADATA".format(
            name,
            WHEELS[name]["dist_info"],
        ))
        for name in GROUPS[group]
    ]

def pypi_deps():
    """Fetch the wheels of the legacy tools for WORKSPACE.

    The wheels are fetched with `http_archive` instead of `whl_archive`,
    because the latter loads `@pypackaging.bzl`, which is defined by the same
    `py_repositories` call that calls this function.
    """
    for name, wheel in WHEELS.items():
        maybe(
            http_archive,
            "pypi__" + name,
            url = wheel["url"],
            sha256 = wheel["sha256"],
            type = "zip",
            add_prefix = "site-packages",
            build_file_content = _GENERIC_WHEEL,
        )
