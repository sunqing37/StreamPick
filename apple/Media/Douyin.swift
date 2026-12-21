import Foundation

/// Reads the original playback URLs published in a Douyin mobile share page.
enum Douyin {
    static let agent = "Mozilla/5.0 (iPhone; CPU iPhone OS 17_4 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.4 Mobile/15E148 Safari/604.1"
    private static let sites = ["www.iesdouyin.com", "iesdouyin.com", "www.douyin.com", "douyin.com"]

    static func accepts(_ url: URL) -> Bool {
        isHTTPS(url) && (url.host?.lowercased() == "v.douyin.com" || videoID(url) != nil)
    }

    private static func isHTTPS(_ url: URL) -> Bool {
        url.scheme?.lowercased() == "https" && (url.port ?? 443) == 443 &&
        url.user == nil && url.password == nil && url.absoluteString.utf8.count <= 16384
    }

    static func videoID(_ url: URL) -> String? {
        guard sites.contains(url.host?.lowercased() ?? "") else { return nil }
        let parts = url.path.split(separator: "/")
        guard parts.dropLast() == ["video"] || parts.dropLast() == ["share", "video"],
              let id = parts.last, (10...22).contains(id.count),
              id.utf8.allSatisfy({ (48...57).contains($0) }) else { return nil }
        return String(id)
    }

    static func isPlayback(_ url: URL) -> Bool {
        guard isHTTPS(url), let host = url.host?.lowercased() else { return false }
        return host == "aweme.snssdk.com" || host.hasSuffix(".douyinvod.com")
    }

    struct Video {
        let title: String
        let urls: [URL]
        let duration: Double?
    }

    static func parse(_ html: String, id: String) throws -> Video {
        typealias Object = [String: Any]
        let missing = Problem("抖音分享页未提供可用视频，请确认作品仍公开可播放。")
        guard let marker = html.range(of: #"window\._ROUTER_DATA\s*=\s*(?=\{)"#, options: .regularExpression),
              let end = html[marker.upperBound...].range(of: "</script>", options: .caseInsensitive),
              let last = html[marker.upperBound..<end.lowerBound].lastIndex(of: "}"),
              let data = try? JSONSerialization.jsonObject(with: Data(html[marker.upperBound...last].utf8)) as? Object,
              let loaders = data["loaderData"] as? Object,
              let page = loaders["video_(id)/page"] as? Object,
              let info = page["videoInfoRes"] as? Object,
              let items = info["item_list"] as? [Object] else { throw missing }
        for item in items {
            let itemID = item["aweme_id"] as? String ?? (item["aweme_id"] as? NSNumber)?.stringValue
            guard itemID == id, let video = item["video"] as? Object,
                  let play = video["play_addr"] as? Object, let list = play["url_list"] as? [String] else { continue }
            let urls = list.compactMap { try? PickRequest.checkedURL($0) }.filter(isPlayback)
            guard !urls.isEmpty else { continue }
            let title = (item["desc"] as? String ?? "").split(whereSeparator: \.isWhitespace).joined(separator: " ")
            let ms = (video["duration"] as? NSNumber)?.doubleValue ?? 0
            return Video(title: title.isEmpty ? "抖音视频 \(id)" : String(title.prefix(150)),
                         urls: urls, duration: ms > 0 && ms < 31_536_000_000 ? ms / 1000 : nil)
        }
        throw missing
    }
}
