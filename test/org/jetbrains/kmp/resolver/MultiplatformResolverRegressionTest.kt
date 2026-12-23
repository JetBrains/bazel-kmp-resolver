package org.jetbrains.kmp.resolver

import com.sun.net.httpserver.HttpHandler
import java.io.ByteArrayOutputStream
import java.security.MessageDigest
import java.util.jar.JarOutputStream
import java.util.jar.Manifest
import kotlin.io.path.createTempDirectory
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFailsWith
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
    fun `reports group relocation instead of missing jar`() = runBlocking {
        withRelocationRepository { resolver ->
            resolver.assertRelocation("ant:ant:1.7.0", "org.apache.ant:ant:1.7.0")
        }
    }

    @Test
    fun `reports artifact relocation instead of returning an empty pom variant`() = runBlocking {
        withRelocationRepository { resolver ->
            resolver.assertRelocation("junit:junit-dep:4.11", "junit:junit:4.11")
        }
    }

    @Test
    fun `explicit substitution bypasses relocation of the original pom`() = runBlocking {
        val replacement = MultiplatformLibraryId("junit", "junit", "4.11")
        withRelocationRepository(mapOf("junit:junit-dep" to replacement)) { resolver ->
            assertEquals(replacement, resolver.resolve(listOf("junit:junit-dep:4.11")).single().id)
        }
    }

    @Test
    fun `explicit substitution bypasses a missing relocated jar`() = runBlocking {
        val replacement = MultiplatformLibraryId("org.apache.ant", "ant", "1.7.0")
        withRelocationRepository(mapOf("ant:ant" to replacement)) { resolver ->
            assertEquals(replacement, resolver.resolve(listOf("ant:ant:1.7.0")).single().id)
        }
    }

    @Test
    fun `relocation resolves project version`() = runBlocking {
        withRelocationRepository { resolver ->
            resolver.assertRelocation("example:old:1", "example:new:1")
        }
    }

    @Test
    fun `unknown relocation property gives no replacement advice`() = runBlocking {
        withRelocationRepository { resolver ->
            val failure =
                assertFailsWith<IllegalArgumentException> {
                    resolver.resolve(listOf("example:unknown:1"))
                }
            assertEquals(
                "Unsupported Maven POM relocation: example:unknown:1 has an unresolved property in its relocation target.",
                failure.message,
            )
        }
    }

    @Test
    fun `reports relocation even when the original jar exists`() = runBlocking {
        withRelocationRepository { resolver ->
            resolver.assertRelocation("org.example:lib:1", "org.example:lib:2")
        }
    }

    @Test
    fun `ordinary pom ignores cached relocation in a longer group`() = runBlocking {
        withRelocationRepository { resolver ->
            resolver.assertRelocation("org.example:lib:1", "org.example:lib:2")
            val variant = resolver.resolve(listOf("example:lib:1")).single()
            assertEquals(MultiplatformLibraryId("example", "lib", "1"), variant.id)
            assertTrue(variant.artifacts.isEmpty())
        }
    }

    private suspend fun MultiplatformResolver.assertRelocation(original: String, target: String) {
        val failure = assertFailsWith<IllegalArgumentException> { resolve(listOf(original)) }
        assertTrue("$original relocates to $target" in failure.message.orEmpty(), failure.message)
    }

    private suspend fun withRelocationRepository(
        substitutions: Substitutions = emptyMap(),
        block: suspend (MultiplatformResolver) -> Unit,
    ) {
        val files = mutableMapOf<String, ByteArray>()
        fun publish(path: String, bytes: ByteArray) {
            files[path] = bytes
            files["$path.sha256"] =
                MessageDigest.getInstance("SHA-256").digest(bytes).toHexString().toByteArray()
            files["$path.sha1"] =
                MessageDigest.getInstance("SHA-1").digest(bytes).toHexString().toByteArray()
        }

        fun pom(
            group: String,
            artifact: String,
            version: String,
            packaging: String,
            target: String,
        ) {
            val distribution =
                when {
                    target.isEmpty() -> ""
                    else ->
                        "<distributionManagement><relocation>$target</relocation></distributionManagement>"
                }
            publish(
                "/${group.replace('.', '/')}/$artifact/$version/$artifact-$version.pom",
                """
                <project xmlns="http://maven.apache.org/POM/4.0.0">
                  <modelVersion>4.0.0</modelVersion>
                  <groupId>$group</groupId>
                  <artifactId>$artifact</artifactId>
                  <version>$version</version>
                  <packaging>$packaging</packaging>
                  $distribution
                </project>
                """
                    .trimIndent()
                    .toByteArray(),
            )
        }

        pom("ant", "ant", "1.7.0", "jar", "<groupId>org.apache.ant</groupId>")
        pom("org.apache.ant", "ant", "1.7.0", "jar", "")
        pom("junit", "junit-dep", "4.11", "pom", "<artifactId>junit</artifactId>")
        pom("junit", "junit", "4.11", "jar", "")
        pom(
            "example",
            "old",
            "1",
            "pom",
            "<artifactId>new</artifactId><version>\${project.version}</version>",
        )
        pom("example", "unknown", "1", "pom", "<version>\${unknown}</version>")
        pom("org.example", "lib", "1", "jar", "<version>2</version>")
        pom("example", "lib", "1", "pom", "")
        val jar = ByteArrayOutputStream()
        JarOutputStream(jar, Manifest()).use {}
        publish("/org/apache/ant/ant/1.7.0/ant-1.7.0.jar", jar.toByteArray())
        publish("/junit/junit/4.11/junit-4.11.jar", jar.toByteArray())
        publish("/org/example/lib/1/lib-1.jar", jar.toByteArray())

        val repository = HttpHandler { exchange ->
            when (val bytes = files[exchange.requestURI.path]) {
                null -> exchange.respond(404, ByteArray(0))
                else -> exchange.respond(200, bytes)
            }
        }
        withLocalHttpServer(repository) { server ->
            testMultiplatformResolver(
                cachePath = createTempDirectory("resolution-cache"),
                repositories = listOf(server.urlOf("/")),
                substitutions = substitutions,
                platforms = setOf(ResolutionPlatform.JVM),
                credentials = noCredentials,
            ) { resolver ->
                block(resolver)
            }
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
