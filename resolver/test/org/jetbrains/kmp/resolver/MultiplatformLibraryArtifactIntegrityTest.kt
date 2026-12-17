package org.jetbrains.kmp.resolver

import kotlin.test.Test
import kotlin.test.assertEquals

class MultiplatformLibraryArtifactIntegrityTest {
    @Test
    fun `artifact integrity uses base64 encoded raw digest bytes`() {
        val sha256 =
            MultiplatformLibraryArtifactIntegrity.Sha256(
                hash = "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855",
            )

        val bazelIntegrity = sha256.asBazelIntegrityString()

        assertEquals("sha256-47DEQpj8HBSa+/TImW+5JCeuQeRkm5NMpJWZG3hSuFU=", bazelIntegrity)
        assertEquals(
            sha256,
            MultiplatformLibraryArtifactIntegrity.fromBazelIntegrityString(bazelIntegrity),
        )
    }
}
