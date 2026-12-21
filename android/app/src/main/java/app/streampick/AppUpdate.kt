package app.streampick

import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.provider.Settings
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.platform.LocalContext
import androidx.core.content.FileProvider
import java.io.File
import java.io.IOException
import java.net.HttpURLConnection
import java.net.URL
import java.security.MessageDigest
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.withContext
import org.json.JSONObject

internal const val REPO = "sunqing37/StreamPick"
private const val APK = "StreamPick-android.apk"
private val stableTag = Regex("""v(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)""")
private class Release(val tag: String, val size: Long, val digest: String)
private class UpdateNotice(val text: String) : Exception(text)

private inline fun <T> github(url: String, read: (HttpURLConnection) -> T): T {
    var target = URL(url)
    repeat(5) {
        if (target.protocol != "https" || target.host !in setOf("api.github.com", "github.com",
                "release-assets.githubusercontent.com", "objects.githubusercontent.com"))
            throw UpdateNotice("更新地址不可信，已停止下载。")
        val http = connection(target.toString())
        try {
            http.instanceFollowRedirects = false
            http.setRequestProperty("User-Agent", "StreamPick-Android/${BuildConfig.VERSION_NAME}")
            when (http.responseCode) {
                200 -> return read(http)
                301, 302, 303, 307, 308 -> target = URL(target, http.getHeaderField("Location") ?: throw IOException())
                404 -> throw UpdateNotice("暂未找到可用的正式版或 Android 安装包。")
                403, 429 -> throw UpdateNotice("GitHub 暂时限制了请求，请稍后重试。")
                else -> throw IOException()
            }
        } finally {
            http.disconnect()
        }
    }
    throw IOException()
}

private fun latestRelease(): Release {
    val release = github("https://api.github.com/repos/$REPO/releases/latest") { http ->
        http.inputStream.bufferedReader(Charsets.UTF_8).use { JSONObject(it.readText()) }
    }
    val tag = release.getString("tag_name")
    if (release.getBoolean("draft") || release.getBoolean("prerelease") || !stableTag.matches(tag))
        throw UpdateNotice("暂未找到符合版本规则的正式版。")
    val newer = tag.drop(1).split('.').zip(BuildConfig.VERSION_NAME.split('.'))
        .firstOrNull { (remote, local) -> remote != local }
        ?.let { (remote, local) -> remote.toLong() > local.toLong() } ?: false
    if (!newer) throw UpdateNotice("当前已是最新版本。")

    val assets = release.getJSONArray("assets")
    val asset = (0 until assets.length()).map { assets.getJSONObject(it) }
        .firstOrNull { it.optString("name") == APK && it.optString("state") == "uploaded" }
        ?: throw UpdateNotice("$tag 尚未提供 Android 安装包。")
    val digest = asset.optString("digest")
    val size = asset.optLong("size")
    if (!digest.matches(Regex("sha256:[0-9a-f]{64}")) || size !in 1L..536870912L)
        throw UpdateNotice("安装包缺少有效的 SHA-256 摘要或文件大小异常。")
    return Release(tag, size, digest)
}

@Suppress("DEPRECATION")
private fun verifyPackage(context: Context, file: File, release: Release) {
    val pm = context.packageManager
    val flags = PackageManager.GET_SIGNING_CERTIFICATES
    val current = pm.getPackageInfo(context.packageName, flags)
    val next = pm.getPackageArchiveInfo(file.absolutePath, flags)
        ?: throw UpdateNotice("无法读取安装包。")
    if (next.packageName != current.packageName || next.versionName != release.tag.drop(1) ||
        next.longVersionCode <= current.longVersionCode)
        throw UpdateNotice("安装包的应用标识或版本不符合更新要求。")
    val signers = current.signingInfo?.apkContentsSigners?.toSet().orEmpty()
    if (signers.isEmpty() || signers != next.signingInfo?.apkContentsSigners?.toSet())
        throw UpdateNotice("安装包签名与当前应用不一致，无法覆盖安装。")
}

private suspend fun download(context: Context, release: Release, onProgress: (Int) -> Unit): File {
    val dir = File(context.cacheDir, "updates").apply { mkdirs() }
    val file = File.createTempFile("update-", ".apk", dir)
    try {
        val sha = MessageDigest.getInstance("SHA-256")
        var total = 0L
        github("https://github.com/$REPO/releases/download/${release.tag}/$APK") { http ->
            http.inputStream.use { input ->
                file.outputStream().buffered().use { output ->
                    val buffer = ByteArray(65536)
                    while (true) {
                        currentCoroutineContext().ensureActive()
                        val n = input.read(buffer)
                        if (n < 0) break
                        total += n
                        if (total > release.size) throw UpdateNotice("安装包大小异常，已停止下载。")
                        sha.update(buffer, 0, n)
                        output.write(buffer, 0, n)
                        onProgress((100 * total / release.size).toInt())
                    }
                }
            }
        }
        val digest = sha.digest().joinToString("", prefix = "sha256:") { "%02x".format(it) }
        if (total != release.size || digest != release.digest)
            throw UpdateNotice("安装包完整性校验未通过，请重新下载。")
        verifyPackage(context, file, release)
        dir.listFiles()?.filter { it != file && it.lastModified() < file.lastModified() }?.forEach { it.delete() }
        return file
    } catch (e: Exception) {
        file.delete()
        throw e
    }
}

@Composable
internal fun UpdateDialog(close: () -> Unit) {
    val context = LocalContext.current
    var release by remember { mutableStateOf<Release?>(null) }
    var awaitingPermission by rememberSaveable { mutableStateOf<String?>(null) }
    var confirmed by rememberSaveable { mutableStateOf<String?>(null) }
    var notice by remember { mutableStateOf<String?>(null) }
    var progress by remember { mutableIntStateOf(0) }
    val permission = rememberLauncherForActivityResult(ActivityResultContracts.StartActivityForResult()) {
        if (context.packageManager.canRequestPackageInstalls()) confirmed = awaitingPermission
        else notice = "未允许拾流安装应用，已取消更新。"
        awaitingPermission = null
    }
    LaunchedEffect(confirmed) {
        try {
            val next = release ?: withContext(Dispatchers.IO) { latestRelease() }.also { release = it }
            if (confirmed != next.tag) return@LaunchedEffect
            if (!context.packageManager.canRequestPackageInstalls()) throw UpdateNotice("未允许拾流安装应用。")
            val file = withContext(Dispatchers.IO) { download(context, next) { progress = it } }
            val uri = FileProvider.getUriForFile(context, "${context.packageName}.updates", file)
            context.startActivity(Intent(Intent.ACTION_VIEW)
                .setDataAndType(uri, "application/vnd.android.package-archive")
                .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION))
            close()
        } catch (e: CancellationException) {
            throw e
        } catch (e: UpdateNotice) {
            notice = e.text
        } catch (_: Exception) {
            notice = if (release == null) "无法检查更新，请检查网络后重试。"
                else "下载或启动安装失败，请检查网络、存储空间及安装权限。"
        }
    }
    val next = release
    val downloading = next != null && confirmed == next.tag
    AlertDialog(
        onDismissRequest = close,
        title = { Text("检查更新 · v${BuildConfig.VERSION_NAME}") },
        text = { Text(notice ?: when {
            next == null -> "正在检查 GitHub 正式版…"
            downloading -> if (progress < 100) "正在下载 ${next.tag} · $progress%" else "正在校验安装包…"
            else -> "发现新版本 ${next.tag}（${bytes(next.size)}）。下载后将由系统确认安装，首次更新需允许拾流安装应用。"
        }) },
        confirmButton = {
            if (notice != null) TextButton(onClick = close) { Text("知道了") }
            else if (next != null && !downloading) TextButton(onClick = {
                try {
                    if (context.packageManager.canRequestPackageInstalls()) confirmed = next.tag
                    else {
                        awaitingPermission = next.tag
                        permission.launch(Intent(Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES,
                            Uri.parse("package:${context.packageName}")))
                    }
                } catch (_: Exception) {
                    notice = "无法打开安装权限设置，请在系统设置中允许拾流安装应用。"
                }
            }) { Text("下载并安装") }
        },
        dismissButton = { if (notice == null) TextButton(onClick = close) { Text("取消") } }
    )
}
