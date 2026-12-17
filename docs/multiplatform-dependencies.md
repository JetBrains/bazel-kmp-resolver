# Common dependency labels for Kotlin Multiplatform

**Decision recorded 2026-12-14.** Dependency direction is decided; implementation is deferred until public APIs are
agreed with the `rules_kotlin` maintainers (our current dev dependency, `rules_kotlin` 2.4.21, does not yet ship
Native import rules or multiplatform conditions).

## Goal

Declare a Maven dependency once across platforms (like Gradle's `commonMain`), letting Bazel select the platform
variant:

```starlark
kt_multiplatform_library(
    name = "shared",
    platforms = ["jvm", "android", "ios_arm64"],
    srcs = ["Greeting.kt"],
    deps = ["@kotlin_deps//:org_jetbrains_kotlinx_kotlinx_coroutines_core"],
)
```

Today the [hub](../private/hub.bzl) generates explicit platform packages (`//jvm`, `//android`, `//ios_arm64`, …) and
reserves the root package for these common aliases.

## Ownership

Production dependency direction: **`rules_kotlin_dependencies` → `rules_kotlin`** (`rules_kotlin` stays independent of
any specific dependency manager).

- **`rules_kotlin`** owns compilation, transitions, public platform conditions, providers, and precompiled artifact
  import rules.
- **`rules_kotlin_dependencies`** owns Maven resolution, lockfile facts, downloads, platform targets, and root aliases
  consuming those public conditions and import rules.

OS/CPU constraints alone cannot distinguish JVM vs. Kotlin/Native on `macos_arm64` or Android local host tests, and
duplicating platform flags across both repos would risk transition drift.

## Why we keep `java_import` for now

**Decision recorded 2026-12-15.** The [hub](../private/hub.bzl) uses `java_import` for JVM and Android classpath JARs:
it handles Java and Kotlin bytecode, supports multiple JARs per variant, supplies `JavaInfo` for
[Kotlin consumers](../e2e/rules_kotlin), and keeps `rules_kotlin` optional for Java-only projects.

Revisit `kt_jvm_import` if a consumer needs `KtJvmInfo` or hits Kotlin metadata/inline-function issues (verifying
multi-JAR variants and `JavaInfo`-only overrides first).

## When we resume

1. **Upstream contract:** Agree on public platform conditions and Native import rules in `rules_kotlin`; test via
   `local_path_override` before adding a regular `bazel_dep`.
2. **Root aliases:** Generate root `select()` aliases alongside explicit platform labels (selecting Android / Native /
   JVM, then the specific Native target; missing Native variants must fail clearly rather than fall back to JVM).
3. **Replace provisional [`KlibInfo`](../klib.bzl):** Switch to upstream `kt_klib_import` / `KtKlibInfo` (Bazel
   providers are nominal), handling separate CInterop imports and artifact-less variants such as the compiler-supplied
   Native stdlib.
4. **Tests:** Extend [e2e/rules_kotlin](../e2e/rules_kotlin) to compile a common dependency across JVM, Android
   (including host test), and Native, plus a missing-Native-variant case.

*Prototype reference:* `rules_kotlin` commit `46bbfd32` (`examples/kmp/shared/BUILD.bazel`,
`src/main/starlark/core/repositories/kmp_maven_impl.bzl`, `kotlin/internal/kmp/multiplatform.bzl`, `kotlin/native.bzl`)
— verify against the released API before implementing.
