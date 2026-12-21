package app.streampick

import android.net.Uri
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import org.json.JSONException
import org.json.JSONObject
import org.json.JSONTokener
import java.io.IOException
import java.net.URL

/** Reads only the public mobile share page and its original, watermarked playback URL. */
object Douyin {
    private val sites = setOf("www.douyin.com", "douyin.com", "www.iesdouyin.com", "iesdouyin.com")
    private val videoPath = Regex("""/(?:share/)?video/([0-9]{10,22})/?""")
    private val router = Regex("""window\._ROUTER_DATA\s*=\s*(?=\{)""")
    private const val mobileAgent = "Mozilla/5.0 (Linux; Android 14; Mobile) AppleWebKit/537.36 " +
        "(KHTML, like Gecko) Chrome/131.0.0.0 Mobile Safari/537.36"

    fun accepts(url: String): Boolean {
        val page = Uri.parse(url)
        if (page.scheme != "https" || page.userInfo != null || page.port !in listOf(-1, 443)) return false
        return page.host == "v.douyin.com" ||
            (page.host in sites && videoPath.matches(page.path.orEmpty()))
    }

    suspend fun resolve(url: String): Source? = withContext(Dispatchers.IO) {
        try {
            readShare(url)
        } catch (_: IOException) {
            null
        } catch (_: JSONException) {
            null
        } catch (_: IllegalArgumentException) {
            null
        }
    }

    private fun readShare(link: String): Source? {
        var url = link
        repeat(4) {
            if (!accepts(url)) return null
            val uri = Uri.parse(url)
            val id = if (uri.host in sites) videoPath.matchEntire(uri.path.orEmpty())?.groupValues?.get(1) else null
            val page = if (id != null) "https://www.iesdouyin.com/share/video/$id/" else url
            val http = connection(page)
            try {
                http.instanceFollowRedirects = false
                http.setRequestProperty("User-Agent", mobileAgent)
                val status = http.responseCode
                if (status in 300..399 && id == null) {
                    val next = http.getHeaderField("Location") ?: return null
                    url = URL(http.url, next).toString()
                    return@repeat
                }
                if (status != 200 || id == null || http.contentLengthLong > 2_097_152L) return null
                val html = http.inputStream.bufferedReader(Charsets.UTF_8).use { reader ->
                    val body = StringBuilder()
                    val buffer = CharArray(8192)
                    while (true) {
                        val count = reader.read(buffer)
                        if (count < 0) break
                        if (body.length + count > 2_097_152) return null
                        body.append(buffer, 0, count)
                    }
                    body.toString()
                }
                return parse(html, id)
            } finally {
                http.disconnect()
            }
        }
        return null
    }

    private fun parse(html: String, id: String): Source? {
        val marker = router.find(html) ?: return null
        val data = JSONTokener(html.substring(marker.range.last + 1)).nextValue() as? JSONObject ?: return null
        val items = data.optJSONObject("loaderData")?.optJSONObject("video_(id)/page")
            ?.optJSONObject("videoInfoRes")?.optJSONArray("item_list") ?: return null
        for (i in 0 until items.length()) {
            val item = items.optJSONObject(i) ?: continue
            if (item.optString("aweme_id") != id) continue
            val video = item.optJSONObject("video") ?: continue
            val urls = video.optJSONObject("play_addr")?.optJSONArray("url_list") ?: continue
            for (j in 0 until urls.length()) {
                val link = urls.optString(j)
                val uri = Uri.parse(link)
                val host = uri.host ?: continue
                if (uri.scheme != "https" || uri.userInfo != null || uri.port !in listOf(-1, 443) ||
                    (host != "aweme.snssdk.com" && !host.endsWith(".douyinvod.com"))) continue
                val title = item.optString("desc").trim().replace(Regex("""\s+"""), " ").take(150)
                return Source(link, "video/mp4", displayTitle = title.ifBlank { "抖音视频 $id" },
                    contentDurationMs = video.optLong("duration").coerceAtLeast(0))
            }
        }
        return null
    }
}
