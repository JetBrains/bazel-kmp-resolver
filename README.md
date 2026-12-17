# rules_kotlin_dependencies

Kotlin Multiplatform Maven dependencies for Bazel (Bazel 9.2.0+). The `kotlin_dependencies` module extension resolves
Maven coordinates for JVM, Android, and Kotlin/Native platforms via [bazel-kmp-resolver](resolver/README.md) and stores
the resolution in `MODULE.bazel.lock`.

## Quick start

Until the module is published to BCR, load it from a [GitHub release](https://github.com/JetBrains/bazel-kmp-resolver/releases)
archive in `MODULE.bazel`:

```starlark
bazel_dep(name = "rules_kotlin_dependencies")
archive_override(
    module_name = "rules_kotlin_dependencies",
    strip_prefix = "rules_kotlin_dependencies-<tag>",
    urls = ["https://github.com/JetBrains/bazel-kmp-resolver/releases/download/<tag>/rules_kotlin_dependencies-<tag>.tar.gz"],
    sha256 = "...",
)

kotlin_dependencies = use_extension("@rules_kotlin_dependencies//:extensions.bzl", "kotlin_dependencies")
kotlin_dependencies.install(
    name = "kotlin_deps",  # hub repo name ("kotlin_deps" by default)
    coordinates = ["org.jetbrains.kotlinx:kotlinx-coroutines-core:1.10.2"],
    platforms = ["jvm", "ios_arm64"],  # ["jvm"] by default
    repositories = ["https://repo1.maven.org/maven2"],  # Maven Central (+ Google Maven for Android) by default
    substitutions = {"group:artifact": "group:artifact:version"},  # optional
    fetch_sources = False,  # download JVM/Android source jars as `srcjar`
)
use_repo(kotlin_dependencies, "kotlin_deps")
```

- **Coordinates:** `group:artifact:version`, `bom:group:artifact:version` for a Maven BOM, or versionless
  `group:artifact` when a BOM in the same hub supplies the version. Classifiers and packaging are not supported.
- **Merging across modules:** `install` tags with the same `name` share one hub — coordinates, platforms,
  substitutions (conflicting ones fail), and `fetch_sources` are merged; repositories keep first-seen order. Setting
  `repositories` replaces the defaults (include Maven Central explicitly if you still need it).
- **Custom resolver binary:** Use `kotlin_dependencies.resolver(urls = {...}, sha256 = {...})` in the root module to
  override the pinned binary per host (`linux_x64`, `linux_arm64`, `macos_x64`, `macos_arm64`, `windows_x64`,
  `windows_arm64`; `https://` requires `sha256`, `file://` does not; `windows_arm64` has no pinned release). For local
  development, pass `--repo_env=KOTLIN_DEPENDENCIES_RESOLVER_URL=file:///abs/path/to/bazel-kmp-resolver`.

## Generated targets

Each hub has one package per requested platform, with one target per library named after its sanitized versionless
`group:artifact` (omitted on platforms where the library does not exist):

- `@kotlin_deps//jvm:<group>_<artifact>` (e.g. `@kotlin_deps//jvm:org_jetbrains_kotlinx_kotlinx_coroutines_core`):
  `java_import` with exported dependencies in `exports` and others in `runtime_deps`
  ([why `java_import`](docs/multiplatform-dependencies.md#why-we-keep-java_import-for-now)).
- `@kotlin_deps//android:<group>_<artifact>`: `aar_import` for AARs, or `java_import` (wrapped in `android_library`
  when transitively depending on an AAR or override). Artifact-less proxy variants are inlined to preserve Android
  providers ([details](docs/android-redirects.md)).
- `@kotlin_deps//<native_target>:<group>_<artifact>` (e.g. `ios_arm64`): `klib_import` providing the provisional
  `KlibInfo` (`compile_klibs`, `link_klibs`) from `//:klib.bzl` ([multiplatform roadmap](docs/multiplatform-dependencies.md)).

Artifacts are downloaded lazily via `http_file` and [shared across hubs and platforms](docs/artifact-identity.md) by
group, filename, and checksum. Kotlin/JS and Kotlin/Wasm (`js`, `wasm_js`) are not supported yet.

For a complete `rules_kotlin` JVM + Android setup (including APK packaging), see [e2e/rules_kotlin](e2e/rules_kotlin).

### Android notes

- `@<hub>//android` loads `rules_android` only when an AAR or Android wrapper is needed. Declare your own `bazel_dep`
  on `rules_android` if your `BUILD` files use Android rules directly.
- Set `ANDROID_HOME` to an Android SDK for Android builds (leave it unset on JVM-only builds). If Bazel defaults to
  Java 11 for tools, add `common --tool_java_language_version=17` to `.bazelrc` for `rules_android` 0.8.2.
- **Known limitation:** If a single Android variant contains multiple AARs or an AAR plus classpath JARs, only the
  first AAR is imported (source JARs still work when `fetch_sources = True`).

## Overriding a library with a Bazel target

To replace a resolved library with an existing Bazel target — for example, pointing `kotlin-stdlib` at the
`rules_kotlin` toolchain JAR — add an `override` tag:

```starlark
kotlin_dependencies.override(
    coordinates = "org.jetbrains.kotlin:kotlin-stdlib",
    platforms = ["jvm", "android"],
    target = "@rules_kotlin//kotlin/compiler:kotlin-stdlib",
)
```

- Matches versionless `group:artifact` (including transitive dependencies). `name` defaults to `"kotlin_deps"`;
  omitting `platforms` applies to every installed platform where the library exists.
- Root module overrides take precedence over dependency modules; conflicts at the same priority fail.
- Turns the hub target into a public `alias` to `target` (the original target remains available as
  `original_<target_name>` if your replacement wraps it).
- Does not affect Maven resolution or lockfile facts; use `install(substitutions = ...)` to change resolution instead.

## Lockfile and credentials

Check `MODULE.bazel.lock` into version control. Resolution facts are keyed by sorted coordinates and platforms,
ordered repositories, and substitutions — independent of host OS and resolver binary — so developers and CI reuse
locked resolutions without downloading the resolver.

- **Refresh locked resolutions** (e.g. for dynamic versions or after a resolver upgrade):
  `bazel mod deps --repo_env=KOTLIN_DEPENDENCIES_REFRESH=1`
- **CI enforcement:** `--lockfile_mode=error` fails if any install lacks a fact (the extension still resolves once
  before Bazel reports the lockfile mismatch).
- **Credentials:** The resolver authenticates private repositories using `login`/`password` entries from `$NETRC` (or
  `~/.netrc`) and never stores credentials in `MODULE.bazel.lock`. Artifact downloads use Bazel's own downloader
  (`--credential_helper` and token-only netrc entries apply there, not to the resolver).

## Development

Install [Bazelisk](https://github.com/bazelbuild/bazelisk) as `bazel` to use the pinned Bazel version.

```bash
bazel run //tools/format              # Format Kotlin and Starlark (pass -- --check to verify)
bazel build //...                     # Build rules and resolver
bazel test //...                      # Run Starlark and resolver tests
bazel test //e2e:smoke                # Run an e2e workspace test (see e2e/BUILD.bazel for all)
bazel test //e2e:smoke_refresh        # Build native_image and verify fresh resolution matches lockfile
```

For faster e2e iteration, run `bazel test //... --lockfile_mode=error` inside a consumer directory under `e2e/`.
See [resolver/README.md](resolver/README.md) for running the resolver CLI, test filtering, native image builds, and
Gradle golden data, and [CONTRIBUTING.md](CONTRIBUTING.md) for release and resolver-pinning instructions.
