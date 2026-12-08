package dev.stade.crypto

import dev.stade.core.CompatibilityDigest.BLAKE2B256
import dev.stade.core.LegacyJvmKeyFormat
import dev.stade.core.Blake2b256Stream
import dev.stade.core.blake2b256
import dev.stade.core.legacyJvmGenerate
import dev.stade.core.legacyJvmEd25519Sign
import dev.stade.core.legacyJvmEd25519Verify
import dev.stade.core.legacyJvmMlDsa65Sign
import dev.stade.core.legacyJvmMlDsa65Verify
import dev.stade.core.legacyJvmMlKem768Decapsulate
import dev.stade.core.compatibilityMlKem768Encapsulate
import dev.stade.core.compatibilityChacha20Poly1305Open
import dev.stade.core.compatibilityChacha20Poly1305Seal
import dev.stade.core.compatibilityHkdf
import dev.stade.core.compatibilityX25519Agree

private const val CORE_SINGLE_CALL_LIMIT = 1024 * 1024

internal class CoreProductCrypto(load: () -> Unit) : CryptoApi by JvmCrypto() {
    init { load() }

    override fun hash(data: ByteArray): ByteArray {
        if (data.size <= CORE_SINGLE_CALL_LIMIT) return blake2b256(data)
        return Blake2b256Stream().use { stream ->
            var offset = 0
            while (offset < data.size) {
                val end = minOf(data.size, offset + CORE_SINGLE_CALL_LIMIT)
                stream.update(data.copyOfRange(offset, end))
                offset = end
            }
            stream.digestAndReset()
        }
    }

    override fun generateSigningKeyPair(): KeyPair =
        legacyJvmGenerate(LegacyJvmKeyFormat.ED25519_SEED).let { KeyPair(it.publicKey, it.privateKey) }

    override fun generateAgreementKeyPair(): KeyPair =
        legacyJvmGenerate(LegacyJvmKeyFormat.X25519_SCALAR).let { KeyPair(it.publicKey, it.privateKey) }

    override fun sign(privateKey: ByteArray, data: ByteArray): ByteArray =
        legacyJvmEd25519Sign(privateKey, data)

    override fun verify(publicKey: ByteArray, data: ByteArray, signature: ByteArray): Boolean =
        legacyJvmEd25519Verify(publicKey, data, signature)

    override fun hkdf(secret: ByteArray, salt: ByteArray, info: ByteArray, length: Int): ByteArray {
        require(length in 0..8160)
        return compatibilityHkdf(BLAKE2B256, secret, salt, info, length.toUShort())
    }

    override fun aeadSeal(key: ByteArray, nonce: ByteArray, plaintext: ByteArray, associatedData: ByteArray): ByteArray =
        compatibilityChacha20Poly1305Seal(key, nonce, plaintext, associatedData)

    override fun aeadOpen(key: ByteArray, nonce: ByteArray, ciphertext: ByteArray, associatedData: ByteArray): ByteArray? {
        if (key.size != 32 || nonce.size != 12) return null
        return compatibilityChacha20Poly1305Open(key, nonce, ciphertext, associatedData)
    }

    override fun keyAgreement(privateKey: ByteArray, peerPublicKey: ByteArray): ByteArray =
        compatibilityX25519Agree(privateKey, peerPublicKey)
}

internal class CoreProductPq(load: () -> Unit) : PqCrypto {
    init { load() }

    override fun generateMlKemKeyPair(): KeyPair =
        legacyJvmGenerate(LegacyJvmKeyFormat.ML_KEM768_EXPANDED).let { KeyPair(it.publicKey, it.privateKey) }

    override fun generateMlDsaKeyPair(): KeyPair =
        legacyJvmGenerate(LegacyJvmKeyFormat.ML_DSA65_EXPANDED).let { KeyPair(it.publicKey, it.privateKey) }

    override fun mlkemEncapsulate(peerPublicKey: ByteArray): KemResult =
        compatibilityMlKem768Encapsulate(peerPublicKey).let { KemResult(it.ciphertext, it.sharedSecret) }

    override fun mlkemDecapsulate(privateKey: ByteArray, ciphertext: ByteArray): ByteArray =
        legacyJvmMlKem768Decapsulate(privateKey, ciphertext)

    override fun signMlDsa(privateKey: ByteArray, publicKey: ByteArray, data: ByteArray): ByteArray =
        legacyJvmMlDsa65Sign(privateKey, publicKey, data)

    override fun verifyMlDsa(publicKey: ByteArray, data: ByteArray, signature: ByteArray): Boolean =
        legacyJvmMlDsa65Verify(publicKey, data, signature)
}
