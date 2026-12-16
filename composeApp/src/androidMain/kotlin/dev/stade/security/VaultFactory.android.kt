package dev.stade.security

import android.content.Context
import dev.stade.backup.StadeBackup
import java.io.File

actual class VaultFactory(private val context: Context) {
    actual fun create(): Vault {
        val dbsDir = context.getDatabasePath("stade.db").parentFile
            ?: File(context.filesDir, "databases")
        if (!dbsDir.exists()) dbsDir.mkdirs()
        val vault = FileVault(dbsDir, AndroidVaultKeyBinding())
        StadeBackup.recoverInterruptedRestore(StadeBackup.targetsFor(vault))
        return vault
    }
}

