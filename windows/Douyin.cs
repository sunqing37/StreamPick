using System.Net;
using System.Text.Json;
using System.Text.RegularExpressions;

namespace StreamPick;

// Read the public mobile share document, without executing its scripts or copying cookies.
internal static class Douyin
{
    private static readonly HttpClient Client = new(new HttpClientHandler
    {
        AllowAutoRedirect = false, UseCookies = false, AutomaticDecompression = DecompressionMethods.All
    })
    {
        Timeout = TimeSpan.FromSeconds(15), MaxResponseContentBufferSize = 2 * 1024 * 1024
    };

    private static readonly Regex VideoPath = new(@"^/(?:share/)?video/([0-9]{10,22})/?$");
    private static readonly Regex Router = new(@"window\._ROUTER_DATA\s*=\s*(?=\{)");

    public static bool IsShare(Uri uri) => uri.IsDefaultPort && uri.UserInfo == "" &&
        (uri.Host == "v.douyin.com" ||
         (uri.Host is "www.douyin.com" or "douyin.com" or "www.iesdouyin.com" or "iesdouyin.com"
            && VideoPath.IsMatch(uri.AbsolutePath)));

    public static async Task<(Request Source, double ContentSeconds)> Resolve(Request request, CancellationToken token)
    {
        var uri = new Uri(request.PageUrl);
        if (request.MediaUrl != null || !IsShare(uri)) return (request, 0);
        try
        {
            for (int hop = 0; hop < 4 && IsShare(uri); hop++)
            {
                string id = VideoPath.Match(uri.AbsolutePath).Groups[1].Value;
                if (id.Length != 0 && uri.Host != "v.douyin.com")
                    uri = new Uri($"https://www.iesdouyin.com/share/video/{id}/");
                else if (uri.Scheme != "https") break;

                using var message = new HttpRequestMessage(HttpMethod.Get, uri);
                message.Headers.UserAgent.ParseAdd("Mozilla/5.0 (Linux; Android 14; Mobile) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Mobile Safari/537.36");
                using var response = await Client.SendAsync(message, token);
                if ((int)response.StatusCode is >= 300 and < 400 && response.Headers.Location is { } target)
                {
                    var next = new Uri(uri, target);
                    if (next.Scheme != "https" || id.Length > 0) break;
                    uri = next;
                    continue;
                }
                if (!response.IsSuccessStatusCode || id.Length == 0) break;
                var html = await response.Content.ReadAsStringAsync(token);
                return ReadVideo(html, id, request) ?? (request, 0);
            }
        }
        catch (Exception ex) when (ex is HttpRequestException or JsonException or UriFormatException ||
                                   ex is OperationCanceledException && !token.IsCancellationRequested)
        {
            // The ordinary extractor can still handle some pages when the share template changes.
        }
        return (request, 0);
    }

    private static (Request, double)? ReadVideo(string html, string id, Request request)
    {
        var marker = Router.Match(html);
        if (!marker.Success) return null;
        var reader = new Utf8JsonReader(System.Text.Encoding.UTF8.GetBytes(html[(marker.Index + marker.Length)..]));
        using var doc = JsonDocument.ParseValue(ref reader);
        var root = doc.RootElement;
        foreach (var field in new[] { "loaderData", "video_(id)/page", "videoInfoRes", "item_list" })
        {
            if (root.ValueKind != JsonValueKind.Object || !root.TryGetProperty(field, out var child)) return null;
            root = child;
        }
        if (root.ValueKind != JsonValueKind.Array) return null;
        foreach (var item in root.EnumerateArray())
        {
            if (item.ValueKind != JsonValueKind.Object || !item.TryGetProperty("aweme_id", out var key)
                || key.ToString() != id || !item.TryGetProperty("video", out var video)
                || video.ValueKind != JsonValueKind.Object || !video.TryGetProperty("play_addr", out var addr)
                || addr.ValueKind != JsonValueKind.Object || !addr.TryGetProperty("url_list", out var urls)
                || urls.ValueKind != JsonValueKind.Array) continue;
            foreach (var entry in urls.EnumerateArray())
            {
                if (entry.ValueKind != JsonValueKind.String || !Request.ValidUrl(entry.GetString())) continue;
                var url = new Uri(entry.GetString()!);
                if (url.Scheme != "https" || !url.IsDefaultPort ||
                    !(url.Host == "aweme.snssdk.com" || url.Host.EndsWith(".douyinvod.com", StringComparison.Ordinal))) continue;
                var title = item.TryGetProperty("desc", out var desc) ? desc.ToString().Trim() : "";
                double seconds = video.TryGetProperty("duration", out var ms) && ms.ValueKind == JsonValueKind.Number
                    && ms.TryGetInt64(out long length) && length > 0 ? length / 1000d : 0;
                title = Regex.Replace(title, @"\s+", " ");
                return (request with { MediaUrl = entry.GetString(), Title = title.Length == 0 ? $"抖音视频 {id}" : title }, seconds);
            }
        }
        return null;
    }
}
