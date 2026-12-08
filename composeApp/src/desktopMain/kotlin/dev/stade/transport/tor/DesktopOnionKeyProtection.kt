package dev.stade.transport.tor

import com.sun.jna.Platform
import com.sun.jna.platform.win32.Crypt32Util
import com.sun.jna.platform.win32.WinCrypt
import dev.stade.security.PlatformBindingPurpose
import dev.stade.security.pilotPlatformBindingKeySource
import java.io.File

internal fun desktopOnionKeyProtection(): OnionKeyProtection? =
    if (Platform.isWindows()) {
        WindowsOnionKeyProtection
    } else {
        val directory = File(System.getProperty("user.home"), ".stade").toPath()
        pilotPlatformBindingKeySource(directory, PlatformBindingPurpose.ONION)?.let {
            PlatformKeyOnionProtection(it, "dev.stade.tor.onion.platform.v1".encodeToByteArray())
        }
    }

private object WindowsOnionKeyProtection : OnionKeyProtection {
    private val purpose = "dev.stade.tor.onion.dpapi.v1".encodeToByteArray()

    override fun seal(plaintext: ByteArray): ByteArray =
        Crypt32Util.cryptProtectData(plaintext, purpose, WinCrypt.CRYPTPROTECT_UI_FORBIDDEN, null, null)

    override fun open(record: ByteArray): ByteArray =
        Crypt32Util.cryptUnprotectData(record, purpose, WinCrypt.CRYPTPROTECT_UI_FORBIDDEN, null)
}
