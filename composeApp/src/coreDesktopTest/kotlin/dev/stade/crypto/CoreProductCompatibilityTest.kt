package dev.stade.crypto

import kotlin.test.Test
import kotlin.test.assertContentEquals
import kotlin.test.assertFails
import kotlin.test.assertNull

class CoreProductCompatibilityTest {
    @Test
    fun productProfilePreservesExistingTranscriptAndCiphertext() {
        val current = platformCrypto()
        val legacy = JvmCrypto()
        val secret = ByteArray(32) { it.toByte() }
        val salt = "synthetic salt".encodeToByteArray()
        val context = "synthetic existing context".encodeToByteArray()
        val nonce = ByteArray(12) { 19 }
        for (selectedSalt in listOf(byteArrayOf(), salt)) {
            assertContentEquals(legacy.hkdf(secret, selectedSalt, context, 96),
                current.hkdf(secret, selectedSalt, context, 96))
        }
        val wire = legacy.aeadSeal(secret, nonce, salt, context)
        assertContentEquals(wire, current.aeadSeal(secret, nonce, salt, context))
        assertContentEquals(salt, current.aeadOpen(secret, nonce, wire, context))
        assertNull(current.aeadOpen(secret, nonce, wire, byteArrayOf()))
        val first = legacy.generateAgreementKeyPair()
        val second = legacy.generateAgreementKeyPair()
        assertContentEquals(legacy.keyAgreement(first.privateKey, second.publicKey),
            current.keyAgreement(first.privateKey, second.publicKey))
        assertFails { current.keyAgreement(first.privateKey, ByteArray(32)) }
    }
}
