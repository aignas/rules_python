"""Build the dependency graph of the packages of a hub from a lock file.

The graph is rendered in the hub repository, so that the whl repositories
only need to have the files of the packages, see {obj}`hub_graph`.
"""

def graph_node(name, extra = ""):
    """The target of a package or of its extra, e.g. `foo` or `foo[bar]`."""
    return "{}[{}]".format(name, extra) if extra else name

def and_markers(first, second):
    """Return the marker that matches when both markers match.

    Args:
        first: {type}`str` a marker, an empty string matches on all of the
            platforms.
        second: {type}`str` the other marker.

    Returns:
        {type}`str` the marker, an empty string if it matches on all of the
        platforms.
    """
    if not first:
        return second
    if not second:
        return first
    return "({}) and ({})".format(first, second)

def or_markers(markers):
    """Return the marker that matches when any of the markers matches.

    Args:
        markers: {type}`list[str]` the markers, an empty string matches on
            all of the platforms.

    Returns:
        {type}`str` the marker, an empty string if it matches on all of the
        platforms.
    """
    unique = sorted({m: None for m in markers})
    if not unique or "" in unique:
        return ""
    if len(unique) == 1:
        return unique[0]
    return " or ".join(["({})".format(m) for m in unique])

def _has_extra_marker(marker):
    """Whether the marker uses the `extra` variable.

    uv only writes the `extra` variable in the markers of the dependencies
    with the `[tool.uv] conflicts` setting. The quoted values are not
    variables, e.g. `platform_release == 'extra'`.
    """
    if "extra" not in marker:
        # Most of the markers do not have it, so they are not scanned.
        return False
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

# The number of the distinct markers of the dependencies on the extras of a
# package itself, see `_package_targets`.
_MAX_SELF_MARKERS = 10

def _conjunction_marker(conjunction):
    """Return the marker of a conjunction of markers, see `_table_edges`."""
    marker = ""
    for m in conjunction:
        marker = and_markers(marker, m)
    return marker

def _with_marker(conjunction, marker):
    """Return the conjunction with the marker, see `_table_edges`."""
    if not marker or marker in conjunction:
        return conjunction
    return tuple(sorted(list(conjunction) + [marker]))

def _implies(conjunction, other):
    """Whether the conjunction has all of the markers of the other one."""
    for m in other:
        if m not in conjunction:
            return False
    return True

def _table_edges(name, deps, extra, self_markers):
    """Return the edges of a table of the package.

    The dependencies on the extras of the package itself are replaced with
    the edges of those extras, so that the targets of a package do not depend
    on each other, which could be a cycle.

    The paths that reach a table are the conjunctions of the markers of their
    edges. A table is visited again when a path reaches it on a platform where
    none of its known paths do, i.e. with a conjunction without all of the
    markers of any known one. The conjunctions are sets of the markers of the
    edges, so the cycles between the extras of the package end. The edges to
    the other packages are added once the paths are known.

    Args:
        name: {type}`str` the name of the package.
        deps: {type}`dict[str, list[struct]]` the {obj}`lock_dep` edges.
        extra: {type}`str` the table, `""` for the package without extras.
        self_markers: {type}`int` the number of the distinct markers of the
            dependencies on the extras of the package itself.

    Returns:
        {type}`dict[str, list[str]]` the nodes to their markers.
    """

    # The tables to the conjunctions of the paths that reach them, none of
    # which has all of the markers of another one.
    contexts = {extra: [()]}
    queue = [extra]

    # Each table is queued at most once for each conjunction.
    for _ in range(len(deps) * (1 << self_markers) + 1):
        if not queue:
            break
        table = queue.pop()
        for dep in deps[table]:
            if dep.name != name:
                continue
            for e in dep.extras:
                if e not in deps:
                    # An extra without a table adds no dependencies.
                    continue
                known = contexts.get(e, [])
                widened = False
                for conjunction in contexts[table]:
                    conjunction = _with_marker(conjunction, dep.marker)
                    implied = False
                    for k in known:
                        if _implies(conjunction, k):
                            implied = True
                            break
                    if implied:
                        continue
                    known = [
                        k
                        for k in known
                        if not _implies(k, conjunction)
                    ] + [conjunction]
                    widened = True
                if widened:
                    contexts[e] = known
                    queue.append(e)

    if queue:
        fail("BUG: the extras of '{}' were not visited in time".format(name))

    edges = {}
    for table, conjunctions in contexts.items():
        for dep in deps[table]:
            if dep.name == name:
                continue
            for conjunction in conjunctions:
                marker = _conjunction_marker(
                    _with_marker(conjunction, dep.marker),
                )
                for e in dep.extras or [""]:
                    node = graph_node(dep.name, e)
                    edges.setdefault(node, []).append(marker)
    return edges

def _package_targets(name, deps, *, lock_deps, all_extras, dropped, conflicts):
    """Return the targets of a lock entry of a package.

    Args:
        name: {type}`str` the name of the package.
        deps: {type}`dict[str, list[struct]]` the {obj}`lock_dep` edges.
        lock_deps: {type}`dict[str, dict[str, struct]]` see `hub_graph`.
        all_extras: {type}`dict[str, dict[str, None]]` the extras of each
            package, it is modified.
        dropped: {type}`dict[str, None]` the edges to the packages that are
            not in the hub, it is modified.
        conflicts: {type}`dict[str, None]` the edges with the markers of the
            uv conflicts, it is modified.

    Returns:
        {type}`dict[str, dict[str, str]]` the targets, `""` for the package
        without extras, to the nodes that they depend on and their markers,
        both sorted.
    """
    self_markers = {}
    for table_deps in deps.values():
        for dep in table_deps:
            if dep.name == name and dep.marker:
                self_markers[dep.marker] = None
    if len(self_markers) > _MAX_SELF_MARKERS:
        fail((
            "The package '{}' has dependencies on its own extras with {} " +
            "different markers, at most {} are supported: {}"
        ).format(
            name,
            len(self_markers),
            _MAX_SELF_MARKERS,
            ", ".join(sorted(self_markers)),
        ))

    targets = {}
    for extra in deps:
        if extra:
            all_extras[name][extra] = None
        kept = {}
        edges = _table_edges(name, deps, extra, len(self_markers))
        for node, markers in edges.items():
            dep, _, dep_extra = node.partition("[")
            for m in markers:
                if _has_extra_marker(m):
                    edge = "{} -> {}; {}".format(name, node, m)
                    conflicts[edge] = None
            if dep not in lock_deps:
                dropped["{} -> {}".format(name, dep)] = None
                continue
            if dep_extra:
                all_extras.setdefault(dep, {})[dep_extra[:-1]] = None
            kept[node] = or_markers(markers)
        if kept or extra:
            targets[extra] = kept

    # The targets of the extras depend on the package without extras, so
    # they do not need its unconditional dependencies.
    base = targets.get("", {})
    sorted_targets = {}
    for extra, edges in sorted(targets.items()):
        sorted_targets[extra] = {
            n: edges[n]
            for n in sorted(edges)
            if not extra or base.get(n) != ""
        }
    return sorted_targets

def hub_graph(*, lock_deps, extras):
    """Build the graph of the hub.

    Args:
        lock_deps: {type}`dict[str, dict[str, struct]]` the packages to their
            whl repositories to the lock entry of the repository, with its
            `version`, the `marker` of its platforms and its {obj}`lock_dep`
            edges in `deps`.
        extras: {type}`dict[str, list[str]]` the extras of each package that
            are selected by the config settings of the hub.

    Returns:
        A struct with:
        * `packages`: {type}`dict[str, dict]` the package to the JSON
          compatible value with its `extras` and `variants`, each variant has
          the `repos` that use it, the `version` of the package and the
          `deps` of each target, `""` for the package without extras, as the
          dependency (e.g. `bar` or `bar[x]`) to the marker of the edge.
        * `dropped`: {type}`list[str]` the edges to the packages that are not
          in the hub.
        * `conflicts`: {type}`list[str]` the edges and the lock entries with
          markers that use the `extra` variable.
    """
    dropped = {}
    conflicts = {}
    all_extras = {}
    variants_by_package = {}
    for name, repos in lock_deps.items():
        all_extras.setdefault(name, {}).update({
            e: None
            for e in extras.get(name, [])
        })
        variants = {}

        # The repositories of the same entry, e.g. for different platforms,
        # have the same targets.
        targets_by_deps = {}
        for repo, entry in repos.items():
            if _has_extra_marker(entry.marker):
                # uv forks the packages for the conflicting extras in the
                # `resolution-markers`.
                conflicts["{}; {}".format(name, entry.marker)] = None
            deps_key = json.encode(entry.deps)
            if deps_key not in targets_by_deps:
                targets_by_deps[deps_key] = _package_targets(
                    name,
                    entry.deps,
                    lock_deps = lock_deps,
                    all_extras = all_extras,
                    dropped = dropped,
                    conflicts = conflicts,
                )
            sorted_targets = targets_by_deps[deps_key]
            key = json.encode([entry.version, sorted_targets])
            variants.setdefault(key, struct(
                deps = sorted_targets,
                repos = [],
                version = entry.version,
            )).repos.append(repo)
        variants_by_package[name] = variants

    packages = {}
    for name in sorted(variants_by_package):
        variants = [
            {"deps": v.deps, "repos": sorted(v.repos), "version": v.version}
            for v in variants_by_package[name].values()
        ]
        packages[name] = {
            "extras": sorted(all_extras.get(name, {})),
            "variants": sorted(variants, key = lambda v: v["repos"]),
        }

    return struct(
        # dict[str, dict]: the graph of each package.
        packages = packages,
        # list[str]: the edges to the packages that are not in the hub.
        dropped = sorted(dropped),
        # list[str]: the edges with the markers of the uv conflicts.
        conflicts = sorted(conflicts),
    )
