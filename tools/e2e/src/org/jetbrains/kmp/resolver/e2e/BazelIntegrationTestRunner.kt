package org.jetbrains.kmp.resolver.e2e

import kotlin.test.Test

/**
 * Runs `bazel test //...` in a consumer workspace under `e2e/` using the Bazel binary provided by
 * `rules_bazel_integration_test`.
 */
class BazelIntegrationTestRunner {
    @Test
    fun runsConsumerWorkspace() {
        withStagedE2eWorkspace { workspace -> workspace.testAll() }
    }
}
