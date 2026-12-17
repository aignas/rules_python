"""Copy the generated graphs of the hubs to the golden files in the source tree.

Usage (through `bazel run //tests/pypi/graph_harness:update`):

    update_goldens.py GENERATED GOLDEN [GENERATED GOLDEN...]

The GENERATED paths are relative to the runfiles directory and the GOLDEN
paths are relative to the workspace root.
"""

import os
import shutil
import sys


def main():
    workspace = os.environ.get("BUILD_WORKSPACE_DIRECTORY")
    if not workspace:
        sys.exit("run this with `bazel run`")
    args = sys.argv[1:]
    if len(args) % 2:
        sys.exit("expected pairs of GENERATED GOLDEN paths")
    for src, dst in zip(args[::2], args[1::2]):
        dst = os.path.join(workspace, dst)
        os.makedirs(os.path.dirname(dst), exist_ok=True)
        shutil.copyfile(src, dst)
        print(f"updated {dst}")


if __name__ == "__main__":
    main()
