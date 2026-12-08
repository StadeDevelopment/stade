package dev.stade.security

import java.io.File
import com.sun.jna.Platform

actual class VaultFactory {
    actual fun create(): Vault {
        val home = System.getProperty("user.home")
        val dir = File(home, ".stade").apply { mkdirs() }
        val binding = if (Platform.isWindows()) {
            WindowsVaultKeyBinding(dir.toPath())
        } else {
            pilotPlatformBindingKeySource(dir.toPath(), PlatformBindingPurpose.VAULT)
                ?.let { PlatformKeyVaultBinding(dir.toPath(), it) }
        }
        return FileVault(dir, binding, requireDeviceBindingForNewPins = true)
    }
}
