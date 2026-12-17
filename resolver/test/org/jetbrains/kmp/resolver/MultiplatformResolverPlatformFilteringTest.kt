package org.jetbrains.kmp.resolver

import kotlin.io.path.createTempDirectory
import kotlin.test.Test
import kotlin.test.assertNotNull
import kotlin.test.assertTrue
import kotlinx.coroutines.runBlocking
import org.jetbrains.amper.dependency.resolution.ResolutionPlatform
import org.junit.jupiter.api.Disabled

/**
 * Which platforms a library is collected for: `excludes X from <platforms>` for libraries that must
 * not leak into a platform, and `retains X on <platform>` for libraries that must not be wrongly
 * pruned. Manifests go in `resolver-manifests/platform-filtering/`.
 */
class MultiplatformResolverPlatformFilteringTest {
    @Test
    fun `excludes bundle packaged pom library from native platforms`() = runBlocking {
        val repositories =
            listOf(
                "https://repo1.maven.org/maven2",
            )
        val coordinates =
            listOf(
                // a plain JVM library, published with a POM only, with
                // `<packaging>bundle</packaging>`: no variant of it is expected for native
                // platforms, while its sources jar used to be collected into a `linux_x64` variant
                "com.google.guava:failureaccess:1.0.1",
            )
        val actual =
            testMultiplatformResolver(
                cachePath = createTempDirectory("resolution-cache"),
                repositories = repositories,
                substitutions = emptyMap(),
                platforms = setOf(ResolutionPlatform.LINUX_X64, ResolutionPlatform.JVM),
                credentials = noCredentials,
            ) { resolver ->
                resolver.resolve(coordinates)
            }

        assertUsingManifest(
            coordinates = coordinates,
            repositories = repositories,
            libraries = actual,
            manifestResourceFilepath =
                "resolver-manifests/platform-filtering/excludes-bundle-packaged-pom-library-from-native-platforms.json",
        )
    }

    @Test
    fun `retains bundle packaged pom library on android`() = runBlocking {
        val repositories =
            listOf(
                "https://repo1.maven.org/maven2",
                "https://dl.google.com/dl/android/maven2",
            )
        val coordinates =
            listOf(
                // its transitive `com.google.guava:failureaccess` is a plain JAR published with
                // `<packaging>bundle</packaging>`: a valid Android and JVM classpath library, which
                // used to be silently dropped from the `android` graph along with the exported
                // dependency pointing at it
                "com.google.guava:guava:33.3.1-android",
            )
        val actual =
            testMultiplatformResolver(
                cachePath = createTempDirectory("resolution-cache"),
                repositories = repositories,
                substitutions = emptyMap(),
                platforms = setOf(ResolutionPlatform.ANDROID, ResolutionPlatform.JVM),
                credentials = noCredentials,
            ) { resolver ->
                resolver.resolve(coordinates)
            }

        assertUsingManifest(
            coordinates = coordinates,
            repositories = repositories,
            libraries = actual,
            manifestResourceFilepath =
                "resolver-manifests/platform-filtering/retains-bundle-packaged-pom-library-on-android.json",
        )
    }

    @Test
    fun `excludes maven plugin packaged pom library from native platforms`() = runBlocking {
        val repositories =
            listOf(
                "https://repo1.maven.org/maven2",
            )
        val coordinates =
            listOf(
                // a POM based library with `<packaging>maven-plugin</packaging>`: like every
                // JVM-only packaging, it must not be collected for a KLIB platform, where it used
                // to get a variant with a `SourceJar` only
                "org.apache.maven.plugins:maven-compiler-plugin:3.13.0",
            )
        val actual =
            testMultiplatformResolver(
                cachePath = createTempDirectory("resolution-cache"),
                repositories = repositories,
                substitutions = emptyMap(),
                platforms = setOf(ResolutionPlatform.LINUX_X64, ResolutionPlatform.JVM),
                credentials = noCredentials,
            ) { resolver ->
                resolver.resolve(coordinates)
            }

        assertUsingManifest(
            coordinates = coordinates,
            repositories = repositories,
            libraries = actual,
            manifestResourceFilepath =
                "resolver-manifests/platform-filtering/excludes-maven-plugin-packaged-pom-library-from-native-platforms.json",
        )
    }

    @Test
    fun `retains pom packaged aggregator on android`() = runBlocking {
        val repositories =
            listOf(
                "https://repo1.maven.org/maven2",
            )
        val coordinates =
            listOf(
                // a POM only aggregator with `<packaging>pom</packaging>`: its modules are valid
                // Android classpath libraries, and the aggregator itself used to be silently
                // dropped from the `android` graph while resolving for `jvm`
                "org.codehaus.groovy:groovy-all:3.0.22",
            )
        val actual =
            testMultiplatformResolver(
                cachePath = createTempDirectory("resolution-cache"),
                repositories = repositories,
                substitutions = emptyMap(),
                platforms = setOf(ResolutionPlatform.ANDROID, ResolutionPlatform.JVM),
                credentials = noCredentials,
            ) { resolver ->
                resolver.resolve(coordinates)
            }

        assertUsingManifest(
            coordinates = coordinates,
            repositories = repositories,
            libraries = actual,
            manifestResourceFilepath =
                "resolver-manifests/platform-filtering/retains-pom-packaged-aggregator-on-android.json",
        )
    }

    // TODO(https://github.com/JetBrains/bazel-kmp-resolver/issues/9): The resolver prunes the
    // POM-packaged `skiko-js-wasm-runtime` archive as JVM-only. The Skiko team fixed their
    // publication in newer skiko versions; re-enable once this is addressed.
    @Test
    @Disabled("https://github.com/JetBrains/bazel-kmp-resolver/issues/9")
    fun `retains pom packaged skiko runtime archive of compose ui on wasm js`() = runBlocking {
        val repositories =
            listOf(
                "https://repo1.maven.org/maven2",
                "https://dl.google.com/dl/android/maven2",
            )
        val coordinates =
            listOf(
                // `ui-wasm-js` declares a runtime dependency on
                // `org.jetbrains.skiko:skiko-js-wasm-runtime`, a POM-packaged `.jar` archive
                // bundling `skiko.wasm` and `skiko.mjs` that must not be pruned as JVM-only
                "org.jetbrains.compose.ui:ui:1.8.2",
            )
        val actual =
            testMultiplatformResolver(
                cachePath = createTempDirectory("resolution-cache"),
                repositories = repositories,
                substitutions = emptyMap(),
                platforms = setOf(ResolutionPlatform.WASM_JS),
                credentials = noCredentials,
            ) { resolver ->
                resolver.resolve(coordinates)
            }

        val composeUiWasm = actual.single {
            it.platform == ResolutionPlatform.WASM_JS &&
                it.id ==
                    MultiplatformLibraryId(
                        "org.jetbrains.compose.ui",
                        "ui",
                        "1.8.2",
                    )
        }
        assertTrue(
            "org.jetbrains.skiko:skiko-js-wasm-runtime" in
                (composeUiWasm.dependencies + composeUiWasm.exportedDependencies),
            "Expected Compose UI wasm_js variant to retain dependency on skiko-js-wasm-runtime",
        )
        val skikoRuntime =
            assertNotNull(
                actual.singleOrNull {
                    it.platform == ResolutionPlatform.WASM_JS &&
                        it.id ==
                            MultiplatformLibraryId(
                                "org.jetbrains.skiko",
                                "skiko-js-wasm-runtime",
                                "0.9.4.2",
                            )
                },
                "Expected skiko-js-wasm-runtime variant to be collected for wasm_js",
            )
        assertTrue(
            skikoRuntime.artifacts.any {
                it.type != MultiplatformLibraryArtifact.Type.Maven.SourceJar
            },
            "Expected skiko-js-wasm-runtime to carry its runtime archive artifact, got: ${skikoRuntime.artifacts}",
        )
    }

    @Test
    fun `excludes gradle metadata jvm library from native platforms`() = runBlocking {
        val repositories =
            listOf(
                "https://repo1.maven.org/maven2",
                "https://dl.google.com/dl/android/maven2",
            )
        val coordinates =
            listOf(
                // a pure-Java library published with Gradle `.module` metadata, without any
                // `org.jetbrains.kotlin.platform.type` attribute: it must not be collected for
                // KLIB platforms, where it used to get a variant with a `SourceJar` only, its
                // transitive pure-Java dependencies leaking along with it
                "com.google.guava:guava:33.3.1-jre",
            )
        val actual =
            testMultiplatformResolver(
                cachePath = createTempDirectory("resolution-cache"),
                repositories = repositories,
                substitutions = emptyMap(),
                platforms = setOf(ResolutionPlatform.LINUX_X64, ResolutionPlatform.JVM),
                credentials = noCredentials,
            ) { resolver ->
                resolver.resolve(coordinates)
            }

        assertUsingManifest(
            coordinates = coordinates,
            repositories = repositories,
            libraries = actual,
            manifestResourceFilepath =
                "resolver-manifests/platform-filtering/excludes-gradle-metadata-jvm-library-from-native-platforms.json",
        )
    }

    @Test
    fun `excludes jvm only kotlin reflect from wasm js`() = runBlocking {
        val repositories =
            listOf(
                "https://repo1.maven.org/maven2",
            )
        val coordinates =
            listOf(
                "org.jetbrains.kotlin:kotlin-reflect:2.4.0",
            )
        val actual =
            testMultiplatformResolver(
                cachePath = createTempDirectory("resolution-cache"),
                repositories = repositories,
                substitutions = emptyMap(),
                platforms = setOf(ResolutionPlatform.WASM_JS),
                credentials = noCredentials,
            ) { resolver ->
                resolver.resolve(coordinates)
            }

        assertUsingManifest(
            coordinates = coordinates,
            repositories = repositories,
            libraries = actual,
            manifestResourceFilepath =
                "resolver-manifests/platform-filtering/excludes-jvm-only-kotlin-reflect-from-wasm-js.json",
        )
    }

    @Test
    fun `excludes jvm only checker qual from wasm js and native platforms`() = runBlocking {
        val repositories =
            listOf(
                "https://repo1.maven.org/maven2",
            )
        val coordinates =
            listOf(
                // JVM only library
                "org.checkerframework:checker-qual:3.43.0",
            )
        val actual =
            testMultiplatformResolver(
                cachePath = createTempDirectory("resolution-cache"),
                repositories = repositories,
                substitutions = emptyMap(),
                platforms =
                    setOf(
                        ResolutionPlatform.WASM_JS,
                        ResolutionPlatform.LINUX_X64,
                        ResolutionPlatform.JVM,
                    ),
                credentials = noCredentials,
            ) { resolver ->
                resolver.resolve(coordinates)
            }

        assertUsingManifest(
            coordinates = coordinates,
            repositories = repositories,
            libraries = actual,
            manifestResourceFilepath =
                "resolver-manifests/platform-filtering/excludes-jvm-only-checker-qual-from-wasm-js-and-native-platforms.json",
        )
    }

    @Test
    fun `excludes transitive jvm only dependencies from wasm js`() = runBlocking {
        val repositories =
            listOf(
                "https://repo1.maven.org/maven2",
                "https://cache-redirector.jetbrains.com/packages.jetbrains.team/maven/p/grazi/grazie-platform-public",
            )
        val coordinates =
            listOf(
                "ai.jetbrains.code.files:code-files-model:1.0.0-beta.167",
            )
        val actual =
            testMultiplatformResolver(
                cachePath = createTempDirectory("resolution-cache"),
                repositories = repositories,
                substitutions = emptyMap(),
                platforms = setOf(ResolutionPlatform.WASM_JS),
                credentials = noCredentials,
            ) { resolver ->
                resolver.resolve(coordinates)
            }

        assertUsingManifest(
            coordinates = coordinates,
            repositories = repositories,
            libraries = actual,
            manifestResourceFilepath =
                "resolver-manifests/platform-filtering/excludes-transitive-jvm-only-dependencies-from-wasm-js.json",
        )
    }

    @Test
    fun `excludes kotlinx browser from ktor jvm variant`() = runBlocking {
        val repositories =
            listOf(
                "https://repo1.maven.org/maven2",
            )
        val coordinates =
            listOf(
                // depends on the wasmJs-only `kotlinx-browser`, skipped on JVM
                "io.ktor:ktor-client-core:3.4.3",
            )
        val actual =
            testMultiplatformResolver(
                cachePath = createTempDirectory("resolution-cache"),
                repositories = repositories,
                substitutions = emptyMap(),
                // reversed on purpose: the manifest must not depend on the order platforms are
                // requested in
                platforms = setOf(ResolutionPlatform.JVM, ResolutionPlatform.WASM_JS),
                credentials = noCredentials,
            ) { resolver ->
                resolver.resolve(coordinates)
            }

        assertUsingManifest(
            coordinates = coordinates,
            repositories = repositories,
            libraries = actual,
            manifestResourceFilepath =
                "resolver-manifests/platform-filtering/excludes-kotlinx-browser-from-ktor-jvm-variant.json",
        )
    }

    @Test
    fun `excludes android aar library from jvm`() = runBlocking {
        val repositories =
            listOf(
                "https://repo1.maven.org/maven2",
                "https://dl.google.com/dl/android/maven2",
            )
        val coordinates =
            listOf(
                // a jar
                "org.jetbrains.kotlinx:kotlinx-coroutines-android:1.10.2",
                // a KMP library without Android variant, falling back to its JVM variant
                "androidx.annotation:annotation:1.9.1",
                // an aar, collected for `android` only
                "androidx.annotation:annotation-experimental:1.4.1",
            )
        val actual =
            testMultiplatformResolver(
                cachePath = createTempDirectory("resolution-cache"),
                repositories = repositories,
                substitutions = emptyMap(),
                platforms = setOf(ResolutionPlatform.ANDROID, ResolutionPlatform.JVM),
                credentials = noCredentials,
            ) { resolver ->
                resolver.resolve(coordinates)
            }

        assertUsingManifest(
            coordinates = coordinates,
            repositories = repositories,
            libraries = actual,
            manifestResourceFilepath =
                "resolver-manifests/platform-filtering/excludes-android-aar-library-from-jvm.json",
        )
    }

    @Test
    fun `excludes android aar transitive dependencies from jvm and native platforms`() =
        runBlocking {
            val repositories =
                listOf(
                    "https://repo1.maven.org/maven2",
                    "https://dl.google.com/dl/android/maven2",
                )
            val coordinates =
                listOf(
                    // an `.aar` library: its dependency nodes must not leak into other platforms
                    "androidx.core:core-ktx:1.15.0",
                )
            val actual =
                testMultiplatformResolver(
                    cachePath = createTempDirectory("resolution-cache"),
                    repositories = repositories,
                    substitutions = emptyMap(),
                    platforms =
                        setOf(
                            ResolutionPlatform.ANDROID,
                            ResolutionPlatform.JVM,
                            ResolutionPlatform.LINUX_X64,
                        ),
                    credentials = noCredentials,
                ) { resolver ->
                    resolver.resolve(coordinates)
                }

            assertUsingManifest(
                coordinates = coordinates,
                repositories = repositories,
                libraries = actual,
                manifestResourceFilepath =
                    "resolver-manifests/platform-filtering/excludes-android-aar-transitive-dependencies-from-jvm-and-native-platforms.json",
            )
        }
}
