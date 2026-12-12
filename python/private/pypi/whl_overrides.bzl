"""Parse the `pip.override` tags into the patches and the settings for each hub."""

load("//python/private:normalize_name.bzl", "normalize_name")
load(":parse_whl_name.bzl", "parse_whl_name")
load(":pep508_requirement.bzl", "requirement")

# The characters that are not a part of a `<name>` or a `<name>@<version>`,
# e.g. the ones of a requirement specifier.
_INVALID_PACKAGE_CHARS = "=<>!~ ;["

def _patch_args(patch_strip):
    return struct(
        # int: the number of the leading path segments to strip.
        patch_strip = patch_strip,
        # list[str]: the package versions to patch, `*` for all of them.
        versions = [],
        # list[str]: the wheel file names to patch.
        whls = [],
    )

def parse_whl_overrides(modules, *, _fail = fail):
    """Collect the `pip.override` tags of the root module.

    Args:
        modules: {type}`list[module]` the `module_ctx.modules`.
        _fail: {type}`callable` the function to call on errors, for tests.

    Returns:
        {type}`struct` the overrides, see the fields below.
    """
    files = {}
    packages = {}
    settings = {}
    build_modes = {}
    replacements = {}
    seen_files = {}
    seen_packages = {}
    for module in modules:
        for attr in module.tags.override:
            if not module.is_root:
                # Overrides are only supported in root modules. Silently
                # ignore the override:
                continue

            if bool(attr.file) == bool(attr.package):
                _fail("pip.override needs exactly one of 'file' or 'package', got: file = '{}', package = '{}'".format(attr.file, attr.package))
                continue

            if attr.file:
                _add_file_override(files, seen_files, attr, _fail = _fail)
            else:
                _add_package_override(packages, settings, build_modes, replacements, seen_packages, attr, _fail = _fail)

    return struct(
        # dict[str, dict[Label, struct]]: the patches by the normalized name
        # of the package, which apply to the wheel files in all of the hubs.
        files = files,
        # dict[str, dict[str, dict[Label, struct]]]: the patches by the hub
        # name (an empty string for all hubs) and the normalized name of the
        # package, which apply to the versions of the package.
        packages = packages,
        # dict[str, dict[str, struct]]: the settings by the hub name (an
        # empty string for all hubs) and the normalized name of the package,
        # with the `ignore_dependencies`, `extra_dependencies` and
        # `extra_tags` lists of strings.
        settings = settings,
        # dict[str, dict[str, str]]: the build modes by the hub name (an
        # empty string for all hubs) and the normalized name of the package
        # or `*` for all of the packages.
        build_modes = build_modes,
        # dict[str, dict[str, struct]]: the replacements by the hub name (an
        # empty string for all hubs) and the normalized name of the package,
        # with the `replace_with`, `replace_with_whl` and
        # `replace_with_dist_info` canonical labels as strings, empty if not
        # set.
        replacements = replacements,
    )

def _add_file_override(files, seen_files, attr, *, _fail):
    if attr.ignore_dependencies or attr.extra_dependencies or attr.tags or attr.build_mode or attr.replace_with:
        _fail("pip.override(file = '{}') only supports 'patches', use 'package' for the other settings".format(attr.file))
        return

    if not attr.patches:
        _fail("pip.override(file = '{}') needs 'patches'".format(attr.file))
        return

    if attr.hub_name:
        _fail("pip.override(file = '{}') applies to all hubs and does not support 'hub_name'".format(attr.file))
        return

    if not attr.file.endswith(".whl"):
        _fail("Only whl overrides are supported at this time")
        return

    if attr.file in seen_files:
        _fail("Duplicate module overrides for '{}'".format(attr.file))
        return
    seen_files[attr.file] = None

    whl_name = normalize_name(parse_whl_name(attr.file).distribution)
    for patch in attr.patches:
        patches = files.setdefault(whl_name, {})
        patches.setdefault(patch, _patch_args(attr.patch_strip)).whls.append(attr.file)

def _add_package_override(packages, settings, build_modes, replacements, seen_packages, attr, *, _fail):
    name, sep, version = attr.package.partition("@")
    has_invalid_chars = bool([
        c
        for c in _INVALID_PACKAGE_CHARS.elems()
        if c in attr.package
    ])
    if (sep and not version) or not name or has_invalid_chars or (name == "*" and version):
        _fail("pip.override(package = '{}') needs to be a package name or '<name>@<version>'".format(attr.package))
        return

    whl_name = normalize_name(name)
    key = (attr.hub_name, whl_name, version)
    if key in seen_packages:
        _fail("Duplicate module overrides for package '{}'{}".format(
            attr.package,
            " in hub '{}'".format(attr.hub_name) if attr.hub_name else "",
        ))
        return
    seen_packages[key] = None

    if attr.replace_with:
        if version or name == "*" or attr.patches or attr.build_mode or attr.ignore_dependencies:
            _fail("pip.override(package = '{}', replace_with = ...) needs a single package without a version and cannot have 'patches', 'build_mode' or 'ignore_dependencies'".format(attr.package))
            return
        replacements.setdefault(attr.hub_name, {})[whl_name] = struct(
            replace_with = str(attr.replace_with),
            replace_with_whl = str(attr.replace_with_whl) if attr.replace_with_whl else "",
            replace_with_dist_info = str(attr.replace_with_dist_info) if attr.replace_with_dist_info else "",
        )
    elif attr.replace_with_whl or attr.replace_with_dist_info:
        _fail("pip.override(package = '{}') needs 'replace_with' to set 'replace_with_whl' or 'replace_with_dist_info'".format(attr.package))
        return

    if name == "*" and (attr.patches or attr.ignore_dependencies or attr.extra_dependencies or attr.tags):
        _fail("pip.override(package = '*') only supports 'build_mode'")
        return

    if attr.build_mode:
        if version:
            _fail("pip.override(package = '{}') cannot set 'build_mode' for a single version".format(attr.package))
            return
        build_modes.setdefault(attr.hub_name, {})[whl_name] = attr.build_mode

    if attr.ignore_dependencies or attr.extra_dependencies or attr.tags:
        if version:
            _fail("pip.override(package = '{}') cannot set 'ignore_dependencies', 'extra_dependencies' or 'tags' for a single version".format(attr.package))
            return

        # Only the names are accepted, so that e.g. `bar[x]` does not
        # silently ignore nothing.
        bad = [
            dep
            for dep in attr.ignore_dependencies
            if requirement(dep).name_ != normalize_name(dep) or normalize_name(dep) == whl_name
        ]
        if bad:
            _fail("pip.override(package = '{}').ignore_dependencies needs the names of other packages, got: {}".format(attr.package, bad))
            return

        settings.setdefault(attr.hub_name, {})[whl_name] = struct(
            ignore_dependencies = attr.ignore_dependencies,
            extra_dependencies = attr.extra_dependencies,
            extra_tags = attr.tags,
        )
    elif not attr.patches and not attr.build_mode and not attr.replace_with:
        _fail("pip.override(package = '{}') does not set anything".format(attr.package))
        return

    hub_packages = packages.setdefault(attr.hub_name, {})
    if name == "*":
        # It matches all of the packages, only the hub needs to exist.
        return

    patches = hub_packages.setdefault(whl_name, {})
    for patch in attr.patches:
        args = patches.setdefault(patch, _patch_args(attr.patch_strip))
        if args.patch_strip != attr.patch_strip:
            _fail("The patch '{}' for package '{}' is used with different 'patch_strip' values, use a copy of the patch file".format(patch, attr.package))
            continue
        args.versions.append(version or "*")

def replacements_for_hub(overrides, hub_name):
    """Get the packages of a hub that are replaced by user targets.

    Args:
        overrides: {type}`struct` the result of {obj}`parse_whl_overrides`.
        hub_name: {type}`str` the name of the hub.

    Returns:
        {type}`dict[str, struct]` the replacement of each package name, the
        ones for the hub take precedence over the ones for all hubs.
    """
    return overrides.replacements.get("", {}) | overrides.replacements.get(hub_name, {})

def build_mode_for_hub(overrides, hub_name):
    """Get the build modes of the packages in a hub.

    A package uses the first of: the build mode of the package for the hub, of
    `*` for the hub, of the package for all hubs and of `*` for all hubs.

    Args:
        overrides: {type}`struct` the result of {obj}`parse_whl_overrides`.
        hub_name: {type}`str` the name of the hub.

    Returns:
        {type}`callable` that returns the build mode of a normalized package
        name or an empty string.
    """
    hub = overrides.build_modes.get(hub_name, {})
    all_hubs = overrides.build_modes.get("", {})
    return lambda name: hub.get(name) or hub.get("*") or all_hubs.get(name) or all_hubs.get("*") or ""

def package_settings_for_hub(overrides, hub_name):
    """Get the settings of the packages in a hub.

    The settings for the hub are added to the settings for all hubs.

    Args:
        overrides: {type}`struct` the result of {obj}`parse_whl_overrides`.
        hub_name: {type}`str` the name of the hub.

    Returns:
        {type}`dict[str, dict[str, list[str]]]` the `ignore_dependencies`,
        `extra_dependencies` and `extra_tags` args of the `whl_library` for
        each package name.
    """
    ret = {}
    for key in ["", hub_name]:
        for whl_name, setting in overrides.settings.get(key, {}).items():
            args = ret.setdefault(whl_name, {
                "extra_dependencies": [],
                "extra_tags": [],
                "ignore_dependencies": [],
            })
            _extend_unique(args["extra_dependencies"], setting.extra_dependencies)
            _extend_unique(args["extra_tags"], setting.extra_tags)
            _extend_unique(args["ignore_dependencies"], setting.ignore_dependencies)
    return ret

def _extend_unique(values, extra):
    for value in extra:
        if value not in values:
            values.append(value)

def whl_overrides_for_hub(overrides, hub_name, *, _fail = fail):
    """Get the patches of the packages in a hub.

    Args:
        overrides: {type}`struct` the result of {obj}`parse_whl_overrides`.
        hub_name: {type}`str` the name of the hub.
        _fail: {type}`callable` the function to call on errors, for tests.

    Returns:
        {type}`dict[str, dict[Label, struct]]` the patches for each package
        name with the `patch_strip` and the wheel file names (`whls`) and the
        versions (`versions`, `*` for all) that they apply to.
    """
    ret = {}
    for whl_name, patches in overrides.files.items():
        ret[whl_name] = dict(patches)

    for key in ["", hub_name]:
        for whl_name, patches in overrides.packages.get(key, {}).items():
            whl_patches = ret.setdefault(whl_name, {})
            for patch, args in patches.items():
                existing = whl_patches.get(patch)
                if not existing:
                    whl_patches[patch] = args
                    continue

                if existing.patch_strip != args.patch_strip:
                    _fail("The patch '{}' for package '{}' is used with different 'patch_strip' values, use a copy of the patch file".format(patch, whl_name))
                    continue

                merged = _patch_args(existing.patch_strip)
                merged.whls.extend(existing.whls)
                merged.versions.extend(existing.versions + args.versions)
                whl_patches[patch] = merged

    return ret

def encode_whl_patches(patches):
    """Encode the patches of a package for the `whl_patches` attribute.

    Args:
        patches: {type}`dict[Label, struct]` the patches of a package from
            {obj}`whl_overrides_for_hub`.

    Returns:
        {type}`dict[Label, str]` the patches and their JSON encoded args,
        without the empty `whls` and `versions`, so that the args of the wheel
        file overrides stay the same as before.
    """
    ret = {}
    for patch, args in patches.items():
        encoded = {"patch_strip": args.patch_strip}
        if args.versions:
            encoded["versions"] = args.versions
        if args.whls:
            encoded["whls"] = args.whls
        ret[patch] = json.encode(encoded)
    return ret

def unmatched_whl_overrides(overrides, hub_packages):
    """Find the package overrides that do not match any package.

    Args:
        overrides: {type}`struct` the result of {obj}`parse_whl_overrides`.
        hub_packages: {type}`dict[str, list[str]]` the normalized package names of
            each hub.

    Returns:
        {type}`list[str]` the error messages, empty if all overrides match.
    """
    errors = []
    for hub_name, packages in sorted(overrides.packages.items()):
        if hub_name and hub_name not in hub_packages:
            errors.append("pip.override(hub_name = '{}') refers to a hub that does not exist".format(hub_name))
            continue

        hubs = [hub_name] if hub_name else hub_packages.keys()
        for whl_name in sorted(packages):
            if not [h for h in hubs if whl_name in hub_packages[h]]:
                errors.append("pip.override(package = '{}') does not match any package{}".format(
                    whl_name,
                    " in hub '{}'".format(hub_name) if hub_name else "",
                ))

    for hub_name, packages in sorted(overrides.settings.items()):
        hubs = [hub_name] if hub_name else hub_packages.keys()
        for whl_name, setting in sorted(packages.items()):
            for h in hubs:
                if h not in hub_packages or whl_name not in hub_packages[h]:
                    continue
                errors.extend(_unknown_deps(
                    whl_name,
                    "ignore_dependencies",
                    setting.ignore_dependencies,
                    hub_name = h,
                    packages = hub_packages[h],
                ))
                errors.extend(_unknown_deps(
                    whl_name,
                    "extra_dependencies",
                    setting.extra_dependencies,
                    hub_name = h,
                    packages = hub_packages[h],
                ))

    return errors

def _unknown_deps(whl_name, field, values, *, hub_name, packages):
    return [
        "pip.override(package = '{}').{} refers to '{}', which is not in hub '{}'".format(
            whl_name,
            field,
            requirement(value).name_,
            hub_name,
        )
        for value in values
        if requirement(value).name_ not in packages
    ]
