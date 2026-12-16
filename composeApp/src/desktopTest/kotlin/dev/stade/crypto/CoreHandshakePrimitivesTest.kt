package dev.stade.crypto

import kotlin.test.Test
import kotlin.test.assertTrue

class CoreHandshakePrimitivesTest {

    private val crypto = platformCrypto()
    private val pq = platformPq()

    private class Tally {
        private val failures = linkedMapOf<String, Int>()
        private val errors = linkedMapOf<String, String>()

        fun check(name: String, block: () -> Boolean) {
            val outcome = runCatching(block)
            if (outcome.getOrDefault(false)) return
            failures[name] = (failures[name] ?: 0) + 1
            outcome.exceptionOrNull()?.let { errors.putIfAbsent(name, "${it::class.simpleName}: ${it.message}") }
        }

        fun clean() = failures.isEmpty()

        override fun toString() = "failures $failures first errors $errors"
    }

    @Test
    fun everyHandshakePrimitiveSucceedsWithFreshKeysAcrossManyRounds() {
        val tally = Tally()
        repeat(ROUNDS) { round ->
            val message = crypto.randomBytes(64 + round)
            val signing = crypto.generateSigningKeyPair()
            tally.check("ed25519 sign and verify") {
                crypto.verify(signing.publicKey, message, crypto.sign(signing.privateKey, message))
            }
            tally.check("ed25519 rejects a changed message") {
                val changed = message.copyOf().also { it[0] = (it[0].toInt() xor 1).toByte() }
                !crypto.verify(signing.publicKey, changed, crypto.sign(signing.privateKey, message))
            }
            val dsa = pq.generateMlDsaKeyPair()
            tally.check("ml-dsa sign and verify") {
                pq.verifyMlDsa(dsa.publicKey, message, pq.signMlDsa(dsa.privateKey, dsa.publicKey, message))
            }
            val left = crypto.generateAgreementKeyPair()
            val right = crypto.generateAgreementKeyPair()
            tally.check("x25519 agreement is symmetric") {
                crypto.keyAgreement(left.privateKey, right.publicKey)
                    .contentEquals(crypto.keyAgreement(right.privateKey, left.publicKey))
            }
            val kem = pq.generateMlKemKeyPair()
            tally.check("ml-kem encapsulate and decapsulate") {
                val sealed = pq.mlkemEncapsulate(kem.publicKey)
                pq.mlkemDecapsulate(kem.privateKey, sealed.ciphertext).contentEquals(sealed.sharedSecret)
            }
            tally.check("hkdf is deterministic") {
                val secret = crypto.randomBytes(32)
                crypto.hkdf(secret, message, INFO, 32).contentEquals(crypto.hkdf(secret, message, INFO, 32))
            }
            tally.check("aead round trip") {
                val key = crypto.randomBytes(32)
                val nonce = crypto.randomBytes(NONCE_BYTES)
                crypto.aeadOpen(key, nonce, crypto.aeadSeal(key, nonce, message, INFO), INFO)?.contentEquals(message) == true
            }
        }
        assertTrue(tally.clean(), "core handshake primitives failed over $ROUNDS rounds: $tally")
    }

    private companion object {
        const val ROUNDS = 64
        const val NONCE_BYTES = 12
        val INFO = "stade-handshake-primitives".encodeToByteArray()
    }
}
