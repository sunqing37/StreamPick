package app.streampick

import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.ContentValues
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.media.MediaExtractor
import android.media.MediaFormat
import android.net.Uri
import android.os.Environment
import android.os.SystemClock
import android.provider.MediaStore
import androidx.core.app.NotificationCompat
import androidx.media3.common.MimeTypes
import androidx.media3.datasource.cache.CacheDataSource
import androidx.media3.datasource.cache.SimpleCache
import androidx.media3.exoplayer.offline.DefaultDownloaderFactory
import androidx.media3.exoplayer.offline.Downloader
import androidx.work.ForegroundInfo
import androidx.work.Worker
import androidx.work.WorkerParameters
import java.io.File
import java.io.FileOutputStream
import java.io.IOException
import java.net.HttpURLConnection
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.cancel
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.runBlocking

class TransferWorker(private val context: Context, params: WorkerParameters) : Worker(context, params) {
    private val library = Library(context)
    private lateinit var entry: Entry
    @Volatile private var downloader: Downloader? = null
    @Volatile private var activeHttp: HttpURLConnection? = null
    private var lastReport = 0L

    override fun onStopped() {
        downloader?.cancel()
        activeHttp?.disconnect()
    }

    override fun doWork(): Result {
        val key = inputData.getString("id") ?: return Result.failure()
        // Replacing a worker doesn't wait for its file or cache handles to close.
        synchronized(locks[(key.hashCode() and Int.MAX_VALUE) % locks.size]) {
            entry = library.read(key) ?: return Result.success()
            if (entry.generation != id.toString() || isStopped) return Result.success()
            try {
                if (inputData.getBoolean("remove", false)) {
                    remove()
                    return Result.success()
                }
                if (entry.complete) return Result.success()
                if (entry.state == "正在取消转换") {
                    library.update(entry.copy(state = "已完成", progress = 100))
                    return Result.success()
                }
                if (entry.converting) {
                    convertDownload()
                } else {
                    report("下载中", entry.downloaded, entry.progress, force = true)
                    if (entry.source.stream) savePackage() else saveFile()
                }
                return Result.success()
            } catch (_: InterruptedException) {
                return Result.failure()
            } catch (e: Exception) {
                if (isStopped) return Result.failure()
                val retry = e is IOException && runAttemptCount < 3
                val reason = when (e) {
                    is IllegalStateException -> e.message?.takeIf { msg -> msg.any { it.code > 255 } }
                    else -> null
                } ?: "检查网络、可用空间和链接有效期后重试"
                runCatching { library.update(entry.copy(
                    state = if (retry) "等待重试" else "失败", error = reason
                )) }
                return if (retry) Result.retry() else Result.failure()
            }
        }
    }

    // Persist the original before converting, including the URI needed after a worker restart.
    private fun saved(output: String = "") {
        val original = entry.copy(state = "已完成", output = output, progress = 100)
        if (entry.source.mime != MimeTypes.VIDEO_MP4 && library.autoMp4) {
            library.startConversion(original)
        } else {
            library.update(original)
        }
    }

    private fun convertDownload() {
        try {
            notifyProgress(entry.state, entry.downloaded, -1, force = true)
            runBlocking(Dispatchers.Main) {
                val monitor = launch {
                    while (true) {
                        if (isStopped || library.read(entry.id) != entry) {
                            this@runBlocking.cancel()
                            break
                        }
                        delay(250)
                    }
                }
                try {
                    exportVideo(context, library, entry, VideoFormat.MP4, null) { percent ->
                        val now = SystemClock.elapsedRealtime()
                        if (now - lastReport >= 1000) {
                            lastReport = now
                            notifyProgress(entry.state, entry.downloaded, percent)
                        }
                    }
                } finally {
                    monitor.cancel()
                }
            }
        } catch (_: Exception) {
            // A stopped worker may resume later. Never retry the download for an export error.
            if (!isStopped) runCatching {
                val current = library.read(entry.id)
                if (current?.generation == entry.generation && current.converting) {
                    val error = "自动转 MP4 失败，原视频已保留。可检查空间后手动导出。"
                    library.update(current.copy(state = "已完成", progress = 100, error = error))
                }
            }
        }
    }

    private fun remove() {
        val dir = entry.folder(context)
        if (entry.source.stream) SimpleCache.delete(dir, Entry.db(context))
        else {
            if (entry.output.isNotEmpty()) context.contentResolver.delete(Uri.parse(entry.output), null, null)
            check(dir.deleteRecursively()) { "未能清理临时文件" }
        }
        library.forget(entry)
    }

    private fun report(state: String, count: Long, percent: Int, force: Boolean = false) {
        if (isStopped) throw InterruptedException()
        val now = SystemClock.elapsedRealtime()
        if (!force && now - lastReport < 800) return
        lastReport = now
        entry = entry.copy(state = state, downloaded = count, progress = percent)
        library.update(entry)
        notifyProgress(state, count, percent, force)
    }

    private fun notifyProgress(state: String, count: Long, percent: Int, force: Boolean = false) {
        val manager = requireNotNull(context.getSystemService(NotificationManager::class.java))
        manager.createNotificationChannel(NotificationChannel("download", "下载进度", NotificationManager.IMPORTANCE_LOW))
        val intent = PendingIntent.getActivity(context, 0, Intent(context, MainActivity::class.java)
            .putExtra("library", true), PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT)
        val notification = NotificationCompat.Builder(context, "download")
            .setSmallIcon(R.drawable.ic_download).setContentTitle(entry.source.title)
            .setContentText("$state · ${bytes(count)}").setOngoing(true)
            .setOnlyAlertOnce(true).setContentIntent(intent)
            .setProgress(100, percent.coerceAtLeast(0), percent < 0).build()
        val future = setForegroundAsync(ForegroundInfo(entry.id.hashCode() or 1, notification,
            ServiceInfo.FOREGROUND_SERVICE_TYPE_DATA_SYNC))
        if (force) future.get()
    }

    private fun savePackage() {
        val cache = entry.cache(context)
        try {
            val factory = CacheDataSource.Factory().setCache(cache).setUpstreamDataSourceFactory(httpFactory())
            val request = entry.request()
            val task = DefaultDownloaderFactory(factory).createDownloader(request)
            downloader = task
            if (isStopped) throw InterruptedException()
            task.download { _, count, percent -> report("下载中", count, percent.toInt()) }
            report("校验中", cache.cacheSpace, 100, true)
            val offline = CacheDataSource.Factory().setCache(cache).setUpstreamDataSourceFactory(null)
                .setCacheWriteDataSinkFactory(null)
            runBlocking(Dispatchers.Main) {
                usingTracks(context, request.toMediaItem(), offline) { selected ->
                    check(selected.video.any { entry.tracks.startsWith(it.label) } &&
                        (selected.audio.isEmpty() || selected.audio.any { entry.tracks.endsWith(it.label) })) {
                        "清单已变化，请删除后重新选择"
                    }
                }
            }
        } finally {
            downloader = null
            cache.release()
        }
        saved()
    }

    private fun saveFile() {
        val dir = entry.folder(context).apply { mkdirs() }
        val part = File(dir, "partial")
        val stamp = File(dir, "validator")
        val offset = part.length()
        val validator = stamp.takeIf { it.exists() }?.readText().orEmpty()
        val http = connection(entry.source.url)
        activeHttp = http
        try {
            if (offset > 0 && validator.isNotEmpty()) {
                http.setRequestProperty("Range", "bytes=$offset-")
                http.setRequestProperty("If-Range", validator)
            }
            val status = http.responseCode
            val version = http.getHeaderField("ETag")?.takeUnless { it.startsWith("W/") }
                ?: http.getHeaderField("Last-Modified").orEmpty()
            val range = http.getHeaderField("Content-Range").orEmpty()
            val append = status == 206 && validator.isNotEmpty() && version == validator &&
                range.startsWith("bytes $offset-")
            if (status == 416 || (status == 206 && !append)) {
                stamp.delete()
                throw IOException()
            }
            check(status == 200 || append) { "来源返回 HTTP $status，请重新获取授权链接" }
            check(http.contentType?.startsWith("text/") != true) { "来源返回了网页，请检查授权" }
            val total = if (append) range.substringAfter('/').toLongOrNull() ?: -1 else http.contentLengthLong
            FileOutputStream(part, append).use { output ->
                stamp.writeText(version)
                http.inputStream.use { input ->
                    val buffer = ByteArray(128 * 1024)
                    var count = if (append) offset else 0L
                    while (true) {
                        val n = input.read(buffer)
                        if (n == -1) break
                        output.write(buffer, 0, n)
                        count += n
                        report("下载中", count, if (total > 0) (100L * count / total).toInt() else -1)
                    }
                    if (total > 0 && total != count) throw IOException()
                }
            }
        } finally {
            http.disconnect()
            activeHttp = null
        }
        report("校验中", part.length(), 100, true)
        val extractor = MediaExtractor()
        try {
            extractor.setDataSource(part.absolutePath)
            check(extractor.drmInitData == null) { "受保护的视频无法保存" }
            val format = (0 until extractor.trackCount).map { extractor.getTrackFormat(it) }
                .firstOrNull { it.getString(MediaFormat.KEY_MIME)?.startsWith("video/") == true }
            check(format != null && format.containsKey(MediaFormat.KEY_DURATION) &&
                format.getLong(MediaFormat.KEY_DURATION) > 0L) { "未识别到完整点播视频" }
            if (format.containsKey(MediaFormat.KEY_HEIGHT)) {
                entry = entry.copy(tracks = "${format.getInteger(MediaFormat.KEY_HEIGHT)}p")
            }
        } finally {
            extractor.release()
        }
        publish(part)
        dir.deleteRecursively()
    }

    private fun publish(file: File) {
        val resolver = context.contentResolver
        val values = ContentValues().apply {
            put(MediaStore.MediaColumns.DISPLAY_NAME, entry.source.filename)
            put(MediaStore.MediaColumns.MIME_TYPE, entry.source.mime)
            put(MediaStore.MediaColumns.RELATIVE_PATH, Environment.DIRECTORY_DOWNLOADS + "/StreamPick")
            put(MediaStore.MediaColumns.IS_PENDING, 1)
        }
        val uri = resolver.insert(MediaStore.Downloads.EXTERNAL_CONTENT_URI, values) ?: throw IOException()
        try {
            resolver.openOutputStream(uri)?.use { out ->
                file.inputStream().use { input ->
                    val buffer = ByteArray(128 * 1024)
                    while (true) {
                        if (isStopped) throw InterruptedException()
                        val n = input.read(buffer)
                        if (n == -1) break
                        out.write(buffer, 0, n)
                    }
                }
            } ?: throw IOException()
            values.clear()
            values.put(MediaStore.MediaColumns.IS_PENDING, 0)
            if (resolver.update(uri, values, null, null) != 1) throw IOException()
            saved(uri.toString())
        } catch (e: Exception) {
            resolver.delete(uri, null, null)
            throw e
        }
    }

    companion object {
        private val locks = Array(16) { Any() }
    }
}
