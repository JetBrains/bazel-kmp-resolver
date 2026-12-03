"""Unit tests of `rules/manifest.bzl` against an inline manifest covering every artifact kind."""

# =============================================================================
# TUTORIAL — tests/manifest_test.bzl: the decoder against a full manifest.
#
# The resolver's manifest is a cross-REPOSITORY contract (the resolver
# writes it, these rules read it), so the decoder's tests work against an
# INLINE fixture rather than a resolver run: no network, no binary, and
# — the real point — the fixture can be crafted to cover EVERY artifact
# kind in one library. (The real golden manifests live in the resolver
# repo's testResources/manifest-*.json; this fixture is their distilled
# shape.)
#
# WHAT THE FIXTURE COVERS, one library (org.example:lib:1.0) with:
#   * a jvm variant: ClasspathJar + TWO SourceJars (the sources vs
#     samples-sources disambiguation case),
#   * an android variant: an Aar (exposing it via a variant module
#     distinct from the umbrella id),
#   * a wasm_js variant (note the manifest spelling!): a Klib + an "Npm"
#     package (note the capital N!),
#   * an ios_arm64 variant: a Klib + a CInteropKlib,
#   * a linux_x64 variant: NO artifacts, but a dependency edge,
# plus a second library (dep) resolving only on the jvm — the ordinary
# dependency-edge case.
#
# THE TESTS then pin the accessors' behavior on that fixture: platform
# name translation, variant lookup (incl. the None case), the per-kind
# artifact accessors, and the source-jar classifier pick.
# =============================================================================

load("@bazel_skylib//lib:unittest.bzl", "asserts", "unittest")
load(
    "//rules:manifest.bzl",
    "PLATFORMS",
    "aar",
    "class_path_jar",
    "cli_platform",
    "cinterop_klibs",
    "decode",
    "klib",
    "maven_artifacts",
    "manifest_platform",
    "npm_packages",
    "platform_variant",
    "source_jar",
)

_MANIFEST_JSON = """
{
  "askedCoordinates": ["org.example:lib:1.0"],
  "askedRepositories": ["https://example.com/maven"],
  "libraries": {
    "org.example:lib:1.0": {
      "id": "org.example:lib:1.0",
      "variants": [
        {
          "platform": "jvm",
          "id": "org.example:lib:1.0",
          "variantId": "org.example:lib-jvm:1.0",
          "dependencies": ["org.example:dep"],
          "exportedDependencies": [],
          "artifacts": [
            {
              "type": "ClasspathJar",
              "integrity": "sha256-jar",
              "groupId": "org.example",
              "artifactId": "lib-jvm",
              "version": "1.0",
              "urls": ["https://example.com/maven/org/example/lib-jvm/1.0/lib-jvm-1.0.jar"]
            },
            {
              "type": "SourceJar",
              "integrity": "sha256-samples",
              "groupId": "org.example",
              "artifactId": "lib-jvm",
              "version": "1.0",
              "urls": ["https://example.com/maven/org/example/lib-jvm/1.0/lib-jvm-1.0-samples-sources.jar"]
            },
            {
              "type": "SourceJar",
              "integrity": "sha256-sources",
              "groupId": "org.example",
              "artifactId": "lib-jvm",
              "version": "1.0",
              "urls": ["https://example.com/maven/org/example/lib-jvm/1.0/lib-jvm-1.0-sources.jar"]
            }
          ]
        },
        {
          "platform": "android",
          "id": "org.example:lib:1.0",
          "variantId": "org.example:lib-android:1.0",
          "dependencies": [],
          "exportedDependencies": ["org.example:dep"],
          "artifacts": [
            {
              "type": "Aar",
              "integrity": "sha256-aar",
              "groupId": "org.example",
              "artifactId": "lib-android",
              "version": "1.0",
              "urls": ["https://example.com/maven/org/example/lib-android/1.0/lib-android-1.0.aar"]
            }
          ]
        },
        {
          "platform": "wasm_js",
          "id": "org.example:lib:1.0",
          "variantId": "org.example:lib-wasm-js:1.0",
          "dependencies": [],
          "exportedDependencies": [],
          "artifacts": [
            {
              "type": "Klib",
              "integrity": "sha256-klib",
              "groupId": "org.example",
              "artifactId": "lib-wasm-js",
              "version": "1.0",
              "urls": ["https://example.com/maven/org/example/lib-wasm-js/1.0/lib-wasm-js-1.0.klib"]
            },
            {
              "type": "Npm",
              "name": "js-joda-time",
              "version": "3.2.0",
              "url": "https://registry.npmjs.org/js-joda-time/-/js-joda-time-3.2.0.tgz",
              "integrity": "sha512-npm"
            }
          ]
        },
        {
          "platform": "ios_arm64",
          "id": "org.example:lib:1.0",
          "variantId": "org.example:lib-ios:1.0",
          "dependencies": ["org.example:dep"],
          "exportedDependencies": [],
          "artifacts": [
            {
              "type": "Klib",
              "integrity": "sha256-klib",
              "groupId": "org.example",
              "artifactId": "lib-ios",
              "version": "1.0",
              "urls": ["https://example.com/maven/org/example/lib-ios/1.0/lib-ios-1.0.klib"]
            },
            {
              "type": "CInteropKlib",
              "integrity": "sha256-cinterop",
              "groupId": "org.example",
              "artifactId": "lib-ios-cinterop",
              "version": "1.0",
              "urls": ["https://example.com/maven/org/example/lib-ios/1.0/lib-ios-cinterop-1.0.klib"]
            }
          ]
        },
        {
          "platform": "linux_x64",
          "id": "org.example:lib:1.0",
          "variantId": "org.example:lib-linux:1.0",
          "dependencies": ["org.example:dep"],
          "exportedDependencies": [],
          "artifacts": []
        }
      ]
    },
    "org.example:dep:1.0": {
      "id": "org.example:dep:1.0",
      "variants": [
        {
          "platform": "jvm",
          "id": "org.example:dep:1.0",
          "variantId": "org.example:dep:1.0",
          "dependencies": [],
          "exportedDependencies": [],
          "artifacts": [
            {
              "type": "ClasspathJar",
              "integrity": "sha256-jar",
              "groupId": "org.example",
              "artifactId": "dep",
              "version": "1.0",
              "urls": ["https://example.com/maven/org/example/dep/1.0/dep-1.0.jar"]
            }
          ]
        }
      ]
    }
  }
}
"""

# Decoded fresh per test (tests stay independent); decode() also runs the
# structural validation on the fixture, so a fixture that stops matching
# the schema fails loudly rather than corrupting assertions.
def _decoded_manifest():
    return decode(_MANIFEST_JSON)

# Locks in: the CLI↔manifest platform translation, the locked platform
# list, and its size (22 — the resolver's CliNameTest keeps the other
# side of that count in step).
def _platform_names_test_impl(ctx):
    env = unittest.begin(ctx)

    asserts.equals(env, "wasm_js", manifest_platform("wasmjs"))
    asserts.equals(env, "wasmjs", cli_platform("wasm_js"))
    asserts.equals(env, "jvm", manifest_platform("jvm"))
    asserts.equals(env, "ios_arm64", manifest_platform("ios_arm64"))

    asserts.true(env, "wasmjs" in PLATFORMS, "wasmjs is a platform")
    asserts.true(env, "jvm" in PLATFORMS, "jvm is a platform")
    asserts.true(env, "android" in PLATFORMS, "android is a platform")
    asserts.true(env, "ios_simulator_arm64" in PLATFORMS, "ios_simulator_arm64 is a platform")
    asserts.equals(env, 22, len(PLATFORMS))

    return unittest.end(env)

# Locks in: per-platform variant lookup by CLI name, including the
# wasmjs→wasm_js translation and the None for a platform the library
# does not publish.
def _platform_variant_test_impl(ctx):
    env = unittest.begin(ctx)

    library = _decoded_manifest()["libraries"]["org.example:lib:1.0"]

    # The `wasmjs` platform is written `wasm_js` in the manifest.
    asserts.equals(env, "org.example:lib-wasm-js:1.0", platform_variant(library, "wasmjs")["variantId"])
    asserts.equals(env, "org.example:lib-jvm:1.0", platform_variant(library, "jvm")["variantId"])
    asserts.equals(env, "org.example:lib-ios:1.0", platform_variant(library, "ios_arm64")["variantId"])

    # A library absent from the platform resolves to no variant.
    asserts.equals(env, None, platform_variant(library, "macos_arm64"))

    return unittest.end(env)

# Locks in: the per-kind artifact accessors on every variant shape of
# the fixture — the dual-source-jar pick, the Aar, the klib+Npm split,
# the cinterops, and the dependency-only variant.
def _artifacts_test_impl(ctx):
    env = unittest.begin(ctx)

    library = _decoded_manifest()["libraries"]["org.example:lib:1.0"]
    jvm = platform_variant(library, "jvm")
    android = platform_variant(library, "android")
    wasmjs = platform_variant(library, "wasmjs")
    ios = platform_variant(library, "ios_arm64")
    linux = platform_variant(library, "linux_x64")

    # JVM: a jar and its sources; of two source-like jars, the plain `sources` classifier is the source jar.
    asserts.equals(env, "sha256-jar", class_path_jar(jvm)["integrity"])
    asserts.equals(env, "lib-jvm-1.0-sources.jar", source_jar(jvm)["urls"][0].rsplit("/", 1)[-1])
    asserts.equals(env, 3, len(maven_artifacts(jvm)))

    # Android: an `.aar`, exposed by the variant of a library that publishes no jar.
    asserts.equals(env, "sha256-aar", aar(android)["integrity"])
    asserts.equals(env, None, class_path_jar(android))

    # WasmJS: the klib plus its NPM packages; the NPM package is not a Maven artifact.
    asserts.equals(env, "sha256-klib", klib(wasmjs)["integrity"])
    asserts.equals(env, 1, len(npm_packages(wasmjs)))
    asserts.equals(env, "js-joda-time", npm_packages(wasmjs)[0]["name"])
    asserts.equals(env, 1, len(maven_artifacts(wasmjs)))

    # A konan target: the klib and its C-interop klib.
    asserts.equals(env, "sha256-klib", klib(ios)["integrity"])
    asserts.equals(env, 1, len(cinterop_klibs(ios)))

    # A dependency-only variant has no artifact for any accessor to return.
    asserts.equals(env, ["org.example:dep"], linux["dependencies"])
    asserts.equals(env, [], maven_artifacts(linux))
    asserts.equals(env, [], npm_packages(linux))
    asserts.equals(env, None, class_path_jar(linux))
    asserts.equals(env, None, source_jar(linux))
    asserts.equals(env, None, aar(linux))
    asserts.equals(env, None, klib(linux))
    asserts.equals(env, [], cinterop_klibs(linux))

    return unittest.end(env)

platform_names_test = unittest.make(_platform_names_test_impl)
platform_variant_test = unittest.make(_platform_variant_test_impl)
artifacts_test = unittest.make(_artifacts_test_impl)

def manifest_test_suite(name):
    unittest.suite(
        name,
        platform_names_test,
        platform_variant_test,
        artifacts_test,
    )
