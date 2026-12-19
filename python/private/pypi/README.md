# PyPI integration code

This code is for integrating with PyPI and other compatible indexes. At the
moment we have code for:
* Downloading packages using `pip` or `repository_ctx.download`.
* Interacting with PyPI compatible indexes via [SimpleAPI] spec.
* Locking a `requirements.in` or [PEP621] compliant `pyproject.toml`.

[PEP621]: https://peps.python.org/pep-0621/

## Targets of the whl repositories

The hub repositories have aliases to the targets of the whl repositories; the
docstring of `whl_library_deps_targets` in `whl_library_deps_targets.bzl`
lists the targets that all of the whl repositories need to have.
