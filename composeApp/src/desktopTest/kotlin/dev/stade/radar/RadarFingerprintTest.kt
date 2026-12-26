package dev.stade.radar

import dev.stade.crypto.platformCrypto
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertNotEquals
import kotlin.test.assertTrue

class RadarFingerprintTest {
    private val hash = platformCrypto()::hash
    private val key = ByteArray(32) { it.toByte() }
    private val other = ByteArray(32) { (it + 1).toByte() }

    @Test
    fun theBroadcastFingerprintChangesWithEverySlot() {
        val seen = (0L until 20L).map { rotatingRadarFingerprint(hash, key, it) }
        assertEquals(seen.size, seen.toSet().size)
        assertFalse(radarFingerprint(hash, key) in seen)
        assertEquals(8, seen.first().length)
    }

    @Test
    fun theSameSlotGivesTheSameFingerprint() {
        val slot = radarFingerprintSlot(RADAR_FP_ROTATION_MS * 7)
        assertEquals(slot, radarFingerprintSlot(RADAR_FP_ROTATION_MS * 8 - 1))
        assertNotEquals(slot, radarFingerprintSlot(RADAR_FP_ROTATION_MS * 8))
        assertEquals(rotatingRadarFingerprint(hash, key, slot), rotatingRadarFingerprint(hash, key, slot))
    }

    @Test
    fun aContactIsRecognisedOnReleasedAndCurrentVersionsAndWithClockSkew() {
        val known = radarFingerprintsOf(hash, key, 100L)
        assertTrue(radarFingerprint(hash, key) in known)
        listOf(99L, 100L, 101L).forEach { assertTrue(rotatingRadarFingerprint(hash, key, it) in known) }
        assertFalse(rotatingRadarFingerprint(hash, key, 103L) in known)
        assertFalse(rotatingRadarFingerprint(hash, other, 100L) in known)
    }
}
