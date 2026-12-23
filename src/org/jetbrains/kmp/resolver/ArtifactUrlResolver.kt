package org.jetbrains.kmp.resolver

import java.io.IOException
import java.net.URI
import java.net.http.HttpClient
import java.net.http.HttpRequest
import java.net.http.HttpResponse.BodyHandlers
import java.nio.file.Files
import java.security.MessageDigest
import java.util.concurrent.ConcurrentHashMap
import kotlin.time.Duration
import kotlin.time.toJavaDuration
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.sync.Semaphore
import kotlinx.coroutines.sync.withPermit
import kotlinx.coroutines.withContext
import org.jetbrains.kmp.resolver.http.RetryPolicy
import org.jetbrains.kmp.resolver.http.sendWithRetry
import org.slf4j.Logger
import org.slf4j.LoggerFactory

internal sealed class ArtifactFile {
    data class Resolved(val url: String) : ArtifactFile()

    data object NotFound : ArtifactFile()
}

/**
 * Checks which candidate URLs of artifacts exist, with HEAD requests sent through [httpClient]
 * (which authenticates them), at most [allowedConcurrentConnections] at a time per host, each
 * answered within [requestTimeout], and retried according to [retryPolicy]. Results are cached per
 * URL.
 */
internal class ArtifactUrlResolver(
    private val httpClient: HttpClient,
    private val allowedConcurrentConnections: Int,
    private val requestTimeout: Duration,
    private val retryPolicy: RetryPolicy,
) {
    private val logger: Logger = LoggerFactory.getLogger(this::class.java)

    init {
        require(allowedConcurrentConnections > 0) {
            "allowedConcurrentConnections must be greater than zero"
        }
    }

    private val hostSemaphores = ConcurrentHashMap<String, Semaphore>()

    private fun hostSemaphore(uri: URI): Semaphore =
        hostSemaphores.computeIfAbsent("${uri.host}:${uri.port}") {
            Semaphore(allowedConcurrentConnections)
        }

    private val availabilityByUrl = ConcurrentHashMap<String, ArtifactFile>()

    suspend fun artifactExistsAt(artifactUrl: String): ArtifactFile {
        return availabilityByUrl.getOrPut(artifactUrl) {
            logger.debug("[$artifactUrl] checking for existence of artifact...")
            val uri = URI(artifactUrl)
            val request =
                HttpRequest.newBuilder(uri)
                    .HEAD()
                    .timeout(requestTimeout.toJavaDuration())
                    .header("User-Agent", USER_AGENT)
                    .build()
            val resolved =
                hostSemaphore(uri).withPermit {
                    httpClient
                        .sendWithRetry(request, BodyHandlers.discarding(), retryPolicy)
                        .statusCode() in 200..299
                }
            when {
                resolved -> {
                    logger.info("[$artifactUrl] found")
                    ArtifactFile.Resolved(artifactUrl)
                }

                else -> {
                    logger.info("[$artifactUrl] not found")
                    ArtifactFile.NotFound
                }
            }
        }
    }

    // Gradle metadata can describe the jar before publication. Only accept different bytes
    // when the strongest available sidecar from the primary download URL confirms them.
    suspend fun verifiedIntegrity(
        artifact: UnresolvedMultiplatformLibraryArtifact,
        url: String,
    ): MultiplatformLibraryArtifactIntegrity {
        val expected = artifact.integrity
        val actual = artifact.digests(setOf(expected.algorithm)).getValue(expected.algorithm)
        return when {
            actual.equals(expected.hash, ignoreCase = true) -> expected
            else -> {
                val gav = "${artifact.groupId}:${artifact.artifactId}:${artifact.version}"
                val mismatch =
                    "[$gav] ${artifact.fileName} at ${URI(url).host} ${expected.algorithm} mismatch: expected ${expected.hash}, cached $actual"
                val (algorithm, hash) = repositoryChecksum(url, mismatch)
                // A checksum from another mirror cannot authenticate the primary URL. If
                // another algorithm is needed, bind the emitted digest to the same byte stream
                // as the sidecar check, even if the cache changes between reads.
                val hashes =
                    when {
                        expected.algorithm == "sha512" && algorithm == "sha512" ->
                            mapOf(algorithm to actual)
                        else -> artifact.digests(setOf("sha512", algorithm))
                    }
                check(hashes.getValue(algorithm).equals(hash, ignoreCase = true)) {
                    "$mismatch. Repository .$algorithm does not match. Check the publication and local cache."
                }
                logger.warn("$mismatch. Verified cached bytes against repository .$algorithm")
                MultiplatformLibraryArtifactIntegrity.Sha512(hashes.getValue("sha512"))
            }
        }
    }

    private suspend fun repositoryChecksum(url: String, mismatch: String): Pair<String, String> =
        listOf("sha512", "sha256", "sha1").firstNotNullOfOrNull { algorithm ->
            val uri = URI("$url.$algorithm")
            val request =
                HttpRequest.newBuilder(uri)
                    .timeout(requestTimeout.toJavaDuration())
                    .header("User-Agent", USER_AGENT)
                    .build()
            val response =
                try {
                    hostSemaphore(uri).withPermit {
                        httpClient.sendWithRetry(request, BodyHandlers.ofString(), retryPolicy)
                    }
                } catch (e: IOException) {
                    throw IOException("$mismatch. Cannot read repository .$algorithm", e)
                }
            when (val status = response.statusCode()) {
                404 -> null
                200 -> algorithm to response.body().trim().takeWhile { !it.isWhitespace() }
                else -> error("$mismatch. Cannot verify .$algorithm (HTTP $status)")
            }
        }
            ?: error(
                "$mismatch. No repository checksum available at the primary artifact URL. Check the publication or repository order.",
            )

    private suspend fun UnresolvedMultiplatformLibraryArtifact.digests(
        algorithms: Set<String>,
    ): Map<String, String> =
        withContext(Dispatchers.IO) {
            val digests = algorithms.associateWith {
                MessageDigest.getInstance("SHA-${it.removePrefix("sha")}")
            }
            Files.newInputStream(path).use { input ->
                val buffer = ByteArray(DEFAULT_BUFFER_SIZE)
                var count = input.read(buffer)
                while (count != -1) {
                    digests.values.forEach { it.update(buffer, 0, count) }
                    count = input.read(buffer)
                }
            }
            digests.mapValues { it.value.digest().toHexString() }
        }

    companion object {
        private const val USER_AGENT = "JetBrainsBazelKmpResolver/1.0"
    }
}
