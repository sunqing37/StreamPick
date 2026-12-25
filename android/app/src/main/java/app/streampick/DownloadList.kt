package app.streampick

import android.app.DownloadManager
import android.content.Intent
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.content.Context
import android.content.SharedPreferences
import android.text.format.DateUtils
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.text.font.FontWeight
import android.net.Uri
import android.util.Size
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext

@Composable
fun DownloadList(entries: List<Entry>, library: Library, play: (Entry) -> Unit, inspect: (String) -> Unit) {
    val context = LocalContext.current
    var filter by rememberSaveable { mutableIntStateOf(0) }
    var editing by remember { mutableStateOf<Entry?>(null) }
    var exportId by rememberSaveable { mutableStateOf<String?>(null) }
    val shown = entries.filter { when (filter) {
        1 -> !it.complete
        2 -> it.complete && !it.source.stream
        3 -> it.complete && it.source.stream
        else -> true
    } }
    LazyColumn(Modifier.widthIn(max = 720.dp).fillMaxSize(), contentPadding = PaddingValues(bottom = 16.dp)) {
        item {
            PageBar("下载") {
                IconButton(onClick = {
                    runCatching { context.startActivity(Intent(DownloadManager.ACTION_VIEW_DOWNLOADS)) }
                        .onFailure { context.message("请在系统文件管理器中打开下载目录") }
                }) { Icon(painterResource(R.drawable.ic_folder), "查看系统下载目录") }
            }
        }
        item {
            Row(Modifier.horizontalScroll(rememberScrollState()).padding(horizontal = 16.dp, vertical = 4.dp),
                horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                listOf("全部", "任务", "文件", "离线").forEachIndexed { index, name ->
                    FilterChip(selected = index == filter, onClick = { filter = index },
                        label = { Text(name) },
                        leadingIcon = if (index == filter) {
                            { Icon(Icons.Default.Check, null, Modifier.size(FilterChipDefaults.IconSize)) }
                        } else null)
                }
            }
        }
        if (shown.isEmpty()) item {
            EmptyDownloads(listOf("暂无下载", "没有未完成的任务", "暂无视频文件", "暂无离线视频")[filter],
                when (filter) {
                    1 -> "正在下载、暂停和失败的任务会显示在这里。"
                    2 -> "普通视频文件会保存在系统下载目录的 StreamPick 文件夹。"
                    3 -> "保存的 HLS 和 DASH 离线包可以在这里播放。"
                    else -> "在首页粘贴链接，或在浏览页播放视频后点击检测。"
                })
        }
        items(shown, key = { it.id }) { entry ->
            DownloadRow(entry, library, play, inspect, { editing = entry }, { exportId = entry.id })
        }
    }
    editing?.let { WatermarkDialog(it, library) { editing = null } }
    entries.firstOrNull { it.id == exportId && it.complete }?.let { entry ->
        ExportDialog(entry, library) { exportId = null }
    }
}

@Composable
fun EmptyDownloads(title: String, detail: String) {
    Column(Modifier.fillMaxWidth().padding(horizontal = 32.dp, vertical = 40.dp),
        horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(8.dp)) {
        Icon(painterResource(R.drawable.ic_folder), null, Modifier.size(40.dp),
            tint = MaterialTheme.colorScheme.primary)
        Text(title, style = MaterialTheme.typography.titleMedium)
        Text(detail, style = MaterialTheme.typography.bodyMedium, textAlign = TextAlign.Center,
            color = MaterialTheme.colorScheme.onSurfaceVariant)
    }
}

@Composable
fun StreamArt(modifier: Modifier) {
    val assets = LocalContext.current.assets
    val image by produceState<Bitmap?>(null) {
        value = withContext(Dispatchers.IO) {
            assets.open("stream_art.png").use { BitmapFactory.decodeStream(it) }
        }
    }
    Box(modifier.aspectRatio(16f / 9).clip(MaterialTheme.shapes.extraLarge)
        .background(MaterialTheme.colorScheme.surfaceContainer)) {
        image?.let { Image(it.asImageBitmap(), null, Modifier.fillMaxSize(), contentScale = ContentScale.Crop) }
    }
}

@Composable
private fun cover(entry: Entry, width: Int): Bitmap? {
    val resolver = LocalContext.current.contentResolver
    val frame by produceState<Bitmap?>(null, entry.output, entry.complete) {
        value = if (entry.complete && !entry.source.stream && entry.output.isNotEmpty()) {
            withContext(Dispatchers.IO) {
                runCatching { resolver.loadThumbnail(Uri.parse(entry.output), Size(width, width * 9 / 16), null) }.getOrNull()
            }
        } else null
    }
    return frame
}

@Composable
fun FeaturedVideo(entry: Entry, onClick: () -> Unit) {
    val frame = cover(entry, 960)
    val prefs = LocalContext.current.getSharedPreferences("playback", Context.MODE_PRIVATE)
    var position by remember(entry.id) { mutableLongStateOf(prefs.getLong(entry.id, 0L)) }
    DisposableEffect(entry.id) {
        val listener = SharedPreferences.OnSharedPreferenceChangeListener { _, key ->
            if (key == entry.id) position = prefs.getLong(entry.id, 0L)
        }
        prefs.registerOnSharedPreferenceChangeListener(listener)
        onDispose { prefs.unregisterOnSharedPreferenceChangeListener(listener) }
    }
    Box(Modifier.padding(horizontal = 16.dp, vertical = 8.dp).fillMaxWidth().aspectRatio(16f / 9)
        .clip(MaterialTheme.shapes.extraLarge).background(MaterialTheme.colorScheme.onPrimaryContainer)
        .clickable(onClick = onClick)) {
        if (frame != null) {
            Image(frame.asImageBitmap(), null, Modifier.fillMaxSize(), contentScale = ContentScale.Crop)
        } else {
            Box(Modifier.fillMaxSize().background(Brush.linearGradient(listOf(Color(0xFF184F52), Color(0xFF122C35)))))
        }
        Row(Modifier.align(Alignment.BottomCenter).fillMaxWidth()
            .background(Brush.verticalGradient(listOf(Color.Transparent, Color.Black.copy(alpha = .8f))))
            .padding(start = 16.dp, end = 16.dp, top = 42.dp, bottom = 16.dp),
            verticalAlignment = Alignment.CenterVertically) {
            Icon(Icons.Default.PlayArrow, "播放", Modifier.size(44.dp).background(Color.White, CircleShape)
                .padding(9.dp), tint = Color.Black)
            Column(Modifier.weight(1f).padding(start = 12.dp)) {
                Text(entry.source.title, style = MaterialTheme.typography.titleMedium,
                    fontWeight = FontWeight.SemiBold, maxLines = 1, overflow = TextOverflow.Ellipsis, color = Color.White)
                val status = if (position > 0) "继续播放 · " + DateUtils.formatElapsedTime(position / 1000)
                    else entry.source.kind + " · " + bytes(entry.downloaded)
                Text(status, style = MaterialTheme.typography.bodySmall, color = Color.White.copy(alpha = .9f))
            }
        }
    }
}

@Composable
private fun Thumbnail(entry: Entry) {
    val frame = cover(entry, 288)
    Box(Modifier.size(88.dp, 56.dp).clip(MaterialTheme.shapes.small)
        .background(MaterialTheme.colorScheme.secondaryContainer), contentAlignment = Alignment.Center) {
        frame?.let { Image(it.asImageBitmap(), null, Modifier.fillMaxSize(), contentScale = ContentScale.Crop) }
        if (entry.complete) Icon(Icons.Default.PlayArrow, "播放",
            Modifier.size(30.dp).background(Color.Black.copy(alpha = .55f), CircleShape).padding(3.dp),
            tint = Color.White)
        else Text(entry.source.kind, style = MaterialTheme.typography.labelLarge,
            color = MaterialTheme.colorScheme.onSecondaryContainer)
    }
}

@Composable
fun VideoRow(entry: Entry, onClick: (() -> Unit)?, actions: (@Composable () -> Unit)? = null) {
    val info = listOfNotNull(entry.source.kind, entry.tracks.takeIf { it.isNotBlank() },
        bytes(entry.downloaded), if (entry.source.stream) "离线" else null).joinToString(" · ")
    val status = entry.state + if (entry.progress >= 0) " ${entry.progress}%" else ""
    ListItem(
        modifier = if (onClick != null) Modifier.clickable(onClick = onClick) else Modifier,
        leadingContent = { Thumbnail(entry) },
        headlineContent = { Text(entry.source.title, maxLines = 2, overflow = TextOverflow.Ellipsis) },
        supportingContent = {
            Column(verticalArrangement = Arrangement.spacedBy(4.dp)) {
                Text(if (entry.complete) info else "$status · ${bytes(entry.downloaded)}",
                    maxLines = 2, overflow = TextOverflow.Ellipsis)
                if (!entry.complete && entry.state != "删除中") {
                    if (entry.progress >= 0) LinearProgressIndicator(
                        progress = { (entry.progress / 100f).coerceIn(0f, 1f) }, modifier = Modifier.fillMaxWidth())
                    else if (!entry.stopped) LinearProgressIndicator(Modifier.fillMaxWidth())
                }
                if (entry.error.isNotBlank()) Text(entry.error, color = MaterialTheme.colorScheme.error)
            }
        },
        trailingContent = actions
    )
}

@Composable
private fun DownloadRow(entry: Entry, library: Library, play: (Entry) -> Unit,
                        inspect: (String) -> Unit, edit: () -> Unit, export: () -> Unit) {
    val context = LocalContext.current
    var confirming by remember { mutableStateOf("") }
    var expanded by remember { mutableStateOf(false) }
    val delete = if (entry.complete) "删除本地内容" else "取消任务"
    val action: (() -> Unit)? = when {
        entry.complete -> { { play(entry) } }
        entry.converting || entry.state == "删除中" -> null
        entry.stopped -> { { library.enqueue(entry) } }
        else -> { { library.pause(entry) } }
    }
    VideoRow(entry, action) {
        Row(verticalAlignment = Alignment.CenterVertically) {
            if (!entry.complete && action != null) {
                IconButton(onClick = action) {
                    if (entry.stopped) Icon(if (entry.state == "失败") Icons.Default.Refresh else Icons.Default.PlayArrow,
                        if (entry.state == "失败") "重试" else "继续")
                    else Icon(painterResource(R.drawable.ic_pause), "暂停")
                }
            }
            if (entry.converting) {
                TextButton(onClick = { library.cancelConversion(entry) }, enabled = entry.state != "正在取消转换") {
                    Text("取消转换")
                }
            } else if (entry.state != "删除中") Box {
                IconButton(onClick = { expanded = true }) { Icon(Icons.Default.MoreVert, "更多操作") }
                DropdownMenu(expanded = expanded, onDismissRequest = { expanded = false }) {
                    if (entry.complete) {
                        DropdownMenuItem(text = { Text("导出视频") }, onClick = { expanded = false; export() })
                        if (entry.source.mime == "video/mp4" && entry.output.isNotBlank()) {
                            DropdownMenuItem(text = { Text("去水印") }, onClick = { expanded = false; edit() })
                        }
                        if (!entry.source.stream) {
                            DropdownMenuItem(text = { Text("用其他应用打开") },
                                onClick = { expanded = false; context.openExternally(entry) })
                            DropdownMenuItem(text = { Text("移除记录") },
                                onClick = { expanded = false; confirming = "移除记录" })
                        }
                        HorizontalDivider()
                    } else if (entry.stopped) {
                        DropdownMenuItem(text = { Text("重新选择") },
                            onClick = { expanded = false; inspect(entry.source.url) })
                    }
                    DropdownMenuItem(text = { Text(delete, color = MaterialTheme.colorScheme.error) },
                        onClick = { expanded = false; confirming = delete })
                }
            }
        }
    }
    if (confirming.isNotBlank()) AlertDialog(
        onDismissRequest = { confirming = "" },
        title = { Text("$confirming？") },
        text = { Text(when {
            confirming == "移除记录" -> "下载目录中的原文件会保留。"
            entry.complete -> "将删除这条记录和本地视频，无法撤销。"
            else -> "将停止下载并清理此任务的临时文件。"
        }) },
        dismissButton = { TextButton(onClick = { confirming = "" }) { Text("返回") } },
        confirmButton = { TextButton(onClick = {
            if (confirming == "移除记录") library.forget(entry)
            else library.enqueue(entry, remove = true)
            confirming = ""
        }) { Text("确认") } }
    )
}
