package dev.stade

import android.app.Activity
import android.app.Application
import android.os.Bundle
import dev.stade.crypto.Encoding
import kotlinx.coroutines.launch
import dev.stade.db.DriverFactory
import dev.stade.db.StadeDb
import dev.stade.security.BackgroundLockPolicy
import dev.stade.security.Vault
import dev.stade.security.VaultFactory
import dev.stade.transport.LanTransport
import dev.stade.transport.TorTransport
import dev.stade.transport.TransportSettings
import dev.stade.transport.TransportType
import dev.stade.transport.tor.AndroidTorBinaryLoader
import dev.stade.transport.tor.AndroidOnionKeyProtection
import dev.stade.transport.tor.EmbeddedTorManager

class StadeApplication : Application() {
    lateinit var boot: BootContext
        private set

    val container: AppContainer?
        get() = activeContainer

    private var activeContainer: AppContainer? = null

    val containerFlow = kotlinx.coroutines.flow.MutableStateFlow<AppContainer?>(null)

    private var pendingChatAtBoot: String? = null
    private var pendingStadiumAtBoot: String? = null
    private var pendingGroupAtBoot: String? = null
    private var pendingGoHomeAtBoot: Boolean = false
    private var pendingInviteAtBoot: String? = null
    private var pendingStickersAtBoot: List<dev.stade.ui.PickedStickerFile> = emptyList()

    private fun forgetPendingIntents() {
        pendingChatAtBoot = null
        pendingStadiumAtBoot = null
        pendingGroupAtBoot = null
        pendingGoHomeAtBoot = false
        pendingInviteAtBoot = null
        pendingStickersAtBoot = emptyList()
    }

    fun handleOpenChatIntent(contactId: String) {
        val c = activeContainer
        if (c != null) c.pendingOpenChat.value = contactId else pendingChatAtBoot = contactId
    }

    fun handleOpenInviteIntent(inviteText: String) {
        val c = activeContainer
        if (c != null) c.pendingInvite.value = inviteText else pendingInviteAtBoot = inviteText
    }

    fun handleStickerFilesIntent(files: List<dev.stade.ui.PickedStickerFile>) {
        if (files.isEmpty()) return
        val c = activeContainer
        if (c != null) c.pendingStickerImport.value = files else pendingStickersAtBoot = files
    }

    fun handleOpenStadiumIntent(stadiumId: String) {
        val c = activeContainer
        if (c != null) c.pendingOpenStadium.value = stadiumId else pendingStadiumAtBoot = stadiumId
    }

    fun handleOpenGroupIntent(groupId: String) {
        val c = activeContainer
        if (c != null) c.pendingOpenGroup.value = groupId else pendingGroupAtBoot = groupId
    }

    fun handleGoHomeIntent() {
        val c = activeContainer
        if (c != null) c.pendingGoHome.value = true else pendingGoHomeAtBoot = true
    }

    lateinit var vault: Vault
        private set

    override fun onCreate() {
        super.onCreate()
        instance = this
        vault = VaultFactory(this).create()
        val driver = DriverFactory(this)
        val torAppRoot = java.io.File(filesDir, "stade")
        val alarms = getSystemService(android.app.AlarmManager::class.java)
        lateinit var deadlineCheck: android.app.AlarmManager.OnAlarmListener
        val embeddedTor = runCatching {
            EmbeddedTorManager(
                torAppRoot,
                layoutProvider = { AndroidTorBinaryLoader.prepare(this, torAppRoot) },
                onionKeyProtection = AndroidOnionKeyProtection(),
                elapsedMillis = android.os.SystemClock::elapsedRealtime,
                scheduleDeadlineCheck = { deadline ->
                    checkNotNull(alarms).set(android.app.AlarmManager.ELAPSED_REALTIME, deadline,
                        "StadeTorShutdown", deadlineCheck, android.os.Handler(mainLooper))
                }
            )
        }.getOrNull()
        deadlineCheck = android.app.AlarmManager.OnAlarmListener { embeddedTor?.checkLockDeadline() }
        boot = BootContext(
            vault = vault,
            elapsedMillis = android.os.SystemClock::elapsedRealtime,
            driverFactory = driver,
            onAccountErased = ::forgetPendingIntents,
            transportFactory = { db ->
                val nodeId = deriveNodeId(db)
                val settings = TransportSettings(db)
                listOf(
                    LanTransport(nodeId = nodeId),
                    TorTransport(
                        configProvider = { settings.get(TransportType.TOR).config },
                        embedded = embeddedTor
                    )
                )
            },
            onContainerCreated = { c ->
                activeContainer = c
                containerFlow.value = c
                pendingChatAtBoot?.let { c.pendingOpenChat.value = it }
                pendingChatAtBoot = null
                pendingStadiumAtBoot?.let { c.pendingOpenStadium.value = it }
                pendingStadiumAtBoot = null
                pendingGroupAtBoot?.let { c.pendingOpenGroup.value = it }
                pendingGroupAtBoot = null
                if (pendingGoHomeAtBoot) {
                    c.pendingGoHome.value = true
                    pendingGoHomeAtBoot = false
                }
                pendingInviteAtBoot?.let { c.pendingInvite.value = it }
                pendingInviteAtBoot = null
                if (pendingStickersAtBoot.isNotEmpty()) {
                    c.pendingStickerImport.value = pendingStickersAtBoot
                    pendingStickersAtBoot = emptyList()
                }
            }
        )
        var startedCount = 0
        var changingConfigurations = false
        registerActivityLifecycleCallbacks(object : ActivityLifecycleCallbacks {
            override fun onActivityStarted(activity: Activity) {
                embeddedTor?.checkLockDeadline()
                val returning = startedCount == 0 && !changingConfigurations
                changingConfigurations = false
                startedCount++
                if (returning && boot.foregroundLockDue()) lockInBackground()
                activeContainer?.isAppInForeground?.value = true
            }
            override fun onActivityStopped(activity: Activity) {
                if (--startedCount <= 0) {
                    startedCount = 0
                    if (activity.isChangingConfigurations) {
                        changingConfigurations = true
                        return
                    }
                    activeContainer?.isAppInForeground?.value = false
                    applyBackgroundPlan(boot.enteredBackground())
                }
            }
            override fun onActivityCreated(a: Activity, b: Bundle?) {}
            override fun onActivityResumed(a: Activity) {}
            override fun onActivityPaused(a: Activity) {}
            override fun onActivitySaveInstanceState(a: Activity, b: Bundle) {}
            override fun onActivityDestroyed(a: Activity) {}
        })
        Runtime.getRuntime().addShutdownHook(Thread {
            runCatching { kotlinx.coroutines.runBlocking { embeddedTor?.shutdown() } }
            runCatching { boot.lockDownBlocking() }
        })
    }

    private val backgroundLockScope = kotlinx.coroutines.CoroutineScope(kotlinx.coroutines.SupervisorJob() + kotlinx.coroutines.Dispatchers.IO)

    private fun lockInBackground() {
        boot.activeContainer()?.lockUserAccess()
        backgroundLockScope.launch { boot.lockDown() }
    }

    private fun applyBackgroundPlan(plan: BackgroundLockPolicy.Plan) {
        when (plan) {
            BackgroundLockPolicy.Plan.None -> Unit
            BackgroundLockPolicy.Plan.LockNow -> lockInBackground()
            is BackgroundLockPolicy.Plan.LockAt -> scheduleBackgroundLock(plan.generation, plan.delayMillis)
        }
    }

    private fun scheduleBackgroundLock(generation: Long, delayMillis: Long) {
        val alarms = getSystemService(android.app.AlarmManager::class.java) ?: return
        val listener = android.app.AlarmManager.OnAlarmListener {
            when (val deadline = boot.checkBackgroundDeadline(generation)) {
                BackgroundLockPolicy.Deadline.Due -> lockInBackground()
                is BackgroundLockPolicy.Deadline.NotYet -> scheduleBackgroundLock(generation, deadline.remainingMillis)
                BackgroundLockPolicy.Deadline.Stale -> Unit
            }
        }
        alarms.set(android.app.AlarmManager.ELAPSED_REALTIME, android.os.SystemClock.elapsedRealtime() + delayMillis,
            "StadeBackgroundLock", listener, android.os.Handler(mainLooper))
    }

    override fun onTerminate() {
        runCatching { boot.lockDownBlocking() }
        super.onTerminate()
    }

    private fun deriveNodeId(db: StadeDb): String {
        val key = "node.id"
        val existing = db.stadeDbQueries.getKv(key).executeAsOneOrNull()
        if (existing != null) return Encoding.toHex(existing)
        val rnd = ByteArray(16)
        java.security.SecureRandom().nextBytes(rnd)
        db.stadeDbQueries.putKv(key, rnd)
        return Encoding.toHex(rnd)
    }

    companion object {
        lateinit var instance: StadeApplication
            private set
    }
}
