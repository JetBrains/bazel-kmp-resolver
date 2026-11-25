"""Decoding and accessors for the `bazel-kmp-resolver` resolution manifest.

See the resolver repository's `testResources/manifest-*.json` for real examples: `libraries` keyed
by KMP umbrella coordinate, each with per-platform `variants` carrying `dependencies` and polymorphic
`artifacts` (`ClasspathJar`, `SourceJar`, `Klib`, `CInteropKlib`, `Aar`, `Npm`). A variant with no
artifact only redirects to its dependencies (e.g. JetBrains Compose's Android variants → AndroidX).
"""

# =============================================================================
# TUTORIAL — rules/manifest.bzl: the resolver's output, decoded
#
# The resolver (a GraalVM-native Kotlin CLI, see the repository root of this
# project) writes a manifest: the resolved dependency graph as JSON. This
# file is the DECODER — the only code that understands the manifest's shape;
# everything downstream works through these accessors. Shape, roughly (real
# examples: testResources/manifest-*.json in the resolver repo, and the
# inline fixtures in tests/manifest_test.bzl):
#
#     {
#       "askedCoordinates":  ["org.example:lib:1.0"],     // echoed, sorted
#       "askedRepositories": ["https://example.com/maven"],
#       "libraries": {
#         "org.example:lib:1.0": {        // KMP UMBRELLA coordinate (the key)
#           "id": "org.example:lib:1.0",
#           "variants": [                // one per platform it publishes
#             {
#               "platform": "jvm",
#               "id": "org.example:lib:1.0",           // umbrella id again
#               "variantId": "org.example:lib-jvm:1.0",// the ACTUAL Maven module
#               "dependencies": ["org.example:dep"],   // runtime-only edges
#               "exportedDependencies": [],             // compile-visible edges
#               "artifacts": [ ... ]                   // polymorphic, below
#             }
#           ]
#         }
#       }
#     }
#
# Gradle lens, which makes this shape obvious: `libraries` is one
# ComponentMetadata per KMP library; `variants` are its per-platform
# software variants (jvm/android/wasm_js/konan); `dependencies` are the
# library's `implementation` deps (runtime for consumers),
# `exportedDependencies` its `api` deps (on consumers' compile classpaths).
# The id vs variantId pair is the KMP umbrella module vs the
# platform-specific module actually published (io.ktor:ktor-client-core vs
# io.ktor:ktor-client-core-jvm).
#
# ARTIFACTS ARE POLYMORPHIC on a `"type"` discriminator:
#     ClasspathJar | SourceJar | Klib | CInteropKlib | Aar   — Maven artifacts
#       (integrity as a subresource string, groupId/artifactId/version, and
#        `urls` in repository lookup order)
#     Npm                                                     — npm packages
#       (name, version, url, integrity) — note the CAPITAL N: "Npm", locked
#       by the resolver's serialization and its golden tests. A lowercase
#       guess here was a real bug during the port.
#
# A variant may also carry NO artifact at all: then it only redirects to its
# dependencies — the classic case is JetBrains Compose on Android, whose
# variants just point at the AndroidX publications. `redirects()` below.
#
# VALIDATION PHILOSOPHY: this module spans two independently released
# projects — the resolver that writes the manifest and these rules that read
# it. `decode()` therefore validates structure UP FRONT and fails with a
# message blaming an incompatible resolver, rather than letting a missing
# field explode as a cryptic KeyError five layers deep in BUILD rendering.
# =============================================================================

load(":naming.bzl", "artifact_classifier", "basename_from_url")

# The resolver's `--platform` CLI names, locked by its `CliNameTest`, in the order their hub
# repositories are generated: one `<install>_<platform>` repository per platform, with the same
# target names across platforms.
#
# This list is the contract between the install tag (`platforms = [...]` is
# validated against it) and the resolver invocation (each becomes a
# `--platform` flag). The names are the KGP Kotlin/Native target names in
# snake_case (`ios_arm64`, `macos_arm64`), plus `jvm`, `android`, `wasmjs`.
PLATFORMS = [
    "wasmjs",
    "jvm",
    "android",
    "ios_arm64",
    "ios_simulator_arm64",
    "ios_x64",
    "linux_arm64",
    "linux_x64",
    "macos_arm64",
    "macos_x64",
    "mingw_x64",
    "tvos_arm64",
    "tvos_simulator_arm64",
    "tvos_x64",
    "watchos_arm32",
    "watchos_arm64",
    "watchos_device_arm64",
    "watchos_simulator_arm64",
    "android_arm32",
    "android_arm64",
    "android_x64",
    "android_x86",
]

# Manifest platforms are written like their CLI names, except `wasmjs`, written `wasm_js`.
#
# Two naming conventions for the same platform: the CLI takes `--platform
# wasmjs`, but the manifest — matching the Maven artifact suffix `-wasm-js` —
# writes `wasm_js`. Every other platform name is identical on both sides.
# Gradle lens: the same split as KGP's `wasmJs` target name vs the published
# module's `-wasm-js` suffix. A fixed translation table, not a rule, so the
# two spellings can never drift apart here.
_MANIFEST_PLATFORM_BY_CLI = {"wasmjs": "wasm_js"}

# The inverse table, built with a dict comprehension (Starlark HAS
# comprehensions — what it lacks is generator expressions like
# `any(x for ...)`; those must become list comprehensions).
_CLI_PLATFORM_BY_MANIFEST = {manifest: cli for cli, manifest in _MANIFEST_PLATFORM_BY_CLI.items()}

# -----------------------------------------------------------------------------
# manifest_platform(cli_platform) / cli_platform(manifest_platform_name) —
# the two directions of the wasmjs spelling table. Everywhere else in the
# codebase, "platform" means the CLI spelling (it is what users write in the
# install tag and what hub repositories are named after); only when reading
# the manifest do we translate to and from its spelling.
# -----------------------------------------------------------------------------
def manifest_platform(cli_platform):
    """The platform name as the manifest writes it (only `wasmjs` differs, as `wasm_js`)."""
    return _MANIFEST_PLATFORM_BY_CLI.get(cli_platform, cli_platform)

def cli_platform(manifest_platform_name):
    """The CLI platform name of a manifest platform name (`wasm_js` → `wasmjs`)."""
    return _CLI_PLATFORM_BY_MANIFEST.get(manifest_platform_name, manifest_platform_name)

_MAVEN_ARTIFACT_TYPES = ["ClasspathJar", "SourceJar", "Klib", "CInteropKlib", "Aar"]

_NPM_ARTIFACT_TYPE = "Npm"

# -----------------------------------------------------------------------------
# decode(resolution_json) — parse and structurally validate a manifest.
#
# `json.decode` turns the string into dicts/lists (Starlark has no data
# classes; the manifest stays plain dicts — accessors below give it a typed
# face). Validation then checks the three top-level fields and every
# artifact's required fields per its type, so that the rest of this module
# can index without defensive checks: if decode() returned, the shape holds.
# The error message points at version skew between resolver and rules — the
# realistic cause of a malformed manifest.
# -----------------------------------------------------------------------------
def decode(resolution_json):
    """Parses and structurally validates a resolution manifest JSON."""
    resolution = json.decode(resolution_json)
    for field in ["askedCoordinates", "askedRepositories", "libraries"]:
        if field not in resolution:
            fail("The resolver manifest lacks its '%s' field; was it produced by an incompatible resolver?" % field)
    for library_id, library in resolution["libraries"].items():
        for variant in library["variants"]:
            for artifact in variant["artifacts"]:
                _validate_artifact(library_id, artifact)
    return resolution

# -----------------------------------------------------------------------------
# _validate_artifact(library_id, artifact) — the per-type field contract.
#
# Maven artifacts carry `integrity` (a W3C subresource integrity string,
# `sha256-<base64>` — the same format Bazel's own downloads use),
# `groupId`/`artifactId`/`version`, and `urls` (mirrors in repository lookup
# order); npm packages carry `name`, `version`, `url` (singular), and
# `integrity` (sha512 from the registry). Anything else is an unknown type —
# a resolver newer than these rules — and fails naming the known types.
# -----------------------------------------------------------------------------
def _validate_artifact(library_id, artifact):
    artifact_type = artifact.get("type")
    if artifact_type == _NPM_ARTIFACT_TYPE:
        for field in ["name", "version", "url", "integrity"]:
            if field not in artifact:
                fail("Library %s has an npm artifact lacking '%s': %s" % (library_id, field, artifact))
    elif artifact_type in _MAVEN_ARTIFACT_TYPES:
        for field in ["integrity", "groupId", "artifactId", "version", "urls"]:
            if field not in artifact:
                fail("Library %s has a %s artifact lacking '%s': %s" % (library_id, artifact_type, field, artifact))
    else:
        fail("Library %s has an artifact of unknown type %r, known types: %s and %s" % (
            library_id,
            artifact_type,
            _MAVEN_ARTIFACT_TYPES,
            _NPM_ARTIFACT_TYPE,
        ))

# -----------------------------------------------------------------------------
# libraries(resolution) — the `libraries` dict, keyed by umbrella coordinate.
#
# Trivial on purpose: it reads better at call sites than
# `resolution["libraries"]` and marks the seam — if the manifest ever grew a
# second top-level section, only this file changes.
# -----------------------------------------------------------------------------
def libraries(resolution):
    return resolution["libraries"]

# -----------------------------------------------------------------------------
# platform_variant(library, cli_platform_name) — the variant of a library for
# a platform, or None.
#
# THE lookup at the heart of materialization: the extension generates one hub
# repository per platform (rules/materialize.bzl), and for each library asks
# this. None means the library does not publish that platform — it is simply
# absent from that repository (not an error: e.g. a JVM-only library in the
# ios_arm64 hub). The spelling translation happens right here.
# -----------------------------------------------------------------------------
def platform_variant(library, cli_platform_name):
    """The variant of [library] for the platform, or None when the library is not resolved there."""
    wanted = manifest_platform(cli_platform_name)
    for variant in library["variants"]:
        if variant["platform"] == wanted:
            return variant
    return None

# -----------------------------------------------------------------------------
# maven_artifacts(variant) / npm_packages(variant) — the artifacts of a
# variant split by world. Maven artifacts become `http_file` repositories,
# npm packages become `http_archive` repositories (rules/repositories.bzl);
# the split is by the `"type"` discriminator, npm being everything else.
# -----------------------------------------------------------------------------
def maven_artifacts(variant):
    """The Maven artifacts (anything but npm packages) of a variant, which become `http_file` repositories."""
    return [artifact for artifact in variant["artifacts"] if artifact["type"] != _NPM_ARTIFACT_TYPE]

def npm_packages(variant):
    """The NPM package artifacts of a variant, which become `http_archive` repositories."""
    return [artifact for artifact in variant["artifacts"] if artifact["type"] == _NPM_ARTIFACT_TYPE]

# -----------------------------------------------------------------------------
# artifacts_of_type / artifact_of_type — filtered and single-artifact access.
#
# The single-artifact accessor enforces an INVARIANT of the schema: a
# variant has at most one ClasspathJar, one Aar, one Klib, one plain source
# jar. (C-interop klibs are the exception — several per variant — and have
# their own accessor.) Violations are resolver bugs, and failing loudly here
# beats silently importing half a library.
# -----------------------------------------------------------------------------
def artifacts_of_type(variant, artifact_type):
    return [artifact for artifact in variant["artifacts"] if artifact["type"] == artifact_type]

def artifact_of_type(variant, artifact_type):
    """The single artifact of a variant of the given type, or None; fails when there are several."""
    artifacts = artifacts_of_type(variant, artifact_type)
    if len(artifacts) > 1:
        fail("Library %s has %s artifacts of type %s for platform %s, expected at most one" % (
            variant["id"],
            len(artifacts),
            artifact_type,
            variant["platform"],
        ))
    return artifacts[0] if artifacts else None

# The four single-artifact accessors, one per platform kind:
#   class_path_jar — the JVM jar a jvm (or jar-fallback android) import wraps,
#   aar            — the `.aar` an android import wraps,
#   klib           — the precompiled library a klib/wasmjs import wraps,
#   cinterop_klibs — the C-interop klibs of a native variant, IN MANIFEST
#                    ORDER (each becomes its own target, in that order).
def class_path_jar(variant):
    return artifact_of_type(variant, "ClasspathJar")

def aar(variant):
    return artifact_of_type(variant, "Aar")

def klib(variant):
    return artifact_of_type(variant, "Klib")

def cinterop_klibs(variant):
    """The C-interop klibs of a native variant, in the manifest's order."""
    return artifacts_of_type(variant, "CInteropKlib")

# -----------------------------------------------------------------------------
# source_jar(variant) — THE plain `sources` source jar of a variant, or None.
#
# Why "the plain": a variant may publish several source-like jars —
# coroutines ships both `foo-sources.jar` and `foo-samples-sources.jar`. The
# classifier is sniffed from the file name via naming.bzl; only exactly
# `sources` counts as the source jar, the rest are ignored (they still get
# downloaded as artifacts — repositories.bzl keys them by file name — but no
# import target wires them). Several `sources` jars would be a resolver bug
# and fail, mirroring artifact_of_type's invariant.
# -----------------------------------------------------------------------------
def source_jar(variant):
    """The `sources`-classifier source jar of a variant, or None when it publishes none.

    A variant may publish several source-like jars (e.g. `foo-1.0-sources.jar` and
    `foo-1.0-samples-sources.jar`): only the plain `sources` classifier is the source jar.
    """
    candidates = [
        artifact
        for artifact in artifacts_of_type(variant, "SourceJar")
        if artifact_classifier(basename_from_url(artifact["urls"][0]), artifact["artifactId"], artifact["version"]) == "sources"
    ]
    if len(candidates) > 1:
        fail("Library %s has %s source jars for platform %s, expected at most one" % (
            variant["id"],
            len(candidates),
            variant["platform"],
        ))
    return candidates[0] if candidates else None

# -----------------------------------------------------------------------------
# redirects(variant) — whether a variant carries no artifact at all, only
# dependency edges.
#
# The Compose case: `org.jetbrains.compose.runtime:runtime` publishes nothing
# for Android itself; its Android variant merely lists the AndroidX
# publications as dependencies. The hub repository materializes it as a
# sourceless group target standing in front of those dependencies, so a
# consumer depending on the Compose target transitively gets AndroidX —
# Gradle lens: exactly what a module replacement / alias does in a resolution
# strategy, except here the RESOLVER computed the edge and we just honor it.
# -----------------------------------------------------------------------------
def redirects(variant):
    """Whether the variant carries no artifact, only dependencies (a redirect, e.g. JetBrains Compose → AndroidX)."""
    return not variant["artifacts"]
