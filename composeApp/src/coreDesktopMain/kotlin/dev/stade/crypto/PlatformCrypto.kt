package dev.stade.crypto

import dev.stade.core.CompatibilityDigest.BLAKE2B256
import dev.stade.core.PackagedCoreNative
import dev.stade.core.compatibilityChacha20Poly1305Open
import dev.stade.core.compatibilityChacha20Poly1305Seal
import dev.stade.core.compatibilityHkdf
import dev.stade.core.compatibilityX25519Agree

private class CoreDesktopCrypto : CryptoApi by JvmCrypto() {
    init { PackagedCoreNative.loaded }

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

actual fun platformCrypto(): CryptoApi = CoreDesktopCrypto()
