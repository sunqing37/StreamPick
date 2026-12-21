package app.streampick

import android.content.ContentValues
import android.content.Context
import android.os.Environment
import android.provider.MediaStore
import androidx.compose.ui.geometry.Rect
import androidx.media3.common.MediaItem
import androidx.media3.common.MimeTypes
import androidx.media3.effect.GlEffect
import androidx.media3.transformer.Composition
import androidx.media3.transformer.EditedMediaItem
import androidx.media3.transformer.Effects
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
    val result = CompletableDeferred<ExportResult>()
    val transformer = Transformer.Builder(context)
        .setVideoMimeType(MimeTypes.VIDEO_H264)
        .addListener(object : Transformer.Listener {
            override fun onCompleted(composition: Composition, exportResult: ExportResult) {
                result.complete(exportResult)
            }

            override fun onError(composition: Composition, exportResult: ExportResult, exception: ExportException) {
                result.completeExceptionally(exception)
            }
        }).build()
    val file = File.createTempFile("watermark-", ".mp4", context.cacheDir)
    try {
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
        progress(100)
        publishCopy(context, library, entry, file)
    } finally {
        file.delete()
    }
}

private suspend fun publishCopy(context: Context, library: Library, entry: Entry, file: File) =
    withContext(Dispatchers.IO) {
        val resolver = context.contentResolver
        val name = entry.source.filename.substringBeforeLast('.').take(40) + "_去水印.mp4"
        val values = ContentValues().apply {
            put(MediaStore.MediaColumns.DISPLAY_NAME, name)
            put(MediaStore.MediaColumns.MIME_TYPE, MimeTypes.VIDEO_MP4)
            put(MediaStore.MediaColumns.RELATIVE_PATH, Environment.DIRECTORY_DOWNLOADS + "/StreamPick")
            put(MediaStore.MediaColumns.IS_PENDING, 1)
        }
        val uri = checkNotNull(resolver.insert(MediaStore.Downloads.EXTERNAL_CONTENT_URI, values))
        try {
            checkNotNull(resolver.openOutputStream(uri)).use { output ->
                file.inputStream().use { input ->
                    val buffer = ByteArray(128 * 1024)
                    while (true) {
                        ensureActive()
                        val count = input.read(buffer)
                        if (count < 0) break
                        output.write(buffer, 0, count)
                    }
                }
            }
            ensureActive()
            values.clear()
            values.put(MediaStore.MediaColumns.IS_PENDING, 0)
            check(resolver.update(uri, values, null, null) == 1)
            val source = Source(uri.toString(), MimeTypes.VIDEO_MP4, file.length(), displayTitle = name.removeSuffix(".mp4"))
            library.addCopy(Entry(source, state = "已完成", output = uri.toString(), downloaded = file.length()))
        } catch (e: Exception) {
            runCatching { resolver.delete(uri, null, null) }
            throw e
        }
    }
