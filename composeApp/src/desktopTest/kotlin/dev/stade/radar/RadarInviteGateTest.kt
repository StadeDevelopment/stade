package dev.stade.radar

import kotlin.test.Test
import kotlin.test.assertContentEquals
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertNotNull
import kotlin.test.assertNull
import kotlin.test.assertTrue

class RadarInviteGateTest {
    private var now = 0L
    private val gate = RadarInviteGate { now }
    private val invite = byteArrayOf(1, 2, 3)

    private class Reader {
        var answers = 0
        var received: ByteArray? = null
        val answer: (ByteArray?) -> Unit = {
            answers++
            received = it
        }
    }

    private fun ask(device: String = "a") = Reader().also { gate.request(device, it.answer) }

    @Test
    fun nothingIsAnsweredUntilThePersonDecides() {
        val reader = ask()
        assertEquals(0, reader.answers)
        assertNotNull(gate.pending.value)
    }

    @Test
    fun approvingHandsTheInviteToThatReaderOnce() {
        val reader = ask()
        val id = assertNotNull(gate.pending.value)
        assertTrue(gate.approve(id, invite))
        assertContentEquals(invite, reader.received)
        assertNull(gate.pending.value)
        assertFalse(gate.approve(id, invite))
        assertEquals(1, reader.answers)
    }

    @Test
    fun refusingRevealsNothingAndKeepsPromptsAwayForAWhile() {
        val reader = ask()
        gate.refuse(assertNotNull(gate.pending.value))
        assertEquals(1, reader.answers)
        assertNull(reader.received)
        val eager = ask("b")
        assertEquals(1, eager.answers)
        assertNull(eager.received)
        assertNull(gate.pending.value, "a refused stranger must not be able to raise another prompt at once")
        now += RADAR_REFUSAL_PAUSE_MS
        assertEquals(0, ask("b").answers)
    }

    @Test
    fun onlyOneReaderCanWaitAtATime() {
        val first = ask("a")
        val second = ask("b")
        assertEquals(1, second.answers)
        assertNull(second.received)
        assertTrue(gate.approve(assertNotNull(gate.pending.value), invite))
        assertContentEquals(invite, first.received)
        assertNull(second.received)
    }

    @Test
    fun aLateApprovalSharesNothing() {
        val reader = ask()
        val id = assertNotNull(gate.pending.value)
        now += RADAR_CONSENT_TIMEOUT_MS
        assertFalse(gate.approve(id, invite))
        assertEquals(1, reader.answers)
        assertNull(reader.received)
    }

    @Test
    fun aReaderThatLeftIsForgottenAndCannotBeApproved() {
        val reader = ask("a")
        val id = assertNotNull(gate.pending.value)
        gate.disconnected("b")
        assertEquals(id, gate.pending.value)
        gate.disconnected("a")
        assertNull(gate.pending.value)
        assertFalse(gate.approve(id, invite))
        assertEquals(0, reader.answers)
    }

    @Test
    fun closingAnswersTheWaitingReaderWithNothing() {
        val reader = ask()
        gate.close()
        assertEquals(1, reader.answers)
        assertNull(reader.received)
        assertNull(gate.pending.value)
    }

    @Test
    fun theConsentWaitFitsInsideTheReadLimitOfReleasedDevices() {
        assertTrue(RADAR_CONSENT_TIMEOUT_MS < 30_000L)
    }
}
