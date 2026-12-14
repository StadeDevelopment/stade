package dev.stade.transport

import dev.stade.transport.tor.EmbeddedTorRuntime
import dev.stade.transport.tor.TorBridgeConfig
import dev.stade.transport.tor.TorReady
import dev.stade.transport.tor.TorStatus
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.async
import kotlinx.coroutines.awaitCancellation
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeout
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertNull
import kotlin.test.assertTrue

class TorLifecycleTest {
    private class FakeRuntime : EmbeddedTorRuntime {
        override val statusFlow = MutableStateFlow<TorStatus>(TorStatus.Idle)
        val entered = CompletableDeferred<Unit>()
        var suspendStart = true
        var stops = 0
        var deadline = 300_000L
        var releasedUntil: Long? = null

        override fun lockDeadline(): Long = deadline

        override suspend fun release(lease: dev.stade.transport.tor.TorLease, deadline: Long?) {
            if (deadline == null) shutdown() else {
                assertTrue(lease.retired)
                releasedUntil = deadline
            }
        }

        override suspend fun ensureReady(localPort: Int, bridges: TorBridgeConfig): TorReady {
            entered.complete(Unit)
            if (suspendStart) awaitCancellation()
            return TorReady("127.0.0.1", 9150, "synthetic.onion", 5901, localPort)
        }

        override suspend fun shutdown() {
            stops++
            statusFlow.value = TorStatus.Idle
        }

        override suspend fun republishOnion() = true
        override fun isAlive() = true
        override suspend fun invalidate() = Unit
    }

    @Test
    fun onlyLockUsesGraceAndRepeatedRequestsCannotExtendIt() = runBlocking {
        withTimeout(5_000) {
            val runtime = FakeRuntime()
            runtime.suspendStart = false
            val transport = TorTransport(embedded = runtime)
            transport.start {}
            transport.noteLock()
            runtime.deadline += 60_000
            transport.noteLock()
            transport.stopForLock()
            assertEquals(300_000L, runtime.releasedUntil)
            assertFalse(transport.info.value.running)
            assertNull(transport.selfAddress())
            assertNull(transport.socksProxyAddress())
            transport.start {}
            assertFalse(transport.info.value.running)
            assertEquals(0, runtime.stops)
        }
    }

    @Test
    fun stopCancelsStartupAndLateReadyCannotReviveTransport() = runBlocking {
        withTimeout(5_000) {
            val runtime = FakeRuntime()
            val transport = TorTransport(embedded = runtime)
            val start = async { transport.start {} }
            runtime.entered.await()
            transport.stop()
            start.join()
            assertTrue(start.isCancelled)
            assertEquals(1, runtime.stops)
            runtime.statusFlow.value = TorStatus.Ready("synthetic.onion")
            assertFalse(transport.refreshReachability())
            assertFalse(transport.info.value.running)
            assertNull(transport.selfAddress())

            runtime.suspendStart = false
            transport.start {}
            assertTrue(transport.info.value.running)
            transport.stop()
            assertFalse(transport.info.value.running)
            assertEquals(2, runtime.stops)
        }
    }
}
