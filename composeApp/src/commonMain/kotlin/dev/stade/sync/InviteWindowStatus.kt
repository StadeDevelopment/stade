package dev.stade.sync

import dev.stade.runCancellable

internal enum class InviteWindowStatus {
    Open,
    Closed,
    Unavailable
}

internal fun readInviteWindow(
    provider: () -> Boolean,
    onFailure: (Throwable) -> Unit
): InviteWindowStatus = runCancellable(provider).fold(
    onSuccess = { if (it) InviteWindowStatus.Open else InviteWindowStatus.Closed },
    onFailure = {
        onFailure(it)
        InviteWindowStatus.Unavailable
    }
)
