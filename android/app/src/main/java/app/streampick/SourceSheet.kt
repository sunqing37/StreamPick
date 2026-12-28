package app.streampick

import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.selection.selectable
import androidx.compose.foundation.selection.selectableGroup
import androidx.compose.ui.draw.clip
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.semantics.Role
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
    ModalBottomSheet(onDismissRequest = close, containerColor = MaterialTheme.colorScheme.surface,
        sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true)) {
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
                SourceRow(source, source.host, Modifier.background(MaterialTheme.colorScheme.surfaceContainer,
                    MaterialTheme.shapes.large).padding(14.dp))
                HorizontalDivider()
                if (source.stream) StreamOptions(source, enqueue)
                else {
                    Hint("文件名 · ${bytes(source.size)}")
                    Text(source.filename, style = MaterialTheme.typography.titleMedium)
                    Row(verticalAlignment = Alignment.CenterVertically) {
                        Icon(painterResource(R.drawable.ic_folder), null, tint = MaterialTheme.colorScheme.primary)
                        Spacer(Modifier.width(12.dp))
                        Column {
                            Hint("保存位置")
                            Text("Download/StreamPick", style = MaterialTheme.typography.bodyLarge)
                        }
                    }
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
            Text(error, color = MaterialTheme.colorScheme.error, style = MaterialTheme.typography.bodyMedium)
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
            Column(Modifier.selectableGroup()) {
                tracks.video.forEach { choice -> Option(choice, video) { video = choice } }
            }
            if (tracks.audio.isNotEmpty()) {
                Text("音轨", fontWeight = FontWeight.Bold)
                Column(Modifier.selectableGroup()) {
                    tracks.audio.forEach { choice -> Option(choice, audio) { audio = choice } }
                }
            } else Hint("随视频保存原有声音，来源未提供独立音轨。")
            Hint("保存为离线包。下载完成后，可在更多操作中尝试导出为视频文件。")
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
    val active = choice == selected
    val colors = MaterialTheme.colorScheme
    Row(Modifier.fillMaxWidth().clip(MaterialTheme.shapes.medium)
        .background(if (active) colors.secondaryContainer else colors.surface)
        .selectable(selected = active, role = Role.RadioButton, onClick = choose)
        .heightIn(min = 52.dp).padding(horizontal = 12.dp, vertical = 8.dp),
        verticalAlignment = Alignment.CenterVertically) {
        RadioButton(selected = active, onClick = null)
        Spacer(Modifier.width(12.dp))
        Text(choice.label, color = if (active) colors.onSecondaryContainer else colors.onSurface)
    }
}

@Composable
private fun Confirm(label: String, confirm: () -> Unit) {
    Hint("请确认你拥有保存此视频的权限。")
    Button(onClick = confirm, modifier = Modifier.fillMaxWidth().heightIn(min = 52.dp)) {
        Icon(painterResource(R.drawable.ic_download), null, Modifier.size(20.dp))
        Spacer(Modifier.width(8.dp))
        Text(label)
    }
}
