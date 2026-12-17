package org.jetbrains.kmp.resolver.gradlegoldendata

import com.google.devtools.build.runfiles.Runfiles
import kotlin.io.path.Path
import kotlin.io.path.absolutePathString
import kotlin.io.path.exists
import kotlin.system.exitProcess

/**
 * Regenerates the golden data the resolver tests compare against: runs the `resolveDependencies`
 * task of the checked-in Gradle test projects in `resolver/testResources/gradleProjects` of the
 * workspace, which writes the resolved artifact graphs and hashes into their 'golden-data'
 * directories.
 *
 * Gradle is the pinned distribution from the runfiles (`@gradle`), run on the JDK this tool runs
 * on, so neither a Gradle wrapper nor a Java installation of the host is needed.
 */
fun main() {
    val workspace =
        checkNotNull(System.getenv("BUILD_WORKSPACE_DIRECTORY")) {
            "BUILD_WORKSPACE_DIRECTORY is not set, run this with 'bazel run //tools/gradle-golden-data'."
        }
    val gradleProjectsDirectory = Path(workspace).resolve("resolver/testResources/gradleProjects")
    check(gradleProjectsDirectory.exists()) {
        "The Gradle test projects directory ${gradleProjectsDirectory.absolutePathString()} does not exist."
    }
    val windows = System.getProperty("os.name").startsWith("Windows", ignoreCase = true)
    val gradleEnv = if (windows) "GRADLE_BAT_RLOCATIONPATH" else "GRADLE_RLOCATIONPATH"
    val gradleRlocationPath = checkNotNull(System.getenv(gradleEnv)) { "$gradleEnv is not set." }
    val gradle =
        checkNotNull(Runfiles.preload().unmapped().rlocation(gradleRlocationPath)) {
            "The Gradle launcher $gradleRlocationPath was not found in the runfiles."
        }
    val process =
        ProcessBuilder(gradle, "resolveDependencies")
            .directory(gradleProjectsDirectory.toFile())
            .inheritIO()
    process.environment()["JAVA_HOME"] = System.getProperty("java.home")
    val exitCode = process.start().waitFor()
    when (exitCode) {
        0 -> Unit
        else -> {
            System.err.println(
                "'gradle resolveDependencies' failed with exit code $exitCode, see the output above",
            )
            exitProcess(exitCode)
        }
    }
}
