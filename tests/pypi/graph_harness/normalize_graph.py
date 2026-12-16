"""Turn the `--output=graph` of a hub `genquery` into a sorted golden file.

The canonical repository name of the hub is dropped, so that the golden file
does not depend on the Bazel version or on the name of the hub. Each target is
followed by its sorted dependencies, a dependency that comes from a `select()`
has the config setting of it after `if`.

Usage:

    python3 normalize_graph.py IN OUT
"""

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


def normalize(lines):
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
        out.append(target)
        for dep, condition in sorted(deps[target].items()):
            out.append(f"    {dep}{condition}")
    return "\n".join(out) + "\n"


def main():
    src, dst = sys.argv[1:]
    with open(src) as f:
        text = normalize(f)
    with open(dst, "w") as f:
        f.write(text)


if __name__ == "__main__":
    main()
