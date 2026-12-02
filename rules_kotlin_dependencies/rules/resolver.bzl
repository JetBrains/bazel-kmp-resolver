"""Acquisition and invocation of the `bazel-kmp-resolver` binary, ported from intellij-community's
`fleet/build/rules/kmp.bzl`.

Pinned through the `resolver` tag: either a released `version` with its per-host `sha256` checksums,
or a `local_<host>` label of a binary built by `./kotlin do buildNativeImage`. The binary's sha256 is
part of the resolution facts key, so any resolver change re-resolves the dependencies.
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
#     the Node.js repositories use (`linux_x64`, `macos_arm64`, ...),
#   * locates the resolver binary for THIS host: a `local_<host>` label
#     (development: freshly built by ./kotlin do buildNativeImage, staged
#     into the consuming workspace) or a downloaded release pinned by sha256,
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

_RESOLVER_BINARY_URL_PREFIX = "https://cache-redirector.jetbrains.com/github.com/JetBrains/bazel-kmp-resolver/releases/download/%s"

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

# `sha256` dictionary keys of the resolver tag, per host. The tag spells keys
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

# Local binary label attributes of the resolver tag, per host; `windows_arm64` reuses the x64 label.
#
# THE LOCAL MODE: for development and for this repository's own tests, the
# tag points at a file inside the consuming workspace (an exports_files'd
# copy of the ./kotlin do buildNativeImage output — see examples/). A fresh
# local binary has a fresh sha256, which invalidates every cached
# resolution via the fact key: tests always run against what was just built.
_LOCAL_LABEL_ATTR_BY_HOST = {
    "linux_arm64": "local_linux_arm64",
    "linux_x64": "local_linux_x64",
    "macos_arm64": "local_macos_arm64",
    "macos_x64": "local_macos_x64",
    "windows_x64": "local_windows_x64",
    "windows_arm64": "local_windows_x64",
}

# Hermetic node/npm for the NPM dependencies declared by the `package.json` embedded in klibs, from
# the `node` extension of `rules_nodejs` (see `use_repo` in MODULE.bazel). npm is always run as
# `node npm-cli.js ...`: the `npm`/`npm.cmd` wrapper scripts are not portably executable.
#
# The repositories are the ones MODULE.bazel use_repo'd; the `node` and
# `npm-cli.js` paths inside them are fixed by rules_nodejs's layout (and
# differ per OS — Windows has no bin/ directory and no .js-less executables).
# A `Label("@repo//:path")` is how a file inside a generated repository is
# addressed; module_ctx.path(Label(...)) both resolves it to a filesystem
# path AND registers the file as a watched input of this evaluation.
_NODEJS_REPOSITORIES = {
    "linux_arm64": struct(
        repository = "nodejs_linux_arm64",
        node = "bin/nodejs/bin/node",
        npm_cli_js = "bin/nodejs/lib/node_modules/npm/bin/npm-cli.js",
    ),
    "linux_x64": struct(
        repository = "nodejs_linux_amd64",
        node = "bin/nodejs/bin/node",
        npm_cli_js = "bin/nodejs/lib/node_modules/npm/bin/npm-cli.js",
    ),
    "macos_arm64": struct(
        repository = "nodejs_darwin_arm64",
        node = "bin/nodejs/bin/node",
        npm_cli_js = "bin/nodejs/lib/node_modules/npm/bin/npm-cli.js",
    ),
    "macos_x64": struct(
        repository = "nodejs_darwin_amd64",
        node = "bin/nodejs/bin/node",
        npm_cli_js = "bin/nodejs/lib/node_modules/npm/bin/npm-cli.js",
    ),
    "windows_x64": struct(
        repository = "nodejs_windows_amd64",
        node = "bin/nodejs/node.exe",
        npm_cli_js = "bin/nodejs/node_modules/npm/bin/npm-cli.js",
    ),
    "windows_arm64": struct(
        repository = "nodejs_windows_arm64",
        node = "bin/nodejs/node.exe",
        npm_cli_js = "bin/nodejs/node_modules/npm/bin/npm-cli.js",
    ),
}

# -----------------------------------------------------------------------------
# host_key(module_ctx) — this machine as `linux_x64`, `macos_arm64`, ...
#
# Bazel reports OS/arch (`module_ctx.os`) in the raw: "mac os x", "Darwin",
# "windows", "Windows Server"; architectures as `amd64`, `x86_64`, `aarch64`,
# `arm64`. Both the resolver's release assets and the Node.js repositories
# use a single canonical spelling, so everything is normalized here, once.
# Unknown platforms fail — a new host needs a release asset and a Node
# repository before anything else here can work.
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

# -----------------------------------------------------------------------------
# node_tooling(module_ctx) — the hermetic Node.js executable and npm-cli.js
# of THIS host, as filesystem paths.
#
# Needed only for wasmjs installs. The labels look like
# "@nodejs_darwin_arm64//:bin/nodejs/bin/node" — repository, then the file's
# path within it (a `//:path` label addresses a plain file). The
# `bazel_dep`/`use_repo` dance in MODULE.bazel exists so that these labels
# resolve at all: a generated repository is invisible to this code unless
# some module made it visible.
# -----------------------------------------------------------------------------
def node_tooling(module_ctx):
    """The hermetic Node.js executable and `npm-cli.js` of the host, for the `wasmjs` platform."""
    host = host_key(module_ctx)
    nodejs = _NODEJS_REPOSITORIES.get(host)
    if nodejs == None:
        fail("No node/npm repository available for host %s (%s/%s)" % (
            host,
            module_ctx.os.name,
            module_ctx.os.arch,
        ))
    return struct(
        node = module_ctx.path(Label("@%s//:%s" % (nodejs.repository, nodejs.node))),
        npm_cli_js = module_ctx.path(Label("@%s//:%s" % (nodejs.repository, nodejs.npm_cli_js))),
    )

# -----------------------------------------------------------------------------
# node_version(module_ctx, node) — the version string of the hermetic Node.
#
# Why BOTHER — npm is not the thing being resolved... but it effectively is:
# the resolver shells out to npm to resolve the NPM closure embedded in the
# wasmjs klibs, and a different npm (new resolver algorithms, changed
# dependency defaults) may resolve that closure differently. The version
# therefore belongs in the FACT KEY of wasmjs resolutions (see facts.bzl):
# a Node.js bump re-resolves wasmjs installs, and nothing else. `node
# --version` prints e.g. `v22.22.2`, stripped of whitespace.
# -----------------------------------------------------------------------------
def node_version(module_ctx, node):
    """The version of the hermetic Node.js, part of the facts key of `wasmjs` resolutions: a change
    of the npm that resolves the klibs' NPM closure may change the resolution."""
    result = module_ctx.execute([node, "--version"])
    if result.return_code:
        fail("Could not run the hermetic Node.js %s to resolve the `wasmjs` platform:\n%s" % (
            node,
            result.stderr,
        ))
    return result.stdout.strip()

# -----------------------------------------------------------------------------
# resolver_binary(module_ctx, resolver_tag) — THE resolver for this host, as
# (path, sha256), and its version label.
#
# Two modes, local first (a host with both configured deliberately prefers
# the local binary — that is the whole point of a development pin):
#   * LOCAL: the tag's `local_<host>` label. `module_ctx.path(label)`
#     resolves the label inside the consuming workspace; the sha256 is
#     computed by shelling out (below) — it feeds the fact key, so the
#     freshly built binary invalidates cached resolutions on its own.
#   * RELEASE: downloaded once per version into the extension's scratch
#     directory, pinned by the tag's sha256 for this host. The pin is what
#     makes upgrades reviewable — and it doubles as the fact-key input, no
#     hashing needed since the checksum IS the identity.
#
# THE macOS QUIRK (learned by intellij, kept from the port): the extension's
# scratch directory persists across evaluations. Overwriting an executable
# IN PLACE that already ran on macOS makes the kernel kill the new one with
# "Code Signature Invalid" — the code-signature cache is keyed by file
# path. Naming downloads `<version>-<asset>` sidesteps it: a new version is
# a new file, never an overwrite.
# -----------------------------------------------------------------------------
def resolver_binary(module_ctx, resolver_tag):
    """The resolver binary of the host as (path, sha256): a local `local_<host>` label if the tag
    provides one for the host, the released binary pinned by `version` and `sha256` otherwise.

    The returned sha256 is part of the resolution facts key: a release upgrade or a rebuilt local
    binary invalidates every cached resolution.
    """
    host = host_key(module_ctx)

    local_label = getattr(resolver_tag, _LOCAL_LABEL_ATTR_BY_HOST[host], None)
    if local_label != None:
        binary_path = module_ctx.path(local_label)
        if not binary_path.exists:
            fail("The resolver binary %s of the kmp.resolver tag does not exist; build it in the resolver checkout with './kotlin do buildNativeImage' and copy it to the label." % local_label)
        return struct(
            path = binary_path,
            sha256 = _sha256_of_file(module_ctx, binary_path),
            version = "local",
        )

    if not resolver_tag.version:
        fail("The kmp.resolver tag pins neither a release (version) nor a local binary for host %s; configure kmp.resolver(version = ..., sha256 = {...}) or the local_%s label." % (
            host,
            host,
        ))

    asset = _RESOLVER_ASSET_BY_HOST[host]
    sha256_key = _SHA256_KEY_BY_HOST[host]
    sha256 = resolver_tag.sha256.get(sha256_key)

    # ARM64 Windows reuses the x64 release asset, so its checksum is optional.
    if not sha256 and host == "windows_arm64":
        sha256 = resolver_tag.sha256.get(_SHA256_KEY_BY_HOST["windows_x64"])

    if not sha256:
        fail("The kmp.resolver tag lacks the '%s' sha256 of the resolver %s binary; pin the checksums of the release assets." % (sha256_key, resolver_tag.version))

    # The extension's working directory persists across evaluations. Overwriting an executable that
    # already ran in place makes macOS kill the new one with "Code Signature Invalid" (the kernel
    # caches the signature per file), so the binary is named by version: a new version lands in a
    # new file.
    download_path = "%s-%s" % (resolver_tag.version, asset)
    module_ctx.download(
        url = [_RESOLVER_BINARY_URL_PREFIX % resolver_tag.version + "/" + asset],
        output = download_path,
        sha256 = sha256,
        executable = True,
    )
    return struct(
        path = module_ctx.path(download_path),
        sha256 = sha256,
        version = resolver_tag.version,
    )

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
        binary.path,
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

    args.extend(["--cache-dir", resolver_cache_dir(module_ctx)])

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
# resolver_cache_dir(module_ctx) — where the resolver caches Maven metadata
# and artifacts: `<output_base>/kmp-resolver-cache`.
#
# Bazel's directory vocabulary: the OUTPUT BASE is everything one Bazel
# invocation owns (`bazel info output_base`); inside it, `modextwd` is the
# scratch directory of this extension evaluation — WIPED after every
# evaluation. Anything the resolver should keep across evaluations must
# live next to modextwd, not inside it: a sibling directory survives until
# `bazel clean --expunge` deletes the whole output base.
#
# The cache spares downloads only: it never changes WHAT is resolved (the
# manifest comes from facts or from a fresh run), so it is not a fact-key
# input either. The basename assertion is a guard against Bazel changing
# the layout — the sibling trick depends on it.
# -----------------------------------------------------------------------------
def resolver_cache_dir(module_ctx):
    """The resolver's cache of Maven metadata and artifacts, `<output_base>/kmp-resolver-cache`.

    Bazel wipes the extension's working directory after each evaluation: a directory next to
    `modextwd` keeps the cache across resolutions, until `bazel clean --expunge` deletes the output
    base. The cache never changes the resolution, it only spares the downloads.
    """
    modextwd = module_ctx.path(".").dirname
    if modextwd.basename != "modextwd":
        fail("Expected the working directory of the kmp extension to be in <output_base>/modextwd, got %s" % module_ctx.path("."))
    return str(modextwd.dirname.get_child("kmp-resolver-cache"))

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

# -----------------------------------------------------------------------------
# _sha256_of_file(module_ctx, path) — hash a LOCAL file, for local-mode
# resolver binaries.
#
# No Starlark built-in hashes file CONTENTS, so this probes the three
# platform spellings with module_ctx.execute until one succeeds:
#   * `sha256sum` — GNU coreutils (most Linux images),
#   * `shasum -a 256` — macOS (no sha256sum in a stock install),
#   * `certutil -hashfile <path> SHA256` — Windows; its output wraps the
#     hash in banner lines, so the hash line is at a different INDEX (the
#     `hash_line` in each probe tuple), and it prints UPPERCASE — hence
#     `.lower()`.
# `.split(" ")[0]` cuts trailing filename noise (GNU sha256sum prints
# `hash  filename`); note the explicit separator, which Starlark's split
# REQUIRES. The result feeds the fact key: a freshly built local binary
# hashes differently from the one before, invalidating cached resolutions.
# -----------------------------------------------------------------------------
def _sha256_of_file(module_ctx, path):
    """The sha256 of a local file, for the facts key of locally built resolver binaries."""
    probes = [
        (["sha256sum", str(path)], 0),
        (["shasum", "-a", "256", str(path)], 0),
        (["certutil", "-hashfile", str(path), "SHA256"], 1),
    ]
    for args, hash_line in probes:
        result = module_ctx.execute(args, quiet = True)
        if result.return_code == 0:
            lines = [line for line in result.stdout.splitlines() if line.strip()]
            if len(lines) > hash_line:
                return lines[hash_line].strip().split(" ")[0].lower()
    fail("Could not compute the sha256 of the local resolver binary %s: none of sha256sum, shasum or certutil ran successfully." % path)
