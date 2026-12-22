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
    fun `keeps distinct transitive classifiers once each in one JVM variant`() = runBlocking {
        val files = mutableMapOf<String, ByteArray>()
        fun publish(name: String, classifiers: List<String>, vararg jars: String) {
            val dependencies =
                classifiers.joinToString("") { classifier ->
                    """
                <dependency>
                  <groupId>example</groupId><artifactId>native</artifactId><version>1</version>
                  <classifier>$classifier</classifier><scope>runtime</scope>
                </dependency>
                """
                }
            val path = "/example/$name/1/$name-1"
            files["$path.pom"] =
                """
                <project xmlns="http://maven.apache.org/POM/4.0.0">
                  <modelVersion>4.0.0</modelVersion>
                  <groupId>example</groupId><artifactId>$name</artifactId><version>1</version>
                  <dependencies>$dependencies</dependencies>
                </project>
                """
                    .trimIndent()
                    .toByteArray()
            for (suffix in jars) {
                files["$path$suffix.jar"] = "$name$suffix".toByteArray()
            }
        }

        publish("first", listOf("linux", "macos"), "")
        publish("second", listOf("linux"), "")
        publish("native", emptyList(), "-linux", "-macos")
        for ((path, bytes) in files.toMap()) {
            files["$path.sha1"] =
                MessageDigest.getInstance("SHA-1").digest(bytes).toHexString().toByteArray()
        }
        val repository = HttpHandler { exchange ->
            when (val bytes = files[exchange.requestURI.path]) {
                null -> exchange.respond(404, ByteArray(0))
                else -> exchange.respond(200, bytes)
            }
        }
        withLocalHttpServer(repository) { server ->
            val variants =
                testMultiplatformResolver(
                    cachePath = createTempDirectory("resolution-cache"),
                    repositories = listOf(server.urlOf("/")),
                    substitutions = emptyMap(),
                    platforms = setOf(ResolutionPlatform.JVM),
                    credentials = noCredentials,
                ) { resolver ->
                    resolver.resolve(listOf("example:first:1", "example:second:1"))
                }
            val native = variants.single { it.id.gav == "example:native:1" }
            val jars = native.getArtifacts(MultiplatformLibraryArtifact.Type.Maven.ClasspathJar)
            assertEquals(
                listOf("native-1-linux.jar", "native-1-macos.jar"),
                jars.map { it.urls.single().substringAfterLast('/') }.sorted(),
            )
        }
    }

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
}
