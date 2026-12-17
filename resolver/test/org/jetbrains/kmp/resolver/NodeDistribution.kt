package org.jetbrains.kmp.resolver

import com.google.devtools.build.runfiles.Runfiles
import java.nio.file.Path
import kotlin.io.path.exists

/**
 * Hermetic Node.js distribution used by the tests instead of resolving node/npm from the host. It
 * is the Node.js archive Bazel downloads for the host (`//tools/node`). The test target puts the
 * distribution into its runfiles and passes the runfiles paths of node and npm-cli.js in
 * environment variables, which are resolved here with the Bazel runfiles library.
 */
internal object NodeDistribution {
    private const val NODE_ENV = "KMP_RESOLVER_NODE"
    private const val NPM_CLI_JS_ENV = "KMP_RESOLVER_NPM_CLI_JS"

    val node: Path by lazy { path(NODE_ENV, "node") }
    val npmCliJs: Path by lazy { path(NPM_CLI_JS_ENV, "npm_cli_js") }

    private val runfiles: Runfiles.Preloaded by lazy { Runfiles.preload() }

    /**
     * Resolves the runfiles path in the environment variable [envName]. [target] is the
     * `//tools/node` target the variable is set from.
     */
    private fun path(envName: String, target: String): Path {
        val rlocationPath =
            System.getenv(envName)
                ?: error(
                    """
                    $envName is not set, run the test through Bazel (`bazel test //...`) from a test target with
                    `env = {"$envName": "${'$'}(rlocationpath //tools/node:$target)"}` and `data = ["//tools/node:$target"]`
                    """
                        .trimIndent(),
                )
        val resolved =
            runfiles.unmapped().rlocation(rlocationPath)
                ?: error("$envName=$rlocationPath cannot be resolved through the runfiles")
        return Path.of(resolved).also {
            check(it.exists()) {
                "$envName=$rlocationPath resolves to $it which does not exist, check that the test target has //tools/node:$target in its `data`"
            }
        }
    }
}
