"""The `_variants` package of a hub that selects the uv `conflicts` items.

The flags have the names and the meaning of the `rules_pycross` flags, see
https://github.com/jvolkman/rules_pycross/blob/v2.3.0/README.md#uv-conflicts-and-variants.
The hub has the packages of a number of variants, each is a selection of the
conflict items, and the resolver returns the variant that the flags select.
"""

load("@bazel_skylib//rules:common_settings.bzl", "BuildSettingInfo", "bool_flag", "string_flag")
load("//python/private:common_labels.bzl", "labels")
load("//python/private:text_util.bzl", "render")

_RESOLVED = "_resolved"
_VARIANT_PREFIX = "_variant_"
_ITEM_PREFIX = "_item_"

def _split_tokens(value):
    return [t.strip() for t in value.split(",") if t.strip()]

def _variant_resolver_impl(ctx):
    venv = ctx.attr._venv[BuildSettingInfo].value
    if venv in ctx.attr.venvs:
        # A venv that is set e.g. by the `config_settings` of a target wins
        # over the flags.
        return [config_common.FeatureFlagInfo(value = ctx.attr.venvs[venv])]

    prefix = "@{}//_variants".format(ctx.attr.hub)
    flags = ctx.attr.flags

    # list[tuple[str, list[str]]]: the flag as it is set and its items.
    active = []
    for target, flag in ctx.attr.bool_flags.items():
        if target[BuildSettingInfo].value:
            active.append(("{}:{}".format(prefix, flag), flags[flag]))
    for token in _split_tokens(ctx.attr.string_flag[BuildSettingInfo].value):
        if token not in flags:
            fail("{} selects unknown variant '{}' (expected one of: {})".format(
                prefix,
                token,
                ", ".join(sorted(flags)),
            ))
        active.append(("{}={}".format(prefix, token), flags[token]))

    explicit = {}
    rivals = {}
    for conflict_set in ctx.attr.sets:
        items = conflict_set.split(",")
        enabled = []
        enabled_by = []
        for display, names in active:
            found = [name for name in names if name in items]
            if not found:
                continue
            if display not in enabled_by:
                enabled_by.append(display)
            for name in found:
                if name not in enabled:
                    enabled.append(name)
        if len(enabled) > 1:
            detail = ""
            if len(enabled_by) == 1:
                detail = " (enabling {})".format(" and ".join(enabled))
            fail(
                "Conflicting variants are active simultaneously: {}{}. ".format(
                    " and ".join(["--" + f for f in enabled_by]),
                    detail,
                ) + "Only one variant from each conflict set may be enabled at a time.",
            )
        for name in enabled:
            explicit[name] = None
        for name in items:
            rivals.setdefault(name, {}).update({other: None for other in items if other != name})

    # The defaults apply to the sets without an enabled item, unless they
    # conflict with an enabled item.
    selection = dict(explicit)
    for name in ctx.attr.defaults:
        excluded = False
        for enabled in explicit:
            if name in rivals.get(enabled, {}):
                excluded = True
                break
        if not excluded:
            selection[name] = None

    key = sorted(selection)
    for variant, items in ctx.attr.variants.items():
        if sorted(items) == key:
            return [config_common.FeatureFlagInfo(value = variant)]

    fail((
        "The uv conflicts items {items} of the hub '{hub}' are not one of the " +
        "variants of the hub. Declare a venv with them and select it instead " +
        "of the {prefix} flags:\n" +
        "    pip.configure(hub_name = \"{hub}\", venv = \"<name>\", " +
        "dependency_groups = [...])\n" +
        "    --{venv_flag}=<name>"
    ).format(
        items = ", ".join(key),
        hub = ctx.attr.hub,
        prefix = prefix,
        venv_flag = labels.VENV,
    ))

variant_resolver = rule(
    implementation = _variant_resolver_impl,
    attrs = {
        "bool_flags": attr.label_keyed_string_dict(
            providers = [BuildSettingInfo],
            doc = "The bool flags mapped to their names.",
        ),
        "defaults": attr.string_list(
            doc = "The items that are enabled by default.",
        ),
        "flags": attr.string_list_dict(
            mandatory = True,
            doc = "The flag names mapped to the items that they enable.",
        ),
        "hub": attr.string(
            mandatory = True,
            doc = "The name of the hub, for the error messages.",
        ),
        "sets": attr.string_list(
            mandatory = True,
            doc = "The comma separated items of each conflict set.",
        ),
        "string_flag": attr.label(
            mandatory = True,
            providers = [BuildSettingInfo],
            doc = "The comma separated flag names that are enabled.",
        ),
        "variants": attr.string_list_dict(
            mandatory = True,
            doc = "The variants of the hub mapped to their items.",
        ),
        "venvs": attr.string_dict(
            doc = "The `pip.configure` venvs of the hub mapped to their variants.",
        ),
        "_venv": attr.label(
            default = labels.VENV,
            providers = [BuildSettingInfo],
        ),
    },
    doc = """
Return the variant of the hub that the `_variants` flags and the venv select
as `FeatureFlagInfo`.
""",
)

def _variant_item_setting_impl(ctx):
    variant = ctx.attr.resolver[config_common.FeatureFlagInfo].value
    return [config_common.FeatureFlagInfo(
        value = "true" if variant in ctx.attr.variants else "false",
    )]

variant_item_setting = rule(
    implementation = _variant_item_setting_impl,
    attrs = {
        "resolver": attr.label(
            mandatory = True,
            doc = "The {obj}`variant_resolver`.",
        ),
        "variants": attr.string_list(
            doc = "The variants that have the items of the flag enabled.",
        ),
    },
    doc = "Whether one of the items of a flag is enabled, `true` or `false`.",
)

def variant_targets(flags):
    """Return the public targets of the `_variants` package.

    Args:
        flags: {type}`dict[str, list[str]]` the flags and their items.

    Returns:
        {type}`list[str]` the names of the targets.
    """
    ret = ["_variants"]
    for flag in sorted(flags):
        ret.append(flag)
        ret.append("is_" + flag)
    return ret

def variant_config_setting(variant):
    """Return the label of the config setting of a variant in the hub.

    Args:
        variant: {type}`str` the name of the variant.

    Returns:
        {type}`str` the label.
    """
    return "//_variants:{}{}".format(_VARIANT_PREFIX, variant)

def variants_package(*, name, hub, sets, flags, variants, defaults = [], venvs = {}):
    """Create the targets of the `_variants` package of a hub.

    Args:
        name: {type}`str` the name of the string flag, `_variants`.
        hub: {type}`str` the name of the hub.
        sets: {type}`list[str]` the comma separated items of each set.
        flags: {type}`dict[str, list[str]]` the flags and their items.
        variants: {type}`dict[str, list[str]]` the variants and their items.
        defaults: {type}`list[str]` the items that are enabled by default.
        venvs: {type}`dict[str, str]` the venvs and their variants.
    """
    string_flag(
        name = name,
        build_setting_default = "",
        visibility = ["//visibility:public"],
    )
    for flag in sorted(flags):
        bool_flag(
            name = flag,
            build_setting_default = False,
            visibility = ["//visibility:public"],
        )

    variant_resolver(
        name = _RESOLVED,
        bool_flags = {":" + flag: flag for flag in sorted(flags)},
        defaults = defaults,
        flags = flags,
        hub = hub,
        sets = sets,
        string_flag = ":" + name,
        variants = variants,
        venvs = venvs,
        visibility = ["//visibility:private"],
    )
    for variant in sorted(variants):
        native.config_setting(
            name = _VARIANT_PREFIX + variant,
            flag_values = {":" + _RESOLVED: variant},
            visibility = ["//:__subpackages__"],
        )

    for flag, items in sorted(flags.items()):
        flag_variants = []
        for variant, enabled in sorted(variants.items()):
            for item in items:
                if item in enabled:
                    flag_variants.append(variant)
                    break
        variant_item_setting(
            name = _ITEM_PREFIX + flag,
            resolver = ":" + _RESOLVED,
            variants = flag_variants,
            visibility = ["//visibility:private"],
        )
        native.config_setting(
            name = "is_" + flag,
            flag_values = {":" + _ITEM_PREFIX + flag: "true"},
            visibility = ["//visibility:public"],
        )

def render_variants_package(*, hub, sets, flags, variants, defaults, venvs):
    """Render the files of the `_variants` package of a hub.

    Args:
        hub: {type}`str` the name of the hub.
        sets: {type}`list[str]` the comma separated items of each set.
        flags: {type}`dict[str, list[str]]` the flags and their items.
        variants: {type}`dict[str, list[str]]` the variants and their items.
        defaults: {type}`list[str]` the items that are enabled by default.
        venvs: {type}`dict[str, str]` the venvs and their variants.

    Returns:
        {type}`dict[str, str]` the file paths and their contents.
    """
    return {
        "_variants/BUILD.bazel": """\
load("@rules_python//python/private/pypi:variants.bzl", "variants_package")
load(":variants.bzl", "VARIANTS")

{}
""".format(render.call(
            "variants_package",
            name = repr("_variants"),
            hub = repr(hub),
            sets = render.list(sets),
            flags = render.dict(flags, value_repr = render.list),
            variants = "VARIANTS",
            defaults = render.list(defaults),
            venvs = render.dict(venvs),
        )),
        "_variants/variants.bzl": """\
\"\"\"The variants of the uv `conflicts` of the hub and their enabled items.\"\"\"

VARIANTS = {}
""".format(render.dict(
            {k: variants[k] for k in sorted(variants, key = int)},
            value_repr = render.list,
        )),
    }
