# Android dependency proxies

A Kotlin Multiplatform coordinate can select an Android variant with no binary of its own.
For example, `org.jetbrains.compose.runtime:runtime:1.8.2` exports the AndroidX Compose
runtime AAR and coroutines, and also declares private dependencies.

The hub calls this variant a **proxy** because its public label stands in for the
dependencies it forwards. It can represent one library, several libraries or an empty
group. The hub infers this role from the absence of an AAR or classpath JAR. The
resolver needs no special marker.

A `java_library` or `java_import` forwards classes while dropping the Android providers
that carry manifests, compiled resources, assets and native libraries. Compilation can
succeed even when packaging inputs are missing.

## What the hub generates

For a chain of exported dependencies, the hub connects the two AARs directly.

```text
Resolved     A.aar → B → C → D.aar
Generated    A.aar → D.aar
             B     → D.aar  (alias)
             C     → D.aar  (alias)
```

Only Android variants without a binary are expanded. A source JAR alone does not
count as a binary. Expansion stops at AARs, JARs and explicit overrides. Dependencies
declared by B stay off D. A dependency is exported if at least one path to it consists
entirely of exported edges. Otherwise it stays private.

Every coordinate keeps its public label. A single export with no other dependencies
uses a Bazel alias. An aggregate that forwards Android providers uses
`android_library`. When it has private dependencies, the hub supplies a Java source
containing only a package declaration because `rules_android` 0.8.2 requires sources
or resources for `deps`. This adds no classes.

## JARs with Android dependencies

A library published as a JAR can still depend on an AAR (or an explicit Android override).
For example, `org.jetbrains.kotlinx:kotlinx-coroutines-play-services` is a JAR that
exports `com.google.android.gms:play-services-tasks` (an AAR), which in turn depends on
`com.google.android.gms:play-services-basement` (an AAR carrying resources and manifest
entries).

Because `java_import` only forwards `JavaInfo`, emitting `java_import` for that JAR
would strip all transitive Android providers before they reach an `android_library` or
`android_binary` consumer.

After proxy inlining and cycle breaking, the hub propagates Android-provider reachability
backwards from every AAR and explicit override. Any JAR variant on `android` whose
dependencies reach one of those targets is emitted as two targets:

```text
Resolved     J.jar → A.aar
Generated    J        android_library(exports = [":J-import", ":A"])   (public)
             J-import java_import(jars = [J.jar])                      (private)
```

- `J` keeps the public coordinate label, exports its own JAR and exported dependencies,
  keeps private dependencies in `deps` (with `Empty.java`), and forwards all Android
  providers.
- `J-import` holds the JAR (and `srcjar` when `fetch_sources` is enabled) privately; the
  `-` separator cannot collide with any sanitized target name.
- JARs that do not reach any AAR or override stay plain `java_import` targets, so pure
  JAR graphs do not load `rules_android`.

With an Android SDK installed, run `bazel test //...` in [e2e/android](../e2e/android).
The [analysis checks](../e2e/android/check_redirect.bzl) verify Android packaging inputs
and Java classpaths across both Compose proxies and `kotlinx-coroutines-play-services`
(`JAR → AAR`), and the Android build tests verify AAPT2 resource linking against those
transitive AAR resources.
