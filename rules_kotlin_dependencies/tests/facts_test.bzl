"""Unit tests of `rules/facts.bzl`: the resolution fact key must change with everything that changes
the stored resolution, and nothing else."""

# =============================================================================
# TUTORIAL — tests/facts_test.bzl: locking in the CACHE KEY contract.
#
# The fact key (rules/facts.bzl) is the whole caching correctness story,
# so its test pins two directions:
#   * DETERMINISM — semantically equal inputs produce the EQUAL key
#     (platform order shuffled, dicts built differently); otherwise a
#     harmless reorder would silently re-run the resolver,
#   * INVALIDATION — every input that changes the stored VALUE changes
#     the key: the resolver binary's sha256 (the fix for intellij's
#     hand-bumped "resolution.v39"), each declaration field, the install
#     name, and — for wasmjs — the pinned Node.js/npm archives.
# And the schema constants must appear in the key, so key-composition
# changes invalidate old entries.
#
# THE `_install` HELPER below is the testing idiom worth remembering: the
# real install is a validated STRUCT (extensions.bzl's _validated_install);
# `struct(**overrides)` forges one without any tag or Bazel context —
# Starlark's duck typing at work, the same trick resolver_test.bzl uses
# for module_ctx.
# =============================================================================

load("@bazel_skylib//lib:unittest.bzl", "asserts", "unittest")
load(
    "//rules:facts.bzl",
    "EMPTY_RESOLUTION_JSON",
    "MANIFEST_SCHEMA_VERSION",
    "RESOLUTION_FACTS_SCHEMA",
    "resolution_fact_key",
)

# A minimal valid install struct, with per-test overrides. Mirrors the
# field set of extensions.bzl's _validated_install (the fields the key
# reads); struct(**dict) spreads the defaults and the overrides into one
# struct.
def _install(**overrides):
    attributes = dict(
        name = "kmp_deps",
        dependencies = ["org.example:lib:1.0"],
        platforms = ["jvm"],
        repositories = ["https://example.com/maven"],
        substitutions = {},
        npm_package_version_overrides = {},
        npm_registry = "",
    )
    attributes.update(overrides)
    return struct(**attributes)

def _determinism_test_impl(ctx):
    env = unittest.begin(ctx)

    # Same inputs, same key: platforms are normalized sorted, dictionaries keyed sorted.
    first = resolution_fact_key(_install(platforms = ["jvm", "android"]), "sha")
    second = resolution_fact_key(_install(platforms = ["android", "jvm"]), "sha")
    asserts.equals(env, first, second)

    # The key embeds its schema constants.
    asserts.true(env, RESOLUTION_FACTS_SCHEMA in first, "the fact key carries the schema")
    asserts.true(env, MANIFEST_SCHEMA_VERSION in first, "the fact key carries the manifest schema")

    asserts.equals(
        env,
        json.encode([
            RESOLUTION_FACTS_SCHEMA,
            MANIFEST_SCHEMA_VERSION,
            "kmp_deps",
            "sha",
            ["jvm"],
            ["org.example:lib:1.0"],
            ["https://example.com/maven"],
            [],
            [],
            "",
            None,
        ]),
        resolution_fact_key(_install(), "sha"),
        "renaming the field preserves the fact-key layout",
    )

    return unittest.end(env)

def _invalidation_test_impl(ctx):
    env = unittest.begin(ctx)

    base = resolution_fact_key(_install(), "sha-1")

    # A resolver binary change re-resolves.
    asserts.true(env, base != resolution_fact_key(_install(), "sha-2"), "the resolver sha256 is in the key")

    # A dependency definition change re-resolves.
    asserts.true(env, base != resolution_fact_key(_install(dependencies = ["org.example:lib:2.0"]), "sha-1"), "the dependencies are in the key")
    asserts.true(env, base != resolution_fact_key(_install(platforms = ["jvm", "wasmjs"]), "sha-1"), "the platforms are in the key")
    asserts.true(env, base != resolution_fact_key(_install(repositories = ["https://example.com/maven", "https://example.com/other"]), "sha-1"), "the repositories are in the key")
    asserts.true(env, base != resolution_fact_key(_install(substitutions = {"org.example:lib": "org.example:lib-shim:1.0"}), "sha-1"), "the substitutions are in the key")
    asserts.true(env, base != resolution_fact_key(_install(npm_package_version_overrides = {"x": "1.0"}), "sha-1"), "the npm overrides are in the key")
    asserts.true(env, base != resolution_fact_key(_install(npm_registry = "https://npm.example.com"), "sha-1"), "the npm registry is in the key")

    # Another install resolves under its own key.
    asserts.true(env, base != resolution_fact_key(_install(name = "other_deps"), "sha-1"), "the install name is in the key")

    # The pinned Node.js/npm distribution is in the wasmjs key.
    install = _install(platforms = ["wasmjs"])
    wasmjs = resolution_fact_key(install, "sha-1", ["22.22.2", [["linux-x64", "node-sha-1"]]])
    asserts.true(env, wasmjs != resolution_fact_key(install, "sha-1", ["22.22.2", [["linux-x64", "node-sha-2"]]]))

    return unittest.end(env)

# Locks in: the empty resolution is structurally a manifest — what
# empty-artifact installs feed to decode() and materialization.
def _empty_resolution_test_impl(ctx):
    env = unittest.begin(ctx)

    asserts.equals(
        env,
        {"askedCoordinates": [], "askedRepositories": [], "libraries": {}},
        json.decode(EMPTY_RESOLUTION_JSON),
    )

    return unittest.end(env)

determinism_test = unittest.make(_determinism_test_impl)
invalidation_test = unittest.make(_invalidation_test_impl)
empty_resolution_test = unittest.make(_empty_resolution_test_impl)

def facts_test_suite(name):
    unittest.suite(
        name,
        determinism_test,
        invalidation_test,
        empty_resolution_test,
    )
