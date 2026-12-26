package dev.stade.transport

import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertNotEquals
import kotlin.test.assertTrue

private class FakeClock(var now: Long = 0L)

class RotatingNodeIdTest {

    private fun rotating(seed: String, clock: FakeClock) =
        RotatingNodeId(seed, rotationMs = 1_000L, nowMs = { clock.now })

    @Test
    fun theSameSlotKeepsTheSameIdSoPeersStayReachable() {
        val clock = FakeClock()
        val id = rotating("seed", clock)
        val first = id.current()
        clock.now += 999L

        assertEquals(first, id.current(), "the id must be stable inside a rotation window")
    }

    @Test
    fun theIdChangesOnceTheWindowPasses() {
        val clock = FakeClock()
        val id = rotating("seed", clock)
        val first = id.current()
        clock.now += 1_000L

        assertNotEquals(
            first,
            id.current(),
            "a permanent broadcast id lets anyone link the same device across networks"
        )
    }

    @Test
    fun twoDevicesNeverShareAnId() {
        val clock = FakeClock()
        assertNotEquals(rotating("device-a", clock).current(), rotating("device-b", clock).current())
    }

    @Test
    fun theIdIsOpaqueAndDoesNotLeakTheSeed() {
        val clock = FakeClock()
        val value = rotating("STADE-AAAA-BBBB-CCCC", clock).current()

        assertTrue(value.isNotEmpty())
        assertTrue(value.length <= 32)
        assertTrue(
            !value.contains("STADE", ignoreCase = true),
            "the broadcast id must not carry the identity it was derived from"
        )
    }

    @Test
    fun theDefaultRotationIsNotEffectivelyPermanent() {
        assertTrue(
            NODE_ID_ROTATION_MS <= 24L * 60 * 60 * 1000,
            "rotating once a day at most keeps cross-network linkage short-lived"
        )
    }

    @Test
    fun oneBroadcastIdDoesNotRevealTheNextOne() {
        val clock = FakeClock(41_000L)
        val id = rotating("0123456789abcdef0123456789abcdef", clock)
        val heard = id.current()
        clock.now += 1_000L
        assertNotEquals(id.current(), predictNext(heard, "41", "42"), "a listener must not be able to follow the device across rotations")
    }

    private fun predictNext(heard: String, slot: String, nextSlot: String): String {
        var h1 = heard.take(16).toULong(16).toLong()
        var h2 = heard.drop(16).toULong(16).toLong()
        val undo1 = inverse(0x100000001b3L)
        val undo2 = inverse(0x5851f42d4c957f2dL)
        slot.encodeToByteArray().reversed().forEach { byte ->
            val b = byte.toLong() and 0xff
            h1 = (h1 * undo1) xor b
            h2 = (h2 - 0x14057b7ef767814fL) * undo2 - b
        }
        nextSlot.encodeToByteArray().forEach { byte ->
            val b = byte.toLong() and 0xff
            h1 = (h1 xor b) * 0x100000001b3L
            h2 = (h2 + b) * 0x5851f42d4c957f2dL + 0x14057b7ef767814fL
        }
        return h1.toULong().toString(16).padStart(16, '0') + h2.toULong().toString(16).padStart(16, '0')
    }

    private fun inverse(odd: Long): Long {
        var x = odd
        repeat(6) { x *= 2 - odd * x }
        return x
    }
}
