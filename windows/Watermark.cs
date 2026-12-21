using System.Globalization;
using System.Text.Json;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;
using Microsoft.UI.Xaml.Media.Imaging;
using Microsoft.UI.Xaml.Shapes;
using Windows.UI;
using Path = System.IO.Path;

namespace StreamPick;

internal record VideoSize(int Width, int Height, double Seconds, bool Audio);
internal record PatchArea(double X, double Y, double Width, double Height);

internal static partial class Engine
{
    public static async Task<VideoSize> Measure(string path, CancellationToken token)
    {
        var json = await Run("ffprobe", ["-v", "error", "-protocol_whitelist", "file",
            "-show_entries", "stream=codec_type,width,height:stream_side_data=rotation:format=duration",
            "-of", "json", path], token);
        using var doc = JsonDocument.Parse(json);
        var streams = doc.RootElement.GetProperty("streams").EnumerateArray().ToArray();
        var video = streams.First(s => Field(s, "codec_type") == "video");
        var w = (int)Number(video, "width");
        var h = (int)Number(video, "height");
        if (video.TryGetProperty("side_data_list", out var sides) &&
            sides.EnumerateArray().Any(s => Math.Abs(Number(s, "rotation")) == 90)) (w, h) = (h, w);
        double duration = Number(doc.RootElement.GetProperty("format"), "duration");
        if (w < 64 || h < 64 || duration <= 0) throw new MediaError("无法获取视频尺寸或时长。");
        return new(w, h, duration, streams.Any(s => Field(s, "codec_type") == "audio"));
    }

    public static Task<string> Preview(string file, string frame, CancellationToken token) =>
        Run("ffmpeg", ["-v", "error", "-nostdin", "-protocol_whitelist", "file", "-i", file,
            "-frames:v", "1", "-vf", "scale=480:-2", "-q:v", "3", "-n", frame], token);

    public static async Task<string> RemoveMark(string input, VideoSize size, PatchArea[] areas, double seconds,
        IProgress<double> progress, CancellationToken token)
    {
        static string Num(double number) => number.ToString("0.###", CultureInfo.InvariantCulture);
        var filters = areas.Select((a, i) =>
        {
            int x = Math.Max(2, (int)(a.X * size.Width)), y = Math.Max(2, (int)(a.Y * size.Height));
            int w = Math.Min(size.Width - x - 2, (int)(a.Width * size.Width));
            int h = Math.Min(size.Height - y - 2, (int)(a.Height * size.Height));
            // Cover the short transition between corners without masking both for the entire clip.
            string when = areas.Length == 1 ? "" : i == 0
                ? ":enable='lt(mod(t,10),5.1)+gte(mod(t,10),9.9)'"
                : ":enable='gte(mod(t,10),4.9)+gte(t,10)*lt(mod(t,10),0.1)'";
            return $"delogo=x={x}:y={y}:w={w}:h={h}{when}";
        });
        string folder = Path.GetDirectoryName(input)!;
        string work = Path.Combine(folder, $".{Guid.NewGuid():N}.partial.mp4");
        try
        {
            await Run("ffmpeg", ["-v", "error", "-nostdin", "-protocol_whitelist", "file", "-i", input,
                "-map", "0:v:0", "-map", "0:a?", "-vf", string.Join(",", filters),
                "-t", Num(seconds), "-c:v", "libx264", "-crf", "18", "-preset", "veryfast",
                "-c:a", "aac", "-b:a", "192k", "-movflags", "+faststart", "-progress", "pipe:1", "-n", work],
                token, line =>
                {
                    if (line.StartsWith("out_time_us=") && long.TryParse(line[12..], out long us))
                        progress.Report(Math.Clamp(us / 10000d / seconds, 0, 100));
                });
            var check = await Measure(work, token);
            if (check.Width != size.Width || check.Height != size.Height || check.Audio != size.Audio ||
                Math.Abs(check.Seconds - seconds) > .6)
                throw new MediaError("导出文件校验失败，原视频已保留。");
            token.ThrowIfCancellationRequested();
            var name = Path.GetFileNameWithoutExtension(input) + " - 去水印";
            for (int n = 1; ; n++)
            {
                var target = Path.Combine(folder, name + (n == 1 ? "" : $" ({n})") + ".mp4");
                try { File.Move(work, target); return target; }
                catch (IOException) when (File.Exists(target)) { }
            }
        }
        finally { if (File.Exists(work)) File.Delete(work); }
    }
}

public sealed partial class MainWindow
{
    private CancellationTokenSource? editing;

    private async void EditWatermark(Job job)
    {
        if (dialogOpen || job.Output is not { } file) return;
        if (!File.Exists(file)) { Warn("找不到原始文件，请确认它未被移动。"); return; }
        using var cancel = new CancellationTokenSource();
        editing = cancel;
        dialogOpen = true;
        var frame = Path.Combine(Storage.Root, $"{Guid.NewGuid():N}.jpg");
        try
        {
            var size = await Engine.Measure(file, cancel.Token);
            await Engine.Preview(file, frame, cancel.Token);
            var bitmap = new BitmapImage();
            using (var image = File.OpenRead(frame))
            using (var stream = image.AsRandomAccessStream()) await bitmap.SetSourceAsync(stream);
            File.Delete(frame);

            double scale = Math.Min(175d / size.Width, 218d / size.Height);
            var preview = new Canvas { Width = size.Width * scale, Height = size.Height * scale,
                VerticalAlignment = VerticalAlignment.Center };
            var background = new Image { Source = bitmap, Width = preview.Width, Height = preview.Height };
            var modes = new ComboBox { ItemsSource = new[] { "抖音 · 每 5 秒交替", "左上角", "右上角", "左下角", "右下角" },
                SelectedIndex = Douyin.IsShare(new Uri(job.Request.PageUrl)) ? 0 : 1, Width = 206 };
            var width = new Slider { Header = "宽度 (%)", Minimum = 5, Maximum = 65, Value = 38 };
            var height = new Slider { Header = "高度 (%)", Minimum = 3, Maximum = 35, Value = 13 };
            double content = job.Plan?.ContentSeconds ?? 0;
            bool hasTail = content > 0 && size.Seconds - content is > 2.5 and < 3.5;
            var trim = new CheckBox { Content = "裁去约 3 秒片尾", Visibility = hasTail ? Visibility.Visible : Visibility.Collapsed };
            var settings = new StackPanel { Spacing = 6, Width = 206, Children = { modes, width, height, trim } };
            var row = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 16, Children = { preview, settings } };
            var panel = new StackPanel { Spacing = 10, Children = { row, new TextBlock
            {
                Text = "仅处理有权编辑的视频。标记区域将用邻近像素修补，可能留下模糊痕迹。原文件会保留。",
                TextWrapping = TextWrapping.Wrap, MaxWidth = 395, FontSize = 13
            } } };

            PatchArea[] Areas()
            {
                double w = width.Value / 100, h = height.Value / 100;
                PatchArea Corner(int index) => new(index is 2 or 4 ? .98 - w : .02, index >= 3 ? .99 - h : .01, w, h);
                return modes.SelectedIndex == 0 ? [Corner(1), Corner(4)] : [Corner(modes.SelectedIndex)];
            }
            void Draw()
            {
                preview.Children.Clear();
                preview.Children.Add(background);
                foreach (var a in Areas())
                {
                    var mask = new Rectangle { Width = a.Width * preview.Width, Height = a.Height * preview.Height,
                        Stroke = new SolidColorBrush(Microsoft.UI.Colors.White), StrokeThickness = 1,
                        Fill = new SolidColorBrush(Color.FromArgb(128, 0, 170, 140)) };
                    Canvas.SetLeft(mask, a.X * preview.Width);
                    Canvas.SetTop(mask, a.Y * preview.Height);
                    preview.Children.Add(mask);
                }
            }
            modes.SelectionChanged += (_, _) => Draw();
            width.ValueChanged += (_, _) => Draw();
            height.ValueChanged += (_, _) => Draw();
            Draw();
            var dialog = new ContentDialog
            {
                XamlRoot = PageRoot.XamlRoot, Title = "去水印", Content = panel,
                PrimaryButtonText = "导出 MP4 副本", CloseButtonText = "取消"
            };
            if (await dialog.ShowAsync() != ContentDialogResult.Primary || closing) return;
            var bar = new ProgressBar { Width = 320 };
            var busy = new ContentDialog { XamlRoot = PageRoot.XamlRoot, Title = "正在修补画面",
                Content = bar, CloseButtonText = "取消导出" };
            busy.CloseButtonClick += (_, _) => cancel.Cancel();
            busy.Closing += (_, _) => { if (editing != null) cancel.Cancel(); };
            var showing = busy.ShowAsync();
            try
            {
                var copy = await Engine.RemoveMark(file, size, Areas(), trim.IsChecked == true ? content : size.Seconds,
                    new Progress<double>(p => bar.Value = p), cancel.Token);
                library.Jobs.Insert(0, new Job { Request = job.Request with { RequestId = Guid.NewGuid() },
                    Title = job.Title + " - 去水印", Output = copy, State = "已完成" });
                Save();
                Render();
            }
            finally
            {
                editing = null;
                if (!closing) { busy.Hide(); await showing; }
            }
        }
        catch (OperationCanceledException) { }
        catch (Exception) { if (!closing) Warn("未能导出去水印副本，请检查原视频、磁盘空间和 FFmpeg。原片未修改。"); }
        finally
        {
            editing = null;
            dialogOpen = false;
            try { File.Delete(frame); } catch (IOException) { }
        }
    }
}
