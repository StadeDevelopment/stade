package dev.stade

import dev.stade.db.DriverFactory
import dev.stade.db.StadeDb
import dev.stade.security.BackgroundLockPolicy
import dev.stade.security.Vault
import dev.stade.transport.TransportPlugin
import kotlinx.coroutines.runBlocking

class BootContext(
    val vault: Vault,
    val driverFactory: DriverFactory,
    val transportFactory: (StadeDb) -> List<TransportPlugin>,
    val onContainerCreated: (AppContainer) -> Unit = {},
    elapsedMillis: () -> Long = vault::nowMillis,
    private val onAccountErased: () -> Unit = {}
) {
    init {
        if (vault.wipeInterrupted()) {
            runCatching { dev.stade.security.clearBiometricUnlock() }
            forgetTraces()
            runCatching { vault.wipe() }
        }
    }

    private val lock = Any()
    private var active: AppContainer? = null

    private val backgroundLock = BackgroundLockPolicy(elapsedMillis) { vault.sessionTimeoutSeconds() }

    fun markUnlocked() = backgroundLock.unlocked()

    fun markLocked() = backgroundLock.locked()

    fun noteLeftForeground() {
        backgroundLock.enteredBackground()
    }

    fun enteredBackground(): BackgroundLockPolicy.Plan = backgroundLock.enteredBackground()

    fun checkBackgroundDeadline(generation: Long): BackgroundLockPolicy.Deadline = backgroundLock.checkDeadline(generation)

    fun allowExternalActivity(ttlMillis: Long = EXTERNAL_ACTIVITY_TTL_MILLIS) = backgroundLock.allowExternalActivity(ttlMillis)

    fun resolveUnlocked(): Boolean = backgroundLock.returnedToForeground()

    fun foregroundLockDue(): Boolean = backgroundLock.foregroundLockDue()

    fun backgroundLockDue(): Boolean = backgroundLock.backgroundLockDue()

    suspend fun lockDown() {
        val target = synchronized(lock) { active }
        finishLock(target)
    }

    internal suspend fun finishLock(target: AppContainer?) {
        synchronized(lock) {
            if (active !== target) return
            markLocked()
            target?.lockUserAccess()
        }
        try {
            target?.close()
        } finally {
            synchronized(lock) {
                if (active === target) {
                    runCatching { dev.stade.media.clearMediaCaches() }
                    if (target == null || target.databaseReleaseOutcome == dev.stade.db.SessionReleaseOutcome.RELEASED) {
                        vault.flushAndClose()
                    } else {
                        vault.clearSessionKeys()
                    }
                }
            }
        }
    }

    fun lockDownBlocking() {
        runBlocking { lockDown() }
    }

    suspend fun eraseAccount(container: AppContainer? = null) {
        val erased = container ?: activeContainer()
        erased?.drafts?.discard()
        runCatching { vault.destroyKeys() }
        runCatching { dev.stade.security.clearBiometricUnlock() }
        erased?.let { runCatching { it.close() } }
        markLocked()
        synchronized(lock) { active }?.forgetPendingIntents()
        container?.forgetPendingIntents()
        onAccountErased()
        forgetTraces()
        runCatching { vault.wipe() }
    }

    fun activeContainer(): AppContainer? =
        synchronized(lock) { active?.takeIf { !it.isClosed } }

    fun buildContainer(): AppContainer = synchronized(lock) {
        active?.takeIf { !it.isClosed }?.let { return it }
        val retired = active
        if (retired != null && retired.databaseReleaseOutcome != dev.stade.db.SessionReleaseOutcome.RELEASED) {
            vault.clearSessionKeys()
            markLocked()
            throw dev.stade.db.DatabaseSessionClosedException()
        }
        val container = AppContainer(driverFactory, vault, transportFactory)
        if (retired != null) carryPendingIntents(retired, container)
        active = container
        onContainerCreated(container)
        container
    }

    private fun carryPendingIntents(from: AppContainer, to: AppContainer) {
        from.pendingInvite.value?.let { to.pendingInvite.value = it }
        from.pendingOpenChat.value?.let { to.pendingOpenChat.value = it }
        from.pendingOpenStadium.value?.let { to.pendingOpenStadium.value = it }
        from.pendingOpenGroup.value?.let { to.pendingOpenGroup.value = it }
        if (from.pendingGoHome.value) to.pendingGoHome.value = true
        if (from.pendingStickerImport.value.isNotEmpty()) {
            to.pendingStickerImport.value = from.pendingStickerImport.value
        }
    }
}

const val EXTERNAL_ACTIVITY_TTL_MILLIS = 120_000L
