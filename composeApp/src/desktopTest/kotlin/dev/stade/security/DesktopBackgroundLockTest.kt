package dev.stade.security

import dev.stade.DesktopBackgroundLock
import dev.stade.transport.tor.SleepAwareElapsedClock
import java.util.concurrent.atomic.AtomicInteger
import java.util.concurrent.atomic.AtomicLong
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertTrue

class DesktopBackgroundLockTest {

    private val monotonicNanos = AtomicLong(10_000_000_000L)
    private val wallMillis = AtomicLong(1_700_000_000_000L)
    private val clock = SleepAwareElapsedClock({ monotonicNanos.get() }, { wallMillis.get() })
    private var timeout = 60
    private val policy = BackgroundLockPolicy(clock) { timeout }
    private val locks = AtomicInteger()
    private val foreground = mutableListOf<Boolean>()
    private val watcher = DesktopBackgroundLock(
        enteredBackground = { policy.enteredBackground() },
        backgroundLockDue = { policy.backgroundLockDue() },
        foregroundLockDue = { policy.foregroundLockDue() },
        lockNow = { locks.incrementAndGet() },
        setForeground = { foreground.add(it) }
    )

    private fun awake(seconds: Long) {
        monotonicNanos.addAndGet(seconds * 1_000_000_000L)
        wallMillis.addAndGet(seconds * 1000L)
    }

    @Test
    fun `hiding the window locks at once when the choice is immediate`() {
        timeout = SessionTimeout.IMMEDIATE
        policy.unlocked()
        watcher.hidden()
        assertEquals(1, locks.get())
        assertEquals(listOf(false), foreground)
    }

    @Test
    fun `a timed choice locks in the background once it has passed`() {
        listOf(30, 60, 5 * 60, 15 * 60, 60 * 60).forEach { choice ->
            timeout = choice
            policy.unlocked()
            locks.set(0)
            watcher.shown()
            watcher.hidden()
            awake(choice - 1L)
            watcher.tick()
            assertEquals(0, locks.get(), "early for $choice")
            awake(1)
            watcher.tick()
            assertEquals(1, locks.get(), "late for $choice")
            watcher.tick()
            assertEquals(1, locks.get())
        }
    }

    @Test
    fun `coming back before the timeout keeps the session`() {
        policy.unlocked()
        watcher.hidden()
        awake(30)
        watcher.shown()
        assertTrue(policy.returnedToForeground())
        awake(120)
        watcher.tick()
        assertEquals(0, locks.get())
    }

    @Test
    fun `never keeps the session through every event`() {
        timeout = SessionTimeout.NEVER
        policy.unlocked()
        watcher.hidden()
        watcher.systemSleep()
        wallMillis.addAndGet(48L * 60L * 60L * 1000L)
        watcher.systemWake()
        watcher.tick()
        watcher.shown()
        assertEquals(0, locks.get())
        assertTrue(policy.returnedToForeground())
    }

    @Test
    fun `system sleep and session lock count as background`() {
        timeout = SessionTimeout.IMMEDIATE
        policy.unlocked()
        watcher.systemSleep()
        assertEquals(1, locks.get())

        policy.unlocked()
        watcher.systemWake()
        watcher.sessionDeactivated()
        assertEquals(2, locks.get())
    }

    @Test
    fun `time asleep counts towards the timeout`() {
        timeout = 5 * 60
        policy.unlocked()
        watcher.systemSleep()
        wallMillis.addAndGet(10L * 60L * 1000L)
        watcher.systemWake()
        watcher.tick()
        assertEquals(1, locks.get())
    }

    @Test
    fun `setting the wall clock back does not delay the lock`() {
        timeout = 60
        policy.unlocked()
        watcher.hidden()
        wallMillis.addAndGet(-60L * 60L * 1000L)
        monotonicNanos.addAndGet(61L * 1_000_000_000L)
        watcher.tick()
        assertEquals(1, locks.get())
    }

    @Test
    fun `a minimised window stays background until every reason is gone`() {
        timeout = 60
        policy.unlocked()
        watcher.hidden()
        watcher.systemSleep()
        watcher.systemWake()
        assertEquals(listOf(false), foreground)
        watcher.shown()
        assertEquals(listOf(false, true), foreground)
    }

    @Test
    fun `nothing happens while the vault is locked`() {
        timeout = SessionTimeout.IMMEDIATE
        watcher.hidden()
        awake(3600)
        watcher.tick()
        assertEquals(0, locks.get())
        assertFalse(policy.isUnlocked())
    }
}
