package dev.stade.sync

import dev.stade.transport.Connection
import kotlin.test.Test
import kotlin.test.assertEquals

private class ProgressOnlyConnection : Connection {
    var started = 0L
    var progress = 0L
    var anyDirection = 0L
    override val remoteAddress: String = "tor://synthetic.onion:5901"
    override val lastProgressAtMs: Long get() = anyDirection
    override val inboundFrameStartedAtMs: Long get() = started
    override val inboundFrameProgressAtMs: Long get() = progress
    override suspend fun send(frame: ByteArray) = Unit
    override suspend fun receive(): ByteArray? = null
    override suspend fun close() = Unit
}

class RemoteLivenessTest {
    private var now = 1_000L
    private val connection = ProgressOnlyConnection()
    private val liveness = RemoteLiveness { now }

    @Test
    fun localWriteProgressNeverCountsAsRemoteLife() {
        now += 90_000
        connection.anyDirection = now
        assertEquals(90_000, liveness.quietForMs(connection))
    }

    @Test
    fun anAuthenticatedRecordResetsTheQuietTime() {
        now += 50_000
        liveness.authenticatedRecordReceived()
        now += 5_000
        assertEquals(5_000, liveness.quietForMs(connection))
    }

    @Test
    fun inboundProgressOnAFrameInFlightCountsWithinTheLimit() {
        connection.started = now + 10_000
        now += 9 * 60_000
        connection.progress = now - 2_000
        assertEquals(2_000, liveness.quietForMs(connection))
    }

    @Test
    fun aFrameInFlightBeyondTheLimitStopsCounting() {
        connection.started = now
        now += PARTIAL_FRAME_LIMIT_MS + 1
        connection.progress = now
        assertEquals(PARTIAL_FRAME_LIMIT_MS + 1, liveness.quietForMs(connection))
    }

    @Test
    fun progressWithoutAFrameInFlightIsIgnored() {
        connection.started = 0L
        now += 70_000
        connection.progress = now
        assertEquals(70_000, liveness.quietForMs(connection))
    }
}
