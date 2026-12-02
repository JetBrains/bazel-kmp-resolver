"""Default Android import rules, the instantiation target of the `android` platform hub repositories.

Deliberately minimal: `aar_import` exposes the `.aar` and its dependency tree as files and an
`AarInfo` provider, enough for classpath-style consumption and IDE indexing. Real Android builds
plug in rules_android's rules through the `android_import_bzl` label of the `kmp.install(...)` tag;
Android libraries publishing no `.aar` fall back to the JVM import rules.
"""

# =============================================================================
# TUTORIAL — rules/imports/android.bzl: a CUSTOM provider
#
# Unlike the JVM pair (jvm.bzl), Android has no standard provider to lean
# on here: Bazel 9 removed the built-in android rules, and this module
# deliberately does NOT depend on rules_android (the default pair must
# stay dependency-free; consumers with real Android builds swap this file
# via `android_import_bzl`). So this file defines its OWN provider —
# `AarInfo` — and the rules are minimal: expose files + dependency-tree
# metadata, enough for classpath consumption and IDE indexing. No
# resource merging, no manifest processing, no dexing: those live in the
# real toolchain a consumer plugs in.
#
# A `provider()` definition takes a doc and a FIELDS dict — the struct
# dependents read via `dep[AarInfo]`. Reading a provider OFF a target uses
# the `in` operator (`if AarInfo in dep`) and indexing (`dep[AarInfo]`),
# both shown below; `getattr(info, field)` reads a provider's field by
# COMPUTED name, since dot syntax only takes literals.
#
# THE MIXED-KIND TOLERANCE (see _transitive_ainfos): an android hub
# materializes THREE target kinds — aar_import, the jvm pair (jar-fallback
# libraries), and android_library redirects. Dependency lists mix them,
# and only aar_import/ android_library targets carry an AarInfo; the jvm
# targets carry a JavaInfo instead. The provider collection below simply
# SKIPS targets without the provider — `if AarInfo in dep` — so the same
# helper walks any dependency list. (The JVM rules rely on Bazel's own
# JavaInfo plumbing for their side, so no JavaInfo handling is needed
# here.)
#
# THE CONTRACT with the generated BUILD files (materialize.bzl):
#   aar_import(aar, source_jar?, deps, exported_deps)
#   android_library(name, deps, exported_deps)
# (the redirect carries no aar; its AarInfo says so with aar = None).
# =============================================================================

AarInfo = provider(
    doc = "An imported `.aar` Android library and its dependency tree.",
    fields = {
        "aar": "The `.aar` file of the library, None for a redirect to its dependencies.",
        "source_jar": "The sources jar of the library, when fetched.",
        "deps": "The `AarInfo`s of the library's runtime dependencies (depset).",
        "exported_deps": "The `AarInfo`s of the dependencies compile-visible to dependents (depset).",
    },
)

# The DefaultInfo.files of a dependency list, as one depset: the classic
# transitive-union helper — depset(transitive = [list of depsets]) nests
# the inputs instead of copying them (cheap sharing, dedup on traversal).
def _transitive_files(deps):
    return depset(transitive = [dep[DefaultInfo].files for dep in deps])

def _transitive_ainfos(deps, field):
    # Tolerates dependencies without `AarInfo` (e.g. a jar-fallback target of the JVM import rules).
    # Direct members: the deps' own AarInfos. Transitive members: the
    # matching field of those AarInfos — one depset level per graph hop,
    # so a 100-deep graph costs 100 nested depsets, not a flattened copy.
    return depset(
        [dep[AarInfo] for dep in deps if AarInfo in dep],
        transitive = [getattr(dep[AarInfo], field) for dep in deps if AarInfo in dep],
    )

# -----------------------------------------------------------------------------
# _aar_import_impl(ctx) — one `.aar` as files + AarInfo.
#
# DefaultInfo.files: the aar (and sources jar) plus every dependency's
# files transitively — so `bazel build` of an aar target downloads the
# whole tree. AarInfo: the metadata view for dependents — the aar file
# itself and the two depsets of dependency AarInfos.
# -----------------------------------------------------------------------------
def _aar_import_impl(ctx):
    files = [ctx.file.aar]
    if ctx.file.source_jar != None:
        files.append(ctx.file.source_jar)
    return [
        DefaultInfo(
            files = depset(files, transitive = [_transitive_files(ctx.attr.deps + ctx.attr.exported_deps)]),
        ),
        AarInfo(
            aar = ctx.file.aar,
            source_jar = ctx.file.source_jar,
            deps = _transitive_ainfos(ctx.attr.deps, "deps"),
            exported_deps = _transitive_ainfos(ctx.attr.exported_deps, "exported_deps"),
        ),
    ]

aar_import = rule(
    implementation = _aar_import_impl,
    attrs = {
        "aar": attr.label(
            mandatory = True,
            allow_single_file = [".aar"],
            doc = "The `.aar` of the library.",
        ),
        "source_jar": attr.label(
            allow_single_file = [".jar"],
            doc = "The sources jar of the library, when fetched.",
        ),
        "deps": attr.label_list(
            doc = "The library's runtime dependencies.",
        ),
        "exported_deps": attr.label_list(
            doc = "The dependencies compile-visible to the dependents of this library.",
        ),
    },
    doc = "A prebuilt `.aar` Android library, its files and dependency tree exposed through `AarInfo`.",
)

# -----------------------------------------------------------------------------
# _android_group_impl(ctx) — the REDIRECT: a library of the platform
# carrying no `.aar`, only dependency edges.
#
# The materialize.bzl "android_group" kind: JetBrains Compose's Android
# variants are the canonical case — they publish nothing themselves, they
# point at the AndroidX publications. This target stands in front of those
# dependencies: depending on the Compose target pulls the whole AndroidX
# subtree. AarInfo with aar = None keeps the provider shape uniform for
# consumers that walk the tree without caring which nodes carry artifacts.
# -----------------------------------------------------------------------------
def _android_group_impl(ctx):
    """A library of the platform carrying no `.aar`, only dependencies (e.g. JetBrains Compose's
    Android variants redirecting to the AndroidX publications)."""
    return [
        DefaultInfo(files = _transitive_files(ctx.attr.deps + ctx.attr.exported_deps)),
        AarInfo(
            aar = None,
            source_jar = None,
            deps = _transitive_ainfos(ctx.attr.deps, "deps"),
            exported_deps = _transitive_ainfos(ctx.attr.exported_deps, "exported_deps"),
        ),
    ]

android_library = rule(
    implementation = _android_group_impl,
    attrs = {
        "deps": attr.label_list(
            doc = "The library's runtime dependencies.",
        ),
        "exported_deps": attr.label_list(
            doc = "The dependencies compile-visible to the dependents of this library.",
        ),
    },
    doc = "A redirect to the library's dependencies: no `.aar` of its own, only dependencies.",
)
