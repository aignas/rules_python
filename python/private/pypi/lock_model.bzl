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
