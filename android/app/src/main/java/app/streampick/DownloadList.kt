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
import androidx.compose.foundation.shape.RoundedCornerShape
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
fun DownloadList(entries: List<Entry>, library: Library, play: (Entry) -> Unit,
                 inspect: (String) -> Unit, addVideo: () -> Unit) {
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
    val (tasks, saved) = shown.partition { !it.complete }
    Column(Modifier.widthIn(max = 720.dp).fillMaxSize()) {
        PageBar("下载") {
            IconButton(onClick = {
                runCatching { context.startActivity(Intent(DownloadManager.ACTION_VIEW_DOWNLOADS)) }
                    .onFailure { context.message("请在系统文件管理器中打开下载目录") }
            }) { Icon(painterResource(R.drawable.ic_folder), "查看系统下载目录") }
        }
        TabRow(selectedTabIndex = filter) {
            listOf("全部", "任务", "文件", "离线").forEachIndexed { index, name ->
                Tab(selected = index == filter, onClick = { filter = index }, text = { Text(name) },
                    selectedContentColor = MaterialTheme.colorScheme.primary,
                    unselectedContentColor = MaterialTheme.colorScheme.onSurfaceVariant)
            }
        }
        key(filter) {
            LazyColumn(Modifier.fillMaxSize(), contentPadding = PaddingValues(bottom = 16.dp)) {
                if (shown.isEmpty()) item {
                    EmptyDownloads(listOf("还没有下载", "没有未完成的任务", "暂无视频文件", "暂无离线视频")[filter],
                        when (filter) {
                            1 -> "正在下载、暂停和失败的任务会显示在这里。"
                            2 -> "视频文件保存在系统下载目录的 StreamPick 文件夹。"
                            3 -> "保存的 HLS 和 DASH 离线包可以在这里播放。"
                            else -> "粘贴视频链接或从网页导入，下载后就能在这里播放。"
                        }, addVideo)
                }
                listOf("未完成" to tasks, "已保存" to saved).forEach { (title, group) ->
                    if (group.isNotEmpty()) {
                        item(key = title) {
                            Text("$title · ${group.size}", Modifier.padding(start = 16.dp, top = 24.dp, bottom = 8.dp),
                                style = MaterialTheme.typography.titleSmall, color = MaterialTheme.colorScheme.primary)
                        }
                        items(group, key = { it.id }) { entry ->
                            DownloadRow(entry, library, play, inspect, { editing = entry }, { exportId = entry.id })
                        }
                    }
                }
            }
        }
    }
    editing?.let { WatermarkDialog(it, library) { editing = null } }
    entries.firstOrNull { it.id == exportId && it.complete }?.let { entry ->
        ExportDialog(entry, library) { exportId = null }
    }
}

@Composable
private fun EmptyDownloads(title: String, detail: String, addVideo: () -> Unit) {
    val colors = MaterialTheme.colorScheme
    Column(Modifier.fillMaxWidth().padding(horizontal = 32.dp, vertical = 56.dp),
        horizontalAlignment = Alignment.CenterHorizontally) {
        Icon(painterResource(R.drawable.ic_download), null,
            Modifier.background(colors.secondaryContainer, CircleShape).padding(20.dp).size(36.dp),
            tint = colors.onSecondaryContainer)
        Spacer(Modifier.height(20.dp))
        Text(title, style = MaterialTheme.typography.titleLarge, textAlign = TextAlign.Center)
        Spacer(Modifier.height(8.dp))
        Text(detail, modifier = Modifier.widthIn(max = 320.dp), style = MaterialTheme.typography.bodyMedium,
            textAlign = TextAlign.Center, color = colors.onSurfaceVariant)
        Spacer(Modifier.height(24.dp))
        FilledTonalButton(onClick = addVideo, modifier = Modifier.heightIn(min = 48.dp)) {
            Icon(Icons.Default.Add, null, Modifier.size(20.dp))
            Spacer(Modifier.width(8.dp))
            Text("添加视频")
        }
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
    Box(modifier.clip(RoundedCornerShape(28.dp, 28.dp, 72.dp, 28.dp))
        .background(MaterialTheme.colorScheme.surfaceContainer)) {
        image?.let { Image(it.asImageBitmap(), null, Modifier.fillMaxSize(), contentScale = ContentScale.Crop,
            alignment = Alignment.CenterEnd) }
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
        Icon(Icons.Default.PlayArrow, "播放",
            Modifier.size(30.dp).background(Color.Black.copy(alpha = .55f), CircleShape).padding(3.dp),
            tint = Color.White)
    }
}

@Composable
fun VideoRow(entry: Entry, onClick: (() -> Unit)?, actions: (@Composable () -> Unit)? = null) {
    val info = listOfNotNull(entry.source.kind, entry.tracks.takeIf { it.isNotBlank() },
        bytes(entry.downloaded), if (entry.source.stream) "离线" else null).joinToString(" · ")
    val status = entry.state + if (entry.progress >= 0) " ${entry.progress}%" else ""
    val colors = MaterialTheme.colorScheme
    val interaction = if (onClick != null) Modifier.clickable(onClick = onClick) else Modifier
    Column(interaction.fillMaxWidth().padding(start = 16.dp, end = if (actions == null) 16.dp else 4.dp,
        top = 12.dp, bottom = 12.dp)) {
        Row(verticalAlignment = Alignment.CenterVertically) {
            if (entry.complete) Thumbnail(entry)
            Column(Modifier.weight(1f).padding(start = if (entry.complete) 14.dp else 0.dp, end = 4.dp)) {
                Text(entry.source.title, style = MaterialTheme.typography.titleMedium,
                    maxLines = 2, overflow = TextOverflow.Ellipsis)
                Spacer(Modifier.height(4.dp))
                Text(if (entry.complete) info else "$status · ${entry.source.kind} · ${bytes(entry.downloaded)}",
                    style = MaterialTheme.typography.bodyMedium, color = colors.onSurfaceVariant,
                    maxLines = 2, overflow = TextOverflow.Ellipsis)
            }
            actions?.invoke()
        }
        if (!entry.complete && entry.state != "删除中") {
            val track = Modifier.fillMaxWidth().padding(top = 10.dp, end = if (actions == null) 0.dp else 12.dp)
            if (entry.progress >= 0) LinearProgressIndicator(
                progress = { (entry.progress / 100f).coerceIn(0f, 1f) }, modifier = track,
                color = if (entry.stopped) colors.onSurfaceVariant else colors.primary)
            else if (!entry.stopped) LinearProgressIndicator(track)
        }
        if (entry.error.isNotBlank()) Text(entry.error, Modifier.padding(top = 8.dp, end = 12.dp),
            style = MaterialTheme.typography.bodyMedium, color = colors.error)
    }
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
                FilledTonalIconButton(onClick = action) {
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
