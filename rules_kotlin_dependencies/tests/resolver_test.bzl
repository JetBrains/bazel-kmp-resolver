"""Unit tests of the pure parts of `rules/resolver.bzl` and `rules/repositories.bzl`."""

# =============================================================================
# TUTORIAL — tests/resolver_test.bzl: pure parts only, fakes for contexts.
#
# Most of resolver.bzl needs a real `module_ctx` (process execution,
# downloads, the module graph) — untestable without a live Bazel
# evaluation, which is what examples/facts-behavior.py covers end to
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
    "node_pin",
    "resolver_identity",
    "resolver_binary",
    "resolver_pin",
    "resolver_url_map",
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

def _download_arguments(pin):
    arguments = {}

    def download(url, output, sha256, executable):
        arguments.update({
            "url": url,
            "output": output,
            "sha256": sha256,
            "executable": executable,
        })

    def path(value):
        return value

    resolver_binary(struct(download = download, path = path), pin)
    return arguments

def _resolver_url_test_impl(ctx):
    env = unittest.begin(ctx)
    linux_sha256 = "a" * 64
    default_tag = struct(url = {}, sha256 = {})
    default_urls = resolver_url_map(default_tag)
    asserts.equals(env, "https://cache-redirector.jetbrains.com/github.com/JetBrains/bazel-kmp-resolver/releases/download/0.5.0/bazel-kmp-resolver-linux-x64", default_urls["linux_x64"])
    asserts.equals(env, "https://cache-redirector.jetbrains.com/github.com/JetBrains/bazel-kmp-resolver/releases/download/0.5.0/bazel-kmp-resolver-windows-x64.exe", default_urls["windows_x64"])
    asserts.equals(env, default_urls["windows_x64"], default_urls["windows_arm64"])
    asserts.true(env, resolver_identity(default_tag, "linux_x64", default_urls) != resolver_identity(default_tag, "macos_x64", default_urls))

    resolver_url = "http://example.test/resolver"
    resolver_tag = struct(
        url = {"linux-x64": resolver_url, "windows-x64": resolver_url},
        sha256 = {"linux-x64": linux_sha256},
    )
    urls = resolver_url_map(resolver_tag)
    asserts.equals(env, resolver_url, urls["linux_x64"])
    asserts.equals(env, resolver_url, urls["windows_arm64"])
    linux = resolver_pin(None, resolver_tag, "linux_x64", urls)
    asserts.equals(env, ["url", "linux_x64", resolver_url, linux_sha256], linux.identity)
    asserts.equals(env, resolver_url, _download_arguments(linux)["url"])
    asserts.equals(env, linux_sha256, _download_arguments(linux)["sha256"])

    unpinned = resolver_pin(None, default_tag, "macos_arm64", default_urls)
    asserts.equals(env, "", unpinned.sha256)
    asserts.equals(env, default_urls["macos_arm64"], _download_arguments(unpinned)["url"])
    return unittest.end(env)

def _node_pin_test_impl(ctx):
    env = unittest.begin(ctx)
    default_tag = struct(node_version = "", node_sha256 = {})
    linux = node_pin(default_tag, "linux_x64")
    windows = node_pin(default_tag, "windows_arm64")
    asserts.equals(env, linux.identity, windows.identity)
    asserts.equals(env, "node-v22.22.2-linux-x64.tar.xz", linux.archive)
    asserts.equals(env, "node-v22.22.2-win-arm64.zip", windows.archive)

    # Same Node version with a different archive can ship different npm bytes.
    custom = node_pin(struct(
        node_version = linux.version,
        node_sha256 = {"linux-x64": "c" * 64},
    ), "linux_x64")
    asserts.equals(env, linux.archive, custom.archive)
    asserts.true(env, linux.identity != custom.identity)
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
        "kmp_deps.io_ktor_ktor_client_core_jvm_3_6_0_http",
        artifact_repository_name("kmp_deps", jar),
    )
    asserts.equals(
        env,
        "kmp_deps.io_ktor_ktor_client_core_jvm_3_6_0_sources_http",
        artifact_repository_name("kmp_deps", sources),
    )
    asserts.equals(
        env,
        "@kmp_deps.io_ktor_ktor_client_core_jvm_3_6_0_http//file:file",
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
        "kmp_deps.npm_js_joda_time_3_2_0_http",
        npm_repository_name("kmp_deps", package),
    )
    asserts.equals(
        env,
        "@kmp_deps.npm_js_joda_time_3_2_0_http//:package",
        npm_label("kmp_deps", package),
    )

    return unittest.end(env)

host_key_test = unittest.make(_host_key_test_impl)
resolver_url_test = unittest.make(_resolver_url_test_impl)
node_pin_test = unittest.make(_node_pin_test_impl)
duration_to_millis_test = unittest.make(_duration_to_millis_test_impl)
artifact_repository_name_test = unittest.make(_artifact_repository_name_test_impl)
npm_repository_name_test = unittest.make(_npm_repository_name_test_impl)

def resolver_test_suite(name):
    unittest.suite(
        name,
        host_key_test,
        resolver_url_test,
        node_pin_test,
        duration_to_millis_test,
        artifact_repository_name_test,
        npm_repository_name_test,
    )
