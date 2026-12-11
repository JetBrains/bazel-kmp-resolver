# bazel-kmp-resolver

A resolver of Kotlin Multiplatform dependencies that produces a manifest of that resolution, to be used notably in Bazel
repository rules

## Usage

The resolver is not meant to be use standalone, it will be used in a Bazel repository rule.

But you could try it out by running:

```shell
bazel run //:bazel-kmp-resolver -- --output-manifest-file="$PWD/build/kmp-local-cache/manifest.json" --cache-dir="$PWD/build/kmp-local-cache" --repository=https://repo1.maven.org/maven2 --repository=https://dl.google.com/dl/android/maven2 --repository-credentials-file="$PWD/testResources/credentials.json" --coordinate=io.ktor:ktor-client-cio:3.5.0 --platform=jvm --platform=android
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

The project is built with [Bazel](https://bazel.build) (the version in `.bazelversion`; use
[Bazelisk](https://github.com/bazelbuild/bazelisk) as `bazel`). JDKs, Node.js, ktfmt and GraalVM are downloaded by Bazel,
only a C toolchain is needed for the native image.

```shell
bazel build //...
```

## Formatting

Kotlin is formatted with ktfmt (kotlinlang style) and the Starlark files (`BUILD.bazel`, `*.bzl`, `MODULE.bazel`) with
buildifier, which also fixes or reports its lint warnings. ktfmt publishes a native binary for linux-x64, macos-arm64
and windows-x64 only; on other platforms the command fails with "No matching toolchains found".

```shell
bazel run //tools/format            # format the sources in place
bazel run //tools/format -- --check # fail if a file is not formatted or has a lint warning
```

## Tests

```shell
bazel test //...                              # all tests, one Bazel target per test class
bazel test //:CliNameTest                     # a single test class
bazel test //:CliNameTest --test_filter='cliName is unique'  # the test methods whose name contains the text
```

`--test_filter` is matched against `<fully qualified class>#<method>` (see `PatternFilter` of contrib_rules_jvm):

- Without `#` it is a regular expression searched anywhere in that string: `--test_filter=CliNameTest` runs a class,
  `--test_filter='cliName is unique'` runs the methods whose name contains the text.
- With `#` the method part must be the complete method name: `--test_filter='CliNameTest#cliName is unique'`.
- Several methods of a class: `--test_filter='CliNameTest#cliName is unique,compare cliName json'`.
- The characters `( ) { } * + ? ^ $` are matched literally, so backticked Kotlin names with spaces or parentheses work, but `.*`
  is not a wildcard (`.`, `[...]` and `|` are still regular expression syntax).

A filter that matches no test passes with an empty report.

Every test class (`*Test.kt`) needs its own `resolver_test(name = "<class name>")` in `BUILD.bazel`; the build fails
if one is missing. Helpers shared by the tests go into files not named `*Test.kt`.

When a golden-data comparison fails, the diff files are written to `bazel-testlogs/<target>/test.outputs/`.

Some tests use the network (`requires-network`) and Node.js, which Bazel downloads. On Linux the sandbox denies the
other tests the network (loopback excepted).

## Native image

Building the GraalVM native image takes minutes and is not part of `//...`:

```shell
bazel build //:native_image   # bazel-bin/bazel-kmp-resolver-<os>-<arch>[.exe]
bazel test //:native_image_test
bazel run //:native_image_test  # interactive: offers to update the golden manifest
```

It needs the host C toolchain (Xcode command line tools, gcc and zlib headers, or MSVC). On Windows the native image must
be built from a Developer prompt (or any shell with the MSVC environment, e.g. after `vcvars64.bat`): `.bazelrc` forwards
`INCLUDE`, `LIB`, `LIBPATH` and `PATH` to the build actions.

Bazel does not track the C toolchain itself, only a fingerprint of the compiler, the linker and (on macOS and Windows)
the SDK: the image is rebuilt when one of those is upgraded. Other system libraries and headers (libc, zlib) are not
checked, so run `bazel clean` after upgrading them. The image is never stored in a remote or disk cache.

To share the GraalVM downloads
between machines or CI jobs, fetch all archives into a repository cache and pass it to later builds:

```shell
bazel fetch //tools/native-image:all_graalvm_archives --repository_cache=/path/to/cache
bazel build //:native_image --repository_cache=/path/to/cache
```

## Gradle golden data

To re-resolve the Gradle test projects in `testResources/gradleProjects` with the Gradle distribution Bazel downloads
(needs an Android SDK), run:

```shell
bazel run //tools/gradle-golden-data
```
