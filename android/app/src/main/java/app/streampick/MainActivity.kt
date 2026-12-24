package app.streampick

import android.Manifest
import android.content.ClipboardManager
import android.content.Context
import android.content.Intent
import android.content.SharedPreferences
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.widget.Toast
import androidx.activity.ComponentActivity
import androidx.activity.compose.BackHandler
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalFocusManager
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import kotlinx.coroutines.Job
import kotlinx.coroutines.launch

val Pine = Color(0xFF006655)
val Ink = Color(0xFF102F2A)
val Muted = Color(0xFF58716C)
val Mint = Color(0xFFD4F5E9)
val Paper = Color(0xFFF3F8F6)
val CardShape = RoundedCornerShape(22.dp)

class MainActivity : ComponentActivity() {
    private var incoming by mutableStateOf<Intent?>(null)

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        enableEdgeToEdge()
        if (savedInstanceState == null) incoming = intent
        setContent {
            MaterialTheme(colorScheme = lightColorScheme(
                primary = Pine, onPrimary = Color.White, secondaryContainer = Mint,
                onSecondaryContainer = Pine, onSurface = Ink, onBackground = Ink,
                background = Paper, surface = Color.White, onSurfaceVariant = Muted
            )) {
                App(incoming)
            }
        }
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        incoming = intent
    }
}

fun Context.message(text: String) = Toast.makeText(this, text, Toast.LENGTH_SHORT).show()

@Composable
private fun App(incoming: Intent?) {
    val context = LocalContext.current
    val focus = LocalFocusManager.current
    val library = remember { Library(context.applicationContext) }
    var entries by remember { mutableStateOf(library.all()) }
    DisposableEffect(library) {
        val listener = SharedPreferences.OnSharedPreferenceChangeListener { _, _ -> entries = library.all() }
        library.records.registerOnSharedPreferenceChangeListener(listener)
        onDispose { library.records.unregisterOnSharedPreferenceChangeListener(listener) }
    }
    var tab by rememberSaveable { mutableIntStateOf(0) }
    var text by rememberSaveable { mutableStateOf("") }
    var page by rememberSaveable { mutableStateOf("") }
    var shelf by remember { mutableStateOf(emptyList<Source>()) }
    var player by remember { mutableStateOf<Entry?>(null) }
    var busy by remember { mutableStateOf(false) }
    val scope = rememberCoroutineScope()
    var pending by remember { mutableStateOf<Job?>(null) }
    val notifications = rememberLauncherForActivityResult(ActivityResultContracts.RequestPermission()) { }
    fun go(index: Int) {
        pending?.cancel()
        busy = false
        focus.clearFocus()
        tab = index
    }
    fun inspect(raw: String) {
        val url = urlFrom(raw.trim()) ?: return context.message("请输入完整的 http 或 https 链接")
        go(0)
        text = url
        busy = true
        pending = scope.launch {
            val source = probe(url)
            busy = false
            if (source == null) {
                page = url
                tab = 1
            } else shelf = listOf(source)
        }
    }

    LaunchedEffect(incoming) {
        if (incoming?.action == Intent.ACTION_SEND) {
            shelf = emptyList()
            player = null
            inspect(incoming.getCharSequenceExtra(Intent.EXTRA_TEXT)?.toString().orEmpty())
        } else if (incoming?.getBooleanExtra("library", false) == true) go(2)
    }
    BackHandler(tab != 0) { go(0) }
    val navigation = listOf("首页" to Icons.Default.Home, "浏览" to Icons.Default.Search,
        "下载" to Icons.Default.List, "设置" to Icons.Default.Settings)
    Scaffold(
        modifier = Modifier.imePadding(),
        bottomBar = {
            NavigationBar(containerColor = Color.White, tonalElevation = 0.dp) {
                navigation.forEachIndexed { index, (name, icon) ->
                    NavigationBarItem(selected = tab == index, onClick = { go(index) },
                        icon = { Icon(icon, null) }, label = { Text(name) })
                }
            }
        }
    ) { padding ->
        Box(Modifier.fillMaxSize().padding(padding), contentAlignment = Alignment.TopCenter) {
            when (tab) {
                0 -> Home(text, { text = it }, busy, entries, ::inspect, { go(2) })
                1 -> Browser(page, { page = it }, { shelf = it })
                2 -> DownloadList(entries, library, { player = it }, ::inspect)
                3 -> SettingsPage(library)
            }
        }
    }
    if (shelf.isNotEmpty()) {
        SourceSheet(shelf, { shelf = emptyList() }) { entry ->
            if (library.enqueue(entry)) {
                if (Build.VERSION.SDK_INT >= 33 &&
                    context.checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) != PackageManager.PERMISSION_GRANTED
                ) notifications.launch(Manifest.permission.POST_NOTIFICATIONS)
            } else context.message("此视频已在下载列表中")
            shelf = emptyList()
            go(2)
        }
    }
    player?.let { entry -> Playback(entry) { player = null } }
}

@Composable
fun Heading(text: String, modifier: Modifier = Modifier) {
    Text(text, modifier, color = Ink, fontSize = 21.sp, fontWeight = FontWeight.Bold)
}

@Composable
fun Hint(text: String, modifier: Modifier = Modifier) {
    Text(text, modifier, color = Muted, fontSize = 13.sp, lineHeight = 21.sp)
}

@Composable
fun SourceRow(source: Source, detail: String, modifier: Modifier = Modifier) {
    Row(modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
        Surface(Modifier.size(52.dp), shape = RoundedCornerShape(16.dp), color = Mint) {
            Box(contentAlignment = Alignment.Center) {
                Text(source.kind, color = Pine, fontWeight = FontWeight.Bold, fontSize = 12.sp)
            }
        }
        Column(Modifier.weight(1f).padding(horizontal = 14.dp)) {
            Text(source.title, fontWeight = FontWeight.SemiBold, maxLines = 1, overflow = TextOverflow.Ellipsis)
            Text(detail, color = Muted, fontSize = 13.sp, maxLines = 2, overflow = TextOverflow.Ellipsis)
        }
    }
}

@Composable
private fun SettingsPage(library: Library) {
    val context = LocalContext.current
    var autoMp4 by remember { mutableStateOf(library.autoMp4) }
    var showUpdates by rememberSaveable { mutableStateOf(false) }
    if (showUpdates) UpdateDialog { showUpdates = false }
    LazyColumn(Modifier.widthIn(max = 640.dp).fillMaxSize(), contentPadding = PaddingValues(20.dp),
        verticalArrangement = Arrangement.spacedBy(14.dp)) {
        item { Heading("设置") }
        item {
            Surface(shape = CardShape) {
                ListItem(
                    headlineContent = { Text("下载后自动转 MP4") },
                    supportingContent = { Hint("保留原文件或离线包，副本存入 Download/StreamPick。已是 MP4 的文件会跳过。") },
                    trailingContent = { Switch(checked = autoMp4, onCheckedChange = {
                        library.autoMp4 = it
                        autoMp4 = it
                    }) }
                )
            }
        }
        item {
            Surface(shape = CardShape) {
                Column {
                    ListItem(
                        headlineContent = { Text("检查更新") },
                        supportingContent = { Hint("当前版本 v${BuildConfig.VERSION_NAME}") },
                        leadingContent = { Icon(Icons.Default.Refresh, null, tint = Pine) },
                        modifier = Modifier.clickable { showUpdates = true }
                    )
                    HorizontalDivider(Modifier.padding(horizontal = 16.dp))
                    ListItem(
                        headlineContent = { Text("意见反馈") },
                        supportingContent = { Hint("前往 GitHub 提交公开反馈，请勿填写隐私信息。") },
                        leadingContent = { Icon(Icons.Default.Edit, null, tint = Pine) },
                        modifier = Modifier.clickable {
                            val uri = Uri.parse("https://github.com/$REPO/issues/new").buildUpon()
                                .appendQueryParameter("body", "Android · StreamPick v${BuildConfig.VERSION_NAME}\n\n")
                                .build()
                            runCatching { context.startActivity(Intent(Intent.ACTION_VIEW, uri)) }
                                .onFailure { context.message("无法打开反馈页面，请检查浏览器设置") }
                        }
                    )
                }
            }
        }
    }
}

@Composable
private fun Home(
    text: String, onText: (String) -> Unit, busy: Boolean, entries: List<Entry>,
    inspect: (String) -> Unit, openDownloads: () -> Unit
) {
    val context = LocalContext.current
    LazyColumn(Modifier.widthIn(max = 640.dp).fillMaxSize(), contentPadding = PaddingValues(20.dp),
        verticalArrangement = Arrangement.spacedBy(14.dp)) {
        item {
            Row(verticalAlignment = Alignment.CenterVertically) {
                Image(painterResource(R.drawable.brand), null, Modifier.size(40.dp))
                Spacer(Modifier.width(12.dp))
                Column {
                    Text("拾流", fontSize = 25.sp, fontWeight = FontWeight.Bold, letterSpacing = 2.sp)
                    Hint("StreamPick v${BuildConfig.VERSION_NAME}")
                }
            }
        }
        item {
            Box(Modifier.fillMaxWidth().clip(RoundedCornerShape(28.dp)).background(
                Brush.linearGradient(listOf(Color(0xFF003F39), Color(0xFF078473))))) {
                Box(Modifier.align(Alignment.TopEnd).offset(48.dp, (-35).dp).size(158.dp)
                    .background(Color.White.copy(alpha = 0.05f), CircleShape))
                Icon(Icons.Default.PlayArrow, null, Modifier.align(Alignment.TopEnd)
                    .offset(x = 4.dp, y = 2.dp).size(94.dp), tint = Color.White.copy(alpha = 0.11f))
                Column(Modifier.padding(20.dp), verticalArrangement = Arrangement.spacedBy(12.dp)) {
                    Text("添加视频", color = Color.White, fontWeight = FontWeight.Bold, fontSize = 27.sp)
                    Text("粘贴视频或网页链接，也可以从浏览器分享至拾流。", color = Mint, fontSize = 14.sp)
                    TextField(value = text, onValueChange = onText, enabled = !busy,
                        modifier = Modifier.fillMaxWidth(), shape = RoundedCornerShape(14.dp),
                        singleLine = true, placeholder = { Text("https://…", color = Muted) },
                        trailingIcon = {
                            if (text.isBlank()) {
                                TextButton(onClick = {
                                    val clip = context.getSystemService(ClipboardManager::class.java)?.primaryClip
                                    val value = clip?.takeIf { it.itemCount > 0 }?.getItemAt(0)?.text
                                    if (value.isNullOrBlank()) context.message("剪贴板中没有链接")
                                    else onText(urlFrom(value.toString()) ?: value.toString())
                                }) { Text("粘贴") }
                            } else IconButton(onClick = { onText("") }) { Icon(Icons.Default.Close, "清空") }
                        },
                        keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Uri, imeAction = ImeAction.Go),
                        keyboardActions = KeyboardActions(onGo = { inspect(text) }),
                        colors = TextFieldDefaults.colors(
                            focusedContainerColor = Color.White, unfocusedContainerColor = Color.White,
                            focusedIndicatorColor = Color.Transparent, unfocusedIndicatorColor = Color.Transparent))
                    Button(onClick = { inspect(text) }, enabled = !busy, modifier = Modifier.fillMaxWidth().height(50.dp),
                        shape = RoundedCornerShape(14.dp),
                        colors = ButtonDefaults.buttonColors(containerColor = Color(0xFF99F4D2), contentColor = Ink)) {
                        if (busy) CircularProgressIndicator(Modifier.size(18.dp), strokeWidth = 2.dp)
                        else Icon(Icons.Default.Search, null)
                        Spacer(Modifier.width(8.dp))
                        Text(if (busy) "正在检查链接…" else "查找视频", fontWeight = FontWeight.Bold, fontSize = 16.sp)
                    }
                }
            }
        }
        item {
            Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                Heading("最近下载", Modifier.weight(1f))
                TextButton(onClick = openDownloads) { Text("查看全部") }
            }
        }
        if (entries.isEmpty()) item {
            Surface(shape = CardShape, modifier = Modifier.fillMaxWidth()) {
                Column(Modifier.padding(20.dp), verticalArrangement = Arrangement.spacedBy(12.dp)) {
                    Row(verticalAlignment = Alignment.CenterVertically) {
                        Icon(painterResource(R.drawable.ic_download), null, tint = Pine)
                        Spacer(Modifier.width(10.dp))
                        Text("还没有下载", fontWeight = FontWeight.Bold)
                    }
                    Hint("普通视频文件保存在系统下载目录。HLS 和 DASH 点播视频保存在应用内，可离线播放。")
                }
            }
        }
        items(entries.take(3), key = { it.id }) { entry ->
            Surface(shape = CardShape, modifier = Modifier.clickable(onClick = openDownloads)) {
                SourceRow(entry.source, "${entry.state} · ${entry.location}", Modifier.padding(16.dp))
            }
        }
        item { Hint("仅保存自有或已获授权的点播视频。暂不支持直播、受保护内容或需要浏览器登录凭据的链接。") }
    }
}
