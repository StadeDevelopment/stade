package dev.stade.security

import com.sun.jna.Platform
import java.nio.file.Files
import kotlin.test.Test
import kotlin.test.assertContentEquals
import kotlin.test.assertFails

class WindowsVaultBindingTest {
    @Test
    fun actualDpapiBindingSurvivesReopenAndIsUnavailableAfterWipe() {
        org.junit.Assume.assumeTrue(Platform.isWindows())
        val directory = Files.createTempDirectory("synthetic-dpapi-vault")
        try {
            val first = WindowsVaultKeyBinding(directory)
            val input = ByteArray(32) { 17 }
            assertFails { first.bind(input, provision = false) }
            val expected = first.bind(input, provision = true)
            val second = WindowsVaultKeyBinding(directory)
            assertContentEquals(expected, second.bind(input, provision = false))
            second.wipe()
            assertFails { first.bind(input, provision = false) }
        } finally {
            directory.toFile().deleteRecursively()
        }
    }
}
