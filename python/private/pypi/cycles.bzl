"""Find the dependency cycles in the lock files to group the packages automatically."""

load("//python/private:normalize_name.bzl", "normalize_name")

def _member(name, extra = ""):
    """The group member of a package or of its extra, e.g. `foo` or `foo[bar]`."""
    name = normalize_name(name)
    if not extra:
        return name
    return "{}[{}]".format(name, normalize_name(extra))

def _parse_member(spec):
    """Normalize a member as written by the user, e.g. `Foo[Bar]`."""
    name, _, extra = spec.partition("[")
    return _member(name.strip(), extra.partition("]")[0].strip())

def _package(member):
    return member.partition("[")[0]

def _add_edge(graph, node, dep):
    edges = graph.setdefault(node, [])
    if dep not in edges:
        edges.append(dep)

def _dep_nodes(dep):
    """The nodes of a dependency entry, e.g. `foo` and `foo[bar]`."""
    name = normalize_name(dep["name"])
    return [name] + [_member(name, e) for e in dep.get("extra", [])]

def uv_lock_graph(uv_lock):
    """Get the dependency graph of a uv.lock file.

    The nodes are the packages, e.g. `foo`, and their extras, e.g. `foo[bar]`,
    like the targets of the hub. An extra depends on its package and on its
    optional dependencies. The development dependencies and the workspace
    members (the `virtual` and `editable` sources), which are not in the hub,
    are not used.

    Args:
        uv_lock: {type}`dict` the decoded uv.lock contents.

    Returns:
        {type}`dict[str, list[str]]` the dependencies of each node.
    """
    roots = {
        normalize_name(pkg["name"]): None
        for pkg in uv_lock.get("package", [])
        if "virtual" in pkg.get("source", {}) or "editable" in pkg.get("source", {})
    }
    graph = {}
    for pkg in uv_lock.get("package", []):
        name = normalize_name(pkg["name"])
        if name in roots:
            continue
        graph.setdefault(name, [])
        for dep in pkg.get("dependencies", []):
            if normalize_name(dep["name"]) in roots:
                continue
            for node in _dep_nodes(dep):
                _add_edge(graph, name, node)
        for extra, deps in pkg.get("optional-dependencies", {}).items():
            node = _member(name, extra)
            _add_edge(graph, node, name)
            for dep in deps:
                if normalize_name(dep["name"]) in roots:
                    continue
                for dep_node in _dep_nodes(dep):
                    _add_edge(graph, node, dep_node)
    return graph

def pylock_graph(pylock):
    """Get the dependency graph of a pylock.toml file, if it records one.

    Args:
        pylock: {type}`dict` the decoded pylock.toml contents.

    Returns:
        {type}`dict[str, list[str]]` the normalized dependency names of each
        normalized package name.
    """
    graph = {}
    for pkg in pylock.get("packages", []):
        if "directory" in pkg:
            continue
        name = normalize_name(pkg["name"])
        graph.setdefault(name, [])
        for dep in pkg.get("dependencies", []):
            if "name" not in dep:
                continue
            _add_edge(graph, name, normalize_name(dep["name"]))
    return graph

def strongly_connected_components(graph):
    """Find the strongly connected components with Tarjan's algorithm.

    The algorithm is iterative, because Starlark does not support recursion.

    Args:
        graph: {type}`dict[str, list[str]]` the edges of each node.

    Returns:
        {type}`list[list[str]]` the sorted components with more than one node,
        sorted by their first node.
    """
    index = {}
    low = {}
    on_stack = {}
    stack = []
    components = []
    counter = 0

    # Each node is visited at most once and each edge is followed at most
    # once, so this is enough iterations.
    max_steps = 1
    for edges in graph.values():
        max_steps += 2 * (1 + len(edges))

    for root in sorted(graph):
        if root in index:
            continue

        # The work stack has (node, next edge index) items.
        work = [(root, 0)]
        index[root] = counter
        low[root] = counter
        counter += 1
        stack.append(root)
        on_stack[root] = True

        for _ in range(max_steps):
            if not work:
                break
            node, i = work[-1]
            edges = graph.get(node, [])
            if i < len(edges):
                work[-1] = (node, i + 1)
                dep = edges[i]
                if dep not in graph:
                    continue
                if dep not in index:
                    index[dep] = counter
                    low[dep] = counter
                    counter += 1
                    stack.append(dep)
                    on_stack[dep] = True
                    work.append((dep, 0))
                elif on_stack.get(dep):
                    low[node] = min(low[node], index[dep])
                continue

            work.pop()
            if work:
                parent = work[-1][0]
                low[parent] = min(low[parent], low[node])

            if low[node] == index[node]:
                component = []
                for _ in range(len(stack)):
                    member = stack.pop()
                    on_stack[member] = False
                    component.append(member)
                    if member == node:
                        break
                if len(component) > 1:
                    components.append(sorted(component))

        if work:
            fail("BUG: the strongly connected components were not found in {} steps".format(max_steps))

    return sorted(components)

def automatic_requirement_cycles(graphs, requirement_cycles = {}, requested_extras = {}):
    """Group the packages that form dependency cycles.

    A package and its extras are always in one group, so the cycles that
    share a package are put into one group and a group of the user takes in
    the cycles that have its packages.

    Args:
        graphs: {type}`list[dict[str, list[str]]]` the dependency graphs, e.g.
            one for each lock file of a hub, which are merged.
        requirement_cycles: {type}`dict[str, list[str]]` the groups that the
            user defined.
        requested_extras: {type}`dict[str, list[str]]` the extras that are
            requested for the packages. They are added to the groups of the
            packages whose extras are not in the graphs, e.g. because the
            lock file does not record the extras of the dependencies.

    Returns:
        {type}`dict[str, list[str]]` the groups, the user groups and the
        `auto_<first member>` groups, with the extras as explicit members,
        e.g. `foo[bar]`.
    """
    graph = {}
    for g in graphs:
        for name, edges in g.items():
            graph.setdefault(name, [])
            for dep in edges:
                _add_edge(graph, name, dep)

    packages_with_extras = {_package(node): None for node in graph if "[" in node}

    # The user groups come first, so that they take in the cycles.
    groups = [
        struct(name = name, members = [_parse_member(m) for m in members])
        for name, members in requirement_cycles.items()
    ]
    for component in strongly_connected_components(graph):
        members = list(component)
        for member in component:
            package = _package(member)
            if "[" in member or package in packages_with_extras:
                continue
            for extra in requested_extras.get(package, []):
                members.append(_member(package, extra))
        groups.append(struct(name = "", members = members))

    # Merge the groups that share a package, the index of the first group
    # that has a package is the group of the package.
    group_of_package = {}
    merged_into = {}
    for i, group in enumerate(groups):
        if group.name:
            # The groups of the user are only merged by a cycle that spans
            # them; a package in two of them is reported by the hub.
            for m in group.members:
                group_of_package.setdefault(_package(m), i)
            continue

        targets = sorted({
            _root(merged_into, group_of_package[_package(m)]): None
            for m in group.members
            if _package(m) in group_of_package
        })
        target = targets[0] if targets else i
        for other in targets[1:] + ([i] if targets else []):
            merged_into[other] = target
            for m in groups[other].members:
                if m not in groups[target].members:
                    groups[target].members.append(m)
        for m in groups[target].members:
            group_of_package[_package(m)] = target

    ret = {}
    for i, group in enumerate(groups):
        if i in merged_into:
            continue
        name = group.name or "auto_" + group.members[0].replace("[", "_").replace("]", "")
        if name in ret:
            fail("The automatic group '{}' clashes with a group in 'experimental_requirement_cycles'".format(name))
        ret[name] = group.members
    return ret

def _root(merged_into, index):
    """Follow the merges to the group that has the members."""
    for _ in range(len(merged_into) + 1):
        if index not in merged_into:
            return index
        index = merged_into[index]
    return index

def lock_file_graphs(pip_attrs, *, read, toml_decode, warn):
    """Get the dependency graphs of the lock files of a hub.

    Args:
        pip_attrs: {type}`list[struct]` the `pip.parse` tags of the hub.
        read: {type}`callable` reads a file, e.g. `module_ctx.read`.
        toml_decode: {type}`callable` decodes the TOML contents.
        warn: {type}`callable` it is called with a message if a `pip.parse`
            tag wants the automatic groups without a dependency graph.

    Returns:
        {type}`list[dict[str, list[str]]]` the dependency graphs of the lock
        files of the tags that set
        {attr}`pip.parse.experimental_automatic_requirement_cycles`.
    """
    graphs = {}
    for pip_attr in pip_attrs:
        if not pip_attr.experimental_automatic_requirement_cycles:
            continue

        lock = pip_attr.uv_lock or pip_attr.pylock
        if lock in graphs:
            continue

        graph = {}
        if pip_attr.uv_lock:
            graph = uv_lock_graph(toml_decode(read(pip_attr.uv_lock)))
        elif pip_attr.pylock:
            graph = pylock_graph(toml_decode(read(pip_attr.pylock)))
        if not [edges for edges in graph.values() if edges]:
            warn((
                "pip.parse(hub_name = '{}', experimental_automatic_requirement_cycles = True) " +
                "has no dependency graph, it needs a 'uv_lock' or a 'pylock' with the dependencies"
            ).format(pip_attr.hub_name))
            continue
        graphs[lock] = graph
    return graphs.values()
