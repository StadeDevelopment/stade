package dev.stade

import dev.stade.security.BackgroundLockPolicy
import java.awt.Desktop
import java.awt.EventQueue
import java.awt.desktop.SystemEventListener
import java.awt.desktop.SystemSleepEvent
import java.awt.desktop.SystemSleepListener
import java.awt.desktop.UserSessionEvent
import java.awt.desktop.UserSessionListener

class DesktopBackgroundLock(
    private val enteredBackground: () -> BackgroundLockPolicy.Plan,
    private val backgroundLockDue: () -> Boolean,
    private val foregroundLockDue: () -> Boolean,
    private val lockNow: () -> Unit,
    private val setForeground: (Boolean) -> Unit
) {
    private var hidden = false
    private var asleep = false
    private var sessionActive = true
    private var inBackground = false

    @Synchronized fun hidden() {
        hidden = true
        update()
    }

    @Synchronized fun shown() {
        hidden = false
        update()
    }

    @Synchronized fun systemSleep() {
        asleep = true
        update()
    }

    @Synchronized fun systemWake() {
        asleep = false
        update()
    }

    @Synchronized fun sessionDeactivated() {
        sessionActive = false
        update()
    }

    @Synchronized fun sessionActivated() {
        sessionActive = true
        update()
    }

    @Synchronized fun tick() {
        if (inBackground && backgroundLockDue()) lockNow()
    }

    private fun update() {
        val background = hidden || asleep || !sessionActive
        if (background == inBackground) return
        inBackground = background
        if (background) {
            val plan = enteredBackground()
            setForeground(false)
            if (plan == BackgroundLockPolicy.Plan.LockNow) lockNow()
        } else {
            if (foregroundLockDue()) lockNow()
            setForeground(true)
        }
    }

    fun installSystemListeners(): AutoCloseable {
        val installed = mutableListOf<SystemEventListener>()
        runCatching {
            if (!Desktop.isDesktopSupported()) return@runCatching
            val desktop = Desktop.getDesktop()
            if (desktop.isSupported(Desktop.Action.APP_EVENT_SYSTEM_SLEEP)) {
                val sleep = object : SystemSleepListener {
                    override fun systemAboutToSleep(event: SystemSleepEvent) = onEdt { systemSleep() }
                    override fun systemAwoke(event: SystemSleepEvent) = onEdt { systemWake() }
                }
                desktop.addAppEventListener(sleep)
                installed.add(sleep)
            }
            if (desktop.isSupported(Desktop.Action.APP_EVENT_USER_SESSION)) {
                val session = object : UserSessionListener {
                    override fun userSessionDeactivated(event: UserSessionEvent) = onEdt { sessionDeactivated() }
                    override fun userSessionActivated(event: UserSessionEvent) = onEdt { sessionActivated() }
                }
                desktop.addAppEventListener(session)
                installed.add(session)
            }
        }
        return AutoCloseable {
            installed.forEach { listener -> runCatching { Desktop.getDesktop().removeAppEventListener(listener) } }
        }
    }

    private fun onEdt(action: () -> Unit) {
        if (EventQueue.isDispatchThread()) action() else EventQueue.invokeLater(action)
    }
}
