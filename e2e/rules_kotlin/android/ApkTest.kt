package example

import java.nio.file.Path
import java.util.zip.ZipFile
import org.junit.Assert.assertTrue
import org.junit.Test

class ApkTest {
    @Test
    fun packagesLiveDataInApk() {
        val apkPath = Path.of("android/app.apk").toFile()
        assertTrue("Expected APK at $apkPath", apkPath.isFile)

        ZipFile(apkPath).use { apk ->
            val entries = apk.entries().toList()
            val names = entries.map { it.name }.toSet()
            assertTrue("Missing AndroidManifest.xml in $names", "AndroidManifest.xml" in names)
            assertTrue("Missing resources.arsc in $names", "resources.arsc" in names)

            val dexEntries = entries.filter {
                it.name.startsWith("classes") && it.name.endsWith(".dex")
            }
            assertTrue("Missing classes*.dex in $names", dexEntries.isNotEmpty())

            // Read the required entries to verify the archive entries are intact.
            listOf("AndroidManifest.xml", "resources.arsc").forEach { name ->
                apk.getInputStream(apk.getEntry(name)).use { it.readAllBytes() }
            }

            val needle = "Landroidx/lifecycle/MutableLiveData;".encodeToByteArray()
            val hasLiveData = dexEntries.any { entry ->
                apk.getInputStream(entry).use { stream ->
                    containsBytes(stream.readAllBytes(), needle)
                }
            }
            assertTrue("Expected MutableLiveData descriptor in classes*.dex", hasLiveData)
        }
    }

    private fun containsBytes(haystack: ByteArray, needle: ByteArray): Boolean =
        when {
            needle.isEmpty() -> true
            needle.size > haystack.size -> false
            else ->
                (0..(haystack.size - needle.size)).any { offset ->
                    needle.indices.all { i -> haystack[offset + i] == needle[i] }
                }
        }
}
