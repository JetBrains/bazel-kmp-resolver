"""Caching of resolutions through Bazel module extension facts.

Fresh resolutions are stored in `module_ctx.facts` keyed by [resolution_fact_key]; a later
evaluation with the same key reuses the stored manifest JSON without running the resolver. Facts
live in `MODULE.bazel.lock`, survive `bazel clean`, and are not invalidated by extension code
changes, so the key itself carries everything that determines the stored value: the schema
constants, the install's name and inputs, the resolver pin, and the Node.js/npm archive pins
for `wasmjs`. `fetch_sources`, import rule labels, and credentials affect downloads or
materialization.
"""

# =============================================================================
# TUTORIAL — rules/facts.bzl: the caching model
#
# THE PROBLEM: the kmp extension runs the resolver, which does network I/O
# and takes real time. Bazel re-evaluates a module extension whenever its
# inputs change, and `bazel clean` wipes caches — re-resolving every time
# would make every build slow and non-hermetic.
#
# THE MECHANISM: since Bazel 9.0.0, a module extension can persist a
# string-keyed dict of JSON values into the module lockfile. The extension
# hands them to Bazel via `extension_metadata(facts = {...})`; a later
# evaluation reads them back through `module_ctx.facts[key]` (get / `in`
# only — facts cannot be enumerated). Facts live in MODULE.bazel.lock, so
# they survive `bazel clean` and even `bazel clean --expunge` (which deletes
# the whole output base but not the lockfile).
#
# Gradle lens: a configuration cache — except YOU own the cache key. The
# stored manifest is the compiled configuration; the fact key below is its
# fingerprint.
#
# THE RULE THE KEY MUST OBEY: facts are NOT invalidated when the extension's
# CODE changes — only when the key changes. So
# the key must carry everything that determines the stored value:
#   * the two schema constants below — our own code/version pins,
#   * everything the user declared (the install's inputs),
#   * the resolver release version and all declared checksums, or the host
#     and label for a local resolver. Each local fact stores the manifest under
#     the SHA-256 of the local binary, which is checked before reuse.
#   * the Node.js version and archive checksums, for wasmjs installs.
#     The archives include npm, which resolves the klibs' npm dependencies.
#
# WHAT IS DELIBERATELY *NOT* IN THE KEY — things that never change what the
# resolver computes:
#   * fetch_sources — materialization only: whether source jars are wired
#     into the import targets,
#   * the import-rule labels — which rules the generated BUILD files load,
#   * credentials — auth changes what you may DOWNLOAD, never what the
#     resolution IS.
# Bazel loads the chosen import rules from the generated hub's BUILD file.
#
# Bazel stores facts by extension ID, separate from the per-host extension
# evaluations. An evaluation returns the facts it wants to keep.
# =============================================================================

# The version of the FACT KEY itself. Bump when the key's composition changes
# (a field added or removed): old keys then simply never match again, and
# everything re-resolves once.
RESOLUTION_FACTS_SCHEMA = "rules_kotlin_dependencies.resolution.v2"

# The version of the stored VALUE — the manifest JSON the resolver emits.
# Facts survive extension-code changes, so if the code that READS the stored
# manifest changes shape (this file's contract with rules/manifest.bzl),
# bumping this invalidates every stored value. The two constants together
# make stale caches impossible without a manual global reset.
MANIFEST_SCHEMA_VERSION = "manifest.v1"

# A resolution the resolver does not need to compute: an install without
# artifacts. Why bother at all? An install always gets its per-platform
# repositories — because a consumer may `use_repo(kmp, "kmp_deps_jvm")` and
# reference targets in it even when the install resolves nothing, and Bazel
# evaluation is lazy: an `use_repo`'d repository that a build references but
# that does not exist is an error. Serving a structurally valid, empty
# manifest keeps those repositories (and their alias targets) well-defined.
EMPTY_RESOLUTION_JSON = json.encode({
    "askedCoordinates": [],
    "askedRepositories": [],
    "libraries": {},
})

# -----------------------------------------------------------------------------
# resolution_fact_key(install, resolver_identity, node_identity) — the cache key
# of one install's resolution.
#
# The key is json.encode of a LIST: a canonical, deterministic string built
# from the validated install (see rules/extensions.bzl for the validation and
# the meaning of each field). Order-sensitive inputs keep their declared
# order in the key:
#   * artifacts — declared order is user intent,
#   * repositories — lookup order genuinely changes the resolution,
# while order-insensitive inputs are normalized sorted:
#   * platforms — flags to the resolver, order irrelevant,
#   * substitutions, npm overrides — dicts, and Starlark dict iteration is
#     INSERTION order (two equal dicts can iterate differently), so sorted
#     keys make the encoding canonical.
#
# Empty installs use EMPTY_RESOLUTION_JSON directly. node_identity is
# supplied only for wasmjs installs.
# -----------------------------------------------------------------------------
def resolution_fact_key(install, resolver_identity, node_identity = None):
    """Returns the fact key for a validated, nonempty install and its tool pins."""
    return json.encode([
        RESOLUTION_FACTS_SCHEMA,
        MANIFEST_SCHEMA_VERSION,
        install.name,
        resolver_identity,
        sorted(install.platforms),
        install.artifacts,
        install.repositories,
        sorted_dict_items(install.substitutions),
        sorted_dict_items(install.npm_package_version_overrides),
        install.npm_registry,
        node_identity,
    ])

# -----------------------------------------------------------------------------
# sorted_dict_items(values) — a dict as a sorted [key, value] list.
#
# Starlark dicts iterate in insertion order, not sorted order. Encoding a
# dict directly into the fact key would make two semantically equal installs
# produce different keys whenever their dicts were built in different orders.
# Sorting by key first makes the encoding canonical: equal inputs, equal key.
# -----------------------------------------------------------------------------
def sorted_dict_items(values):
    return [[key, values[key]] for key in sorted(values.keys())]
