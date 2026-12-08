package dev.stade.transport.tor

import com.sun.jna.Platform
import java.nio.file.Files
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFails
import kotlin.test.assertFalse

class WindowsOnionMigrationTest {
    @Test
    fun actualDpapiPreservesSyntheticOnionIdentity() {
        org.junit.Assume.assumeTrue(Platform.isWindows())
        val directory = Files.createTempDirectory("synthetic-dpapi-onion")
        try {
            val path = directory.resolve("onion.key")
            val key = "ED25519-V3:" + "B".repeat(86) + "=="
            OnionKeyFile(path).create(key)
            val provider = checkNotNull(desktopOnionKeyProtection())
            assertEquals(key, OnionKeyFile(path, provider).read())
            assertFalse(path.toFile().readText() == key)
            assertEquals(key, OnionKeyFile(path, provider).read())
            assertFails { OnionKeyFile(path).read() }
        } finally {
            directory.toFile().deleteRecursively()
        }
    }
}
