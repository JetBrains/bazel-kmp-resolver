"""Default Kotlin/Native import rules, the instantiation target of the konan-target hub repositories.

Deliberately minimal: `klib_import` exposes the `.klib` and its transitive `.klib` files through
`DefaultInfo` and a `KlibInfo` provider. Real compilation and linking plug in rules_kotlin's
`kt_klib_import` through the `klib_import_bzl` label of the `kmp.install(...)` tag.
"""

# =============================================================================
# TUTORIAL — rules/imports/klib.bzl: the Kotlin/Native pair
#
# One `klib_import` per prebuilt `.klib` and per C-interop klib, one
# `klib_library` for dependency-only targets, and a `KlibInfo` provider
# carrying a flat `depset` of transitive `.klib` files. Deliberately minimal —
# no compilation, no linking — because linking a klib is the CONSUMING
# toolchain's job: the provider data (which klib, for which konan target,
# which transitive klibs) is what such a toolchain needs, and rules_kotlin's
# `kt_klib_import` slots in through the `klib_import_bzl` label with the same
# symbols.
#
# `konan_target` is the one attribute worth calling out: a klib is
# platform-SPECIFIC — the ios_arm64 klib cannot link into a macos_arm64
# binary. The manifest resolves each library once per konan target, and
# every hub repository passes its platform down to each import here, so
# the provider can prove the klib matches the target being linked.
# (Gradle lens: the same reason KGP's link task takes a
# KotlinNativeTarget, not just a klib file.)
#
# THE CONTRACT with the generated BUILD files (materialize.bzl):
#   klib_import(klib, source_jar?, konan_target, deps, exported_deps)
#   klib_library(name, deps, exported_deps)
# with C-interop klibs as SEPARATE `klib_import(<name>_cinterop_<n>)`
# targets — a library's cinterops are its own link inputs, not automatic
# dependencies of the library's dependents.
# =============================================================================

KlibInfo = provider(
    doc = "An imported `.klib` Kotlin/Native library and its transitive `.klib` files.",
    fields = {
        "klib": "The `.klib` file of the library, or `None` for a dependency-only `klib_library`.",
        "source_jar": "The sources jar of the library, when fetched.",
        "konan_target": "The Kotlin/Native target the klib was compiled for, e.g. `ios_arm64`, or `None` for `klib_library`.",
        "transitive_klibs": "The `depset` of `.klib` files for this library and its transitive dependencies.",
    },
)

def _transitive_files(deps):
    return depset(transitive = [dep[DefaultInfo].files for dep in deps])

# Direct + transitive `.klib` files, skipping dependencies without `KlibInfo`
# — a native hub mixes `klib_import` with `klib_library` only, but a
# swapped-in import rule from a consumer may introduce other kinds; tolerance
# costs nothing.
def _transitive_klibs(direct, deps):
    return depset(
        direct,
        transitive = [dep[KlibInfo].transitive_klibs for dep in deps if KlibInfo in dep],
    )

# -----------------------------------------------------------------------------
# _klib_import_impl(ctx) — one `.klib` as files + KlibInfo. DefaultInfo
# carries the klib (and sources jar) plus the dependency tree's files, so
# building a klib target downloads everything it takes to link against it.
# -----------------------------------------------------------------------------
def _klib_import_impl(ctx):
    files = [ctx.file.klib]
    if ctx.file.source_jar != None:
        files.append(ctx.file.source_jar)
    all_deps = ctx.attr.deps + ctx.attr.exported_deps
    return [
        DefaultInfo(
            files = depset(files, transitive = [_transitive_files(all_deps)]),
        ),
        KlibInfo(
            klib = ctx.file.klib,
            source_jar = ctx.file.source_jar,
            konan_target = ctx.attr.konan_target,
            transitive_klibs = _transitive_klibs([ctx.file.klib], all_deps),
        ),
    ]

klib_import = rule(
    implementation = _klib_import_impl,
    attrs = {
        "klib": attr.label(
            mandatory = True,
            allow_single_file = [".klib"],
            doc = "The `.klib` of the library, compiled for [konan_target].",
        ),
        "source_jar": attr.label(
            allow_single_file = [".jar"],
            doc = "The sources jar of the library, when fetched.",
        ),
        "konan_target": attr.string(
            mandatory = True,
            doc = "The Kotlin/Native target the klib was compiled for, e.g. `ios_arm64`.",
        ),
        "deps": attr.label_list(
            doc = "The library's link dependencies.",
        ),
        "exported_deps": attr.label_list(
            doc = "The dependencies compile-visible to the dependents of this library.",
        ),
    },
    doc = "A prebuilt `.klib` and its transitive `.klib` files exposed through `KlibInfo`.",
)

# -----------------------------------------------------------------------------
# _klib_group_impl(ctx) — a dependency-only native library: carries no klib
# for this konan target, only dependency edges. konan_target = None in
# the provider: it has nothing platform-specific of its own.
# -----------------------------------------------------------------------------
def _klib_group_impl(ctx):
    """A library of the target carrying no klib, only dependencies: it forwards them."""
    all_deps = ctx.attr.deps + ctx.attr.exported_deps
    return [
        DefaultInfo(files = _transitive_files(all_deps)),
        KlibInfo(
            klib = None,
            source_jar = None,
            konan_target = None,
            transitive_klibs = _transitive_klibs([], all_deps),
        ),
    ]

klib_library = rule(
    implementation = _klib_group_impl,
    attrs = {
        "deps": attr.label_list(
            doc = "The library's link dependencies.",
        ),
        "exported_deps": attr.label_list(
            doc = "The dependencies compile-visible to the dependents of this library.",
        ),
    },
    doc = "A dependency-only native library: no klib of its own, forwarding transitive `.klib` files.",
)
