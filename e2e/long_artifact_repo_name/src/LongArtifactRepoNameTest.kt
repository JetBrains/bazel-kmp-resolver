package e2e

import io.opentelemetry.instrumentation.api.annotation.support.async.AsyncOperationEndStrategies
import java.nio.file.Files
import java.nio.file.Path
import java.util.concurrent.CompletableFuture
import java.util.zip.ZipFile

private const val EXPECTED_SOURCE_ENTRY =
    "io/opentelemetry/instrumentation/api/annotation/support/async/AsyncOperationEndStrategies.java"

/**
 * Verifies both the compiled JAR and the fetched sources JAR from truncated `http_file` artifact
 * repositories.
 */
fun main(args: Array<String>) {
    checkNotNull(
        AsyncOperationEndStrategies.instance().resolveStrategy(CompletableFuture::class.java),
    ) {
        "Expected CompletableFuture strategy from annotations-support JAR"
    }

    check(args.size == 1) { "Expected path to sources JAR argument" }
    val sourceJar = Path.of(args[0])
    check(Files.isRegularFile(sourceJar)) {
        "Sources JAR not found at ${sourceJar.toAbsolutePath()}"
    }
    ZipFile(sourceJar.toFile()).use { zip ->
        checkNotNull(zip.getEntry(EXPECTED_SOURCE_ENTRY)) {
            "Missing $EXPECTED_SOURCE_ENTRY in sources JAR $sourceJar"
        }
    }
}
