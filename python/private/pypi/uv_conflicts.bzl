"""The `[tool.uv] conflicts` of a `uv.lock` file.

uv records the conflicting extras, dependency groups and workspace members in
the `conflicts` table of the lock file and encodes each of them as a value of
the `extra` marker variable, e.g. `extra == 'extra-7-project-cu124'`, in the
`resolution-markers` and the dependency markers. See
https://docs.astral.sh/uv/concepts/projects/config/#conflicting-dependencies.

The lock file is walked with an explicit set of the active conflict items, so
that the tokens evaluate like in `uv sync`.
"""

load("//python/private:normalize_name.bzl", "normalize_name")

def _canonical(name):
    """Normalize a name like uv does in its conflict tokens (PEP 503, `-`)."""
    return normalize_name(name).replace("_", "-")

def _token(*, kind, package, name):
    """Return the uv encoding of a conflict item.

    Args:
        kind: {type}`str` `extra`, `group` or `project`.
        package: {type}`str` the canonical name of the workspace member.
        name: {type}`str` the canonical name of the extra or the group, empty
            for a `project` item.

    Returns:
        {type}`str` the value of the `extra` marker variable, e.g.
        `extra-7-project-cu124`.
    """
    if kind == "project":
        return "project-{}-{}".format(len(package), package)
    return "{}-{}-{}-{}".format(kind, len(package), package, name)

def _qname(*, kind, package, name):
    """Return the name of a conflict item that is unique in a lock file.

    These are the names of `rules_pycross`, e.g. `extra_project_cu124` or
    `package_project`.
    """
    if kind == "project":
        return "package_{}".format(package)
    return "{}_{}_{}".format(kind, package, name)

def _parse(conflicts):
    """Parse the `conflicts` table of a `uv.lock` file.

    Args:
        conflicts: {type}`list[list[dict[str, str]]]` the decoded `conflicts`
            value, e.g. `[[{"package": "foo", "extra": "cpu"}, ...], ...]`.

    Returns:
        {type}`struct | None` `None` if there are no conflicts, otherwise a
        struct with:
        * `items`: {type}`dict[str, struct]` the items by their name, each
          has `kind`, `package`, `name`, `qname` and `token`.
        * `sets`: {type}`list[list[str]]` the names of the items of each
          conflict set, in the order of the lock file.
        * `rivals`: {type}`dict[str, list[str]]` the items that are in a set
          with the item, sorted.
    """
    if not conflicts:
        return None

    items = {}
    sets = []
    rivals = {}
    for conflict_set in conflicts:
        names = []
        for entry in conflict_set:
            package = _canonical(entry["package"])
            if "extra" in entry:
                kind, name = "extra", _canonical(entry["extra"])
            elif "group" in entry:
                kind, name = "group", _canonical(entry["group"])
            else:
                kind, name = "project", ""
            qname = _qname(kind = kind, package = package, name = name)
            if qname not in items:
                items[qname] = struct(
                    # str: `extra`, `group` or `project`.
                    kind = kind,
                    # str: the canonical name of the workspace member.
                    package = package,
                    # str: the canonical name of the extra or the group, empty
                    # for a `project` item.
                    name = name,
                    # str: the name of the item, e.g. `extra_project_cu124`.
                    qname = qname,
                    # str: the uv encoding, e.g. `extra-7-project-cu124`.
                    token = _token(kind = kind, package = package, name = name),
                )
            if qname not in names:
                names.append(qname)
        sets.append(names)
        for qname in names:
            item_rivals = rivals.setdefault(qname, {})
            for other in names:
                if other != qname:
                    item_rivals[other] = None

    return struct(
        items = items,
        sets = sets,
        rivals = {qname: sorted(other) for qname, other in rivals.items()},
    )

def _default_selection(conflicts, *, owner, default_groups):
    """Select the conflict items that `uv sync` enables by default.

    Extras and workspace members are never enabled by default. A set
    defaults to its only group that is in the default groups of the owner,
    like in `rules_pycross`. A default that conflicts with another default
    is dropped, so that the selection is always valid.

    Args:
        conflicts: {type}`struct` from {obj}`uv_conflicts.parse`.
        owner: {type}`str | None` the name of the project whose
            `[tool.uv] default-groups` apply.
        default_groups: {type}`list[str] | str` the `[tool.uv] default-groups`
            of the owner, or `"all"`.

    Returns:
        {type}`list[str]` the names of the enabled items, sorted.
    """
    if not owner:
        return []
    owner = _canonical(owner)
    if default_groups != "all":
        default_groups = {_canonical(g): None for g in default_groups}

    selected = {}
    for names in conflicts.sets:
        candidates = []
        for qname in names:
            item = conflicts.items[qname]
            if item.kind != "group" or item.package != owner:
                continue
            if default_groups != "all" and item.name not in default_groups:
                continue
            candidates.append(qname)
        if len(candidates) == 1:
            selected[candidates[0]] = None

    # E.g. the sets `[a, x]`, `[b, y]` and `[a, b]` default to both `a` and
    # `b`, which cannot be enabled together.
    ret = []
    for qname in selected:
        conflicting = False
        for rival in conflicts.rivals.get(qname, []):
            if rival in selected:
                conflicting = True
                break
        if not conflicting:
            ret.append(qname)
    return sorted(ret)

def _check_selection(conflicts, selection):
    """Return an error if the selection is not valid, otherwise `None`.

    Args:
        conflicts: {type}`struct` from {obj}`uv_conflicts.parse`.
        selection: {type}`list[str]` the names of the enabled items.

    Returns:
        {type}`str | None` the error message.
    """
    unknown = [qname for qname in selection if qname not in conflicts.items]
    if unknown:
        return "Unknown conflict items {}, the valid ones are: {}".format(
            ", ".join(sorted(unknown)),
            ", ".join(sorted(conflicts.items)),
        )

    for names in conflicts.sets:
        active = [qname for qname in names if qname in selection]
        if len(active) > 1:
            return (
                "Only one item of a conflict set can be enabled at a time, " +
                "got {} of the set {}"
            ).format(", ".join(active), ", ".join(names))
    return None

def _active_tokens(conflicts, selection):
    """Return the value of the `extra` marker variable for a selection.

    Args:
        conflicts: {type}`struct` from {obj}`uv_conflicts.parse`.
        selection: {type}`list[str]` the names of the enabled items.

    Returns:
        {type}`list[str]` the uv encoding of the enabled items, sorted.
    """
    return sorted([conflicts.items[qname].token for qname in selection])

def _inactive_tables(conflicts, selection):
    """Return the tables of the workspace members that are not walked.

    Args:
        conflicts: {type}`struct` from {obj}`uv_conflicts.parse`.
        selection: {type}`list[str]` the names of the enabled items.

    Returns:
        {type}`dict[tuple[str, str, str], None]` the `(package, kind, name)`
        of the extras and the groups that are not enabled. The `kind` is
        `extra` or `group` and the names are canonical.
    """
    return {
        (item.package, item.kind, item.name): None
        for qname, item in conflicts.items.items()
        if item.kind != "project" and qname not in selection
    }

def _resolve(conflicts, *, explicit, defaults):
    """Return the selection for the explicitly enabled items.

    The defaults of the sets that have no enabled item apply, unless they
    conflict with an enabled item, like in `rules_pycross`.

    Args:
        conflicts: {type}`struct` from {obj}`uv_conflicts.parse`.
        explicit: {type}`list[str]` the enabled items.
        defaults: {type}`list[str]` from {obj}`uv_conflicts.default_selection`.

    Returns:
        {type}`list[str]` the sorted selection.
    """
    selected = {qname: None for qname in explicit}
    excluded = {}
    for qname in explicit:
        for rival in conflicts.rivals.get(qname, []):
            excluded[rival] = None
    for qname in defaults:
        if qname not in excluded:
            selected[qname] = None
    return sorted(selected)

# The most variants that are created for all of the combinations of the
# conflict items. Above that, only the default and one variant per item are
# created, and the other combinations need a `pip.configure` venv.
_MAX_COMBINATIONS = 64

def _variants(conflicts, *, defaults, venvs = {}):
    """Return the selections that the hub has the packages for.

    Args:
        conflicts: {type}`struct` from {obj}`uv_conflicts.parse`.
        defaults: {type}`list[str]` from {obj}`uv_conflicts.default_selection`.
        venvs: {type}`dict[str, list[str]]` the selections of the venvs.

    Returns:
        {type}`list[list[str]]` the sorted distinct selections, the default
        one first.
    """

    # All of the selections without two items of one set, i.e. each set has
    # at most one enabled item.
    combinations = [[]]
    for qname in sorted(conflicts.items):
        rivals = conflicts.rivals.get(qname, [])
        extended = []
        for combination in combinations:
            conflicting = False
            for other in combination:
                if other in rivals:
                    conflicting = True
                    break
            if not conflicting:
                extended.append(combination + [qname])
        combinations += extended
        if len(combinations) > _MAX_COMBINATIONS:
            combinations = None
            break

    if combinations == None:
        combinations = [
            _resolve(conflicts, explicit = [qname], defaults = defaults)
            for qname in sorted(conflicts.items)
        ]

    ret = {",".join(defaults): sorted(defaults)}
    for selection in combinations + list(venvs.values()):
        selection = sorted(selection)
        ret.setdefault(",".join(selection), selection)
    return ret.values()

def _flags(conflicts):
    """Return the `_variants` flags of the hub, as in `rules_pycross`.

    Each extra and group has a `<kind>_<name>` flag for all of the workspace
    members that declare it and a `<kind>_<package>_<name>` flag for one
    member. A workspace member has a `package_<package>` flag.

    Args:
        conflicts: {type}`struct` from {obj}`uv_conflicts.parse`.

    Returns:
        {type}`dict[str, list[str]]` the flag names mapped to the items that
        they enable.
    """
    flags = {}
    for qname, item in sorted(conflicts.items.items()):
        if item.kind == "project":
            flags.setdefault(qname, []).append(qname)
            continue
        flags.setdefault("{}_{}".format(item.kind, item.name), []).append(qname)
        flags.setdefault(qname, []).append(qname)
    return {flag: flags[flag] for flag in sorted(flags)}

uv_conflicts = struct(
    active_tokens = _active_tokens,
    canonical = _canonical,
    check_selection = _check_selection,
    default_selection = _default_selection,
    flags = _flags,
    inactive_tables = _inactive_tables,
    parse = _parse,
    resolve = _resolve,
    variants = _variants,
)
