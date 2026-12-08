package dev.stade.transport.tor

import dev.stade.security.PlatformBindingKeySource
import java.security.SecureRandom
import javax.crypto.Cipher
import javax.crypto.spec.GCMParameterSpec
import javax.crypto.spec.SecretKeySpec

internal class PlatformKeyOnionProtection(
    private val source: PlatformBindingKeySource,
    private val purpose: ByteArray,
) : OnionKeyProtection {
    override fun seal(plaintext: ByteArray): ByteArray {
        val key = source.load(provision = true)
        try {
            check(key.size == KEY_LEN) { "Platform onion binding is invalid" }
            val nonce = ByteArray(NONCE_LEN).also { random.nextBytes(it) }
            val cipher = Cipher.getInstance("AES/GCM/NoPadding")
            cipher.init(Cipher.ENCRYPT_MODE, SecretKeySpec(key, "AES"), GCMParameterSpec(TAG_BITS, nonce))
            cipher.updateAAD(purpose)
            return byteArrayOf(VERSION) + nonce + cipher.doFinal(plaintext)
        } finally {
            key.fill(0)
        }
    }

    override fun open(record: ByteArray): ByteArray {
        check(record.size > 1 + NONCE_LEN + TAG_BITS / 8 && record[0] == VERSION) { "Platform onion record is invalid" }
        val key = source.load(provision = false)
        try {
            check(key.size == KEY_LEN) { "Platform onion binding is invalid" }
            val cipher = Cipher.getInstance("AES/GCM/NoPadding")
            cipher.init(
                Cipher.DECRYPT_MODE,
                SecretKeySpec(key, "AES"),
                GCMParameterSpec(TAG_BITS, record, 1, NONCE_LEN),
            )
            cipher.updateAAD(purpose)
            return cipher.doFinal(record, 1 + NONCE_LEN, record.size - 1 - NONCE_LEN)
        } finally {
            key.fill(0)
        }
    }

    private companion object {
        const val VERSION: Byte = 1
        const val KEY_LEN = 32
        const val NONCE_LEN = 12
        const val TAG_BITS = 128
        val random = SecureRandom()
    }
}
