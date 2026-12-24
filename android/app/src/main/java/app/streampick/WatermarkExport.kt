package app.streampick

import android.content.ContentValues
import android.content.Context
import android.net.Uri
import android.os.Environment
import android.provider.DocumentsContract
import android.provider.MediaStore
import androidx.compose.ui.geometry.Rect
import androidx.media3.common.MediaItem
import androidx.media3.common.MimeTypes
import androidx.media3.common.audio.SonicAudioProcessor
import androidx.media3.common.util.Clock
import androidx.media3.datasource.cache.CacheDataSource
import androidx.media3.effect.GlEffect
import androidx.media3.exoplayer.source.DefaultMediaSourceFactory
import androidx.media3.transformer.Composition
import androidx.media3.transformer.DefaultDecoderFactory
import androidx.media3.transformer.EditedMediaItem
import androidx.media3.transformer.Effects
import androidx.media3.transformer.ExoPlayerAssetLoader
import androidx.media3.transformer.ExportException
import androidx.media3.transformer.ExportResult
import androidx.media3.transformer.ProgressHolder
import androidx.media3.transformer.Transformer
import java.io.File
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.delay
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.withContext

internal suspend fun exportWatermarkCopy(
    context: Context, library: Library, entry: Entry, regions: List<Rect>,
    endMs: Long?, progress: (Int) -> Unit
) {
    val item = MediaItem.Builder().setUri(entry.output)
    if (endMs != null) item.setClippingConfiguration(
        MediaItem.ClippingConfiguration.Builder().setEndPositionMs(endMs).build())
    val effect = GlEffect { _, hdr -> WatermarkShader(hdr, regions) }
    val input = EditedMediaItem.Builder(item.build())
        .setEffects(Effects(emptyList(), listOf(effect))).build()
    transform(context, library, entry, input, VideoFormat.MP4, "_去水印.mp4", null, progress)
}

internal enum class VideoFormat(val label: String) {
    MP4("MP4"), WEBM("WebM"), ORIGINAL("原格式")
}

internal suspend fun exportVideo(
    context: Context, library: Library, entry: Entry, format: VideoFormat,
    tree: Uri?, progress: (Int) -> Unit
) {
    if (format == VideoFormat.ORIGINAL) {
        require(!entry.source.stream)
        publishCopy(context, library, entry, null, entry.source.filename, entry.source.mime, tree)
        return
    }
    val item = if (entry.source.stream) entry.request().toMediaItem() else MediaItem.fromUri(entry.output)
    val input = EditedMediaItem.Builder(item)
    if (format == VideoFormat.WEBM) {
        // Opus encoders commonly reject the 44.1 kHz audio used in MP4 files.
        val resample = SonicAudioProcessor().apply { setOutputSampleRateHz(48_000) }
        input.setEffects(Effects(listOf(resample), emptyList()))
    }
    transform(context, library, entry, input.build(), format, "_副本.${format.label.lowercase()}", tree, progress)
}

private suspend fun transform(
    context: Context, library: Library, entry: Entry, input: EditedMediaItem,
    format: VideoFormat, suffix: String, tree: Uri?, progress: (Int) -> Unit
) {
    val builder = Transformer.Builder(context)
    val mime = if (format == VideoFormat.WEBM) {
        builder.setMuxerFactory(WebmMuxer.Factory).setPortraitEncodingEnabled(true)
            .setVideoMimeType(checkNotNull(WebmMuxer.Factory.videoMime)).setAudioMimeType(MimeTypes.AUDIO_OPUS)
        MimeTypes.VIDEO_WEBM
    } else {
        builder.setVideoMimeType(MimeTypes.VIDEO_H264).setAudioMimeType(MimeTypes.AUDIO_AAC)
        MimeTypes.VIDEO_MP4
    }
    val file = File.createTempFile("export-", suffix, context.cacheDir)
    try {
        val cache = if (entry.source.stream) entry.cache(context) else null
        try {
            if (cache != null) {
                val offline = CacheDataSource.Factory().setCache(cache)
                    .setUpstreamDataSourceFactory(null).setCacheWriteDataSinkFactory(null)
                builder.setAssetLoaderFactory(ExoPlayerAssetLoader.Factory(
                    context, DefaultDecoderFactory.Builder(context).build(), Clock.DEFAULT,
                    DefaultMediaSourceFactory(offline)))
            }
            render(builder, input, file, progress)
        } finally {
            cache?.release()
        }
        progress(100)
        val name = entry.source.filename.substringBeforeLast('.').take(40) + suffix
        publishCopy(context, library, entry, file, name, mime, tree)
    } finally {
        file.delete()
    }
}

private suspend fun render(
    builder: Transformer.Builder, input: EditedMediaItem, file: File, progress: (Int) -> Unit
) {
    val result = CompletableDeferred<ExportResult>()
    val transformer = builder
        .addListener(object : Transformer.Listener {
            override fun onCompleted(composition: Composition, exportResult: ExportResult) {
                result.complete(exportResult)
            }

            override fun onError(composition: Composition, exportResult: ExportResult, exception: ExportException) {
                result.completeExceptionally(exception)
            }
        }).build()
    try {
        transformer.start(input, file.absolutePath)
        val holder = ProgressHolder()
        while (!result.isCompleted) {
            if (transformer.getProgress(holder) == Transformer.PROGRESS_STATE_AVAILABLE) {
                progress(holder.progress.coerceIn(0, 99))
            }
            delay(250)
        }
        check(result.await().videoFrameCount > 0 && file.length() > 0)
    } finally {
        if (!result.isCompleted) transformer.cancel()
    }
}

private suspend fun publishCopy(
    context: Context, library: Library, entry: Entry, file: File?,
    name: String, mime: String, tree: Uri?
) = withContext(Dispatchers.IO) {
    val resolver = context.contentResolver
    val values = ContentValues().apply {
        put(MediaStore.MediaColumns.DISPLAY_NAME, name)
        put(MediaStore.MediaColumns.MIME_TYPE, mime)
        put(MediaStore.MediaColumns.RELATIVE_PATH, Environment.DIRECTORY_DOWNLOADS + "/StreamPick")
        put(MediaStore.MediaColumns.IS_PENDING, 1)
    }
    val uri = if (tree == null) {
        checkNotNull(resolver.insert(MediaStore.Downloads.EXTERNAL_CONTENT_URI, values))
    } else {
        val parent = DocumentsContract.buildDocumentUriUsingTree(tree, DocumentsContract.getTreeDocumentId(tree))
        checkNotNull(DocumentsContract.createDocument(resolver, parent, mime, name))
    }
    check(uri.toString() != entry.output)
    try {
        val sourceStream = file?.inputStream() ?: checkNotNull(resolver.openInputStream(Uri.parse(entry.output)))
        var written = 0L
        sourceStream.use { input ->
            checkNotNull(resolver.openOutputStream(uri)).use { output ->
                val buffer = ByteArray(128 * 1024)
                while (true) {
                    ensureActive()
                    val count = input.read(buffer)
                    if (count < 0) break
                    output.write(buffer, 0, count)
                    written += count
                }
            }
        }
        ensureActive()
        check(written > 0 && written == (file?.length() ?: entry.downloaded))
        if (tree == null) {
            values.clear()
            values.put(MediaStore.MediaColumns.IS_PENDING, 0)
            check(resolver.update(uri, values, null, null) == 1)
            val source = Source(uri.toString(), mime, written, displayTitle = name.substringBeforeLast('.'))
            library.addCopy(Entry(source, state = "已完成", output = uri.toString(), downloaded = written),
                original = entry.takeIf { it.converting })
        }
    } catch (e: Exception) {
        runCatching {
            if (tree == null) resolver.delete(uri, null, null)
            else DocumentsContract.deleteDocument(resolver, uri)
        }
        throw e
    }
}
