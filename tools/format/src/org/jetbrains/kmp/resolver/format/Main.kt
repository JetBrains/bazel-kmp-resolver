package org.jetbrains.kmp.resolver.format

import com.google.devtools.build.runfiles.Runfiles
import java.nio.file.Path
import kotlin.io.path.Path
import kotlin.io.path.absolutePathString
import kotlin.io.path.exists
import kotlin.system.exitProcess

/**
 * The directories of Kotlin and Starlark sources, relative to the workspace root. Not all of
 * `resolver`: its `testResources` hold Gradle projects whose `*.gradle.kts` files are not ours to
 * format. Only pass the example's source directories to ktfmt to avoid its Bazel symlinks.
 */
private val directoryNames =
    listOf(
        "resolver/src",
        "resolver/test",
        "tools",
        "e2e/android/src",
        "e2e/long_artifact_repo_name/src",
        "e2e/rules_kotlin/jvm",
        "e2e/rules_kotlin/android",
        "e2e/smoke/jvm",
    )

/**
 * The directories of Starlark files only, given to buildifier alone: ktfmt follows symlinks and
 * would format the Kotlin files of external repositories behind the `bazel-*` symlinks of the
 * nested e2e workspaces.
 */
private val starlarkDirectoryNames = listOf("e2e", "private", "tests")

/** The Starlark files outside of the directories, relative to the workspace root. */
private val starlarkFileNames =
    listOf("BUILD.bazel", "MODULE.bazel", "extensions.bzl", "klib.bzl", "resolver/BUILD.bazel")

/**
 * Formats the Starlark files (buildifier, with its default lint warnings fixed) and the Kotlin
 * sources (ktfmt's kotlinlang style) of [directoryNames], [starlarkDirectoryNames] and
 * [starlarkFileNames] in place, running the pinned buildifier and native ktfmt binaries from the
 * runfiles. With `--check` nothing is modified: both tools only report the files that are not
 * formatted (and buildifier the lint warnings) and the exit code is non-zero if there are any.
 */
fun main(args: Array<String>) {
    val check = args.contains("--check")
    val unknown = args.filter { it != "--check" }
    require(unknown.isEmpty()) {
        "Unknown arguments: ${unknown.joinToString(" ")}. Supported: --check"
    }

    val workspace =
        checkNotNull(System.getenv("BUILD_WORKSPACE_DIRECTORY")) {
            "BUILD_WORKSPACE_DIRECTORY is not set, run this with 'bazel run //tools/format'."
        }
    val runfiles = Runfiles.preload().unmapped()
    val buildifier =
        runfile(
            runfiles,
            checkNotNull(System.getenv("BUILDIFIER_RLOCATIONPATH")) {
                "BUILDIFIER_RLOCATIONPATH is not set."
            },
        )
    val ktfmt =
        runfile(
            runfiles,
            checkNotNull(System.getenv("KTFMT_RLOCATIONPATH")) {
                "KTFMT_RLOCATIONPATH is not set."
            },
        )

    val directories = directoryNames.map { Path(workspace).resolve(it) }
    val starlarkDirectories = starlarkDirectoryNames.map { Path(workspace).resolve(it) }
    val existing = directories.filter { it.exists() }
    val missing =
        directories + starlarkDirectories -
            (existing + starlarkDirectories.filter { it.exists() }).toSet()
    if (missing.isNotEmpty())
        println("Skipping missing directories: ${missing.joinToString { it.absolutePathString() }}")
    val starlarkPaths =
        (starlarkFileNames.map { Path(workspace).resolve(it) } + starlarkDirectories).filter {
            it.exists()
        }

    val starlarkExitCode = buildifier(buildifier, check, starlarkPaths + existing)
    val kotlinExitCode = ktfmt(ktfmt, check, existing)
    val exitCode = listOf(starlarkExitCode, kotlinExitCode).firstOrNull { it != 0 } ?: 0
    exitProcess(exitCode)
}

private fun runfile(runfiles: Runfiles, rlocationPath: String): String {
    val path =
        checkNotNull(runfiles.rlocation(rlocationPath)) {
            "The binary $rlocationPath was not found in the runfiles."
        }
    check(Path(path).exists()) { "The binary $path does not exist." }
    return path
}

/**
 * Runs buildifier recursively over [paths] and returns the exit code to report. buildifier lists
 * the files to reformat and the lint warnings itself and exits with 4 if there are any. Its fix
 * mode silently keeps the warnings it cannot fix, hence the check pass after it reporting them.
 */
private fun buildifier(buildifier: String, check: Boolean, paths: List<Path>): Int {
    fun run(mode: String, lint: String): Int {
        val command = buildList {
            add(buildifier)
            add("--mode=$mode")
            add("--lint=$lint")
            add("-r")
            paths.forEach { add(it.absolutePathString()) }
        }
        return ProcessBuilder(command).inheritIO().start().waitFor()
    }

    val action = if (check) "Checking" else "Formatting"
    println(
        "$action the Starlark files with buildifier: ${paths.joinToString { it.absolutePathString() }}",
    )
    val exitCode =
        when {
            check -> run(mode = "check", lint = "warn")
            else ->
                when (val fixExitCode = run(mode = "fix", lint = "fix")) {
                    0 -> run(mode = "check", lint = "warn")
                    else -> fixExitCode
                }
        }
    when (exitCode) {
        0 -> println("All Starlark files are formatted.")
        4 ->
            System.err.println(
                when {
                    check ->
                        "Starlark files need formatting or have lint warnings, run `bazel run //tools/format` and fix the remaining warnings by hand."
                    else -> "Fix the lint warnings above by hand."
                },
            )
        else ->
            System.err.println("buildifier failed with exit code $exitCode, see the output above.")
    }
    return exitCode
}

/** Runs ktfmt over [directories] and returns the exit code to report. */
private fun ktfmt(ktfmt: String, check: Boolean, directories: List<Path>): Int {
    val command = buildList {
        add(ktfmt)
        add("--kotlinlang-style")
        if (check) {
            add("--dry-run")
            add("--set-exit-if-changed")
        }
        directories.forEach { add(it.absolutePathString()) }
    }
    val directoriesText = directories.joinToString { it.absolutePathString() }
    return when {
        check -> {
            println("Checking the formatting with ktfmt 0.65: $directoriesText")
            checkFormatting(command)
        }
        else -> {
            println("Formatting with ktfmt 0.65: $directoriesText")
            // ktfmt occasionally reaches its fixed point only on a second pass (a line it wraps on
            // the first pass gets a trailing comma it then wraps differently), and the CI check
            // requires a clean tree after one `format`.
            when (val firstExitCode = runKtfmt(command)) {
                0 -> runKtfmt(command)
                else -> firstExitCode
            }
        }
    }
}

private fun runKtfmt(command: List<String>): Int {
    val exitCode = ProcessBuilder(command).inheritIO().start().waitFor()
    when (exitCode) {
        0 -> Unit
        else ->
            System.err.println(
                "ktfmt failed with exit code $exitCode: ${command.joinToString(" ")}",
            )
    }
    return exitCode
}

/**
 * ktfmt (`--dry-run --set-exit-if-changed`) lists the files that are not formatted on stdout and
 * exits with 1 if there are any. That is the expected outcome of a failing check, reported without
 * ktfmt's command line; any other failure is reported like in [runKtfmt].
 */
private fun checkFormatting(command: List<String>): Int {
    val process =
        ProcessBuilder(command)
            .redirectInput(ProcessBuilder.Redirect.INHERIT)
            .redirectError(ProcessBuilder.Redirect.INHERIT)
            .start()
    val unformatted = process.inputStream.bufferedReader().readLines().filter { it.isNotBlank() }
    val exitCode = process.waitFor()
    when {
        exitCode == 0 -> println("All Kotlin files are formatted.")
        exitCode == 1 && unformatted.isNotEmpty() -> {
            unformatted.forEach { println(it) }
            System.err.println(
                "${unformatted.size} files need formatting, run `bazel run //tools/format`.",
            )
        }
        else -> {
            unformatted.forEach { println(it) }
            System.err.println("ktfmt failed with exit code $exitCode, see the output above.")
        }
    }
    return exitCode
}
