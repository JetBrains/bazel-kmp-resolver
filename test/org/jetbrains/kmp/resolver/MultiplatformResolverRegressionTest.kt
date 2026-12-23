package org.jetbrains.kmp.resolver

import com.sun.net.httpserver.HttpHandler
import java.security.MessageDigest
import kotlin.io.path.createTempDirectory
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertTrue
import kotlinx.coroutines.runBlocking
import org.jetbrains.amper.dependency.resolution.ResolutionPlatform
import org.jetbrains.kmp.resolver.http.respond
import org.jetbrains.kmp.resolver.http.urlOf
import org.jetbrains.kmp.resolver.http.withLocalHttpServer
import org.junit.jupiter.api.Disabled

/**
 * Bugs found in specific publications or dependency graphs that do not fit any of the other suites,
 * e.g. unusual Gradle module metadata or graph walk orders. Prefer a focused suite when one fits;
 * disabled tests link the GitHub issue that tracks them. Manifests go in
 * `resolver-manifests/regression/`.
 */
class MultiplatformResolverRegressionTest {
    @Test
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
        assertEquals(
            "sha1-NhYrO06d9n2ukNtiosVGFspCwb0=",
            classpathJar.integrity.asBazelIntegrityString(),
        )

        val sources =
            androidGuava.getArtifacts(MultiplatformLibraryArtifact.Type.Maven.SourceJar).single()
        assertEquals(classpathJar.version, sources.version)
        assertEquals(
            listOf(
                "https://repo1.maven.org/maven2/com/google/guava/guava/33.3.1-android/guava-33.3.1-android-sources.jar",
            ),
            sources.urls,
        )
        assertEquals(
            "sha1-KuKg6uE/iGFZZR7TpBqXuWgTegY=",
            sources.integrity.asBazelIntegrityString(),
        )

        val jvmGuava = actual.single {
            it.platform == ResolutionPlatform.JVM &&
                it.id.groupId == "com.google.guava" &&
                it.id.artifactId == "guava"
        }
        val jvmJar =
            jvmGuava.getArtifacts(MultiplatformLibraryArtifact.Type.Maven.ClasspathJar).single()
        val jvmSources =
            jvmGuava.getArtifacts(MultiplatformLibraryArtifact.Type.Maven.SourceJar).single()
        val jvmBase =
            "https://repo1.maven.org/maven2/com/google/guava/guava/33.3.1-jre/guava-33.3.1-jre"
        assertEquals("33.3.1-jre", jvmJar.version)
        assertEquals(listOf("$jvmBase.jar"), jvmJar.urls)
        assertEquals("sha1-hS+LNj2gER6BlGACHKaTysyj6Ns=", jvmJar.integrity.asBazelIntegrityString())
        assertEquals(jvmJar.version, jvmSources.version)
        assertEquals(listOf("$jvmBase-sources.jar"), jvmSources.urls)
        assertEquals(
            "sha1-54jJvEHvK8u4l5T3k9qbV2td3jg=",
            jvmSources.integrity.asBazelIntegrityString(),
        )
    }

    @Test
    fun `relative jar without sibling metadata resolves without the declaring sources`() =
        runBlocking {
            val declaring = "/org/example/lib/1/lib-1"
            val binary = "/org/example/lib/2/lib-2.jar"
            val pom =
                """
                <project xmlns="http://maven.apache.org/POM/4.0.0">
                  <!-- do_not_remove: published-with-gradle-metadata -->
                  <modelVersion>4.0.0</modelVersion>
                  <groupId>org.example</groupId>
                  <artifactId>lib</artifactId>
                  <version>1</version>
                </project>
                """
                    .trimIndent()
            val variants =
                listOf("api", "runtime").joinToString(",") { usage ->
                    """
            {
              "name": "${usage}Elements",
              "attributes": {"org.gradle.category":"library","org.gradle.usage":"java-$usage","org.gradle.libraryelements":"jar"},
              "files": [{"name":"lib-2.jar","url":"./../2/lib-2.jar"}]
            }
            """
                }
            val module =
                """
            {
              "formatVersion": "1.1",
              "component": {"group":"org.example","module":"lib","version":"1"},
              "variants": [$variants]
            }
        """
                    .trimIndent()
            val files =
                mapOf(
                    "$declaring.pom" to pom,
                    "$declaring.module" to module,
                    "$declaring-sources.jar" to "declaring sources",
                    binary to "binary",
                )
            val repository = HttpHandler { exchange ->
                val path = exchange.requestURI.normalize().path
                val content = files[path.removeSuffix(".sha1")]?.toByteArray()
                when {
                    content == null -> exchange.respond(404, ByteArray(0))
                    path.endsWith(".sha1") ->
                        exchange.respond(
                            200,
                            MessageDigest.getInstance("SHA-1")
                                .digest(content)
                                .toHexString()
                                .toByteArray(),
                        )
                    else -> exchange.respond(200, content)
                }
            }
            withLocalHttpServer(repository) { server ->
                val variant =
                    testMultiplatformResolver(
                        cachePath = createTempDirectory("resolution-cache"),
                        repositories = listOf(server.urlOf("")),
                        substitutions = emptyMap(),
                        platforms = setOf(ResolutionPlatform.JVM),
                        credentials = noCredentials,
                    ) {
                        it.resolve(listOf("org.example:lib:1")).single()
                    }
                val jar =
                    variant
                        .getArtifacts(MultiplatformLibraryArtifact.Type.Maven.ClasspathJar)
                        .single()
                assertEquals("2", jar.version)
                assertEquals(listOf(server.urlOf(binary)), jar.urls)
                assertTrue(
                    variant
                        .getArtifacts(MultiplatformLibraryArtifact.Type.Maven.SourceJar)
                        .isEmpty(),
                )
            }
        }

    @Test
    fun `only sibling publication jars change artifact version when normalizing locations`() {
        val repositories = listOf("https://first.invalid/maven", "https://second.invalid")
        fun jar(path: String) =
            UnresolvedMultiplatformLibraryArtifact(
                fileName = path.substringAfterLast('/'),
                integrity = MultiplatformLibraryArtifactIntegrity.Sha1("00".repeat(20)),
                groupId = "org.example",
                artifactId = "lib",
                version = "1-jre",
                possibleLocations = repositories.map { "$it/org/example/lib/1-jre/$path" },
                type = MultiplatformLibraryArtifact.Type.Maven.ClasspathJar,
            )

        val sibling = jar("../1-android/lib-1-android.jar")
        assertEquals(
            sibling.copy(
                version = "1-android",
                possibleLocations =
                    repositories.map { "$it/org/example/lib/1-android/lib-1-android.jar" },
            ),
            sibling.normalizeLocations(),
        )
        for (path in
            listOf(
                "./../1-android/lib-1-android.jar",
                "nested/../../1-android/./lib-1-android.jar",
            )) {
            assertEquals(sibling.normalizeLocations(), jar(path).normalizeLocations())
        }
        val ordinary = jar("lib-1-jre.jar")
        assertEquals(ordinary, ordinary.normalizeLocations())
        assertEquals(ordinary, jar("nested/../lib-1-jre.jar").normalizeLocations())
        assertEquals("1-jre", jar("../other/custom.jar").normalizeLocations().version)
        val aar = sibling.copy(type = MultiplatformLibraryArtifact.Type.Maven.Aar)
        assertEquals("1-jre", aar.normalizeLocations().version)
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
}
