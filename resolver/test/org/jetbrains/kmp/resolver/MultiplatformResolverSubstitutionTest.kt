package org.jetbrains.kmp.resolver

import kotlin.io.path.createTempDirectory
import kotlin.test.Test
import kotlinx.coroutines.runBlocking
import org.jetbrains.amper.dependency.resolution.ResolutionPlatform

/**
 * Resolution with `substitutions`: libraries replaced by their substitutes, including KMP keys,
 * platform variant keys and substitutes that are also requested directly. Manifests go in
 * `resolver-manifests/substitution/`.
 */
class MultiplatformResolverSubstitutionTest {
    @Test
    fun `substitutes coroutines core via kmp library and wasm js variant keys on wasm js`() =
        runBlocking {
            val repositories =
                listOf(
                    "https://repo1.maven.org/maven2",
                )
            val coordinates =
                listOf(
                    "io.ktor:ktor-client-core:3.4.3",
                )
            val actual =
                testMultiplatformResolver(
                    cachePath = createTempDirectory("resolution-cache"),
                    repositories = repositories,
                    substitutions =
                        mapOf(
                            "org.jetbrains.kotlinx:kotlinx-coroutines-core" to
                                MultiplatformLibraryId.fromString(
                                    "org.jetbrains.intellij.deps.kotlinx:kotlinx-coroutines-core:1.10.2-intellij-1",
                                ),
                            "org.jetbrains.kotlinx:kotlinx-coroutines-core-wasm-js" to
                                MultiplatformLibraryId.fromString(
                                    "org.jetbrains.intellij.deps.kotlinx:kotlinx-coroutines-core-wasm-js:1.10.2-intellij-1",
                                ),
                        ),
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
                    "resolver-manifests/substitution/substitutes-coroutines-core-via-kmp-library-and-wasm-js-variant-keys-on-wasm-js.json",
            )
        }

    @Test
    fun `substitutes coroutines core variants via kmp library key on wasm js and jvm`() =
        runBlocking {
            val repositories =
                listOf(
                    "https://repo1.maven.org/maven2",
                )
            val coordinates =
                listOf(
                    "io.ktor:ktor-client-core:3.4.3",
                )
            val actual =
                testMultiplatformResolver(
                    cachePath = createTempDirectory("resolution-cache"),
                    repositories = repositories,
                    substitutions =
                        mapOf(
                            // substituting the KMP library covers its platform-specific variants
                            "org.jetbrains.kotlinx:kotlinx-coroutines-core" to
                                MultiplatformLibraryId.fromString(
                                    "org.jetbrains.intellij.deps.kotlinx:kotlinx-coroutines-core:1.10.2-intellij-1",
                                ),
                        ),
                    platforms = setOf(ResolutionPlatform.WASM_JS, ResolutionPlatform.JVM),
                    credentials = noCredentials,
                ) { resolver ->
                    resolver.resolve(coordinates)
                }

            assertUsingManifest(
                coordinates = coordinates,
                repositories = repositories,
                libraries = actual,
                manifestResourceFilepath =
                    "resolver-manifests/substitution/substitutes-coroutines-core-variants-via-kmp-library-key-on-wasm-js-and-jvm.json",
            )
        }

    @Test
    fun `substitutes jvm only coroutines slf4j dependency without kmp parent`() = runBlocking {
        val repositories =
            listOf(
                "https://repo1.maven.org/maven2",
            )
        val coordinates =
            listOf(
                // depends on `kotlinx-coroutines-slf4j` on JVM, a JVM-only library without KMP
                // parent
                "io.ktor:ktor-client-core:3.4.3",
            )
        val actual =
            testMultiplatformResolver(
                cachePath = createTempDirectory("resolution-cache"),
                repositories = repositories,
                substitutions =
                    mapOf(
                        "org.jetbrains.kotlinx:kotlinx-coroutines-core" to
                            MultiplatformLibraryId.fromString(
                                "org.jetbrains.intellij.deps.kotlinx:kotlinx-coroutines-core:1.10.2-intellij-1",
                            ),
                        "org.jetbrains.kotlinx:kotlinx-coroutines-slf4j" to
                            MultiplatformLibraryId.fromString(
                                "org.jetbrains.intellij.deps.kotlinx:kotlinx-coroutines-slf4j:1.10.2-intellij-1",
                            ),
                    ),
                platforms = setOf(ResolutionPlatform.WASM_JS, ResolutionPlatform.JVM),
                credentials = noCredentials,
            ) { resolver ->
                resolver.resolve(coordinates)
            }

        assertUsingManifest(
            coordinates = coordinates,
            repositories = repositories,
            libraries = actual,
            manifestResourceFilepath =
                "resolver-manifests/substitution/substitutes-jvm-only-coroutines-slf4j-dependency-without-kmp-parent.json",
        )
    }

    @Test
    fun `deduplicates direct substitute and substituted dependency`() = runBlocking {
        val repositories =
            listOf(
                "https://repo1.maven.org/maven2",
            )
        val coordinates =
            listOf(
                // depends on `kotlinx-coroutines-core`, substituted below
                "io.ktor:ktor-client-core:3.4.3",
                // the substitute itself
                "org.jetbrains.intellij.deps.kotlinx:kotlinx-coroutines-core:1.10.2-intellij-1",
            )
        val actual =
            testMultiplatformResolver(
                cachePath = createTempDirectory("resolution-cache"),
                repositories = repositories,
                substitutions =
                    mapOf(
                        "org.jetbrains.kotlinx:kotlinx-coroutines-core" to
                            MultiplatformLibraryId.fromString(
                                "org.jetbrains.intellij.deps.kotlinx:kotlinx-coroutines-core:1.10.2-intellij-1",
                            ),
                        // a redundant variant key, as some generators emit: harmless
                        "org.jetbrains.kotlinx:kotlinx-coroutines-core-wasm-js" to
                            MultiplatformLibraryId.fromString(
                                "org.jetbrains.intellij.deps.kotlinx:kotlinx-coroutines-core-wasm-js:1.10.2-intellij-1",
                            ),
                    ),
                platforms = setOf(ResolutionPlatform.WASM_JS, ResolutionPlatform.JVM),
                credentials = noCredentials,
            ) { resolver ->
                resolver.resolve(coordinates)
            }

        assertUsingManifest(
            coordinates = coordinates,
            repositories = repositories,
            libraries = actual,
            manifestResourceFilepath =
                "resolver-manifests/substitution/deduplicates-direct-substitute-and-substituted-dependency.json",
        )
    }
}
