"""Default JVM import rules, the instantiation target of the `jvm` platform hub repositories.

`jvm_import` wraps a prebuilt jar (and its sources jar) in the standard `JavaInfo`; `jvm_library`
carries exported and runtime-only dependencies through `@rules_java`'s `java_library`. This supports
ordinary Java and Kotlin JVM consumers without a custom import rule. Swap both through the
`jvm_import_bzl` label of the `kmp.install(...)` tag when a build needs different JVM rules.
"""

# =============================================================================
# TUTORIAL — rules/imports/jvm.bzl: ANALYSIS-time rules, and providers
#
# Everything so far ran in module resolution (phases 0-1 of the file banner
# in extensions.bzl). These rules run in ANALYSIS: once per target, in
# process, results cached per build, and STRICTLY functional — no network,
# no clock, no environment; they compute PROVIDERS and nothing else.
#
# A Bazel `rule` = implementation function + attribute schema. The
# implementation receives a `ctx` and returns a list of PROVIDERS: typed
# structs that DEPENDENTS read. Two matter here:
#   * DefaultInfo — the standard provider every rule has; its `files` are
#     what `bazel build` materializes for the target and what dependents
#     see as the target's outputs. `depset` is Bazel's nested-set type —
#     a memory-efficient, deduplicating union for dependency graphs
#     (Gradle lens: a lazily-merged FileCollection).
#   * JavaInfo — the JVM ecosystem's STANDARD provider: what every JVM
#     rule (java_library, java_binary, and rules_java's friends) reads to
#     compute compile and runtime classpaths. Its two key jars:
#     `output_jar` — what runs; `compile_jar` — what dependents compile
#     against. Bazel normally derives the compile jar by stripping method
#     bodies (an "interface jar", like Gradle's class-path-abi
#     optimization); for a PREBUILT jar there is nothing to strip, so the
#     same jar serves both — the standard prebuilt-import pattern.
#
# WHY load from @rules_java: Bazel 9 removed JavaInfo and java_library
# from Starlark's predeclared symbols; they live in the rules_java module
# now (bazel_dep'd in MODULE.bazel).
#
# THE PLUGGABLE CONTRACT: the generated BUILD files (materialize.bzl)
# instantiate `jvm_import(jar, source_jar?)` and
# `jvm_library(name, exports, runtime_deps)` by these exact symbol names.
# A consumer replaces this whole FILE via the install tag's
# `jvm_import_bzl` label — their bzl must export the same symbols,
# accepting at least these attributes. That is the seam where a consumer
# plugs in real compilation.
#
# ctx syntax reminders used below: `ctx.file.jar` — the FILE of an
# allow_single_file label attr (the single file, not the target);
# `ctx.attr.x` — the TARGET of a plain label attr; `None` checks are how
# optional attrs are handled (no defaults needed).
# =============================================================================

load("@rules_java//java/common:java_info.bzl", "JavaInfo")
load("@rules_java//java:defs.bzl", _java_library = "java_library")

# -----------------------------------------------------------------------------
# _jvm_import_impl(ctx) — wrap one prebuilt jar as a JavaInfo.
#
# The rule's whole job: hand Bazel the standard JVM provider for the
# downloaded jar so that any JVM rule in the consumer's build — java_library
# compiling against it, java_binary packaging it — finds a well-formed
# provider with no knowledge that this came from Maven. The sources jar,
# when fetched, rides along inside the same JavaInfo (IDEs pick it up for
# browsing sources). DefaultInfo carries the raw files: `bazel build
# @kotlin_jvm//:...` then materializes the jar(s) even without any JVM
# consumer.
# -----------------------------------------------------------------------------
def _jvm_import_impl(ctx):
    jar = ctx.file.jar
    java_info = JavaInfo(output_jar = jar, compile_jar = jar)
    files = [jar]
    if ctx.file.source_jar != None:
        java_info = JavaInfo(output_jar = jar, compile_jar = jar, source_jar = ctx.file.source_jar)
        files.append(ctx.file.source_jar)
    return [
        java_info,
        DefaultInfo(files = depset(files)),
    ]

jvm_import = rule(
    implementation = _jvm_import_impl,
    attrs = {
        "jar": attr.label(
            mandatory = True,
            allow_single_file = [".jar"],
            doc = "The prebuilt jar of the library.",
        ),
        "source_jar": attr.label(
            allow_single_file = [".jar"],
            doc = "The sources jar of the library, when fetched.",
        ),
    },
    doc = """A prebuilt JVM library jar with its `JavaInfo`; the hub repositories wrap it in a
    `jvm_library` carrying the library's dependencies.""",
)

# -----------------------------------------------------------------------------
# jvm_library — not defined here at all: rules_java's `java_library`,
# re-exported under the contract's name (loaded as _java_library above to
# avoid the name collision, then bound).
#
# Why the WRAPPER pattern (materialize.bzl renders the import + this
# wrapper): `jvm_import` has exactly the attributes declared above — no
# `exports` — so dependency edges need a target that HAS them.
# java_library provides `exports` (Gradle lens: `api` — exported deps are
# compile-visible to CONSUMERS of the wrapper) and `runtime_deps` (Gradle
# lens: runtime-only). The generated BUILD files point every alias and
# every dependency edge at the wrapper, never at the import.
# -----------------------------------------------------------------------------
# `jvm_import` has no `exports`, hence the wrapper: `exportedDependencies` go to the wrapper's
# `exports`, `dependencies` to its `runtime_deps`.
jvm_library = _java_library
