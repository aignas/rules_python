(pypi) The {obj}`pip.parse` hubs now share the repository of a downloaded
wheel across the Python versions, and the `uv.lock` hubs also across the hubs,
when its arguments match, so fewer wheels are extracted
([#2948](https://github.com/bazel-contrib/rules_python/issues/2948)).
