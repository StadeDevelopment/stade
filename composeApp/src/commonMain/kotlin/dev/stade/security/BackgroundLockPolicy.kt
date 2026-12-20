package dev.stade.security

class BackgroundLockPolicy(
    private val elapsedMillis: () -> Long,
    private val timeoutSeconds: () -> Int
) {
    sealed interface Plan {
        data object None : Plan
        data object LockNow : Plan
        data class LockAt(val delayMillis: Long, val generation: Long) : Plan
    }

    sealed interface Deadline {
        data object Stale : Deadline
        data object Due : Deadline
        data class NotYet(val remainingMillis: Long) : Deadline
    }

    private class Exemption(val generation: Long, val untilMillis: Long)

    private var unlocked = false
    private var inBackground = false
    private var deadlineAt: Long? = null
    private var generation = 0L
    private var exemption: Exemption? = null

    @Synchronized fun unlocked() {
        unlocked = true
        resetBackground()
    }

    @Synchronized fun locked() {
        unlocked = false
        resetBackground()
    }

    @Synchronized fun isUnlocked(): Boolean = unlocked

    @Synchronized fun allowExternalActivity(ttlMillis: Long) {
        if (!unlocked || inBackground || ttlMillis <= 0) return
        exemption = Exemption(generation, elapsedMillis() + ttlMillis)
    }

    @Synchronized fun enteredBackground(): Plan {
        if (!unlocked || inBackground) return Plan.None
        val now = elapsedMillis()
        val granted = exemption?.takeIf { it.generation == generation && now < it.untilMillis }
        exemption = null
        inBackground = true
        generation++
        val timeout = timeoutSeconds()
        if (timeout == SessionTimeout.NEVER) {
            deadlineAt = null
            return Plan.None
        }
        val base = if (timeout == SessionTimeout.IMMEDIATE) 0L else timeout.toLong() * 1000L
        val delay = if (granted != null) maxOf(base, granted.untilMillis - now) else base
        if (delay <= 0L) {
            locked()
            return Plan.LockNow
        }
        deadlineAt = now + delay
        return Plan.LockAt(delay, generation)
    }

    @Synchronized fun checkDeadline(generation: Long): Deadline {
        val deadline = deadlineAt
        if (!unlocked || !inBackground || generation != this.generation || deadline == null) return Deadline.Stale
        val remaining = deadline - elapsedMillis()
        if (remaining > 0L) return Deadline.NotYet(remaining)
        locked()
        return Deadline.Due
    }

    @Synchronized fun returnedToForeground(): Boolean {
        if (!unlocked) return false
        if (!inBackground) return true
        val deadline = deadlineAt
        if (deadline != null && elapsedMillis() >= deadline) {
            locked()
            return false
        }
        resetBackground()
        return true
    }

    @Synchronized fun foregroundLockDue(): Boolean = unlocked && !returnedToForeground()

    @Synchronized fun backgroundLockDue(): Boolean {
        val deadline = deadlineAt
        if (!unlocked || !inBackground || deadline == null) return false
        if (elapsedMillis() < deadline) return false
        locked()
        return true
    }

    private fun resetBackground() {
        inBackground = false
        deadlineAt = null
        exemption = null
        generation++
    }
}
