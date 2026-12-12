"""Translate the poetry.lock files into the lock model, see `lock_model.bzl`."""

load("@pypackaging.bzl", "pypackaging")
load("//python/private:normalize_name.bzl", "normalize_name")
load(":lock_model.bzl", "lock_dep", "lock_dist", "lock_entry", "lock_select")
load(":pep508_evaluate.bzl", "evaluate")
load(":pep508_requirement.bzl", "requirement")

def poetry_lock_entries(
        poetry_lock,
        *,
        all_platforms,
        platforms,
        dependency_groups = None,
        logger,
        _fail = fail):
    """Translate the poetry.lock contents into the lock model.

    The `main` group of the lock file is selected unless the
    `dependency_groups` select the groups and the extras of the project. A package is used on the
    platforms where one of its `groups` is selected and the `markers` of
    that group are true; the markers of the optional packages name the
    extras of the project that need them.

    The files are returned with an empty `url`, see {obj}`lock_find_files`,
    and the `index_urls` of the packages from a `legacy` source are their
    source URLs. The `url` sources that are wheels are downloaded from their
    URL, the other `url` and the `git` sources are built by pip from their
    URL and the local `directory` and `file` sources are ignored.

    Args:
        poetry_lock: {type}`dict` The decoded poetry.lock contents.
        all_platforms: {type}`list[str]` The list of all platform names.
        platforms: {type}`dict[str, struct]` A dict of platform name to
            platform info (containing `.env` with PEP 508 marker environment).
        dependency_groups: {type}`list[str] | None` the
            {attr}`pip.configure.dependency_groups` of the hub, which select
            the groups and the extras instead of the `main` group, see
            `lock_select`.
        logger: {type}`struct` A logger for diagnostic messages.
        _fail: {type}`callable` the function to call on errors, for tests.

    Returns:
        {type}`struct | None` the lock, see the fields below, or `None` on
        errors.
    """
    metadata = poetry_lock.get("metadata", {})
    lock_version = metadata.get("lock-version", "")
    if not lock_version.startswith("2.") or lock_version == "2.0":
        _fail("Only the poetry.lock 'lock-version' 2.1 and newer 2.x versions are supported, got: '{}'; lock it again with Poetry 2".format(lock_version))
        return None

    packages = poetry_lock.get("package", [])
    groups = {}
    for pkg in packages:
        for g in pkg.get("groups", []):
            groups[g] = None
    selected = lock_select(
        dependency_groups,
        available = {
            "group": sorted(groups),
            "optional": sorted(poetry_lock.get("extras", {})),
        },
        default = {"group": [g for g in groups if g == "main"]},
        lock_name = "poetry.lock",
        _fail = _fail,
    )
    if selected == None:
        return None

    envs = {}
    python_versions = metadata.get("python-versions", "")
    for p in all_platforms:
        env = dict(platforms[p].env)
        if not _python_versions_contain(python_versions, env["python_full_version"]):
            _fail("The poetry.lock 'python-versions = \"{}\"' does not match the Python version {} of the '{}' platform".format(
                python_versions,
                env["python_full_version"],
                p,
            ))
            return None

        # The extras of the project that the markers may need.
        envs[p] = [env | {"extra": extra} for extra in [""] + selected["optional"]]

    entries = []
    index_urls = {}
    for pkg in packages:
        name = pkg["name"]
        source = pkg.get("source", {})
        if source.get("type") in ["directory", "file"]:
            # A local project, e.g. a path dependency of the project.
            logger.debug(lambda: "Ignoring the poetry.lock package '{}' from the {} '{}'".format(
                name,
                source["type"],
                source.get("url"),
            ))
            continue
        if not pkg.get("version"):
            _fail("The poetry.lock package '{}' has no 'version'".format(name))
            return None

        dists = _dists(pkg, _fail = _fail)
        if dists == None:
            return None
        if source.get("type") == "legacy":
            index_urls[normalize_name(name)] = source["url"]

        entries.append(lock_entry(
            name = name,
            version = pkg["version"],
            target_platforms = [
                p
                for p, extra_envs in envs.items()
                if _is_used(pkg, selected["group"], extra_envs)
            ],
            wheels = dists.wheels,
            sdist = dists.sdist,
            direct_requirement = dists.direct_requirement,
            dependencies = [
                lock_dep(name = dep_name, extras = list(extras), marker = marker, extra = extra)
                for dep_name, extras, marker, extra in _dependencies(pkg)
            ],
        ))

    return struct(
        # list[struct]: the `lock_entry` values.
        entries = entries,
        # list[str]: the platforms that match the lock file.
        platforms = sorted(envs),
        # dict[str, str]: the index URL of the packages from a `legacy`
        # source, see `lock_find_files`.
        index_urls = index_urls,
    )

def _is_used(pkg, selected_groups, extra_envs):
    """Check if a package is used in one of the envs of a platform.

    The `markers` are a string for all of the `groups` of the package or a
    table with the markers of some of the groups, the other groups have no
    marker.
    """
    markers = pkg.get("markers", "")
    for group in pkg.get("groups", []):
        if group not in selected_groups:
            continue
        marker = markers.get(group, "") if type(markers) == "dict" else markers
        if not marker:
            return True
        for env in extra_envs:
            if evaluate(marker, env = env):
                return True
    return False

def _dists(pkg, *, _fail):
    """Get the files or the direct reference of a package, `None` on errors."""
    name = pkg["name"]
    source = pkg.get("source", {})
    source_type = source.get("type", "")
    files = [
        # Poetry writes the hash as `<algo>:<hex digest>`.
        lock_dist(filename = f["file"], url = "", digest = f.get("hash", ""))
        for f in pkg.get("files", [])
    ]

    if source_type == "git":
        url = source.get("url", "")
        commit = source.get("resolved_reference") or source.get("reference")
        if not url or not commit:
            _fail("The poetry.lock package '{}' needs a 'git' source with a 'url' and a 'resolved_reference'".format(name))
            return None
        if not url.startswith("git+"):
            url = "git+" + url
        return struct(wheels = [], sdist = None, direct_requirement = _with_fragments(
            "{}@{}".format(url, commit),
            subdirectory = source.get("subdirectory"),
        ))

    if source_type == "url":
        url = source["url"]
        wheels = [lock_dist(filename = d.filename, url = url, digest = d.digest) for d in files if d.filename.endswith(".whl")]
        if wheels:
            return struct(wheels = wheels, sdist = None, direct_requirement = "")

        # Let pip build the archive from its URL with the hash, so that it
        # verifies the download.
        algo, _, hex_digest = files[0].digest.partition(":") if files else ("", "", "")
        return struct(wheels = [], sdist = None, direct_requirement = _with_fragments(
            url,
            hash = "{}={}".format(algo, hex_digest) if hex_digest else "",
            subdirectory = source.get("subdirectory"),
        ))

    if source_type not in ["", "legacy"]:
        _fail("The poetry.lock package '{}' has a '{}' source, which is not supported".format(name, source_type))
        return None
    if not files:
        _fail("The poetry.lock package '{}' has no 'files'".format(name))
        return None

    sdists = [d for d in files if not d.filename.endswith(".whl")]
    return struct(
        wheels = [d for d in files if d.filename.endswith(".whl")],
        sdist = sdists[0] if sdists else None,
        direct_requirement = "",
    )

def _with_fragments(url, hash = "", subdirectory = ""):
    fragments = [f for f in [hash, "subdirectory={}".format(subdirectory) if subdirectory else ""] if f]
    if not fragments:
        return url
    return "{}#{}".format(url, "&".join(fragments))

def _dependencies(pkg):
    """Get the `(name, extras, marker, extra)` edges of a package.

    The optional dependencies are listed in `dependencies` and again in the
    `extras` table, which says which extra needs them.
    """
    edges = []
    for dep_name, specs in pkg.get("dependencies", {}).items():
        for spec in specs if type(specs) == "list" else [specs]:
            if type(spec) == "string":
                edges.append((normalize_name(dep_name), (), "", ""))
            elif not spec.get("optional"):
                edges.append((
                    normalize_name(dep_name),
                    tuple([normalize_name(e) for e in spec.get("extras", [])]),
                    spec.get("markers", ""),
                    "",
                ))

    for extra, lines in pkg.get("extras", {}).items():
        for line in lines:
            # e.g. `Brotli (>=1.2) ; platform_python_implementation == "CPython"`
            dep = requirement(line)
            edges.append((
                normalize_name(dep.name),
                tuple(dep.extras),
                dep.marker,
                normalize_name(extra),
            ))
    return edges

def _python_versions_contain(constraint, version):
    """Check a Python version against the Poetry `python-versions` constraint.

    E.g. `>=3.9,<4`, `^3.9` or `>=3.8,<3.11 || >=3.12`.
    """
    for part in constraint.split("||"):
        specs = []
        for spec in part.split(","):
            spec = spec.strip().replace(" ", "")
            if not spec or spec == "*":
                continue
            if spec.startswith("^"):
                specs.extend(_caret(spec[1:]))
            elif spec.startswith("~") and not spec.startswith("~="):
                specs.extend(_tilde(spec[1:]))
            elif spec[0].isdigit():
                specs.append("==" + spec)
            else:
                specs.append(spec)
        if not specs or pypackaging.specifiers.set_contains(
            pypackaging.specifiers.parse_set(",".join(specs)),
            version,
        ):
            return True
    return False

def _release(version):
    parts = version.split(".")
    if [p for p in parts if not p.isdigit()]:
        return None
    return [int(p) for p in parts]

def _caret(version):
    """`^1.2.3` is `>=1.2.3,<2`, `^0.2.3` is `>=0.2.3,<0.3`."""
    release = _release(version)
    if not release:
        return [">=" + version]
    upper = []
    for i, part in enumerate(release):
        if part or i == len(release) - 1:
            upper = release[:i] + [part + 1]
            break
    return [">=" + version, "<" + ".".join([str(p) for p in upper])]

def _tilde(version):
    """`~1.2.3` is `>=1.2.3,<1.3`, `~1` is `>=1,<2`."""
    release = _release(version)
    if not release:
        return [">=" + version]
    upper = release[:2] if len(release) > 1 else release
    upper = upper[:-1] + [upper[-1] + 1]
    return [">=" + version, "<" + ".".join([str(p) for p in upper])]
