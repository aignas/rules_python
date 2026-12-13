"""An aspect that fails the build on nested comprehensions in `.bzl` files.

It checks the sources of the `bzl_library` targets of this repository and is
enabled in `.bazelrc`. The `.bzl` files without a `bzl_library`, e.g. under
`tests/`, are checked by the pre-commit hook and CI with the same script.
"""

def _nested_comprehensions_aspect_impl(target, ctx):
    if ctx.rule.kind != "bzl_library" or target.label.repo_name:
        return []

    srcs = []
    for src in ctx.rule.files.srcs:
        if src.is_source and src.extension == "bzl" and not src.owner.repo_name:
            srcs.append(src)
    if not srcs:
        return []

    out = ctx.actions.declare_file(target.label.name + ".nested_comprehensions.ok")
    args = ctx.actions.args()
    args.add("--output", out)
    args.add_all(srcs)
    ctx.actions.run(
        executable = ctx.executable._linter,
        arguments = [args],
        inputs = srcs,
        outputs = [out],
        mnemonic = "NestedComprehensions",
        progress_message = "Checking %{label} for nested comprehensions",
    )

    # The validation output fails the build of the target if the check fails.
    return [OutputGroupInfo(_validation = depset([out]))]

nested_comprehensions_aspect = aspect(
    implementation = _nested_comprehensions_aspect_impl,
    doc = "Fails the build on nested comprehensions in the `bzl_library` sources.",
    attrs = {
        "_linter": attr.label(
            default = "//dev/lint:nested_comprehensions_bin",
            executable = True,
            cfg = "exec",
        ),
    },
)
