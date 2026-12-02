"""The `kmp` module extension of rules_kotlin_dependencies, consolidating intellij-community's vendored
`fleet/build/rules/kmp.bzl` into first-class Bazel rules.

    kmp = use_extension("@rules_kotlin_dependencies//rules:extensions.bzl", "kmp")
    kmp.install(
        name = "kmp_deps",
        artifacts = ["org.jetbrains.kotlinx:kotlinx-coroutines-core:1.10.2"],
        platforms = ["jvm", "wasmjs"],
        repositories = ["https://repo1.maven.org/maven2"],
    )
    kmp.resolver(version = "0.5.0", sha256 = {"macos-arm64": "...", ...})
    use_repo(kmp, "kmp_deps_jvm", "kmp_deps_wasmjs")

Resolutions are cached through module extension facts keyed by the inputs and the resolver binary's
sha256: the resolver runs again only when either changes. The import rules instantiated in the hub
repositories are pluggable through the `*_import_bzl` labels of the install tag.
"""

# =============================================================================
# TUTORIAL — rules/extensions.bzl: the `kmp` module extension
#
# THE ENTRY POINT. Every other file in rules/ is a library; this one defines
# the module extension consumers actually trigger from their MODULE.bazel
# (see the docstring above for the consumer-facing snippet).
#
# WHEN DOES THIS RUN? Bazel's timeline, in four phases:
#   1. MODULE RESOLUTION — read every MODULE.bazel, resolve the module
#      graph, run module extensions (THIS CODE), generating repositories.
#      Network access allowed; results cached in the lockfile.
#   2. LOADING — parse the BUILD files of needed packages.
#   3. ANALYSIS — evaluate rule implementations into providers (the import
#      rules of rules/imports/ run here).
#   4. EXECUTION — run actions, build outputs.
# The extension runs in phase 1, which is why BUILD files may reference its
# output as `@kmp_deps_jvm//...` labels. And it runs LAZILY: only when a
# build actually needs one of its repositories — a `use_repo`'d repository
# referenced by something being built. A `use_repo` for a repo that is
# never referenced costs nothing.
#
# WHAT IS A TAG? The `kmp.install(...)` calls in consumers' MODULE.bazel
# files. Bazel first validates each tag against the `tag_class` attribute
# schema at the bottom of this file — pure DATA validation (types,
# mandatory fields), no code runs. The SEMANTIC validation (this file's
# _read_tags/_validated_install) runs at evaluation time and reports errors
# by `fail(...)` — each message names the offending tag and what to change.
#
# Gradle lens: a settings plugin with teeth. The tags are its DSL blocks;
# the implementation may shell out, download, and generate whole projects
# ("repositories") — the difference being that Bazel caches all of it and
# demands hermeticity.
#
# ROOT-MODULE-ONLY: only the ROOT module (the workspace being built) may
# declare install/resolver tags — a library module's dependencies are its
# own business; letting non-root modules resolve would invite name
# collisions and silent dependency surprises in every consumer. _read_tags
# enforces this by FAILING on any non-root tag, naming the module.
#
# THE ORCHESTRATION (_kmp_extension_impl), step by step:
#   1. read and validate the tags,
#   2. touch the import-rule files (watched inputs — see below),
#   3. default to one empty install when the root declared none (so a
#      `use_repo` never dangles),
#   4. acquire the resolver binary — only if anything actually resolves —
#      and the hermetic Node.js, only for wasmjs,
#   5. per install: fact key → cache hit: reuse the stored manifest JSON;
#      miss: run the resolver and record the fact,
#   6. decode the manifest, register the artifact repositories,
#      render + instantiate one hub repository per platform,
#   7. return extension_metadata: the direct-deps bookkeeping plus the
#      fresh facts.
# =============================================================================

load(":facts.bzl", "EMPTY_RESOLUTION_JSON", "resolution_fact_key")
load(":manifest.bzl", "PLATFORMS", "decode")
load(":materialize.bzl", "deps_repository_name", "kmp_deps_repository", "materialize_resolution", "render_build_file")
load(":naming.bzl", "maven_coordinate_parts", "maven_module_id", "validate_maven_module_id")
load(":repositories.bzl", "register_artifact_repositories")
load(":resolver.bzl", "node_tooling", "node_version", "resolve_fresh", "resolver_binary")

_DEFAULT_INSTALL_NAME = "kmp_deps"

# -----------------------------------------------------------------------------
# _read_tags(module_ctx) — collect and validate the tags of the whole module
# graph; returns (validated installs, resolver tag or None).
#
# `module_ctx.modules` is the bzlmod dependency graph: the root module plus
# every module it depends on, each carrying its declared tags. Tags from
# ANY module in the graph reach this code — which is why the root-only
# check lives here: a `kmp.install(...)` inside some transitively depended-
# on module would otherwise inject dependencies into every consumer's
# build. Non-root install tags, non-root resolver tags, and two resolver
# tags all fail with the offending module(s) named.
#
# The remaining structural checks — install names unique, each install
# well-formed — run per tag (_validated_install). The result is a list of
# NORMALIZED install structs: from here on, code reads validated data, not
# raw tags. Gradle lens: the parsed-and-checked data class behind a DSL
# block, so the rest of the plugin never re-validates.
# -----------------------------------------------------------------------------
def _read_tags(module_ctx):
    """The validated install tags of the root module, and its resolver tag, if any."""
    installs = []
    non_root_install_modules = []
    resolver_tags = []
    non_root_resolver_modules = []
    for module in module_ctx.modules:
        for tag in module.tags.install:
            if module.is_root:
                installs.append(tag)
            else:
                non_root_install_modules.append(module.name)
        for tag in module.tags.resolver:
            if module.is_root:
                resolver_tags.append(tag)
            else:
                non_root_resolver_modules.append(module.name)

    if non_root_install_modules:
        fail("The kmp.install(...) tags of module(s) %s are not supported: dependencies are declared by the root module only." % ", ".join(non_root_install_modules))
    if non_root_resolver_modules:
        fail("The kmp.resolver(...) tag of module(s) %s is not supported: the resolver is pinned by the root module only." % ", ".join(non_root_resolver_modules))
    if len(resolver_tags) > 1:
        fail("Only one kmp.resolver(...) tag is supported in the root module.")

    validated = [_validated_install(module_ctx, tag, index) for index, tag in enumerate(installs)]
    # Install names prefix every generated repository (`<name>_jvm`, ...):
    # two installs sharing a name would generate the same repositories
    # twice, with whatever content each computed — fail instead.
    used_names = {}
    for install in validated:
        if install.name in used_names:
            fail("Two kmp.install(...) tags share the name '%s'." % install.name)
        used_names[install.name] = True
    return validated, (resolver_tags[0] if resolver_tags else None)

# -----------------------------------------------------------------------------
# _validated_install(module_ctx, tag, index) — one install tag, checked and
# normalized; [index] makes every failure name WHICH tag failed (tags have
# no user-declared identity of their own until the name check passes).
#
# THE CHECKS, each with its reason:
#   * name charset — the name becomes a REPOSITORY name prefix; the charset
#     (alnum plus `_.+-`) is chosen so no sanitization is needed later.
#     `name.elems()` iterates characters — Starlark strings are NOT
#     iterable, `.elems()` is the explicit loop form (a `for c in name`
#     ported from intellij's Python-flavored code did not survive
#     Starlark), and there are no generator expressions, hence the list
#     comprehension inside all([...]).
#   * platforms — validated against the resolver's LOCKED platform list
#     (manifest.bzl's PLATFORMS, kept in step with the resolver's
#     CliNameTest); duplicates rejected; empty rejected (an install
#     without platforms can generate nothing at all).
#   * artifacts — each coordinate must parse as group:artifact:version,
#     with the optional `bom:` prefix stripped first (BOM imports, the
#     Gradle lens being platform/enforcedPlatform, carry the same shape).
#   * repositories — required WHENEVER artifacts are declared: the
#     resolver needs at least one Maven repository to look into. (The
#     empty-artifact install needs none and is legal.)
#   * substitutions — keys must be strict module ids (a versioned key
#     would be silently ignored by the resolver); values must parse; a
#     library substituted by ANOTHER VERSION OF ITSELF is rejected —
#     version conflicts are the resolver's own conflict resolution, the
#     escape hatch for that is declaring the version in `artifacts`.
#     Gradle lens: dependencySubstitution, minus the self-replacement
#     footgun.
#
# The struct at the end also carries:
#   * import_rules — the four pluggable import-rule labels, kept as a
#     struct so downstream code reads install.import_rules.jvm,
#   * is_dev — whether the TAG was declared as a dev dependency
#     (module_ctx.is_dev_dependency). Bazel distinguishes a module's
#     regular from its dev dependencies for direct-deps bookkeeping; the
#     extension partitions its repositories accordingly so that dev-only
#     repos never leak into a consumer's `bazel mod tidy`.
# -----------------------------------------------------------------------------
def _validated_install(module_ctx, tag, index):
    """An install tag with its declarations checked, or a failure naming the tag."""
    what = "kmp.install(...) tag #%s" % index

    name = tag.name if tag.name else _DEFAULT_INSTALL_NAME
    if not name or not all([char.isalnum() or char in "_.+-" for char in name.elems()]):
        fail("%s has name %r usable only with characters, digits, `_`, `.`, `+`, and `-`." % (what, name))

    platforms = tag.platforms
    if not platforms:
        fail("%s lists no platform; pick among %s." % (what, PLATFORMS))
    seen_platforms = {}
    for platform in platforms:
        if platform not in PLATFORMS:
            fail("%s got unsupported platform '%s', supported platforms: %s" % (what, platform, PLATFORMS))
        if platform in seen_platforms:
            fail("%s lists platform '%s' twice." % (what, platform))
        seen_platforms[platform] = True

    for coordinate in tag.artifacts:
        _validate_coordinate(what, coordinate)

    if tag.artifacts and not tag.repositories:
        fail("%s resolves artifacts but declares no repository; the resolver needs at least one Maven repository URL." % what)

    for source_module_id in sorted(tag.substitutions.keys()):
        validate_maven_module_id(source_module_id)
        target_coordinate = tag.substitutions[source_module_id]
        maven_coordinate_parts(target_coordinate)
        if maven_module_id(target_coordinate) == source_module_id:
            fail("%s substitutes %s by another version of itself (%s): versions are picked by the resolver's conflict resolution, declare the wanted version in artifacts instead." % (
                what,
                source_module_id,
                target_coordinate,
            ))

    return struct(
        name = name,
        artifacts = tag.artifacts,
        platforms = platforms,
        repositories = tag.repositories,
        substitutions = tag.substitutions,
        npm_package_version_overrides = tag.npm_package_version_overrides,
        npm_registry = tag.npm_registry,
        fetch_sources = tag.fetch_sources,
        import_rules = struct(
            jvm = tag.jvm_import_bzl,
            android = tag.android_import_bzl,
            klib = tag.klib_import_bzl,
            wasmjs = tag.wasmjs_import_bzl,
        ),
        is_dev = module_ctx.is_dev_dependency(tag),
    )

# A `bom:`-prefixed coordinate is a BOM import for the resolver; strip the
# prefix and validate the group:artifact:version remainder.
def _validate_coordinate(what, coordinate):
    stripped = coordinate[len("bom:"):] if coordinate.startswith("bom:") else coordinate
    maven_coordinate_parts(stripped)

# -----------------------------------------------------------------------------
# _watched_import_rules(module_ctx, installs) — register the import-rule
# bzl files as watched inputs of this evaluation.
#
# Bazel tracks what an extension reads through the ctx APIs it calls;
# module_ctx.path(label) both resolves a label to a filesystem path AND
# makes that file a tracked INPUT of the evaluation — the extension
# re-runs when the file changes. Touching the import rules here (the
# defaults and every custom label) therefore re-runs the extension on
# their edits. That re-run is CHEAP by design: the import-rule labels are
# deliberately NOT part of the fact key (they never change what the
# resolver computes — facts.bzl), so the stored resolutions are reused
# and only the hub repositories re-render with the new labels.
# -----------------------------------------------------------------------------
def _watched_import_rules(module_ctx, installs):
    """The import rule labels, one struct per install, their files watched so that editing them
    re-renders the hub repositories (facts are hit, the resolver does not re-run)."""
    watched = {}
    for install in installs:
        for kind in ["jvm", "android", "klib", "wasmjs"]:
            label = getattr(install.import_rules, kind)
            # `getattr` reads a struct field by COMPUTED name — dot syntax
            # takes only literals. The str(label) dedup keeps repeated
            # labels (every install using the defaults) to one touch.
            if str(label) not in watched:
                watched[str(label)] = module_ctx.path(label)
    return watched

# -----------------------------------------------------------------------------
# _kmp_extension_impl(module_ctx) — THE extension implementation. Runs once
# per evaluation (lazily, see the file banner); its return value is the
# extension's metadata, and its side effects are the generated
# repositories. Step numbers below match the banner walkthrough.
# -----------------------------------------------------------------------------
def _kmp_extension_impl(module_ctx):
    # 1-2. Validated tags; import-rule files watched.
    installs, resolver_tag = _read_tags(module_ctx)
    _watched_import_rules(module_ctx, installs)

    # Without any kmp.install(...) tag, every platform of the default install still gets an empty
    # repository so that no `use_repo` dangles.
    #
    # 3. WHY an empty install instead of nothing: evaluation is lazy but
    # `use_repo(kmp, "kmp_deps_jvm")` still declares the NAME, and a build
    # referencing it must find a repository. The synthetic install resolves
    # nothing (empty artifacts → the canned empty manifest) yet generates
    # all 22 hub repositories — consistent with any install, just empty.
    # `root_module_has_non_dev_dependency` classifies it as a dev repo
    # when the root module never declares a non-dev use of the extension.
    if not installs:
        installs = [struct(
            name = _DEFAULT_INSTALL_NAME,
            artifacts = [],
            platforms = PLATFORMS,
            repositories = [],
            substitutions = {},
            npm_package_version_overrides = {},
            npm_registry = "",
            fetch_sources = True,
            import_rules = struct(
                jvm = Label("//rules/imports:jvm.bzl"),
                android = Label("//rules/imports:android.bzl"),
                klib = Label("//rules/imports:klib.bzl"),
                wasmjs = Label("//rules/imports:wasmjs.bzl"),
            ),
            is_dev = not module_ctx.root_module_has_non_dev_dependency,
        )]

    # 4. Acquire the resolver binary — only when something actually
    # resolves — and the hermetic Node.js, only when an install resolves
    # wasmjs (its npm tooling resolves the klibs' embedded package.json
    # closure). Forgetting the resolver tag with non-empty artifacts fails
    # here with instructions for both pin modes.
    installs_with_artifacts = [install for install in installs if install.artifacts]
    binary = None
    node = None
    node_ver = None
    if installs_with_artifacts:
        if resolver_tag == None:
            fail("No kmp.resolver(...) tag found: pin the resolver with kmp.resolver(version = ..., sha256 = {...}) or a local_<host> binary label.")
        binary = resolver_binary(module_ctx, resolver_tag)
        if any(["wasmjs" in install.platforms for install in installs_with_artifacts]):
            node = node_tooling(module_ctx)
            node_ver = node_version(module_ctx, node.node)

    facts = {}
    direct_repository_names = []
    dev_repository_names = []
    for install in installs:
        # 5. THE FACTS CYCLE (rules/facts.bzl has the model): build the
        # key; a hit reuses the stored manifest JSON verbatim — the
        # resolver does not run; a miss runs it and records the manifest
        # as a fact for this key. Node's version enters the key only for
        # wasmjs installs; other installs' keys must not shift with Node.
        if not install.artifacts:
            resolution_json = EMPTY_RESOLUTION_JSON
        else:
            # The hermetic Node.js resolving the klibs' NPM closure is part of the key of `wasmjs`
            # resolutions: a change of npm may change the resolution.
            wants_node = "wasmjs" in install.platforms
            fact_key = resolution_fact_key(
                install,
                binary.sha256,
                node_ver if wants_node else None,
            )
            if fact_key in module_ctx.facts:
                resolution_json = module_ctx.facts[fact_key]
            else:
                resolution_json = resolve_fresh(module_ctx, install, binary, node if wants_node else None)
                facts[fact_key] = resolution_json

        # 6. Decode → artifact repositories → hub repositories, all per
        # the layers described in rules/repositories.bzl and
        # rules/materialize.bzl. The hub repositories are instantiated
        # here as kmp_deps_repository(...) calls — repository_rule
        # instantiation registers the repository; nothing runs until a
        # build needs it.
        resolution = decode(resolution_json)
        register_artifact_repositories(install.name, resolution)

        install_repository_names = []
        for platform in install.platforms:
            repository_name = deps_repository_name(install.name, platform)
            install_repository_names.append(repository_name)
            kmp_deps_repository(
                name = repository_name,
                build_file_content = render_build_file(
                    materialize_resolution(install.name, resolution, platform, install.fetch_sources),
                    platform,
                    install.import_rules,
                ),
            )
        # 7a. Partition the hub names by the install's dev-ness.
        if install.is_dev:
            dev_repository_names.extend(install_repository_names)
        else:
            direct_repository_names.extend(install_repository_names)

    # 7b. extension_metadata, the extension's return value:
    #   * root_module_direct_deps / ..._dev_deps — which generated repos
    #     the ROOT module uses, split by dev-ness. Bookkeeping that lets
    #     `bazel mod tidy` verify the root's `use_repo` list and warn
    #     about unused/misclassified entries; it does not change what
    #     builds, only what tooling can prove about the module.
    #   * facts — only the FRESH resolutions of THIS evaluation. Bazel
    #     shallow-merges facts across evaluations, and unchanged keys keep
    #     their stored values, so cache hits simply do not appear here.
    return module_ctx.extension_metadata(
        root_module_direct_deps = direct_repository_names,
        root_module_direct_dev_deps = dev_repository_names,
        facts = facts,
    )

# =============================================================================
# THE DECLARATION — `module_extension(...)`. This is what MODULE.bazel's
# use_extension names. Three parts:
#   * implementation — the function above,
#   * tag_classes — the DSL surface: each tag_class is one tag name with
#     its attribute schema. Bazel validates tags against this schema when
#     MODULE.bazel is parsed, BEFORE any code here runs — wrong types or
#     missing mandatory attrs fail with Bazel's own messages, so the
#     checks in _validated_install can stay semantic,
#   * facts_version — bumping this number discards EVERY stored fact of
#     this extension: the hard reset lever for changes no fact key can
#     express (e.g. this file's orchestration itself changing meaning).
#
# Deliberately NOT set: os_dependent / arch_dependent. Facts are not
# persisted at all for host-dependent extensions (rules/facts.bzl), and
# the extension is host-INdependent by design: it resolves for every
# platform regardless of the host, so a Linux CI machine and a macOS
# laptop share the same lockfile facts.
# =============================================================================

# -----------------------------------------------------------------------------
# THE `install` TAG — one per dependency set. attr types, for the record:
# string, string_list, string_dict (string→string), bool, label (a Bazel
# label value — what makes the import rules pluggable). `mandatory = True`
# without a default makes the attribute required; defaults otherwise.
# The label attrs' defaults point at rules/imports/, the DEFAULT import
# rules — passing a different label swaps the whole rule pair (see the
# doc of each attr and rules/imports/).
# -----------------------------------------------------------------------------
kmp = module_extension(
    implementation = _kmp_extension_impl,
    tag_classes = {
        "install": tag_class(attrs = {
            "name": attr.string(
                doc = """Name of the install, prefixing its generated repositories: the per-platform hubs
                `<name>_<platform>` (e.g. `kmp_deps_jvm`) and the artifact repositories behind them. Several
                `kmp.install(...)` tags, each with its own name, resolve dependency sets independently.""",
            ),
            "artifacts": attr.string_list(
                mandatory = True,
                doc = """Maven coordinates to resolve, `group:artifact:version`, optionally prefixed `bom:` to
                import a bill of materials. An empty list generates empty repositories: no resolution is
                run and no fact is recorded.""",
            ),
            "platforms": attr.string_list(
                mandatory = True,
                doc = """Platforms to resolve the artifacts for: `jvm`, `android`, `wasmjs`, or a
                Kotlin/Native target (`ios_arm64`, `macos_arm64`, ...). One `<name>_<platform>` repository
                is generated per platform, with the same target names in each.""",
            ),
            "repositories": attr.string_list(
                mandatory = True,
                doc = "Maven repository URLs forwarded to the resolver, in lookup order.",
            ),
            "substitutions": attr.string_dict(
                doc = """Maven module substitutions, keyed by group:artifact and valued group:artifact:version:
                the substitute is resolved in place of the substituted library, with its own artifacts and
                dependencies. Substituting a KMP library covers its platform-specific variants (`*-jvm`,
                `*-wasm-js`), which need no key of their own. A library cannot be substituted by another
                version of itself.""",
            ),
            "npm_package_version_overrides": attr.string_dict(
                doc = """Overrides of NPM package versions, keyed by package name, relevant to the `wasmjs`
                platform. Escape hatch to resolve manually the version conflicts between the NPM dependencies
                declared by different klibs.""",
            ),
            "npm_registry": attr.string(
                doc = "NPM registry URL for the `wasmjs` platform; the npmjs.org registry by default.",
            ),
            "fetch_sources": attr.bool(
                default = True,
                doc = "Whether the libraries' source jars are fetched and wired into their import targets.",
            ),
            "jvm_import_bzl": attr.label(
                default = Label("//rules/imports:jvm.bzl"),
                doc = """bzl file exporting the rules instantiated for JVM and jar-fallback Android targets
                under the names `jvm_import` and `jvm_library`. Swap them by passing your own label.""",
            ),
            "android_import_bzl": attr.label(
                default = Label("//rules/imports:android.bzl"),
                doc = """bzl file exporting the rules instantiated for `.aar` targets and Android redirects
                under the names `aar_import` and `android_library`.""",
            ),
            "klib_import_bzl": attr.label(
                default = Label("//rules/imports:klib.bzl"),
                doc = """bzl file exporting the rules instantiated for Kotlin/Native targets under the names
                `klib_import` and `klib_library`.""",
            ),
            "wasmjs_import_bzl": attr.label(
                default = Label("//rules/imports:wasmjs.bzl"),
                doc = """bzl file exporting the rules instantiated for the `wasmjs` platform under the names
                `wasmjs_import` and `wasmjs_library`.""",
            ),
        }),
        "resolver": tag_class(attrs = {
            "version": attr.string(
                doc = """Released version of the bazel-kmp-resolver to run, e.g. "0.5.0"; its release assets
                are `bazel-kmp-resolver-<os>-<arch>` binaries.""",
            ),
            "sha256": attr.string_dict(
                doc = """sha256 checksums of the resolver release assets, keyed by `linux-x64`,
                `linux-arm64`, `macos-x64`, `macos-arm64`, `windows-x64`, and optionally `windows-arm64`
                (which reuses the x64 asset). Required with [version]: the pin makes upgrades reviewable and
                is part of the resolution facts key.""",
            ),
            "local_linux_arm64": attr.label(
                doc = "Development: label of a locally built resolver binary for this host.",
            ),
            "local_linux_x64": attr.label(
                doc = "Development: label of a locally built resolver binary for this host.",
            ),
            "local_macos_arm64": attr.label(
                doc = "Development: label of a locally built resolver binary for this host.",
            ),
            "local_macos_x64": attr.label(
                doc = "Development: label of a locally built resolver binary for this host.",
            ),
            "local_windows_x64": attr.label(
                doc = "Development: label of a locally built resolver binary for this host.",
            ),
        }),
    },
    facts_version = 1,
    doc = """
      Kotlin Multiplatform dependency extension, the `rules_jvm_external` `maven.install` counterpart
      for KMP dependencies: resolves [artifacts] against [repositories] per [platform].

      It generates one `<name>_<platform>` repository per platform with one import target per library
      (wrapping its `http_file`-backed artifacts), versionless aliases per library and per variant,
      `klib_import` targets per C-interop klib, and `wasmjs_import` `npm_packages` backed by
      `http_archive` rules. Libraries without a platform artifact redirect to their dependencies.

      Resolutions are cached in MODULE.bazel.lock through module extension facts, keyed by the
      install's declarations, the resolver binary's sha256, and — for `wasmjs` — the hermetic Node.js
      version; deleting the lock file re-resolves everything.

      Private repositories authenticate through `NETRC` or a Bazel credential helper, configured
      through `RULES_KOTLIN_DEPENDENCIES_CREDENTIAL_HELPER` (or `KMP_RESOLVER_CREDENTIAL_HELPER`):
      `[scope=]path` entries separated by `;`, `%workspace%` standing for the workspace root, e.g.
      `common --repo_env=RULES_KOTLIN_DEPENDENCIES_CREDENTIAL_HELPER=%workspace%/tools/credential-helper`.
      The `..._TIMEOUT` and `..._CACHE_DURATION` counterparts follow Bazel's duration syntax.
    """,
)
