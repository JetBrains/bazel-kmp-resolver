package org.jetbrains.kmp.resolver

import com.sun.net.httpserver.HttpHandler
import com.sun.net.httpserver.HttpServer
import java.nio.file.Path
import java.security.MessageDigest
import java.util.jar.JarOutputStream
import java.util.jar.Manifest
import java.util.zip.ZipEntry
import kotlin.io.path.createDirectories
import kotlin.io.path.createTempDirectory
import kotlin.io.path.isRegularFile
import kotlin.io.path.outputStream
import kotlin.io.path.readBytes
import kotlin.io.path.writeText
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlinx.coroutines.runBlocking
import org.jetbrains.amper.dependency.resolution.ResolutionPlatform
import org.jetbrains.kmp.resolver.http.respond
import org.jetbrains.kmp.resolver.http.urlOf
import org.jetbrains.kmp.resolver.http.withLocalHttpServer

/**
 * Resolves `bom:group:artifact:version` coordinates against a local Maven repository, verifying
 * versionless coordinates managed by the BOM, version lifting, and omission of the BOM itself.
 */
class MultiplatformResolverBomTest {
    @Test
    fun `resolves versionless coordinate managed by a bom and omits the bom`() = runBlocking {
        withLocalMavenRepository { server, directory ->
            val variants =
                resolve(
                    server = server,
                    cachePath = directory.resolve("cache"),
                    coordinates = listOf("bom:com.example:my-bom:2.0", "com.example:hello"),
                )

            val variant = variants.single()
            assertEquals(ResolutionPlatform.JVM, variant.platform)
            assertEquals(MultiplatformLibraryId("com.example", "hello", "2.0"), variant.id)
        }
    }

    @Test
    fun `lifts a lower coordinate version to the version managed by a bom`() = runBlocking {
        withLocalMavenRepository { server, directory ->
            val variants =
                resolve(
                    server = server,
                    cachePath = directory.resolve("cache"),
                    coordinates = listOf("bom:com.example:my-bom:2.0", "com.example:hello:1.0"),
                )

            val variant = variants.single()
            assertEquals(ResolutionPlatform.JVM, variant.platform)
            assertEquals(MultiplatformLibraryId("com.example", "hello", "2.0"), variant.id)
        }
    }

    private suspend fun resolve(
        server: HttpServer,
        cachePath: Path,
        coordinates: List<String>,
    ): List<MultiplatformVariant> =
        testMultiplatformResolver(
            cachePath = cachePath,
            repositories = listOf(server.urlOf("/")),
            substitutions = emptyMap(),
            platforms = setOf(ResolutionPlatform.JVM),
            credentials = noCredentials,
        ) { resolver ->
            resolver.resolve(coordinates)
        }

    private suspend fun <T> withLocalMavenRepository(block: suspend (HttpServer, Path) -> T): T {
        val directory = createTempDirectory("bom-resolution")
        val repository = directory.resolve("repository").also { root -> populateRepository(root) }
        val handler = HttpHandler { exchange ->
            val path = exchange.requestURI.path
            val relativePath = path.removePrefix("/")
            val file = repository.resolve(relativePath)
            val digestAlgorithm =
                DIGESTS.entries.firstOrNull { (extension, _) -> path.endsWith(".$extension") }
            val digested = digestAlgorithm?.let { (extension, _) ->
                repository.resolve(relativePath.removeSuffix(".$extension"))
            }
            when {
                file.isRegularFile() -> exchange.respond(200, file.readBytes())
                digested != null && digested.isRegularFile() ->
                    exchange.respond(
                        200,
                        MessageDigest.getInstance(digestAlgorithm.value)
                            .digest(digested.readBytes())
                            .toHexString()
                            .toByteArray(),
                    )
                else -> exchange.respond(404, ByteArray(0))
            }
        }
        return withLocalHttpServer(handler) { server -> block(server, directory) }
    }

    private fun populateRepository(root: Path) {
        val bomDir = root.resolve("com/example/my-bom/2.0").createDirectories()
        bomDir
            .resolve("my-bom-2.0.pom")
            .writeText(
                """
                <?xml version="1.0" encoding="UTF-8"?>
                <project xmlns="http://maven.apache.org/POM/4.0.0">
                  <modelVersion>4.0.0</modelVersion>
                  <groupId>com.example</groupId>
                  <artifactId>my-bom</artifactId>
                  <version>2.0</version>
                  <packaging>pom</packaging>
                  <dependencyManagement>
                    <dependencies>
                      <dependency>
                        <groupId>com.example</groupId>
                        <artifactId>hello</artifactId>
                        <version>2.0</version>
                      </dependency>
                    </dependencies>
                  </dependencyManagement>
                </project>
                """
                    .trimIndent(),
            )

        for (version in listOf("1.0", "2.0")) {
            val dir = root.resolve("com/example/hello/$version").createDirectories()
            dir.resolve("hello-$version.pom")
                .writeText(
                    """
                    <?xml version="1.0" encoding="UTF-8"?>
                    <project xmlns="http://maven.apache.org/POM/4.0.0">
                      <modelVersion>4.0.0</modelVersion>
                      <groupId>com.example</groupId>
                      <artifactId>hello</artifactId>
                      <version>$version</version>
                      <packaging>jar</packaging>
                    </project>
                    """
                        .trimIndent(),
                )
            JarOutputStream(dir.resolve("hello-$version.jar").outputStream(), Manifest()).use { jar
                ->
                jar.putNextEntry(ZipEntry("com/example/Hello.txt"))
                jar.write("hello-$version".toByteArray())
                jar.closeEntry()
            }
        }
    }

    companion object {
        private val DIGESTS =
            mapOf("sha512" to "SHA-512", "sha256" to "SHA-256", "sha1" to "SHA-1", "md5" to "MD5")
    }
}
