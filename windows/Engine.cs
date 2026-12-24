using System.Diagnostics;
using System.Globalization;
using System.Text;
using System.Text.Json;
using System.Text.RegularExpressions;

namespace StreamPick;

internal sealed record Track(string Id, int Height, string Label, bool Silent, bool ExpectAudio);
internal sealed record Media(string Title, double Duration, List<Track> Video, List<Track> Audio, double ContentSeconds);
internal sealed record Plan(Track Video, Track? Audio, double Duration, string Folder, double ContentSeconds = 0);
internal sealed class MediaError(string message) : Exception(message);

internal static partial class Engine
{
    private static readonly string Tools = Path.Combine(AppContext.BaseDirectory, "tools");
    private static readonly Regex FormatId = new(@"^[a-zA-Z0-9_.-]{1,160}$");
    private static string Field(JsonElement obj, string key) =>
        obj.TryGetProperty(key, out var value) ? value.ToString() : "";
    private static double Number(JsonElement obj, string key) =>
        double.TryParse(Field(obj, key), NumberStyles.Float, CultureInfo.InvariantCulture, out var n) && double.IsFinite(n) ? n : 0;
    private static bool Flag(JsonElement obj, string key) =>
        obj.TryGetProperty(key, out var value) && value.ValueKind == JsonValueKind.True;

    // Never invoke a shell or persist subprocess output containing temporary URLs.
    private static async Task<string> Run(string tool, IEnumerable<string> args, CancellationToken token,
        Action<string>? lineReceived = null)
    {
        var path = Path.Combine(Tools, tool + ".exe");
        if (!File.Exists(path)) throw new MediaError($"缺少 {tool}，请重新安装拾流。");
        var start = new ProcessStartInfo(path)
        {
            CreateNoWindow = true, UseShellExecute = false, RedirectStandardOutput = true,
            RedirectStandardError = true, StandardOutputEncoding = Encoding.UTF8, StandardErrorEncoding = Encoding.UTF8
        };
        foreach (var arg in args) start.ArgumentList.Add(arg);
        token.ThrowIfCancellationRequested();
        using var process = Process.Start(start) ?? throw new MediaError("无法启动媒体工具。");
        using var registration = token.Register(() =>
        {
            try { if (!process.HasExited) process.Kill(entireProcessTree: true); }
            catch (InvalidOperationException) { }
        });
        var errors = process.StandardError.ReadToEndAsync();
        var output = new StringBuilder();
        while (await process.StandardOutput.ReadLineAsync() is { } line)
        {
            if (lineReceived == null) output.AppendLine(line);
            else lineReceived(line);
        }
        await process.WaitForExitAsync();
        var error = await errors;
        token.ThrowIfCancellationRequested();
        if (process.ExitCode != 0)
        {
            if (error.Contains("Requested format", StringComparison.OrdinalIgnoreCase))
                throw new MediaError("该清晰度或音轨已失效，请重新选轨。");
            if (error.Contains("space", StringComparison.OrdinalIgnoreCase))
                throw new MediaError("空间不足，请清理磁盘后继续。");
            if (error.Contains("DRM", StringComparison.OrdinalIgnoreCase))
                throw new MediaError("无法保存受保护的内容。");
            if (tool == "ffmpeg")
                throw new MediaError("视频处理失败，请检查文件、编码支持和目标目录权限。");
            if (error.Contains("[Douyin]", StringComparison.OrdinalIgnoreCase))
                throw new MediaError("抖音分享页未提供可用的公开视频，请确认作品仍可访问，或在浏览器中播放后用扩展选择视频。");
            if (error.Contains("403") || error.Contains("login", StringComparison.OrdinalIgnoreCase))
                throw new MediaError("来源拒绝访问，请重新获取有权下载的链接。");
            throw new MediaError(tool == "ffprobe" ? "未能读取下载文件，请重试。" : "无法读取视频，请检查网络和来源，或从扩展选择媒体直链。");
        }
        return output.ToString();
    }

    private static IEnumerable<string> Options(Request request)
    {
        string[] options = ["--ignore-config", "--no-plugin-dirs", "--no-playlist", "--playlist-items", "1",
            "--no-warnings", "--encoding", "utf-8", "--socket-timeout", "20", "--ffmpeg-location", Tools,
            "--match-filter", "!is_live & !has_drm", "--no-cache-dir"];
        if (request.MediaUrl == null) return options;
        var page = new Uri(request.PageUrl);
        var media = new Uri(request.MediaUrl);
        if (page.Scheme == "https" && media.Scheme != "https") return options;
        return [.. options, "--referer", page.GetLeftPart(UriPartial.Authority) + "/"];
    }

    public static async Task<Media> Inspect(Request request, CancellationToken token)
    {
        using var timeout = CancellationTokenSource.CreateLinkedTokenSource(token);
        timeout.CancelAfter(TimeSpan.FromMinutes(2));
        string data;
        bool sharedVideo;
        double contentSeconds;
        try
        {
            var resolved = await Douyin.Resolve(request, timeout.Token);
            sharedVideo = resolved.Source.MediaUrl != request.MediaUrl;
            request = resolved.Source;
            contentSeconds = resolved.ContentSeconds;
            data = await Run("yt-dlp", [.. Options(request), "--dump-single-json", "--", request.Source], timeout.Token);
        }
        catch (OperationCanceledException) when (!token.IsCancellationRequested)
        { throw new MediaError("解析超时，请重试或选择直链。"); }
        using var doc = JsonDocument.Parse(data);
        var info = doc.RootElement;
        if (Flag(info, "is_live") || Field(info, "live_status") is "is_live" or "is_upcoming" or "post_live"
            || Flag(info, "has_drm") || Field(info, "_type") is "playlist" or "multi_video")
            throw new MediaError("仅支持单个、无 DRM 保护的点播视频，请从扩展选择具体视频。");
        var video = new List<Track>();
        var audio = new List<Track>();
        var ids = new HashSet<string>();
        var formats = info.TryGetProperty("formats", out var list) && list.ValueKind == JsonValueKind.Array
            ? list.EnumerateArray().ToArray() : [info];
        foreach (var f in formats.Reverse())
        {
            var id = Field(f, "format_id");
            var v = Field(f, "vcodec");
            var a = Field(f, "acodec");
            if (!FormatId.IsMatch(id) || Flag(f, "has_drm") || !Request.ValidUrl(Field(f, "url"))
                || !ids.Add(id) || v == "none" && a == "none") continue;
            int height = (int)Number(f, "height");
            var language = Field(f, "language");
            var size = Math.Max(Number(f, "filesize"), Number(f, "filesize_approx"));
            var kbps = Number(f, "tbr");
            string label = string.Join("  ·  ", new[]
            {
                v == "none" ? language.Length > 0 ? language : "原声" : height > 0 ? $"{height}p" : "原始画质",
                Field(f, "ext").ToUpperInvariant(), (v == "none" ? a : v).Split('.')[0],
                kbps > 0 ? $"{kbps:0} kbps" : "", size > 0 ? $"约 {size / 1048576:0.#} MB" : "",
                v != "none" && a == "none" ? "独立视频" : "", id
            }.Where(s => s.Length > 0));
            (v == "none" ? audio : video).Add(new(id, height, label, a == "none", a is not ("" or "none")));
        }
        if (video.Count == 0) throw new MediaError("未发现可保存的视频，请切换来源或重新播放后检测。");
        var title = sharedVideo ? request.Title : Field(info, "title");
        if (string.IsNullOrWhiteSpace(title)) title = request.Title;
        return new(title, Number(info, "duration"), video.OrderByDescending(t => t.Height).ToList(), audio, contentSeconds);
    }

    public static string Workspace(Guid id) => Path.Combine(Storage.Root, "Parts", id.ToString("N"));

    public static async Task<string> Download(Request request, string title, Plan plan,
        IProgress<(string, double)> progress, CancellationToken token)
    {
        string dir = Workspace(request.RequestId);
        Directory.CreateDirectory(dir);
        Directory.CreateDirectory(plan.Folder);
        string format = plan.Video.Id + (plan.Audio == null ? "" : "+" + plan.Audio.Id);
        progress.Report(("正在下载", -1));
        // Keep the original page in the queue and refresh the site's playback address on resume.
        request = (await Douyin.Resolve(request, token)).Source;
        await Run("yt-dlp", [.. Options(request), "--no-simulate", "--continue", "--no-mtime",
            "--abort-on-unavailable-fragments", "--concurrent-fragments", "4", "--newline", "--progress",
            "--progress-template", "download:SP:%(progress._percent_str)s", "--no-colors",
            "--merge-output-format", "mp4/mkv", "-f", format,
            "-o", Path.Combine(dir, "media.%(ext)s"), "--", request.Source], token, line =>
        {
            if (line.StartsWith("SP:") && double.TryParse(line[3..].Trim().TrimEnd('%'),
                NumberStyles.Float, CultureInfo.InvariantCulture, out var percent))
                progress.Report(("正在下载", Math.Clamp(percent, 0, 100)));
            if (line.StartsWith("[Merger]")) progress.Report(("正在合并", -1));
        });
        progress.Report(("校验音视频", -1));
        string[] extensions = [".mp4", ".webm", ".mkv", ".mov", ".m4v", ".ts", ".flv", ".avi", ".ogv", ".3gp"];
        var file = Directory.EnumerateFiles(dir, "media.*").SingleOrDefault(f =>
            Path.GetFileNameWithoutExtension(f) == "media" && extensions.Contains(Path.GetExtension(f).ToLowerInvariant()));
        if (file == null) throw new MediaError("没有生成可用的视频文件，请重新选轨。");
        var result = await Run("ffprobe", ["-v", "error", "-protocol_whitelist", "file",
            "-show_entries", "stream=codec_type,height:format=duration", "-of", "json", file], token);
        using var doc = JsonDocument.Parse(result);
        var streams = doc.RootElement.GetProperty("streams").EnumerateArray().ToArray();
        var duration = Number(doc.RootElement.GetProperty("format"), "duration");
        if (!streams.Any(s => Field(s, "codec_type") == "video" &&
                (plan.Video.Height == 0 || Number(s, "height") == plan.Video.Height)) ||
            (plan.Audio != null || plan.Video.ExpectAudio) && !streams.Any(s => Field(s, "codec_type") == "audio") ||
            duration <= 0 || plan.Duration > 0 && Math.Abs(duration - plan.Duration) > Math.Max(4, plan.Duration * .03))
            throw new MediaError("文件时长、画质或音轨与选择不符，请重新选轨。");

        var name = new string(title.Where(c => !Path.GetInvalidFileNameChars().Contains(c) && !char.IsControl(c))
            .Take(90).ToArray()).Trim().TrimEnd('.');
        if (name.Length == 0 || Regex.IsMatch(name, @"^(con|prn|aux|nul|com\d|lpt\d)(\.|$)", RegexOptions.IgnoreCase))
            name = "StreamPick-" + name;
        return await CopyVideo(file, plan.Folder, name, token);
    }

    private static async Task<string> CopyVideo(string file, string folder, string name, CancellationToken token)
    {
        string pending = Path.Combine(folder, $".{Guid.NewGuid():N}.partial");
        try
        {
            await using (var source = File.OpenRead(file))
            await using (var target = new FileStream(pending, FileMode.CreateNew, FileAccess.Write, FileShare.None))
                await source.CopyToAsync(target, token);
            token.ThrowIfCancellationRequested();
            return Publish(pending, folder, name, Path.GetExtension(file));
        }
        finally { if (File.Exists(pending)) File.Delete(pending); }
    }

    // Move the completed file on the destination volume without replacing an existing file.
    private static string Publish(string pending, string folder, string name, string ext)
    {
        for (int n = 1; ; n++)
        {
            var destination = Path.Combine(folder, name + (n == 1 ? "" : $" ({n})") + ext);
            try { File.Move(pending, destination); return destination; }
            catch (IOException) when (File.Exists(destination)) { }
        }
    }
}
