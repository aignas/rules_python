"""A lock file format independent model of the locked packages.

The lock file parsers (e.g. `uv_lock.bzl`) translate the lock file into a list
of {obj}`lock_entry` values and {obj}`lock_requirements` selects the
distribution for each target platform and returns the same structs as
`parse_requirements`.
"""

load("//python/private:normalize_name.bzl", "normalize_name")
load(":parse_whl_name.bzl", "parse_whl_name")
load(":select_whl.bzl", "select_whl")
load(":version_eq.bzl", "version_eq")

def lock_dist(*, filename, url, digest, requirement = "", file = ""):
    """A distribution file (a wheel or an sdist) of a locked package.

    Args:
        filename: {type}`str` the file name.
        url: {type}`str` the URL to download the file from.
        digest: {type}`str` the `<algo>:<digest>` of the file or an empty
            string if it is unknown.
        requirement: {type}`str` a direct reference that `pip` builds the
            file from (e.g. `https://example.org/foo.tar.gz --hash=...`), it
            is used instead of the pinned version if it is set.
        file: {type}`str` the label of a local file to use instead of the
            URL, empty if there is none.

    Returns:
        {type}`struct` the distribution.
    """
    return struct(
        filename = filename,
        url = url,
        digest = digest,
        requirement = requirement,
        file = file,
    )

def lock_entry(
        *,
        name,
        version,
        target_platforms,
        index_url = "",
        extras = [],
        wheels = [],
        local_wheels = [],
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
        local_wheels: {type}`list[struct]` the {obj}`lock_dist` local wheels,
            which are preferred over the `wheels`.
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
        local_wheels = local_wheels,
        sdist = sdist,
        direct_requirement = direct_requirement,
    )

# The file names of the lock files by their format, see `lock_format`.
LOCK_FILE_NAMES = ["uv.lock", "pylock.toml", "pylock.<name>.toml"]

def lock_local_wheels(labels):
    """Group the local wheels by the normalized package name.

    Args:
        labels: {type}`list[Label]` the local wheels.

    Returns:
        {type}`dict[str, list[struct]]` the wheels of each package, see the
        fields below.
    """
    ret = {}
    for label in labels:
        # The label may be in a subdirectory of the package.
        _, _, filename = label.name.rpartition("/")
        parsed = parse_whl_name(filename)
        ret.setdefault(normalize_name(parsed.distribution), []).append(struct(
            # str: the version in the file name of the wheel.
            version = parsed.version,
            # struct: the `lock_dist` of the wheel.
            dist = lock_dist(
                filename = filename,
                url = "",
                digest = "",
                file = str(label),
            ),
        ))
    return ret

def lock_local_wheels_of(local_wheels, name, version, used):
    """Get the local wheels of a locked package version.

    Args:
        local_wheels: {type}`dict[str, list[struct]]` from
            {obj}`lock_local_wheels`.
        name: {type}`str` the package name.
        version: {type}`str` the locked version.
        used: {type}`dict[str, None]` the labels of the used local wheels,
            which is updated.

    Returns:
        {type}`list[struct]` the {obj}`lock_dist` of the wheels.
    """
    ret = []
    for whl in local_wheels.get(normalize_name(name), []):
        if version_eq(whl.version, version):
            used[whl.dist.file] = None
            ret.append(whl.dist)
    return ret

def lock_check_local_wheels(local_wheels, used, *, _fail = fail):
    """Fail if a local wheel matches no locked package version.

    Args:
        local_wheels: {type}`dict[str, list[struct]]` from
            {obj}`lock_local_wheels`.
        used: {type}`dict[str, None]` the labels of the used local wheels.
        _fail: {type}`callable` the function to call on errors, for tests.

    Returns:
        {type}`bool` whether all of the local wheels are used.
    """
    for whls in local_wheels.values():
        for whl in whls:
            if whl.dist.file not in used:
                _fail("The local wheel '{}' does not match the version of any package in the lock file".format(whl.dist.file))
                return False
    return True

def lock_vcs_requirement(*, kind, url, revision, subdirectory = ""):
    """Get the pip direct reference of a VCS source.

    Args:
        kind: {type}`str` the VCS, e.g. `git`.
        url: {type}`str` the URL of the repository, with or without the
            `<kind>+` prefix.
        revision: {type}`str` the commit to check out.
        subdirectory: {type}`str` the directory of the project in the
            repository, empty for the root.

    Returns:
        {type}`str` the direct reference, e.g. `git+https://...@<commit>`.
    """
    if not url.startswith(kind + "+"):
        url = "{}+{}".format(kind, url)
    requirement = "{}@{}".format(url, revision)
    if subdirectory:
        requirement += "#subdirectory={}".format(subdirectory)
    return requirement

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

def lock_find_files(ctx, entries, *, get_index_urls, lock_name, index_urls = {}, _fail = fail):
    """Find the locked files without a URL on the Simple API index.

    The lock files such as `pdm.lock` and `poetry.lock` often record only the
    file names and the hashes of the files. Such files are looked up on the
    index pages of their packages (see
    {attr}`pip.parse.experimental_index_url`) by the file name, and the hash
    of the lock file has to match the one of the index if both use the same
    algorithm. Only the packages that are used on a platform are looked up.

    Args:
        ctx: {type}`module_ctx` the context to download the index pages with.
        entries: {type}`list[struct]` the {obj}`lock_entry` values, the
            files without a URL have an empty `url`.
        get_index_urls: {type}`callable | None` the function to get the
            files of the packages from the index, see `parse_requirements`.
            `None` if the Simple API is disabled.
        lock_name: {type}`str` the name of the lock file for the messages.
        index_urls: {type}`dict[str, str]` the index URL for the normalized
            package names that the lock file pins to an index, the other
            packages use the configured index.
        _fail: {type}`callable` the function to call on errors, for tests.

    Returns:
        {type}`list[struct] | None` the entries with the URLs, or `None` on
        errors.
    """
    wanted = {}
    for entry in entries:
        without_url = [d for d in _entry_dists(entry) if not d.url]
        if not entry.target_platforms or not without_url:
            continue
        name = normalize_name(entry.name)
        wanted.setdefault(index_urls.get(name, ""), {}).setdefault(name, {})[entry.version] = None
    if not wanted:
        return entries

    if not get_index_urls:
        names = []
        for index_names in wanted.values():
            names.extend(index_names)
        _fail("The {} has files without a URL, which are found on the index, but the index is not used because of 'simpleapi_skip = [\"*\"]': {}".format(
            lock_name,
            sorted(names),
        ))
        return None

    found = {}
    for index_url, names in sorted(wanted.items()):
        found.update(get_index_urls(
            ctx,
            {name: sorted(versions) for name, versions in names.items()},
            index_url = index_url or None,
        ))

    ret = []
    missing = []
    for entry in entries:
        name = normalize_name(entry.name)
        if not entry.target_platforms or name not in wanted.get(index_urls.get(name, ""), {}):
            ret.append(entry)
            continue

        index = found.get(name)
        on_index = {}
        if index:
            for dist in index.whls.values() + index.sdists.values():
                on_index[dist.filename] = dist

        wheels = [_find_file(d, on_index, missing) for d in entry.wheels]
        ret.append(lock_entry(
            name = entry.name,
            version = entry.version,
            target_platforms = entry.target_platforms,
            index_url = entry.index_url or (index.index_url if index else ""),
            extras = entry.extras,
            wheels = [d for d in wheels if d],
            local_wheels = entry.local_wheels,
            sdist = _find_file(entry.sdist, on_index, missing) if entry.sdist else None,
            direct_requirement = entry.direct_requirement,
        ))

    if missing:
        _fail("The {} files without a URL were not found with the same hash on the index, check 'experimental_index_url', 'experimental_index_url_overrides' and 'simpleapi_skip':\n    {}".format(
            lock_name,
            "\n    ".join(missing),
        ))
        return None

    return ret

def _entry_dists(entry):
    return entry.wheels + ([entry.sdist] if entry.sdist else [])

def _find_file(dist, on_index, missing):
    """Get the `dist` with the URL from the index, `None` if it is missing."""
    if dist.url:
        return dist

    found = on_index.get(dist.filename)
    algo, _, _ = dist.digest.partition(":")
    same_algo = algo and found and found.digest.startswith(algo + ":")
    if not found or (same_algo and found.digest != dist.digest):
        missing.append("{} ({})".format(dist.filename, dist.digest or "no hash"))
        return None

    return lock_dist(
        filename = dist.filename,
        url = found.url,
        digest = dist.digest or found.digest,
        requirement = dist.requirement,
    )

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
            for whls in [entry.local_wheels, entry.wheels]:
                if best_wheel or not whls:
                    continue
                best_wheel = select_whl(
                    whls = whls,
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
            key = src.dist.filename + src.dist.digest + src.dist.file
            src_to_plats.setdefault(key, struct(src = src, plats = [])).plats.append(p)

        for val in src_to_plats.values():
            src = val.src.dist
            fields = dict(
                distribution = name,
                extra_pip_args = extra_pip_args or [],
                requirement_line = val.src.requirement_line,
                target_platforms = sorted(val.plats),
                filename = src.filename,
                digest = src.digest,
                url = src.url,
                yanked = None,
            )
            if src.file:
                # Only the local wheels have it, so that the other sources
                # are the same as the ones from the requirements files.
                fields["whl_file"] = src.file
            info["resolved_srcs"].append(struct(**fields))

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
