"""The dependency graph of a hub from the wheel METADATA files.

The wheel METADATA files are downloaded from the index (PEP 658) and parsed
into a compact value with {obj}`metadata_fact`, which is stored in the facts
of the `MODULE.bazel.lock` file. {obj}`metadata_graph` turns these values into
the dependency graph of a hub.
"""

load("@bazel_skylib//lib:types.bzl", "types")
load("@pypackaging.bzl", "pypackaging")
load("//python/private:normalize_name.bzl", "normalize_name")
load(":pep508_evaluate.bzl", "evaluate")
load(":pep508_requirement.bzl", "requirement")
load(":whl_metadata.bzl", "parse_whl_metadata")

def metadata_fact(contents):
    """Parse a wheel METADATA file into the value that is stored in the facts.

    The `Requires-Dist` values are kept without their version specifiers,
    because only the edges of the graph are needed, and without filtering, so
    that the same value is right for all of the hubs that use the wheel.

    Args:
        contents: {type}`str` the contents of the METADATA file.

    Returns:
        {type}`dict[str, str | list[str]] | None` the value with the `name`
        and the `version` and, if they are not empty, the `requires_dist`
        (`<name>[<extras>]; <marker>` strings) and the `provides_extra`
        (normalized extra names). `None` if the METADATA does not have a name
        or a version.
    """
    parsed = parse_whl_metadata(contents)
    if not (parsed.name and parsed.version):
        return None

    requires_dist = {}
    for line in parsed.requires_dist:
        req = requirement(line)
        value = req.name
        if req.extras:
            value += "[{}]".format(",".join(sorted(req.extras)))
        if req.marker:
            value += "; " + req.marker
        requires_dist[value] = None

    provides_extra = {normalize_name(e): None for e in parsed.provides_extra}

    fact = {
        "name": parsed.name,
        "version": parsed.version,
    }
    if requires_dist:
        fact["requires_dist"] = list(requires_dist)
    if provides_extra:
        fact["provides_extra"] = list(provides_extra)
    return fact

def metadata_graph(facts, *, packages):
    """Get the dependency graph of a hub from the parsed METADATA files.

    The nodes are the packages, e.g. `foo`, and their extras, e.g. `foo[bar]`,
    like the graph of the `uv.lock` files. An extra depends on its package and
    on the dependencies that its marker enables. The edges to the packages
    that are not in the hub are dropped.

    Args:
        facts: {type}`list[dict]` the values from {obj}`metadata_fact` of the
            wheels of the hub. The values of the wheels of a package for
            different platforms or Python versions are merged.
        packages: {type}`collection[str]` the normalized names of the packages
            of the hub.

    Returns:
        {type}`dict[str, dict[str, str]]` the dependencies of each node with
        the marker of the edge, an empty string if the edge is unconditional.
        The `extra` is evaluated, so the markers have only the other marker
        variables, e.g. `sys_platform == "win32"`.
    """
    markers = {}
    for fact in facts:
        for node, dep, marker in _fact_edges(fact):
            if dep == node or dep.partition("[")[0] not in packages:
                continue
            markers.setdefault(node, {}).setdefault(dep, {})[marker] = None
        markers.setdefault(normalize_name(fact["name"]), {})

    graph = {}
    for node, deps in sorted(markers.items()):
        graph[node] = {
            dep: _merge_markers(dep_markers)
            for dep, dep_markers in sorted(deps.items())
        }
    return graph

def _merge_markers(markers):
    if "" in markers:
        return ""
    if len(markers) == 1:
        return list(markers)[0]
    return " or ".join(["({})".format(m) for m in sorted(markers)])

def _node(name, extra = ""):
    if not extra:
        return name
    return "{}[{}]".format(name, normalize_name(extra))

def _fact_edges(fact):
    """Get the edges of a single METADATA file.

    Args:
        fact: {type}`dict` the value from {obj}`metadata_fact`.

    Returns:
        {type}`list[tuple[str, str, str]]` the `(node, dependency, marker)`
        edges, the marker is empty for the unconditional edges.
    """
    name = normalize_name(fact["name"])
    reqs = []
    extras = {normalize_name(e): None for e in fact.get("provides_extra", [])}
    for line in fact.get("requires_dist", []):
        req = requirement(line)
        req_extras = _marker_extras(req.marker)
        reqs.append((req, req_extras))

        # NOTE: some packages do not list all of their extras in
        # `Provides-Extra`, only in the markers.
        extras.update({e: None for e in req_extras})

    edges = [(_node(name, e), name, "") for e in sorted(extras)]
    for req, req_extras in reqs:
        dep = normalize_name(req.name)
        targets = [dep] + [_node(dep, e) for e in req.extras]

        sources = []
        if not req.marker:
            sources.append((name, ""))
        else:
            base = evaluate(req.marker, env = {"extra": ""}, strict = False)
            if base != False:
                sources.append((name, "" if base == True else base))

            # Only the extras in the marker may give a different result than
            # the package itself.
            for extra in req_extras:
                got = evaluate(req.marker, env = {"extra": extra}, strict = False)
                if got == False or got == base:
                    continue
                sources.append((_node(name, extra), "" if got == True else got))

        for node, marker in sources:
            for target in targets:
                edges.append((node, target, marker))

    return edges

def _marker_extras(marker):
    """Get the extras that a marker compares the `extra` variable with.

    Args:
        marker: {type}`str` the marker, it may be empty.

    Returns:
        {type}`list[str]` the normalized extra names.
    """
    if not marker or "extra" not in marker:
        return []

    extras = {}
    todo = [pypackaging.markers.parse(marker)]

    # Each nested list is visited once and there are fewer of them than
    # characters in the marker.
    for _ in range(len(marker) + 1):
        if not todo:
            break
        for item in todo.pop():
            if types.is_list(item):
                todo.append(item)
            elif types.is_tuple(item):
                lhs, _, rhs = item
                if lhs.type == "variable" and lhs.value == "extra":
                    extras[normalize_name(rhs.value)] = None
                elif rhs.type == "variable" and rhs.value == "extra":
                    extras[normalize_name(lhs.value)] = None

    return sorted(extras)
