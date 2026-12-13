"""The sets of the PEP 440 versions that match the version specifiers.

A range is a sorted list of disjoint segments, each a
`(lower, lower_inclusive, upper, upper_inclusive)` tuple, where the bounds
are version sort keys, see `pypackaging.version.parse`, and `None` means
unbounded. A range matches the versions exactly like
`packaging.specifiers.Specifier.contains(version, prereleases = True)`, which
is how the environment markers compare the versions.

Some specifiers have bounds between the versions, e.g. `< "3.13"` is below
all the pre-releases of `3.13`. Such bounds are keys that no version has,
made by changing the suffix of the key of the version, so they depend on the
layout of the keys: `(epoch, release, suffix[, local])`, where the suffix is
a tuple of six ints that starts with the rank of the pre-release, its
number and the rank of the post-release. These bounds are always inclusive
as the lower bounds and exclusive as the upper bounds, so that a range has a
single representation.
"""

load("@pypackaging.bzl", "pypackaging")

# A suffix below the suffix of every version, e.g. `3.13.dev0`, because the
# ranks of the pre-releases are at least -1.
_MIN_SUFFIX = (-2,)

# Appended to a suffix, or to its pre-release part, to sort above all the
# suffixes that start with it, because a longer tuple sorts above its prefix
# and the rank of the post-release is at most 1.
_MAX_RANK = 2

_FULL = [(None, False, None, False)]

def _trim(release):
    """Drop the trailing zeros of a release, like the version keys do."""
    for i in range(len(release), 0, -1):
        if release[i - 1] != 0:
            return release[:i]
    return ()

def _prefix(epoch, release):
    """The range of `== "release.*"`.

    Args:
        epoch: {type}`int` the epoch.
        release: {type}`tuple[int, ...]` the release to match.

    Returns:
        {type}`list[tuple]` the versions whose release, padded with zeros,
        starts with `release`, including their pre-, post- and local
        versions.
    """
    following = release[:-1] + (release[-1] + 1,)
    return [(
        (epoch, _trim(release), _MIN_SUFFIX),
        True,
        (epoch, following, _MIN_SUFFIX),
        False,
    )]

def _positive(op, version_str):
    """The range of a specifier that is not `!=`.

    Args:
        op: {type}`str` the operator.
        version_str: {type}`str` the version.

    Returns:
        {type}`list[tuple] | None` the range, or `None` if `op + version_str`
        is not a valid specifier or if it is `===`.
    """
    if version_str.endswith(".*"):
        v = pypackaging.version.try_parse(version_str[:-2])
        if op != "==" or v == None or v.pre or v.post or v.dev or v.local:
            return None
        return _prefix(v.epoch, v.release)

    v = pypackaging.version.try_parse(version_str)
    if v == None:
        return None
    if v.local != None:
        if op != "==":
            return None
        return [(v.key, True, v.key, True)]

    epoch, release, suffix = v.key

    # Above the local versions of `v`.
    above_local = (epoch, release, suffix + (_MAX_RANK,))
    if op == "==":
        return [(v.key, True, above_local, False)]
    if op == ">=":
        return [(v.key, True, None, False)]
    if op == "<=":
        return [(None, False, above_local, False)]
    if op == ">":
        # Above the post-releases of `v`, unless `v` is a post- or a
        # development release.
        lower = (epoch, release, suffix[:2] + (_MAX_RANK,))
        if v.is_postrelease or v.dev:
            lower = above_local
        return [(lower, True, None, False)]
    if op == "<":
        # Below the pre-releases of `v`, or of its post-release, unless `v`
        # is a pre-release.
        upper = (epoch, release, _MIN_SUFFIX)
        if v.is_prerelease:
            upper = v.key
        elif v.post:
            upper = (epoch, release, suffix[:4] + (-1,))
        return [(None, False, upper, False)]
    if op == "~=" and len(v.release) > 1:
        return _intersection(
            [(v.key, True, None, False)],
            _prefix(epoch, v.release[:-1]),
        )
    return None

def _to_ranges(op, version_str):
    """Create the range of a version specifier.

    Args:
        op: {type}`str` the operator, e.g. `>=`.
        version_str: {type}`str` the version, e.g. `3.13` or `3.13.*`.

    Returns:
        {type}`list[tuple] | None` the range, or `None` if `op + version_str`
        is not a valid specifier or if it is `===`, which compares strings.
    """
    if op != "!=":
        return _positive(op, version_str)

    equal = _positive("==", version_str)
    if equal == None:
        return None
    return _complement(equal)

def _lower_key(segment):
    """The key to sort the segments by their lower bounds."""
    if segment[0] == None:
        return (0,)
    return (1, segment[0], 0 if segment[1] else 1)

def _is_tighter(bound, inclusive, other, other_inclusive, direction):
    """Check if a bound allows fewer versions than another one.

    Args:
        bound: the key of the bound, `None` if unbounded.
        inclusive: {type}`bool` whether the bound is inclusive.
        other: the key of the other bound of the same side.
        other_inclusive: {type}`bool` whether the other bound is inclusive.
        direction: {type}`int` `1` for the lower bounds and `-1` for the
            upper bounds.

    Returns:
        {type}`bool` `True` if `bound` is tighter than `other`.
    """
    if bound == None:
        return False
    if other == None:
        return True
    if bound == other:
        return other_inclusive and not inclusive
    if direction > 0:
        return bound > other
    return bound < other

def _has_gap(upper, upper_inclusive, lower, lower_inclusive):
    """Check if there are versions between an upper and a lower bound."""
    if upper == None or lower == None:
        return False
    if lower == upper:
        return not (upper_inclusive or lower_inclusive)
    return lower > upper

def _is_empty(lower, lower_inclusive, upper, upper_inclusive):
    """Check if there are no versions between a lower and an upper bound."""
    if lower == None or upper == None:
        return False
    if lower == upper:
        return not (lower_inclusive and upper_inclusive)
    return lower > upper

def _union(left, right):
    """The versions in either of the ranges.

    Args:
        left: {type}`list[tuple]` a range.
        right: {type}`list[tuple]` another range.

    Returns:
        {type}`list[tuple]` the union.
    """
    result = []
    for segment in sorted(left + right, key = _lower_key):
        if result:
            last = result[-1]
            if not _has_gap(last[2], last[3], segment[0], segment[1]):
                if _is_tighter(last[2], last[3], segment[2], segment[3], -1):
                    result[-1] = last[:2] + segment[2:]
                continue
        result.append(segment)
    return result

def _intersection(left, right):
    """The versions in both of the ranges.

    Args:
        left: {type}`list[tuple]` a range.
        right: {type}`list[tuple]` another range.

    Returns:
        {type}`list[tuple]` the intersection.
    """
    result = []
    for segment in left:
        for lower, lower_inclusive, upper, upper_inclusive in right:
            if _is_tighter(segment[0], segment[1], lower, lower_inclusive, 1):
                lower, lower_inclusive = segment[0], segment[1]
            if _is_tighter(segment[2], segment[3], upper, upper_inclusive, -1):
                upper, upper_inclusive = segment[2], segment[3]
            if not _is_empty(lower, lower_inclusive, upper, upper_inclusive):
                result.append((lower, lower_inclusive, upper, upper_inclusive))
    return result

def _complement(range_):
    """The versions that are not in a range.

    Args:
        range_: {type}`list[tuple]` the range.

    Returns:
        {type}`list[tuple]` the complement.
    """
    result = []
    lower, lower_inclusive = None, False
    for segment in range_:
        if segment[0] != None:
            result.append((lower, lower_inclusive, segment[0], not segment[1]))
        if segment[2] == None:
            return result
        lower, lower_inclusive = segment[2], not segment[3]
    result.append((lower, lower_inclusive, None, False))
    return result

def _contains(range_, version):
    """Check if a version is in a range.

    Args:
        range_: {type}`list[tuple]` the range.
        version: {type}`struct` the version, see `pypackaging.version.parse`.

    Returns:
        {type}`bool` `True` if the range contains the version.
    """
    return bool(_intersection(range_, [(version.key, True, version.key, True)]))

def _is_subset(left, right):
    """Check if all the versions of a range are in another range.

    Args:
        left: {type}`list[tuple]` a range.
        right: {type}`list[tuple]` another range.

    Returns:
        {type}`bool` `True` if `left` is a subset of `right`.
    """
    return not _intersection(left, _complement(right))

ranges = struct(
    # keep-sorted start
    FULL = _FULL,
    complement = _complement,
    contains = _contains,
    intersection = _intersection,
    is_subset = _is_subset,
    to_ranges = _to_ranges,
    union = _union,
    # keep-sorted end
)
