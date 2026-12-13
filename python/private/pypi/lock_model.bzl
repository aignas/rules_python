"""A lock file format independent model of the locked packages.

The lock file parsers (e.g. `uv_lock.bzl`) translate the lock file into a list
of {obj}`lock_entry` values and {obj}`lock_requirements` selects the
distribution for each target platform and returns the same structs as
`parse_requirements`.
"""

load("//python/private:normalize_name.bzl", "normalize_name")
load(":select_whl.bzl", "select_whl")

def lock_dist(*, filename, url, digest, requirement = ""):
    """A distribution file (a wheel or an sdist) of a locked package.

    Args:
        filename: {type}`str` the file name.
        url: {type}`str` the URL to download the file from.
        digest: {type}`str` the `<algo>:<digest>` of the file or an empty
            string if it is unknown.
        requirement: {type}`str` a direct reference that `pip` builds the
            file from (e.g. `https://example.org/foo.tar.gz --hash=...`), it
            is used instead of the pinned version if it is set.

    Returns:
        {type}`struct` the distribution.
    """
    return struct(
        filename = filename,
        url = url,
        digest = digest,
        requirement = requirement,
    )

def lock_entry(
        *,
        name,
        version,
        target_platforms,
        index_url = "",
        extras = [],
        wheels = [],
        sdist = None,
        direct_requirement = ""):
    """A single locked package.

    Args:
        name: {type}`str` the distribution name as written in the lock file.
        version: {type}`str` the locked version, empty for the local
            projects without a version.
        target_platforms: {type}`list[str]` the target platforms that need
            this package.
        index_url: {type}`str` the index URL of the package.
        extras: {type}`list[str]` the extras to install.
        wheels: {type}`list[struct]` the {obj}`lock_dist` wheels.
        sdist: {type}`struct | None` the {obj}`lock_dist` sdist.
        direct_requirement: {type}`str` a direct reference that `pip` builds
            the package from (e.g. `git+https://...@<commit>`), used when
            there are no files to download.

    Returns:
        {type}`struct` the lock entry.
    """
    return struct(
        name = name,
        version = version,
        target_platforms = target_platforms,
        index_url = index_url,
        extras = extras,
        wheels = wheels,
        sdist = sdist,
        direct_requirement = direct_requirement,
    )

# The file names of the lock files by their format, see `lock_format`.
LOCK_FILE_NAMES = ["uv.lock", "pylock.toml", "pylock.<name>.toml"]

def lock_format(lock):
    """Get the format of a lock file from its file name.

    Args:
        lock: {type}`Label | str` the lock file.

    Returns:
        {type}`str | None` `uv` for `uv.lock`, `pylock` for `pylock.toml` and
        `pylock.<name>.toml` (PEP 751) or `None` for the other names.
    """
    name = str(lock).rpartition("/")[2].rpartition(":")[2]
    if name == "uv.lock":
        return "uv"
    if name == "pylock.toml":
        return "pylock"
    is_named_pylock = name.startswith("pylock.") and name.endswith(".toml")
    if is_named_pylock and len(name) > len("pylock..toml"):
        return "pylock"
    return None

def lock_file(attrs, *, _fail = fail):
    """Get the lock file of `pip.parse` and its format.

    Args:
        attrs: {type}`struct` the `pip.parse` attributes with the `lock` and
            its deprecated alias `uv_lock`.
        _fail: {type}`callable` the function to call on errors, for tests.

    Returns:
        {type}`struct | None` with the `file` (`None` if there is no lock
        file) and the `format` (see `lock_format`, empty without a lock
        file), or `None` on errors.
    """
    if attrs.lock and attrs.uv_lock:
        _fail("Only one of the 'lock' and its deprecated alias 'uv_lock' can be set")
        return None

    lock = attrs.lock or attrs.uv_lock
    if not lock:
        return struct(file = None, format = "")

    lock_fmt = lock_format(lock)
    if not lock_fmt:
        _fail("The 'lock' file name must be one of {}, got: '{}'".format(LOCK_FILE_NAMES, lock))
        return None
    return struct(file = lock, format = lock_fmt)

def lock_select(dependency_groups, *, available, default, lock_name, _fail = fail):
    """Select the dependency groups and the extras of a lock file.

    Args:
        dependency_groups: {type}`list[str] | None` the
            {attr}`pip.configure.dependency_groups` of the hub, `None` if
            they are not configured. A list replaces the default selection:
            * `"default"`: the `default` names of the lock file.
            * `"group:<name>"` or `"optional:<name>"`: the dependency group
              or the extra `<name>`.
            * `"group:*"`, `"optional:*"` or `"*"`: all of them.
            * `"<name>"`: the group `<name>` if the lock file has it,
              otherwise the extra `<name>`.
            * `"transitive"` only changes what the hub exposes.
        available: {type}`dict[str, list[str]]` the names of the `group` and
            the `optional` kinds that the lock file has.
        default: {type}`dict[str, list[str]]` the names of each kind that
            are selected by default.
        lock_name: {type}`str` the name of the lock file for the messages.
        _fail: {type}`callable` the function to call on errors, for tests.

    Returns:
        {type}`dict[str, list[str]] | None` the selected names of each kind
        as they are written in the lock file, or `None` on errors.
    """
    if dependency_groups == None:
        return {kind: list(default.get(kind, [])) for kind in available}

    selected = {kind: [] for kind in available}
    for spec in dependency_groups:
        if spec == "transitive":
            continue
        if spec == "default":
            for kind, names in default.items():
                for n in names:
                    if n not in selected[kind]:
                        selected[kind].append(n)
            continue

        if spec == "*":
            kinds = ["group", "optional"]
            name = "*"
        elif ":" in spec:
            kind, _, name = spec.partition(":")
            kinds = [kind]
        else:
            name = spec
            kinds = [_kind_of(name, available)]
        if not name or [k for k in kinds if k not in available]:
            _fail("Expected 'default', 'group:<name>', 'optional:<name>', 'group:*', 'optional:*', '*' or '<name>' in the 'pip.configure' 'dependency_groups', got: '{}'".format(spec))
            return None

        for kind in kinds:
            names = {normalize_name(n): n for n in available[kind]}
            if name == "*":
                wanted = names.values()
            elif normalize_name(name) in names:
                wanted = [names[normalize_name(name)]]
            else:
                _fail("The {} does not have '{}' from the 'pip.configure' 'dependency_groups', it has: {}".format(
                    lock_name,
                    spec,
                    _available_specs(available),
                ))
                return None

            for n in wanted:
                if n not in selected[kind]:
                    selected[kind].append(n)

    return selected

def _kind_of(name, available):
    """Get the kind of a name without a kind, a group if the lock has it."""
    for kind in ["group", "optional"]:
        for n in available.get(kind, []):
            if normalize_name(n) == normalize_name(name):
                return kind
    return "group"

def _available_specs(available):
    """Get the sorted `<kind>:<name>` of all of the available names."""
    specs = []
    for kind, names in available.items():
        for n in names:
            specs.append("{}:{}".format(kind, n))
    return sorted(specs)

def lock_requirements(entries, *, all_platforms, platforms, logger, extra_pip_args = None):
    """Select the distributions of the locked packages for each platform.

    Args:
        entries: {type}`list[struct]` the {obj}`lock_entry` values.
        all_platforms: {type}`list[str]` The list of all platform names.
        platforms: {type}`dict[str, struct]` A dict of platform name to
            platform info (containing `.env` with PEP 508 marker environment).
        logger: {type}`struct` A logger for diagnostic messages.
        extra_pip_args: {type}`list[str] | None` Extra pip arguments to pass
            through.

    Returns:
        {type}`list[struct]` The same format as `parse_requirements`.
    """
    packages = {}
    for entry in entries:
        name = entry.name
        version = entry.version
        norm_name = normalize_name(name)
        info = packages.setdefault(norm_name, {
            "resolved_srcs": [],
            "versions": {},
        })
        if version:
            info["versions"][version] = None
        info["index_url"] = entry.index_url

        extra_str = "[{}]".format(",".join(entry.extras)) if entry.extras else ""
        pinned = "{name}{extras}=={version}".format(
            name = name,
            extras = extra_str,
            version = version,
        )
        direct_prefix = "{name}{extras} @ ".format(
            name = name,
            extras = extra_str,
        )

        plat_to_src = {}
        for p in entry.target_platforms:
            platform = platforms.get(p)
            if not platform:
                continue

            best_wheel = None
            if entry.wheels:
                best_wheel = select_whl(
                    whls = entry.wheels,
                    python_version = platform.env.get("python_full_version", "3"),
                    whl_platform_tags = platform.whl_platform_tags,
                    whl_abi_tags = platform.whl_abi_tags,
                    implementation_name = platform.env.get("implementation_name", "cpython"),
                    limit = 1,
                    logger = logger,
                )

            if best_wheel:
                plat_to_src[p] = struct(dist = best_wheel, requirement_line = pinned)
            elif entry.sdist:
                requirement_line = pinned
                if entry.sdist.requirement:
                    requirement_line = direct_prefix + entry.sdist.requirement
                plat_to_src[p] = struct(dist = entry.sdist, requirement_line = requirement_line)
            elif entry.direct_requirement:
                # A direct reference is not a downloadable artifact. Leave
                # `url` and `filename` empty, the same as a `foo @ git+...`
                # line from a requirements file, so that `pip` builds it from
                # the requirement line instead of the Bazel downloader trying
                # to fetch the URL.
                plat_to_src[p] = struct(
                    dist = lock_dist(filename = "", url = "", digest = ""),
                    requirement_line = direct_prefix + entry.direct_requirement,
                )

        # Group platforms by resolved source
        src_to_plats = {}
        for p, src in plat_to_src.items():
            key = src.dist.filename + src.dist.digest
            src_to_plats.setdefault(key, struct(src = src, plats = [])).plats.append(p)

        for val in src_to_plats.values():
            src = val.src.dist
            requirement_line = val.src.requirement_line
            info["resolved_srcs"].append(struct(
                distribution = name,
                extra_pip_args = extra_pip_args or [],
                requirement_line = requirement_line,
                target_platforms = sorted(val.plats),
                filename = src.filename,
                digest = src.digest,
                url = src.url,
                yanked = None,
            ))

    ret = []
    for norm_name, info in sorted(packages.items()):
        versions = sorted(info["versions"].keys())
        resolved_platforms = {}
        for src in info["resolved_srcs"]:
            for p in src.target_platforms:
                resolved_platforms[p] = None
        ret.append(struct(
            name = norm_name,
            # Only expose packages that resolved on all configured platforms.
            # Workspace/root members (e.g. `source = { virtual = "." }` or
            # editable installs) resolve to no wheel/sdist, and
            # platform-specific packages only resolve on a subset of platforms;
            # exposing either in `all_requirements` / `all_whl_requirements`
            # would break builds on platforms where the package has no matching
            # wheel/sdist. This mirrors the requirements file path.
            is_exposed = bool(all_platforms) and (
                len(resolved_platforms) == len(all_platforms)
            ),
            is_multiple_versions = len(versions) > 1,
            index_url = info["index_url"],
            srcs = info["resolved_srcs"],
        ))

    return ret
