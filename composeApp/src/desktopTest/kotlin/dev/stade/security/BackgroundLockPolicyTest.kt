package dev.stade.security

import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertIs
import kotlin.test.assertTrue

class BackgroundLockPolicyTest {

    private var now = 1_000_000L
    private var timeout = SessionTimeout.IMMEDIATE

    private fun policy() = BackgroundLockPolicy(elapsedMillis = { now }, timeoutSeconds = { timeout }).also { it.unlocked() }

    @Test
    fun immediateLocksWhenTheAppReallyLeavesTheForeground() {
        val policy = policy()
        assertEquals(BackgroundLockPolicy.Plan.LockNow, policy.enteredBackground())
        assertFalse(policy.isUnlocked())
        assertFalse(policy.returnedToForeground())
    }

    @Test
    fun aFastHomeAndBackRoundTripCannotSkipTheImmediateLock() {
        val policy = policy()
        policy.enteredBackground()
        now += 5
        assertFalse(policy.returnedToForeground())
        assertFalse(policy.isUnlocked())
    }

    @Test
    fun aDelayedLockCountsFromTheRealBackgroundTransition() {
        timeout = 60
        val policy = policy()
        val plan = assertIs<BackgroundLockPolicy.Plan.LockAt>(policy.enteredBackground())
        assertEquals(60_000L, plan.delayMillis)
        now += 59_999
        assertEquals(BackgroundLockPolicy.Deadline.NotYet(1), policy.checkDeadline(plan.generation))
        now += 1
        assertEquals(BackgroundLockPolicy.Deadline.Due, policy.checkDeadline(plan.generation))
        assertFalse(policy.isUnlocked())
    }

    @Test
    fun anExpiredDelayIsEnforcedOnReturnEvenIfTheTimerNeverRan() {
        timeout = 30
        val policy = policy()
        policy.enteredBackground()
        now += 30_000
        assertFalse(policy.returnedToForeground())
    }

    @Test
    fun returningBeforeTheDelayKeepsTheSessionAndRetiresTheTimer() {
        timeout = 60
        val policy = policy()
        val plan = assertIs<BackgroundLockPolicy.Plan.LockAt>(policy.enteredBackground())
        now += 10_000
        assertTrue(policy.returnedToForeground())
        now += 60_000
        assertEquals(BackgroundLockPolicy.Deadline.Stale, policy.checkDeadline(plan.generation))
        assertTrue(policy.isUnlocked())
    }

    @Test
    fun aStaleTimerFromAnEarlierBackgroundCannotLockALaterOne() {
        timeout = 60
        val policy = policy()
        val first = assertIs<BackgroundLockPolicy.Plan.LockAt>(policy.enteredBackground())
        now += 1_000
        assertTrue(policy.returnedToForeground())
        val second = assertIs<BackgroundLockPolicy.Plan.LockAt>(policy.enteredBackground())
        now += 59_500
        assertEquals(BackgroundLockPolicy.Deadline.Stale, policy.checkDeadline(first.generation))
        assertEquals(BackgroundLockPolicy.Deadline.NotYet(500), policy.checkDeadline(second.generation))
        assertTrue(policy.isUnlocked())
    }

    @Test
    fun neverKeepsItsMeaning() {
        timeout = SessionTimeout.NEVER
        val policy = policy()
        assertEquals(BackgroundLockPolicy.Plan.None, policy.enteredBackground())
        now += 24L * 60 * 60 * 1000
        assertTrue(policy.returnedToForeground())
    }

    @Test
    fun aSecondBackgroundSignalDoesNotRestartTheClock() {
        timeout = 60
        val policy = policy()
        policy.enteredBackground()
        now += 50_000
        assertEquals(BackgroundLockPolicy.Plan.None, policy.enteredBackground())
        now += 10_000
        assertFalse(policy.returnedToForeground())
    }

    @Test
    fun anAppStartedPickerGetsOneBoundedExemption() {
        val policy = policy()
        policy.allowExternalActivity(ttlMillis = 120_000)
        val plan = assertIs<BackgroundLockPolicy.Plan.LockAt>(policy.enteredBackground())
        assertEquals(120_000L, plan.delayMillis)
        now += 20_000
        assertTrue(policy.returnedToForeground())
        assertEquals(BackgroundLockPolicy.Plan.LockNow, policy.enteredBackground())
    }

    @Test
    fun aPickerThatNeverReturnsStillLocksAtItsLimit() {
        val policy = policy()
        policy.allowExternalActivity(ttlMillis = 120_000)
        val plan = assertIs<BackgroundLockPolicy.Plan.LockAt>(policy.enteredBackground())
        now += 120_000
        assertEquals(BackgroundLockPolicy.Deadline.Due, policy.checkDeadline(plan.generation))
        assertFalse(policy.returnedToForeground())
    }

    @Test
    fun anUnusedExemptionExpiresAndCannotBeBanked() {
        val policy = policy()
        policy.allowExternalActivity(ttlMillis = 120_000)
        now += 120_001
        assertEquals(BackgroundLockPolicy.Plan.LockNow, policy.enteredBackground())
    }

    @Test
    fun anExemptionNeverShortensALongerTimeout() {
        timeout = 15 * 60
        val policy = policy()
        policy.allowExternalActivity(ttlMillis = 120_000)
        val plan = assertIs<BackgroundLockPolicy.Plan.LockAt>(policy.enteredBackground())
        assertEquals(15L * 60 * 1000, plan.delayMillis)
    }

    @Test
    fun aLockedSessionIgnoresExemptionsAndBackgroundSignals() {
        val policy = BackgroundLockPolicy(elapsedMillis = { now }, timeoutSeconds = { timeout })
        policy.allowExternalActivity(ttlMillis = 120_000)
        assertEquals(BackgroundLockPolicy.Plan.None, policy.enteredBackground())
        assertFalse(policy.returnedToForeground())
        policy.unlocked()
        assertEquals(BackgroundLockPolicy.Plan.LockNow, policy.enteredBackground())
    }

    @Test
    fun aManualLockRetiresPendingTimers() {
        timeout = 60
        val policy = policy()
        val plan = assertIs<BackgroundLockPolicy.Plan.LockAt>(policy.enteredBackground())
        policy.locked()
        policy.unlocked()
        now += 60_000
        assertEquals(BackgroundLockPolicy.Deadline.Stale, policy.checkDeadline(plan.generation))
        assertTrue(policy.isUnlocked())
    }

    @Test
    fun onlyAnUnlockedSessionCanBeDueForAForegroundLock() {
        val idle = BackgroundLockPolicy(elapsedMillis = { now }, timeoutSeconds = { timeout })
        assertFalse(idle.foregroundLockDue())
        timeout = 30
        val policy = policy()
        policy.enteredBackground()
        now += 1_000
        assertFalse(policy.foregroundLockDue())
        assertTrue(policy.isUnlocked())
        policy.enteredBackground()
        now += 30_000
        assertTrue(policy.foregroundLockDue())
        assertFalse(policy.foregroundLockDue())
    }
}
