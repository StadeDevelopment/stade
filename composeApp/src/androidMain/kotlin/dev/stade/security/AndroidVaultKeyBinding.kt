package dev.stade.security

import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import java.security.KeyStore
import javax.crypto.KeyGenerator
import javax.crypto.Mac
import javax.crypto.SecretKey

internal class AndroidVaultKeyBinding : VaultKeyBinding {
    override fun bind(input: ByteArray, provision: Boolean): ByteArray = synchronized(keyLock) {
        val store = KeyStore.getInstance("AndroidKeyStore").apply { load(null) }
        val existing = store.getKey(ALIAS, null)
        val key = when {
            existing is SecretKey -> existing
            existing != null || !provision -> error("Device vault key unavailable")
            else -> KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_HMAC_SHA256, "AndroidKeyStore").apply {
                init(KeyGenParameterSpec.Builder(ALIAS, KeyProperties.PURPOSE_SIGN)
                    .setKeySize(256)
                    .setDigests(KeyProperties.DIGEST_SHA256)
                    .build())
            }.generateKey()
        }
        Mac.getInstance("HmacSHA256").apply { init(key) }.doFinal(input)
    }

    private companion object {
        const val ALIAS = "dev.stade.vault.kek.v3"
        val keyLock = Any()
    }
}
