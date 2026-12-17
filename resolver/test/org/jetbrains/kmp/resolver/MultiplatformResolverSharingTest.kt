package org.jetbrains.kmp.resolver

import kotlin.io.path.createTempDirectory
import kotlin.test.Test
import kotlinx.coroutines.runBlocking
import org.jetbrains.amper.dependency.resolution.ResolutionPlatform

/**
 * How one library is shared across several requested platforms: one library identity with a variant
 * per platform. Manifests go in `resolver-manifests/sharing/`.
 */
class MultiplatformResolverSharingTest {
    @Test
    fun `shares ktor library identity across jvm and ios arm64`() = runBlocking {
        assertKtorClientCoreSharing(
            platforms = setOf(ResolutionPlatform.JVM, ResolutionPlatform.IOS_ARM64),
            manifestResourceFilepath =
                "resolver-manifests/sharing/shares-ktor-library-identity-across-jvm-and-ios-arm64.json",
        )
    }

    @Test
    fun `shares ktor library identity across ios arm64 and ios simulator arm64`() = runBlocking {
        assertKtorClientCoreSharing(
            platforms = setOf(ResolutionPlatform.IOS_SIMULATOR_ARM64, ResolutionPlatform.IOS_ARM64),
            manifestResourceFilepath =
                "resolver-manifests/sharing/shares-ktor-library-identity-across-ios-arm64-and-ios-simulator-arm64.json",
        )
    }

    private suspend fun assertKtorClientCoreSharing(
        platforms: Set<ResolutionPlatform>,
        manifestResourceFilepath: String,
    ) {
        val repositories = listOf("https://repo1.maven.org/maven2")
        val coordinates = listOf("io.ktor:ktor-client-core:3.4.3")
        val actual =
            testMultiplatformResolver(
                cachePath = createTempDirectory("resolution-cache"),
                repositories = repositories,
                substitutions = emptyMap(),
                platforms = platforms,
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
