package org.jetbrains.kmp.resolver

import kotlin.io.path.ExperimentalPathApi
import kotlin.io.path.createTempDirectory
import kotlin.io.path.deleteRecursively
import kotlin.io.path.extension
import kotlin.io.path.walk
import kotlin.io.path.writeText
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertTrue
import kotlinx.coroutines.runBlocking
import org.jetbrains.amper.dependency.resolution.ResolutionPlatform
import org.junit.jupiter.api.assertDoesNotThrow

/**
 * How the resolution cache behaves across runs (missing, cold, warm or corrupted), regardless of
 * the libraries resolved. These tests compare results with each other instead of using manifests.
 */
class MultiplatformResolverCacheTest {
    @OptIn(ExperimentalPathApi::class)
    @Test
    fun `resolves artifact hashes on wasm js from a cold cache`(): Unit = runBlocking {
        val repositories =
            listOf(
                "https://repo1.maven.org/maven2",
            )
        val coordinates =
            listOf(
                // the previous implementation was unable to resolve the hash of
                // `com/github/ajalt/clikt/clikt-core-wasm-js/5.0.3/clikt-core-wasm-js-5.0.3-sources.jar`
                "com.github.ajalt.clikt:clikt-core:5.0.3",
            )
        val cache = createTempDirectory("resolution-cache")
        cache.deleteRecursively()
        testMultiplatformResolver(
            cachePath = cache,
            repositories = repositories,
            substitutions = emptyMap(),
            platforms = setOf(ResolutionPlatform.WASM_JS),
            credentials = noCredentials,
        ) { resolver ->
            assertDoesNotThrow {
                resolver.resolve(coordinates)
            }
        }
    }

    @Test
    fun `resolves identically from cold warm and corrupted caches`() = runBlocking {
        val repositories =
            listOf(
                "https://repo1.maven.org/maven2",
            )
        val coordinates =
            listOf(
                "org.jetbrains.kotlinx:kotlinx-datetime:0.7.1",
            )
        val cache = createTempDirectory("resolution-cache")
        val resolve: suspend () -> List<MultiplatformVariant> = {
            testMultiplatformResolver(
                cachePath = cache,
                repositories = repositories,
                substitutions = emptyMap(),
                platforms = setOf(ResolutionPlatform.WASM_JS, ResolutionPlatform.JVM),
                credentials = noCredentials,
            ) { resolver ->
                resolver.resolve(coordinates)
            }
        }

        val cold = resolve()
        val warm = resolve()
        val cachedArtifacts =
            cache.walk().filter { it.extension == "klib" || it.extension == "jar" }.toList()
        assertTrue(cachedArtifacts.isNotEmpty(), "no artifact was cached in $cache")
        cachedArtifacts.forEach { it.writeText("") }
        val corrupted = resolve()

        assertEquals(cold, warm)
        assertEquals(cold, corrupted)
    }
}
