package app.streampick

import android.content.Context
import android.content.Intent
import android.content.pm.ActivityInfo
import android.content.res.Configuration
import android.net.Uri
import android.os.Bundle
import android.view.View
import androidx.activity.ComponentActivity
import androidx.activity.SystemBarStyle
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.*
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Close
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalConfiguration
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.viewinterop.AndroidView
import androidx.core.view.WindowCompat
import androidx.core.view.WindowInsetsCompat
import androidx.core.view.WindowInsetsControllerCompat
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.LifecycleEventObserver
import androidx.media3.common.*
import androidx.media3.common.util.RepeatModeUtil
import androidx.media3.datasource.cache.CacheDataSource
import androidx.media3.exoplayer.ExoPlayer
import androidx.media3.exoplayer.source.DefaultMediaSourceFactory
import androidx.media3.ui.AspectRatioFrameLayout
import androidx.media3.ui.PlayerView

fun Context.openExternally(entry: Entry) {
    val intent = Intent(Intent.ACTION_VIEW)
        .setDataAndType(Uri.parse(entry.output), entry.source.mime)
        .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
    runCatching { startActivity(intent) }.onFailure { message("找不到文件或可用播放器") }
}

class PlaybackActivity : ComponentActivity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        val library = Library(applicationContext)
        val entry = intent.getStringExtra("id")?.let(library::read)
        if (entry == null || !entry.complete) {
            message("视频已不可用")
            finish()
            return
        }
        val dark = SystemBarStyle.dark(android.graphics.Color.TRANSPARENT)
        enableEdgeToEdge(statusBarStyle = dark, navigationBarStyle = dark)
        WindowCompat.getInsetsController(window, window.decorView).apply {
            systemBarsBehavior = WindowInsetsControllerCompat.BEHAVIOR_SHOW_TRANSIENT_BARS_BY_SWIPE
            hide(WindowInsetsCompat.Type.systemBars())
        }
        setContent {
            MaterialTheme(colorScheme = darkColorScheme()) {
                var attempt by remember { mutableIntStateOf(0) }
                key(attempt) { Playback(entry, library) { attempt++ } }
            }
        }
    }

    @Composable
    private fun Playback(entry: Entry, library: Library, retry: () -> Unit) {
        var error by remember { mutableStateOf<String?>(null) }
        var controls by remember { mutableStateOf(true) }
        var muted by remember { mutableStateOf(false) }
        var zoom by remember { mutableStateOf(false) }
        var player by remember { mutableStateOf<ExoPlayer?>(null) }
        val landscape = LocalConfiguration.current.orientation == Configuration.ORIENTATION_LANDSCAPE

        DisposableEffect(entry.id) {
            val cache = if (entry.source.stream) runCatching { entry.cache(applicationContext) }.getOrNull() else null
            var ready = false
            fun save() {
                val video = player ?: return
                if (!ready) return
                val position = video.currentPosition
                val finished = video.playbackState == Player.STATE_ENDED ||
                    (video.duration > 0 && video.duration - position < 2_000)
                library.savePosition(entry, if (finished || position < 1_000) 0 else position)
            }
            val listener = object : Player.Listener {
                override fun onPlaybackStateChanged(state: Int) {
                    if (state == Player.STATE_READY) ready = true
                    if (state == Player.STATE_ENDED) save()
                }

                override fun onPlayerError(failure: PlaybackException) {
                    error = when (failure.errorCode) {
                        PlaybackException.ERROR_CODE_DECODING_FORMAT_UNSUPPORTED,
                        PlaybackException.ERROR_CODE_DECODING_FAILED -> "设备无法解码这个视频。"
                        else -> if (entry.source.stream) "离线包不可用或分片缺失，请重新下载。"
                                else "请检查视频文件是否已移动、删除或损坏。"
                    }
                }
            }
            try {
                val builder = ExoPlayer.Builder(this@PlaybackActivity)
                    .setSeekBackIncrementMs(10_000).setSeekForwardIncrementMs(10_000)
                    .setAudioAttributes(AudioAttributes.DEFAULT, true)
                    .setHandleAudioBecomingNoisy(true)
                val media = if (entry.source.stream) {
                    // Never fetch missing segments, even when the device is online.
                    val local = CacheDataSource.Factory().setCache(checkNotNull(cache))
                        .setUpstreamDataSourceFactory(null).setCacheWriteDataSinkFactory(null)
                    builder.setMediaSourceFactory(DefaultMediaSourceFactory(local))
                    entry.request().toMediaItem()
                } else MediaItem.fromUri(entry.output)
                val video = builder.build()
                player = video
                video.addListener(listener)
                video.setMediaItem(media, library.position(entry))
                video.prepare()
                video.play()
            } catch (_: Exception) {
                error = if (entry.source.stream) "无法打开离线包，请稍后重试。" else "无法打开本地视频。"
            }
            val observer = LifecycleEventObserver { _, event ->
                if (event == Lifecycle.Event.ON_STOP) {
                    player?.pause()
                    save()
                }
            }
            lifecycle.addObserver(observer)
            onDispose {
                lifecycle.removeObserver(observer)
                save()
                player?.removeListener(listener)
                player?.release()
                cache?.release()
            }
        }

        Box(Modifier.fillMaxSize().background(Color.Black).displayCutoutPadding()) {
            val video = player
            val failure = error
            if (failure != null) {
                Column(Modifier.align(Alignment.Center).padding(20.dp),
                    horizontalAlignment = Alignment.CenterHorizontally,
                    verticalArrangement = Arrangement.spacedBy(12.dp)) {
                    Text("无法播放", style = MaterialTheme.typography.titleLarge, color = Color.White)
                    Text(failure, color = Color.LightGray)
                    Row(horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                        if (!entry.source.stream) OutlinedButton(onClick = { openExternally(entry) }) {
                            Text("用其他应用打开")
                        }
                        Button(onClick = retry) { Text("重试") }
                    }
                }
            } else if (video != null) {
                AndroidView(
                    factory = { context ->
                        PlayerView(context).apply {
                            this.player = video
                            setShowNextButton(false)
                            setShowPreviousButton(false)
                            setShowSubtitleButton(true)
                            setRepeatToggleModes(RepeatModeUtil.REPEAT_TOGGLE_MODE_ONE)
                            setShowBuffering(PlayerView.SHOW_BUFFERING_WHEN_PLAYING)
                            setControllerVisibilityListener(PlayerView.ControllerVisibilityListener {
                                controls = it == View.VISIBLE
                            })
                        }
                    },
                    update = {
                        it.resizeMode = if (zoom) AspectRatioFrameLayout.RESIZE_MODE_ZOOM
                            else AspectRatioFrameLayout.RESIZE_MODE_FIT
                        video.volume = if (muted) 0f else 1f
                    },
                    onRelease = { it.player = null },
                    modifier = Modifier.fillMaxSize()
                )
            }
            if (controls || failure != null) {
                Row(Modifier.fillMaxWidth().background(Brush.verticalGradient(
                    listOf(Color.Black.copy(alpha = .7f), Color.Transparent))).padding(6.dp),
                    verticalAlignment = Alignment.CenterVertically) {
                    IconButton(onClick = { finish() }) { Icon(Icons.Default.Close, "关闭播放", tint = Color.White) }
                    Text(entry.source.title, Modifier.weight(1f), maxLines = 1, overflow = TextOverflow.Ellipsis,
                        color = Color.White, style = MaterialTheme.typography.titleMedium)
                    if (failure == null) {
                        IconButton(onClick = { muted = !muted }) {
                            Icon(painterResource(if (muted) R.drawable.ic_mute else R.drawable.ic_volume),
                                if (muted) "取消静音" else "静音", tint = Color.White)
                        }
                        IconButton(onClick = { zoom = !zoom }) {
                            Icon(painterResource(if (zoom) R.drawable.ic_fit else R.drawable.ic_zoom),
                                if (zoom) "适应屏幕" else "填满屏幕", tint = Color.White)
                        }
                        IconButton(onClick = {
                            requestedOrientation = if (landscape) ActivityInfo.SCREEN_ORIENTATION_SENSOR_PORTRAIT
                                else ActivityInfo.SCREEN_ORIENTATION_SENSOR_LANDSCAPE
                        }) {
                            Icon(painterResource(R.drawable.ic_rotate), "旋转屏幕", tint = Color.White)
                        }
                    }
                }
            }
        }
    }
}
