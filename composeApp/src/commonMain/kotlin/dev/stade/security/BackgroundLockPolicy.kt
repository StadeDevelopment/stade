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

    private var unlocked = false
    private var leftAt = 0L

    @Synchronized fun unlocked() {
        unlocked = true
        leftAt = 0L
    }

    @Synchronized fun locked() {
        unlocked = false
        leftAt = 0L
    }

    @Synchronized fun isUnlocked(): Boolean = unlocked

    @Synchronized fun allowExternalActivity(ttlMillis: Long) {
    }

    @Synchronized fun enteredBackground(): Plan {
        if (unlocked && leftAt == 0L) leftAt = elapsedMillis()
        return Plan.None
    }

    @Synchronized fun checkDeadline(generation: Long): Deadline = Deadline.Stale

    @Synchronized fun returnedToForeground(): Boolean {
        if (!unlocked) return false
        val left = leftAt
        if (left == 0L) return true
        val timeout = timeoutSeconds()
        val expired = when (timeout) {
            SessionTimeout.NEVER -> false
            SessionTimeout.IMMEDIATE -> true
            else -> elapsedMillis() - left >= timeout.toLong() * 1000L
        }
        if (expired) {
            locked()
            return false
        }
        leftAt = 0L
        return true
    }
}
