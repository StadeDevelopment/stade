package dev.stade.transport

import dev.stade.crypto.Encoding
import dev.stade.crypto.platformCrypto
import kotlinx.datetime.Clock

const val NODE_ID_ROTATION_MS = 6L * 60 * 60 * 1000

class RotatingNodeId(
    private val seed: String,
    private val rotationMs: Long = NODE_ID_ROTATION_MS,
    private val nowMs: () -> Long = { Clock.System.now().toEpochMilliseconds() },
    private val digest: (String) -> String = ::defaultDigest
) {
    private var epoch = -1L
    private var value = ""

    fun current(): String = synchronized(this) {
        val slot = nowMs() / rotationMs
        if (slot != epoch) {
            epoch = slot
            value = digest("$seed|$slot").take(32)
        }
        value
    }
}

private val nodeIdCrypto by lazy { platformCrypto() }

private fun defaultDigest(input: String): String =
    Encoding.toHex(nodeIdCrypto.hash("stade-lan-node:$input".encodeToByteArray()))
