# bazel-kmp-resolver

A resolver of Kotlin Multiplatform dependencies that produces a manifest of that resolution. The `kotlin_dependencies`
module extension of this repository runs it, see the [README](../README.md) of the repository.

## Usage

The resolver is not meant to be used standalone, but you could try it out by running (from the repository root):

```shell
bazel run //resolver:bazel-kmp-resolver -- --output-manifest-file="$PWD/build/kmp-local-cache/manifest.json" --cache-dir="$PWD/build/kmp-local-cache" --repository=https://repo1.maven.org/maven2 --repository=https://dl.google.com/dl/android/maven2 --repository-credentials-file="$PWD/resolver/testResources/credentials.json" --coordinate=io.ktor:ktor-client-cio:3.5.0 --platform=jvm --platform=android
```

The `wasmjs` platform additionally needs `--node-executable` and `--npm-cli-js` (absolute paths of a Node.js executable
and its `npm-cli.js`).

`bazel run` starts the program in its runfiles directory, so pass absolute paths (`$PWD/...`) for every file or
directory argument.

### Authentication

Private repositories are authenticated in two ways, both optional:

- `--repository-credentials-file`: a JSON list of `{"repositoryUrl", "username", "password"}` entries, sent as basic
  authentication with the requests under each repository URL (Bazel's `kmp.bzl` fills it from `NETRC`).
- `--credential-helper=[scope=]path`: a [Bazel credential helper](https://github.com/EngFlow/credential-helper-spec),
  run as `path get` with `{"uri": "..."}` on its standard input, whose `headers` are added to every request of a matching
  host. The syntax and matching rules are those of Bazel's `--credential_helper` (`%workspace%` is not expanded, the
  caller passes an absolute path or a name found on `PATH`). Answers are cached per URI until their `expires` timestamp,
  or for `--credential-helper-cache-duration-ms` (30 minutes) without one; a helper not answering within
  `--credential-helper-timeout-ms` (10 seconds), exiting with an error, or printing an invalid answer fails the
  resolution.

Both go through the same HTTP client, which authenticates every request of the resolver: a host a helper applies to is
authenticated by that helper alone, even when it returns no header, and the credentials file serves the other hosts,
as in Bazel.

## Building

Install [Bazelisk](https://github.com/bazelbuild/bazelisk) as `bazel`. Use the version in `.bazeliskversion` to
match CI and the cloud installer. Bazelisk reads `.bazelversion` to select [Bazel](https://bazel.build).
Bazel downloads the JDKs, Node.js, ktfmt and GraalVM. Building the native image also requires a C toolchain.
The resolver, its tests and its `BUILD.bazel` are in `resolver/`.

```shell
bazel build //...
```

## Formatting

The formatter runs ktfmt (kotlinlang style) on Kotlin sources and Buildifier on Starlark files
(`BUILD.bazel`, `*.bzl`, `MODULE.bazel`). It fixes lint warnings where possible and reports the rest.
The native ktfmt binary is available on linux-x64, macos-arm64 and windows-x64.

```shell
bazel run //tools/format            # format the sources in place
bazel run //tools/format -- --check # fail on formatting issues or lint warnings
```

## Tests

```shell
bazel test //...                                                         # all tests, one Bazel target per test class
bazel test //resolver:CliNameTest                                        # a single test class
bazel test //resolver:CliNameTest --test_filter='CliNameTest#cliName is unique'  # a single test method
```

`--test_filter` is matched against `<fully qualified class>#<method>` (see `PatternFilter` of contrib_rules_jvm):

- Without `#` it is a regular expression searched anywhere in that string: `--test_filter=CliNameTest` runs a class,
  `--test_filter='cliName is unique'` runs the methods whose name contains the text.
- With `#` the method part must be the complete method name: `--test_filter='CliNameTest#cliName is unique'`.
- Several methods of a class: `--test_filter='CliNameTest#cliName is unique,compare cliName json'`.
- The characters `( ) { } * + ? ^ $` are matched literally, so backticked Kotlin names with spaces or parentheses work, but `.*`
  is not a wildcard (`.`, `[...]` and `|` are still regular expression syntax).

A filter that matches no test passes with an empty report.

Bazel compiles the tests together and creates one target for each `resolver/test/**/*Test.kt` file. Match the file name
to the class name and the directory to its package. For example, `resolver/test/org/jetbrains/kmp/resolver/CliNameTest.kt`
becomes `//resolver:CliNameTest`. Give each test class a unique name and keep helpers in files without the `Test.kt` suffix.

When a golden-data comparison fails, the diff files are written to `bazel-testlogs/<target>/test.outputs/`.

In `resolver/BUILD.bazel`, list tests that contact external repositories in `_NETWORK_TESTS` and tests that need Bazel's
Node.js distribution in `_NODE_TESTS`. The Linux sandbox limits tests without the `requires-network` tag to loopback.

## Native image

Building the GraalVM native image takes minutes and is not part of `//...`:

```shell
bazel build //resolver:native_image      # bazel-bin/resolver/bazel-kmp-resolver-<os>-<arch>[.exe]
bazel test //resolver:native_image_test
bazel run //resolver:native_image_test   # interactive: offers to update the golden manifest
```

Install the Xcode command line tools on macOS, GCC and zlib headers on Linux, or MSVC on Windows.
On Windows, use a Visual Studio Developer Command Prompt and add `--config=msvc` to each native image
command, e.g. `bazel test --config=msvc //resolver:native_image_test`. This forwards `INCLUDE`, `LIB`, `LIBPATH`
and `PATH` for that invocation.

Bazel builds the image locally and keeps it out of the disk and remote caches. Run `bazel clean` after changing
the host compiler, linker, SDK or system libraries, since Bazel cannot detect those changes.

To share the GraalVM downloads between machines or CI jobs, fetch all archives into a repository cache and pass
it to later builds:

```shell
bazel fetch //tools/native-image:all_graalvm_archives --repository_cache=/path/to/cache
bazel build //resolver:native_image --repository_cache=/path/to/cache
```

## Gradle golden data

The resolver tests compare their results with checked-in snapshots from the [Gradle test projects](testResources/gradleProjects).
Only regenerating those snapshots requires Gradle. Bazel downloads the pinned Gradle distribution and JDK.
With Android SDK platform 37 installed, run the following command to refresh the snapshots.

```shell
bazel run //tools/gradle-golden-data
```
