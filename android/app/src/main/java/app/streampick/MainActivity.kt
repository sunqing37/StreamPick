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
import androidx.compose.material.icons.automirrored.filled.ArrowForward
import androidx.compose.foundation.Image
import androidx.compose.foundation.isSystemInDarkTheme
import androidx.compose.foundation.background
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.automirrored.filled.ArrowBack
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.foundation.clickable
import androidx.compose.foundation.selection.toggleable
import androidx.compose.ui.semantics.Role
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalFocusManager
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import kotlinx.coroutines.Job
import kotlinx.coroutines.launch

@Composable
private fun appColors(): ColorScheme {
    val context = LocalContext.current
    return if (isSystemInDarkTheme()) {
        val base = if (Build.VERSION.SDK_INT >= 31) dynamicDarkColorScheme(context) else darkColorScheme()
        base.copy(
            primary = Color(0xFF6EDBC6), onPrimary = Color(0xFF00382E),
            primaryContainer = Color(0xFF143B35), onPrimaryContainer = Color(0xFFB2F3E4),
            secondaryContainer = Color(0xFF18443E), onSecondaryContainer = Color(0xFF9CE9D9),
            surface = Color(0xFF0F1716), background = Color(0xFF0F1716),
            surfaceContainer = Color(0xFF1B2523), surfaceContainerLowest = Color(0xFF0C1312),
            surfaceContainerHigh = Color(0xFF25312F), surfaceContainerHighest = Color(0xFF303C39),
            outlineVariant = Color(0xFF3E4D49),
            onSurface = Color(0xFFEEF4F3), onSurfaceVariant = Color(0xFFA7B9B7)
        )
    } else {
        val base = if (Build.VERSION.SDK_INT >= 31) dynamicLightColorScheme(context) else lightColorScheme()
        base.copy(
            primary = Color(0xFF006B5D), onPrimary = Color.White,
            primaryContainer = Color(0xFFDFF6EE), onPrimaryContainer = Color(0xFF004238),
            secondaryContainer = Color(0xFFD5F3EA), onSecondaryContainer = Color(0xFF006457),
            surface = Color(0xFFFAFCFA), background = Color(0xFFFAFCFA),
            surfaceContainer = Color(0xFFEDF3F0), surfaceContainerLowest = Color.White,
            surfaceContainerHigh = Color(0xFFE7EFEB), surfaceContainerHighest = Color(0xFFE0EAE6),
            outlineVariant = Color(0xFFC9D5D0),
            onSurface = Color(0xFF17252C), onSurfaceVariant = Color(0xFF4B5F5A)
        )
    }
}

class MainActivity : ComponentActivity() {
    private var incoming by mutableStateOf<Intent?>(null)

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        enableEdgeToEdge()
        if (savedInstanceState == null) incoming = intent
        setContent {
            MaterialTheme(colorScheme = appColors()) { App(incoming) }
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
    fun play(entry: Entry) {
        context.startActivity(Intent(context, PlaybackActivity::class.java).putExtra("id", entry.id))
    }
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
            inspect(incoming.getCharSequenceExtra(Intent.EXTRA_TEXT)?.toString().orEmpty())
        } else if (incoming?.getBooleanExtra("library", false) == true) go(2)
    }
    BackHandler(tab != 0) { go(0) }
    val navigation = listOf("首页", "浏览", "下载")
    val colors = MaterialTheme.colorScheme
    BoxWithConstraints(Modifier.fillMaxSize()) {
        val wide = maxWidth >= 600.dp
        val destinations: @Composable (RowScope?) -> Unit = { row ->
            navigation.forEachIndexed { index, name ->
                val graphic: @Composable () -> Unit = {
                    when (index) {
                        0 -> Icon(Icons.Default.Home, null)
                        1 -> Icon(painterResource(R.drawable.ic_browser), null)
                        else -> Icon(painterResource(R.drawable.ic_download), null)
                    }
                }
                if (row == null) NavigationRailItem(selected = tab == index, onClick = { go(index) },
                    icon = graphic, label = { Text(name) })
                else with(row) {
                    NavigationBarItem(selected = tab == index, onClick = { go(index) },
                        icon = graphic, label = { Text(name) },
                        colors = NavigationBarItemDefaults.colors(
                            selectedTextColor = colors.primary, selectedIconColor = colors.primary,
                            unselectedIconColor = colors.onSurfaceVariant, unselectedTextColor = colors.onSurfaceVariant
                        ))
                }
            }
        }
        Scaffold(
            modifier = Modifier.imePadding(),
            bottomBar = {
                if (!wide && tab != 3) NavigationBar(containerColor = colors.surfaceContainer,
                    tonalElevation = 0.dp) { destinations(this) }
            }
        ) { padding ->
            Row(Modifier.fillMaxSize().padding(padding).consumeWindowInsets(padding)) {
                if (wide && tab != 3) NavigationRail(containerColor = colors.surfaceContainer) {
                    Spacer(Modifier.height(12.dp))
                    destinations(null)
                }
                Box(Modifier.weight(1f).fillMaxHeight(), contentAlignment = Alignment.TopCenter) {
                    when (tab) {
                        0 -> Home(text, { text = it }, busy, entries, ::inspect, { go(1) }, { go(2) }, { go(3) }, ::play)
                        1 -> Browser(page, { page = it }, { shelf = it })
                        2 -> DownloadList(entries, library, ::play, ::inspect) { go(0) }
                        3 -> SettingsPage(library) { go(0) }
                    }
                }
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
}

@Composable
fun Heading(text: String, modifier: Modifier = Modifier) {
    Text(text, modifier, style = MaterialTheme.typography.titleLarge)
}

@Composable
fun Hint(text: String, modifier: Modifier = Modifier) {
    Text(text, modifier, color = MaterialTheme.colorScheme.onSurfaceVariant,
        style = MaterialTheme.typography.bodyMedium)
}

@Composable
fun SourceRow(source: Source, detail: String, modifier: Modifier = Modifier) {
    Row(modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
        Surface(Modifier.defaultMinSize(52.dp, 48.dp), shape = MaterialTheme.shapes.medium,
            color = MaterialTheme.colorScheme.secondaryContainer) {
            Box(contentAlignment = Alignment.Center) {
                Text(source.kind, Modifier.padding(6.dp), style = MaterialTheme.typography.labelLarge)
            }
        }
        Column(Modifier.weight(1f).padding(horizontal = 14.dp)) {
            Text(source.title, style = MaterialTheme.typography.titleMedium, maxLines = 2, overflow = TextOverflow.Ellipsis)
            Text(detail, color = MaterialTheme.colorScheme.onSurfaceVariant, style = MaterialTheme.typography.bodyMedium,
                maxLines = 1, overflow = TextOverflow.Ellipsis)
        }
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun PageBar(title: String, actions: @Composable RowScope.() -> Unit = {}) {
    TopAppBar(title = {
        Text(title, style = MaterialTheme.typography.headlineSmall, fontWeight = FontWeight.Bold)
    }, actions = actions, windowInsets = WindowInsets(0))
}

@Composable
private fun SettingsPage(library: Library, back: () -> Unit) {
    val context = LocalContext.current
    var autoMp4 by remember { mutableStateOf(library.autoMp4) }
    var showUpdates by rememberSaveable { mutableStateOf(false) }
    if (showUpdates) UpdateDialog { showUpdates = false }
    LazyColumn(Modifier.widthIn(max = 720.dp).fillMaxSize()) {
        item {
            Row(Modifier.heightIn(min = 64.dp).padding(horizontal = 4.dp), verticalAlignment = Alignment.CenterVertically) {
                IconButton(onClick = back) { Icon(Icons.AutoMirrored.Filled.ArrowBack, "返回") }
                Heading("设置", Modifier.padding(start = 8.dp))
            }
        }
        item { SectionTitle("下载") }
        item {
            ListItem(
                headlineContent = { Text("下载后自动转 MP4") },
                supportingContent = { Text("保留原视频，MP4 副本存入 Download/StreamPick。已有 MP4 文件会跳过转换。") },
                leadingContent = { Icon(painterResource(R.drawable.ic_download), null) },
                trailingContent = { Switch(checked = autoMp4, onCheckedChange = null) },
                modifier = Modifier.toggleable(value = autoMp4, role = Role.Switch) {
                    library.autoMp4 = it
                    autoMp4 = it
                }
            )
        }
        item { HorizontalDivider(Modifier.padding(vertical = 12.dp)) }
        item { SectionTitle("关于拾流") }
        item {
            ListItem(
                headlineContent = { Text("检查更新") },
                supportingContent = { Text("当前版本 v${BuildConfig.VERSION_NAME}") },
                leadingContent = { Icon(Icons.Default.Refresh, null) },
                modifier = Modifier.clickable { showUpdates = true }
            )
        }
        item {
            ListItem(
                headlineContent = { Text("意见反馈") },
                supportingContent = { Text("反馈会在 GitHub 公开，请勿填写隐私信息。") },
                leadingContent = { Icon(Icons.Default.Edit, null) },
                modifier = Modifier.clickable {
                    val uri = Uri.parse("https://github.com/$REPO/issues/new").buildUpon()
                        .appendQueryParameter("body", "Android · StreamPick v${BuildConfig.VERSION_NAME}\n\n").build()
                    runCatching { context.startActivity(Intent(Intent.ACTION_VIEW, uri)) }
                        .onFailure { context.message("无法打开反馈页面，请检查浏览器设置") }
                }
            )
        }
    }
}

@Composable
private fun SectionTitle(text: String) {
    Text(text, Modifier.padding(horizontal = 16.dp, vertical = 12.dp),
        style = MaterialTheme.typography.titleSmall, color = MaterialTheme.colorScheme.primary)
}

@Composable
private fun Home(
    text: String, onText: (String) -> Unit, busy: Boolean, entries: List<Entry>,
    inspect: (String) -> Unit, browse: () -> Unit, openDownloads: () -> Unit, settings: () -> Unit, play: (Entry) -> Unit
) {
    val colors = MaterialTheme.colorScheme
    Column(Modifier.widthIn(max = if (entries.isEmpty()) 1100.dp else 720.dp).fillMaxSize()) {
        Row(Modifier.fillMaxWidth().padding(start = 20.dp, end = 8.dp, top = 8.dp, bottom = 8.dp),
            verticalAlignment = Alignment.CenterVertically) {
            Image(painterResource(R.drawable.brand), null, Modifier.size(32.dp))
            Text("拾流", Modifier.weight(1f).padding(start = 10.dp), style = MaterialTheme.typography.titleLarge,
                fontWeight = FontWeight.Bold)
            IconButton(onClick = settings) { Icon(Icons.Default.Settings, "设置", tint = colors.onSurfaceVariant) }
        }
        if (entries.isEmpty()) {
            BoxWithConstraints(Modifier.fillMaxSize(), contentAlignment = Alignment.Center) {
                val split = maxWidth >= 740.dp
                val showArt = maxHeight >= 500.dp
                val artHeight = (maxHeight - 388.dp).coerceIn(144.dp, 300.dp)
                val form: @Composable () -> Unit = {
                    Text("添加视频", style = MaterialTheme.typography.headlineMedium, fontWeight = FontWeight.Bold)
                    Spacer(Modifier.height(6.dp))
                    Hint("输入链接，或从其他应用分享至拾流。")
                    Spacer(Modifier.height(22.dp))
                    LinkInput(text, onText, busy, inspect)
                    Spacer(Modifier.height(24.dp))
                    HorizontalDivider()
                    Row(Modifier.fillMaxWidth().clickable(onClick = browse).padding(vertical = 18.dp),
                        verticalAlignment = Alignment.CenterVertically) {
                        Icon(painterResource(R.drawable.ic_browser), null, tint = colors.primary,
                            modifier = Modifier.background(colors.secondaryContainer, MaterialTheme.shapes.medium)
                                .padding(12.dp))
                        Column(Modifier.weight(1f).padding(horizontal = 14.dp)) {
                            Text("从网页导入", style = MaterialTheme.typography.titleMedium)
                            Hint("在浏览器中播放并检测视频")
                        }
                        Icon(Icons.AutoMirrored.Filled.ArrowForward, null, tint = colors.onSurfaceVariant)
                    }
                }
                if (split) {
                    Row(Modifier.fillMaxSize().padding(horizontal = 24.dp, vertical = 16.dp),
                        horizontalArrangement = Arrangement.spacedBy(36.dp),
                        verticalAlignment = Alignment.CenterVertically) {
                        StreamArt(Modifier.weight(1.1f).heightIn(max = 520.dp).fillMaxHeight())
                        Column(Modifier.weight(1f).verticalScroll(rememberScrollState())) { form() }
                    }
                } else {
                    Column(Modifier.widthIn(max = 540.dp).fillMaxWidth().verticalScroll(rememberScrollState())
                        .padding(horizontal = 20.dp, vertical = 12.dp)) {
                        if (showArt) {
                            StreamArt(Modifier.fillMaxWidth().height(artHeight))
                            Spacer(Modifier.height(28.dp))
                        }
                        form()
                    }
                }
            }
        } else {
            LazyColumn(Modifier.fillMaxSize(), contentPadding = PaddingValues(bottom = 24.dp)) {
                item { Box(Modifier.padding(16.dp)) { LinkInput(text, onText, busy, inspect) } }
                item {
                    Row(Modifier.fillMaxWidth().padding(start = 18.dp, end = 8.dp, top = 10.dp),
                        verticalAlignment = Alignment.CenterVertically) {
                        Text("最近下载", Modifier.weight(1f), style = MaterialTheme.typography.titleLarge,
                            fontWeight = FontWeight.Bold)
                        TextButton(onClick = openDownloads) { Text("查看全部") }
                    }
                }
                val recent = entries.take(5)
                if (recent.first().complete) item(key = recent.first().id) {
                    FeaturedVideo(recent.first()) { play(recent.first()) }
                }
                items(if (recent.first().complete) recent.drop(1) else recent, key = { it.id }) { entry ->
                    VideoRow(entry, onClick = { if (entry.complete) play(entry) else openDownloads() })
                }
            }
        }
    }
}

@Composable
private fun LinkInput(text: String, onText: (String) -> Unit, busy: Boolean, inspect: (String) -> Unit) {
    val context = LocalContext.current
    val colors = MaterialTheme.colorScheme
    val empty = text.isBlank()
    Column(verticalArrangement = Arrangement.spacedBy(12.dp)) {
        OutlinedTextField(
            value = text, onValueChange = onText, enabled = !busy,
            modifier = Modifier.fillMaxWidth(), singleLine = true, shape = RoundedCornerShape(16.dp),
            label = { Text("视频或网页链接", maxLines = 1, overflow = TextOverflow.Ellipsis) },
            leadingIcon = { Icon(painterResource(R.drawable.ic_link), null) },
            trailingIcon = if (text.isNotEmpty() && !busy) {
                { IconButton(onClick = { onText("") }) { Icon(Icons.Default.Clear, "清空链接") } }
            } else null,
            keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Uri, imeAction = ImeAction.Go),
            keyboardActions = KeyboardActions(onGo = { inspect(text) })
        )
        Button(
            onClick = {
                if (empty) {
                    val clip = context.getSystemService(ClipboardManager::class.java)?.primaryClip
                    val value = clip?.takeIf { it.itemCount > 0 }?.getItemAt(0)?.text
                    if (value.isNullOrBlank()) context.message("剪贴板中没有链接")
                    else onText(urlFrom(value.toString()) ?: value.toString())
                } else inspect(text)
            },
            enabled = !busy, modifier = Modifier.fillMaxWidth().heightIn(min = 54.dp)
        ) {
            if (busy) CircularProgressIndicator(Modifier.size(20.dp), color = colors.primary, strokeWidth = 2.dp)
            else if (empty) Icon(painterResource(R.drawable.ic_paste), null, Modifier.size(20.dp))
            else Icon(Icons.Default.Search, null, Modifier.size(20.dp))
            Spacer(Modifier.width(10.dp))
            Text(when {
                busy -> "正在解析链接…"
                empty -> "粘贴链接"
                else -> "解析链接"
            }, style = MaterialTheme.typography.titleMedium)
        }
    }
}
