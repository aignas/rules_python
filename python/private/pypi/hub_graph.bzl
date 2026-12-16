"""Build the dependency graph of the packages of a hub from a lock file.

The graph is rendered in the hub repository, so that the whl repositories
only need to have the files of the packages, see {obj}`hub_graph`.
"""

load(":cycles.bzl", "strongly_connected_components")

def _node(name, extra = ""):
    """The target of a package or of its extra, e.g. `foo` or `foo[bar]`."""
    return "{}[{}]".format(name, extra) if extra else name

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

def _package_edges(name, deps):
    """Return the edges of the targets of a package.

    The dependencies of the tables on the extras of the package itself and
    the dependency of each extra on the package without extras are a graph
    of the targets of the package. The targets of each cycle of that graph,
    i.e. a strongly connected component, are merged, like `rules_pycross`
    does it: each of them has the dependencies of all of them, so that they
    do not depend on each other. The dependencies on the targets of the
    other components are kept, because they cannot be a cycle, except the
    ones on the component of the package without extras, which the targets
    of the extras depend on anyway.

    NOTE: the markers of the dependencies within a component are not used,
    so the targets of a component have its dependencies on more platforms
    than an installer installs them, e.g. `foo[x]; sys_platform == 'linux'`
    in the dependencies of `foo` makes the package without extras depend on
    the dependencies of `x` on all of the platforms. The tables of the
    extras have no markers for the platforms of the extra, so such a
    dependency without a wheel for the other platforms makes the package
    fail to build on them.

    Args:
        name: {type}`str` the name of the package.
        deps: {type}`dict[str, list[struct]]` the {obj}`lock_dep` edges.

    Returns:
        {type}`dict[str, dict[str, list[str]]]` the targets, `""` for the
        package without extras, to the nodes that they depend on and their
        markers.
    """
    graph = {"": []}
    for table, edges in deps.items():
        targets = [""] if table else []
        for dep in edges:
            if dep.name != name:
                continue
            for e in dep.extras:
                # An extra without a table adds no dependencies.
                if e in deps and e not in targets:
                    targets.append(e)
        graph[table] = targets

    # The sorted members of the component of each table.
    components = {table: [table] for table in graph}
    for component in strongly_connected_components(graph):
        for table in component:
            components[table] = component

    ret = {}
    for extra in deps:
        component = components[extra]
        edges = {}
        ret[extra] = edges
        if extra and "" in component:
            # The package without extras has the dependencies.
            continue
        for table in component:
            for dep in deps[table]:
                if dep.name != name:
                    for e in dep.extras or [""]:
                        node = _node(dep.name, e)
                        edges.setdefault(node, []).append(dep.marker)
                    continue
                for e in dep.extras:
                    target = components.get(e)

                    # The edges within the component and on the component of
                    # the package without extras, which is the first member
                    # of its sorted component, are dropped.
                    if not target or target[0] in (component[0], ""):
                        continue

                    # The targets of a component have the same dependencies,
                    # so the first one is used.
                    node = _node(name, target[0])
                    edges.setdefault(node, []).append(dep.marker)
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
