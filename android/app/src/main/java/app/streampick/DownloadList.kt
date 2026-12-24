package app.streampick

import android.app.DownloadManager
import android.content.Intent
import android.net.Uri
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
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.viewinterop.AndroidView
import androidx.compose.ui.window.Dialog
import androidx.compose.ui.window.DialogProperties
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.LifecycleEventObserver
import androidx.media3.common.MediaItem
import androidx.media3.common.PlaybackException
import androidx.media3.common.Player
import androidx.media3.datasource.cache.CacheDataSource
import androidx.media3.exoplayer.ExoPlayer
import androidx.media3.exoplayer.source.DefaultMediaSourceFactory
import androidx.media3.ui.PlayerView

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
    LazyColumn(Modifier.widthIn(max = 640.dp).fillMaxSize(), contentPadding = PaddingValues(18.dp),
        verticalArrangement = Arrangement.spacedBy(12.dp)) {
        item {
            Row(verticalAlignment = Alignment.CenterVertically) {
                Heading("下载与资料库", Modifier.weight(1f))
                IconButton(onClick = {
                    runCatching { context.startActivity(Intent(DownloadManager.ACTION_VIEW_DOWNLOADS)) }
                        .onFailure { context.message("请在系统文件管理器中打开下载目录") }
                }) { Icon(painter = androidx.compose.ui.res.painterResource(R.drawable.ic_download),
                    contentDescription = "查看系统下载目录") }
            }
        }
        item {
            Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.SpaceBetween) {
                listOf("全部", "任务", "文件", "离线").forEachIndexed { index, name ->
                    FilterChip(selected = index == filter, onClick = { filter = index }, label = { Text(name) })
                }
            }
        }
        if (shown.isEmpty()) item {
            Surface(Modifier.fillMaxWidth(), shape = CardShape) {
                Column(Modifier.padding(24.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                    Text("这里还没有内容", fontWeight = FontWeight.Bold)
                    Hint("在首页粘贴链接，或在浏览页播放视频后点击检测。")
                }
            }
        }
        items(shown, key = { it.id }) { entry ->
            EntryCard(entry, library, play, inspect, { editing = entry }, { exportId = entry.id })
        }
    }
    editing?.let { WatermarkDialog(it, library) { editing = null } }
    entries.firstOrNull { it.id == exportId && it.complete }?.let { entry ->
        ExportDialog(entry, library) { exportId = null }
    }
}

@Composable
private fun EntryCard(entry: Entry, library: Library, play: (Entry) -> Unit,
                      inspect: (String) -> Unit, edit: () -> Unit, export: () -> Unit) {
    val context = LocalContext.current
    var confirming by remember { mutableStateOf("") }
    val delete = if (entry.complete) "删除本地内容" else "取消任务"
    Surface(shape = CardShape) {
        Column(Modifier.fillMaxWidth().padding(16.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
            SourceRow(entry.source, entry.source.host)
            if (entry.tracks.isNotBlank()) Hint(entry.tracks)
            val pct = if (entry.progress >= 0 && !entry.complete) " ${entry.progress}%" else ""
            Hint("${entry.state}$pct · ${bytes(entry.downloaded)} · ${entry.location}")
            if (!entry.complete) {
                if (entry.progress >= 0) LinearProgressIndicator(
                    progress = { (entry.progress / 100f).coerceIn(0f, 1f) }, modifier = Modifier.fillMaxWidth())
                else if (!entry.stopped) LinearProgressIndicator(Modifier.fillMaxWidth())
            }
            if (entry.error.isNotBlank()) Text(entry.error, color = MaterialTheme.colorScheme.error)
            if (entry.state != "删除中") Row(verticalAlignment = Alignment.CenterVertically) {
                when {
                    entry.converting -> {
                        Hint("原视频已保存", Modifier.weight(1f))
                        TextButton(onClick = { library.cancelConversion(entry) },
                            enabled = entry.state != "正在取消转换") { Text("取消转换") }
                    }
                    entry.complete -> {
                        Button(onClick = { play(entry) }) { Text(if (entry.source.stream) "离线播放" else "播放") }
                        if (!entry.source.stream) {
                            TextButton(onClick = {
                                val intent = Intent(Intent.ACTION_VIEW)
                                    .setDataAndType(Uri.parse(entry.output), entry.source.mime)
                                    .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                                runCatching { context.startActivity(intent) }
                                    .onFailure { context.message("找不到文件或可用播放器") }
                            }) { Text("打开") }
                            TextButton(onClick = { confirming = "移除记录" }) { Text("移除记录") }
                        }
                    }
                    entry.stopped -> {
                        Button(onClick = { library.enqueue(entry) }) {
                            Text(if (entry.state == "失败") "重试" else "继续")
                        }
                        TextButton(onClick = { inspect(entry.source.url) }) { Text("重新选择") }
                    }
                    else -> OutlinedButton(onClick = { library.pause(entry) }) { Text("暂停") }
                }
                if (!entry.converting) {
                    Spacer(Modifier.weight(1f))
                    IconButton(onClick = { confirming = delete }) { Icon(Icons.Default.Delete, delete, tint = Muted) }
                }
            }
            if (entry.complete) Row(horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                OutlinedButton(onClick = export, modifier = Modifier.weight(1f)) { Text("导出视频") }
                if (entry.source.mime == "video/mp4" && entry.output.isNotBlank()) {
                    OutlinedButton(onClick = edit, modifier = Modifier.weight(1f)) { Text("去水印") }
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

@Composable
fun Playback(entry: Entry, close: () -> Unit) {
    val context = LocalContext.current
    val lifecycle = (context as MainActivity).lifecycle
    val cache = remember(entry.id) {
        if (entry.source.stream) runCatching { entry.cache(context) }.getOrNull() else null
    }
    if (entry.source.stream && cache == null) {
        LaunchedEffect(entry.id) {
            context.message("无法打开离线包，请稍后重试")
            close()
        }
        return
    }
    var error by remember { mutableStateOf(false) }
    val player = remember(entry.id) {
        val builder = ExoPlayer.Builder(context)
        if (cache != null) {
            // A missing segment must fail locally, never silently fetch it from the network.
            val local = CacheDataSource.Factory().setCache(cache)
                .setUpstreamDataSourceFactory(null).setCacheWriteDataSinkFactory(null)
            builder.setMediaSourceFactory(DefaultMediaSourceFactory(local))
        }
        builder.build().apply {
            addListener(object : Player.Listener {
                override fun onPlayerError(failure: PlaybackException) { error = true }
            })
            setMediaItem(if (cache != null) entry.request().toMediaItem() else MediaItem.fromUri(entry.output))
            prepare()
            playWhenReady = true
        }
    }
    DisposableEffect(player) {
        val observer = LifecycleEventObserver { _, event -> if (event == Lifecycle.Event.ON_STOP) player.pause() }
        lifecycle.addObserver(observer)
        onDispose {
            lifecycle.removeObserver(observer)
            player.release()
            cache?.release()
        }
    }
    Dialog(onDismissRequest = close, properties = DialogProperties(usePlatformDefaultWidth = false)) {
        Surface(shape = CardShape, modifier = Modifier.fillMaxWidth().padding(12.dp)) {
            Column(Modifier.padding(12.dp)) {
                Row(verticalAlignment = Alignment.CenterVertically) {
                    Text(entry.source.title, Modifier.weight(1f), maxLines = 1)
                    IconButton(onClick = close) { Icon(Icons.Default.Close, "关闭") }
                }
                if (error) Hint("无法播放。请检查本地文件是否完整，或删除后重新下载。")
                else AndroidView(factory = { PlayerView(it).apply { this.player = player } },
                    modifier = Modifier.fillMaxWidth().aspectRatio(16f / 9))
            }
        }
    }
}
