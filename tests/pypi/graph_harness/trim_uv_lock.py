"""Trim a uv.lock file to a workspace root and the closure of some deps.

The real uv.lock files have hundreds of packages. This keeps one workspace
root, the selected direct dependencies, extras and dependency groups of it and
the closure of them. The extras of the other packages are kept when a kept
edge requests them, so the extras chains, the forks (the entries of the same
package with different versions) and the markers of the edges are kept.

Usage:

    python3 trim_uv_lock.py IN OUT --root NAME --dep NAME [--dep NAME...] \
        [--extra NAME...] [--group NAME...] [--python-tag cp312]
"""

import argparse
import json
import re
import sys

import tomllib

_BARE_KEY = re.compile(r"^[A-Za-z0-9_-]+$")


def _norm(name):
    return re.sub(r"[-_.]+", "-", name).lower()


def _key(key):
    return key if _BARE_KEY.match(key) else json.dumps(key)


def _value(value):
    if isinstance(value, bool):
        return "true" if value else "false"
    if isinstance(value, (int, float)):
        return str(value)
    if isinstance(value, str):
        return json.dumps(value, ensure_ascii=False)
    if isinstance(value, list):
        return "[" + ", ".join(_value(v) for v in value) + "]"
    if isinstance(value, dict):
        items = ", ".join(f"{_key(k)} = {_value(v)}" for k, v in value.items())
        return "{ " + items + " }" if items else "{}"
    raise TypeError(f"unsupported TOML value: {value!r}")


def _is_table(value):
    """Return True if the value is written as a `[table]`, not inline."""
    if not isinstance(value, dict):
        return False
    for v in value.values():
        if isinstance(v, dict):
            return True
        if isinstance(v, list) and any(isinstance(x, dict) for x in v):
            return True
    return False


def _write_table(out, path, table):
    """Write the keys of a table and then its sub-tables."""
    for key, value in table.items():
        if _is_table(value) or (path == () and key == "package"):
            continue
        if (
            isinstance(value, list)
            and value
            and (isinstance(value[0], dict) or len(_value(value)) > 80)
        ):
            out.append(f"{_key(key)} = [")
            for item in value:
                out.append(f"    {_value(item)},")
            out.append("]")
        else:
            out.append(f"{_key(key)} = {_value(value)}")

    for key, value in table.items():
        if _is_table(value):
            sub = path + (key,)
            out.append("")
            out.append("[" + ".".join(_key(k) for k in sub) + "]")
            _write_table(out, sub, value)


def dumps(lock):
    """Write the uv.lock contents in the layout that uv uses."""
    out = []
    _write_table(out, (), lock)
    for pkg in lock.get("package", []):
        out.append("")
        out.append("[[package]]")
        _write_table(out, ("package",), pkg)
    return "\n".join(out).lstrip("\n") + "\n"


def _targets(by_name, packages, dep):
    """Return the indexes of the entries that a dependency edge points to."""
    ret = []
    for i in by_name.get(_norm(dep["name"]), []):
        pkg = packages[i]
        if "version" in dep and dep["version"] != pkg.get("version"):
            continue
        if "source" in dep and dep["source"] != pkg.get("source"):
            continue
        ret.append(i)
    return ret


def _cp(tag):
    """Return the version of a `cp3XY` tag as an int, e.g. 312."""
    return int(tag.removeprefix("cp"))


def _keep_wheel(wheel, python_tag):
    """Return True if the wheel can be used with the Python tag, e.g. `cp312`."""
    url = wheel.get("url") or wheel.get("filename") or wheel.get("path")
    name = url.rpartition("/")[2].removesuffix(".whl")
    py_tags, abi, _ = name.split("-")[-3:]
    for tag in py_tags.split("."):
        if tag.startswith("py") or tag == python_tag:
            return True
        if abi == "abi3" and tag.startswith("cp") and _cp(tag) <= _cp(python_tag):
            return True
    return False


def trim(lock, *, root, deps, extras, groups, python_tag=None):
    """Return the trimmed uv.lock contents."""
    packages = lock["package"]
    by_name = {}
    for i, pkg in enumerate(packages):
        by_name.setdefault(_norm(pkg["name"]), []).append(i)

    roots = by_name.get(_norm(root))
    if not roots or len(roots) != 1:
        sys.exit(f"expected one package named {root!r} in the lock")
    root_idx = roots[0]
    keep_deps = {_norm(d) for d in deps}

    root_pkg = dict(packages[root_idx])
    root_pkg["dependencies"] = [
        d for d in root_pkg.get("dependencies", []) if _norm(d["name"]) in keep_deps
    ]
    root_pkg["optional-dependencies"] = {
        k: v
        for k, v in root_pkg.get("optional-dependencies", {}).items()
        if k in extras
    }
    root_pkg["dev-dependencies"] = {
        k: v for k, v in root_pkg.get("dev-dependencies", {}).items() if k in groups
    }
    packages = list(packages)
    packages[root_idx] = root_pkg

    # dict[int, set[str]]: the kept entries and their kept extras.
    kept = {root_idx: set(root_pkg["optional-dependencies"])}
    queue = [(root_idx, None)]
    while queue:
        i, extra = queue.pop()
        pkg = packages[i]
        if extra is None:
            edges = list(pkg.get("dependencies", []))
            if i == root_idx:
                for table in ("optional-dependencies", "dev-dependencies"):
                    for group in pkg[table].values():
                        edges.extend(group)
        else:
            edges = pkg.get("optional-dependencies", {}).get(extra, [])

        for dep in edges:
            for target in _targets(by_name, packages, dep):
                if target not in kept:
                    kept[target] = set()
                    queue.append((target, None))
                for e in dep.get("extra", []):
                    if e not in kept[target]:
                        kept[target].add(e)
                        queue.append((target, e))

    names = {_norm(packages[i]["name"]) for i in kept}
    out_packages = []
    for i, pkg in enumerate(packages):
        if i not in kept:
            continue
        pkg = dict(pkg)
        if "optional-dependencies" in pkg:
            pkg["optional-dependencies"] = {
                k: v for k, v in pkg["optional-dependencies"].items() if k in kept[i]
            }
            if not pkg["optional-dependencies"]:
                del pkg["optional-dependencies"]
        if python_tag and "wheels" in pkg:
            pkg["wheels"] = [w for w in pkg["wheels"] if _keep_wheel(w, python_tag)]
        if i != root_idx:
            pkg.pop("dev-dependencies", None)
        elif not pkg["dev-dependencies"]:
            del pkg["dev-dependencies"]
        if "provides-extras" in pkg:
            pkg["provides-extras"] = [e for e in pkg["provides-extras"] if e in kept[i]]
        if "metadata" in pkg:
            metadata = dict(pkg["metadata"])
            metadata["requires-dist"] = [
                d
                for d in metadata.get("requires-dist", [])
                if _norm(d["name"]) in names
            ]
            if "requires-dev" in metadata:
                metadata["requires-dev"] = {
                    k: v for k, v in metadata["requires-dev"].items() if k in groups
                }
                if i != root_idx or not metadata["requires-dev"]:
                    del metadata["requires-dev"]
            pkg["metadata"] = metadata
        out_packages.append(pkg)

    ret = {k: v for k, v in lock.items() if k not in ("manifest", "package")}
    manifest = lock.get("manifest")
    if manifest:
        ret["manifest"] = _trim_manifest(manifest, names)
    ret["package"] = out_packages
    return ret


def _name(item):
    """Return the package name of a `members` or `constraints` item."""
    return item if isinstance(item, str) else item["name"]


def _trim_manifest(manifest, names):
    ret = {}
    for key, value in manifest.items():
        if key == "dependency-groups":
            # The dependency groups of the members that are not kept.
            continue
        if isinstance(value, list):
            value = [v for v in value if _norm(_name(v)) in names]
        if value:
            ret[key] = value
    return ret


def main():
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("input")
    parser.add_argument("output")
    parser.add_argument("--root", required=True, help="the workspace root")
    parser.add_argument(
        "--dep", action="append", default=[], help="a direct dep of the root to keep"
    )
    parser.add_argument(
        "--extra", action="append", default=[], help="an extra of the root to keep"
    )
    parser.add_argument(
        "--group",
        action="append",
        default=[],
        help="a dependency group of the root to keep",
    )
    parser.add_argument(
        "--python-tag",
        help="keep only the wheels for this Python tag, e.g. `cp312`",
    )
    args = parser.parse_args()

    with open(args.input, "rb") as f:
        lock = tomllib.load(f)
    trimmed = trim(
        lock,
        root=args.root,
        deps=args.dep,
        extras=set(args.extra),
        groups=set(args.group),
        python_tag=args.python_tag,
    )
    text = dumps(trimmed)

    # The written file has the same contents as the trimmed lock.
    if tomllib.loads(text) != trimmed:
        sys.exit("BUG: the written lock differs from the trimmed lock")
    with open(args.output, "w") as f:
        f.write(text)
    print(
        f"{args.output}: kept {len(trimmed['package'])} of "
        f"{len(lock['package'])} packages",
        file=sys.stderr,
    )


if __name__ == "__main__":
    main()
