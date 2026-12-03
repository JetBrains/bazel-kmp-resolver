"""Default WasmJS import rules, the instantiation target of the `wasmjs` platform hub repositories.

Deliberately minimal: `wasmjs_import` exposes the `.klib`, the NPM packages declared by the
`package.json` embedded in it, and its transitive `.klib` and NPM package closure through
`DefaultInfo` and a `WasmJsInfo` provider. Real compilation and linking plug in a toolchain's
import rules through the `wasmjs_import_bzl` label of the `kmp.install(...)` tag.
"""

# =============================================================================
# TUTORIAL — rules/imports/wasmjs.bzl: klibs WITH an npm closure
#
# Same skeleton as klib.bzl: one `wasmjs_import` per prebuilt `.klib`, one
# `wasmjs_library` for dependency-only targets, and a `WasmJsInfo` provider
# carrying flat transitive depsets. The wasmjs story adds one thing on top:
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
#       deps = ..., exported_deps = ...,
#   )
#
# THE NEW ATTR TYPE: `attr.string_keyed_label_dict` — a dict mapping
# STRINGS to LABELS. At analysis time it arrives as a dict of string →
# TARGET (already resolved): `ctx.attr.npm_packages.values()` yields the
# package TARGETS, each contributing its DefaultInfo.files (the extracted
# package tree) to this target's files — so building a wasmjs library
# materializes its npm closure too. The provider carries the direct dict as
# `npm_packages` and the transitive closure as a `depset` of `(name, target)`
# tuples in `transitive_npm_packages`: a real toolchain linking wasm needs to
# know WHERE each package's files live (they must be placed next to the
# produced .mjs at load time), so the name→target pairing, not just a file
# union, is the useful shape.
#
# THE CONTRACT with the generated BUILD files (materialize.bzl):
#   wasmjs_import(klib, source_jar?, npm_packages, deps, exported_deps)
#   wasmjs_library(name, deps, exported_deps)
# =============================================================================

WasmJsInfo = provider(
    doc = "An imported `wasmjs` klib, its NPM packages, and its transitive `.klib` and NPM closure.",
    fields = {
        "klib": "The `.klib` file of the library, or `None` for a dependency-only `wasmjs_library`.",
        "source_jar": "The sources jar of the library, when fetched.",
        "npm_packages": "The direct NPM package targets the klib links against (dict of package name to Target).",
        "transitive_klibs": "The `depset` of `.klib` files for this library and its transitive dependencies.",
        "transitive_npm_packages": "The `depset` of `(package_name, Target)` tuples for this library and its transitive dependencies.",
    },
)

def _transitive_files(deps):
    return depset(transitive = [dep[DefaultInfo].files for dep in deps])

def _transitive_klibs(direct, deps):
    return depset(
        direct,
        transitive = [dep[WasmJsInfo].transitive_klibs for dep in deps if WasmJsInfo in dep],
    )

def _transitive_npm_packages(direct, deps):
    return depset(
        direct,
        transitive = [dep[WasmJsInfo].transitive_npm_packages for dep in deps if WasmJsInfo in dep],
    )

# -----------------------------------------------------------------------------
# _wasmjs_import_impl(ctx) — one wasmjs klib as files + WasmJsInfo.
#
# Three depsets flow into DefaultInfo.files: the klib itself (and sources
# jar), every npm package's extracted tree, and the dependency tree's
# files — building the target fetches everything the link will need.
# -----------------------------------------------------------------------------
def _wasmjs_import_impl(ctx):
    files = [ctx.file.klib]
    if ctx.file.source_jar != None:
        files.append(ctx.file.source_jar)
    npm_package_files = depset(transitive = [
        package[DefaultInfo].files
        for package in ctx.attr.npm_packages.values()
    ])
    all_deps = ctx.attr.deps + ctx.attr.exported_deps
    direct_npm_packages = [
        (name, ctx.attr.npm_packages[name])
        for name in sorted(ctx.attr.npm_packages)
    ]
    return [
        DefaultInfo(
            files = depset(
                files,
                transitive = [
                    npm_package_files,
                    _transitive_files(all_deps),
                ],
            ),
        ),
        WasmJsInfo(
            klib = ctx.file.klib,
            source_jar = ctx.file.source_jar,
            npm_packages = ctx.attr.npm_packages,
            transitive_klibs = _transitive_klibs([ctx.file.klib], all_deps),
            transitive_npm_packages = _transitive_npm_packages(direct_npm_packages, all_deps),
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
            doc = "The library's link dependencies.",
        ),
        "exported_deps": attr.label_list(
            doc = "The dependencies compile-visible to the dependents of this library.",
        ),
    },
    doc = "A prebuilt `wasmjs` klib, its NPM packages, and its transitive `.klib` closure exposed through `WasmJsInfo`.",
)

# -----------------------------------------------------------------------------
# _wasmjs_group_impl(ctx) — a dependency-only wasmjs library: no klib of its
# own, only dependency edges; npm_packages = {} keeps the provider shape uniform.
# -----------------------------------------------------------------------------
def _wasmjs_group_impl(ctx):
    """A library of the platform carrying no klib, only dependencies: it forwards them."""
    all_deps = ctx.attr.deps + ctx.attr.exported_deps
    return [
        DefaultInfo(files = _transitive_files(all_deps)),
        WasmJsInfo(
            klib = None,
            source_jar = None,
            npm_packages = {},
            transitive_klibs = _transitive_klibs([], all_deps),
            transitive_npm_packages = _transitive_npm_packages([], all_deps),
        ),
    ]

wasmjs_library = rule(
    implementation = _wasmjs_group_impl,
    attrs = {
        "deps": attr.label_list(
            doc = "The library's link dependencies.",
        ),
        "exported_deps": attr.label_list(
            doc = "The dependencies compile-visible to the dependents of this library.",
        ),
    },
    doc = "A dependency-only wasmjs library: no klib of its own, forwarding transitive `.klib` and NPM dependencies.",
)
