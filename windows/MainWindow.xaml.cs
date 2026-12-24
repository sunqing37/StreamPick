using System.Diagnostics;
using System.Text.Json;
using System.Text.Json.Serialization;
using System.Text.RegularExpressions;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;
using Windows.ApplicationModel.DataTransfer;
using Windows.Storage.Pickers;
using Windows.System;
using Windows.UI;

namespace StreamPick;

internal sealed class Job
{
    public required Request Request { get; set; }
    public required string Title { get; set; }
    public string State { get; set; } = "排队中";
    public string? Error { get; set; }
    public Plan? Plan { get; set; }
    public string? Output { get; set; }
    public bool PendingMp4 { get; set; }
    [JsonIgnore] public Media? Media { get; set; }
}

internal sealed class Library
{
    public bool AutoConvertMp4 { get; set; }
    public string Folder { get; set; } = Path.Combine(
        Environment.GetFolderPath(Environment.SpecialFolder.UserProfile), "Downloads", "StreamPick");
    public List<Job> Jobs { get; set; } = [];
}

public sealed partial class MainWindow : Window
{
    private static readonly string FileName = Path.Combine(Storage.Root, "library.json");
    private readonly DispatcherTimer timer = new() { Interval = TimeSpan.FromSeconds(1) };
    private readonly TrayIcon tray;
    private Library library = new();
    private Job? running;
    private CancellationTokenSource? cancellation;
    private bool closing, dialogOpen;
    private readonly Dictionary<Job, (TextBlock Text, ProgressBar Bar)> bars = [];

    public MainWindow()
    {
        InitializeComponent();
        AppWindow.SetIcon(Path.Combine(AppContext.BaseDirectory, "StreamPick.ico"));
        tray = new TrayIcon(WinRT.Interop.WindowNative.GetWindowHandle(this));
        AppWindow.Resize(new Windows.Graphics.SizeInt32(1040, 760));
        if (File.Exists(FileName))
        {
            try
            {
                library = JsonSerializer.Deserialize<Library>(File.ReadAllBytes(FileName), Storage.Json) ?? new();
                foreach (var job in library.Jobs)
                {
                    if (job.Plan == null || job.Output == null) job.PendingMp4 = false;
                    if (job.State is "下载中" or "正在暂停") job.State = "已暂停";
                    if (job.State is "解析中" or "待选轨") job.State = "排队中";
                }
            }
            catch
            {
                File.Copy(FileName, FileName + $".{DateTime.UtcNow.Ticks}.bak");
                Warn("无法读取旧队列，已保留备份。");
            }
        }
        timer.Tick += (_, _) => Import();
        timer.Start();
        Closed += (_, _) =>
        {
            closing = true;
            timer.Stop();
            tray.Dispose();
            cancellation?.Cancel();
            editing?.Cancel();
            updating?.Cancel();
            Save();
        };
        Render();
        Import();
        Pump();
    }

    private void Warn(string message)
    {
        Notice.Message = message;
        Notice.IsOpen = true;
    }

    private bool Save()
    {
        try { Storage.Save(FileName, library); return true; }
        catch { Warn("无法保存任务列表，请检查磁盘空间及目录权限。"); return false; }
    }

    private void Import()
    {
        try
        {
            string activate = Path.Combine(Storage.Root, "activate");
            if (File.Exists(activate)) { File.Delete(activate); Activate(); }
            foreach (var file in Directory.EnumerateFiles(Storage.Inbox, "*.json").Take(20))
            {
                var request = JsonSerializer.Deserialize<Request>(File.ReadAllBytes(file), Storage.Json);
                if (request?.Valid == true && !Add(request)) break;
                File.Delete(file);
                Activate();
            }
        }
        catch (JsonException) { Warn("浏览器发送的链接格式无效。"); }
        catch (IOException) { Warn("无法打开浏览器任务，请检查本地磁盘。"); }
    }

    private bool Add(Request request)
    {
        if (library.Jobs.Any(j => j.Request.RequestId == request.RequestId)) return Save();
        var title = string.IsNullOrWhiteSpace(request.Title) ? new Uri(request.Source).Host : request.Title;
        library.Jobs.Insert(0, new() { Request = request, Title = title });
        Notice.IsOpen = false;
        Render();
        Pump();
        return Save();
    }

    private void Submit(object sender, RoutedEventArgs e) => SubmitText(Address.Text);
    private static string LinkFrom(string text)
    {
        text = text.Trim();
        if (!text.Any(char.IsWhiteSpace) && Request.ValidUrl(text)) return text;
        return Regex.Match(text, @"https?://[^\s<>""，。；）】]+", RegexOptions.IgnoreCase)
            .Value.TrimEnd('.', ',', ';');
    }

    private void SubmitText(string text)
    {
        text = LinkFrom(text);
        if (!Request.ValidUrl(text)) { Warn("请粘贴完整的 HTTP 或 HTTPS 链接。"); return; }
        if (Add(new(1, Guid.NewGuid(), text, ""))) Address.Text = "";
    }

    private void AddressKey(object sender, Microsoft.UI.Xaml.Input.KeyRoutedEventArgs e)
    {
        if (e.Key == VirtualKey.Enter) SubmitText(Address.Text);
    }

    private async void Paste(object sender, RoutedEventArgs e)
    {
        try
        {
            var text = await Clipboard.GetContent().GetTextAsync();
            var link = LinkFrom(text);
            Address.Text = link.Length > 0 ? link : text.Trim();
        }
        catch { Warn("剪贴板中没有可读取的文本。"); }
    }

    private void DragOverPage(object sender, DragEventArgs e)
    {
        if (e.DataView.Contains(StandardDataFormats.WebLink) || e.DataView.Contains(StandardDataFormats.Text))
            e.AcceptedOperation = DataPackageOperation.Copy;
    }

    private async void DropLink(object sender, DragEventArgs e)
    {
        try
        {
            SubmitText(e.DataView.Contains(StandardDataFormats.WebLink)
                ? (await e.DataView.GetWebLinkAsync()).AbsoluteUri : await e.DataView.GetTextAsync());
        }
        catch { Warn("无法读取拖入的链接。"); }
    }

    private async Task<string?> PickFolder()
    {
        var picker = new FolderPicker();
        picker.FileTypeFilter.Add("*");
        WinRT.Interop.InitializeWithWindow.Initialize(picker, WinRT.Interop.WindowNative.GetWindowHandle(this));
        return (await picker.PickSingleFolderAsync())?.Path;
    }

    private async void ChooseFolder(object sender, RoutedEventArgs e)
    {
        if (await PickFolder() is { Length: > 0 } folder) { Location.Text = library.Folder = folder; Save(); }
    }

    private async void ShowExtension(object sender, RoutedEventArgs e)
    {
        if (dialogOpen) return;
        dialogOpen = true;
        try
        {
            var dialog = new ContentDialog
            {
                XamlRoot = PageRoot.XamlRoot, Title = "连接 Chrome 或 Edge",
                Content = "打开浏览器的「管理扩展」，开启开发者模式，选择「加载已解压的扩展程序」，然后选取 extension 文件夹。\n\n在视频页点击拾流图标即可发送链接。默认只读取当前页，按需开启本站检测。",
                PrimaryButtonText = "打开扩展目录", CloseButtonText = "关闭"
            };
            if (await dialog.ShowAsync() == ContentDialogResult.Primary)
                Reveal(Path.Combine(AppContext.BaseDirectory, "extension"));
        }
        finally { dialogOpen = false; }
    }

    private void Reveal(string path)
    {
        if (!File.Exists(path) && !Directory.Exists(path)) { Warn("文件或目录已移动。"); return; }
        var start = new ProcessStartInfo(Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.Windows), "explorer.exe"));
        if (File.Exists(path)) start.ArgumentList.Add("/select,");
        start.ArgumentList.Add(path);
        Process.Start(start);
    }

    private async void SelectTracks(Job job)
    {
        if (dialogOpen || job.Media is not { } info) return;
        dialogOpen = true;
        try
        {
            var stack = new StackPanel { Spacing = 14, MinWidth = 360 };
            stack.Children.Add(new TextBlock { Text = job.Title, TextWrapping = TextWrapping.Wrap, MaxLines = 2 });
            if (info.Duration > 0) stack.Children.Add(new TextBlock { Text = $"时长约 {info.Duration:0} 秒" });
            ComboBox Tracks(string label, List<Track> tracks) => new()
            {
                Header = label, ItemsSource = tracks, DisplayMemberPath = "Label", SelectedIndex = 0,
                HorizontalAlignment = HorizontalAlignment.Stretch, MaxWidth = 460
            };
            var video = Tracks("清晰度与格式", info.Video);
            var audio = Tracks("音轨", info.Audio);
            var hint = new TextBlock();
            void RefreshAudio()
            {
                bool silent = video.SelectedItem is Track { Silent: true };
                audio.Visibility = silent && info.Audio.Count > 0 ? Visibility.Visible : Visibility.Collapsed;
                hint.Text = !silent ? "保留原视频音轨" : info.Audio.Count == 0 ? "此来源只提供无声视频" : "将合并所选音视频轨道";
            }
            video.SelectionChanged += (_, _) => RefreshAudio();
            RefreshAudio();
            stack.Children.Add(video);
            stack.Children.Add(audio);
            stack.Children.Add(hint);
            stack.Children.Add(new TextBlock { Text = "保存至  " + library.Folder, TextWrapping = TextWrapping.Wrap });
            var dialog = new ContentDialog
            {
                XamlRoot = PageRoot.XamlRoot, Title = "选择下载内容", Content = stack,
                PrimaryButtonText = "开始下载", CloseButtonText = "稍后", DefaultButton = ContentDialogButton.Primary
            };
            if (await dialog.ShowAsync() != ContentDialogResult.Primary || video.SelectedItem is not Track selected) return;
            job.Plan = new(selected, selected.Silent ? audio.SelectedItem as Track : null, info.Duration, library.Folder, info.ContentSeconds);
            Queue(job);
        }
        finally { dialogOpen = false; }
    }

    private void Queue(Job job)
    {
        job.State = "排队中";
        job.Error = null;
        Render();
        Save();
        Pump();
    }

    private async void Pump()
    {
        if (running != null || closing) return;
        while (!closing && library.Jobs.LastOrDefault(j => j.State == "排队中" || j.PendingMp4) is { } job)
        {
            running = job;
            using var source = new CancellationTokenSource();
            cancellation = source;
            if (!job.PendingMp4) job.State = job.Plan == null ? "解析中" : "下载中";
            Render();
            Save();
            try
            {
                if (job.Plan == null)
                {
                    job.Media = await Engine.Inspect(job.Request, source.Token);
                    job.Title = job.Media.Title;
                    job.State = "待选轨";
                }
                else
                {
                    var progress = new Progress<(string, double)>(p =>
                    {
                        if (running != job || !bars.TryGetValue(job, out var row)) return;
                        row.Bar.IsIndeterminate = p.Item2 < 0;
                        row.Bar.Value = Math.Max(0, p.Item2);
                        row.Text.Text = p.Item1 + (p.Item2 < 0 ? "" : $"  {p.Item2:0.#}%");
                        tray.Update(row.Text.Text);
                    });
                    if (!job.PendingMp4)
                    {
                        job.Output = await Engine.Download(job.Request, job.Title, job.Plan, progress, source.Token);
                        job.State = "已完成";
                        Clean(job);
                        job.PendingMp4 = library.AutoConvertMp4 &&
                            !Path.GetExtension(job.Output).Equals(".mp4", StringComparison.OrdinalIgnoreCase);
                    }
                    if (job.PendingMp4) await AutoConvert(job, progress, source.Token);
                }
            }
            catch (OperationCanceledException) { job.State = "已暂停"; }
            catch (Exception ex)
            {
                job.State = "失败";
                job.Error = ex is MediaError ? ex.Message : ex is IOException or UnauthorizedAccessException
                    ? "请检查文件是否被占用、存储空间和目标目录权限。" : "解析或媒体处理失败，请重新解析。";
            }
            finally
            {
                running = null;
                cancellation = null;
                if (!closing) { Render(); Save(); }
            }
        }
    }

    private void Clean(Job job)
    {
        string dir = Engine.Workspace(job.Request.RequestId);
        try { if (Directory.Exists(dir)) Directory.Delete(dir, true); }
        catch (IOException) { Warn("部分缓存正在使用，暂时无法清理。"); }
        catch (UnauthorizedAccessException) { Warn("无权清理任务缓存。"); }
    }

    private void Render()
    {
        Location.Text = library.Folder;
        Items.Children.Clear();
        bars.Clear();
        Empty.Visibility = library.Jobs.Count == 0 ? Visibility.Visible : Visibility.Collapsed;
        Counts.Text = $"共 {library.Jobs.Count} 项    ·    已完成 {library.Jobs.Count(j => j.Output != null)}";
        tray.Update(running?.State ?? Counts.Text);
        foreach (var job in library.Jobs)
        {
            var actions = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8, VerticalAlignment = VerticalAlignment.Center };
            void ActionButton(string text, Action action, bool primary = false)
            {
                var button = new Button { Content = text, CornerRadius = new(7) };
                if (primary) button.Style = (Style)Application.Current.Resources["AccentButtonStyle"];
                button.Click += (_, _) => action();
                actions.Children.Add(button);
            }
            if (running == job)
            {
                ActionButton(job.Output != null ? "取消转码" : job.Plan == null ? "停止" : "暂停", () =>
                {
                    if (job.PendingMp4) { job.PendingMp4 = false; Save(); }
                    cancellation?.Cancel();
                });
            }
            else
            {
                if (job.Output != null)
                {
                    ActionButton("打开目录", () => Reveal(job.Output), true);
                    ActionButton("导出", () => ExportVideo(job));
                    ActionButton("去水印", () => EditWatermark(job));
                }
                else if (job.State == "待选轨") ActionButton("选择画质", () => SelectTracks(job), true);
                else if (job.State is "已暂停" or "失败")
                {
                    ActionButton(job.State == "已暂停" ? "继续" : "重试", () => Queue(job), true);
                    if (job.Plan != null) ActionButton("重选", () => { Clean(job); job.Plan = null; Queue(job); });
                }
                ActionButton(job.Output == null ? "取消" : "移除记录", () =>
                {
                    Clean(job);
                    library.Jobs.Remove(job);
                    Render();
                    Save();
                });
            }
            var row = new Grid { ColumnSpacing = 16 };
            row.ColumnDefinitions.Add(new() { Width = new GridLength(1, GridUnitType.Star) });
            row.ColumnDefinitions.Add(new() { Width = GridLength.Auto });
            var stack = new StackPanel { Spacing = 6 };
            stack.Children.Add(new TextBlock { Text = job.Title, FontSize = 16, FontWeight = Microsoft.UI.Text.FontWeights.SemiBold, TextTrimming = TextTrimming.CharacterEllipsis });
            var detail = new TextBlock
            {
                Text = job.State + "   ·   " + (job.Error ?? job.Output ?? new Uri(job.Request.Source).Host),
                Foreground = new SolidColorBrush(job.Error == null ? Color.FromArgb(255, 38, 104, 91) : Color.FromArgb(255, 171, 66, 38)),
                TextWrapping = TextWrapping.Wrap, FontSize = 13
            };
            stack.Children.Add(detail);
            if (job == running)
            {
                var bar = new ProgressBar { IsIndeterminate = true };
                stack.Children.Add(bar);
                bars[job] = (detail, bar);
            }
            Grid.SetColumn(actions, 1);
            row.Children.Add(stack);
            row.Children.Add(actions);
            Items.Children.Add(new Border
            {
                Background = new SolidColorBrush(Microsoft.UI.Colors.White),
                CornerRadius = new(12), Padding = new(20, 16, 20, 16), Child = row
            });
        }
    }
}
