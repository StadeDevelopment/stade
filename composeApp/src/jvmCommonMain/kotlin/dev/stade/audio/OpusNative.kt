package dev.stade.audio

internal expect fun loadOpusNative()

internal object OpusNative {
    @JvmStatic external fun encoderOpen(bitrate: Int): Long
    @JvmStatic external fun encodeFrame(handle: Long, pcm: ShortArray, offset: Int, packet: ByteArray): Int
    @JvmStatic external fun encoderClose(handle: Long)
    @JvmStatic external fun decoderOpen(): Long
    @JvmStatic external fun decodePacket(handle: Long, stream: ByteArray, offset: Int, length: Int, pcm: ShortArray): Int
    @JvmStatic external fun decoderClose(handle: Long)
}
