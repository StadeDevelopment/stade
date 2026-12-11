package dev.stade.audio

import java.io.ByteArrayOutputStream

object AudioFormat {
    const val SAMPLE_RATE = 16000
    const val CHANNELS = 1
    const val FRAME_MS = 20
    const val FRAME_SAMPLES = SAMPLE_RATE * FRAME_MS / 1000
}

object OpusCodec {
    private const val MAX_FRAME_BYTES = 1275
    private const val MAX_PACKET_BYTES = 1 + MAX_FRAME_BYTES
    private const val LENGTH_PREFIX_BYTES = 2
    private const val MAX_STREAM_PACKETS = 2 * MAX_VOICE_DURATION_MS / AudioFormat.FRAME_MS
    private val nativeLock = Any()
    @Volatile private var nativeLoaded = false

    private fun ensureNative() {
        if (nativeLoaded) return
        synchronized(nativeLock) {
            if (!nativeLoaded) {
                loadOpusNative()
                nativeLoaded = true
            }
        }
    }

    fun isAvailable(): Boolean = runCatching { ensureNative() }.isSuccess

    fun encode(pcm: ShortArray, bitrate: Int = 20_000): ByteArray {
        ensureNative()
        val frame = AudioFormat.FRAME_SAMPLES
        val handle = OpusNative.encoderOpen(bitrate)
        check(handle != 0L) { "Opus encoder could not be created" }
        try {
            val out = ByteArrayOutputStream()
            val packet = ByteArray(MAX_PACKET_BYTES)
            val chunk = ShortArray(frame)
            var offset = 0
            while (offset < pcm.size) {
                val count = minOf(frame, pcm.size - offset)
                System.arraycopy(pcm, offset, chunk, 0, count)
                if (count < frame) java.util.Arrays.fill(chunk, count, frame, 0)
                val length = OpusNative.encodeFrame(handle, chunk, 0, packet)
                check(length in 1..MAX_PACKET_BYTES) { "Opus encoding failed with status $length" }
                out.write((length ushr 8) and 0xFF)
                out.write(length and 0xFF)
                out.write(packet, 0, length)
                offset += frame
            }
            return out.toByteArray()
        } finally {
            OpusNative.encoderClose(handle)
        }
    }

    fun decode(opusStream: ByteArray): ShortArray {
        val frame = AudioFormat.FRAME_SAMPLES
        var packetCount = 0
        var scan = 0
        while (scan + LENGTH_PREFIX_BYTES <= opusStream.size) {
            val length = packetLength(opusStream, scan)
            require(length in 1..MAX_PACKET_BYTES) { "Invalid Opus packet length $length" }
            if (scan + LENGTH_PREFIX_BYTES + length > opusStream.size) break
            scan += LENGTH_PREFIX_BYTES + length
            packetCount++
            require(packetCount <= MAX_STREAM_PACKETS) { "Opus stream is longer than the voice message limit" }
        }
        ensureNative()
        val handle = OpusNative.decoderOpen()
        check(handle != 0L) { "Opus decoder could not be created" }
        try {
            val out = ShortArray(packetCount * frame)
            val pcm = ShortArray(frame)
            var offset = 0
            for (index in 0 until packetCount) {
                val length = packetLength(opusStream, offset)
                offset += LENGTH_PREFIX_BYTES
                val decoded = OpusNative.decodePacket(handle, opusStream, offset, length, pcm)
                check(decoded == frame) { "Opus decoding failed with status $decoded" }
                System.arraycopy(pcm, 0, out, index * frame, frame)
                offset += length
            }
            return out
        } finally {
            OpusNative.decoderClose(handle)
        }
    }

    private fun packetLength(stream: ByteArray, offset: Int): Int =
        ((stream[offset].toInt() and 0xFF) shl 8) or (stream[offset + 1].toInt() and 0xFF)
}
