package dev.stade.transport.tor

import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import java.security.KeyStore
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec

internal class AndroidOnionKeyProtection : OnionKeyProtection {
    override fun seal(plaintext: ByteArray): ByteArray {
        val cipher = Cipher.getInstance(TRANSFORMATION)
        cipher.init(Cipher.ENCRYPT_MODE, key(provision = true))
        check(cipher.iv.size == NONCE_LENGTH)
        cipher.updateAAD(AAD)
        return cipher.iv + cipher.doFinal(plaintext)
    }

    override fun open(record: ByteArray): ByteArray {
        check(record.size > NONCE_LENGTH + TAG_BITS / 8) { "Invalid Tor onion key record" }
        val cipher = Cipher.getInstance(TRANSFORMATION)
        cipher.init(Cipher.DECRYPT_MODE, key(provision = false), GCMParameterSpec(TAG_BITS, record, 0, NONCE_LENGTH))
        cipher.updateAAD(AAD)
        return cipher.doFinal(record, NONCE_LENGTH, record.size - NONCE_LENGTH)
    }

    private fun key(provision: Boolean): SecretKey {
        val store = KeyStore.getInstance(PROVIDER).apply { load(null) }
        val stored = store.getKey(ALIAS, null)
        if (stored is SecretKey) return stored
        check(stored == null && provision) { "Tor onion key protection unavailable" }
        return KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, PROVIDER).apply {
            init(KeyGenParameterSpec.Builder(ALIAS, KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT)
                .setKeySize(256)
                .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
                .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
                .build())
        }.generateKey()
    }

    private companion object {
        const val PROVIDER = "AndroidKeyStore"
        const val TRANSFORMATION = "AES/GCM/NoPadding"
        const val ALIAS = "dev.stade.tor.onion.v1"
        const val NONCE_LENGTH = 12
        const val TAG_BITS = 128
        val AAD = ALIAS.toByteArray(Charsets.US_ASCII)
    }
}
