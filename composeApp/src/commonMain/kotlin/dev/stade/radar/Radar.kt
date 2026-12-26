package dev.stade.radar

import androidx.compose.runtime.Composable
import dev.stade.crypto.Encoding

private const val RADAR_FP_BYTES = 4
private val RADAR_FP_DOMAIN = "stade-radar-fp:".encodeToByteArray()
private val RADAR_ROTATING_FP_DOMAIN = "stade-radar-fp-rotating:".encodeToByteArray()

const val RADAR_FP_ROTATION_MS = 15L * 60 * 1000

fun radarFingerprintSlot(nowMs: Long): Long = nowMs / RADAR_FP_ROTATION_MS

fun rotatingRadarFingerprint(hash: (ByteArray) -> ByteArray, signingPublicKey: ByteArray, slot: Long): String =
    Encoding.toHex(
        hash(RADAR_ROTATING_FP_DOMAIN + "$slot:".encodeToByteArray() + signingPublicKey).copyOfRange(0, RADAR_FP_BYTES)
    )

fun radarFingerprintsOf(hash: (ByteArray) -> ByteArray, signingPublicKey: ByteArray, slot: Long): Set<String> =
    setOf(radarFingerprint(hash, signingPublicKey)) +
        (slot - 1..slot + 1).map { rotatingRadarFingerprint(hash, signingPublicKey, it) }

fun radarFingerprint(hash: (ByteArray) -> ByteArray, signingPublicKey: ByteArray): String =
    Encoding.toHex(hash(RADAR_FP_DOMAIN + signingPublicKey).copyOfRange(0, RADAR_FP_BYTES))

data class RadarPeer(
    val id: String,
    val nickname: String,
    val fingerprint: String,
    val paletteIndex: Int?,
    val rssi: Int,
    val lastSeenAt: Long
)

enum class RadarStatus {
    Unsupported,
    PermissionRequired,
    BluetoothOff,
    Scanning
}

interface RadarSession {
    val status: RadarStatus
    val peers: List<RadarPeer>
    val discoverable: Boolean
    fun resolve()
    suspend fun fetchInvite(peer: RadarPeer, onProgress: (Float) -> Unit = {}): ByteArray?
}

expect val isRadarSupported: Boolean

@Composable
expect fun rememberRadarSession(
    nickname: String,
    fingerprint: String,
    paletteIndex: Int,
    active: Boolean,
    broadcasting: Boolean,
    inviteGate: RadarInviteGate
): RadarSession
