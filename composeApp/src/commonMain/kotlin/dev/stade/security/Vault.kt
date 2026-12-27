package dev.stade.security

interface Vault {
    fun isInitialized(): Boolean
    fun isUnlocked(): Boolean
    fun isPinProvisioningAvailable(): Boolean = true
    fun setup(password: String)
    fun unlock(password: String): UnlockOutcome
    fun verifyPassword(candidate: String): UnlockOutcome
    fun tryAutoUnlock(): Boolean
    fun changePassword(currentPassword: String, newPassword: String): Boolean
    fun hasDuressPin(): Boolean
    fun setDuressPin(pin: String)
    fun isDuressPin(candidate: String): Boolean
    fun clearDuressPin()
    fun consumeRemovedDuressPin(): Boolean = false
    fun flushAndKeep()
    fun <T> withFlushLock(block: () -> T): T
    fun clearSessionKeys()
    fun flushAndClose()
    fun destroyKeys()
    fun wipe()
    fun wipeInterrupted(): Boolean = false
    fun preparePortableBackup(pin: String): PortableVaultBackup? = null
    fun metaPath(): String
    fun databasePath(): String
    fun databaseKey(): String?
    fun hasLegacyEncryptedDatabase(): Boolean
    fun isScrambleKeypadEnabled(): Boolean
    fun setScrambleKeypadEnabled(enabled: Boolean)
    fun sessionTimeoutSeconds(): Int
    fun setSessionTimeoutSeconds(value: Int)
    fun isScreenshotBlockingEnabled(): Boolean
    fun setScreenshotBlockingEnabled(enabled: Boolean)
    fun failedAttempts(): Int
    fun lockoutUntilMillis(): Long
    fun nowMillis(): Long
}

class PortableVaultBackup(val metadata: ByteArray, val sourceDigest: ByteArray)

class DuressPinMatchesMainPinException : IllegalArgumentException("the duress PIN matches the main PIN")

sealed interface UnlockOutcome {
    data object Success : UnlockOutcome
    data object NotInitialized : UnlockOutcome
    data class Wrong(val remainingBeforeLockout: Int) : UnlockOutcome
    data class LockedOut(val untilMillis: Long) : UnlockOutcome
    data class Error(val message: String) : UnlockOutcome
}

object SessionTimeout {
    const val IMMEDIATE: Int = 0
    const val NEVER: Int = -1
    val OPTIONS: List<Int> = listOf(IMMEDIATE, 30, 60, 5 * 60, 15 * 60, 60 * 60, NEVER)
}

