"""Translate the pylock.toml (PEP 751) files into the lock model, see `lock_model.bzl`."""

load("@pypackaging.bzl", "pypackaging")
load("//python/private:normalize_name.bzl", "normalize_name")
load(":hash.bzl", "hash")
load(":lock_model.bzl", "lock_dist", "lock_entry")
load(":pep508_evaluate.bzl", "evaluate")
load(":uv_lock.bzl", "local_wheels_by_name")
load(":version_eq.bzl", "version_eq")

def pylock_entries(
        pylock,
        *,
        all_platforms,
        platforms,
        select = [],
        local_wheels = [],
        logger,
        _fail = fail):
    """Translate the pylock.toml contents into the lock model.

    The `default-groups` of the lock file are selected, see `select` for the
    other groups and the extras. A package is used on the platforms where its
    `marker` is true; the dependency graph is not used, as the standard
    requires.

    Args:
        pylock: {type}`dict` The decoded pylock.toml contents.
        all_platforms: {type}`list[str]` The list of all platform names.
        platforms: {type}`dict[str, struct]` A dict of platform name to platform info
            (containing `.env` with PEP 508 marker environment).
        select: {type}`list[str]` the extras (`optional:<name>`) and the
            dependency groups (`group:<name>`) of the lock file to select in
            addition to its `default-groups`, see
            {attr}`pip.parse.pylock_select`.
        local_wheels: {type}`list[Label]` the local wheels to use instead of
            the locked wheels of the same package version.
        logger: {type}`struct` A logger for diagnostic messages.
        _fail: {type}`callable` the function to call on errors, for tests.

    Returns:
        {type}`struct | None` the lock, see the fields below, or `None` on
        errors.
    """
    lock_version = pylock.get("lock-version", "")
    if not lock_version.startswith("1."):
        _fail("Only the pylock.toml 'lock-version' 1.x is supported, got: '{}'".format(lock_version))
        return None
    if lock_version != "1.0":
        logger.warn(lambda: "The pylock.toml 'lock-version' {} is newer than the supported 1.0".format(lock_version))

    selection = _selection(pylock, select, _fail = _fail)
    if selection == None:
        return None

    envs = _platform_envs(
        pylock,
        all_platforms = all_platforms,
        platforms = platforms,
        selection = selection,
        logger = logger,
        _fail = _fail,
    )
    if envs == None:
        return None

    local_by_name = local_wheels_by_name(local_wheels)
    used_local_wheels = {}

    entries = []
    for pkg in pylock.get("packages", []):
        name = pkg["name"]
        version = pkg.get("version", "")
        for key in ["vcs", "archive", "directory"]:
            if key in pkg:
                _fail("The pylock.toml package '{}' has a '{}' source, which is not supported".format(name, key))
                return None
        if not version:
            _fail("The pylock.toml package '{}' has no 'version'".format(name))
            return None

        target_platforms = _target_platforms(pkg, envs, _fail = _fail)
        if target_platforms == None:
            return None

        local = [
            whl
            for whl in local_by_name.get(normalize_name(name), [])
            if version_eq(whl.version, version)
        ]
        for whl in local:
            used_local_wheels[whl.dist.file] = None

        sdist = pkg.get("sdist")
        wheels = pkg.get("wheels", [])
        if [d for d in wheels + ([sdist] if sdist else []) if "url" not in d]:
            logger.warn(lambda: "The pylock.toml package '{}' has files without a 'url', which are ignored, use the 'local_wheels' instead".format(name))

        index_url = ""
        if pkg.get("index"):
            index_url = "{}/{}".format(
                pkg["index"].rstrip("/"),
                normalize_name(name).replace("_", "-"),
            )
        entries.append(lock_entry(
            name = name,
            version = version,
            target_platforms = target_platforms,
            index_url = index_url,
            wheels = [_dist(wheel) for wheel in wheels if "url" in wheel],
            local_wheels = [whl.dist for whl in local],
            sdist = _dist(sdist) if sdist and "url" in sdist else None,
        ))

    for whls in local_by_name.values():
        for whl in whls:
            if whl.dist.file not in used_local_wheels:
                _fail("The local wheel '{}' does not match the version of any package in the lock file".format(whl.dist.file))
                return None

    return struct(
        # list[struct]: the `lock_entry` values.
        entries = entries,
        # list[str]: the platforms that match the lock file.
        platforms = sorted(envs),
    )

def _selection(pylock, select, *, _fail):
    """Get the extras and the dependency groups to install.

    Args:
        pylock: {type}`dict` The decoded pylock.toml contents.
        select: {type}`list[str]` see {attr}`pip.parse.pylock_select`.
        _fail: {type}`callable` the function to call on errors.

    Returns:
        {type}`struct | None` with the `extras` and the `dependency_groups`
        lists of names, or `None` on errors.
    """
    available = {
        "group": pylock.get("dependency-groups", []),
        "optional": pylock.get("extras", []),
    }
    selected = {
        # The groups that the installers select by default.
        "group": list(pylock.get("default-groups", [])),
        "optional": [],
    }
    for spec in select:
        if spec == "*":
            kinds = ["group", "optional"]
            name = "*"
        else:
            kind, _, name = spec.partition(":")
            kinds = [kind]
        if not name or [k for k in kinds if k not in available]:
            _fail("Expected 'group:<name>', 'optional:<name>', 'group:*', 'optional:*' or '*' in 'pylock_select', got: '{}'".format(spec))
            return None

        for kind in kinds:
            names = {normalize_name(n): n for n in available[kind]}
            if name == "*":
                wanted = names.values()
            elif normalize_name(name) in names:
                wanted = [names[normalize_name(name)]]
            else:
                _fail("The pylock.toml does not have '{}' from 'pylock_select', it has: {}".format(
                    spec,
                    sorted(["{}:{}".format(kind, n) for n in available[kind]]),
                ))
                return None

            for n in wanted:
                if n not in selected[kind]:
                    selected[kind].append(n)

    return struct(
        extras = selected["optional"],
        dependency_groups = selected["group"],
    )

def _platform_envs(pylock, *, all_platforms, platforms, selection, logger, _fail):
    """Get the marker environments of the platforms that the lock file supports.

    Args:
        pylock: {type}`dict` The decoded pylock.toml contents.
        all_platforms: {type}`list[str]` The list of all platform names.
        platforms: {type}`dict[str, struct]` the platform infos.
        selection: {type}`struct` the result of `_selection`.
        logger: {type}`struct` A logger for diagnostic messages.
        _fail: {type}`callable` the function to call on errors.

    Returns:
        {type}`dict[str, dict] | None` the env for each platform name, or
        `None` on errors.
    """
    requires_python = pylock.get("requires-python")
    environments = pylock.get("environments", [])
    envs = {}
    for p in all_platforms:
        env = dict(platforms[p].env)
        env.setdefault("extra", "")
        env["extras"] = selection.extras
        env["dependency_groups"] = selection.dependency_groups

        if requires_python and not _requires_python(requires_python, env):
            _fail("The pylock.toml 'requires-python = \"{}\"' does not match the Python version {} of the '{}' platform".format(
                requires_python,
                env.get("python_full_version"),
                p,
            ))
            return None

        if environments and not [m for m in environments if evaluate(m, env = env)]:
            logger.warn(lambda: "The pylock.toml 'environments' do not match the '{}' platform, ignoring it".format(p))
            continue

        envs[p] = env
    return envs

def _target_platforms(pkg, envs, *, _fail):
    """Get the platforms that a package is installed on, `None` on errors."""
    target_platforms = [
        p
        for p, env in envs.items()
        if not pkg.get("marker") or evaluate(pkg["marker"], env = env)
    ]
    requires_python = pkg.get("requires-python")
    for p in target_platforms if requires_python else []:
        if not _requires_python(requires_python, envs[p]):
            _fail("The pylock.toml package '{}' has 'requires-python = \"{}\"', which does not match the Python version {} of the '{}' platform".format(
                pkg["name"],
                requires_python,
                envs[p].get("python_full_version"),
                p,
            ))
            return None
    return target_platforms

def _requires_python(specifiers, env):
    """Check the Python version of an env against a specifier set, e.g. `>=3.9,<4`."""
    return pypackaging.specifiers.set_contains(
        pypackaging.specifiers.parse_set(specifiers),
        env["python_full_version"],
    )

def _dist(dist):
    url = dist["url"]
    path, _, _ = url.partition("#")
    path, _, _ = path.partition("?")
    _, _, filename = path.rpartition("/")
    return lock_dist(
        filename = dist.get("name") or filename.replace("%2B", "+").replace("%2b", "+"),
        url = url,
        digest = hash.preferred_digest([
            hash.digest(algo, hex_digest)
            for algo, hex_digest in dist.get("hashes", {}).items()
        ]),
    )
