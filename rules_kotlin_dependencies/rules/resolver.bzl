"""Acquisition and invocation of the `bazel-kmp-resolver` binary, ported from intellij-community's
`fleet/build/rules/kmp.bzl`.

Resolver URLs default to the `0.5.0` release assets and can be overridden per host, with optional SHA-256
checksums. `file://` URLs watch and hash their local binary so replacing it invalidates its fact.
"""

# =============================================================================
# TUTORIAL — rules/resolver.bzl: acquiring and running the resolver
#
# WHEN THIS CODE RUNS: during MODULE RESOLUTION — before any BUILD file is
# parsed, before any rule is analyzed. The entry points here all receive a
# `module_ctx`: the API object Bazel hands to a module extension's
# implementation. It can
#   * read the declared tags of every module in the graph (module_ctx.modules,
#     used in rules/extensions.bzl),
#   * EXECUTE PROCESSES (module_ctx.execute) — how the resolver runs,
#   * DOWNLOAD files (module_ctx.download) — how the release binary arrives,
#   * read/write files in a per-evaluation scratch directory
#     (module_ctx.path / read / file),
#   * read the environment (module_ctx.os.environ) — restricted: builds must
#     not silently depend on the ambient environment, so variables must be
#     passed explicitly, e.g. `--repo_env=NETRC=...` in a bazelrc,
#   * persist facts (module_ctx.facts — see rules/facts.bzl).
#
# Gradle lens: all of this is like a Settings-plugin hook with teeth. The big
# difference from Gradle: this phase is aggressively CACHED — Bazel re-runs
# the extension only when its inputs change (module files, watched files,
# repo_env variables), and its whole result is pinned in the lockfile. That
# is why the code below splits hair over what is an input of the RESOLUTION
# (fact key material, see facts.bzl) versus merely an input of the DOWNLOAD
# (credentials, cache directories).
#
# WHAT THIS FILE DOES, top to bottom:
#   * maps the host OS/arch to a small key both the resolver's releases and
#     the Node.js distributions use (`linux_x64`, `macos_arm64`, ...),
#   * locates the resolver binary for THIS host: its default release URL or
#     a host-keyed URL override, optionally pinned by sha256,
#   * locates hermetic Node.js/npm for wasmjs installs,
#   * assembles the resolver's command line — flag names LOCKED by the
#     resolver's CliNameTest, so any rename here must go with a resolver
#     release,
#   * forwards credentials from NETRC and Bazel-style credential helpers,
#   * runs the resolver and returns its manifest JSON.
#
# THE BINARY ITSELF is built from this very repository (it is the repository
# root's Kotlin CLI, GraalVM-compiled). That is the pleasant loop here: the
# rules in this directory consume a binary compiled from the sources ten
# directories up.
# =============================================================================

# get_auth is Bazel's own NETRC-parsing helper — the same code path Bazel uses
# to authenticate ITS downloads. Loaded from bazel_tools, the pseudo-module
# always available to every build.
load("@bazel_tools//tools/build_defs/repo:utils.bzl", "get_auth")
load(":facts.bzl", "sorted_dict_items")

_RESOLVER_BINARY_URL_PREFIX = "https://cache-redirector.jetbrains.com/github.com/JetBrains/bazel-kmp-resolver/releases/download/%s"
_DEFAULT_RESOLVER_VERSION = "0.5.0"

# Release asset file names per host key; `windows_arm64` reuses the x64 asset, as GraalVM does not
# support ARM64 Windows and the publish workflow ships a single x64 binary.
#
# The cache-redirector prefix above is JetBrains' CDN in front of GitHub
# release assets — same bytes, cached closer to JetBrains CI. The asset names
# are the publish workflow's (see that repo's .github/workflows/publish.yml).
_RESOLVER_ASSET_BY_HOST = {
    "linux_arm64": "bazel-kmp-resolver-linux-arm64",
    "linux_x64": "bazel-kmp-resolver-linux-x64",
    "macos_arm64": "bazel-kmp-resolver-macos-arm64",
    "macos_x64": "bazel-kmp-resolver-macos-x64",
    "windows_x64": "bazel-kmp-resolver-windows-x64.exe",
    "windows_arm64": "bazel-kmp-resolver-windows-x64.exe",
}

# `url` and `sha256` dictionary keys of the resolver tag, per host. The tag spells keys
# with a dash (`macos-arm64`), internal host keys with an underscore; the
# resolver's release assets use the dashed form in their file names, so the
# tag follows the releases.
_SHA256_KEY_BY_HOST = {
    "linux_arm64": "linux-arm64",
    "linux_x64": "linux-x64",
    "macos_arm64": "macos-arm64",
    "macos_x64": "macos-x64",
    "windows_x64": "windows-x64",
    "windows_arm64": "windows-arm64",
}

_RESOLVER_HOSTS = [
    "linux_arm64",
    "linux_x64",
    "macos_arm64",
    "macos_x64",
    "windows_arm64",
    "windows_x64",
]
# The bundled npm CLI is run as `node npm-cli.js ...` on every host. The
# complete archive pins come from https://nodejs.org/dist/v22.22.2/SHASUMS256.txt.
_DEFAULT_NODE_VERSION = "22.22.2"
_DEFAULT_NODE_SHA256 = {
    "linux-arm64": "e9e1930fd321a470e29bb68f30318bf58e3ecb4acb4f1533fb19c58328a091fe",
    "linux-x64": "88fd1ce767091fd8d4a99fdb2356e98c819f93f3b1f8663853a2dee9b438068a",
    "macos-arm64": "db4b275b83736df67533529a18cc55de2549a8329ace6c7bcc68f8d22d3c9000",
    "macos-x64": "12a6abb9c2902cf48a21120da13f87fde1ed1b71a13330712949e8db818708ba",
    "windows-arm64": "380d375cf650c5a7f2ef3ce29ac6ea9a1c9d2ec8ea8e8391e1a34fd543886ab3",
    "windows-x64": "7c93e9d92bf68c07182b471aa187e35ee6cd08ef0f24ab060dfff605fcc1c57c",
}

_NODE_ARCHIVE_BY_HOST = {
    "linux_arm64": ("linux-arm64", "tar.xz"),
    "linux_x64": ("linux-x64", "tar.xz"),
    "macos_arm64": ("darwin-arm64", "tar.gz"),
    "macos_x64": ("darwin-x64", "tar.gz"),
    "windows_x64": ("win-x64", "zip"),
    "windows_arm64": ("win-arm64", "zip"),
}

# -----------------------------------------------------------------------------
# host_key(module_ctx) — this machine as `linux_x64`, `macos_arm64`, ...
#
# Bazel reports OS/arch (`module_ctx.os`) in the raw: "mac os x", "Darwin",
# "windows", "Windows Server"; architectures as `amd64`, `x86_64`, `aarch64`,
# `arm64`. Both the resolver's release assets and the Node.js distributions
# use a single canonical spelling, so everything is normalized here, once.
# Unknown platforms fail — a new host needs a release asset and a Node.js
# distribution before anything else here can work.
# -----------------------------------------------------------------------------
def host_key(module_ctx):
    """The `<os>_<arch>` host key, among the resolver's and Node.js's supported hosts."""
    os_name = module_ctx.os.name.lower()
    arch = module_ctx.os.arch.lower()

    # Substring matching, not equality: Bazel's os.name values vary ("mac os
    # x", "Mac OS X", "Windows Server" — the tests exercise these).
    if "linux" in os_name:
        os_key = "linux"
    elif "mac" in os_name or "darwin" in os_name:
        os_key = "macos"
    elif "windows" in os_name:
        os_key = "windows"
    else:
        fail("Unsupported rules_kotlin_dependencies host OS: %s" % module_ctx.os.name)

    if arch in ["amd64", "x86_64", "x64"]:
        arch_key = "x64"
    elif arch in ["arm64", "aarch64"]:
        arch_key = "arm64"
    else:
        fail("Unsupported rules_kotlin_dependencies host architecture: %s" % module_ctx.os.arch)

    return "%s_%s" % (os_key, arch_key)

def _normalized_checksums(checksums, what):
    normalized = {}
    for key, checksum in checksums.items():
        if key not in _SHA256_KEY_BY_HOST.values():
            fail("%s got an unsupported host %r." % (what, key))
        lowercase = checksum.lower()
        if len(lowercase) != 64 or not all([char in "0123456789abcdef" for char in lowercase.elems()]):
            fail("%s needs a 64-digit hexadecimal sha256 for host %s." % (what, key))
        normalized[key] = lowercase
    return normalized

def node_pin(resolver_tag, host):
    """Returns the declared Node.js/npm identity and the archive pin for this host."""
    version = resolver_tag.node_version
    checksums = resolver_tag.node_sha256
    if version and (len(version.split(".")) != 3 or not all([part.isdigit() for part in version.split(".")])):
        fail("kmp.resolver(node_version = ...) requires a Node.js version such as %s." % _DEFAULT_NODE_VERSION)
    if checksums and not version:
        fail("kmp.resolver(node_sha256 = ...) requires node_version.")
    version = version or _DEFAULT_NODE_VERSION
    if checksums:
        checksums = _normalized_checksums(checksums, "kmp.resolver node_sha256")
    elif version == _DEFAULT_NODE_VERSION:
        checksums = _DEFAULT_NODE_SHA256

    key = _SHA256_KEY_BY_HOST[host]
    checksum = checksums.get(key)
    if not checksum:
        fail("The kmp.resolver tag lacks the '%s' node_sha256 for Node.js %s; pin its archive checksum." % (key, version))
    platform, archive_type = _NODE_ARCHIVE_BY_HOST[host]
    prefix = "node-v%s-%s" % (version, platform)
    return struct(
        identity = [version, sorted_dict_items(checksums)],
        archive = "%s.%s" % (prefix, archive_type),
        prefix = prefix,
        sha256 = checksum,
        version = version,
        windows = host.startswith("windows_"),
    )

def node_tooling(module_ctx, pin):
    """Acquires the Node.js executable and bundled npm CLI for this host."""
    output = "node-%s-%s" % (pin.version, pin.sha256)
    url = "https://nodejs.org/dist/v%s/%s" % (pin.version, pin.archive)
    module_ctx.download_and_extract(
        url = url,
        output = output,
        sha256 = pin.sha256,
        strip_prefix = pin.prefix,
    )
    root = module_ctx.path(output)
    return struct(
        node = root.get_child("node.exe" if pin.windows else "bin/node"),
        npm_cli_js = root.get_child("node_modules/npm/bin/npm-cli.js" if pin.windows else "lib/node_modules/npm/bin/npm-cli.js"),
    )

def resolver_url_map(resolver_tag):
    """Returns default resolver URLs overridden by the tag's host-keyed URLs."""
    declared_urls = {}
    for key, url in resolver_tag.url.items():
        host = key.replace("-", "_")
        if host not in _SHA256_KEY_BY_HOST:
            fail("kmp.resolver url got an unsupported host %r; supported hosts are %s." % (
                key,
                ", ".join(sorted(_SHA256_KEY_BY_HOST.values())),
            ))
        if host in declared_urls:
            fail("kmp.resolver url declares host %r more than once after normalizing host keys." % host)
        if not url or not (url.startswith("https://") or url.startswith("http://") or url.startswith("file://")):
            fail("kmp.resolver url for host %s must use https://, http://, or file://, got %r." % (key, url))
        if any([character in url for character in [" ", "\n", "\r", "\t"]]):
            fail("kmp.resolver url for host %s must not contain whitespace." % key)
        declared_urls[host] = url

    release_url_prefix = _RESOLVER_BINARY_URL_PREFIX % _DEFAULT_RESOLVER_VERSION
    urls = {
        host: declared_urls.get(host, "%s/%s" % (release_url_prefix, _RESOLVER_ASSET_BY_HOST[host]))
        for host in _RESOLVER_HOSTS
    }
    if "windows_arm64" not in declared_urls:
        urls["windows_arm64"] = urls["windows_x64"]
    return urls

def resolver_identity(resolver_tag, host, urls = None):
    """Returns a host-specific identity for the selected URL and its declared checksum."""
    urls = urls or resolver_url_map(resolver_tag)
    checksums = _normalized_checksums(resolver_tag.sha256, "kmp.resolver sha256")
    url = urls[host]
    checksum_key = _SHA256_KEY_BY_HOST[host]
    checksum = checksums.get(checksum_key, "")
    if host == "windows_arm64" and url == urls["windows_x64"]:
        windows_x64_checksum = checksums.get("windows-x64", "")
        if checksum and windows_x64_checksum and checksum != windows_x64_checksum:
            fail("kmp.resolver sha256 must use the same checksum for Windows hosts that share one URL.")
        checksum = checksum or windows_x64_checksum
    return ["url", host, url, checksum]

def _resolver_file_path(module_ctx, host, url):
    file_path = url[len("file://"):]
    if file_path.startswith("%workspace%/"):
        workspace_root = _workspace_root(module_ctx)
        file_path = "%s/%s" % (workspace_root, file_path[len("%workspace%/"):])
    elif file_path.startswith("%workspace%"):
        fail("A kmp.resolver file URL must use the form file://%workspace%/<path>.")

    if host.startswith("windows_") and len(file_path) > 2 and file_path[0] == "/" and file_path[2] == ":":
        file_path = file_path[1:]
    is_absolute = file_path.startswith("/") or (len(file_path) > 2 and file_path[1:3] == ":/")
    if not is_absolute:
        fail("A kmp.resolver file URL must use an absolute path or file://%workspace%/<path>, got %r." % url)
    return module_ctx.path(file_path)

def resolver_pin(module_ctx, resolver_tag, host, urls = None):
    """Validates the host's URL and watches local files without acquiring remote binaries."""
    urls = urls or resolver_url_map(resolver_tag)
    identity = resolver_identity(resolver_tag, host, urls)
    url = identity[2]
    checksum = identity[3]
    local_path = None
    content_sha256 = ""
    if url.startswith("file://"):
        local_path = _resolver_file_path(module_ctx, host, url)
        module_ctx.watch(local_path)
        if not local_path.exists:
            fail("The resolver file %s of the kmp.resolver url does not exist." % local_path)
        content_sha256 = _sha256_of_file(module_ctx, host, local_path)
        if checksum and checksum != content_sha256:
            fail("The resolver file %s has SHA-256 %s, which does not match the declared checksum %s." % (
                local_path,
                content_sha256,
                checksum,
            ))
    return struct(
        identity = identity,
        host = host,
        url = url,
        local_path = local_path,
        sha256 = checksum,
        content_sha256 = content_sha256,
    )

def resolver_binary(module_ctx, pin):
    """Returns the resolver executable path, downloading its configured URL on demand."""
    if pin.local_path != None:
        return pin.local_path

    url_component = pin.url.replace("/", "_").replace(":", "_").replace("?", "_").replace("&", "_").replace("=", "_").replace("#", "_").replace("%", "_")
    download_path = "resolver-%s-%s-%s" % (pin.host, pin.sha256 or "unpinned", url_component)
    module_ctx.download(
        url = pin.url,
        output = download_path,
        sha256 = pin.sha256,
        executable = True,
    )
    return module_ctx.path(download_path)

# -----------------------------------------------------------------------------
# resolve_fresh(module_ctx, install, binary, node) — RUN the resolver for one
# validated install; returns the manifest JSON string.
#
# The command line is assembled one flag at a time, in the flag names the
# resolver locks with its CliNameTest (multi-value flags repeat: one
# `--platform jvm --platform wasmjs` pair per entry). Which inputs keep
# their declared order and which are sorted is deliberate:
#   * repositories — DECLARED order: it is the lookup order, and a
#     different order can resolve differently,
#   * artifacts — DECLARED order: user intent (BOMs first matters),
#   * platforms, substitutions, npm overrides — SORTED: order-free flags,
#     sorted purely for deterministic command lines.
#
# CREDENTIALS are read from the environment but deliberately NOT fact-key
# inputs: authentication changes what you may download, never what the
# resolution IS (see facts.bzl). Two mechanisms, both optional:
#   * NETRC — Bazel's own get_auth parses it (see _repository_credentials);
#     only basic auth is supported, written into a temporary JSON file the
#     resolver reads (--repository-credentials-file),
#   * credential helpers — Bazel's --credential_helper convention
#     ([scope=]path entries, a helper process asked for HTTP headers per
#     URI; see the EngFlow credential-helper spec). Passed via TWO
#     environment spellings: RULES_KOTLIN_DEPENDENCIES_CREDENTIAL_HELPER (ours)
#     and KMP_RESOLVER_CREDENTIAL_HELPER (intellij's, kept so existing
#     bazelrcs keep working); ours wins when both are set.
# Both must be enabled in the bazelrc (`--repo_env=...`) — remember that
# extensions see only explicitly passed environment variables.
#
# [node] is the hermetic node/npm tooling, required when the install
# resolves the `wasmjs` platform, None otherwise: fetching Node.js for a
# JVM-only resolution would be wasteful. `module_ctx.execute` runs the
# process (quiet = True: output captured, not streamed), with a generous
# 3600s timeout — a cold resolution with big BOMs takes a while. A non-zero
# exit fails the evaluation with the resolver's stdout/stderr, which carry
# its real error messages.
# -----------------------------------------------------------------------------
def resolve_fresh(module_ctx, install, binary, node):
    """Runs the resolver for one validated install; returns the resolution manifest JSON.

    [node] is the hermetic node/npm tooling, required when the install resolves the `wasmjs`
    platform, None otherwise: fetching Node.js for a JVM-only resolution would be wasteful.
    """
    # The manifest lands in the extension's scratch directory; pre-created
    # empty so the resolver is free to append or rewrite.
    resolution_path = "resolution-%s.json" % install.name
    module_ctx.file(resolution_path, "")
    args = [
        binary,
        "--output-manifest-file",
        module_ctx.path(resolution_path),
    ]

    # Node/npm flags only when the wasmjs platform is resolved.
    if node != None:
        args.extend(["--node-executable", node.node, "--npm-cli-js", node.npm_cli_js])
    for platform in sorted(install.platforms):
        args.extend(["--platform", platform])
    for coordinate in install.artifacts:
        args.extend(["--coordinate", coordinate])
    for repository in install.repositories:
        args.extend(["--repository", repository])
    for source_module_id in sorted(install.substitutions.keys()):
        args.extend(["--substitution", "%s=%s" % (source_module_id, install.substitutions[source_module_id])])
    for package_name in sorted(install.npm_package_version_overrides.keys()):
        args.extend(["--npm-package-version", "%s=%s" % (package_name, install.npm_package_version_overrides[package_name])])
    if install.npm_registry:
        args.extend(["--npm-registry", install.npm_registry])

    # Read NETRC without taking it into account as an input of the resolution: authentication does
    # not matter in the reproducibility of the resolution. Only basic authentication is supported.
    netrc = module_ctx.os.environ.get("NETRC", "")
    repository_credentials = _repository_credentials(module_ctx, install.repositories, netrc)
    if repository_credentials:
        credentials_path = "repository-credentials-%s.json" % install.name
        module_ctx.file(credentials_path, json.encode(repository_credentials), executable = False)
        args.extend(["--repository-credentials-file", module_ctx.path(credentials_path)])

    # Bazel credential helpers for the resolver, `[scope=]path` entries separated by `;` with
    # `%workspace%` standing for the workspace root, as Bazel's own `--credential_helper`. Read like
    # NETRC above, without being an input of the resolution. `KMP_RESOLVER_CREDENTIAL_HELPER` is kept
    # for bazelrc compatibility with the intellij-community setup; the new spelling wins when set.
    for env_name in ["RULES_KOTLIN_DEPENDENCIES_CREDENTIAL_HELPER", "KMP_RESOLVER_CREDENTIAL_HELPER"]:
        helpers = module_ctx.os.environ.get(env_name, "")
        if helpers:
            for helper in [h for h in helpers.split(";") if h]:
                args.extend(["--credential-helper", helper.replace("%workspace%", str(_workspace_root(module_ctx)))])
            break

    # Counterparts of Bazel's `--credential_helper_timeout` (10s) and
    # `--credential_helper_cache_duration` (30m), same duration syntax; the resolver applies the
    # same defaults when they are unset. Both spellings exist, as above.
    for env_name, flag in [
        ("RULES_KOTLIN_DEPENDENCIES_CREDENTIAL_HELPER_TIMEOUT", "--credential-helper-timeout-ms"),
        ("RULES_KOTLIN_DEPENDENCIES_CREDENTIAL_HELPER_CACHE_DURATION", "--credential-helper-cache-duration-ms"),
        ("KMP_RESOLVER_CREDENTIAL_HELPER_TIMEOUT", "--credential-helper-timeout-ms"),
        ("KMP_RESOLVER_CREDENTIAL_HELPER_CACHE_DURATION", "--credential-helper-cache-duration-ms"),
    ]:
        duration = module_ctx.os.environ.get(env_name, "")
        if duration:
            args.extend([flag, str(duration_to_millis(duration, env_name))])

    # Keep mutable Maven metadata within this fresh resolution. Bazel owns the working directory.
    args.extend(["--cache-dir", module_ctx.path("maven-cache-%s" % install.name)])

    result = module_ctx.execute(
        args,
        quiet = True,
        timeout = 3600,
    )
    if result.return_code:
        fail("KMP resolver failed with exit code %s.\nstdout:\n%s\nstderr:\n%s" % (
            result.return_code,
            result.stdout,
            result.stderr,
        ))

    return module_ctx.read(resolution_path)

# -----------------------------------------------------------------------------
# _workspace_root(module_ctx) — the consuming workspace's root directory.
#
# The canonical-label trick worth remembering: `@@` addresses a repository
# by CANONICAL name, bypassing the per-module repo mapping; `@@//...` is
# the main (consuming) repository itself. MODULE.bazel is guaranteed to sit
# at its root, so the file's directory IS the workspace root — needed to
# expand the `%workspace%` placeholder of credential-helper paths.
# -----------------------------------------------------------------------------
def _workspace_root(module_ctx):
    return module_ctx.path(Label("@@//:MODULE.bazel")).dirname

_MILLIS_PER_UNIT = {"ms": 1, "s": 1000, "m": 60 * 1000, "h": 60 * 60 * 1000, "d": 24 * 60 * 60 * 1000}

# -----------------------------------------------------------------------------
# duration_to_millis(duration, what) — parse Bazel's duration syntax
# (`500ms`, `10s`, `30m`, `1h`, `1d`, or plain `0`) into milliseconds.
#
# Bazel's `--credential_helper_timeout` accepts these; the resolver wants
# `--credential-helper-timeout-ms`, so the values are converted here.
# `rstrip("dhms")` peels the unit suffix off the digits; anything else is a
# user error, failing with [what] naming the offending setting.
# -----------------------------------------------------------------------------
def duration_to_millis(duration, what):
    """Converts a duration written as Bazel's duration flags expect it (`500ms`, `10s`, `30m`, `1h`, `1d`, or `0`)."""
    if duration == "0":
        return 0
    digits = duration.rstrip("dhms")
    unit = duration[len(digits):]
    if not digits.isdigit() or unit not in _MILLIS_PER_UNIT:
        fail("%s must be a duration such as 10s, 30m, 1h or 500ms, got %r" % (what, duration))
    return int(digits) * _MILLIS_PER_UNIT[unit]

# -----------------------------------------------------------------------------
# _repository_credentials(module_ctx, repositories, netrc) — NETRC entries
# matching the install's repositories, as the resolver's credentials file
# format: [{"repositoryUrl", "username", "password"}].
#
# get_auth does the NETRC parsing (same semantics as Bazel's own downloads:
# the most specific `machine` entry matching each URL wins). Anything it
# returns that is not BASIC auth is rejected — the resolver only speaks
# basic authentication, and silently ignoring a more elaborate NETRC entry
# would fail later with a confusing 401 instead of a clear message here.
# Repositories without a matching entry are simply omitted: they are
# anonymous.
# -----------------------------------------------------------------------------
def _repository_credentials(module_ctx, repositories, netrc):
    auth = get_auth(_auth_context(module_ctx, netrc), repositories)
    credentials = []
    for repository in repositories:
        repository_auth = auth.get(repository)
        if repository_auth == None:
            continue

        auth_type = repository_auth.get("type")
        login = repository_auth.get("login")
        password = repository_auth.get("password")
        if auth_type != "basic" or not login or not password:
            fail("The KMP resolver supports only basic repository auth for %s, but get_auth returned %s auth." % (
                repository,
                auth_type,
            ))

        credentials.append({
            "repositoryUrl": repository,
            "username": login,
            "password": password,
        })
    return credentials

# -----------------------------------------------------------------------------
# _auth_context(module_ctx, netrc) — a shim making module_ctx look like the
# repository_ctx get_auth expects.
#
# get_auth was written for repository rules and type-annotated
# `repository_ctx`; it actually reads only five members of it (attr with
# `auth_patterns` and `netrc`, os, path, read). Starlark is duck-typed at
# runtime, so a struct carrying exactly those members — forwarded from
# module_ctx, plus an empty auth_patterns (NETRC parsing needs none) —
# works. intellij's vendored kmp.bzl shipped the same shim; it kept the
# port from reimplementing NETRC semantics.
# -----------------------------------------------------------------------------
def _auth_context(module_ctx, netrc):
    # `get_auth` expects a `repository_ctx`; `module_ctx` provides the members it reads.
    return struct(
        attr = struct(
            auth_patterns = {},
            netrc = netrc,
        ),
        os = module_ctx.os,
        path = module_ctx.path,
        read = module_ctx.read,
    )

def _sha256_of_file(module_ctx, host, path):
    # Use Bazel's pinned coreutils repository for the current host. The
    # downloader's cache can materialize it even under --repository_disable_download.
    platform = host.replace("macos_", "darwin_").replace("_x64", "_amd64")
    executable = "coreutils.exe" if host.startswith("windows_") else "coreutils"
    tool = module_ctx.path(Label("@coreutils_%s//:%s" % (platform, executable)))
    result = module_ctx.execute([tool, "sha256sum", "--zero", "--", path])
    sha256 = result.stdout.split(" ")[0]
    if result.return_code or len(sha256) != 64 or not all([char in "0123456789abcdef" for char in sha256.elems()]):
        fail("Could not compute the SHA-256 of the local resolver binary %s:\n%s" % (path, result.stderr))
    return sha256
