package org.jetbrains.kmp.resolver.nativeimagetest

import com.google.devtools.build.runfiles.Runfiles
import java.io.Console
import java.nio.file.Files
import java.nio.file.Path
import java.util.concurrent.TimeUnit
import kotlin.io.path.absolutePathString
import kotlin.io.path.createDirectories
import kotlin.io.path.readText
import kotlin.io.path.writeText
import kotlin.system.exitProcess

/**
 * Runs the native image (the binary Bazel is going to run) against Maven Central through the
 * JetBrains cache redirector: the CLI parsing, the Amper resolution, the artifact probing and the
 * manifest serialization of the shipped binary are all exercised, and the manifest it writes is
 * compared to a golden file.
 *
 * Arguments (runfiles paths, see `//resolver:native_image_test`): `--binary=`, `--node=`,
 * `--npm-cli-js=`, `--golden=`.
 *
 * Under `bazel run` with a console and `BUILD_WORKSPACE_DIRECTORY` the golden file in the source
 * tree can be updated interactively.
 */
fun main(args: Array<String>) {
    val options = args.associate {
        it.removePrefix("--").substringBefore('=') to it.substringAfter('=')
    }
    val runfiles = Runfiles.preload().unmapped()

    fun runfile(option: String): Path {
        val rlocation = checkNotNull(options[option]) { "Missing --$option" }
        val path = runfiles.rlocation(rlocation)
        check(path != null && Files.exists(Path.of(path))) {
            "--$option: '$rlocation' is not in the runfiles"
        }
        return Path.of(path)
    }

    val binary = runfile("binary")
    val node = runfile("node")
    val npmCliJs = runfile("npm-cli-js")
    val goldenManifestFile = runfile("golden")

    // `bazel run` sets BUILD_WORKSPACE_DIRECTORY: the cache is kept in the temp directory between
    // runs. Under `bazel test` TEST_TMPDIR is a fresh directory that is removed with the test.
    val workspaceDirectory = System.getenv("BUILD_WORKSPACE_DIRECTORY")
    val workingDir =
        when {
            workspaceDirectory != null ->
                Path.of(
                    System.getProperty("java.io.tmpdir"),
                    "bazel-kmp-resolver-native-image-test",
                )
            else -> Path.of(checkNotNull(System.getenv("TEST_TMPDIR")) { "TEST_TMPDIR is not set" })
        }.createDirectories()
    val cacheDir = workingDir.resolve("cache")
    val manifestFile = workingDir.resolve("manifest.json")

    val process =
        ProcessBuilder(
                binary.absolutePathString(),
                "--coordinate",
                COROUTINES,
                "--platform",
                "ios_arm64",
                "--platform",
                "ios_simulator_arm64",
                "--platform",
                "wasmjs",
                "--platform",
                "jvm",
                "--repository",
                MAVEN_CENTRAL,
                "--cache-dir",
                cacheDir.absolutePathString(),
                "--output-manifest-file",
                manifestFile.absolutePathString(),
                // resolving the `wasmjs` platform needs a Node.js installation
                "--node-executable",
                node.absolutePathString(),
                "--npm-cli-js",
                npmCliJs.absolutePathString(),
            )
            .inheritIO()
            .start()

    when {
        !process.waitFor(5, TimeUnit.MINUTES) -> {
            process.destroyForcibly()
            fail("the native image did not finish within 5 minutes")
        }
        process.exitValue() != 0 ->
            fail(
                "the native image failed with exit code ${process.exitValue()}, see the output above",
            )
    }

    val actualJson = manifestFile.readText().sanitizedLineEndings()
    val expectContent = goldenManifestFile.readText().sanitizedLineEndings()

    when {
        expectContent == actualJson -> println("The manifest matches the golden manifest.")
        else -> {
            /*
            Support a local development flow:
            This is not a typical @Test case, and some IDE goodies are not present.
            Therefore, we allow the user to update the golden manifest file interactively (`bazel run`).
             */
            val workspaceGolden = workspaceDirectory?.let { Path.of(it, GOLDEN_WORKSPACE_PATH) }
            val console = System.console()?.takeIf { it.isTerminal() }
            val update =
                when {
                    console != null && workspaceGolden != null -> {
                        println(
                            "The resolved manifest differs from the golden manifest. Do you want to update the manifest? (y/n)",
                        )
                        console.reader().read().toChar() == 'y'
                    }
                    else -> false
                }
            when {
                update && workspaceGolden != null -> {
                    workspaceGolden.writeText(actualJson)
                    println("Updated '${workspaceGolden.toUri()}'")
                }
                else ->
                    fail(
                        "The manifest the native image wrote ($manifestFile) differs from the golden manifest ($goldenManifestFile), diff the two files to see what changed\n\n$actualJson",
                    )
            }
        }
    }
}

private fun fail(message: String): Nothing {
    System.err.println(message)
    exitProcess(1)
}

/** Normalizes line endings to LF and removes optional boundary newlines. */
private fun String.sanitizedLineEndings(): String =
    replace("\r\n", "\n").replace('\r', '\n').removePrefix("\n").removeSuffix("\n")

private const val MAVEN_CENTRAL = "https://cache-redirector.jetbrains.com/repo1.maven.org/maven2"

private const val COROUTINES = "org.jetbrains.kotlinx:kotlinx-coroutines-core:1.10.2"

private const val GOLDEN_WORKSPACE_PATH =
    "resolver/testResources/manifest-coroutines_ios_wasmjs_jvm.json"

/**
 * Since JDK 22 `System.console()` is also non-null without a terminal, and `Console.isTerminal()`
 * tells the two apart. The sources are compiled against the API of JDK 21, so it is called
 * reflectively; the runtime is JDK 25.
 */
private fun Console.isTerminal(): Boolean = runCatching {
    Console::class.java.getMethod("isTerminal").invoke(this) as Boolean
}
    .getOrDefault(false)
