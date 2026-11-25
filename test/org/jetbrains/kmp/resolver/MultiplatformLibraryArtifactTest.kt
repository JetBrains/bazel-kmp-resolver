package org.jetbrains.kmp.resolver

import kotlin.reflect.KClass
import kotlin.test.Test
import kotlin.test.assertEquals

class MultiplatformLibraryArtifactTest {
    @Test
    fun `all sealed artifact types are listed`() {
        val listedTypes = MultiplatformLibraryArtifact.Type.values
        val sealedLeafClasses = MultiplatformLibraryArtifact.Type::class.sealedLeafClasses()

        assertEquals(sealedLeafClasses, listedTypes.map { type -> type::class }.toSet())

        val enumConstants =
            sealedLeafClasses
                .filter { leafClass -> leafClass.java.isEnum }
                .flatMap { leafClass -> checkNotNull(leafClass.java.enumConstants).toList() }
        assertEquals(
            enumConstants.toSet(),
            listedTypes.filter { type -> type::class.java.isEnum }.toSet(),
        )
    }
}

private fun KClass<*>.sealedLeafClasses(): Set<KClass<*>> =
    when {
        isSealed -> sealedSubclasses.flatMap { subclass -> subclass.sealedLeafClasses() }.toSet()
        else -> setOf(this)
    }
