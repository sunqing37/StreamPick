using System.Diagnostics;
using System.Runtime.InteropServices;
using System.Text.Json;
using System.Text.Json.Serialization;
using System.Text.RegularExpressions;
using Microsoft.UI.Windowing;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media.Imaging;
using Windows.ApplicationModel.DataTransfer;
using Windows.Storage;
using Windows.Storage.FileProperties;
using Windows.Storage.Pickers;
using Windows.System;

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
    [JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingDefault)]
    public long ResumeTicks { get; set; }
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
    private DownloadRow? activeRow;

    [DllImport("user32.dll")]
    private static extern uint GetDpiForWindow(nint window);

    public MainWindow()
    {
        InitializeComponent();
        AppWindow.SetIcon(Path.Combine(AppContext.BaseDirectory, "StreamPick.ico"));
        var handle = WinRT.Interop.WindowNative.GetWindowHandle(this);
        tray = new TrayIcon(handle);
        // AppWindow takes physical pixels, while the layout breakpoints use DIPs.
        var bounds = DisplayArea.GetFromWindowId(AppWindow.Id, DisplayAreaFallback.Primary).WorkArea;
        double scale = GetDpiForWindow(handle) / 96.0;
        int width = (int)Math.Min(1040 * scale, bounds.Width * 0.92);
        int height = (int)Math.Min(720 * scale, bounds.Height * 0.92);
        AppWindow.MoveAndResize(new Windows.Graphics.RectInt32(
            bounds.X + (bounds.Width - width) / 2, bounds.Y + (bounds.Height - height) / 2, width, height));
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
        Filter.SelectionChanged += (_, _) =>
        {
            if (Filter.SelectedIndex < 0) { Filter.SelectedIndex = CompactFilter.SelectedIndex; return; }
            CompactFilter.SelectedIndex = Filter.SelectedIndex;
            Render();
        };
        CompactFilter.SelectionChanged += (_, _) =>
        {
            if (CompactFilter.SelectedIndex >= 0) Filter.SelectedIndex = CompactFilter.SelectedIndex;
        };
        hideExit.Tick += (_, _) =>
        {
            hideExit.Stop();
            ExitFullScreen.Visibility = Visibility.Collapsed;
        };
        timer.Tick += (_, _) => Import();
        timer.Start();
        Closed += (_, _) =>
        {
            closing = true;
            timer.Stop();
            StopPlayback();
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
        if (Filter.SelectedIndex == 2) Filter.SelectedIndex = 0;
        else Render();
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

    private void FocusAddress(Microsoft.UI.Xaml.Input.KeyboardAccelerator sender,
                              Microsoft.UI.Xaml.Input.KeyboardAcceleratorInvokedEventArgs args)
    {
        if (dialogOpen || LibraryView.Visibility != Visibility.Visible) return;
        Address.Focus(FocusState.Keyboard);
        Address.SelectAll();
        args.Handled = true;
    }

    private async void Paste(object sender, RoutedEventArgs e)
    {
        try
        {
            var text = await Clipboard.GetContent().GetTextAsync();
            var link = LinkFrom(text);
            Address.Text = link.Length > 0 ? link : text.Trim();
            Address.Focus(FocusState.Programmatic);
            Address.SelectionStart = Address.Text.Length;
            if (Address.Text.Length == 0) Warn("剪贴板中没有可读取的文本。");
            else Notice.IsOpen = false;
        }
        catch { Warn("剪贴板中没有可读取的文本。"); }
    }

    private void DragOverPage(object sender, DragEventArgs e)
    {
        if (e.DataView.Contains(StandardDataFormats.WebLink) || e.DataView.Contains(StandardDataFormats.Text))
        {
            e.AcceptedOperation = DataPackageOperation.Copy;
            DropTarget.Visibility = Visibility.Visible;
        }
    }

    private void DragLeavePage(object sender, DragEventArgs e) => DropTarget.Visibility = Visibility.Collapsed;

    private async void DropLink(object sender, DragEventArgs e)
    {
        DropTarget.Visibility = Visibility.Collapsed;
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
        if (await PickFolder() is not { Length: > 0 } folder) return;
        library.Folder = folder;
        ShowFolder();
        Save();
    }

    private void ShowFolder()
    {
        Location.Text = library.Folder;
        ToolTipService.SetToolTip(FolderButton, $"更改保存目录\n{library.Folder}");
    }

    private void ShowAll(object sender, RoutedEventArgs e) => Filter.SelectedIndex = 0;

    private void OpenDownloads(object sender, RoutedEventArgs e)
    {
        try
        {
            Directory.CreateDirectory(library.Folder);
            Reveal(library.Folder);
        }
        catch { Warn("无法打开保存目录，请在下方更改目录。"); }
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
            var stack = new StackPanel { Spacing = 14, MaxWidth = 460 };
            stack.Children.Add(new TextBlock { Text = job.Title, TextWrapping = TextWrapping.Wrap, MaxLines = 2 });
            if (info.Duration > 0 && info.Duration < TimeSpan.MaxValue.TotalSeconds)
            {
                var duration = TimeSpan.FromSeconds(info.Duration);
                stack.Children.Add(new TextBlock { Text = $"时长  {DownloadRow.Clock(duration)}" });
            }
            ComboBox Tracks(string label, List<Track> tracks) => new()
            {
                Header = label, ItemsSource = tracks, DisplayMemberPath = "Label", SelectedIndex = 0,
                HorizontalAlignment = HorizontalAlignment.Stretch, MaxWidth = 460
            };
            var video = Tracks("清晰度与格式", info.Video);
            var audio = Tracks("音轨", info.Audio);
            var hint = new TextBlock { TextWrapping = TextWrapping.Wrap };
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
                        if (running != job || activeRow == null) return;
                        activeRow.Report(p.Item1, p.Item2);
                        tray.Update(activeRow.Detail);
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

    private void LayoutChanged(object sender, SizeChangedEventArgs e)
    {
        bool compact = e.NewSize.Width < 760 || e.NewSize.Height < 360;
        Sidebar.Visibility = LibraryTitle.Visibility = OpenLabel.Visibility =
            compact ? Visibility.Collapsed : Visibility.Visible;
        CompactFilter.Visibility = CompactActions.Visibility = compact ? Visibility.Visible : Visibility.Collapsed;
        ContentArea.Padding = compact ? new(14, 14, 14, 8) : new(32, 28, 32, 16);
        ExternalLabel.Visibility = e.NewSize.Width < 640 ? Visibility.Collapsed : Visibility.Visible;
        SubmitLabel.Visibility = e.NewSize.Width < 420 ? Visibility.Collapsed : Visibility.Visible;
        DropHint.Margin = compact ? new(16) : new(28);
        DropHint.Visibility = e.NewSize.Height < 350 ? Visibility.Collapsed : Visibility.Visible;
    }

    private void Render()
    {
        bool empty = library.Jobs.Count == 0;
        ShowFolder();
        bool welcome = empty && Filter.SelectedIndex == 0;
        LibraryTitle.Text = Filter.SelectedIndex switch { 1 => "未完成", 2 => "已完成", _ => "全部下载" };
        Welcome.Visibility = welcome ? Visibility.Visible : Visibility.Collapsed;
        if (activeRow?.Job != running || activeRow?.Output != running?.Output)
            activeRow = running == null ? null : new(running, true);
        var rows = library.Jobs
            .Where(job => Filter.SelectedIndex switch
            {
                1 => job.Output == null,
                2 => job.Output != null,
                _ => true
            })
            .Select(job => job == running ? activeRow! : new DownloadRow(job, false))
            .ToList();
        Items.ItemsSource = rows;
        Items.Visibility = rows.Count > 0 ? Visibility.Visible : Visibility.Collapsed;
        EmptyFilter.Visibility = !welcome && rows.Count == 0 ? Visibility.Visible : Visibility.Collapsed;
        EmptyText.Text = Filter.SelectedIndex == 2 ? "还没有已完成的视频" : "没有未完成的任务";
        int completed = library.Jobs.Count(j => j.Output != null);
        TotalCount.Text = library.Jobs.Count.ToString();
        FinishedCount.Text = completed.ToString();
        PendingCount.Text = (library.Jobs.Count - completed).ToString();
        tray.Update(activeRow?.Detail ?? $"共 {library.Jobs.Count} 项  ·  已完成 {completed}");
    }

    private async void ThumbnailChanged(FrameworkElement sender, DataContextChangedEventArgs args)
    {
        var image = (Image)sender;
        image.Source = null;
        if (args.NewValue is not DownloadRow row || row.Output is not { } path) return;
        try
        {
            var file = await StorageFile.GetFileFromPathAsync(path);
            if (closing || image.DataContext != row) return;
            using var thumbnail = await file.GetThumbnailAsync(ThumbnailMode.VideosView, 224);
            if (closing || image.DataContext != row || thumbnail?.Type != ThumbnailType.Image) return;
            var bitmap = new BitmapImage();
            await bitmap.SetSourceAsync(thumbnail);
            // Virtualized list items can switch videos during any of these awaits.
            if (!closing && image.DataContext == row) image.Source = bitmap;
        }
        catch (Exception) { /* Keep the video icon if the file or its thumbnail is unavailable. */ }
    }

    private void PrimaryAction(object sender, RoutedEventArgs e)
    {
        var job = ((DownloadRow)((Button)sender).DataContext).Job;
        if (running == job)
        {
            if (job.PendingMp4) { job.PendingMp4 = false; Save(); }
            cancellation?.Cancel();
        }
        else if (job.Output != null) Play(job);
        else if (job.State == "待选轨") SelectTracks(job);
        else if (job.State is "已暂停" or "失败") Queue(job);
    }

    private void MoreActions(object sender, RoutedEventArgs e)
    {
        var button = (Button)sender;
        var job = ((DownloadRow)button.DataContext).Job;
        var menu = new MenuFlyout();
        void AddItem(string label, Symbol icon, Action action)
        {
            var item = new MenuFlyoutItem { Text = label, Icon = new SymbolIcon(icon) };
            item.Click += (_, _) =>
            {
                if (running != job && library.Jobs.Contains(job)) action();
            };
            menu.Items.Add(item);
        }
        if (job.Output is { } file)
        {
            AddItem("打开所在目录", Symbol.Folder, () => Reveal(file));
            AddItem("导出", Symbol.Save, () => ExportVideo(job));
            AddItem("去水印", Symbol.Edit, () => EditWatermark(job));
            menu.Items.Add(new MenuFlyoutSeparator());
        }
        else if (job.Plan != null && job.State is "已暂停" or "失败")
        {
            AddItem("重选画质", Symbol.Refresh, () => { Clean(job); job.Plan = null; Queue(job); });
        }
        AddItem(job.Output == null ? "取消任务" : "移除记录", Symbol.Remove, () =>
        {
            Clean(job);
            library.Jobs.Remove(job);
            Render();
            Save();
        });
        menu.ShowAt(button);
    }
}
