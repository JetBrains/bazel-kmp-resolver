package org.jetbrains.kmp.resolver

import java.nio.file.Path
import javax.xml.parsers.DocumentBuilder
import javax.xml.parsers.DocumentBuilderFactory
import kotlin.io.path.inputStream
import org.w3c.dom.Element
import org.xml.sax.SAXException

/** Inspect only POMs already downloaded by Amper for this repository list. */
internal fun checkPomRelocations(candidates: List<Pair<Path, MultiplatformLibraryId>>) {
    val factory =
        DocumentBuilderFactory.newDefaultNSInstance().apply {
            setFeature("http://apache.org/xml/features/disallow-doctype-decl", true)
        }
    val parser = factory.newDocumentBuilder()
    candidates.forEach { (pom, id) ->
        pom.relocation(id, parser)?.let { target ->
            require("\${" !in target.gav) {
                "Unsupported Maven POM relocation: ${id.gav} has an unresolved property in its relocation target."
            }
            require(target == id) {
                "Unsupported Maven POM relocation: ${id.gav} relocates to ${target.gav}. Use ${target.gav} instead."
            }
        }
    }
}

private fun Path.relocation(
    id: MultiplatformLibraryId,
    parser: DocumentBuilder,
): MultiplatformLibraryId? {
    val project =
        try {
            inputStream().use { parser.parse(it).documentElement }
        } catch (_: SAXException) {
            // Leave malformed POM diagnostics to Amper.
            null
        }
    return project?.child("distributionManagement")?.child("relocation")?.let { relocation ->
        fun coordinate(name: String, fallback: String): String =
            relocation
                .child(name)
                ?.textContent
                ?.trim()
                .orEmpty()
                .ifBlank { fallback }
                .replace("\${project.groupId}", id.groupId)
                .replace("\${project.artifactId}", id.artifactId)
                .replace("\${project.version}", id.version)
        MultiplatformLibraryId(
            coordinate("groupId", id.groupId),
            coordinate("artifactId", id.artifactId),
            coordinate("version", id.version),
        )
    }
}

private fun Element.child(name: String): Element? =
    (0 until childNodes.length)
        .mapNotNull { childNodes.item(it) as? Element }
        .firstOrNull { it.localName == name && it.namespaceURI == namespaceURI }
