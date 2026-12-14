package dev.stade.sync

import dev.stade.transport.Connection

internal const val PARTIAL_FRAME_LIMIT_MS = 10 * 60_000L

internal class RemoteLiveness(private val nowMs: () -> Long) {
    @Volatile private var lastAuthenticatedAt = nowMs()

    fun authenticatedRecordReceived() {
        lastAuthenticatedAt = nowMs()
    }

    fun quietForMs(connection: Connection): Long {
        val now = nowMs()
        val frameStartedAt = connection.inboundFrameStartedAtMs
        val frameProgressAt = connection.inboundFrameProgressAtMs
        val partialFrameCounts = frameStartedAt > 0L &&
            frameProgressAt >= frameStartedAt &&
            now - frameStartedAt <= PARTIAL_FRAME_LIMIT_MS
        val lastSign = if (partialFrameCounts) maxOf(lastAuthenticatedAt, frameProgressAt) else lastAuthenticatedAt
        return now - lastSign
    }
}
