# Gradle Test Projects

This directory contains test 'Gradle Projects' that can be used to compare the resolver against the
Gradle resolution.

Update the projects with `bazel run //tools/gradle-golden-data` from the repository root. It runs the pinned Gradle
distribution Bazel downloads on Bazel's JDK and requires — since the 'kmp-popular' project has an Android target with
`compileSdk = 37` — an Android SDK providing API level 37 (`ANDROID_HOME`).

## Golden Data

The golden data is located in 'golden-data/{project name}/{targetName}.{scope}.txt' (e.g.
'android.runtime.txt'), one file per target and resolution scope ('compile' or 'runtime').

```
{ for each artifact in the project }
  {{GAV}}
  {{SHA 512 hash of the artifact}}
  {{SHA 256 hash of the artifact}}
  {{SHA 1 hash of the artifact}}
```

## Projects

### kmp-coroutines

Defines a Kotlin Multiplatform project that uses coroutines.

### kmp-popular

Defines a Kotlin Multiplatform project that uses a selection of popular Kotlin Multiplatform
libraries (ktor-client, koin, okio, kotlinx-collections-immutable, kotlinx-datetime,
kotlinx-serialization-json, kermit, multiplatform-settings).

### kmp-sqliter

Defines a Kotlin Multiplatform project that uses sqliter.
