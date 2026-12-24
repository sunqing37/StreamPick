using System.Diagnostics;
using System.Net;
using System.Security.Cryptography;
using System.Text.Json;
using System.Text.RegularExpressions;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;

namespace StreamPick;

internal record ReleasePackage(string Tag, long Size, string Digest)
{
    private const string Repository = "sunqing37/StreamPick";
    private const string Installer = "StreamPick-Setup-x64.exe";
    public static readonly Version Current = Version.Parse(typeof(App).Assembly.GetName().Version!.ToString(3));
    private static readonly HttpClient Client = new()
    {
        DefaultRequestHeaders = { { "User-Agent", $"StreamPick/{Current}" } },
        Timeout = TimeSpan.FromSeconds(25), MaxResponseContentBufferSize = 2 * 1024 * 1024
    };

    public static async Task<ReleasePackage?> Check(CancellationToken token)
    {
        using var response = await Client.GetAsync($"https://api.github.com/repos/{Repository}/releases/latest", token);
        if (response.StatusCode == HttpStatusCode.NotFound) throw new MediaError("暂未发布公开的正式版。");
        if (response.StatusCode is HttpStatusCode.Forbidden or HttpStatusCode.TooManyRequests)
            throw new MediaError("GitHub 暂时限制了请求，请稍后重试。");
        response.EnsureSuccessStatusCode();
        using var doc = JsonDocument.Parse(await response.Content.ReadAsByteArrayAsync(token));
        var release = doc.RootElement;
        var tag = release.GetProperty("tag_name").GetString() ?? "";
        if (release.GetProperty("draft").GetBoolean() || release.GetProperty("prerelease").GetBoolean()
            || !Regex.IsMatch(tag, @"^v[0-9]+\.[0-9]+\.[0-9]+\z") || !Version.TryParse(tag[1..], out var version))
            throw new MediaError("未找到符合版本规则的正式版。");
        if (version <= Current) return null;
        foreach (var asset in release.GetProperty("assets").EnumerateArray())
        {
            if (asset.GetProperty("name").GetString() != Installer || asset.GetProperty("state").GetString() != "uploaded")
                continue;
            long size = asset.GetProperty("size").GetInt64();
            var digest = asset.TryGetProperty("digest", out var hash) ? hash.GetString() ?? "" : "";
            if (size is <= 0 or > 1073741824 || !Regex.IsMatch(digest, @"^sha256:[0-9a-f]{64}\z"))
                throw new MediaError("安装包大小异常或缺少 SHA-256 校验值，已停止更新。");
            return new(tag, size, digest[7..]);
        }
        throw new MediaError($"{tag} 尚未提供 Windows x64 安装包。");
    }

    public async Task<string> Download(IProgress<int> progress, CancellationToken token)
    {
        var folder = Directory.CreateDirectory(Path.Combine(Storage.Root, "Updates", Tag)).FullName;
        string temp = Path.Combine(folder, Guid.NewGuid().ToString("N") + ".part");
        string path = Path.Combine(folder, Installer);
        var url = $"https://github.com/{Repository}/releases/download/{Tag}/{Installer}";
        using var response = await Client.GetAsync(url, HttpCompletionOption.ResponseHeadersRead, token);
        response.EnsureSuccessStatusCode();
        if (response.RequestMessage?.RequestUri is not { Scheme: "https", Host: "github.com" or
            "release-assets.githubusercontent.com" or "objects.githubusercontent.com" })
            throw new MediaError("下载来源异常，已取消更新。");
        try
        {
            using var hash = IncrementalHash.CreateHash(HashAlgorithmName.SHA256);
            await using var input = await response.Content.ReadAsStreamAsync(token);
            long received = 0;
            await using (var output = new FileStream(temp, FileMode.CreateNew, FileAccess.Write, FileShare.None, 81920, true))
            {
                var block = new byte[81920];
                int last = -1;
                while (true)
                {
                    int count = await input.ReadAsync(block, token).ConfigureAwait(false);
                    if (count == 0) break;
                    received += count;
                    if (received > Size) throw new MediaError("安装包超过声明的大小。");
                    hash.AppendData(block, 0, count);
                    await output.WriteAsync(block.AsMemory(0, count), token).ConfigureAwait(false);
                    int percent = (int)(received * 100 / Size);
                    if (percent != last) progress.Report(last = percent);
                }
            }
            if (received != Size || !Convert.ToHexString(hash.GetHashAndReset()).Equals(Digest, StringComparison.OrdinalIgnoreCase))
                throw new MediaError("安装包校验失败，已取消更新。");
            token.ThrowIfCancellationRequested();
            File.Move(temp, path, true);
            // Preserve Windows' downloaded-file security checks when launching setup.
            File.WriteAllText(path + ":Zone.Identifier", "[ZoneTransfer]\r\nZoneId=3\r\nHostUrl=" + url + "\r\n");
            return path;
        }
        finally { File.Delete(temp); }
    }
}

public sealed partial class MainWindow
{
    private CancellationTokenSource? updating;

    private async void ShowSettings(object sender, RoutedEventArgs e)
    {
        if (dialogOpen) return;
        var convert = new ToggleSwitch
        {
            Header = "下载完成后自动转为 MP4", IsOn = library.AutoConvertMp4,
            OnContent = "开启", OffContent = "关闭"
        };
        convert.Toggled += (_, _) => { library.AutoConvertMp4 = convert.IsOn; Save(); };
        var settings = new ContentDialog
        {
            XamlRoot = PageRoot.XamlRoot, Title = "设置",
            Content = new StackPanel
            {
                Spacing = 12,
                Children =
                {
                    new TextBlock { Text = $"拾流 StreamPick  ·  v{ReleasePackage.Current}", FontSize = 18 },
                    convert,
                    new TextBlock
                    {
                        Text = "在原目录另存 MP4 副本，保留原视频。已是 MP4 的文件将跳过。",
                        TextWrapping = TextWrapping.Wrap, MaxWidth = 360
                    },
                    new TextBlock
                    {
                        Text = "从 GitHub 检查最新正式版。意见反馈会打开 GitHub 公开议题页面，你可以编辑内容后再提交。",
                        TextWrapping = TextWrapping.Wrap, MaxWidth = 360
                    }
                }
            },
            PrimaryButtonText = "检查更新", SecondaryButtonText = "意见反馈", CloseButtonText = "关闭"
        };
        ContentDialogResult result;
        dialogOpen = true;
        try { result = await settings.ShowAsync(); }
        finally { dialogOpen = false; }
        if (closing) return;
        if (result == ContentDialogResult.Primary) await CheckUpdates();
        if (result == ContentDialogResult.Secondary)
        {
            var body = Uri.EscapeDataString($"Windows · StreamPick v{ReleasePackage.Current}\n\n");
            var url = new Uri($"https://github.com/sunqing37/StreamPick/issues/new?body={body}");
            try { if (await Windows.System.Launcher.LaunchUriAsync(url)) return; }
            catch (Exception) { /* Show the manual fallback below. */ }
            Warn("无法打开浏览器，请前往 github.com/sunqing37/StreamPick/issues 提交反馈。");
        }
    }

    private async Task CheckUpdates()
    {
        if (dialogOpen) return;
        dialogOpen = true;
        using var cancel = new CancellationTokenSource(TimeSpan.FromMinutes(15));
        updating = cancel;
        var status = new TextBlock { Text = "正在检查 GitHub 正式版…", TextWrapping = TextWrapping.Wrap, MaxWidth = 360 };
        var bar = new ProgressBar { IsIndeterminate = true, Width = 320 };
        var dialog = new ContentDialog
        {
            XamlRoot = PageRoot.XamlRoot, Title = $"检查更新 · v{ReleasePackage.Current}",
            Content = new StackPanel { Spacing = 16, Children = { status, bar } }, CloseButtonText = "关闭"
        };
        bool finished = false;
        dialog.Closing += (_, args) =>
        {
            if (!finished && args.Result != ContentDialogResult.Primary) cancel.Cancel();
        };
        try
        {
            var showing = dialog.ShowAsync();
            ReleasePackage? release = null;
            try
            {
                release = await ReleasePackage.Check(cancel.Token);
                status.Text = release == null ? "当前已是最新版本。" :
                    $"发现 {release.Tag}，安装包约 {release.Size / 1048576d:0.#} MB。下载并校验后将退出拾流并打开安装向导，保留下载记录和文件。";
                if (release != null) dialog.PrimaryButtonText = "下载并更新";
            }
            catch (MediaError err) { status.Text = err.Message; }
            catch (Exception) { status.Text = "无法检查更新，请检查网络后重试。"; }
            bar.Visibility = Visibility.Collapsed;
            if (await showing != ContentDialogResult.Primary || closing || release == null) return;
            if (running != null) { Warn("请先暂停任务或等队列空闲后再更新。"); return; }
            status.Text = $"正在下载 {release.Tag}";
            bar.Visibility = Visibility.Visible;
            bar.IsIndeterminate = false;
            dialog.PrimaryButtonText = "";
            dialog.CloseButtonText = "取消";
            showing = dialog.ShowAsync();
            try
            {
                var setup = await release.Download(new Progress<int>(p => bar.Value = p), cancel.Token);
                cancel.Token.ThrowIfCancellationRequested();
                if (running != null) { Warn("有新任务正在执行，请在空闲时重试更新。"); return; }
                if (!Save()) return;
                Process.Start(new ProcessStartInfo(setup) { UseShellExecute = true });
                finished = true;
            }
            finally
            {
                if (!closing) { dialog.Hide(); await showing; }
            }
            if (finished && !closing) Close();
        }
        catch (OperationCanceledException) { if (!closing && !cancel.IsCancellationRequested) Warn("更新超时，请重试。"); }
        catch (MediaError error) { Warn(error.Message); }
        catch (Exception) { if (!closing) Warn("无法完成更新，请检查网络和磁盘空间，或从 GitHub Releases 获取安装包。"); }
        finally { updating = null; dialogOpen = false; }
    }
}
