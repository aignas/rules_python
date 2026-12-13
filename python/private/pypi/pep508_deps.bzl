# Copyright 2025 The Bazel Authors. All rights reserved.
#
# Licensed under the Apache License, Version 2.0 (the "License");
# you may not use this file except in compliance with the License.
# You may obtain a copy of the License at
#
#     http://www.apache.org/licenses/LICENSE-2.0
#
# Unless required by applicable law or agreed to in writing, software
# distributed under the License is distributed on an "AS IS" BASIS,
# WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
# See the License for the specific language governing permissions and
# limitations under the License.

"""This module is for implementing PEP508 compliant METADATA deps parsing.
"""

load("@bazel_skylib//lib:types.bzl", "types")
load("@pypackaging.bzl", "pypackaging")
load("//python/private:normalize_name.bzl", "normalize_name")
load(":pep508_evaluate.bzl", "evaluate")
load(":pep508_requirement.bzl", "requirement")
load(":version_ranges.bzl", "ranges")

def deps(
        name,
        *,
        requires_dist,
        extras = [],
        excludes = [],
        include = []):
    """Parse the RequiresDist from wheel METADATA

    Args:
        name: {type}`str` the name of the wheel.
        requires_dist: {type}`list[str]` the list of RequiresDist lines from the
            METADATA file.
        excludes: {type}`list[str]` what packages should we exclude.
        include: {type}`list[str]` what packages should we exclude. If it is not
            specified, then we will include all deps from `requires_dist`.
        extras: {type}`list[str]` the requested extras to generate targets for.

    Returns:
        A struct with attributes:
        * deps: {type}`list[str]` dependencies to include unconditionally.
        * deps_select: {type}`dict[str, list[str]]` dependencies to include on particular
              subset of target platforms.
    """
    if not requires_dist:
        return struct(
            deps = [],
            deps_select = {},
        )

    reqs = sorted(
        [requirement(r) for r in requires_dist],
        key = lambda x: "{}:{}:".format(x.name, sorted(x.extras), x.marker),
    )
    deps = {}
    deps_select = {}
    name = normalize_name(name)
    want_extras = _resolve_extras(name, reqs, extras)
    include = [normalize_name(n) for n in include]

    # drop self edges
    excludes = [name] + [normalize_name(x) for x in excludes]

    reqs_by_name = {}

    for req in reqs:
        if req.name_ in excludes:
            continue

        if include and req.name_ not in include:
            continue

        reqs_by_name.setdefault(req.name, []).append(req)

    for name, reqs in reqs_by_name.items():
        _add_reqs(
            deps,
            deps_select,
            normalize_name(name),
            reqs,
            extras = want_extras,
        )

    return struct(
        deps = sorted(deps),
        deps_select = {
            d: markers
            for d, markers in sorted(deps_select.items())
        },
    )

def _add(deps, deps_select, dep, markers = None):
    dep = normalize_name(dep)

    if not markers:
        deps[dep] = True
    elif len(markers) == 1:
        deps_select[dep] = markers[0]
    else:
        deps_select[dep] = "({})".format(") or (".join(sorted(markers)))

def _resolve_extras(self_name, reqs, extras):
    """Resolve extras which are due to depending on self[some_other_extra].

    Some packages may have cyclic dependencies resulting from extras being used, one example is
    `etils`, where we have one set of extras as aliases for other extras
    and we have an extra called 'all' that includes all other extras.

    Example: github.com/google/etils/blob/a0b71032095db14acf6b33516bca6d885fe09e35/pyproject.toml#L32.

    The requirement on the package itself may have more than the `extra` in
    its marker, e.g. `foo[b]; extra == "all" and python_version >= "3.10"`.
    The rest of such a marker is ANDed along the chain of the extras and
    with the markers of the requirements of the extra, so that the
    dependencies are selected only on the platforms where the marker holds.

    The conditions of each extra are computed with a fixed point. The
    version markers are simplified (see `_condition`), a chain whose version
    markers contradict each other is dropped and an extra keeps only the
    conditions that are not implied by another one of its conditions. Two
    conditions that differ in a single version variable are merged into
    one, e.g. `python_version != "3.10"` or `python_version != "3.11"` is
    always true, so that the number of the conditions stays small. The
    other markers, e.g. `sys_platform != "win32"`, are kept as they are
    written. The alternatives in them may still give a condition per
    chain, so an extra that gets more than `_MAX_CONDITIONS` conditions is
    wanted unconditionally, which selects more dependencies than needed but
    bounds the work.

    Args:
        self_name: {type}`str` the normalized name of the package.
        reqs: {type}`list[struct]` the parsed requirements.
        extras: {type}`list[str]` the requested extras.

    Returns:
        {type}`dict[str, list[struct]]` the conditions under which each
        extra is wanted, see `_condition`. The empty string is the package
        without extras.
    """
    self_reqs = [req for req in reqs if req.name_ == self_name]

    wanted = {}

    # The items are `(extra, condition)`, where the condition was added to
    # the extra in the previous round and is not propagated yet.
    todo = []
    for x in extras or [""]:
        if _add_condition(wanted, x, _ALWAYS) != None:
            todo.append((x, _ALWAYS))

    # The number of the conditions added to each extra, including the ones
    # that were replaced by weaker or merged conditions later.
    num_added = {}

    # Every round adds a condition to an extra, and an extra gets at most
    # `_MAX_CONDITIONS` conditions before it is wanted unconditionally,
    # after which no condition is added to it, so the number of rounds is
    # bounded by the number of the extras times `_MAX_CONDITIONS + 2`.
    max_extras = len(todo)
    for req in self_reqs:
        max_extras += len(req.extras)

    for _ in range(max_extras * (_MAX_CONDITIONS + 2) + 1):
        if not todo:
            break

        next_todo = []
        for extra, condition in todo:
            if condition not in wanted[extra]:
                # A weaker condition has replaced it in the meantime.
                continue

            for req in self_reqs:
                for when in _evaluate(req, extra):
                    combined = _and(condition, when)
                    if combined == None:
                        continue

                    for x in req.extras:
                        added = _add_condition(wanted, x, combined)
                        if added == None:
                            continue

                        num_added[x] = num_added.get(x, 0) + 1
                        if num_added[x] > _MAX_CONDITIONS:
                            added = _ALWAYS
                            wanted[x] = [_ALWAYS]
                        next_todo.append((x, added))

        todo = next_todo

    return wanted

# The maximum number of the conditions of an extra or a dependency, beyond
# which it is wanted unconditionally. Real packages have a few conditions,
# but the alternatives in different variables could give one per chain of
# the extras, which is exponential in the length of the chains.
_MAX_CONDITIONS = 64

# The variables that are compared as versions and are simplified with the
# version ranges, see `version_ranges.bzl`.
_VERSION_VARIABLES = [
    "implementation_version",
    "python_full_version",
    "python_version",
]

def _condition(*, versions = {}, opaque = (), text = None):
    """Create a condition, the markers that all need to hold.

    Args:
        versions: {type}`dict[str, struct]` the range of each version
            variable, see `_version`.
        opaque: {type}`tuple[str, ...]` the sorted markers that are not
            simplified, e.g. the comparisons of the string variables.
        text: {type}`str | None` the marker to render, if the condition is
            from a single marker as written.

    Returns:
        {type}`struct` the condition, `_ALWAYS` if there are no markers.
    """
    terms = list(opaque)
    for version in versions.values():
        for term, _ in version.atoms:
            terms.append(term)

    return struct(
        opaque = opaque,
        # The simplified markers, sorted.
        terms = tuple(sorted(terms)),
        text = text,
        versions = versions,
    )

_ALWAYS = _condition()

def _version(range_, atoms):
    """Create the range of a version variable.

    Args:
        range_: {type}`list[tuple]` the range, see `version_ranges.bzl`.
        atoms: {type}`tuple[tuple[str, list[tuple]], ...]` the markers and
            their ranges, the intersection of which is the range.

    Returns:
        {type}`struct` the range of the variable.
    """
    return struct(range = range_, atoms = atoms)

def _render_term(var, op, version):
    return "{} {} \"{}\"".format(var, op, version)

def _evaluate(req, extra):
    """Evaluate the marker of the requirement for an extra.

    Only the `extra` is known here, so the rest of the marker (e.g.
    `python_version >= "3.10"`) is returned unevaluated.

    Args:
        req: {type}`struct` the parsed requirement.
        extra: {type}`str` the extra to evaluate the marker for, the empty
            string is the package without extras.

    Returns:
        {type}`list[struct]` the conditions under which the marker holds,
        see `_condition`. `[]` means never and `[_ALWAYS]` means always.
    """
    if not req.marker:
        return [_ALWAYS]

    result = evaluate(req.marker, env = {"extra": extra}, strict = False)
    if result == True:
        return [_ALWAYS]
    if result == False:
        return []

    condition = _parse_condition(result)
    if condition == None:
        return []
    return [condition]

def _parse_condition(marker):
    """Parse a marker into a simplified condition.

    Args:
        marker: {type}`str` the marker.

    Returns:
        {type}`struct | None` the condition, see `_condition`, or `None` if
        the marker never holds.
    """
    opaque = _condition(opaque = (marker,), text = marker)

    # The serializer does not encode the escape sequences of the string
    # literals, so such markers are kept as they are written.
    for c in ["\\", "\n", "\r", "\000"]:
        if c in marker:
            return opaque

    tree = pypackaging.markers.parse(marker)
    for _ in range(len(marker)):
        if types.is_list(tree) and len(tree) == 1:
            tree = tree[0]
        else:
            break

    if types.is_tuple(tree):
        tree = [tree]

    # A marker with a top-level `or` is not a conjunction, so it is kept as
    # it is written, even if one of its alternatives never holds.
    for i in range(1, len(tree), 2):
        if tree[i] != "and":
            return opaque

    condition = _ALWAYS
    for i, item in enumerate(tree):
        if i % 2:
            continue

        if types.is_list(item):
            when = _condition(opaque = (pypackaging.markers.to_string(item),))
        else:
            when = _item_condition(item)

        condition = _and(condition, when)
        if condition == None:
            return None

    return _condition(
        versions = condition.versions,
        opaque = condition.opaque,
        text = marker,
    )

def _item_condition(item):
    """Create the condition of a single comparison.

    Args:
        item: {type}`tuple[struct, str, struct]` a parsed `(lhs, op, rhs)`
            comparison.

    Returns:
        {type}`struct` the condition.
    """
    lhs, op, rhs = item
    if lhs.type == "variable" and rhs.type == "string":
        var = lhs.value
        if var in _VERSION_VARIABLES:
            range_ = ranges.to_ranges(op, rhs.value)
            if range_ != None:
                atom = (_render_term(var, op, rhs.value), range_)
                return _condition(versions = {var: _version(range_, (atom,))})

    return _condition(opaque = (pypackaging.markers.to_string([item]),))

def _and(condition, other):
    """AND two conditions.

    Args:
        condition: {type}`struct` the condition, see `_condition`.
        other: {type}`struct` the other condition.

    Returns:
        {type}`struct | None` the simplified condition of both, or `None` if
        the markers contradict each other.
    """
    if other == _ALWAYS:
        return condition
    if condition == _ALWAYS:
        return other

    versions = dict(condition.versions)
    for var, version in other.versions.items():
        if var in versions:
            range_ = ranges.intersection(versions[var].range, version.range)
            if not range_:
                return None
            atoms = versions[var].atoms + version.atoms
            version = _version(range_, _cover(atoms, range_))
        versions[var] = version

    opaque = {m: None for m in condition.opaque}
    for m in other.opaque:
        opaque[m] = None

    return _condition(
        versions = versions,
        opaque = tuple(sorted(opaque)),
    )

def _cover(atoms, range_):
    """Select the fewest markers that give a version range.

    Args:
        atoms: {type}`tuple[tuple[str, list[tuple]], ...]` the markers and
            their ranges, see `_version`.
        range_: {type}`list[tuple]` the range to give.

    Returns:
        {type}`tuple[tuple[str, list[tuple]], ...] | None` the markers, the
        intersection of which is the range, or `None` if there are none.
    """
    by_term = {term: r for term, r in atoms}
    chosen = []
    covered = ranges.FULL
    for term in sorted(by_term):
        r = by_term[term]
        if ranges.is_subset(range_, r) and not ranges.is_subset(covered, r):
            chosen.append((term, r))
            covered = ranges.intersection(covered, r)

    if not ranges.is_subset(covered, range_):
        return None

    # Drop the markers that the other chosen markers imply.
    for atom in list(chosen):
        others = [a for a in chosen if a != atom]
        covered = ranges.FULL
        for _, r in others:
            covered = ranges.intersection(covered, r)
        if ranges.is_subset(covered, range_):
            chosen = others

    return tuple(chosen)

def _implies(condition, other):
    """Check if a condition implies another one.

    Args:
        condition: {type}`struct` the condition, see `_condition`.
        other: {type}`struct` the other condition.

    Returns:
        {type}`bool` `True` if `other` holds wherever `condition` holds.
    """
    for var, version in other.versions.items():
        if var not in condition.versions:
            return False
        if not ranges.is_subset(condition.versions[var].range, version.range):
            return False

    for m in other.opaque:
        if m not in condition.opaque:
            return False

    return True

def _merge(condition, other):
    """Merge two conditions that differ in a single version variable into one.

    Args:
        condition: {type}`struct` the condition, see `_condition`.
        other: {type}`struct` the other condition.

    Returns:
        {type}`struct | None` the condition under which either of them
        holds, or `None` if it is not a single condition.
    """
    if condition.opaque != other.opaque:
        return None
    if sorted(condition.versions) != sorted(other.versions):
        return None

    versions = dict(condition.versions)
    differing = 0
    for var, version in other.versions.items():
        if versions[var].range == version.range:
            continue
        differing += 1
        range_ = ranges.union(versions[var].range, version.range)
        if range_ == ranges.FULL:
            versions.pop(var)
            continue

        atoms = _cover(versions[var].atoms + version.atoms, range_)
        if atoms == None:
            return None
        versions[var] = _version(range_, atoms)

    if differing != 1:
        return None

    return _condition(
        versions = versions,
        opaque = condition.opaque,
    )

def _add_condition(wanted, key, condition, merge = True):
    """Add a condition under which a key is wanted.

    Args:
        wanted: {type}`dict[str, list[struct]]` the conditions of each key,
            it is modified in place.
        key: {type}`str` the key, e.g. an extra.
        condition: {type}`struct` the condition, see `_condition`.
        merge: {type}`bool` whether to merge the condition with the existing
            ones, see `_merge`. The markers of the dependencies are kept as
            they are written.

    Returns:
        {type}`struct | None` the condition that was added, which is weaker
        than `condition` if it was merged with an existing one, `_ALWAYS` if
        there would be more than `_MAX_CONDITIONS` conditions, or `None` if
        one of the existing conditions of the key already covers it.
    """
    conditions = wanted.get(key, [])
    for existing in conditions:
        if _implies(condition, existing):
            return None

    # Each merge removes one of the conditions.
    for _ in range(len(conditions) if merge else 0):
        merged = None
        for existing in conditions:
            merged = _merge(existing, condition)
            if merged != None:
                conditions = [c for c in conditions if c != existing]
                condition = merged
                break
        if merged == None:
            break

    kept = [c for c in conditions if not _implies(c, condition)]
    if len(kept) >= _MAX_CONDITIONS:
        condition = _ALWAYS
        kept = []

    wanted[key] = kept + [condition]
    return condition

def _render(condition):
    """Render a condition as a marker.

    Args:
        condition: {type}`struct` the condition, see `_condition`, it must
            not be `_ALWAYS`.

    Returns:
        {type}`str` the marker.
    """
    if condition.text != None:
        return condition.text
    if len(condition.terms) == 1:
        return condition.terms[0]
    return " and ".join(["({})".format(m) for m in condition.terms])

def _add_reqs(deps, deps_select, dep, reqs, *, extras):
    for req in reqs:
        if not req.marker:
            _add(deps, deps_select, dep)
            return

    wanted = {}
    for req in reqs:
        for x, conditions in extras.items():
            for when in _evaluate(req, x):
                for condition in conditions:
                    combined = _and(condition, when)
                    if combined == None:
                        continue
                    if combined == _ALWAYS:
                        _add(deps, deps_select, dep)
                        return

                    if _add_condition(wanted, dep, combined, merge = False) == _ALWAYS:
                        _add(deps, deps_select, dep)
                        return

    markers = {}
    for condition in wanted.get(dep, []):
        markers[_render(condition)] = None

    if markers:
        _add(deps, deps_select, dep, sorted(markers))
