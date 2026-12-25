package app.streampick

import android.graphics.Bitmap
import android.media.MediaMetadataRetriever
import android.net.Uri
import androidx.compose.foundation.Image
import androidx.compose.foundation.gestures.detectDragGestures
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.drawWithContent
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Rect
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.unit.dp
import kotlinx.coroutines.*

private val corners = mapOf(
    "左上" to Rect(.02f, .01f, .40f, .135f),
    "右上" to Rect(.60f, .01f, .98f, .135f),
    "左下" to Rect(.02f, .865f, .40f, .99f),
    "右下" to Rect(.60f, .865f, .98f, .99f)
)

@Composable
internal fun WatermarkDialog(entry: Entry, library: Library, close: () -> Unit) {
    val context = LocalContext.current.applicationContext
    val scope = rememberCoroutineScope()
    var preview by remember { mutableStateOf<Bitmap?>(null) }
    var duration by remember { mutableLongStateOf(0L) }
    var selection by remember { mutableStateOf("抖音") }
    var custom by remember { mutableStateOf(Rect.Zero) }
    var trim by remember { mutableStateOf(false) }
    var error by remember { mutableStateOf("") }
    var export by remember { mutableStateOf<Job?>(null) }
    var progress by remember { mutableIntStateOf(-1) }
    val dual = selection == "抖音"
    val regions = if (dual) listOf(corners.getValue("左上"), corners.getValue("右下"))
        else listOf(corners[selection] ?: custom)
    val end = entry.source.contentDurationMs
    val canTrim = dual && end > 0 && duration - end in 2500L..3500L

    LaunchedEffect(entry.output) {
        try {
            val (length, frame) = withContext(Dispatchers.IO) {
                val reader = MediaMetadataRetriever()
                try {
                    reader.setDataSource(context, Uri.parse(entry.output))
                    val ms = requireNotNull(reader.extractMetadata(
                        MediaMetadataRetriever.METADATA_KEY_DURATION)?.toLongOrNull())
                    require(ms > 0)
                    ms to requireNotNull(reader.getScaledFrameAtTime(0,
                        MediaMetadataRetriever.OPTION_CLOSEST_SYNC, 720, 720))
                } finally {
                    reader.release()
                }
            }
            duration = length
            preview = frame
        } catch (e: CancellationException) {
            throw e
        } catch (_: Exception) {
            error = "无法读取本地 MP4，请检查文件是否完整或已被移动。"
        }
    }

    AlertDialog(
        onDismissRequest = { if (export == null) close() },
        title = { Text("去水印") },
        text = {
            Column(Modifier.fillMaxWidth().verticalScroll(rememberScrollState()),
                verticalArrangement = Arrangement.spacedBy(8.dp)) {
                if (export != null) {
                    if (progress < 0) LinearProgressIndicator(Modifier.fillMaxWidth())
                    else LinearProgressIndicator(progress = { progress / 100f }, modifier = Modifier.fillMaxWidth())
                    Hint(when (progress) {
                        -1 -> "正在准备视频…"
                        100 -> "正在保存副本…"
                        else -> "正在处理视频 $progress%"
                    })
                    Hint("请保持当前页面，离开或旋转屏幕可能中断导出。")
                } else if (preview != null) {
                    RegionPreview(requireNotNull(preview), regions) {
                        custom = it
                        selection = "自选"
                    }
                    Hint("在画面上拖动框选固定区域，或选择预设位置。")
                    Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                        FilterChip(selected = dual, onClick = { selection = "抖音" },
                            label = { Text("抖音") })
                        Spacer(Modifier.width(10.dp))
                        Hint("从左上开始，每 5 秒与右下交替")
                    }
                    Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.SpaceBetween) {
                        corners.keys.forEach { label ->
                            FilterChip(selected = selection == label, onClick = { selection = label },
                                label = { Text(label) })
                        }
                    }
                    if (canTrim) Row(verticalAlignment = Alignment.CenterVertically) {
                        Checkbox(checked = trim, onCheckedChange = { trim = it })
                        Text("同时裁去约 3 秒片尾")
                    }
                    Hint("仅处理你有权编辑的视频。框内用周围像素填补，可能留下模糊痕迹。原片保留。")
                } else if (error.isEmpty()) LinearProgressIndicator(Modifier.fillMaxWidth())
                if (error.isNotEmpty()) Text(error, color = MaterialTheme.colorScheme.error)
            }
        },
        dismissButton = {
            TextButton(onClick = { export?.cancel() ?: close() }) {
                Text(if (export == null) "返回" else "取消导出")
            }
        },
        confirmButton = {
            if (export == null && preview != null) Button(onClick = {
                progress = -1
                error = ""
                export = scope.launch {
                    try {
                        exportWatermarkCopy(context, library, entry, regions,
                            if (canTrim && trim) end else null) { progress = it }
                        context.message("已将去水印副本保存到 Download/StreamPick")
                        close()
                    } catch (e: CancellationException) {
                        throw e
                    } catch (_: Exception) {
                        error = "导出失败，请检查可用空间、原文件及设备对视频格式的支持。"
                    } finally {
                        export = null
                    }
                }
            }) { Text("导出副本") }
        }
    )
}

@Composable
private fun RegionPreview(frame: Bitmap, regions: List<Rect>, select: (Rect) -> Unit) {
    val selectionColor = MaterialTheme.colorScheme.primary
    val ratio = frame.width.toFloat() / frame.height
    BoxWithConstraints(Modifier.fillMaxWidth(), contentAlignment = Alignment.Center) {
        Image(frame.asImageBitmap(), "水印区域预览",
            Modifier.width(minOf(maxWidth, 240.dp * ratio)).aspectRatio(ratio)
                .pointerInput(frame) {
                    var start = Offset.Zero
                    fun normalized(p: Offset) = Offset(
                        (p.x / size.width).coerceIn(0f, 1f), (p.y / size.height).coerceIn(0f, 1f))
                    detectDragGestures(onDragStart = { start = normalized(it) }) { change, _ ->
                        change.consume()
                        val p = normalized(change.position)
                        val box = Rect(minOf(start.x, p.x), minOf(start.y, p.y),
                            maxOf(start.x, p.x), maxOf(start.y, p.y))
                        if (box.width >= .02f && box.height >= .015f) select(box)
                    }
                }.drawWithContent {
                    drawContent()
                    regions.forEach {
                        val pos = Offset(it.left * size.width, it.top * size.height)
                        val area = Size(it.width * size.width, it.height * size.height)
                        drawRect(selectionColor.copy(alpha = .32f), pos, area)
                        drawRect(Color.White, pos, area, style = Stroke(1.5.dp.toPx()))
                    }
                })
    }
}
