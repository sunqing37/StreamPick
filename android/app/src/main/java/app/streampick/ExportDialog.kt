package app.streampick

import android.net.Uri
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.unit.dp
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Job
import kotlinx.coroutines.launch

@Composable
internal fun ExportDialog(entry: Entry, library: Library, close: () -> Unit) {
    val context = LocalContext.current.applicationContext
    val scope = rememberCoroutineScope()
    var format by rememberSaveable { mutableStateOf(VideoFormat.MP4) }
    var job by remember { mutableStateOf<Job?>(null) }
    var progress by remember { mutableIntStateOf(-1) }
    var error by remember { mutableStateOf("") }
    fun start(tree: Uri?) {
        if (job != null) return
        progress = -1
        error = ""
        job = scope.launch {
            try {
                exportVideo(context, library, entry, format, tree) { progress = it }
                context.message(if (tree == null) "已保存到 Download/StreamPick" else "已保存到所选文件夹")
                close()
            } catch (e: CancellationException) {
                throw e
            } catch (_: Exception) {
                error = "导出失败。请检查可用空间、文件夹权限、原视频及设备编码支持。"
            } finally {
                job = null
            }
        }
    }
    val picker = rememberLauncherForActivityResult(ActivityResultContracts.OpenDocumentTree()) { tree ->
        if (tree != null) start(tree)
    }
    AlertDialog(
        onDismissRequest = { if (job == null) close() },
        title = { Text("导出视频") },
        text = {
            Column(Modifier.fillMaxWidth().verticalScroll(rememberScrollState()),
                verticalArrangement = Arrangement.spacedBy(10.dp)) {
                Hint(entry.source.title)
                if (job == null) {
                    Row(horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                        VideoFormat.entries.forEach { option ->
                            if (option == VideoFormat.ORIGINAL && entry.source.stream) return@forEach
                            if (option == VideoFormat.WEBM && WebmMuxer.Factory.videoMime == null) return@forEach
                            FilterChip(selected = option == format, onClick = { format = option },
                                label = { Text(option.label) })
                        }
                    }
                    Hint(when (format) {
                        VideoFormat.MP4 -> "H.264 视频和 AAC 音频，兼容多数播放器。"
                        VideoFormat.WEBM -> "VP9 或 VP8 视频和 Opus 音频，编码耗时取决于设备。"
                        VideoFormat.ORIGINAL -> "直接复制原文件，保留原画质和音轨。"
                    })
                    Hint("新建副本并保留原视频。保存到默认目录时会同步添加到资料库。")
                    if (error.isNotBlank()) Text(error, color = MaterialTheme.colorScheme.error)
                    Button(onClick = { start(null) }, modifier = Modifier.fillMaxWidth()) {
                        Text("保存到 Download/StreamPick")
                    }
                    OutlinedButton(onClick = {
                        runCatching { picker.launch(null) }.onFailure { error = "无法打开系统文件夹选择器" }
                    }, modifier = Modifier.fillMaxWidth()) { Text("选择其他文件夹…") }
                } else {
                    if (progress < 0 || progress == 100) LinearProgressIndicator(Modifier.fillMaxWidth())
                    else LinearProgressIndicator(progress = { progress / 100f }, modifier = Modifier.fillMaxWidth())
                    Hint(if (progress in 0..99) "正在导出 $progress%" else "正在处理副本…")
                    Hint("请保持当前页面，离开或旋转屏幕可能中断导出。")
                }
            }
        },
        confirmButton = {
            TextButton(onClick = { job?.cancel() ?: close() }) {
                Text(if (job == null) "返回" else "取消导出")
            }
        }
    )
}
