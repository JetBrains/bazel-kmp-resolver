package org.jetbrains.kmp.resolver

import kotlin.io.path.createTempDirectory
import kotlin.test.Test
import kotlinx.coroutines.runBlocking
import org.jetbrains.amper.dependency.resolution.ResolutionPlatform

/**
 * Baselines that resolve libraries for one platform at a time and check the expected artifacts,
 * e.g. `resolves coroutines core on <platform>`. Put new per-platform resolution tests here, with
 * their manifests in `resolver-manifests/platform/`.
 */
class MultiplatformResolverPlatformTest {
    @Test
    fun `resolves coroutines core on jvm`() = runBlocking {
        assertCoroutinesCorePlatform(
            platform = ResolutionPlatform.JVM,
            manifestResourceFilepath =
                "resolver-manifests/platform/resolves-coroutines-core-on-jvm.json",
        )
    }

    @Test
    fun `resolves coroutines core on android`() = runBlocking {
        assertCoroutinesCorePlatform(
            platform = ResolutionPlatform.ANDROID,
            manifestResourceFilepath =
                "resolver-manifests/platform/resolves-coroutines-core-on-android.json",
        )
    }

    @Test
    fun `resolves coroutines core on wasm js`() = runBlocking {
        assertCoroutinesCorePlatform(
            platform = ResolutionPlatform.WASM_JS,
            manifestResourceFilepath =
                "resolver-manifests/platform/resolves-coroutines-core-on-wasm-js.json",
        )
    }

    @Test
    fun `resolves coroutines core on ios arm64`() = runBlocking {
        assertCoroutinesCorePlatform(
            platform = ResolutionPlatform.IOS_ARM64,
            manifestResourceFilepath =
                "resolver-manifests/platform/resolves-coroutines-core-on-ios-arm64.json",
        )
    }

    @Test
    fun `resolves ktor dependencies on jvm`() = runBlocking {
        val repositories =
            listOf(
                "https://repo1.maven.org/maven2",
            )
        val coordinates =
            listOf(
                "io.ktor:ktor-client-cio:3.5.0",
                // a JVM-only library, its id is its variantId
                "org.jetbrains.kotlin:kotlin-reflect:2.4.0",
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
                "resolver-manifests/platform/resolves-ktor-dependencies-on-jvm.json",
        )
    }

    @Test
    fun `resolves ktor dependencies on wasm js with multiple repositories configured`() =
        runBlocking {
            val repositories =
                listOf(
                    "https://repo1.maven.org/maven2",
                    "https://dl.google.com/dl/android/maven2",
                )
            val coordinates =
                listOf(
                    "io.ktor:ktor-client-cio:3.5.0",
                    "io.ktor:ktor-client-core:3.4.3",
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
                    "resolver-manifests/platform/resolves-ktor-dependencies-on-wasm-js-with-multiple-repositories-configured.json",
            )
        }

    @Test
    fun `resolves jar aar and jvm fallback libraries on android`() = runBlocking {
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
                // an aar
                "androidx.annotation:annotation-experimental:1.4.1",
            )
        val actual =
            testMultiplatformResolver(
                cachePath = createTempDirectory("resolution-cache"),
                repositories = repositories,
                substitutions = emptyMap(),
                platforms = setOf(ResolutionPlatform.ANDROID),
                credentials = noCredentials,
            ) { resolver ->
                resolver.resolve(coordinates)
            }

        assertUsingManifest(
            coordinates = coordinates,
            repositories = repositories,
            libraries = actual,
            manifestResourceFilepath =
                "resolver-manifests/platform/resolves-jar-aar-and-jvm-fallback-libraries-on-android.json",
        )
    }

    @Test
    fun `resolves npm dependency from klib metadata on wasm js`() = runBlocking {
        val repositories =
            listOf(
                "https://repo1.maven.org/maven2",
            )
        val coordinates =
            listOf(
                // its klib embeds a package.json requiring `@js-joda/core`
                "org.jetbrains.kotlinx:kotlinx-datetime:0.7.1",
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
                "resolver-manifests/platform/resolves-npm-dependency-from-klib-metadata-on-wasm-js.json",
        )
    }

    private suspend fun assertCoroutinesCorePlatform(
        platform: ResolutionPlatform,
        manifestResourceFilepath: String,
    ) {
        val repositories = listOf("https://repo1.maven.org/maven2")
        val coordinates = listOf("org.jetbrains.kotlinx:kotlinx-coroutines-core:1.10.2")
        val actual =
            testMultiplatformResolver(
                cachePath = createTempDirectory("resolution-cache"),
                repositories = repositories,
                substitutions = emptyMap(),
                platforms = setOf(platform),
                credentials = noCredentials,
            ) { resolver ->
                resolver.resolve(coordinates)
            }

        assertUsingManifest(
            coordinates = coordinates,
            repositories = repositories,
            libraries = actual,
            manifestResourceFilepath = manifestResourceFilepath,
        )
    }
}
