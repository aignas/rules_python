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

# The number of the visits of each table of a package, see `_table_edges`.
_MAX_VISITS = 4

def _self_reach(name, deps):
    """Return the extras of the package that each of its tables reaches.

    Args:
        name: {type}`str` the name of the package.
        deps: {type}`dict[str, list[struct]]` the {obj}`lock_dep` edges.

    Returns:
        {type}`dict[str, dict[str, None]]` the tables to the extras that
        their edges on the package itself reach, directly or not.
    """
    direct = {}
    for table, edges in deps.items():
        targets = {}
        for dep in edges:
            if dep.name != name:
                continue
            for e in dep.extras:
                if e in deps:
                    targets[e] = None
        direct[table] = targets

    reach = {}
    for table in deps:
        # The extras are marked when they are queued, so that each is queued
        # once and the loop visits each of them once.
        seen = {e: None for e in direct[table]}
        queue = list(seen)
        for _ in range(len(deps) + 1):
            if not queue:
                break
            e = queue.pop()
            for other in direct[e]:
                if other not in seen:
                    seen[other] = None
                    queue.append(other)
        reach[table] = seen
    return reach

def _table_edges(name, deps, extra, edges, reach):
    """Collect the edges of a table of the package.

    The target of an extra depends on the targets of the other extras of the
    package that it needs, unless they reach it back, which would be a cycle.
    Those and the extras that the package without extras needs are replaced
    with their edges, because the targets of the extras depend on it.

    Args:
        name: {type}`str` the name of the package.
        deps: {type}`dict[str, list[struct]]` the {obj}`lock_dep` edges.
        extra: {type}`str` the table, `""` for the package without extras.
        edges: {type}`dict[str, list[str]]` the nodes to their markers, it is
            modified.
        reach: {type}`dict[str, dict[str, None]]` see `_self_reach`.
    """

    # The markers of the paths that reach each table. A table is visited
    # again when another path widens its marker.
    contexts = {extra: ""}
    queue = [extra]

    # NOTE: the markers of the cycles between the extras of the package that
    # do not go through `extra` can widen many times, so the number of the
    # visits is bounded and the deeper paths of such cycles are not followed.
    for _ in range(_MAX_VISITS * (len(deps) + 1)):
        if not queue:
            break
        table = queue.pop()
        context = contexts[table]
        for dep in deps.get(table, []):
            marker = _and(context, dep.marker)
            if dep.name != name:
                for e in dep.extras or [""]:
                    edges.setdefault(_node(dep.name, e), []).append(marker)
                continue

            for e in dep.extras:
                if e not in deps:
                    # An extra without a table adds no dependencies.
                    continue
                if table == extra and extra and extra not in reach[e]:
                    # The target of the extra depends on the target of the
                    # other extra, unless that would be a cycle; the target
                    # without extras is always expanded, because the targets
                    # of the extras depend on it.
                    edges.setdefault(_node(name, e), []).append(marker)
                    continue
                widened = marker
                if e in contexts:
                    widened = _or([contexts[e], marker])
                    if widened == contexts[e]:
                        continue
                contexts[e] = widened
                queue.append(e)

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
    reach = _self_reach(name, deps)
    ret = {}
    for extra in deps:
        edges = {}
        _table_edges(name, deps, extra, edges, reach)
        ret[extra] = edges
    return ret

def hub_graph(*, lock_deps, extras):
    """Build the graph of the hub.

    Args:
        lock_deps: {type}`dict[str, dict[str, struct]]` the packages to their
            whl repositories to the lock entry of the repository, with its
            `version` and its {obj}`lock_dep` edges in `deps`.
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
        for repo, entry in repos.items():
            targets = {}
            for extra, edges in _package_edges(name, entry.deps).items():
                if extra:
                    all_extras[name][extra] = None
                kept = {}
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
                    kept[node] = _or(markers)
                if kept or extra:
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

_ALNUM = "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789"

# The length of the readable part of the names of the marker settings.
_SLUG_LENGTH = 40

def _slug(expression):
    """Return the start of the expression that can be in a target name."""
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
        digest = "%x" % (hash_fn(marker) & 0xffffffff)
        base = "{}_{}".format(_slug(marker), digest)
        name = base
        for i in range(2, len(taken) + 3):
            if name not in taken:
                break
            name = "{}_{}".format(base, i)
        taken[name] = None
        names[marker] = name
    return names
