package dev.stade.contact

import app.cash.sqldelight.driver.jdbc.sqlite.JdbcSqliteDriver
import dev.stade.crypto.platformCrypto
import dev.stade.crypto.platformPq
import dev.stade.db.StadeDb
import dev.stade.identity.IdentityManager
import kotlinx.coroutines.test.runTest
import kotlin.test.Test
import kotlin.test.assertContentEquals
import kotlin.test.assertEquals
import kotlin.test.assertFailsWith
import kotlin.test.assertNotNull
import kotlin.test.assertNull
import kotlin.test.assertTrue

class ContactReplacementTest {
    @Test
    fun replacementKeepsContactMetadataAndRejectsStaleWrites() = runTest {
        val driver = JdbcSqliteDriver(JdbcSqliteDriver.IN_MEMORY)
        try {
            StadeDb.Schema.create(driver)
            driver.execute(null, "PRAGMA foreign_keys = ON", 0)
            val db = StadeDb(driver)
            val crypto = platformCrypto()
            val identities = IdentityManager(db, crypto, platformPq())
            val owner = identities.create("local")
            val peer = identities.create("peer")
            val contacts = ContactManager(db, crypto)
            val originalKey = ByteArray(32) { 1 }
            val replacementKey = ByteArray(32) { 2 }
            val original = contacts.addFromHandshake(
                owner, "saved name", peer.publicSigningKey, peer.publicHandshakeKey,
                peer.publicMlKemKey, peer.publicMlDsaKey, originalKey, true
            )
            contacts.verify(original.id)
            contacts.setMuted(original.id, true)
            contacts.saveRatchet(original.id, byteArrayOf(1))
            val replaced = contacts.addFromHandshake(
                owner, "network name", peer.publicSigningKey, peer.publicHandshakeKey,
                peer.publicMlKemKey, peer.publicMlDsaKey, replacementKey, false,
                replacing = original
            )
            assertEquals("saved name", replaced.nickname)
            assertTrue(replaced.verified)
            assertTrue(replaced.muted)
            assertContentEquals(replacementKey, replaced.rootKey)
            assertNull(replaced.ratchetState)

            assertFailsWith<IllegalStateException> {
                contacts.addFromHandshake(
                    owner, "network name", peer.publicSigningKey, peer.publicHandshakeKey,
                    peer.publicMlKemKey, peer.publicMlDsaKey, originalKey, true,
                    replacing = original
                )
            }
            assertContentEquals(replacementKey, assertNotNull(contacts.get(original.id)).rootKey)
        } finally {
            driver.close()
        }
    }
}
