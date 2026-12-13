"""Group the packages that form dependency cycles in a `uv.lock` file.

The nodes of the graph are the packages, e.g. `foo`, and their extras, e.g.
`foo[bar]`, like the targets of the hub. The edges have the environment
markers of the platforms that they are on.

The groups are found by contracting each group into a single node and finding
the strongly connected components of the graph until there are no more
cycles, because all of the targets of a package of a group include the group
library. The members of a group are the nodes that the nodes of the packages
of the group depend on, with the markers of those dependencies, so that the
group library has the members only on the platforms where the packages of the
group need them.
"""

load("//python/private:normalize_name.bzl", "normalize_name")
load(":labels.bzl", "group_nodes")

def _node(name, extra = ""):
    """The node of a package or of its extra, e.g. `foo` or `foo[bar]`."""
    return "{}[{}]".format(name, extra) if extra else name

def _package(node):
    return node.partition("[")[0]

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

def _add_edge(graph, node, dep, marker):
    graph.setdefault(node, {})
    if "[" in dep:
        # An extra always depends on its package.
        graph.setdefault(dep, {}).setdefault(_package(dep), {})[""] = None
    graph.setdefault(dep, {})
    graph[node].setdefault(dep, {})[marker] = None

def _is_root(pkg):
    # The workspace members are not in the hub.
    source = pkg.get("source", {})
    return "virtual" in source or "editable" in source

def uv_lock_graph(uv_lock):
    """Get the dependency graph of a `uv.lock` file.

    The edges are the `dependencies` and the `optional-dependencies` of the
    packages and the development dependency groups of the workspace members.
    The workspace members are roots, they are not in the hub, so nothing
    depends on them. The edges of a package that is locked for some of the
    platforms, i.e. it has `resolution-markers`, only exist on those
    platforms.

    Args:
        uv_lock: {type}`dict` the decoded `uv.lock` contents.

    Returns:
        {type}`dict[str, dict[str, dict[str, None]]]` the nodes to their
        dependencies to the set of the markers of the dependency, where an
        empty marker is a dependency on all of the platforms.
    """
    packages = uv_lock.get("package", [])
    roots = {
        normalize_name(pkg["name"]): None
        for pkg in packages
        if _is_root(pkg)
    }
    graph = {}
    for pkg in packages:
        name = normalize_name(pkg["name"])
        graph.setdefault(name, {})
        locked_marker = _or(pkg.get("resolution-markers", []))
        tables = [("", pkg.get("dependencies", []))]
        for extra, deps in pkg.get("optional-dependencies", {}).items():
            tables.append((normalize_name(extra), deps))
        if name in roots:
            for deps in pkg.get("dev-dependencies", {}).values():
                tables.append(("", deps))

        for extra, deps in tables:
            node = _node(name, extra)
            if extra:
                _add_edge(graph, node, name, "")
            for dep in deps:
                dep_name = normalize_name(dep["name"])
                if dep_name in roots:
                    continue
                marker = _and(locked_marker, dep.get("marker", ""))
                targets = [
                    _node(dep_name, normalize_name(e))
                    for e in dep.get("extra", [])
                ] or [dep_name]
                for target in targets:
                    _add_edge(graph, node, target, marker)
    return graph

def add_graph(graph, other):
    """Add the nodes and the edges of the other graph to the graph.

    Args:
        graph: {type}`dict[str, dict[str, dict[str, None]]]` the graph to
            add to, see {obj}`uv_lock_graph`.
        other: {type}`dict[str, dict[str, dict[str, None]]]` the graph to
            add.
    """
    for node, deps in other.items():
        graph.setdefault(node, {})
        for dep, markers in deps.items():
            graph[node].setdefault(dep, {}).update(markers)

def strongly_connected_components(graph):
    """Find the strongly connected components with Tarjan's algorithm.

    The algorithm is iterative, because Starlark does not support recursion.

    Args:
        graph: {type}`dict[str, list[str]]` the edges of each node. The
            edges to the nodes that are not in the graph are ignored.

    Returns:
        {type}`list[list[str]]` the sorted components with more than one node,
        sorted by their first node.
    """
    index = {}
    low = {}
    on_stack = {}
    stack = []
    components = []

    # Each node is pushed and popped once and each edge is followed once.
    max_steps = 1
    for edges in graph.values():
        max_steps += 2 + len(edges)

    for root in sorted(graph):
        if root in index:
            continue

        # The work stack has the nodes and the index of their next edge.
        work = [[root, 0]]
        index[root] = len(index)
        low[root] = index[root]
        stack.append(root)
        on_stack[root] = None

        for _ in range(max_steps):
            if not work:
                break
            node, i = work[-1]
            edges = graph[node]
            if i < len(edges):
                work[-1][1] = i + 1
                dep = edges[i]
                if dep not in graph:
                    continue
                if dep not in index:
                    index[dep] = len(index)
                    low[dep] = index[dep]
                    stack.append(dep)
                    on_stack[dep] = None
                    work.append([dep, 0])
                elif dep in on_stack:
                    low[node] = min(low[node], index[dep])
                continue

            work.pop()
            if work:
                parent = work[-1][0]
                low[parent] = min(low[parent], low[node])

            if low[node] != index[node]:
                continue
            component = []
            for _ in range(len(stack)):
                member = stack.pop()
                on_stack.pop(member)
                component.append(member)
                if member == node:
                    break
            if len(component) > 1:
                components.append(sorted(component))

        if work:
            fail("BUG: the strongly connected components were not found in {} steps".format(max_steps))

    return sorted(components)

def _targets(extras, dep):
    """Return the nodes that a dependency on a node uses.

    Args:
        extras: {type}`dict[str, list[str]] | None` the nodes of the extras of
            each package if the dependencies without extras use the `pkg`
            targets, which have all of the extras of the package.
        dep: {type}`str` the node.

    Returns:
        {type}`list[str]` the nodes.
    """
    if extras == None or "[" in dep:
        return [dep]
    return [dep] + extras.get(dep, [])

def _extras(graph, deps_without_extras):
    """Return the nodes of the extras of each package, see `_targets`."""
    if deps_without_extras:
        return None
    ret = {}
    for node in sorted(graph):
        if "[" in node:
            ret.setdefault(_package(node), []).append(node)
    return ret

def _contracted_graph(graph, group_of_package, extras):
    """Return the graph where the packages of each group are a single node."""

    def _rep(node):
        group = group_of_package.get(_package(node))
        return node if group == None else "<group {}>".format(group)

    ret = {}
    for node, deps in graph.items():
        src = _rep(node)
        edges = ret.setdefault(src, {})
        for dep in deps:
            for target in _targets(extras, dep):
                dst = _rep(target)
                if dst != src:
                    edges[dst] = None
    return {node: edges.keys() for node, edges in ret.items()}

def _parse_component(component):
    """Return the indexes of the groups and the packages of the component."""
    groups = []
    packages = {}
    for node in component:
        if node.startswith("<group "):
            groups.append(int(node[len("<group "):-1]))
        else:
            packages[_package(node)] = None
    return groups, packages

def _find_groups(graph, user_groups, extras):
    """Merge the cycles and the user groups until there are no more cycles.

    Args:
        graph: the graph, see {obj}`uv_lock_graph`.
        user_groups: {type}`list[struct]` the groups of the user.
        extras: the nodes of the extras, see `_targets`.

    Returns:
        {type}`list[struct]` the groups with the `names` of the user groups
        that they have, their `packages` and whether they were `changed`, the
        merged groups are `None`.
    """
    groups = [
        struct(names = [g.name], packages = dict(g.packages), changed = False)
        for g in user_groups
    ]
    group_of_package = {}
    for i, group in enumerate(groups):
        for package in group.packages:
            group_of_package[package] = i

    # Every round merges at least two nodes of the contracted graph.
    for _ in range(len(graph) + 1):
        components = strongly_connected_components(
            _contracted_graph(graph, group_of_package, extras),
        )
        merged = False
        for component in components:
            indexes, packages = _parse_component(component)
            if len(indexes) + len(packages) < 2:
                # A package that depends on its own extras.
                continue

            merged = True
            if not indexes:
                indexes = [len(groups)]
                groups.append(struct(names = [], packages = {}, changed = True))
            target = min(indexes)
            names = list(groups[target].names)
            for i in indexes:
                if i != target:
                    names.extend(groups[i].names)
                    packages.update(groups[i].packages)
                    groups[i] = None
            packages.update(groups[target].packages)
            groups[target] = struct(names = names, packages = packages, changed = True)
            for package in packages:
                group_of_package[package] = target

        if not merged:
            return groups

    fail("BUG: the dependency cycles were not merged in {} rounds".format(len(graph) + 1))

def _members(graph, packages, extras):
    """Return the members of a group with the markers.

    The targets of the packages of a group do not depend on the packages of
    the group, so the nodes that they depend on are the members, with the
    markers of the platforms that they are needed on.

    Args:
        graph: the graph, see {obj}`uv_lock_graph`.
        packages: {type}`dict[str, None]` the packages of the group.
        extras: the nodes of the extras, see `_targets`.

    Returns:
        {type}`list[str]` the sorted members, e.g. `foo[bar]; marker`.
    """
    markers = {}
    for node, deps in graph.items():
        package = _package(node)
        if package not in packages:
            continue
        for dep, dep_markers in deps.items():
            for target in _targets(extras, dep):
                if _package(target) == package or _package(target) not in packages:
                    continue
                markers.setdefault(target, []).extend(dep_markers)

    ret = []
    for node, node_markers in sorted(markers.items()):
        marker = _or(node_markers)
        ret.append("{}; {}".format(node, marker) if marker else node)
    return ret

def _add_term(terms, key, term):
    """Add a conjunction of markers to the disjunction of the key.

    The conjunctions that have all of the markers of another one are dropped,
    because they match on a subset of its platforms.

    Returns:
        {type}`bool` whether the disjunction changed.
    """
    existing = terms.setdefault(key, [])
    for other in existing:
        if _has_all(term, other):
            return False
    kept = [other for other in existing if not _has_all(other, term)]
    terms[key] = kept + [term]
    return True

def _has_all(term, other):
    """Tell if the conjunction has all of the markers of the other one."""
    for m in other:
        if m not in term:
            return False
    return True

def _with(term, marker):
    """Return the conjunction of markers with one more marker."""
    if not marker or marker in term:
        return term
    return tuple(sorted(term + (marker,)))

def _render_terms(terms):
    """Return the marker of a disjunction of conjunctions of markers."""
    rendered = []
    for term in terms:
        marker = ""
        for m in term:
            marker = _and(marker, m)
        rendered.append(marker)
    return _or(rendered)

def _closure(node, nodes, edges, max_terms):
    """Return the members that a node of a group reaches, see `member_closures`."""

    # The conjunctions of the markers of the paths from the node, a node is
    # reached on the platforms where any of them matches.
    reach = {node: [()]}

    # A walk with a loop has all of the markers of the path without it, so
    # the paths with at most one edge per node are enough and every round
    # adds the paths that are one edge longer.
    converged = False
    overflow = False
    for _ in range(len(nodes) + 1):
        changed = False
        for src, dst, marker in edges:
            for term in reach.get(src, []):
                if _add_term(reach, dst, _with(term, marker)):
                    changed = True
            if len(reach.get(dst, [])) > max_terms:
                overflow = True
                break
        if overflow:
            break
        if not changed:
            converged = True
            break

    if not converged:
        # Too many paths with different markers: reach the nodes on all of
        # the platforms, so that the members only have the markers of the
        # last edges, which match on all of the platforms where the member is
        # reached and maybe more.
        reach = {node: [()]}
        for _ in range(len(nodes) + 1):
            changed = False
            for src, dst, _marker in edges:
                if src in reach and _add_term(reach, dst, ()):
                    changed = True
            if not changed:
                break

    members = {}
    for src, dst, marker in edges:
        if dst == node or _package(src) == _package(dst):
            # The targets of the package in the whl repositories have the
            # dependencies between its own nodes.
            continue
        for term in reach.get(src, []):
            _add_term(members, dst, _with(term, marker))

    ret = []
    for member, terms in sorted(members.items()):
        marker = _render_terms(terms)
        ret.append("{}; {}".format(member, marker) if marker else member)
    return ret

def member_closures(graph, packages, *, deps_without_extras, max_terms = 16):
    """Return the members of a group that each of its nodes needs.

    A node needs the members that it reaches through the nodes of the
    packages of the group on the platforms where all of the markers of a path
    match. The members are the nodes that a node of another package of the
    group depends on, like in {obj}`requirement_cycles`. The targets of the
    group packages in the whl repositories do not depend on the group
    packages, so the targets of a node that depend on its members bring what
    an installer installs and they do not form a cycle with any branch of the
    `select` expressions.

    Args:
        graph: the graph, see {obj}`uv_lock_graph`.
        packages: {type}`dict[str, None]` the packages of the group.
        deps_without_extras: {type}`bool` see {obj}`requirement_cycles`.
        max_terms: {type}`int` the maximum number of the conjunctions of the
            markers of the paths to a node. If there are more, the members
            have the markers of the edges to them, which can match on more
            platforms than needed.

    Returns:
        {type}`dict[str, list[str]]` the nodes of the group packages, e.g.
        `foo` or `foo[bar]`, to their sorted members with the markers, e.g.
        `baz; sys_platform == 'linux'`.
    """
    extras = _extras(graph, deps_without_extras)
    nodes = sorted([n for n in graph if _package(n) in packages])
    edges = []
    for src in nodes:
        for dep, markers in sorted(graph[src].items()):
            for dst in _targets(extras, dep):
                if dst == src or _package(dst) not in packages:
                    continue
                for marker in sorted(markers):
                    edges.append((src, dst, marker))

    return {
        node: _closure(node, nodes, edges, max_terms)
        for node in nodes
    }

def requirement_cycles(graph, groups, *, deps_without_extras):
    """Add the groups of the dependency cycles of the graph to the groups.

    A cycle that shares a package with a group of the user is merged into that
    group, and the groups of the user that a cycle spans are merged into the
    one with the alphabetically first name. The other cycles are new groups
    named after their alphabetically first package, with a numeric suffix if
    that name is taken, e.g. `sphinx_2`. The groups of the user without
    cycles are not changed.

    Args:
        graph: the graph, see {obj}`uv_lock_graph`.
        groups: {type}`dict[str, list[str]]` the groups of the user, see
            {obj}`group_members`. A package can only be in one of them.
        deps_without_extras: {type}`bool` whether the dependencies without
            extras use the packages without extras, otherwise they use the
            packages with all of their extras.

    Returns:
        A struct with:
        * `groups`: {type}`dict[str, list[str]]` the groups.
        * `warnings`: {type}`list[str]` the messages about the merged groups
          of the user.
    """
    user_groups = [
        struct(name = name, packages = group_nodes(members))
        for name, members in sorted(groups.items())
    ]
    extras = _extras(graph, deps_without_extras)
    found = _find_groups(graph, user_groups, extras)

    ret = {}
    warnings = []
    for group in found:
        if not group or not group.names:
            continue
        name = sorted(group.names)[0]
        if not group.changed:
            ret[name] = groups[name]
            continue
        if len(group.names) > 1:
            warnings.append((
                "The groups {} of 'circular_dependencies' are merged " +
                "into '{}', because the uv.lock file has a dependency cycle " +
                "between their packages: {}"
            ).format(
                ", ".join(["'{}'".format(n) for n in sorted(group.names)]),
                name,
                ", ".join(sorted(group.packages)),
            ))
        members = {}
        for user_name in sorted(group.names):
            members.update({m: None for m in groups[user_name]})
        for member in _members(graph, group.packages, extras):
            members[member] = None
        ret[name] = members.keys()

    taken = {normalize_name(name): None for name in ret}
    detected = sorted([
        sorted(group.packages)
        for group in found
        if group and not group.names
    ])
    for packages in detected:
        name = packages[0]
        for i in range(2, len(taken) + 3):
            if name not in taken:
                break
            name = "{}_{}".format(packages[0], i)
        taken[name] = None
        ret[name] = _members(graph, {p: None for p in packages}, extras)

    return struct(
        # dict[str, list[str]]: the group names to their members.
        groups = ret,
        # list[str]: the messages about the merged groups of the user.
        warnings = warnings,
    )
