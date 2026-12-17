package org.jetbrains.kmp.resolver.e2e

import kotlin.test.Test
import kotlin.test.assertTrue

/**
 * Verifies that non-Android consumers of `rules_kotlin_dependencies` do not load `rules_android`.
 *
 * `rules_kotlin_dependencies` declares a non-dev `bazel_dep` on `rules_android` so
 * `@<hub>//android` can wrap AARs, so `rules_android` is always in the Bzlmod dependency graph.
 * Keeping it out of the load graph ensures JVM and Kotlin/Native consumers do not fetch or evaluate
 * `rules_android`.
 */
class RulesAndroidNotLoadedTest {
    @Test
    fun doesNotLoadRulesAndroid() {
        withStagedE2eWorkspace { workspace ->
            val buildfiles = workspace.query("buildfiles(deps(//...))").lines()
            assertTrue(
                buildfiles.any { line -> line.contains("kotlin_deps") },
                "Expected query output to include generated hub buildfiles:\n${buildfiles.joinToString("\n")}",
            )
            val rulesAndroidBuildfiles = buildfiles.filter { line ->
                line.contains("rules_android")
            }
            assertTrue(
                rulesAndroidBuildfiles.isEmpty(),
                "Load graph contains 'rules_android' buildfiles:\n${rulesAndroidBuildfiles.joinToString("\n")}",
            )
        }
    }
}
