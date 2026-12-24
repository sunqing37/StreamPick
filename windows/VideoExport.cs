using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;

namespace StreamPick;

internal enum VideoFormat { Original, MP4, MOV, MKV, WebM, AVI }

internal static partial class Engine
{
    public static async Task<string> Export(string input, string folder, VideoFormat format,
        IProgress<double> progress, CancellationToken token)
    {
        var name = Path.GetFileNameWithoutExtension(input);
        if (format == VideoFormat.Original) return await CopyVideo(input, folder, name, token);

        var size = await Measure(input, token);
        string[] codecs = format switch
        {
            VideoFormat.WebM => ["-c:v", "libvpx-vp9", "-crf", "30", "-b:v", "0", "-row-mt", "1",
                "-cpu-used", "4", "-c:a", "libopus", "-b:a", "160k"],
            VideoFormat.AVI => ["-c:v", "mpeg4", "-q:v", "3", "-c:a", "libmp3lame", "-ac", "2", "-b:a", "192k"],
            _ => ["-c:v", "libx264", "-preset", "veryfast", "-crf", "18", "-c:a", "aac", "-b:a", "192k"]
        };
        string[] flags = format is VideoFormat.MP4 or VideoFormat.MOV ? ["-movflags", "+faststart"] : [];
        string ext = "." + format.ToString().ToLowerInvariant();
        var pending = Path.Combine(folder, $".{Guid.NewGuid():N}.partial{ext}");
        try
        {
            await Run("ffmpeg", ["-v", "error", "-xerror", "-nostdin", "-protocol_whitelist", "file", "-i", input,
                "-map", "0:V:0", "-map", "0:a?", "-vf", "pad=ceil(iw/2)*2:ceil(ih/2)*2", "-pix_fmt", "yuv420p",
                .. codecs, .. flags, "-progress", "pipe:1", "-n", pending], token, line =>
            {
                if (line.StartsWith("out_time_us=") && long.TryParse(line[12..], out long us))
                    progress.Report(Math.Clamp(us / 10000d / size.Seconds, 0, 99));
            });
            var check = await Measure(pending, token);
            if (check.Width != size.Width + size.Width % 2 || check.Height != size.Height + size.Height % 2 ||
                check.Audio != size.Audio || Math.Abs(check.Seconds - size.Seconds) > Math.Max(1, size.Seconds * .01))
                throw new MediaError("导出文件的尺寸、音轨或时长不符，原视频已保留。");
            token.ThrowIfCancellationRequested();
            return Publish(pending, folder, name, ext);
        }
        finally { if (File.Exists(pending)) File.Delete(pending); }
    }
}

public sealed partial class MainWindow
{
    private void AddCopy(Job job, string path, string label)
    {
        library.Jobs.Insert(0, new Job
        {
            Request = job.Request with { RequestId = Guid.NewGuid() },
            Title = job.Title + " - " + label, Output = path, State = "已完成"
        });
    }

    private async Task AutoConvert(Job job, IProgress<(string, double)> progress, CancellationToken token)
    {
        // Persist the completed original before the optional, cancellable encoding step.
        Save();
        Render();
        progress.Report(("正在转为 MP4", -1));
        try
        {
            string file = job.Output!;
            var path = await Engine.Export(file, Path.GetDirectoryName(file)!, VideoFormat.MP4,
                new Progress<double>(p => progress.Report(("正在转为 MP4", p))), token);
            AddCopy(job, path, "MP4");
        }
        catch (OperationCanceledException) { }
        catch (Exception ex)
        {
            job.Error = "自动转 MP4 失败，原视频已保留。可点击「导出」重试。" +
                (ex is MediaError ? ex.Message : "");
        }
        finally { if (!closing) job.PendingMp4 = false; }
    }

    private async void ExportVideo(Job job)
    {
        if (dialogOpen || job.Output is not { } file) return;
        if (!File.Exists(file)) { Warn("找不到原始文件，请确认它未被移动。"); return; }
        dialogOpen = true;
        using var cancel = new CancellationTokenSource();
        editing = cancel;
        try
        {
            var choices = new ComboBox { Header = "导出格式", HorizontalAlignment = HorizontalAlignment.Stretch };
            var formats = Enum.GetValues<VideoFormat>();
            foreach (var option in formats)
                choices.Items.Add(option switch
                {
                    VideoFormat.Original => $"原格式（{Path.GetExtension(file).TrimStart('.').ToUpperInvariant()}，直接复制）",
                    VideoFormat.WebM => "WebM · VP9 / Opus",
                    VideoFormat.AVI => "AVI · MPEG-4 / MP3",
                    _ => $"{option} · H.264 / AAC"
                });
            choices.SelectedIndex = 0;
            var dialog = new ContentDialog
            {
                XamlRoot = PageRoot.XamlRoot, Title = "导出视频",
                Content = new StackPanel
                {
                    Width = 350, Spacing = 14, Children =
                    {
                        new TextBlock { Text = Path.GetFileName(file), TextWrapping = TextWrapping.Wrap, MaxLines = 2 },
                        choices,
                        new TextBlock { Text = "保留原视频。目标文件夹中如有同名文件，将自动添加序号。",
                            TextWrapping = TextWrapping.Wrap }
                    }
                },
                PrimaryButtonText = "选择保存目录", CloseButtonText = "取消"
            };
            if (await dialog.ShowAsync() != ContentDialogResult.Primary || closing || choices.SelectedIndex < 0) return;
            var format = formats[choices.SelectedIndex];
            if (await PickFolder() is not { Length: > 0 } folder || closing) return;
            bool original = format == VideoFormat.Original;
            var path = await ExportWithProgress(original ? "正在复制原视频" : $"正在转为 {format}", cancel,
                progress => Engine.Export(file, folder, format, progress, cancel.Token));
            AddCopy(job, path, original ? "副本" : format.ToString());
            Save();
            if (!closing) Render();
        }
        catch (OperationCanceledException) { }
        catch (MediaError ex) { if (!closing) Warn(ex.Message); }
        catch (Exception) { if (!closing) Warn("导出失败，请检查原视频、磁盘空间和保存目录权限。"); }
        finally { editing = null; dialogOpen = false; }
    }

    private async Task<string> ExportWithProgress(string title, CancellationTokenSource cancel,
        Func<IProgress<double>, Task<string>> export)
    {
        var bar = new ProgressBar { Width = 320, IsIndeterminate = true };
        var busy = new ContentDialog { XamlRoot = PageRoot.XamlRoot, Title = title,
            Content = bar, CloseButtonText = "取消导出" };
        bool finished = false;
        busy.Closing += (_, _) => { if (!finished) cancel.Cancel(); };
        var showing = busy.ShowAsync();
        try
        {
            return await export(new Progress<double>(p => { bar.IsIndeterminate = false; bar.Value = p; }));
        }
        finally
        {
            finished = true;
            if (!closing) { busy.Hide(); await showing; }
        }
    }
}
