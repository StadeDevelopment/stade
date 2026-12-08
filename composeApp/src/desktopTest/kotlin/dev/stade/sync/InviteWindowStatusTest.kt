package dev.stade.sync

import kotlinx.coroutines.CancellationException
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFailsWith
import kotlin.test.assertSame

class InviteWindowStatusTest {
    @Test
    fun providerResultControlsTheWindow() {
        assertEquals(InviteWindowStatus.Open, readInviteWindow({ true }) { throw it })
        assertEquals(InviteWindowStatus.Closed, readInviteWindow({ false }) { throw it })
    }

    @Test
    fun providerFailureIsUnavailableAndReported() {
        val failure = IllegalStateException()
        val reported = mutableListOf<Throwable>()
        val status = readInviteWindow({ throw failure }, reported::add)
        assertEquals(InviteWindowStatus.Unavailable, status)
        assertSame(failure, reported.single())
    }

    @Test
    fun cancellationPropagates() {
        val cancellation = CancellationException()
        val thrown = assertFailsWith<CancellationException> {
            readInviteWindow({ throw cancellation }) { error("Cancellation must propagate") }
        }
        assertSame(cancellation, thrown)
    }
}
