"""Turn the `--output=graph` of a hub `genquery` into a sorted golden file.

The canonical repository name of the hub is dropped, so that the golden file
does not depend on the Bazel version or on the name of the hub. Each target is
followed by its sorted dependencies, a dependency that comes from a `select()`
has the config setting of it after `if`.

The targets of the packages given with `--drop-package` and the edges to them
are dropped, e.g. of a package that a metamorphic variant adds to its case.

Usage:

    python3 normalize_graph.py [--drop-package=NAME ...] IN OUT
"""

import argparse
import re
import sys

_NODE = re.compile(r'^\s*"([^"]+)"$')
_EDGE = re.compile(r'^\s*"([^"]+)" -> "([^"]+)"$')
_CONDITION = re.compile(r'^\s*\[label="([^"]+)"\];$')
_REPO = re.compile(r"@@?[^/]*//")

HEADER = """\
# The dependency graph of the hub, see tests/pypi/graph_harness/README.md.
# Update with: bazel run //tests/pypi/graph_harness:update
"""


def _label(label):
    return _REPO.sub("//", label, count=1)


def _package(label):
    # The libraries of a package are in `//_libs/<package>`.
    return label.removeprefix("//").removeprefix("_libs/").partition(":")[0]


def normalize(lines, drop_packages=()):
    """Return the golden file contents of the graph."""
    deps = {}
    last = None
    for line in lines:
        line = line.rstrip("\n")
        if m := _EDGE.match(line):
            src, dst = _label(m.group(1)), _label(m.group(2))
            last = (src, dst)
            deps.setdefault(src, {})[dst] = ""
            deps.setdefault(dst, {})
        elif m := _NODE.match(line):
            deps.setdefault(_label(m.group(1)), {})
        elif m := _CONDITION.match(line):
            if last is None:
                sys.exit(f"a condition without an edge: {line}")
            src, dst = last
            conditions = [_label(c) for c in m.group(1).split("\\n")]
            deps[src][dst] = " if " + " or ".join(sorted(conditions))
            last = None
        elif line.strip() in ("digraph mygraph {", "node [shape=box];", "}", ""):
            continue
        else:
            sys.exit(f"unexpected line in the graph output: {line}")

    out = [HEADER]
    for target in sorted(deps):
        if _package(target) in drop_packages:
            continue
        out.append(target)
        for dep, condition in sorted(deps[target].items()):
            if _package(dep) in drop_packages:
                continue
            out.append(f"    {dep}{condition}")
    return "\n".join(out) + "\n"


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--drop-package", action="append", default=[])
    parser.add_argument("src")
    parser.add_argument("dst")
    args = parser.parse_args()
    with open(args.src) as f:
        text = normalize(f, frozenset(args.drop_package))
    with open(args.dst, "w") as f:
        f.write(text)


if __name__ == "__main__":
    main()
