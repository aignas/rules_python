"""Translate the pdm.lock files into the lock model, see `lock_model.bzl`."""

load("@pypackaging.bzl", "pypackaging")
load("//python/private:normalize_name.bzl", "normalize_name")
load(":lock_model.bzl", "lock_dep", "lock_dist", "lock_entry", "lock_select")
load(":pep508_evaluate.bzl", "evaluate")
load(":pep508_requirement.bzl", "requirement")

_VCS = ["git", "hg", "svn", "bzr"]

def pdm_lock_entries(
        pdm_lock,
        *,
        all_platforms,
        platforms,
        dependency_groups = None,
        logger,
        _fail = fail):
    """Translate the pdm.lock contents into the lock model.

    The `default` group of the lock file is selected unless the
    `dependency_groups` are configured. A package is used on the platforms where one of its
    `groups` is selected and its `marker` is true, which PDM records with
    the `inherit_metadata` lock strategy. The lock files without it can only
    be used with all of their groups and their packages are used on all
    platforms.

    The files without a `url` (the lock files without the `static_urls`
    strategy) are returned with an empty `url`, see {obj}`lock_find_files`.
    The VCS packages are built by pip from their URL and the local `path`
    packages are ignored.

    Args:
        pdm_lock: {type}`dict` The decoded pdm.lock contents.
        all_platforms: {type}`list[str]` The list of all platform names.
        platforms: {type}`dict[str, struct]` A dict of platform name to
            platform info (containing `.env` with PEP 508 marker environment).
        dependency_groups: {type}`list[str] | None` the
            {attr}`pip.configure.dependency_groups` of the hub, which select
            the groups of the lock file instead of its `default` group, see
            `lock_select`.
        logger: {type}`struct` A logger for diagnostic messages.
        _fail: {type}`callable` the function to call on errors, for tests.

    Returns:
        {type}`struct | None` the lock, see the fields below, or `None` on
        errors.
    """
    metadata = pdm_lock.get("metadata", {})
    lock_version = metadata.get("lock_version", "")
    if not lock_version.startswith("4."):
        _fail("Only the pdm.lock 'lock_version' 4.x is supported, got: '{}'".format(lock_version))
        return None

    # PDM writes the extras of the project as groups, so both of the kinds
    # select from the same names.
    groups = metadata.get("groups", ["default"])
    selected = lock_select(
        dependency_groups,
        available = {"group": groups, "optional": groups},
        default = {"group": [g for g in groups if g == "default"]},
        lock_name = "pdm.lock",
        _fail = _fail,
    )
    if selected == None:
        return None
    selected = {g: None for g in selected["group"] + selected["optional"]}

    has_groups = "inherit_metadata" in metadata.get("strategy", [])
    if not has_groups and sorted(selected) != sorted(groups):
        _fail("The pdm.lock does not record the groups of its packages, lock it again with 'pdm lock --strategy inherit_metadata' or select all of its groups with 'pip.configure(dependency_groups = [\"*\"])', it has: {}".format(groups))
        return None
    if not has_groups:
        logger.warn(lambda: "The pdm.lock does not record the groups and the markers of its packages, all of them are used on all platforms; lock it again with 'pdm lock --strategy inherit_metadata'")

    envs = _platform_envs(metadata.get("targets", []), all_platforms, platforms, logger)

    # PDM writes the extras of a package as another entry with the same
    # name and version, merge them into one.
    by_key = {}
    for pkg in pdm_lock.get("package", []):
        name = pkg["name"]
        version = pkg.get("version", "")
        if "path" in pkg:
            # A local project, e.g. the project that the lock file is for.
            logger.debug(lambda: "Ignoring the pdm.lock package '{}' from the path '{}'".format(name, pkg["path"]))
            continue

        key = (normalize_name(name), version)
        if key not in by_key:
            if not version:
                _fail("The pdm.lock package '{}' has no 'version'".format(name))
                return None
            source = _source(pkg, _fail = _fail)
            if source == None:
                return None
            by_key[key] = struct(
                name = name,
                version = version,
                source = source,
                target_platforms = {},
                dependencies = {},
            )
        merged = by_key[key]

        if not has_groups or [g for g in pkg.get("groups", []) if g in selected]:
            for p, env in envs.items():
                if not pkg.get("marker") or evaluate(pkg["marker"], env = env):
                    merged.target_platforms[p] = None

        for dep in _dependencies(pkg):
            merged.dependencies[dep] = None

    entries = []
    for merged in by_key.values():
        entries.append(lock_entry(
            name = merged.name,
            version = merged.version,
            target_platforms = [p for p in envs if p in merged.target_platforms],
            wheels = merged.source.wheels,
            sdist = merged.source.sdist,
            direct_requirement = merged.source.direct_requirement,
            dependencies = [
                lock_dep(name = name, extras = list(extras), marker = marker, extra = extra)
                for name, extras, marker, extra in merged.dependencies
            ],
        ))

    return struct(
        # list[struct]: the `lock_entry` values.
        entries = entries,
        # list[str]: the platforms that match the lock file.
        platforms = sorted(envs),
    )

def _platform_envs(targets, all_platforms, platforms, logger):
    """Get the marker environments of the platforms that the lock file supports.

    PDM 2.17+ (lock_version 4.5) records the `targets` that the lock file
    is for. Only their `requires_python` is checked.
    """
    envs = {}
    for p in all_platforms:
        env = dict(platforms[p].env)
        env.setdefault("extra", "")
        if targets and not [t for t in targets if _requires_python(t.get("requires_python"), env)]:
            logger.warn(lambda: "The pdm.lock 'targets' do not match the Python version {} of the '{}' platform, ignoring it".format(
                env.get("python_full_version"),
                p,
            ))
            continue
        envs[p] = env
    return envs

def _requires_python(specifiers, env):
    if not specifiers:
        return True
    return pypackaging.specifiers.set_contains(
        pypackaging.specifiers.parse_set(specifiers),
        env["python_full_version"],
    )

def _source(pkg, *, _fail):
    """Get the files or the direct reference of a package, `None` on errors."""
    name = pkg["name"]
    vcs = [v for v in _VCS if v in pkg]
    if vcs and not pkg.get("files"):
        vcs = vcs[0]
        if not pkg.get("revision"):
            _fail("The pdm.lock package '{}' from '{}' has no 'revision'".format(name, vcs))
            return None
        url = pkg[vcs]
        if not url.startswith(vcs + "+"):
            url = "{}+{}".format(vcs, url)
        requirement = "{}@{}".format(url, pkg["revision"])
        if pkg.get("subdirectory"):
            requirement += "#subdirectory={}".format(pkg["subdirectory"])
        return struct(wheels = [], sdist = None, direct_requirement = requirement)

    wheels = []
    sdist = None
    for file in pkg.get("files", []):
        dist = _dist(file)
        if dist.filename.endswith(".whl"):
            wheels.append(dist)
        elif not sdist:
            sdist = dist
    if not wheels and not sdist:
        _fail("The pdm.lock package '{}' has no 'files'".format(name))
        return None

    return struct(wheels = wheels, sdist = sdist, direct_requirement = "")

def _dist(file):
    """Get the `lock_dist` of a `files` item, the `url` is empty without `static_urls`."""
    url = file.get("url", "")
    filename = file.get("file")
    if not filename:
        path, _, _ = url.partition("#")
        path, _, _ = path.partition("?")
        _, _, filename = path.rpartition("/")
        filename = filename.replace("%2B", "+").replace("%2b", "+")
    return lock_dist(
        filename = filename,
        url = url,
        # PDM writes the hash as `<algo>:<hex digest>`.
        digest = file.get("hash", ""),
    )

def _dependencies(pkg):
    """Get the `(name, extras, marker, extra)` edges of a package entry.

    An entry with `extras` lists the dependencies of the extras and the
    package itself. PDM 2.17+ (lock_version 4.6) keeps the `extra` part of
    their markers, so that the edges of each extra are known. The older
    lock files do not have it and all of the edges belong to each extra of
    the entry.
    """
    name = normalize_name(pkg["name"])
    extras = [normalize_name(e) for e in pkg.get("extras", [])]
    edges = []
    for line in pkg.get("dependencies", []):
        dep = requirement(line)
        dep_name = normalize_name(dep.name)
        if not extras:
            edges.append((dep_name, tuple(dep.extras), dep.marker, ""))
            continue

        for extra in extras:
            marker = _extra_marker(dep.marker, extra)
            dep_extras = dep.extras
            if dep_name == name:
                # The edge from `pkg[extra]` to `pkg` is implied.
                dep_extras = [e for e in dep.extras if e != extra]
                if not dep_extras:
                    continue
            if marker != None:
                edges.append((dep_name, tuple(dep_extras), marker, extra))
    return edges

def _extra_marker(marker, extra):
    """Evaluate the `extra` part of a marker, `None` if it is false."""
    if "extra" not in marker:
        return marker
    left = pypackaging.markers.evaluate_partial(
        pypackaging.markers.parse(marker),
        {"extra": extra},
    )
    if left == True:
        return ""
    if left == False:
        return None
    return pypackaging.markers.to_string(left)
