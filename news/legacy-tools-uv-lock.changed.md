(pypi) Sdist builds in `whl_library` and {obj}`compile_pip_requirements` now
fetch only the tool wheels they use; `installer`, `pep517` and
`more_itertools` are no longer fetched.
