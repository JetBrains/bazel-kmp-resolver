package org.jetbrains.kmp.resolver

import com.sun.net.httpserver.HttpHandler
import java.io.ByteArrayOutputStream
import java.net.http.HttpClient
import java.nio.file.Path
import java.security.MessageDigest
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.ConcurrentLinkedQueue
import java.util.concurrent.atomic.AtomicInteger
import java.util.jar.JarOutputStream
import java.util.jar.Manifest
import kotlin.io.path.ExperimentalPathApi
import kotlin.io.path.createTempDirectory
import kotlin.io.path.createTempFile
import kotlin.io.path.deleteExisting
import kotlin.io.path.deleteRecursively
import kotlin.io.path.writeBytes
import kotlin.test.Test
import kotlin.test.assertContains
import kotlin.test.assertEquals
import kotlin.test.assertFailsWith
import kotlin.time.Clock
import kotlin.time.Duration
import kotlin.time.Duration.Companion.milliseconds
import kotlin.time.Duration.Companion.minutes
import kotlin.time.Duration.Companion.seconds
import kotlinx.coroutines.runBlocking
import org.jetbrains.amper.dependency.resolution.ResolutionPlatform
import org.jetbrains.kmp.resolver.auth.BasicRepositoryCredentials
import org.jetbrains.kmp.resolver.auth.CredentialHelperOption
import org.jetbrains.kmp.resolver.auth.CredentialHelperProvider
import org.jetbrains.kmp.resolver.auth.RepositoryCredentials
import org.jetbrains.kmp.resolver.auth.RequestCredentials
import org.jetbrains.kmp.resolver.auth.withCredentialHelperCredentials
import org.jetbrains.kmp.resolver.auth.writeFakeCredentialHelper
import org.jetbrains.kmp.resolver.http.RetryPolicy
import org.jetbrains.kmp.resolver.http.jdkHttpClient
import org.jetbrains.kmp.resolver.http.respond
import org.jetbrains.kmp.resolver.http.urlOf
import org.jetbrains.kmp.resolver.http.withAuthenticatingHttpClient
import org.jetbrains.kmp.resolver.http.withLocalHttpServer

class ArtifactUrlResolverTest {
    private val hits = ConcurrentHashMap<String, AtomicInteger>()
    private val authorizations = ConcurrentHashMap<String, List<String>>()

    /**
     * `/ok` exists, `/missing` does not, `/flaky` fails twice before existing, `/down` always
     * fails, `/throttled` fails once asking to retry after a second.
     */
    private val artifacts = HttpHandler { exchange ->
        val path = exchange.requestURI.path
        val hit = hits.computeIfAbsent(path) { AtomicInteger() }.incrementAndGet()
        authorizations[path] = exchange.requestHeaders["Authorization"] ?: emptyList()
        when (path) {
            "/ok" -> exchange.respond(200, ByteArray(0))
            "/missing" -> exchange.respond(404, ByteArray(0))
            "/flaky" -> exchange.respond(if (hit <= 2) 503 else 200, ByteArray(0))
            "/throttled" -> {
                if (hit == 1) exchange.responseHeaders.add("Retry-After", "1")
                exchange.respond(if (hit == 1) 503 else 200, ByteArray(0))
            }
            else -> exchange.respond(500, ByteArray(0))
        }
    }

    private val fastRetries =
        RetryPolicy(
            maxRetries = 5,
            baseDelay = 10.milliseconds,
            maxDelay = 50.milliseconds,
            randomization = Duration.ZERO,
        )

    private fun resolver(httpClient: HttpClient) =
        ArtifactUrlResolver(
            httpClient = httpClient,
            allowedConcurrentConnections = 4,
            requestTimeout = 5.seconds,
            retryPolicy = fastRetries,
        )

    private val published =
        ByteArrayOutputStream()
            .apply {
                JarOutputStream(this, Manifest()).use {}
            }
            .toByteArray()
    private val stale = MultiplatformLibraryArtifactIntegrity.Sha512("00".repeat(64))
    private val sha1 = MessageDigest.getInstance("SHA-1").digest(published).toHexString()
    private val sha512 =
        MultiplatformLibraryArtifactIntegrity.Sha512(
            MessageDigest.getInstance("SHA-512").digest(published).toHexString(),
        )

    private fun withCachedJar(
        sidecars: Map<String, String>,
        expected: MultiplatformLibraryArtifactIntegrity = stale,
        block:
            suspend (
                UnresolvedMultiplatformLibraryArtifact,
                ArtifactUrlResolver,
                Collection<String>,
            ) -> Unit,
    ) = runBlocking {
        val requests = ConcurrentLinkedQueue<String>()
        val handler = HttpHandler { exchange ->
            val path = exchange.requestURI.path
            requests.add("${exchange.requestMethod} $path")
            when (val body = sidecars[path]) {
                null ->
                    when (path) {
                        "/a.jar",
                        "/mirror/a.jar" -> exchange.respond(200, published)
                        else -> exchange.respond(404, ByteArray(0))
                    }
                else -> exchange.respond(200, body.toByteArray())
            }
        }
        val path = createTempFile(suffix = ".jar")
        try {
            path.writeBytes(published)
            withLocalHttpServer(handler) { server ->
                val artifact =
                    UnresolvedMultiplatformLibraryArtifact(
                        fileName = "a.jar",
                        path = path,
                        integrity = expected,
                        groupId = "example",
                        artifactId = "a",
                        version = "1",
                        possibleLocations = listOf(server.urlOf("/a.jar")),
                        type = MultiplatformLibraryArtifact.Type.Maven.ClasspathJar,
                    )
                jdkHttpClient(connectTimeout = 5.seconds).use { client ->
                    block(artifact, resolver(client), requests)
                }
            }
        } finally {
            path.deleteExisting()
        }
    }

    @Test
    fun `matching metadata needs only a HEAD probe`() =
        withCachedJar(emptyMap(), sha512) { artifact, resolver, requests ->
            assertEquals(sha512, artifact.resolve(resolver).integrity)
            assertEquals(listOf("HEAD /a.jar"), requests.toList())
        }

    @Test
    fun `stale module checksum is replaced only after verifying cached jar against sidecar`() =
        withCachedJar(mapOf("/a.jar.sha1" to "$sha1  a.jar\n")) { artifact, resolver, requests ->
            assertEquals(sha512, artifact.resolve(resolver).integrity)
            assertEquals(
                listOf("HEAD /a.jar", "GET /a.jar.sha512", "GET /a.jar.sha256", "GET /a.jar.sha1"),
                requests.toList(),
            )
        }

    @Test
    fun `conflicting stronger sidecar cannot be bypassed with matching sha1`() =
        withCachedJar(mapOf("/a.jar.sha512" to stale.hash, "/a.jar.sha1" to sha1)) {
            artifact,
            resolver,
            requests ->
            val failure = assertFailsWith<IllegalStateException> { artifact.resolve(resolver) }
            assertContains(failure.message.orEmpty(), "example:a:1")
            assertContains(failure.message.orEmpty(), "Repository .sha512")
            assertEquals(listOf("HEAD /a.jar", "GET /a.jar.sha512"), requests.toList())
        }

    @Test
    fun `stale metadata without sidecars fails closed`() =
        withCachedJar(emptyMap()) { artifact, resolver, _ ->
            val failure = assertFailsWith<IllegalStateException> { artifact.resolve(resolver) }
            assertContains(failure.message.orEmpty(), "a.jar")
            assertContains(failure.message.orEmpty(), "No repository checksum")
        }

    @Test
    fun `a matching mirror cannot replace missing or conflicting primary checksums`() {
        for (primary in listOf(emptyMap(), mapOf("/a.jar.sha512" to stale.hash))) {
            withCachedJar(primary + ("/mirror/a.jar.sha512" to sha512.hash)) {
                artifact,
                resolver,
                requests ->
                val url = artifact.possibleLocations.single()
                val mirror = "${url.substringBeforeLast('/')}/mirror/a.jar"
                val mirrored = artifact.copy(possibleLocations = listOf(url, mirror))
                assertFailsWith<IllegalStateException> { mirrored.resolve(resolver) }
                assertEquals(listOf("HEAD /mirror/a.jar"), requests.filter { "/mirror/" in it })
            }
        }
    }

    @OptIn(ExperimentalPathApi::class)
    @Test
    fun `stale Gradle metadata resolves to the published jar Bazel integrity`() = runBlocking {
        val pom =
            """
            <project xmlns="http://maven.apache.org/POM/4.0.0">
              <!-- do_not_remove: published-with-gradle-metadata -->
              <modelVersion>4.0.0</modelVersion>
              <groupId>example</groupId><artifactId>a</artifactId><version>1</version>
            </project>
            """
                .trimIndent()
        val variants =
            listOf("api", "runtime").joinToString(",") { usage ->
                """
            {
              "name": "${usage}Elements",
              "attributes": {"org.gradle.category":"library","org.gradle.usage":"java-$usage","org.gradle.libraryelements":"jar"},
              "files": [{"name":"a-1.jar","url":"a-1.jar","size":${published.size + 1},"sha512":"${stale.hash}","sha1":"${"00".repeat(20)}"}]
            }
            """
            }
        val module =
            """
            {
              "formatVersion":"1.1",
              "component":{"group":"example","module":"a","version":"1"},
              "variants":[$variants]
            }
        """
                .trimIndent()
        val files =
            mapOf("pom" to pom.toByteArray(), "module" to module.toByteArray(), "jar" to published)
        val requests = ConcurrentLinkedQueue<String>()
        val handler = HttpHandler { exchange ->
            val suffix = exchange.requestURI.path.removePrefix("/example/a/1/a-1.")
            // Amper can retry downloads for stale sizes. Track the resolver separately.
            if (exchange.requestHeaders.getFirst("User-Agent") == "JetBrainsBazelKmpResolver/1.0") {
                requests.add("${exchange.requestMethod} $suffix")
            }
            val bytes = files[suffix.removeSuffix(".sha1")]
            when {
                bytes == null -> exchange.respond(404, ByteArray(0))
                suffix.endsWith(".sha1") ->
                    exchange.respond(
                        200,
                        MessageDigest.getInstance("SHA-1")
                            .digest(bytes)
                            .toHexString()
                            .toByteArray(),
                    )
                else -> exchange.respond(200, bytes)
            }
        }
        val cache = createTempDirectory("stale-module")
        try {
            withLocalHttpServer(handler) { server ->
                val variantsResolved =
                    testMultiplatformResolver(
                        cachePath = cache,
                        repositories = listOf(server.urlOf("/")),
                        substitutions = emptyMap(),
                        platforms = setOf(ResolutionPlatform.JVM),
                        credentials = noCredentials,
                    ) {
                        it.resolve(listOf("example:a:1"))
                    }
                val jar =
                    variantsResolved
                        .single()
                        .getArtifacts(MultiplatformLibraryArtifact.Type.Maven.ClasspathJar)
                        .single()
                assertEquals(
                    listOf("HEAD jar", "GET jar.sha512", "GET jar.sha256", "GET jar.sha1"),
                    requests.toList(),
                )
                assertEquals(
                    sha512.asBazelIntegrityString(),
                    jar.integrity.asBazelIntegrityString(),
                )
            }
        } finally {
            cache.deleteRecursively()
        }
    }

    private fun basic(repositoryUrl: String) =
        BasicRepositoryCredentials(
            listOf(
                RepositoryCredentials(
                    repositoryUrl = repositoryUrl,
                    username = "alice",
                    password = "s3cret",
                ),
            ),
        )

    @Test
    fun `existing and missing artifacts`() = runBlocking {
        withLocalHttpServer(artifacts) { server ->
            jdkHttpClient(connectTimeout = 5.seconds).use { httpClient ->
                val resolver = resolver(httpClient)

                assertEquals(
                    ArtifactFile.Resolved(server.urlOf("/ok")),
                    resolver.artifactExistsAt(server.urlOf("/ok")),
                )
                assertEquals(
                    ArtifactFile.NotFound,
                    resolver.artifactExistsAt(server.urlOf("/missing")),
                )
            }
        }
        assertEquals(emptyList(), authorizations["/ok"])
    }

    @Test
    fun `results are cached per URL`() = runBlocking {
        withLocalHttpServer(artifacts) { server ->
            jdkHttpClient(connectTimeout = 5.seconds).use { httpClient ->
                val resolver = resolver(httpClient)

                repeat(3) { resolver.artifactExistsAt(server.urlOf("/ok")) }
            }
        }
        assertEquals(1, hits["/ok"]?.get())
    }

    @Test
    fun `server errors are retried`() = runBlocking {
        withLocalHttpServer(artifacts) { server ->
            jdkHttpClient(connectTimeout = 5.seconds).use { httpClient ->
                val resolver = resolver(httpClient)

                assertEquals(
                    ArtifactFile.Resolved(server.urlOf("/flaky")),
                    resolver.artifactExistsAt(server.urlOf("/flaky")),
                )
                assertEquals(
                    ArtifactFile.NotFound,
                    resolver.artifactExistsAt(server.urlOf("/down")),
                )
                assertEquals(
                    ArtifactFile.Resolved(server.urlOf("/throttled")),
                    resolver.artifactExistsAt(server.urlOf("/throttled")),
                )
            }
        }
        assertEquals(3, hits["/flaky"]?.get())
        assertEquals(6, hits["/down"]?.get())
        assertEquals(2, hits["/throttled"]?.get())
    }

    @Test
    fun `repository credentials are sent as basic authentication`() = runBlocking {
        withLocalHttpServer(artifacts) { server ->
            withAuthenticatingHttpClient(
                credentials = basic(server.urlOf("/")),
                connectTimeout = 5.seconds,
            ) { httpClient ->
                resolver(httpClient).artifactExistsAt(server.urlOf("/ok"))
            }
        }
        assertEquals(listOf("Basic YWxpY2U6czNjcmV0"), authorizations["/ok"])
    }

    private val directory: Path = createTempDirectory("artifact-url-resolver")

    @Test
    fun `credential helper headers take precedence over repository credentials`() = runBlocking {
        val helper =
            writeFakeCredentialHelper(
                directory = directory,
                name = "helper",
                stdout = """{"headers": {"Authorization": ["Bearer token"]}}""",
                stderr = "",
                exitCode = 0,
                delay = Duration.ZERO,
                requestLog = directory.resolve("requests.log"),
            )
        withLocalHttpServer(artifacts) { server ->
            withCredentialHelperCredentials(
                provider =
                    CredentialHelperProvider(
                        listOf(CredentialHelperOption.parse("localhost=$helper")),
                    ),
                timeout = 10.seconds,
                cacheDuration = 30.minutes,
                clock = Clock.System,
                workingDir = directory,
            ) { helperCredentials ->
                withAuthenticatingHttpClient(
                    credentials =
                        RequestCredentials.firstApplicable(
                            listOf(helperCredentials, basic(server.urlOf("/"))),
                        ),
                    connectTimeout = 5.seconds,
                ) { httpClient ->
                    resolver(httpClient).artifactExistsAt(server.urlOf("/ok"))
                }
            }
        }
        assertEquals(listOf("Bearer token"), authorizations["/ok"])
    }

    @Test
    fun `retry delays grow exponentially up to the maximum and honour Retry-After`() {
        val policy =
            RetryPolicy(
                maxRetries = 5,
                baseDelay = 3.seconds,
                maxDelay = 60.seconds,
                randomization = Duration.ZERO,
            )

        assertEquals(3.seconds, policy.delayBefore(retry = 1, retryAfter = null))
        assertEquals(6.seconds, policy.delayBefore(retry = 2, retryAfter = null))
        assertEquals(48.seconds, policy.delayBefore(retry = 5, retryAfter = null))
        assertEquals(60.seconds, policy.delayBefore(retry = 6, retryAfter = null))
        assertEquals(10.seconds, policy.delayBefore(retry = 1, retryAfter = 10.seconds))
        assertEquals(6.seconds, policy.delayBefore(retry = 2, retryAfter = 1.seconds))
    }
}
