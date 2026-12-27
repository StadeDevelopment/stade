package dev.stade.security

import java.nio.file.Files
import java.security.MessageDigest
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertTrue

class WrongPinWorkTest {
    @Test
    fun aWrongPinTakesTheSameWorkWithAndWithoutADuressPin() {
        val root = Files.createTempDirectory("stade-pin-work").toFile()
        try {
            var derivations = 0
            val vault = FileVault(root, { input, _ ->
                derivations++
                MessageDigest.getInstance("SHA-256").digest(input)
            })
            vault.setup("123456")
            fun work(candidate: String): Int {
                derivations = 0
                assertFalse(vault.isDuressPin(candidate))
                return derivations
            }
            val without = listOf(work("222222"), work("123456"))
            vault.setDuressPin("654321")
            val with = listOf(work("222222"), work("123456"))
            assertEquals(with, without)
            assertTrue(vault.isDuressPin("654321"))
        } finally {
            root.deleteRecursively()
        }
    }
}
