"""Unit tests of the pure parts of `rules/resolver.bzl` and `rules/repositories.bzl`."""

# =============================================================================
# TUTORIAL — tests/resolver_test.bzl: pure parts only, fakes for contexts.
#
# Most of resolver.bzl needs a real `module_ctx` (process execution,
# downloads, the module graph) — untestable without a live Bazel
# evaluation, which is what examples/facts-behavior.sh covers end to
# end. What remains here are the PURE functions:
#   * host_key — normalization of Bazel's os/arch spellings (the fake
#     context is two nested structs: host_key reads only
#     module_ctx.os.name/.arch, so THAT is all it gets — the duck-typing
#     idiom again; the test feeds the real spellings Bazel reports,
#     including "mac os x" and "Windows Server"),
#   * duration_to_millis — the Bazel duration syntax parsing,
#   * the naming/label functions of repositories.bzl: artifact and npm
#     repository names and the labels hubs reference them by — the
#     contract the generated BUILD files bake in, so a change here is a
#     breaking change caught by the test, not by a broken build.
# =============================================================================

load("@bazel_skylib//lib:unittest.bzl", "asserts", "unittest")
load(
    "//rules:repositories.bzl",
    "artifact_label",
    "artifact_repository_name",
    "npm_label",
    "npm_repository_name",
)
load(
    "//rules:resolver.bzl",
    "duration_to_millis",
    "host_key",
)

# The fake module_ctx: exactly the members host_key reads, with the
# varied real-world spellings of os.name and os.arch.
def _host_key_test_impl(ctx):
    env = unittest.begin(ctx)

    def host_of(os_name, arch):
        return host_key(struct(os = struct(name = os_name, arch = arch)))

    asserts.equals(env, "macos_arm64", host_of("mac os x", "aarch64"))
    asserts.equals(env, "macos_x64", host_of("Darwin", "x86_64"))
    asserts.equals(env, "linux_x64", host_of("linux", "amd64"))
    asserts.equals(env, "linux_arm64", host_of("Linux", "arm64"))
    asserts.equals(env, "windows_x64", host_of("windows", "x86_64"))
    asserts.equals(env, "windows_arm64", host_of("Windows Server", "arm64"))

    return unittest.end(env)

def _duration_to_millis_test_impl(ctx):
    env = unittest.begin(ctx)

    asserts.equals(env, 500, duration_to_millis("500ms", "test"))
    asserts.equals(env, 10000, duration_to_millis("10s", "test"))
    asserts.equals(env, 1800000, duration_to_millis("30m", "test"))
    asserts.equals(env, 3600000, duration_to_millis("1h", "test"))
    asserts.equals(env, 86400000, duration_to_millis("1d", "test"))
    asserts.equals(env, 0, duration_to_millis("0", "test"))

    return unittest.end(env)

# Locks in: artifact repository names and labels — the classifier suffix
# keeping sources jars in their own repositories, the `_http` suffix, and
# the `//file:file` target of http_file repositories.
def _artifact_repository_name_test_impl(ctx):
    env = unittest.begin(ctx)

    jar = {"groupId": "io.ktor", "artifactId": "ktor-client-core-jvm", "version": "3.6.0", "urls": ["https://example.com/ktor-client-core-jvm-3.6.0.jar"]}
    sources = {"groupId": "io.ktor", "artifactId": "ktor-client-core-jvm", "version": "3.6.0", "urls": ["https://example.com/ktor-client-core-jvm-3.6.0-sources.jar"]}

    asserts.equals(
        env,
        "kmp_deps_io_ktor_ktor_client_core_jvm_3_6_0_http",
        artifact_repository_name("kmp_deps", jar),
    )
    asserts.equals(
        env,
        "kmp_deps_io_ktor_ktor_client_core_jvm_3_6_0_sources_http",
        artifact_repository_name("kmp_deps", sources),
    )
    asserts.equals(
        env,
        "@kmp_deps_io_ktor_ktor_client_core_jvm_3_6_0_http//file:file",
        artifact_label("kmp_deps", jar),
    )

    return unittest.end(env)

# Locks in: npm repository names and the `//:package` label of the
# injected npm.BUILD.bazel (dashes in package names sanitized).
def _npm_repository_name_test_impl(ctx):
    env = unittest.begin(ctx)

    package = {"name": "js-joda-time", "version": "3.2.0"}
    asserts.equals(
        env,
        "kmp_deps_npm_js_joda_time_3_2_0_http",
        npm_repository_name("kmp_deps", package),
    )
    asserts.equals(
        env,
        "@kmp_deps_npm_js_joda_time_3_2_0_http//:package",
        npm_label("kmp_deps", package),
    )

    return unittest.end(env)

host_key_test = unittest.make(_host_key_test_impl)
duration_to_millis_test = unittest.make(_duration_to_millis_test_impl)
artifact_repository_name_test = unittest.make(_artifact_repository_name_test_impl)
npm_repository_name_test = unittest.make(_npm_repository_name_test_impl)

def resolver_test_suite(name):
    unittest.suite(
        name,
        host_key_test,
        duration_to_millis_test,
        artifact_repository_name_test,
        npm_repository_name_test,
    )
