package app.streampick

import android.media.MediaCodec
import android.media.MediaCodecList
import android.media.MediaMuxer
import androidx.media3.common.C
import androidx.media3.common.Format
import androidx.media3.common.Metadata
import androidx.media3.common.MimeTypes
import androidx.media3.common.util.MediaFormatUtil
import androidx.media3.muxer.MuxerException
import androidx.media3.transformer.Muxer
import com.google.common.collect.ImmutableList
import java.nio.ByteBuffer

// Transformer defaults to an MP4 muxer. Advertise only WebM-compatible tracks.
internal class WebmMuxer private constructor(path: String) : Muxer {
    private val muxer = MediaMuxer(path, MediaMuxer.OutputFormat.MUXER_OUTPUT_WEBM)
    private var started = false

    object Factory : Muxer.Factory {
        val videoMime: String? by lazy {
            runCatching {
                val encoders = MediaCodecList(MediaCodecList.REGULAR_CODECS).codecInfos
                    .filter { it.isEncoder }.flatMap { it.supportedTypes.toList() }
                if (MimeTypes.AUDIO_OPUS !in encoders) null
                else listOf(MimeTypes.VIDEO_VP9, MimeTypes.VIDEO_VP8).firstOrNull { it in encoders }
            }.getOrNull()
        }

        override fun create(path: String): Muxer = checked { WebmMuxer(path) }

        override fun getSupportedSampleMimeTypes(trackType: Int): ImmutableList<String> = when (trackType) {
            C.TRACK_TYPE_VIDEO -> ImmutableList.of(MimeTypes.VIDEO_VP9, MimeTypes.VIDEO_VP8)
            C.TRACK_TYPE_AUDIO -> ImmutableList.of(MimeTypes.AUDIO_OPUS)
            else -> ImmutableList.of()
        }
    }

    override fun addTrack(format: Format): Int = checked {
        muxer.addTrack(MediaFormatUtil.createMediaFormatFromFormat(format))
    }

    override fun addMetadataEntry(metadataEntry: Metadata.Entry) = Unit

    override fun writeSampleData(trackId: Int, data: ByteBuffer, bufferInfo: MediaCodec.BufferInfo) = checked {
        if (!started) {
            muxer.start()
            started = true
        }
        muxer.writeSampleData(trackId, data, bufferInfo)
    }

    override fun close(): Unit = checked {
        try {
            if (started) muxer.stop()
        } finally {
            muxer.release()
        }
    }
}

private inline fun <T> checked(block: () -> T): T = try {
    block()
} catch (e: Exception) {
    throw MuxerException("无法写入 WebM", e)
}
