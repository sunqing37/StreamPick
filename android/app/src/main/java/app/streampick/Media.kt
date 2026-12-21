package app.streampick

import android.content.Context
import android.net.Uri
import androidx.media3.common.C
import androidx.media3.common.Format
import androidx.media3.common.MediaItem
import androidx.media3.common.MimeTypes
import androidx.media3.common.TrackSelectionOverride
import androidx.media3.common.TrackSelectionParameters
import androidx.media3.common.Tracks
import androidx.media3.datasource.DataSource
import androidx.media3.datasource.DefaultHttpDataSource
import androidx.media3.exoplayer.DefaultRenderersFactory
import androidx.media3.exoplayer.offline.DownloadHelper
import java.io.IOException
import java.net.HttpURLConnection
import java.net.URL
import java.util.Locale
import kotlin.coroutines.resume
import kotlin.coroutines.resumeWithException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.suspendCancellableCoroutine
import kotlinx.coroutines.withContext
import kotlinx.coroutines.withTimeoutOrNull

private val extensions = mapOf(
    "mp4" to "video/mp4", "m4v" to "video/mp4", "mov" to "video/quicktime",
    "webm" to "video/webm", "mkv" to "video/x-matroska",
    "m3u8" to MimeTypes.APPLICATION_M3U8, "mpd" to MimeTypes.APPLICATION_MPD
)

fun urlFrom(text: String): String? {
    val url = Regex("""https?://[^\s<>"，。；）】]+""", RegexOption.IGNORE_CASE)
        .find(text)?.value?.trimEnd('.', ',', ';') ?: return null
    val uri = Uri.parse(url)
    return url.takeIf { !uri.host.isNullOrBlank() && uri.userInfo == null &&
        runCatching { URL(url) }.isSuccess }
}

data class Source(
    val url: String, val mime: String, val size: Long = -1,
    val displayTitle: String = "", val contentDurationMs: Long = 0L
) {
    val stream get() = mime == MimeTypes.APPLICATION_M3U8 || mime == MimeTypes.APPLICATION_MPD
    val kind get() = when (mime) {
        MimeTypes.APPLICATION_M3U8 -> "HLS"
        MimeTypes.APPLICATION_MPD -> "DASH"
        else -> extensions.entries.first { it.value == mime }.key.uppercase()
    }
    val host get() = Uri.parse(url).host.orEmpty()
    val title get() = displayTitle.ifBlank { Uri.parse(url).lastPathSegment?.takeIf { it.isNotBlank() } ?: host }
    val filename get() = displayTitle.ifBlank { title.substringBeforeLast('.') }.replace(Regex("[^\\p{L}0-9 _()-]"), "_")
        .take(50).ifBlank { "拾流视频" } + "." + kind.lowercase()
    fun mediaItem() = MediaItem.Builder().setUri(url).setMimeType(mime).build()
}

fun candidate(url: String, type: String? = null, size: Long = -1): Source? {
    val uri = Uri.parse(url)
    if (uri.scheme !in listOf("https", "http") || uri.host.isNullOrBlank() || uri.userInfo != null) return null
    val ext = uri.lastPathSegment?.substringAfterLast('.')?.lowercase()
    val declared = type?.substringBefore(';')?.trim()?.lowercase()
    val mime = when (declared) {
        "application/vnd.apple.mpegurl", "application/x-mpegurl", "audio/mpegurl",
        "audio/x-mpegurl" -> MimeTypes.APPLICATION_M3U8
        "application/dash+xml" -> MimeTypes.APPLICATION_MPD
        "text/html", "application/xhtml+xml" -> return null
        else -> declared?.takeIf { it in extensions.values } ?: ext?.let { extensions[it] }
    } ?: return null
    return Source(url, mime, size)
}

fun connection(url: String) = (URL(url).openConnection() as HttpURLConnection).apply {
    connectTimeout = 8000
    readTimeout = 15000
    setRequestProperty("Accept-Encoding", "identity")
}

suspend fun probe(url: String): Source? = withContext(Dispatchers.IO) {
    if (Douyin.accepts(url)) return@withContext Douyin.resolve(url)
    val c = connection(url)
    try {
        c.requestMethod = "HEAD"
        if (c.responseCode in 200..299) candidate(url, c.contentType, c.contentLengthLong)
        else candidate(url)
    } catch (_: IOException) {
        candidate(url)
    } finally {
        c.disconnect()
    }
}

fun bytes(n: Long): String = when {
    n <= 0 -> "大小未知"
    n < 1024 * 1024 -> "${n / 1024} KB"
    n < 1024 * 1024 * 1024 -> String.format(Locale.ROOT, "%.1f MB", n / 1048576.0)
    else -> String.format(Locale.ROOT, "%.2f GB", n / 1073741824.0)
}

fun httpFactory() = DefaultHttpDataSource.Factory()
    .setConnectTimeoutMs(10000).setReadTimeoutMs(20000)

data class Choice(val group: Tracks.Group, val index: Int) {
    val format: Format get() = group.getTrackFormat(index)
    val label: String get() = with(format) {
        val name = if (group.type == C.TRACK_TYPE_VIDEO) {
            if (height > 0) "${height}p" else "视频 ${index + 1}"
        } else language?.takeIf { it != "und" }?.let {
            Locale.forLanguageTag(it).getDisplayLanguage(Locale.CHINA)
        } ?: "原声 ${index + 1}"
        listOfNotNull(name, codecs?.substringBefore('.'), bitrate.takeIf { it > 0 }?.let {
            "${it / 1000} kbps"
        }).joinToString(" · ")
    }
}

class Selection(private val helper: DownloadHelper) {
    private val groups = helper.getTracks(0).groups
    private fun choices(type: Int) = groups.filter { it.type == type }.flatMap { group ->
        (0 until group.length).filter { group.isTrackSupported(it) }.map { Choice(group, it) }
    }
    val video = choices(C.TRACK_TYPE_VIDEO).sortedByDescending { it.format.height }
    val audio = choices(C.TRACK_TYPE_AUDIO)

    init {
        check(groups.none { group -> (0 until group.length).any {
            group.getTrackFormat(it).drmInitData != null
        } }) { "无法保存受 DRM 保护的视频" }
        check(video.isNotEmpty()) { "没有可用的视频轨道" }
        check(audio.isNotEmpty() || groups.none { it.type == C.TRACK_TYPE_AUDIO }) { "设备不支持此音轨" }
    }

    fun keys(v: Choice, a: Choice?): String {
        val builder = TrackSelectionParameters.Builder()
            .setTrackTypeDisabled(C.TRACK_TYPE_TEXT, true)
        listOfNotNull(v, a).forEach {
            builder.setOverrideForType(TrackSelectionOverride(it.group.mediaTrackGroup, it.index))
        }
        helper.replaceTrackSelections(0, builder.build())
        listOfNotNull(v, a).forEach {
            check(helper.getTracks(0).groups.any { group ->
                group.mediaTrackGroup == it.group.mediaTrackGroup && group.isTrackSelected(it.index)
            }) { "轨道已变化，请重新选择" }
        }
        return helper.getDownloadRequest(null).streamKeys.joinToString(",") {
            "${it.periodIndex}.${it.groupIndex}.${it.streamIndex}"
        }
    }
}

suspend fun <T> usingTracks(
    context: Context, item: MediaItem, source: DataSource.Factory = httpFactory(),
    block: suspend (Selection) -> T
): T {
    val helper = DownloadHelper.forMediaItem(context, item, DefaultRenderersFactory(context), source)
    try {
        val ready = withTimeoutOrNull(30000) {
            suspendCancellableCoroutine<Boolean> { continuation ->
                helper.prepare(object : DownloadHelper.Callback {
                    override fun onPrepared(helper: DownloadHelper) = continuation.resume(true)
                    override fun onPrepareError(helper: DownloadHelper, e: IOException) =
                        continuation.resumeWithException(e)
                })
            }
        }
        check(ready == true) { "读取清单超时，请重试" }
        check(helper.periodCount == 1) { "仅支持单时段点播，请选择其他视频" }
        return block(Selection(helper))
    } finally {
        helper.release()
    }
}
