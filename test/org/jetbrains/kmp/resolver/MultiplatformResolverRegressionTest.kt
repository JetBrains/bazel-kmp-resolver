package org.jetbrains.kmp.resolver

import kotlin.io.path.createTempDirectory
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFailsWith
import kotlin.test.assertTrue
import kotlinx.coroutines.runBlocking
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import org.jetbrains.amper.dependency.resolution.ResolutionPlatform
import org.junit.jupiter.api.Disabled

/**
 * Bugs found in specific publications or dependency graphs that do not fit any of the other suites,
 * e.g. unusual Gradle module metadata or graph walk orders. Prefer a focused suite when one fits;
 * disabled tests link the GitHub issue that tracks them. Manifests go in
 * `resolver-manifests/regression/`.
 */
class MultiplatformResolverRegressionTest {
    @Test
    @Disabled("https://github.com/JetBrains/bazel-kmp-resolver/issues/11")
    fun `normalizes relative gradle module file urls of guava android artifacts`() = runBlocking {
        val repositories =
            listOf(
                "https://repo1.maven.org/maven2",
                "https://dl.google.com/dl/android/maven2",
            )
        val coordinates =
            listOf(
                // `guava:33.3.1-jre` declares its `android*Elements` file with a relative URL
                // `../33.3.1-android/guava-33.3.1-android.jar`; resolved URLs must be normalized
                // without `..` segments and carry matching `33.3.1-android` version and sources
                // metadata
                "com.google.guava:guava:31.1-android",
                "com.google.guava:guava:33.3.1-jre",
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

        val androidGuava = actual.single {
            it.platform == ResolutionPlatform.ANDROID &&
                it.id.groupId == "com.google.guava" &&
                it.id.artifactId == "guava"
        }
        val classpathJar =
            androidGuava.getArtifacts(MultiplatformLibraryArtifact.Type.Maven.ClasspathJar).single()
        assertEquals(
            listOf(
                "https://repo1.maven.org/maven2/com/google/guava/guava/33.3.1-android/guava-33.3.1-android.jar",
            ),
            classpathJar.urls,
        )
        assertEquals("33.3.1-android", classpathJar.version)

        val sourceJars =
            androidGuava.getArtifacts(MultiplatformLibraryArtifact.Type.Maven.SourceJar)
        assertTrue(
            sourceJars.all { sourceJar ->
                sourceJar.version == "33.3.1-android" &&
                    sourceJar.urls.all { url ->
                        ".." !in url && url.endsWith("/guava-33.3.1-android-sources.jar")
                    }
            },
            "Expected normalized 33.3.1-android sources jar metadata, but got: $sourceJars",
        )
    }

    @Test
    fun `follows jetbrains compose android variant redirects to androidx compose`() = runBlocking {
        val repositories =
            listOf(
                "https://repo1.maven.org/maven2",
                "https://dl.google.com/dl/android/maven2",
            )
        val coordinates =
            listOf(
                // the Android variant of the JetBrains Compose runtime redirects to the AndroidX
                // Compose ones, while its JVM variant is the jar of the module its desktop variant
                // is published in
                "org.jetbrains.compose.runtime:runtime:1.8.2",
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
                "resolver-manifests/regression/follows-jetbrains-compose-android-variant-redirects-to-androidx-compose.json",
        )
    }

    @Test
    @Disabled("https://github.com/JetBrains/bazel-kmp-resolver/issues/10")
    fun `resolves androidx compose ui with androidx core diamond version conflict and constraints`() =
        runBlocking {
            val repositories =
                listOf(
                    "https://repo1.maven.org/maven2",
                    "https://dl.google.com/dl/android/maven2",
                )
            val coordinates =
                listOf(
                    // pulls `androidx.core:core` via multiple paths and dependency constraints
                    // (`1.12.0` and `1.1.0 -> 1.12.0`), producing distinct `MavenDependencyImpl`
                    // instances for the same resolved GAV in RUNTIME scope
                    "androidx.compose.ui:ui:1.8.2",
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
                            ResolutionPlatform.IOS_ARM64,
                        ),
                    credentials = noCredentials,
                ) { resolver ->
                    resolver.resolve(coordinates)
                }

            assertEquals(
                setOf(
                    ResolutionPlatform.ANDROID,
                    ResolutionPlatform.JVM,
                    ResolutionPlatform.IOS_ARM64,
                ),
                actual
                    .filter {
                        it.id == MultiplatformLibraryId("androidx.compose.ui", "ui", "1.8.2")
                    }
                    .map { it.platform }
                    .toSet(),
            )
            val androidCore = actual.single {
                it.platform == ResolutionPlatform.ANDROID &&
                    it.id.groupId == "androidx.core" &&
                    it.id.artifactId == "core"
            }
            assertTrue(
                androidCore.getArtifacts(MultiplatformLibraryArtifact.Type.Maven.Aar).isNotEmpty(),
            )
        }

    @Test
    fun `resolves directly requested native module without kmp parent`() = runBlocking {
        val repositories =
            listOf(
                "https://repo1.maven.org/maven2",
            )
        val coordinates =
            listOf(
                // the linuxx64 variant itself, not the `kotlinx-datetime` umbrella: no node of
                // this graph has a KMP parent, and the requested module must still be collected
                "org.jetbrains.kotlinx:kotlinx-datetime-linuxx64:0.7.1",
            )
        val actual =
            testMultiplatformResolver(
                cachePath = createTempDirectory("resolution-cache"),
                repositories = repositories,
                substitutions = emptyMap(),
                platforms = setOf(ResolutionPlatform.LINUX_X64),
                credentials = noCredentials,
            ) { resolver ->
                resolver.resolve(coordinates)
            }

        assertUsingManifest(
            coordinates = coordinates,
            repositories = repositories,
            libraries = actual,
            manifestResourceFilepath =
                "resolver-manifests/regression/resolves-directly-requested-native-module-without-kmp-parent.json",
        )
    }

    @Test
    fun `resolves jvm variant reached through pom library before its kmp library`() = runBlocking {
        val repositories =
            listOf(
                "https://repo1.maven.org/maven2",
            )
        val coordinates =
            listOf(
                // a pom-only JVM library depending directly on `kotlinx-coroutines-core-jvm`
                // (of the IntelliJ fork), listed first so that the dependency graph walk meets
                // that variant as its child before meeting it as the KMP library's one
                "com.google.devtools.ksp:symbol-processing-aa-embeddable:2.3.6",
                "org.jetbrains.intellij.deps.kotlinx:kotlinx-coroutines-core:1.10.2-intellij-1",
            )
        val actual =
            testMultiplatformResolver(
                cachePath = createTempDirectory("resolution-cache"),
                repositories = repositories,
                substitutions = emptyMap(),
                platforms = setOf(ResolutionPlatform.JVM),
                credentials = noCredentials,
            ) { resolver ->
                resolver.resolve(coordinates)
            }

        assertUsingManifest(
            coordinates = coordinates,
            repositories = repositories,
            libraries = actual,
            manifestResourceFilepath =
                "resolver-manifests/regression/resolves-jvm-variant-reached-through-pom-library-before-its-kmp-library.json",
        )
    }

    @Test
    fun `reports kotlin inject ios klib checksum mismatches`() = runBlocking {
        val repositories = listOf("https://repo.maven.apache.org/maven2")
        val coordinates =
            listOf(
                "me.tatarka.inject:kotlin-inject-runtime:0.9.0",
                "me.tatarka.inject:kotlin-inject-runtime-kmp:0.9.0",
            )
        val fixture =
            TestResourceReader.readResource(
                    "resolver-publications/kotlin-inject-0.9.0-ios-arm64-checksum-mismatch.json",
                )
                .use { input ->
                    Json.parseToJsonElement(input.reader().readText()).jsonObject
                }
        val failure =
            assertFailsWith<IllegalArgumentException> {
                testMultiplatformResolver(
                    cachePath = createTempDirectory("resolution-cache"),
                    repositories = repositories,
                    substitutions = emptyMap(),
                    platforms = setOf(ResolutionPlatform.IOS_ARM64),
                    credentials = noCredentials,
                ) { resolver ->
                    resolver.resolve(coordinates)
                }
            }
        val failureMessage = failure.message.orEmpty()

        assertTrue("Hashes do not match for sha512" in failureMessage, failureMessage)
        fixture.getValue("artifacts").jsonArray.forEach { artifactElement ->
            val artifact = artifactElement.jsonObject
            assertTrue(artifact.getValue("coordinate").jsonPrimitive.content in failureMessage)
            assertTrue(artifact.getValue("declaredSha512").jsonPrimitive.content in failureMessage)
            assertTrue(artifact.getValue("observedSha512").jsonPrimitive.content in failureMessage)
        }
    }
}
