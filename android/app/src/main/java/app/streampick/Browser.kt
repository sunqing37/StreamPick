package app.streampick

import android.annotation.SuppressLint
import android.graphics.Bitmap
import android.net.Uri
import android.os.Message
import android.webkit.WebChromeClient
import android.webkit.WebResourceError
import android.webkit.WebResourceRequest
import android.webkit.WebResourceResponse
import android.webkit.WebView
import android.webkit.WebViewClient
import androidx.activity.compose.BackHandler
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.ui.graphics.Color
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalFocusManager
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.unit.dp
import androidx.compose.ui.viewinterop.AndroidView
import java.util.concurrent.atomic.AtomicLong
import kotlinx.coroutines.launch
import org.json.JSONArray

private val findSources = """
    (() => Array.from(document.querySelectorAll('video, video source, a[download]'))
        .slice(0, 60).map(n => [n.currentSrc || n.src || n.href || '', n.type || '']))()
""".trimIndent()

@SuppressLint("SetJavaScriptEnabled")
@Composable
fun Browser(page: String, setPage: (String) -> Unit, choose: (List<Source>) -> Unit) {
    val context = LocalContext.current
    val focus = LocalFocusManager.current
    var address by remember { mutableStateOf(page) }
    var progress by remember { mutableIntStateOf(100) }
    var error by remember { mutableStateOf("") }
    var back by remember { mutableStateOf(false) }
    var detecting by remember { mutableStateOf(true) }
    val found = remember { mutableStateListOf<Source>() }
    val epoch = remember { AtomicLong() }
    val scope = rememberCoroutineScope()

    fun add(source: Source?, token: Long) {
        if (source != null && detecting && token == epoch.get() &&
            found.size < 60 && found.none { it.url == source.url }) found.add(source)
    }
    fun scan(view: WebView, after: () -> Unit = {}) {
        if (!detecting) return
        val token = epoch.get()
        view.evaluateJavascript(findSources) { json ->
            if (epoch.get() != token || !detecting) return@evaluateJavascript
            runCatching {
                val items = JSONArray(json)
                repeat(items.length()) {
                    val item = items.getJSONArray(it)
                    add(candidate(item.getString(0), item.getString(1)), token)
                }
            }
            val link = view.url
            if (link != null && Douyin.accepts(link) && found.none { it.displayTitle.isNotBlank() }) {
                scope.launch {
                    add(Douyin.resolve(link), token)
                    if (detecting && epoch.get() == token) after()
                }
            } else after()
        }
    }
    val web = remember {
        WebView(context).apply {
            settings.javaScriptEnabled = true
            settings.domStorageEnabled = true
            settings.allowFileAccess = false
            settings.allowContentAccess = false
            settings.setSupportMultipleWindows(true)
            webChromeClient = object : WebChromeClient() {
                override fun onProgressChanged(view: WebView, value: Int) { progress = value }
                override fun onCreateWindow(view: WebView, dialog: Boolean, user: Boolean, msg: Message) = false
            }
            setDownloadListener { url, _, _, type, size ->
                val source = candidate(url, type, size)
                if (source == null) context.message("未识别到视频文件")
                else {
                    add(source, epoch.get())
                    choose(listOf(source))
                }
            }
            webViewClient = object : WebViewClient() {
                override fun shouldOverrideUrlLoading(view: WebView, request: WebResourceRequest): Boolean {
                    if (request.url.scheme !in listOf("https", "http") || request.url.userInfo != null) return true
                    val source = candidate(request.url.toString())
                    if (request.isForMainFrame && source != null) {
                        choose(listOf(source))
                        return true
                    }
                    return false
                }

                override fun onPageStarted(view: WebView, url: String, icon: Bitmap?) {
                    epoch.incrementAndGet()
                    found.clear()
                    error = ""
                    address = url
                    setPage(url)
                    back = view.canGoBack()
                }

                override fun doUpdateVisitedHistory(view: WebView, url: String, reload: Boolean) {
                    if (url.substringBefore('#') != address.substringBefore('#')) {
                        epoch.incrementAndGet()
                        found.clear()
                        address = url
                        setPage(url)
                    }
                    back = view.canGoBack()
                }

                override fun shouldInterceptRequest(view: WebView, request: WebResourceRequest): WebResourceResponse? {
                    val token = epoch.get()
                    if (request.method == "GET") {
                        val source = candidate(request.url.toString()) ?: return null
                        view.post { add(source, token) }
                    }
                    return null
                }

                override fun onReceivedError(view: WebView, request: WebResourceRequest, failure: WebResourceError) {
                    if (request.isForMainFrame) error = "无法加载网页，请检查网络或链接后重试"
                }

                override fun onPageFinished(view: WebView, url: String) {
                    back = view.canGoBack()
                    if (url == view.url) scan(view)
                }
            }
        }
    }
    DisposableEffect(web) {
        if (page.isNotEmpty()) web.loadUrl(page)
        onDispose {
            epoch.incrementAndGet()
            web.stopLoading()
            web.destroy()
        }
    }
    BackHandler(enabled = back) { web.goBack() }
    fun navigate() {
        val raw = address.trim()
        val url = urlFrom(if (raw.contains("://")) raw else "https://$raw")
            ?: return context.message("请输入网址")
        focus.clearFocus()
        val source = candidate(url)
        if (source != null) choose(listOf(source))
        else {
            setPage(url)
            web.loadUrl(url)
        }
    }
    Column(Modifier.fillMaxSize()) {
        Row(Modifier.padding(horizontal = 4.dp, vertical = 8.dp), verticalAlignment = Alignment.CenterVertically) {
            IconButton(onClick = { web.goBack() }, enabled = back) { Icon(Icons.Default.ArrowBack, "后退") }
            TextField(address, { address = it }, modifier = Modifier.weight(1f),
                placeholder = { Text("输入网页地址") }, singleLine = true, shape = CircleShape,
                colors = TextFieldDefaults.colors(focusedIndicatorColor = Color.Transparent,
                    unfocusedIndicatorColor = Color.Transparent),
                keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Uri, imeAction = ImeAction.Go),
                keyboardActions = KeyboardActions(onGo = { navigate() }),
                trailingIcon = { IconButton(onClick = ::navigate) { Icon(Icons.Default.Search, "打开") } })
            IconButton(onClick = { web.reload() }, enabled = page.isNotEmpty()) {
                Icon(Icons.Default.Refresh, "刷新")
            }
        }
        if (progress < 100) LinearProgressIndicator(progress = { progress / 100f }, modifier = Modifier.fillMaxWidth())
        if (error.isNotEmpty()) Hint(error, Modifier.padding(12.dp))
        Box(Modifier.fillMaxWidth().weight(1f), contentAlignment = Alignment.Center) {
            if (page.isNotEmpty()) AndroidView(factory = { web }, modifier = Modifier.fillMaxSize())
            else Column(Modifier.padding(28.dp), verticalArrangement = Arrangement.spacedBy(14.dp)) {
                Icon(Icons.Default.Search, null, tint = MaterialTheme.colorScheme.primary, modifier = Modifier.size(40.dp))
                Heading("从网页发现视频")
                Hint("打开已授权的网页并播放视频。拾流会在本机检查当前页的视频链接和播放清单。")
                Hint("浏览器登录信息不会交给下载任务。只有分片或 blob 地址时，请使用来源提供的下载入口。")
            }
        }
        Row(Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 8.dp),
            verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp)) {
            Text("检测")
            Switch(checked = detecting, onCheckedChange = {
                detecting = it
                epoch.incrementAndGet()
                found.clear()
                if (it && page.isNotEmpty()) scan(web)
            })
            Button(onClick = {
                scan(web) {
                    if (found.isEmpty()) context.message("未找到可保存的视频，请播放后重试")
                    else choose(found.toList())
                }
            }, modifier = Modifier.weight(1f), enabled = detecting && page.isNotEmpty()) {
                Icon(painterResource(R.drawable.ic_download), null)
                Spacer(Modifier.width(6.dp))
                Text(if (found.isEmpty()) "重新检测" else "发现 ${found.size} 个视频")
            }
        }
    }
}
