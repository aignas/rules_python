"""Repositories for the wheels of the legacy tools that rules_python uses."""

load(":legacy_tools.bzl", "WHEELS")
load(":whl_archive.bzl", "whl_archive")

def legacy_tools_repos():
    """Fetch the wheels of the legacy tools with {obj}`whl_archive`.

    This does not need a Python interpreter. The WORKSPACE equivalent is
    `pypi_deps` in `deps.bzl`.
    """
    for name, wheel in WHEELS.items():
        whl_archive(
            name = "pypi__" + name,
            requirement = name,
            urls = [wheel["url"]],
            sha256 = wheel["sha256"],
            filename = wheel["filename"],
            # Adds the `lib` target that the consumers use.
            annotation = Label(":legacy_tools_annotation.json"),
        )
