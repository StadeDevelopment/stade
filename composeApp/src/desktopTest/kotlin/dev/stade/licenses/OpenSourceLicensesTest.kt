package dev.stade.licenses

import dev.stade.APP_VERSION
import java.io.File
import java.security.MessageDigest
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFailsWith
import kotlin.test.assertTrue

class OpenSourceLicensesTest {
    private val bundle = File("src/androidMain/composeResources/files/licenses")
    private val digest = "a".repeat(64)

    private fun inventoryJson(product: String = "stade", components: Int = 1, texts: String = "\"$digest\"") =
        """{"schema":1,"product":"$product","components":$components,"entries":[{"name":"n","coordinate":"g:a:1","license":"MIT","texts":[$texts]}]}"""

    @Test
    fun parsesAValidInventory() {
        val inventory = OpenSourceLicenses.parseInventory(inventoryJson().encodeToByteArray())
        assertEquals(1, inventory.entries.size)
        assertEquals(listOf(digest), inventory.entries.single().texts)
    }

    @Test
    fun rejectsAnInventoryForAnotherProduct() {
        assertFailsWith<IllegalArgumentException> {
            OpenSourceLicenses.parseInventory(inventoryJson(product = "other").encodeToByteArray())
        }
    }

    @Test
    fun rejectsAComponentCountMismatch() {
        assertFailsWith<IllegalArgumentException> {
            OpenSourceLicenses.parseInventory(inventoryJson(components = 2).encodeToByteArray())
        }
    }

    @Test
    fun rejectsTextReferencesThatAreNotDigests() {
        assertFailsWith<IllegalArgumentException> {
            OpenSourceLicenses.parseInventory(inventoryJson(texts = "\"../../index\"").encodeToByteArray())
        }
        assertFailsWith<IllegalArgumentException> { OpenSourceLicenses.textPath("../secret") }
    }

    @Test
    fun packagedInventoryReferencesOnlyPresentUnmodifiedTexts() {
        val inventory = OpenSourceLicenses.parseInventory(File(bundle, "index.json").readBytes())
        val referenced = inventory.entries.flatMap { it.texts }.toSet()
        val present = File(bundle, "texts").listFiles().orEmpty().associate { it.name.removeSuffix(".txt") to it.readBytes() }
        assertEquals(referenced, present.keys)
        present.forEach { (name, bytes) ->
            val actual = MessageDigest.getInstance("SHA-256").digest(bytes).joinToString("") { "%02x".format(it) }
            assertEquals(name, actual)
        }
        assertTrue(inventory.entries.any { it.name == "Stade Core" && it.license == "GPL-3.0" })
    }

    @Test
    fun packagedInventoryNamesTheShippedProductVersion() {
        val inventory = OpenSourceLicenses.parseInventory(File(bundle, "index.json").readBytes())
        val product = inventory.entries.filter { it.name == "Stade" }
        assertEquals(listOf("stade $APP_VERSION"), product.map { it.coordinate })
        assertTrue(inventory.entries.any { it.name == "Stade Core" && it.coordinate == "stade-core 824034e47f7a1c3993df8bed11c21a822aa5b980" })
    }
}
