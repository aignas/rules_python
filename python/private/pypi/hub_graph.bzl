"""Get the dependencies of the packages of a hub from a lock file.

The hub creates the libraries of the packages from the dependencies with
{obj}`whl_library_deps_targets`, like the whl repositories do with the
`Requires-Dist` of the `METADATA` files, so the dependencies are returned as
`Requires-Dist` values, where the dependencies of an extra have the
`extra == "<extra>"` marker.
"""

load(":cycles.bzl", "add_edge")

def _and(first, second):
    """Return the marker that matches when both markers match."""
    if not first:
        return second
    if not second or second == first:
        return first
    return "({}) and ({})".format(first, second)

def _has_extra_marker(marker):
    """Whether the marker uses the `extra` variable.

    uv only writes the `extra` variable in the markers of the dependencies
    with the `[tool.uv] conflicts` setting. The quoted values are not
    variables, e.g. `platform_release == 'extra'`.
    """
    chars = []
    quote = ""
    for c in marker.elems():
        if quote:
            if c == quote:
                quote = ""
            chars.append(" ")
        elif c in "'\"":
            quote = c
            chars.append(" ")
        elif c in "()=!<>~":
            chars.append(" ")
        else:
            chars.append(c)
    return "extra" in "".join(chars).split(" ")

def hub_graph(*, lock_deps, extras, simplify = lambda marker: marker):
    """Get the dependencies of the packages of the hub.

    The lock entries of a package that has several versions, e.g. one for
    each platform, add the marker of their platforms, e.g. the
    `resolution-markers` of a uv.lock package, to the markers of their
    dependencies, so the dependencies of all of the entries are used
    together.

    Args:
        lock_deps: {type}`dict[str, dict[str, struct]]` the packages to their
            whl repositories to the lock entry of the repository, with its
            `version` and its {obj}`lock_dep` edges in `deps`.
        extras: {type}`dict[str, list[str]]` the extras of each package that
            are selected by the config settings of the hub.
        simplify: {type}`callable` returns the marker of an edge as it is
            used in the hub, `""` if it is true on all of the platforms and
            `None` if it is false on all of them.

    Returns:
        A struct with:
        * `packages`: {type}`dict[str, dict]` the package to the JSON
          compatible value with its `requires_dist`, `provides_extra`, which
          are the extras that have targets, and `tags`.
        * `graph`: {type}`dict[str, dict[str, dict[str, None]]]` the graph
          for finding the dependency cycles, see {obj}`uv_lock_graph`.
        * `dropped`: {type}`list[str]` the edges to the packages that are not
          in the hub.
        * `conflicts`: {type}`list[str]` the edges with markers that use the
          `extra` variable.
    """
    dropped = {}
    conflicts = {}
    graph = {}
    all_extras = {}
    requires_dist = {}
    versions = {}
    for name, repos in lock_deps.items():
        all_extras.setdefault(name, {}).update({
            e: None
            for e in extras.get(name, [])
        })
        lines = requires_dist.setdefault(name, {})
        graph.setdefault(name, {})
        for entry in repos.values():
            versions.setdefault(name, {})[entry.version] = None
            for table, edges in entry.deps.items():
                node = name
                if table:
                    node = "{}[{}]".format(name, table)
                    all_extras[name][table] = None
                    add_edge(graph, node, name, "")
                for dep in edges:
                    if dep.name not in lock_deps:
                        dropped["{} -> {}".format(name, dep.name)] = None
                        continue
                    if _has_extra_marker(dep.marker):
                        conflicts["{} -> {}; {}".format(node, dep.name, dep.marker)] = None
                        continue
                    marker = simplify(_and(entry.marker, dep.marker))
                    if marker == None:
                        # The dependency is on none of the platforms.
                        continue
                    for e in dep.extras:
                        all_extras.setdefault(dep.name, {})[e] = None
                    for target in ["{}[{}]".format(dep.name, e) for e in dep.extras] or [dep.name]:
                        add_edge(graph, node, target, marker)

                    line = dep.name
                    if dep.extras:
                        line += "[{}]".format(",".join(dep.extras))
                    if table:
                        marker = _and(marker, "extra == \"{}\"".format(table))
                    if marker:
                        line += "; " + marker
                    lines[line] = None

    packages = {}
    for name in sorted(requires_dist):
        tags = []
        if len(versions[name]) == 1 and versions[name].keys()[0]:
            tags.append("pypi_version=" + versions[name].keys()[0])
        packages[name] = {
            "provides_extra": sorted(all_extras[name]),
            "requires_dist": sorted(requires_dist[name]),
            "tags": tags,
        }

    return struct(
        # dict[str, dict]: the dependencies of each package.
        packages = packages,
        # dict[str, dict[str, dict[str, None]]]: the graph of the cycles.
        graph = graph,
        # list[str]: the edges to the packages that are not in the hub.
        dropped = sorted(dropped),
        # list[str]: the edges with the markers of the uv conflicts.
        conflicts = sorted(conflicts),
    )
