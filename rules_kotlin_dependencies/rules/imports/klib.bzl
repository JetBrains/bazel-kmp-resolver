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
#   klib_import(klib, source_jar?, konan_target, deps)
#   klib_library(name, deps)
# with C-interop klibs as SEPARATE `klib_import(<name>_cinterop_<n>)`
# targets — a library's cinterops are its own link inputs, not automatic
# dependencies of the library's dependents.
# =============================================================================

KlibInfo = provider(
    doc = "An imported `.klib` library and its transitive `.klib` and source closures.",
    fields = {
        "klibs": "Direct `.klib` files of this target (`list[File]`; empty for a dependency-only library).",
        "transitive_klibs": "The `depset` of `.klib` files for this library and its transitive dependencies.",
        "source_jars": "Direct sources jars of this target (`list[File]`; empty when not fetched or for a dependency-only library).",
        "transitive_source_jars": "The `depset` of sources jars for this library and its transitive dependencies.",
        "target": "The Kotlin target the klib was compiled for (e.g. `ios_arm64`, `wasmjs`), or `None` when no dependency declares one.",
    },
)

def _transitive_klibs(direct, deps):
    return depset(
        direct,
        transitive = [dep[KlibInfo].transitive_klibs for dep in deps],
    )

def _transitive_source_jars(direct, deps):
    return depset(
        direct,
        transitive = [dep[KlibInfo].transitive_source_jars for dep in deps],
    )

def _resolve_target(declared, deps):
    """Validates that all dependencies match `declared` (when set) and agree on a single `target`."""
    resolved = declared
    for dep in deps:
        dep_target = dep[KlibInfo].target
        if dep_target == None:
            continue
        if resolved == None:
            resolved = dep_target
        elif dep_target != resolved:
            fail(
                "target mismatch: expected %r, but dependency %s has target %r" % (
                    resolved,
                    dep.label,
                    dep_target,
                ),
            )
    return resolved

def build_klib_info(direct_klibs, direct_source_jars, target, deps):
    """Builds a `KlibInfo` provider from direct files, declared target, and `KlibInfo` dependencies."""
    resolved_target = _resolve_target(target, deps)
    return KlibInfo(
        klibs = direct_klibs,
        transitive_klibs = _transitive_klibs(direct_klibs, deps),
        source_jars = direct_source_jars,
        transitive_source_jars = _transitive_source_jars(direct_source_jars, deps),
        target = resolved_target,
    )

# -----------------------------------------------------------------------------
# _klib_import_impl(ctx) — one `.klib` as files + KlibInfo. DefaultInfo
# carries the transitive `.klib` closure so building a klib target downloads
# everything it takes to link against it; sources ride along in KlibInfo and
# the `_source_jars` output group (matching rules_java).
# -----------------------------------------------------------------------------
def _klib_import_impl(ctx):
    direct_source_jars = [ctx.file.source_jar] if ctx.file.source_jar != None else []
    klib_info = build_klib_info(
        direct_klibs = [ctx.file.klib],
        direct_source_jars = direct_source_jars,
        target = ctx.attr.konan_target,
        deps = ctx.attr.deps,
    )
    return [
        DefaultInfo(files = klib_info.transitive_klibs),
        OutputGroupInfo(_source_jars = klib_info.transitive_source_jars),
        klib_info,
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
            providers = [KlibInfo],
            doc = "The library's compile and link dependencies.",
        ),
    },
    doc = "A prebuilt `.klib` and its transitive `.klib` files exposed through `KlibInfo`.",
)

# -----------------------------------------------------------------------------
# _klib_group_impl(ctx) — a dependency-only native library: carries no klib
# of its own, only dependency edges. Propagates `target` when its
# dependencies declare one and fails if dependencies disagree on target.
# -----------------------------------------------------------------------------
def _klib_group_impl(ctx):
    """A library of the target carrying no klib, only dependencies: it forwards them."""
    klib_info = build_klib_info(
        direct_klibs = [],
        direct_source_jars = [],
        target = None,
        deps = ctx.attr.deps,
    )
    return [
        DefaultInfo(files = klib_info.transitive_klibs),
        OutputGroupInfo(_source_jars = klib_info.transitive_source_jars),
        klib_info,
    ]

klib_library = rule(
    implementation = _klib_group_impl,
    attrs = {
        "deps": attr.label_list(
            providers = [KlibInfo],
            doc = "The library's compile and link dependencies.",
        ),
    },
    doc = "A dependency-only native library: no klib of its own, forwarding transitive `.klib` files.",
)
