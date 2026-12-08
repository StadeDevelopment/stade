package dev.stade.security

import com.sun.jna.Platform
import dev.stade.core.PackagedCoreNative
import dev.stade.core.PlatformKeyPurpose
import dev.stade.core.deletePlatformBindingKey
import dev.stade.core.platformBindingKey
import java.nio.file.Path

internal fun pilotPlatformBindingKeySource(directory: Path, purpose: PlatformBindingPurpose): PlatformBindingKeySource? =
    when {
        Platform.isMac() -> CoreKeychainBindingKeySource(
            when (purpose) {
                PlatformBindingPurpose.VAULT -> PlatformKeyPurpose.STADE_VAULT_BINDING
                PlatformBindingPurpose.ONION -> PlatformKeyPurpose.STADE_ONION_PROTECTION
            },
        )
        Platform.isLinux() -> linuxSecretServiceExecutable()?.let { SecretServiceBindingKeySource(directory, purpose, it) }
        else -> null
    }

private class CoreKeychainBindingKeySource(private val purpose: PlatformKeyPurpose) : PlatformBindingKeySource {
    init {
        PackagedCoreNative.loaded
    }

    override fun load(provision: Boolean): ByteArray = platformBindingKey(purpose, provision)

    override fun delete() = deletePlatformBindingKey(purpose)
}
