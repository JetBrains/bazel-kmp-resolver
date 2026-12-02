"""Registration of the artifact repositories of a resolution, ported from intellij-community's
`fleet/build/rules/kmp.bzl` and adapted to the resolver's polymorphic manifest.

Every Maven artifact becomes one `http_file` repository shared by the per-platform hub repositories;
every NPM package of a `wasm_js` variant becomes one `http_archive` repository of its registry
tarball. Repository names are prefixed with the install's name, so several installs can resolve
different versions of the same module without colliding; Bazel's repository cache dedupes the
actual downloads.
"""

# =============================================================================
# TUTORIAL — rules/repositories.bzl: the artifact layer
#
# THE TWO-LAYER REPOSITORY ARCHITECTURE of a resolution:
#
#   artifact layer (THIS FILE)
#     One repository per downloaded FILE, created with Bazel's built-in
#     `http_file` (a single pinned file) or `http_archive` (a pinned, extracted
#     archive). Named `<install>.<g-a-v_...>_http`, pinned by an `integrity`
#     checksum. Platform-independent: one Maven artifact serves every hub.
#
#   hub layer (rules/materialize.bzl)
#     One repository per install × platform (`kmp_deps_jvm`), whose generated
#     BUILD file instantiates import rules pointing INTO the artifact layer.
#
# Gradle lens: the artifact layer is like Gradle's shared, content-addressed
# artifact cache; the hub layer is like one generated subproject per
# platform exposing classpath configurations built on that cache. The layers
# are decoupled: the same downloaded jar is referenced from every platform
# hub that needs it.
#
# WHAT http_file/http_archive DO: they are Bazel's built-in repository rules
# (not Starlark defined here) — "download URL(s), verify integrity, expose as
# a repository". The `integrity` strings come verbatim from the resolver's
# manifest and are W3C subresource integrity format (`sha256-<base64>` or
# `sha512-...`) — the same format Bazel's own downloads verify. A repository
# is generated ONCE and then aggressively cached: it re-downloads only when
# its declared inputs change (url/integrity), and its bytes are shared in
# Bazel's repository cache even across workspaces. So an artifact appearing
# in two installs costs two repository RULES but one download.
#
# WHY INSTALL-PREFIXED NAMES: two installs may resolve DIFFERENT VERSIONS of
# the same module (that is the point of multiple installs). Repository names
# are global per build, so `kmp_deps_..._1_10_2` and `other-deps_..._1_9_0`
# coexist; inside their own hub, each is unambiguous. Install names are
# already validated as Bazel repository-name characters and are kept verbatim
# here: sanitizing `a-b` to `a_b` would collide with a distinct `a_b` install.
#
# DETERMINISM DISCIPLINE: everything iterates over sorted keys and fails on
# collisions — a resolution that renders today must render byte-identically
# tomorrow, or Bazel's caching and the lockfile would thrash.
# =============================================================================

# http_file/http_archive: Bazel's built-in download-and-expose repository
# rules (see the banner above). Loading them from bazel_tools makes the
# dependency explicit.
load("@bazel_tools//tools/build_defs/repo:http.bzl", "http_archive", "http_file")
load(":manifest.bzl", "libraries", "maven_artifacts", "npm_packages", "platform_variant")
load(":naming.bzl", "artifact_classifier", "basename_from_url", "repository_name_part")

# -----------------------------------------------------------------------------
# register_artifact_repositories(install_name, resolution) — create every
# artifact repository of a resolution.
#
# Called once per install by the extension (rules/extensions.bzl), right
# after decoding. Two passes:
#   1. collect every Maven artifact of every variant of every library
#      (deduplicated — collect_artifacts), create one `http_file` per
#      artifact,
#   2. collect every npm package of every `wasm_js` variant (deduplicated
#      — collect_npm_packages), create one `http_archive` per package.
#
# The `used_names` map is a collision guard across BOTH passes: repository
# names are globally unique per build, and the naming scheme could collide
# for pathological inputs (e.g. an artifact whose classifier sneaks in
# another `-<version>`-looking suffix). A collision fails NAMING the two
# colliding keys, rather than silently overwriting one repository with
# another — the classic Bazel failure mode is a confusing "repository X
# generated twice with different contents".
#
# http_file specifics:
#   * `downloaded_file_path` — the file name the download lands as (the URL
#     basename; mirror URLs are expected to agree on it),
#   * `integrity` — verified on every download,
#   * the resulting repository exposes the file as `@<repo>//file:file` —
#     that is the label artifact_label() below computes.
# http_archive specifics:
#   * `strip_prefix = "package"` — npm registry tarballs wrap everything in
#     a `package/` root directory; stripping it makes the files directly
#     addressable,
#   * `build_file` — the BUILD file to inject into the repository (a repo
#     without one exposes nothing); ours is rules/npm.BUILD.bazel, defining
#     the `package` filegroup the hubs reference.
# -----------------------------------------------------------------------------
def register_artifact_repositories(install_name, resolution):
    """Creates the `http_file`/`http_archive` repositories of all artifacts of [resolution]."""
    artifacts = collect_artifacts(resolution)
    packages = collect_npm_packages(resolution)

    used_names = {}
    for artifact_key in sorted(artifacts.keys()):
        artifact = artifacts[artifact_key]
        urls = artifact["urls"]
        repo_name = artifact_repository_name(install_name, artifact)
        if repo_name in used_names and used_names[repo_name] != artifact_key:
            fail("Artifact repository name collision for '%s' and '%s': %s" % (
                used_names[repo_name],
                artifact_key,
                repo_name,
            ))
        used_names[repo_name] = artifact_key
        http_file(
            name = repo_name,
            downloaded_file_path = basename_from_url(urls[0]),
            integrity = artifact["integrity"],
            urls = urls,
        )

    for package_key in sorted(packages.keys()):
        package = packages[package_key]
        repo_name = npm_repository_name(install_name, package)
        if repo_name in used_names and used_names[repo_name] != package_key:
            fail("Artifact repository name collision for '%s' and '%s': %s" % (
                used_names[repo_name],
                package_key,
                repo_name,
            ))
        used_names[repo_name] = package_key
        http_archive(
            name = repo_name,
            url = package["url"],
            integrity = package["integrity"],
            # npm tarballs place the package content under a `package/` root directory.
            strip_prefix = "package",
            build_file = Label("//rules:npm.BUILD.bazel"),
        )

# -----------------------------------------------------------------------------
# collect_artifacts(resolution) — every Maven artifact of every variant of
# every library, keyed by `[groupId, artifactId, version, basename]`.
#
# The key is the dedup identity: the same GAV with the same FILE (the
# basename also encodes the classifier) appearing in several variants — or
# in several libraries, via substitutions — is ONE artifact and ONE
# `http_file`. The key is json.encode of a list (a canonical string) rather
# than a tuple, since Starlark dicts take only strings... actually only
# hashable keys, and tuples would work — but a JSON key doubles as a
# readable, stable identifier in error messages, which is why it is used.
#
# The integrity check inside _add_artifact is a CONSISTENCY proof: the same
# file declared with two different checksums means two resolver runs
# disagreed — a resolver bug, failing loudly here rather than producing a
# repository whose content depends on evaluation order.
# -----------------------------------------------------------------------------
def collect_artifacts(resolution):
    """Maven artifacts of all variants of all libraries, keyed by `[groupId, artifactId, version, basename]`.

    One `http_file` per artifact is shared by the platform hub repositories. The same artifact
    appearing in several variants (or libraries) must carry the same integrity, or the resolution
    is contradictory.
    """
    artifacts = {}
    for library_id in sorted(libraries(resolution).keys()):
        library = libraries(resolution)[library_id]
        for variant in library["variants"]:
            for artifact in maven_artifacts(variant):
                _add_artifact(artifacts, library_id, artifact)
    return artifacts

def _add_artifact(artifacts, library_id, artifact):
    # The dedup key includes the basename (not just the GAV) so that a
    # library publishing several classified files — e.g. both
    # `foo-1.0-sources.jar` and `foo-1.0-samples-sources.jar` — gets a
    # repository per file.
    artifact_key = json.encode([
        artifact["groupId"],
        artifact["artifactId"],
        artifact["version"],
        basename_from_url(artifact["urls"][0]),
    ])
    existing = artifacts.get(artifact_key)
    if existing != None:
        if existing["integrity"] != artifact["integrity"]:
            fail("Artifact checksum collision for %s, declared by library %s" % (artifact_key, library_id))
        return
    artifacts[artifact_key] = artifact

# -----------------------------------------------------------------------------
# collect_npm_packages(resolution) — every npm package of every `wasm_js`
# variant, keyed by `[name, version]`.
#
# Only `wasm_js` variants carry npm artifacts (a wasmjs klib's embedded
# package.json declares its npm closure — the resolver resolved it and
# listed the packages here). Same dedup-and-verify discipline as the Maven
# side: a package appearing twice must agree on BOTH url and integrity —
# the npm registry serves content-addressed tarballs, so disagreement is a
# resolver bug.
# -----------------------------------------------------------------------------
def collect_npm_packages(resolution):
    """NPM packages of the `wasm_js` variants of all libraries, keyed by `[name, version]`."""
    packages = {}
    for library_id in sorted(libraries(resolution).keys()):
        library = libraries(resolution)[library_id]
        variant = platform_variant(library, "wasmjs")
        if variant == None:
            continue

        for package in npm_packages(variant):
            package_key = json.encode([package["name"], package["version"]])
            existing = packages.get(package_key)
            if existing != None:
                if existing["integrity"] != package["integrity"] or existing["url"] != package["url"]:
                    fail("NPM package resolution collision for %s, declared by library %s" % (package_key, library_id))
                continue
            packages[package_key] = package
    return packages

# -----------------------------------------------------------------------------
# artifact_repository_name(install_name, artifact) —
# `<install>.<group>_<artifact>_<version>[_<classifier>]_http`, e.g.
# `kmp_deps.io_ktor_ktor_client_core_jvm_3_6_0_http`.
#
# The dot separates the verbatim install name from sanitized Maven components.
# Since dots are removed from those components, the split is unambiguous even
# when either side contains underscores (e.g. install `a_b`, group `c` versus
# install `a`, group `b_c`). The `_http` suffix marks download repositories —
# a convention inherited from intellij that keeps them apart from the hub
# repositories in `bazel query` output). The classifier suffix — from the
# file name, via naming.bzl — is what keeps a library's sources jar and
# samples-sources jar in distinct repositories.
# -----------------------------------------------------------------------------
def artifact_repository_name(install_name, artifact):
    """`<install>.<group>_<artifact>_<version>[_<classifier>]_http`, e.g.
    `kmp_deps.io_ktor_ktor_client_core_jvm_3_6_0_http`."""
    artifact_id = artifact["artifactId"]
    version = artifact["version"]
    classifier = artifact_classifier(basename_from_url(artifact["urls"][0]), artifact_id, version)
    classifier_suffix = "" if not classifier else "_%s" % repository_name_part(classifier)
    return "%s.%s_%s_%s%s_http" % (
        install_name,
        repository_name_part(artifact["groupId"]),
        repository_name_part(artifact_id),
        repository_name_part(version),
        classifier_suffix,
    )

# -----------------------------------------------------------------------------
# npm_repository_name(install_name, package) —
# `<install>.npm_<name>_<version>_http`, e.g. `kmp_deps.npm_js_joda_core_3_2_0_http`.
#
# The npm segment in the middle prevents an npm package named like a Maven
# module from ever colliding with an artifact repository.
# -----------------------------------------------------------------------------
def npm_repository_name(install_name, package):
    """`<install>.npm_<name>_<version>_http`, e.g. `kmp_deps.npm_js_joda_core_3_2_0_http`."""
    return "%s.npm_%s_%s_http" % (
        install_name,
        repository_name_part(package["name"]),
        repository_name_part(package["version"]),
    )

# -----------------------------------------------------------------------------
# artifact_label / npm_label — how the hub repositories' generated BUILD
# files reference the artifact layer.
#
# A LABEL is Bazel's universal reference: `@repository//package:target`.
# These two functions compute the labels of the two repository flavors:
#   * http_file generates a repository whose BUILD exposes the downloaded
#     file as the target `//file:file` — hence `@<repo>//file:file`;
#   * the http_archive of an npm package uses OUR injected build file
#     (rules/npm.BUILD.bazel), which defines the `package` filegroup at the
#     repository root — hence `@<repo//:package`.
# The generated BUILD files bake these strings in verbatim (see
# rules/materialize.bzl) — the label is resolved by Bazel during analysis,
# which materializes the repository on demand.
# -----------------------------------------------------------------------------
def artifact_label(install_name, artifact):
    """The label of the `http_file` target serving an artifact."""
    return "@%s//file:file" % artifact_repository_name(install_name, artifact)

def npm_label(install_name, package):
    """The label of the `http_archive` target exposing an NPM package's files."""
    return "@%s//:package" % npm_repository_name(install_name, package)
