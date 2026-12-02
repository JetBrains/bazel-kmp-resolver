"""Materialization of a resolution into per-platform hub repositories, ported from
intellij-community's `fleet/build/rules/kmp.bzl` and extended to every platform of the resolver.

One `<install>_<platform>` repository per platform, with the same target names across platforms.
Each library becomes one target named after its platform-specific variant
(`io_ktor_ktor_client_core_jvm_3_6_0`) plus versionless aliases per umbrella and variant module
(`io_ktor_ktor_client_core`, `io_ktor_ktor_client_core_jvm`), so that consumers naming Maven modules
need no knowledge of the KMP umbrella or the resolved version. The instantiated rules are the
pluggable import rules of the `install` tag.
"""

# =============================================================================
# TUTORIAL — rules/materialize.bzl: resolution → generated BUILD files
#
# This is where the resolution becomes a BUILD. THE core Starlark concept
# here is `repository_rule`: a function that generates a whole REPOSITORY —
# a directory with a BUILD file — on demand. Bazel runs its implementation
# once per repository and caches the result, re-running only when the rule's
# inputs change. `kmp_deps_repository` below is a deliberately minimal one:
# it writes the BUILD file content handed to it as an attribute (the string
# computed by render_build_file). The intelligence is in COMPUTING that
# string, which is what this file does.
#
# Gradle lens: like code-generating one subproject per platform — except the
# subproject is fully cached by Bazel until the string changes, and its
# "build script" (the BUILD file) is ordinary declarative Bazel syntax.
#
# THE PIPELINE through this file:
#   materialize_resolution  decoded manifest + platform → a list of TARGET
#                           dicts + ALIAS dicts (plain data: no Bazel API
#                           involved, which is why tests/ can test it
#                           without any repository),
#   render_build_file       that data → the BUILD file text: load()
#                           statements, package(), one rule instantiation
#                           per target, alias() rules.
#
# THE DATA MODEL in between: a "target" is a dict with
#   coordinate      the KMP umbrella library coordinate (for comments)
#   variant_id      the platform-specific module actually published
#   name            the real target name: variant id, sanitized, versioned
#   kind            which import rule pair instantiates it (see below)
#   source_jar      the sources-jar label, or None (fetch_sources=False)
#   deps            `:<target>` labels of runtime dependencies
#   exported_deps   `:<target>` labels of compile-visible dependencies
#   and per kind: jar / aar / klib / konan_target / cinterops / npm_packages
#
# KINDS, per platform — a target with an artifact becomes an IMPORT rule,
# a target without one becomes a GROUP rule (a redirect; the variant only
# carries dependency edges — see manifest.bzl's redirects()):
#   jvm        jvm_import + jvm_library wrapper   (kind "jvm")
#   jvm        jvm_library group                   (kind "jvm_group")
#   android    aar_import, or the jvm pair when no .aar is published
#   android    android_library group               (kind "android_group")
#   konan      klib_import + one klib_import per C-interop klib
#   konan      klib_library group                  (kind "klib_group")
#   wasmjs     wasmjs_import carrying its npm_packages dict
#   wasmjs     wasmjs_library group                (kind "wasmjs_group")
#
# THE ALIAS SCHEME (the user-facing half): every target is reachable
# versionlessly — by its KMP umbrella module id and by its variant module
# id (`io_ktor_ktor_client_core`, `io_ktor_ktor_client_core_jvm`).
# Ambiguous aliases (two different targets claiming one versionless name)
# are DROPPED, never guessed; an alias colliding with a REAL target name
# fails — the resolver resolved something pathological and a silently
# shadowed target would be worse.
#
# DETERMINISM: everything iterates sorted, so the same resolution renders
# byte-identical BUILD files — a property Bazel's caching and readable
# lockfile diffs depend on.
# =============================================================================

load(":manifest.bzl", "aar", "class_path_jar", "cinterop_klibs", "klib", "libraries", "npm_packages", "platform_variant", "source_jar")
load(":naming.bzl", "build_target_name", "maven_module_id", "versionless_target_name")
load(":repositories.bzl", "artifact_label", "npm_label")

# -----------------------------------------------------------------------------
# deps_repository_name(install_name, platform) — the hub repository name,
# e.g. `kmp_deps_jvm`. This is the name consumers pass to `use_repo(kmp,
# ...)` and then reference as `@kmp_deps_jvm//:target`. One repository per
# install per platform, same target names in each.
# -----------------------------------------------------------------------------
def deps_repository_name(install_name, platform):
    """The hub repository of an install's platform, e.g. `kmp_deps_jvm`."""
    return "%s_%s" % (install_name, platform)

# -----------------------------------------------------------------------------
# kmp_deps_repository — the repository_rule writing one hub repository.
#
# A repository_rule = implementation + attribute schema. The implementation
# receives a `repository_ctx` (the repository-flavored context: can create
# files, examine the environment — here it just writes one file). The
# single attribute carries the PRE-RENDERED BUILD file content as a plain
# string. That is a deliberate design: everything interesting happens in
# pure functions above the repository_rule, unit-testable without any
# repository existing; the repository_rule is a dumb writer.
#
# When this runs: lazily — only when a build first needs a target in
# `@kmp_deps_jvm`; then cached until build_file_content changes (or the
# extension is re-evaluated).
# -----------------------------------------------------------------------------
def _kmp_deps_repository_impl(repository_ctx):
    repository_ctx.file("BUILD.bazel", repository_ctx.attr.build_file_content)

kmp_deps_repository = repository_rule(
    implementation = _kmp_deps_repository_impl,
    attrs = {
        "build_file_content": attr.string(
            mandatory = True,
            doc = "Generated BUILD file content.",
        ),
    },
)

# -----------------------------------------------------------------------------
# materialize_resolution(install_name, resolution, platform, fetch_sources) —
# one platform of one install, as target and alias dicts.
#
# THE WALK, in order:
#   1. Build the versionless name registry for this platform
#      (_library_target_names, _target_names_by_module) — the two maps that
#      resolve dependency EDGES to target names.
#   2. For every library (sorted — determinism), pick its variant for this
#      platform (platform_variant; None → the library is absent here, not
#      an error: a JVM-only library never appears in the ios_arm64 hub).
#   3. Skip duplicates: several libraries may resolve to the SAME
#      platform-specific variant — a substitution can map two umbrellas to
#      one module. The target is materialized once.
#   4. Build the target dict (_materialized_target) and collect aliases.
#
# [fetch_sources] only controls whether the source jar label is wired into
# the targets — it never changes the RESOLUTION (hence is not a fact-key
# input; see facts.bzl).
# -----------------------------------------------------------------------------
def materialize_resolution(install_name, resolution, platform, fetch_sources):
    """The targets and aliases of one install's platform, ready to render into a BUILD file."""
    resolution_libraries = libraries(resolution)
    target_names = _library_target_names(resolution_libraries, platform)
    target_names_by_module = _target_names_by_module(target_names)

    targets = []
    materialized_target_names = {}
    for library_id in sorted(resolution_libraries.keys()):
        library = resolution_libraries[library_id]
        variant = platform_variant(library, platform)
        if variant == None:
            continue

        # Several libraries may resolve to the same platform-specific module (e.g. through
        # substitutions): the target is materialized once.
        target_name = build_target_name(variant["variantId"])
        if target_name in materialized_target_names:
            continue
        materialized_target_names[target_name] = True

        targets.append(_materialized_target(
            install_name,
            library_id,
            variant,
            platform,
            fetch_sources,
            target_names,
            target_names_by_module,
        ))

    return struct(
        aliases = _library_aliases(targets),
        targets = targets,
    )

# -----------------------------------------------------------------------------
# _materialized_target(...) — one library's variant as a target dict.
#
# Kind selection per platform (see the file banner for the full kind table):
#   jvm     a ClasspathJar → "jvm" (the import + wrapper pair); no jar at
#           all → "jvm_group" (a redirect),
#   android an Aar → "aar"; no Aar but a ClasspathJar → "jvm" (the fallback:
#           an Android library with no resources publishes only a jar —
#           androidx.annotation does); neither → "android_group",
#   wasmjs  a Klib → "wasmjs" (with the npm_packages dict wired from its
#           npm artifacts), else "wasmjs_group",
#   konan   a Klib → "klib" (konan_target = the platform; C-interop klibs
#           listed for their own targets), else "klib_group".
#
# Artifact labels come from rules/repositories.bzl — they point INTO the
# artifact layer (`@<install>...._http//file:file`); dependency labels are
# resolved through the versionless name registry built by the caller.
# -----------------------------------------------------------------------------
def _materialized_target(install_name, library_id, variant, platform, fetch_sources, target_names, target_names_by_module):
    variant_source_jar = source_jar(variant)
    target = {
        "coordinate": library_id,
        "variant_id": variant["variantId"],
        "name": build_target_name(variant["variantId"]),
        "source_jar": artifact_label(install_name, variant_source_jar) if fetch_sources and variant_source_jar != None else None,
        "deps": _dependency_labels(library_id, variant, "dependencies", target_names, target_names_by_module),
        "exported_deps": _dependency_labels(library_id, variant, "exportedDependencies", target_names, target_names_by_module),
    }

    if platform == "jvm":
        jar = class_path_jar(variant)
        target["kind"] = "jvm" if jar != None else "jvm_group"
        target["jar"] = artifact_label(install_name, jar) if jar != None else None
    elif platform == "android":
        # An Android library publishes an `.aar`, or only a jar when it has no resources to package
        # (e.g. androidx.annotation); without either it redirects to its dependencies.
        android_aar = aar(variant)
        jar = class_path_jar(variant)
        if android_aar != None:
            target["kind"] = "aar"
            target["aar"] = artifact_label(install_name, android_aar)
        elif jar != None:
            target["kind"] = "jvm"
            target["jar"] = artifact_label(install_name, jar)
        else:
            target["kind"] = "android_group"
    elif platform == "wasmjs":
        target["kind"] = "wasmjs" if klib(variant) != None else "wasmjs_group"
        variant_klib = klib(variant)
        target["klib"] = artifact_label(install_name, variant_klib) if variant_klib != None else None
        # package name → the label of its http_archive repository. This is
        # what makes the wasmjs story work: the klib declares its npm
        # closure; the resolver resolved it; each package became a
        # repository; the import target now references them all.
        target["npm_packages"] = {
            package["name"]: npm_label(install_name, package)
            for package in npm_packages(variant)
        }
    else:
        # A konan target (`ios_arm64`, `macos_arm64`, ...): the variant's klibs, its C-interop klibs
        # each as their own target, or only dependencies when it redirects.
        variant_klib = klib(variant)
        target["kind"] = "klib" if variant_klib != None else "klib_group"
        target["klib"] = artifact_label(install_name, variant_klib) if variant_klib != None else None
        target["konan_target"] = platform
        target["cinterop_klibs"] = [
            artifact_label(install_name, cinterop)
            for cinterop in cinterop_klibs(variant)
        ]
    return target

# -----------------------------------------------------------------------------
# _library_target_names(resolution_libraries, platform) — the versionless
# name registry: library coordinate → name, variant coordinate → name.
#
# Every library present on THIS platform registers its versionless name
# twice — under its KMP umbrella coordinate (org.example:lib:1.0, the key
# of `libraries`) and under its variant coordinate (org.example:lib-jvm:
# 1.0) — because dependency edges may cite either form.
#
# A library may resolve to different versions per platform: two versions of
# the same module id in ONE resolution are a resolver bug (fail), but the
# SAME module id resolving differently on DIFFERENT platforms is normal —
# each platform's registry only sees its own platform's libraries, so the
# platforms never compete for a name.
# -----------------------------------------------------------------------------
def _library_target_names(resolution_libraries, platform):
    """Maps every library coordinate and variant coordinate of the platform to its versionless
    target name, for the resolution of `group:artifact` dependency edges."""
    target_names = {}
    used_names = {}
    for library_id in sorted(resolution_libraries.keys()):
        library = resolution_libraries[library_id]
        variant = platform_variant(library, platform)
        if variant == None:
            # A library may resolve to different versions on different platforms: only the libraries
            # of the platform at hand compete for a versionless target name.
            continue
        versionless_name = versionless_target_name(library_id)
        used_library = used_names.get(versionless_name)
        if used_library != None and used_library != library_id:
            fail("Resolver produced multiple libraries for versionless KMP target '%s': %s and %s" % (
                versionless_name,
                used_library,
                library_id,
            ))
        used_names[versionless_name] = library_id
        target_names[library_id] = versionless_name
        target_names[variant["variantId"]] = versionless_name
    return target_names

# -----------------------------------------------------------------------------
# _target_names_by_module(target_names) — the second resolution level:
# Maven MODULE id (`group:artifact`) → versionless target name.
#
# Why two levels: manifest dependency edges cite module ids
# (`group:artifact`); the registry above is keyed by full coordinates. This
# map collapses the coordinate keys to module ids so edges resolve. Two
# different targets claiming one module id would be a resolver bug — fail,
# naming both.
# -----------------------------------------------------------------------------
def _target_names_by_module(target_names):
    target_names_by_module = {}
    for coordinate in sorted(target_names.keys()):
        target_name = target_names[coordinate]
        module_id = maven_module_id(coordinate)
        existing = target_names_by_module.get(module_id)
        if existing != None and existing != target_name:
            fail("Multiple KMP targets found for Maven module '%s': %s and %s" % (
                module_id,
                existing,
                target_name,
            ))
        target_names_by_module[module_id] = target_name
    return target_names_by_module

# -----------------------------------------------------------------------------
# _library_aliases(targets) — the versionless alias dict.
#
# For each target, two candidate aliases: its umbrella module name and its
# variant module name, both versionless (naming.bzl's versionless_target_
# name). Three outcomes per candidate:
#   * equals the real target name → skip (nothing to alias),
#   * collides with a REAL target name (or another target's import name —
#     the jvm `<name>_import` rule also occupies its name) → fail: the
#     resolver produced something an alias would shadow,
#   * claimed by two DIFFERENT targets → the alias is ambiguous: dropped
#     (mapped to None), the real versioned names remain — never guess.
# -----------------------------------------------------------------------------
def _library_aliases(targets):
    """Versionless aliases per library umbrella module and per variant module. An ambiguous alias is
    dropped rather than guessed; one colliding with a real target name fails the resolution."""
    # The names already occupied by real generated rules.
    real_names = {}
    for target in targets:
        real_names[target["name"]] = True
        if target["kind"] == "jvm":
            real_names[_jvm_import_name(target["name"])] = True

    aliases = {}
    for target in targets:
        # Aliased by its own versionless name and its variant's (`io_ktor_ktor_client_core`,
        # `io_ktor_ktor_client_core_jvm`): consumers naming the Maven module need no knowledge of
        # the KMP umbrella.
        for alias_name in [versionless_target_name(target["coordinate"]), versionless_target_name(target["variant_id"])]:
            if alias_name == target["name"]:
                continue
            if alias_name in real_names:
                fail("Alias target name for %s collides with a real generated target: %s" % (
                    target["coordinate"],
                    alias_name,
                ))
            if alias_name in aliases:
                existing = aliases[alias_name]
                if existing != target["name"]:
                    # Second, different claimant: ambiguous, drop it.
                    aliases[alias_name] = None
                continue
            aliases[alias_name] = target["name"]

    # Ambiguous aliases (None) are filtered out here; sorted keys keep the
    # rendering deterministic.
    return [
        {
            "actual": ":%s" % aliases[name],
            "name": name,
        }
        for name in sorted(aliases.keys())
        if aliases[name] != None
    ]

# -----------------------------------------------------------------------------
# _dependency_labels(library_id, variant, field, target_names,
# target_names_by_module) — a variant's dependency edges as `:<target>`
# labels.
#
# Edge resolution, two levels: the edge as written (a coordinate, possibly
# versioned) in the registry; else its module id in the module registry.
# An edge resolving to NEITHER is a resolver bug — fail naming the edge.
# Duplicate edges collapse (a variant may cite the same dependency as both
# module id and coordinate); labels sort for determinism.
#
# Gradle lens for the two fields: `dependencies` are the library's
# implementation deps (runtime for consumers → rendered to runtime_deps /
# deps), `exportedDependencies` its api deps (compile-visible to consumers
# → rendered to exports / exported_deps).
# -----------------------------------------------------------------------------
def _dependency_labels(library_id, variant, field, target_names, target_names_by_module):
    """The `:<target>` labels of a variant's dependency field, resolved through the versionless names."""
    dependencies = variant.get(field, [])
    labels = {}
    for dependency_id in dependencies:
        dependency_module_id = maven_module_id(dependency_id)
        target_name = target_names.get(dependency_id)
        if target_name == None:
            target_name = target_names_by_module.get(dependency_module_id)
        if target_name == None:
            fail("Library %s references unknown %s dependency: %s" % (
                library_id,
                field,
                dependency_id,
            ))
        label = ":%s" % target_name
        if label in labels:
            continue
        labels[label] = True
    return sorted(labels.keys())

# -----------------------------------------------------------------------------
# render_build_file(materialized, platform, import_rules) — the hub
# repository's BUILD file: load statements, package declaration, targets,
# aliases.
#
# A BUILD file is four sections here:
#   1. load() statements pulling the import rule symbols — from the
#      PLUGGABLE labels of the install tag. The rendered label strings are
#      CANONICAL (`@@rules_kotlin_dependencies+0.5.0//rules/imports:jvm.bzl`):
#      `@@` addresses a repository by its globally unique name, bypassing
#      the per-module "repo mapping" that plain `@name` goes through. The
#      generated BUILD file lives in a generated repository whose mapping
#      knows nothing about the consumer's modules — canonical labels are
#      the only form guaranteed to resolve wherever this file lands. This
#      is why the labels are rendered as strings via `str(Label(...))`
#      rather than referenced as objects.
#   2. package(default_visibility = ...) — Bazel targets are private to
#      their package by default; without public visibility, a consumer's
#      `deps = ["@kmp_deps_jvm//:..."]` would be rejected during analysis.
#   3. one rule instantiation per target (each preceded by a `# <coordinate>`
#      comment — the human-readable Maven coordinate of the generated
#      gobbledygook name below it),
#   4. alias() rules.
#
# [import_rules] maps each kind to its bzl label (struct built in
# rules/extensions.bzl from the install tag's `*_import_bzl` attrs).
# -----------------------------------------------------------------------------
def render_build_file(materialized, platform, import_rules):
    """The BUILD file of a hub repository: loads, package, targets, aliases.

    [import_rules] maps each import kind to the label of the bzl file exporting its rule symbols
    (`jvm_import`/`jvm_library`, `aar_import`/`android_library`, `klib_import`/`klib_library`,
    `wasmjs_import`/`wasmjs_library`). Canonical labels resolve wherever the repository is loaded
    from, whatever the consumer's repo mapping.
    """
    return "\n".join([
        _render_load_statements(platform, import_rules),
        "",
        "package(default_visibility = [\"//visibility:public\"])",
        "",
        _render_targets_block(materialized.targets, platform),
        "",
        _render_aliases_block(materialized.aliases),
        "",
    ])

# -----------------------------------------------------------------------------
# _render_load_statements(platform, import_rules) — which symbol pairs to
# load for the platform.
#
# Only the symbol pairs actually instantiated are loaded: a load() naming a
# symbol the bzl file does not export fails immediately, and loading
# exactly what is used keeps the generated files minimal. The one special
# case: an ANDROID hub also instantiates the JVM pair — libraries
# publishing no `.aar` fall back to their jar — so it loads both pairs.
# -----------------------------------------------------------------------------
def _render_load_statements(platform, import_rules):
    if platform == "jvm":
        return _render_load(import_rules.jvm, "jvm_import", "jvm_library")
    if platform == "android":
        # An Android repository also materializes JVM imports: a library publishing no `.aar` falls
        # back to its jar variant.
        return "\n".join([
            _render_load(import_rules.jvm, "jvm_import", "jvm_library"),
            _render_load(import_rules.android, "aar_import", "android_library"),
        ])
    if platform == "wasmjs":
        return _render_load(import_rules.wasmjs, "wasmjs_import", "wasmjs_library")
    return _render_load(import_rules.klib, "klib_import", "klib_library")

# Render one `load("<label>", "sym1", "sym2")` line. [label] is a Starlark
# Label object; str() renders its canonical `@@...` string form.
def _render_load(label, *symbols):
    return "load(%s%s)" % (
        _quote(str(label)),
        "".join([", %s" % _quote(symbol) for symbol in symbols]),
    )

# One `# <coordinate>`-commented block per target, blank lines between.
def _render_targets_block(targets, platform):
    blocks = []
    for target in targets:
        lines = [
            "# %s" % target["coordinate"],
        ]
        lines.extend(_render_target(target))
        blocks.append("\n".join(lines))
    return "\n\n".join(blocks)

# -----------------------------------------------------------------------------
# _render_target(target) — dispatch on the kind to a dedicated renderer.
# A straightforward chain of ifs (Starlark has `match`-less dispatch: no
# switch statements), failing on an unknown kind — a guard for future kinds
# added to _materialized_target without a renderer.
# -----------------------------------------------------------------------------
def _render_target(target):
    kind = target["kind"]
    if kind == "jvm":
        return _render_jvm_target(target)
    if kind == "jvm_group":
        return _render_jvm_group_target(target)
    if kind == "aar":
        return _render_aar_import(target)
    if kind == "android_group":
        return _render_android_group_target(target)
    if kind == "klib":
        return _render_klib_import(target)
    if kind == "klib_group":
        return _render_klib_group_target(target)
    if kind == "wasmjs":
        return _render_wasmjs_import(target)
    if kind == "wasmjs_group":
        return _render_wasmjs_group_target(target)
    fail("Unknown materialized target kind: %s" % kind)

# The `source_jar = ...` attribute line, or nothing (fetch_sources=False or
# the library publishes no sources).
def _render_source_jar_attr(target):
    if target["source_jar"] == None:
        return []
    return ["    source_jar = %s," % _quote(target["source_jar"])]

# -----------------------------------------------------------------------------
# _render_jvm_target(target) — THE pattern the whole JVM story rests on:
# a `jvm_import` of the jar, wrapped in a `jvm_library`.
#
# Why two targets: the import rule wraps ONE prebuilt jar and has exactly
# the attributes its definition gives it — no `exports`. Everything that
# makes the library a library — its dependency edges — needs somewhere to
# live, and the wrapper is that somewhere:
#   exports       `:<name>_import` + exported_deps — everything compile-
#                 visible to CONSUMERS (Gradle lens: `api`),
#   runtime_deps  deps — runtime-only (Gradle lens: the library's own
#                 `implementation` deps, runtime for consumers).
# All aliases and dependency edges point at the WRAPPER, never at the
# import — see _jvm_import_name and _library_aliases reserving the import
# name so no alias shadows it.
# -----------------------------------------------------------------------------
def _render_jvm_target(target):
    """The `jvm_import` of a library's jar and the `jvm_library` wrapper; `jvm_import` has no
    `exports`, hence the wrapper. Aliases and dependency labels point at the wrapper."""
    import_name = _jvm_import_name(target["name"])
    lines = [
        "jvm_import(",
        "    name = %s," % _quote(import_name),
        "    jar = %s," % _quote(target["jar"]),
    ]
    lines.extend(_render_source_jar_attr(target))
    lines.extend([
        ")",
        "",
        "jvm_library(",
        "    name = %s," % _quote(target["name"]),
    ])
    lines.extend(_render_label_list_attr("exports", [":%s" % import_name] + target["exported_deps"]))
    lines.extend(_render_label_list_attr("runtime_deps", target["deps"]))
    lines.append(")")
    return lines

# -----------------------------------------------------------------------------
# _render_jvm_group_target(target) — the redirect: a `jvm_library` with NO
# jar, only dependency edges (a Compose-style variant carrying no artifact
# of its own). The wrapper-without-import still gives consumers one stable,
# export-carrying target to depend on.
# -----------------------------------------------------------------------------
def _render_jvm_group_target(target):
    """The `jvm_library` of a library carrying no jar for the platform, only dependencies: the
    library redirects to its dependencies (e.g. JetBrains Compose's Android variants → AndroidX)."""
    lines = [
        "jvm_library(",
        "    name = %s," % _quote(target["name"]),
    ]
    lines.extend(_render_label_list_attr("exports", target["exported_deps"]))
    lines.extend(_render_label_list_attr("runtime_deps", target["deps"]))
    lines.append(")")
    return lines

# -----------------------------------------------------------------------------
# _render_aar_import(target) — one `aar_import`, no wrapper: the rule
# carries its dependency edges itself (the default android rule pair in
# rules/imports/android.bzl defines deps/exported_deps directly on the
# import).
# -----------------------------------------------------------------------------
def _render_aar_import(target):
    lines = [
        "aar_import(",
        "    name = %s," % _quote(target["name"]),
        "    aar = %s," % _quote(target["aar"]),
    ]
    lines.extend(_render_source_jar_attr(target))
    lines.extend(_render_label_list_attr("deps", target["deps"]))
    lines.extend(_render_label_list_attr("exported_deps", target["exported_deps"]))
    lines.append(")")
    return lines

# The android-flavored redirect: `android_library`, no artifact.
def _render_android_group_target(target):
    lines = [
        "android_library(",
        "    name = %s," % _quote(target["name"]),
    ]
    lines.extend(_render_label_list_attr("deps", target["deps"]))
    lines.extend(_render_label_list_attr("exported_deps", target["exported_deps"]))
    lines.append(")")
    return lines

# -----------------------------------------------------------------------------
# _render_klib_import(target) — a `klib_import` per native library, plus
# ONE EXTRA TARGET PER C-INTEROP KLIB.
#
# Why cinterops are separate targets (`<name>_cinterop_0`, positional, in
# manifest order) and NOT dependencies of the main target: a cinterop klib
# is a distinct link unit. The consuming toolchain links the cinterops it
# needs (a library's cinterops are not automatically on ITS dependents'
# link lines — same as rules_kotlin's kmp prototypes and Gradle, where
# cinterops are separate inputs to linking, not transitive deps). Consumers
# reference `@kmp_deps_ios_arm64//:..._cinterop_0` explicitly — see
# examples/native/BUILD.bazel.
#
# konan_target — the platform attribute: the same library resolves once per
# konan target, each hub carrying its platform-specific klib.
# -----------------------------------------------------------------------------
def _render_klib_import(target):
    """The `klib_import` of a library's klib for the konan target, and one per C-interop klib; the
    C-interop klibs get their own targets instead of being wired into the main target's deps."""
    lines = [
        "klib_import(",
        "    name = %s," % _quote(target["name"]),
        "    klib = %s," % _quote(target["klib"]),
        "    konan_target = %s," % _quote(target["konan_target"]),
    ]
    lines.extend(_render_source_jar_attr(target))
    lines.extend(_render_label_list_attr("deps", target["deps"]))
    lines.extend(_render_label_list_attr("exported_deps", target["exported_deps"]))
    lines.append(")")

    for index, cinterop_klib in enumerate(target["cinterop_klibs"]):
        lines.extend([
            "",
            "klib_import(",
            "    name = %s," % _quote("%s_cinterop_%s" % (target["name"], index)),
            "    klib = %s," % _quote(cinterop_klib),
            "    konan_target = %s," % _quote(target["konan_target"]),
            ")",
        ])
    return lines

# The native redirect: `klib_library`, no artifact.
def _render_klib_group_target(target):
    lines = [
        "klib_library(",
        "    name = %s," % _quote(target["name"]),
    ]
    lines.extend(_render_label_list_attr("deps", target["deps"]))
    lines.extend(_render_label_list_attr("exported_deps", target["exported_deps"]))
    lines.append(")")
    return lines

# -----------------------------------------------------------------------------
# _render_wasmjs_import(target) — a `wasmjs_import` carrying, besides the
# klib and its edges, the `npm_packages` dict: npm package name → label of
# its http_archive repository (rendered by _render_string_dict_attr). The
# import rule consumes it — see rules/imports/wasmjs.bzl.
# -----------------------------------------------------------------------------
def _render_wasmjs_import(target):
    """The `wasmjs_import` of a library's klib, carrying its embedded `package.json`'s NPM packages."""
    lines = [
        "wasmjs_import(",
        "    name = %s," % _quote(target["name"]),
        "    klib = %s," % _quote(target["klib"]),
    ]
    lines.extend(_render_source_jar_attr(target))
    lines.extend(_render_label_list_attr("deps", target["deps"]))
    lines.extend(_render_label_list_attr("exported_deps", target["exported_deps"]))
    lines.extend(_render_string_dict_attr("npm_packages", target["npm_packages"]))
    lines.append(")")
    return lines

# The wasmjs redirect: `wasmjs_library`, no artifact.
def _render_wasmjs_group_target(target):
    lines = [
        "wasmjs_library(",
        "    name = %s," % _quote(target["name"]),
    ]
    lines.extend(_render_label_list_attr("deps", target["deps"]))
    lines.extend(_render_label_list_attr("exported_deps", target["exported_deps"]))
    lines.append(")")
    return lines

# -----------------------------------------------------------------------------
# _render_aliases_block(aliases) — one `alias()` per versionless name.
#
# alias(name, actual) is Bazel's built-in indirection rule: a target that
# simply forwards to another target in the same package. This is the whole
# user-facing naming story — `deps =
# ["@kmp_deps_jvm//:org_jetbrains_kotlinx_kotlinx_coroutines_core"]` needs
# no version and no umbrella knowledge.
# -----------------------------------------------------------------------------
def _render_aliases_block(aliases):
    blocks = []
    for alias in aliases:
        blocks.append("\n".join([
            "alias(",
            "    name = %s," % _quote(alias["name"]),
            "    actual = %s," % _quote(alias["actual"]),
            ")",
        ]))
    return "\n\n".join(blocks)

# The import rule's target name (`<target>_import`), reserved against
# aliasing in _library_aliases.
def _jvm_import_name(target_name):
    return "%s_import" % target_name

# A `name = {"key": "value", ...}` attribute block, or nothing when empty —
# empty dict attrs are omitted so generated BUILD files stay minimal (an
# empty npm_packages on every wasmjs target would be noise).
def _render_string_dict_attr(name, values):
    if not values:
        return []
    lines = [
        "    %s = {" % name,
    ]
    for key in sorted(values.keys()):
        lines.append("        %s: %s," % (_quote(key), _quote(values[key])))
    lines.append("    },")
    return lines

# A `name = ["label", ...]` attribute block, or nothing when empty.
def _render_label_list_attr(name, values):
    if not values:
        return []
    lines = [
        "    %s = [" % name,
    ]
    for value in values:
        lines.append("        %s," % _quote(value))
    lines.append("    ],")
    return lines

# String-quoting for rendered BUILD syntax: escape backslashes first, then
# double quotes (the order matters: escaping quotes first would re-escape
# the backslashes).
def _quote(value):
    return "\"%s\"" % value.replace("\\", "\\\\").replace("\"", "\\\"")
