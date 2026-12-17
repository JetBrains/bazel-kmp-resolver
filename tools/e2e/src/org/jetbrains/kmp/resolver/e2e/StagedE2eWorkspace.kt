package org.jetbrains.kmp.resolver.e2e

import com.google.devtools.build.runfiles.Runfiles
import java.io.BufferedInputStream
import java.io.ByteArrayOutputStream
import java.io.InputStream
import java.io.OutputStream
import java.nio.charset.StandardCharsets.UTF_8
import java.nio.file.Files
import java.nio.file.Path
import java.nio.file.StandardCopyOption
import java.util.concurrent.Callable
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit
import kotlin.io.path.Path
import kotlin.io.path.createDirectories
import kotlin.io.path.isDirectory
import kotlin.io.path.isRegularFile
import kotlin.io.path.name
import kotlin.io.path.relativeTo
import kotlin.test.assertTrue

private val OUTER_TEST_ENV_VARS =
    listOf(
        "TEST_SRCDIR",
        "TEST_TARGET",
        "TEST_TMPDIR",
        "TEST_UNDECLARED_OUTPUTS_DIR",
        "TEST_WORKSPACE",
        "XML_OUTPUT_FILE",
    )

/**
 * Stages a self-contained copy of the `rules_kotlin_dependencies` module files,
 * `tools/downloader.cfg`, and the consumer workspace under `TEST_TMPDIR` so `local_path_override`
 * and `.bazelrc` paths resolve without modifying the real checkout, then invokes [block] against a
 * fresh `--output_base` and shuts down the child Bazel server afterwards.
 */
internal fun <T> withStagedE2eWorkspace(block: (StagedE2eWorkspace) -> T): T {
    val runfiles = preloadRunfiles()
    val bazel = Path(requireEnv("BIT_BAZEL_BINARY"))
    val sourceWorkspace = Path(requireEnv("BIT_WORKSPACE_DIR"))
    val tmpDir = Path(requireEnv("TEST_TMPDIR"))
    val workspaceName = requireEnv("E2E_WORKSPACE_NAME")
    val resolverRlocation = System.getenv("E2E_RESOLVER_BINARY")?.ifBlank { null }

    val stagedRepo = tmpDir.resolve("repo").createDirectories()
    stageModuleFiles(runfiles, stagedRepo)
    val stagedWorkspace = stagedRepo.resolve("e2e").resolve(workspaceName)
    copyWorkspace(sourceWorkspace, stagedWorkspace)

    val outputBase = tmpDir.resolve("ob").createDirectories()
    val commonFlags = buildCommonFlags(runfiles, resolverRlocation)
    val workspace =
        StagedE2eWorkspace(
            bazel = bazel,
            outputBase = outputBase,
            workingDir = stagedWorkspace,
            runfiles = runfiles,
            commonFlags = commonFlags,
        )

    return try {
        block(workspace)
    } finally {
        runCatching { workspace.runBazel("shutdown") }
    }
}

internal class StagedE2eWorkspace(
    private val bazel: Path,
    private val outputBase: Path,
    private val workingDir: Path,
    private val runfiles: Runfiles,
    private val commonFlags: List<String>,
) {
    fun testAll(): String =
        runBazel(
            "test",
            "//...",
            *commonFlags.toTypedArray(),
            "--experimental_convenience_symlinks=ignore",
        )

    fun query(expression: String): String =
        runBazel("query", expression, *commonFlags.toTypedArray())

    fun runBazel(vararg args: String): String {
        val command = listOf(bazel.toString(), "--output_base=$outputBase") + args.toList()
        println("Running [${command.joinToString(" ")}] in $workingDir...")
        val process =
            ProcessBuilder(command)
                .directory(workingDir.toFile())
                .apply {
                    /* bazel.sh from rules_bazel_integration_test uses Bazel's bash runfiles library. */
                    environment().putAll(runfiles.envVars)
                    /* Prevent outer JUnit test env vars from leaking into the child Bazel. */
                    OUTER_TEST_ENV_VARS.forEach { name -> environment().remove(name) }
                    /* Preserve Bazel labels such as //... under MSYS2/Git Bash on Windows. */
                    environment()["MSYS2_ARG_CONV_EXCL"] = "*"
                }
                .start()

        val executor = Executors.newCachedThreadPool()
        return try {
            val stdOutFuture = executor.submit(process.inputStream.streamTo(System.out))
            val stdErrFuture = executor.submit(process.errorStream.streamTo(System.err))
            val finished = process.waitFor(1500, TimeUnit.SECONDS)
            when {
                finished && process.exitValue() == 0 -> stdOutFuture.get().toString(UTF_8)
                else -> {
                    process.destroyForcibly()
                    val exitCode = process.waitFor()
                    val stdOut = stdOutFuture.get().toString(UTF_8)
                    val stdErr = stdErrFuture.get().toString(UTF_8)
                    throw AssertionError(
                        "Command [${command.joinToString(" ")}] failed with exit code $exitCode\nstdout:\n$stdOut\nstderr:\n$stdErr",
                    )
                }
            }
        } finally {
            executor.shutdown()
            executor.awaitTermination(1, TimeUnit.SECONDS)
        }
    }
}

private fun preloadRunfiles(): Runfiles =
    Runfiles.preload(
            buildMap {
                System.getenv("TEST_SRCDIR")?.let { srcDir -> put("RUNFILES_DIR", srcDir) }
                System.getenv("RUNFILES_MANIFEST_FILE")?.let { manifest ->
                    put("RUNFILES_MANIFEST_FILE", manifest)
                }
            },
        )
        .unmapped()

private fun buildCommonFlags(runfiles: Runfiles, resolverRlocation: String?): List<String> =
    buildList {
        add("--lockfile_mode=error")
        System.getenv("RULES_KOTLIN_DEPENDENCIES_REPOSITORY_CACHE")
            ?.ifBlank { null }
            ?.let { cacheDir ->
                add("--repository_cache=$cacheDir")
                add("--repo_contents_cache=")
            }
        when (resolverRlocation) {
            null -> add("--repo_env=KOTLIN_DEPENDENCIES_RESOLVER_URL=file:///nonexistent")
            else -> {
                val resolverBinary = resolveRunfile(runfiles, resolverRlocation).toRealPath()
                assertTrue(
                    resolverBinary.isRegularFile(),
                    "Resolver binary not found at $resolverBinary",
                )
                add("--repo_env=KOTLIN_DEPENDENCIES_REFRESH=1")
                add("--repo_env=KOTLIN_DEPENDENCIES_RESOLVER_URL=${resolverBinary.toUri()}")
            }
        }
    }

private fun stageModuleFiles(runfiles: Runfiles, stagedRepo: Path) {
    val rlocations =
        requireEnv("E2E_MODULE_FILES").split(Regex("\\s+")).filter { entry ->
            entry.isNotBlank()
        } + requireEnv("E2E_DOWNLOADER_CFG")
    rlocations.forEach { rlocation ->
        val relativePath = rlocation.substringAfter('/')
        val source = resolveRunfile(runfiles, rlocation)
        val destination = stagedRepo.resolve(relativePath)
        destination.parent.createDirectories()
        Files.copy(source, destination, StandardCopyOption.REPLACE_EXISTING)
    }
}

private fun copyWorkspace(sourceDir: Path, targetDir: Path) {
    Files.walk(sourceDir).use { stream ->
        stream.forEach { source ->
            val relative = source.relativeTo(sourceDir)
            val firstComponent = relative.firstOrNull()?.name
            val skip =
                firstComponent != null &&
                    (firstComponent.startsWith("bazel-") || firstComponent == "user.bazelrc")
            when {
                skip -> Unit
                source.isDirectory() -> targetDir.resolve(relative).createDirectories()
                else -> {
                    val destination = targetDir.resolve(relative)
                    destination.parent.createDirectories()
                    Files.copy(source, destination, StandardCopyOption.REPLACE_EXISTING)
                }
            }
        }
    }
}

private fun resolveRunfile(runfiles: Runfiles, rlocationPath: String): Path {
    val resolved =
        checkNotNull(runfiles.rlocation(rlocationPath)) { "Runfile not found: $rlocationPath" }
    return Path(resolved)
}

private fun requireEnv(name: String): String =
    checkNotNull(System.getenv(name)?.ifBlank { null }) {
        "Missing required environment variable: $name"
    }

private fun InputStream.streamTo(out: OutputStream): Callable<ByteArray> = Callable {
    val result = ByteArrayOutputStream()
    BufferedInputStream(this).use { input ->
        val buffer = ByteArray(4096)
        var read = input.read(buffer)
        while (read != -1 && !Thread.currentThread().isInterrupted) {
            result.write(buffer, 0, read)
            out.write(buffer, 0, read)
            out.flush()
            read = input.read(buffer)
        }
    }
    result.toByteArray()
}
