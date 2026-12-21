package app.streampick

import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.media3.exoplayer.offline.DownloadHelper
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.awaitCancellation

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun SourceSheet(sources: List<Source>, close: () -> Unit, enqueue: (Entry) -> Unit) {
    var selected by remember(sources) { mutableStateOf(sources.singleOrNull()) }
    ModalBottomSheet(onDismissRequest = close, sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true),
        containerColor = androidx.compose.ui.graphics.Color.White) {
        Column(Modifier.fillMaxWidth().verticalScroll(rememberScrollState()).padding(horizontal = 22.dp)
            .padding(bottom = 28.dp), verticalArrangement = Arrangement.spacedBy(12.dp)) {
            val source = selected
            if (source == null) {
                Heading("选择视频")
                Hint("检测到 ${sources.size} 个候选链接，请核对文件名和来源。")
                sources.forEachIndexed { index, item ->
                    SourceRow(item, "${index + 1} · ${item.host}",
                        Modifier.clickable { selected = item }.padding(vertical = 8.dp))
                }
            } else {
                Row(verticalAlignment = Alignment.CenterVertically) {
                    Heading(if (source.stream) "离线保存" else "保存文件", Modifier.weight(1f))
                    if (sources.size > 1) TextButton(onClick = { selected = null }) { Text("重选视频") }
                }
                SourceRow(source, source.host)
                HorizontalDivider()
                if (source.stream) StreamOptions(source, enqueue)
                else {
                    Hint("原始文件 · ${bytes(source.size)}\n保存在系统下载目录的 StreamPick 文件夹。")
                    Text(source.filename, fontWeight = FontWeight.Medium)
                    Confirm("保存到下载目录") { enqueue(Entry(source)) }
                }
            }
        }
    }
}

@Composable
private fun StreamOptions(source: Source, enqueue: (Entry) -> Unit) {
    val context = LocalContext.current
    var selection by remember(source) { mutableStateOf<Selection?>(null) }
    var error by remember(source) { mutableStateOf("") }
    var attempt by remember(source) { mutableIntStateOf(0) }
    LaunchedEffect(source, attempt) {
        error = ""
        try {
            usingTracks<Unit>(context, source.mediaItem()) {
                selection = it
                awaitCancellation()
            }
        } catch (e: CancellationException) {
            throw e
        } catch (_: DownloadHelper.LiveContentUnsupportedException) {
            error = "这是直播清单，暂不支持保存"
        } catch (e: Exception) {
            error = e.message?.takeIf { it.any { ch -> ch.code > 255 } }
                ?: "无法读取点播清单。请检查链接是否过期或需要登录。"
        }
    }
    val tracks = selection
    when {
        error.isNotEmpty() -> {
            Hint(error)
            OutlinedButton(onClick = { attempt++ }) { Text("重试") }
        }
        tracks == null -> {
            LinearProgressIndicator(Modifier.fillMaxWidth())
            Hint("正在读取点播清单和可用轨道…")
        }
        else -> {
            var video by remember(tracks) { mutableStateOf(tracks.video.first()) }
            var audio by remember(tracks) { mutableStateOf(tracks.audio.firstOrNull()) }
            Text("清晰度", fontWeight = FontWeight.Bold)
            tracks.video.forEach { choice -> Option(choice, video) { video = choice } }
            if (tracks.audio.isNotEmpty()) {
                Text("音轨", fontWeight = FontWeight.Bold)
                tracks.audio.forEach { choice -> Option(choice, audio) { audio = choice } }
            } else Hint("随视频保存原有声音，来源未提供独立音轨。")
            Hint("仅在拾流内离线播放，不能导出为 MP4。实际大小以下载结果为准。")
            Confirm("保存到应用内") {
                val keys = runCatching { tracks.keys(video, audio) }.getOrElse {
                    context.message("无法锁定此轨道，请重新选择")
                    return@Confirm
                }
                enqueue(Entry(source, keys, listOfNotNull(video.label, audio?.label).joinToString(" / ")))
            }
        }
    }
}

@Composable
private fun Option(choice: Choice, selected: Choice?, choose: () -> Unit) {
    Row(Modifier.fillMaxWidth().clickable(onClick = choose).heightIn(min = 40.dp),
        verticalAlignment = Alignment.CenterVertically) {
        RadioButton(selected = choice == selected, onClick = null)
        Spacer(Modifier.width(12.dp))
        Text(choice.label)
    }
}

@Composable
private fun Confirm(label: String, confirm: () -> Unit) {
    Hint("请确认你拥有保存此视频的权限。")
    Button(onClick = confirm, modifier = Modifier.fillMaxWidth().height(52.dp)) { Text(label) }
}
