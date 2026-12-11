package org.jetbrains.kmp.resolver

import com.google.devtools.build.runfiles.Runfiles
import java.io.InputStream
import java.nio.file.Files
import java.nio.file.Path
import kotlin.io.path.absolute
import kotlin.test.assertEquals
import kotlin.time.Duration.Companion.seconds
import org.jetbrains.amper.dependency.resolution.MavenRepository
import org.jetbrains.amper.dependency.resolution.ResolutionPlatform
import org.jetbrains.kmp.resolver.auth.Authentication
import org.jetbrains.kmp.resolver.auth.RequestCredentials
import org.jetbrains.kmp.resolver.http.RetryPolicy
import org.jetbrains.kmp.resolver.http.withAuthenticatingHttpClient
import org.opentest4j.AssertionFailedError
import org.opentest4j.FileInfo

object TestResourceReader {
    fun readResource(path: String): InputStream {
        return this::class.java.getResourceAsStream("/$path") ?: error("Resource not found: $path")
    }
}

/**
 * The file or directory [path] of `testResources`, resolved through the Bazel runfiles: the test
 * target has to list it in its `data`.
 */
internal fun testResourceFile(path: String): Path {
    val rlocationPath = "_main/testResources/$path"
    val resolved =
        Runfiles.preload().unmapped().rlocation(rlocationPath)
            ?: error("$rlocationPath cannot be resolved through the runfiles")
    return Path.of(resolved)
}

// TODO: would be nice to mock Maven repositories to avoid real HTTP calls
/**
 * Runs [block] with a [MultiplatformResolver] wired to the hermetic [NodeDistribution] provisioned
 * by Bazel (`//tools/node`), so the tests never depend on a node/npm installation of the host, and
 * to an authenticating HTTP client closed once [block] returns.
 */
internal suspend fun <T> testMultiplatformResolver(
    cachePath: Path,
    repositories: List<String>,
    substitutions: Substitutions,
    platforms: Set<ResolutionPlatform>,
    credentials: RequestCredentials,
    block: suspend (MultiplatformResolver) -> T,
): T =
    withAuthenticatingHttpClient(credentials = credentials, connectTimeout = 30.seconds) {
        httpClient ->
        block(
            MultiplatformResolver(
                cachePath = cachePath,
                platforms = platforms,
                repositories = repositories.map { MavenRepository(it) },
                httpClient = httpClient,
                artifactResolver =
                    ArtifactUrlResolver(
                        httpClient = httpClient,
                        allowedConcurrentConnections = 32,
                        requestTimeout = 10.seconds,
                        retryPolicy = RetryPolicy.DEFAULT,
                    ),
                substitutions = substitutions,
                npmResolver =
                    if (ResolutionPlatform.WASM_JS in platforms)
                        NpmResolver(
                            nodeExecutable = NodeDistribution.node,
                            npmCliJs = NodeDistribution.npmCliJs,
                            registryUrl = null,
                            packageVersionOverrides = emptyMap(),
                            workDir = cachePath,
                        )
                    else null,
            ),
        )
    }

/** Credentials applying to no request, for resolutions against public repositories. */
internal val noCredentials = RequestCredentials { Authentication.NotApplicable }

/**
 * Asserts using the given [manifestResourceFilepath] to improve readability of diff in tests, it's
 * easier to read a JSON diff.
 */
internal fun assertUsingManifest(
    coordinates: List<String>,
    repositories: List<String>,
    libraries: List<MultiplatformVariant>,
    manifestResourceFilepath: String,
) {
    val actual =
        BazelManifest(
            askedCoordinates = coordinates.sorted(),
            askedRepositories = repositories.sorted(),
            libraries = libraries.asLibraries(),
        )
    val actualJson = bazelManifestJson.encodeToString(BazelManifest.serializer(), actual)

    // The manifest is round-tripped to check that the platform, the only discriminator of a
    // variant,
    // discriminates it on deserialization as well.
    assertEquals(actual, bazelManifestJson.decodeFromString(BazelManifest.serializer(), actualJson))

    TestResourceReader.readResource(manifestResourceFilepath).use { expected ->
        val expectedManifest = expected.readAllBytes()
        assertEquals(expectedManifest.toString(Charsets.UTF_8), actualJson)
    }
}

/**
 * Thrown when the actual content does not match the expected content of [expectedFile].
 *
 * Both comparison values are file-backed because the test runner only emits IDE file-diff metadata
 * when both values are [FileInfo]s. The actual content is saved to a new file in the undeclared
 * test outputs directory of Bazel (`TEST_UNDECLARED_OUTPUTS_DIR`, left in
 * `bazel-testlogs/<target>/test.outputs/`), or under `build/test-diffs` when not run by Bazel; the
 * expected file is never modified.
 *
 * The message names the expected file relative to the working directory (the runfiles root under
 * Bazel, so e.g. `testResources/cliName.json`), the saved actual file and the first differing
 * lines, which is what shows up on the console.
 */
class FileComparisonFailure
private constructor(
    expectedFile: Path,
    expected: String,
    actual: String,
    actualInfo: FileInfo,
) :
    AssertionFailedError(
        message(expectedFile, expected, actual, actualInfo.path),
        PresentableFileInfo(expectedFile.absolute().toString(), expected),
        actualInfo,
    ) {
    constructor(
        expectedFile: Path,
        expected: String,
        actual: String,
    ) : this(expectedFile, expected, actual, actualFileInfo(actual))

    private companion object {
        fun message(expectedFile: Path, expected: String, actual: String, actualPath: String) =
            listOf(
                    "Actual content differs from '${expectedFile.workingDirectoryRelative()}'",
                    "Actual content saved to '$actualPath'",
                    "First differences (- expected, + actual):",
                    firstDifferences(expected, actual),
                )
                .joinToString("\n")

        fun Path.workingDirectoryRelative(): Path {
            val workingDirectory = Path.of("").absolute()
            return when {
                absolute().startsWith(workingDirectory) -> workingDirectory.relativize(absolute())
                else -> this
            }
        }

        fun firstDifferences(expected: String, actual: String, limit: Int = 5): String {
            val expectedLines = expected.lines()
            val actualLines = actual.lines()
            return (0 until maxOf(expectedLines.size, actualLines.size))
                .filter { expectedLines.getOrNull(it) != actualLines.getOrNull(it) }
                .take(limit)
                .joinToString("\n") { index ->
                    val line = index + 1
                    listOfNotNull(
                            expectedLines.getOrNull(index)?.let { "$line: - $it" },
                            actualLines.getOrNull(index)?.let { "$line: + $it" },
                        )
                        .joinToString("\n")
                }
        }
    }
}

private fun actualFileInfo(text: String): FileInfo {
    val directory =
        Path.of(System.getenv("TEST_UNDECLARED_OUTPUTS_DIR") ?: "build/test-diffs").absolute()
    Files.createDirectories(directory)
    val path = Files.createTempFile(directory, "actual-", ".txt")
    Files.writeString(path, text, Charsets.UTF_8)
    return PresentableFileInfo(path.toString(), text)
}

private class PresentableFileInfo(
    path: String,
    private val text: String,
) : FileInfo(path, text.toByteArray(Charsets.UTF_8)) {
    override fun toString(): String = text
}

fun String.sanitizedLineEndings(): String {
    return replace(Regex("\\v"), System.lineSeparator())
        .removePrefix(System.lineSeparator())
        .removeSuffix(System.lineSeparator())
}
