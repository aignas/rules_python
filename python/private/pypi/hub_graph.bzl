"""Build the dependency graph of the packages of a hub from a lock file.

The graph is rendered in the hub repository, so that the whl repositories
only need to have the files of the packages, see {obj}`hub_graph`.
"""

def _node(name, extra = ""):
    """The target of a package or of its extra, e.g. `foo` or `foo[bar]`."""
    return "{}[{}]".format(name, extra) if extra else name

def _and(first, second):
    """Return the marker that matches when both markers match."""
    if not first:
        return second
    if not second:
        return first
    return "({}) and ({})".format(first, second)

def _or(markers):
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
    with the `[tool.uv] conflicts` setting.
    """
    for c in "()=!<>'\"".elems():
        marker = marker.replace(c, " ")
    return "extra" in marker.split(" ")

def _table_edges(name, deps, extra, edges):
    """Collect the edges of a table of the package.

    The dependencies on the extras of the package itself are replaced with
    the edges of those extras, so that the targets of a package do not depend
    on each other, which could be a cycle.

    Args:
        name: {type}`str` the name of the package.
        deps: {type}`dict[str, list[struct]]` the {obj}`lock_dep` edges.
        extra: {type}`str` the table, `""` for the package without extras.
        edges: {type}`dict[str, list[str]]` the nodes to their markers, it is
            modified.
    """
    queue = [(extra, "")]
    visited = {extra: None}

    # Each extra of the package is visited once.
    for _ in range(len(deps) + 1):
        if not queue:
            break
        table, context = queue.pop()
        for dep in deps.get(table, []):
            marker = _and(context, dep.marker)
            if dep.name != name:
                for e in dep.extras or [""]:
                    edges.setdefault(_node(dep.name, e), []).append(marker)
                continue

            # NOTE: an extra that is reached with different markers only uses
            # the marker of the first path.
            for e in dep.extras:
                if e not in visited:
                    visited[e] = None
                    queue.append((e, marker))

def _package_edges(name, deps):
    """Return the edges of the targets of a package.

    Args:
        name: {type}`str` the name of the package.
        deps: {type}`dict[str, list[struct]]` the {obj}`lock_dep` edges.

    Returns:
        {type}`dict[str, dict[str, list[str]]]` the targets, `""` for the
        package without extras, to the nodes that they depend on and their
        markers.
    """
    ret = {}
    for extra in deps:
        edges = {}
        _table_edges(name, deps, extra, edges)
        ret[extra] = edges
    return ret

def hub_graph(*, lock_deps, extras):
    """Build the graph of the hub.

    Args:
        lock_deps: {type}`dict[str, dict[str, dict[str, list[struct]]]]` the
            packages to their whl repositories to the {obj}`lock_dep` edges of
            the lock entry of the repository.
        extras: {type}`dict[str, list[str]]` the extras of each package that
            are selected by the config settings of the hub.

    Returns:
        A struct with:
        * `packages`: {type}`dict[str, dict]` the package to the JSON
          compatible value with its `extras` and `variants`, each variant has
          the `repos` that use it and the `deps` of each target, `""` for the
          package without extras, as the dependency (e.g. `bar` or `bar[x]`)
          to the marker of the edge.
        * `dropped`: {type}`list[str]` the edges to the packages that are not
          in the hub.
        * `conflicts`: {type}`list[str]` the edges with markers that use the
          `extra` variable.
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
        for repo, deps in repos.items():
            targets = {}
            for extra, edges in _package_edges(name, deps).items():
                if extra:
                    all_extras[name][extra] = None
                kept = {}
                for node, markers in edges.items():
                    dep, _, dep_extra = node.partition("[")
                    for m in markers:
                        if _has_extra_marker(m):
                            conflicts["{} -> {}; {}".format(name, node, m)] = None
                    if dep not in lock_deps:
                        dropped["{} -> {}".format(name, dep)] = None
                        continue
                    if dep_extra:
                        all_extras.setdefault(dep, {})[dep_extra[:-1]] = None
                    kept[node] = _or(markers)
                targets[extra] = kept

            # The targets of the extras depend on the package without extras,
            # so they do not need its unconditional dependencies.
            base = targets.get("", {})
            for extra, edges in targets.items():
                if not extra:
                    continue
                targets[extra] = {
                    node: marker
                    for node, marker in edges.items()
                    if base.get(node) != ""
                }

            sorted_targets = {}
            for extra, edges in sorted(targets.items()):
                sorted_targets[extra] = {n: edges[n] for n in sorted(edges)}
            key = json.encode(sorted_targets)
            variants.setdefault(key, struct(
                deps = sorted_targets,
                repos = [],
            )).repos.append(repo)
        variants_by_package[name] = variants

    packages = {}
    for name in sorted(variants_by_package):
        variants = [
            {"deps": v.deps, "repos": sorted(v.repos)}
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

_ALNUM = "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789"

# The length of the readable part of the names of the marker settings.
_SLUG_LENGTH = 40

def _slug(expression):
    chars = []
    for c in expression.elems():
        if c in _ALNUM:
            chars.append(c)
        elif chars and chars[-1] != "_":
            chars.append("_")
    return "".join(chars).strip("_")[:_SLUG_LENGTH].rstrip("_")

def marker_setting_names(markers, *, hash_fn = hash):
    """Name the shared marker settings of the hub.

    The names are `<slug>_<hash>`, where the slug is the start of the
    expression with the characters that are not letters or digits replaced,
    and the hash is the hash of the expression in hex, so that the names are
    readable and do not change when other markers are added. A name that is
    taken gets a numeric suffix.

    Args:
        markers: {type}`list[str]` the marker expressions.
        hash_fn: the function to hash the expressions, used in tests.

    Returns:
        {type}`dict[str, str]` the expressions to the names of the
        {obj}`env_marker_setting` targets.
    """
    names = {}
    taken = {}
    for marker in sorted({m: None for m in markers}):
        base = "{}_{}".format(_slug(marker), "%x" % (hash_fn(marker) & 0xffffffff))
        name = base
        for i in range(2, len(taken) + 3):
            if name not in taken:
                break
            name = "{}_{}".format(base, i)
        taken[name] = None
        names[marker] = name
    return names
