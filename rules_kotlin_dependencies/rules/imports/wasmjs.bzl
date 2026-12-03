"""Default WasmJS import rules, the instantiation target of the `wasmjs` platform hub repositories.

Deliberately minimal: `wasmjs_import` exposes the `.klib` and its transitive `.klib` and source
closures through `KlibInfo`, and the NPM packages declared by its embedded `package.json` through
`NpmInfo` (with both `.klib` files and extracted NPM trees in `DefaultInfo`). Real compilation and
linking plug in a toolchain's import rules through the `wasmjs_import_bzl` label of the
`kmp.install(...)` tag.
"""

# =============================================================================
# TUTORIAL — rules/imports/wasmjs.bzl: klibs WITH an npm closure
#
# Same skeleton as klib.bzl: one `wasmjs_import` per prebuilt `.klib`, one
# `wasmjs_library` for dependency-only targets, sharing `KlibInfo` (with
# `target = "wasmjs"`) for `.klib` and source-jar propagation. The wasmjs
# story composes one orthogonal provider on top — `NpmInfo`:
# a wasmjs klib EMBEDS a package.json declaring its npm dependencies; the
# resolver resolved that closure (with hermetic npm — resolver.bzl), each
# package became an http_archive repository (repositories.bzl), and the
# generated BUILD file passes the package labels into the `npm_packages`
# attribute here:
#
#   wasmjs_import(
#       name = "...",
#       klib = "@kotlin...._http//file:file",
#       npm_packages = {"js-joda-time": "@kotlin.npm_js_joda_time_3_2_0_http//:package", ...},
#       deps = ...,
#   )
#
# THE NEW ATTR TYPE: `attr.string_keyed_label_dict` — a dict mapping
# STRINGS to LABELS. At analysis time it arrives as a dict of string →
# TARGET (already resolved): `ctx.attr.npm_packages.values()` yields the
# package TARGETS, each contributing its DefaultInfo.files (the extracted
# package tree) to this target's files — so building a wasmjs library
# materializes its npm closure too. `NpmInfo` carries the direct dict as
# `npm_packages` and the transitive closure as a `depset` of `(name, target)`
# tuples in `transitive_npm_packages`: a real toolchain linking wasm needs to
# know WHERE each package's files live (they must be placed next to the
# produced .mjs at load time), so the name→target pairing, not just a file
# union, is the useful shape.
#
# THE CONTRACT with the generated BUILD files (materialize.bzl):
#   wasmjs_import(klib, source_jar?, npm_packages, deps)
#   wasmjs_library(name, deps)
# =============================================================================

load(":klib.bzl", "KlibInfo", "build_klib_info")

NpmInfo = provider(
    doc = "Direct and transitive NPM package targets required by a library.",
    fields = {
        "npm_packages": "The direct NPM package targets the library links against (dict of package name to Target).",
        "transitive_npm_packages": "The `depset` of `(package_name, Target)` tuples for this library and its transitive dependencies.",
    },
)

def _transitive_files(deps):
    return depset(transitive = [dep[DefaultInfo].files for dep in deps])

def _transitive_npm_packages(direct, deps):
    return depset(
        direct,
        transitive = [dep[NpmInfo].transitive_npm_packages for dep in deps],
    )

# -----------------------------------------------------------------------------
# _wasmjs_import_impl(ctx) — one wasmjs klib as files + KlibInfo + NpmInfo.
#
# Three depsets flow into DefaultInfo.files: the klib itself, every npm
# package's extracted tree, and the dependency tree's files — building the
# target fetches everything the link will need; sources ride along in
# KlibInfo and the `_source_jars` output group (matching rules_java).
# -----------------------------------------------------------------------------
def _wasmjs_import_impl(ctx):
    direct_source_jars = [ctx.file.source_jar] if ctx.file.source_jar != None else []
    klib_info = build_klib_info(
        direct_klibs = [ctx.file.klib],
        direct_source_jars = direct_source_jars,
        target = "wasmjs",
        deps = ctx.attr.deps,
    )
    npm_package_files = depset(transitive = [
        package[DefaultInfo].files
        for package in ctx.attr.npm_packages.values()
    ])
    direct_npm_packages = [
        (name, ctx.attr.npm_packages[name])
        for name in sorted(ctx.attr.npm_packages)
    ]
    return [
        DefaultInfo(
            files = depset(
                klib_info.klibs,
                transitive = [
                    npm_package_files,
                    _transitive_files(ctx.attr.deps),
                ],
            ),
        ),
        OutputGroupInfo(_source_jars = klib_info.transitive_source_jars),
        klib_info,
        NpmInfo(
            npm_packages = ctx.attr.npm_packages,
            transitive_npm_packages = _transitive_npm_packages(direct_npm_packages, ctx.attr.deps),
        ),
    ]

wasmjs_import = rule(
    implementation = _wasmjs_import_impl,
    attrs = {
        "klib": attr.label(
            mandatory = True,
            allow_single_file = [".klib"],
            doc = "The `wasmjs` `.klib` of the library.",
        ),
        "source_jar": attr.label(
            allow_single_file = [".jar"],
            doc = "The sources jar of the library, when fetched.",
        ),
        "npm_packages": attr.string_keyed_label_dict(
            doc = "The NPM packages declared by the `package.json` embedded in the klib, keyed by package name.",
        ),
        "deps": attr.label_list(
            providers = [KlibInfo, NpmInfo],
            doc = "The library's compile and link dependencies.",
        ),
    },
    doc = "A prebuilt `wasmjs` klib and its NPM packages exposed through `KlibInfo` and `NpmInfo`.",
)

# -----------------------------------------------------------------------------
# _wasmjs_group_impl(ctx) — a dependency-only wasmjs library: no klib of its
# own, only dependency edges; npm_packages = {} keeps the provider shape uniform.
# -----------------------------------------------------------------------------
def _wasmjs_group_impl(ctx):
    """A library of the platform carrying no klib, only dependencies: it forwards them."""
    klib_info = build_klib_info(
        direct_klibs = [],
        direct_source_jars = [],
        target = "wasmjs",
        deps = ctx.attr.deps,
    )
    return [
        DefaultInfo(files = _transitive_files(ctx.attr.deps)),
        OutputGroupInfo(_source_jars = klib_info.transitive_source_jars),
        klib_info,
        NpmInfo(
            npm_packages = {},
            transitive_npm_packages = _transitive_npm_packages([], ctx.attr.deps),
        ),
    ]

wasmjs_library = rule(
    implementation = _wasmjs_group_impl,
    attrs = {
        "deps": attr.label_list(
            providers = [KlibInfo, NpmInfo],
            doc = "The library's compile and link dependencies.",
        ),
    },
    doc = "A dependency-only wasmjs library: no klib of its own, forwarding transitive `.klib` and NPM dependencies.",
)
