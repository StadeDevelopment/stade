package dev.stade.media

import android.content.Context
import android.media.MediaCodec
import android.media.MediaExtractor
import android.media.MediaFormat
import android.media.MediaMuxer
import android.net.Uri
import java.io.File
import java.nio.ByteBuffer

private const val SAMPLE_BUFFER_BYTES = 4 * 1024 * 1024

internal fun rebuiltVideo(context: Context, source: Uri): ByteArray? =
    rebuild(context, source, MediaMuxer.OutputFormat.MUXER_OUTPUT_MPEG_4)?.let(::withoutVideoMetadata)
        ?: rebuild(context, source, MediaMuxer.OutputFormat.MUXER_OUTPUT_WEBM)

private fun rebuild(context: Context, source: Uri, outputFormat: Int): ByteArray? = runCatching {
    val folder = File(context.cacheDir, "videos_inline").apply { mkdirs() }
    val target = File.createTempFile("rebuilt_", ".tmp", folder)
    val extractor = MediaExtractor()
    var muxer: MediaMuxer? = null
    try {
        extractor.setDataSource(context, source, null)
        val output = MediaMuxer(target.path, outputFormat).also { muxer = it }
        val tracks = mutableMapOf<Int, Int>()
        var hasPicture = false
        for (index in 0 until extractor.trackCount) {
            val format = extractor.getTrackFormat(index)
            val mime = format.getString(MediaFormat.KEY_MIME).orEmpty()
            val isPicture = mime.startsWith("video/")
            if (!isPicture && !mime.startsWith("audio/")) continue
            if (isPicture && format.containsKey(MediaFormat.KEY_ROTATION)) {
                output.setOrientationHint(format.getInteger(MediaFormat.KEY_ROTATION))
            }
            tracks[index] = output.addTrack(format)
            extractor.selectTrack(index)
            hasPicture = hasPicture || isPicture
        }
        check(hasPicture)
        output.start()
        copySamples(extractor, output, tracks)
        output.stop()
        target.readBytes()
    } finally {
        runCatching { muxer?.release() }
        extractor.release()
        target.delete()
    }
}.getOrNull()

private fun copySamples(extractor: MediaExtractor, output: MediaMuxer, tracks: Map<Int, Int>) {
    val buffer = ByteBuffer.allocate(SAMPLE_BUFFER_BYTES)
    val sample = MediaCodec.BufferInfo()
    while (true) {
        val size = extractor.readSampleData(buffer, 0)
        if (size < 0) return
        check(extractor.sampleFlags and MediaExtractor.SAMPLE_FLAG_ENCRYPTED == 0)
        val isKeyFrame = extractor.sampleFlags and MediaExtractor.SAMPLE_FLAG_SYNC != 0
        sample.set(0, size, extractor.sampleTime, if (isKeyFrame) MediaCodec.BUFFER_FLAG_KEY_FRAME else 0)
        output.writeSampleData(tracks.getValue(extractor.sampleTrackIndex), buffer, sample)
        extractor.advance()
    }
}
