# rules_kotlin_dependencies

Bazel rules to declare and resolve Kotlin Multiplatform Maven dependencies, built on the
`bazel-kmp-resolver`. Consolidates intellij-community's vendored `fleet/build/rules/kmp.bzl`.

Requires Bazel ≥ 9.0.0 (module extension facts).

## Declare and resolve dependencies

```starlark
# MODULE.bazel, root module only.
bazel_dep(name = "rules_kotlin_dependencies", version = "0.5.0")

kmp = use_extension("@rules_kotlin_dependencies//rules:extensions.bzl", "kmp")
kmp.install(
    name = "kmp_deps",
    dependencies = ["org.jetbrains.kotlinx:kotlinx-coroutines-core:1.10.2"],
    platforms = ["jvm", "wasmjs"],
    repositories = ["https://repo1.maven.org/maven2"],
)
kmp.resolver(
    version = "0.5.0",
    sha256 = {"linux-x64": "...", "macos-arm64": "...", ...},
)
use_repo(kmp, "kmp_deps_jvm", "kmp_deps_wasmjs")
```

Then depend on a library by its versionless, sanitized Maven module name from any platform repo:

```python
deps = ["@kmp_deps_jvm//:org_jetbrains_kotlinx_kotlinx_coroutines_core"]
```

## Tags

### `kmp.install(...)` — one per dependency set, root module only

| attr | type | default | |
|---|---|---|---|
| `name` | string | `"kmp_deps"` | Prefixes generated repositories: `<name>_<platform>` hubs (e.g. `kmp_deps_jvm`) and artifact repositories. Artifact repository names separate the install prefix with a dot, so names such as `a_b` with group `c` and `a` with group `b_c` stay distinct. |
| `dependencies` | string list | required | `group:artifact:version` coordinates, optional `bom:` prefix. An empty list generates empty repositories, without resolving. |
| `platforms` | string list | required | `jvm`, `android`, `wasmjs`, or a konan target (`ios_arm64`, `macos_arm64`, ...). One hub repository per platform, same target names in each. |
| `repositories` | string list | required | Maven repository URLs, in lookup order. |
| `substitutions` | dict | `{}` | `group:artifact` → `group:artifact:version`: the substitute is resolved in place of the substituted library, with its own artifacts and dependencies. A library cannot be substituted by another version of itself. |
| `npm_package_version_overrides` | dict | `{}` | npm `name=version` overrides (`wasmjs` only). |
| `npm_registry` | string | npmjs.org | npm registry URL (`wasmjs` only). |
| `fetch_sources` | bool | `True` | Fetch and wire source jars. Materialization-only: changing it does not re-resolve. |
| `jvm_import_bzl` | label | `//rules/imports:jvm.bzl` | bzl exporting `jvm_import`/`jvm_library`. |
| `android_import_bzl` | label | `//rules/imports:android.bzl` | bzl exporting `aar_import`/`android_library`. |
| `klib_import_bzl` | label | `//rules/imports:klib.bzl` | bzl exporting `klib_import`/`klib_library`. |
| `wasmjs_import_bzl` | label | `//rules/imports:wasmjs.bzl` | bzl exporting `wasmjs_import`/`wasmjs_library`. |

### `kmp.resolver(...)` — exactly one, root module only

Either a released resolver, or — for development — a locally built binary:

```starlark
kmp.resolver(version = "0.5.0", sha256 = {"linux-x64": "...", "linux-arm64": "...", ...})  # sha256 is optional
# Without sha256, the downloaded release asset is not integrity-verified.
kmp.resolver(version = "0.5.0")
# or, for development:
kmp.resolver(local = {"macos-arm64": "//:resolver-local"})
```

Host keys refer to the machine running Bazel's module extension, not the target platforms listed in
`kmp.install(platforms = ...)`. The canonical keys are `linux-x64`, `linux-arm64`, `macos-x64`,
`macos-arm64`, `windows-x64`, and `windows-arm64`; Bazel's reported `amd64`/`x86_64` and
`x64` spellings normalize to `x64`, while `aarch64` and `arm64` normalize to `arm64`.

| attr | |
|---|---|
| `version` | Released bazel-kmp-resolver version; assets are `bazel-kmp-resolver-<os>-<arch>` binaries. |
| `sha256` | Optional resolver asset checksums keyed by execution host. Windows ARM64 and x64 share an asset: if both checksums are given they must match; when `windows-arm64` is absent, `windows-x64` supplies its checksum. A missing checksum for the selected host disables integrity verification. |
| `node_version` | Optional Node.js version for `wasmjs`, default `22.22.2`. A custom version requires `node_sha256`. |
| `node_sha256` | Checksums for official Node.js archives, keyed by execution host. Pin every host that performs a `wasmjs` resolution with the custom version. Linux uses `.tar.xz`, macOS `.tar.gz`, and Windows `.zip`; Windows ARM64 requires the native ARM64 archive checksum. |
| `local` | Local resolver binaries keyed by execution host. Bazel watches the selected binary and computes its SHA-256 using pinned Coreutils. Windows ARM64 uses the `windows-x64` binary unless `windows-arm64` is specified. |

Local labels win over the release for the host. See `examples/stage-local-resolver.sh` for the
intended flow. The previous `rules_nodejs` root-module `node.toolchain(node_version = ...)` override
no longer selects Node for KMP resolution. To customize Node, set `node_version` and its matching
`node_sha256` on `kmp.resolver`; otherwise the resolver uses its pinned Node.js `22.22.2` distribution
with bundled npm.

## Generated targets

Per `<name>_<platform>` hub, per resolved library:

- a target named after the platform-specific variant (`io_ktor_ktor_client_core_jvm_3_6_0`),
  instantiating the platform's import rule (`jvm_import` + `jvm_library` wrapper on the JVM, so that
  `exportedDependencies` reach the dependents' compile classpath; `aar_import` on Android, or the
  JVM pair when a library publishes no `.aar`; `klib_import` per konan target, with one target per
  C-interop klib; `wasmjs_import` carrying the klib's NPM packages in `npm_packages`),
- `alias` targets under the versionless umbrella and variant names
  (`io_ktor_ktor_client_core`, `io_ktor_ktor_client_core_jvm`); ambiguous names are dropped,
  collisions with real targets fail,
- libraries without a platform artifact (e.g. JetBrains Compose's Android variants) redirect to
  their dependencies through a sourceless group target.

## Caching

Resolutions are cached in `MODULE.bazel.lock` through module extension facts: see [facts.md](facts.md).
On a fact miss, the resolver uses a fresh Maven cache in the extension's working directory.
Bazel caches the resulting artifact downloads by integrity.

## Credentials

Private Maven repositories are accessed by two HTTP clients: the resolver queries metadata and
downloads artifacts while making the resolution, then Bazel's generated `http_file` repositories fetch
the artifacts needed by the build. Configure credentials for both clients. A Bazel credential helper
can serve both; the resolver setting below forwards helper configuration to the resolver, while Bazel's
own `--credential_helper` flag authenticates the later repository downloads.

For example, point both settings at the same helper and scope it to the private repository host:

```text
# bazelrc
common --repo_env=RULES_KOTLIN_DEPENDENCIES_CREDENTIAL_HELPER=repo.example.com=%workspace%/tools/credential-helper
common --credential_helper=repo.example.com=/absolute/path/to/credential-helper
```

`RULES_KOTLIN_DEPENDENCIES_CREDENTIAL_HELPER` is a resolver-specific environment setting passed with
`--repo_env`. It accepts Bazel-style `[scope=]path` entries separated by `;`; `%workspace%` in a helper
path expands to the root module's directory. The legacy `KMP_RESOLVER_CREDENTIAL_HELPER` spelling is
also accepted, and the `RULES_KOTLIN_DEPENDENCIES_CREDENTIAL_HELPER_TIMEOUT` and
`RULES_KOTLIN_DEPENDENCIES_CREDENTIAL_HELPER_CACHE_DURATION` settings accept Bazel duration values
such as `10s` and `30m`.

The regular Bazel `--credential_helper` flag takes one `[scope=]path` per occurrence and applies to
Bazel repository downloads such as `http_file`; use an absolute executable path there. Both settings
use the Bazel/EngFlow credential-helper protocol: run `<helper> get`, send `{"uri":"https://..."}` on
stdin, and read a JSON response whose `headers` maps header names to arrays of values. The response may
include `expires` as an RFC 3339 timestamp. Use a separate setting for each client because the resolver
cannot read Bazel command-line flags directly; module extensions only receive environment variables
explicitly passed with `--repo_env`.

Alternatively, the resolver reads `NETRC` (basic authentication only) when it is passed through
`--repo_env=NETRC=...`; Bazel's built-in repository downloads also support netrc authentication. The
credentials are not resolution-fact inputs, so changing them does not force a new dependency resolution.

## Pluggable import rules

The default import rules of `//rules/imports` are minimal: enough for classpath-style consumption
and IDE indexing, no compilation. A consumer with real toolchains swaps them by re-exporting its
rules under the expected symbol names:

```starlark
# kmp_imports.bzl — swap rules_kotlin's kt_klib_import in
load("@rules_kotlin//kotlin/native.bzl", _impl = "kt_klib_import")
klib_import = _impl
klib_library = native.alias
```

```starlark
kmp.install(..., klib_import_bzl = "//tools:kmp_imports.bzl")
```

## Tests

Through the Kotlin Toolchain commands, self-sufficient: the binary directory is declared as a task
input, so the task graph builds the resolver with the toolchain's own incremental
`buildNativeImage` task first — a full GraalVM build when the resolver sources changed, a no-op when
it is up to date — before the Bazel side runs against it.

- `./kotlin do testBazel` runs the Starlark tests and a Python 3 integration test against a local
  private Maven repository. The test exercises both credential helpers, a republished JAR, strict
  offline lockfile reuse, and invalidation after replacing the local resolver.
- `./kotlin do buildBazel` — the module workspace and every example workspace built, each platform's
  resolution, downloads, and import-rule wiring exercised.

The pieces run directly: `./kotlin do buildNativeImage`, `examples/stage-local-resolver.sh` to stage
the local binary into the examples, `bazel test //tests/...` and `bazel build` of the targets named in
each example's `BUILD.bazel`, and `python3 examples/facts-behavior.py`.
