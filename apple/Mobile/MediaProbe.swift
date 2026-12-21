import AVFoundation
import Foundation

struct MediaChoice: Codable, Identifiable {
    enum Kind: String, Codable {
        case file = "保存文件", offline = "离线观看", candidate = "检查视频"
    }
    let id: UUID
    let url: URL
    let title: String
    let kind: Kind
    let summary: String
    let suffix: String
    let height: Int?
    let sharePage: URL?

    init(url: URL, title: String, kind: Kind, summary: String, suffix: String = "", height: Int? = nil,
         sharePage: URL? = nil, id: UUID = UUID()) {
        self.id = id
        self.url = url
        self.title = title
        self.kind = kind
        self.summary = summary
        self.suffix = suffix
        self.height = height
        self.sharePage = sharePage
    }
}

enum MediaProbe {
    private static let maximum = 1_048_576

    static func inspect(_ link: URL, allowPage: Bool = true) async throws -> [MediaChoice] {
        if allowPage, Douyin.accepts(link) { return [try await douyin(link)] }
        let (data, response) = try await prefix(link)
        guard let url = response.url else { throw Problem("未取得最终地址。") }
        let type = response.mimeType?.lowercased() ?? ""
        let title = url.deletingPathExtension().lastPathComponent.isEmpty
            ? url.host ?? "视频" : String(url.deletingPathExtension().lastPathComponent.prefix(90))
        if data.count >= 12, String(decoding: data[4..<8], as: UTF8.self) == "ftyp" {
            let ext = type == "video/quicktime" || url.pathExtension.lowercased() == "mov" ? "mov" : "mp4"
            let size = response.value(forHTTPHeaderField: "Content-Range")?.split(separator: "/").last
                .flatMap { Int64($0) } ?? response.expectedContentLength
            var detail = ext.uppercased() + " · 原始文件"
            if size > 0 { detail += " · " + ByteCountFormatter.string(fromByteCount: size, countStyle: .file) }
            let metadata = try await checkAsset(url)
            detail += " · \(metadata.height)p · \(Int(metadata.duration)) 秒"
            return [MediaChoice(url: url, title: title, kind: .file, summary: detail, suffix: ext,
                                height: metadata.height)]
        }

        let body = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        if body.hasPrefix("#EXTM3U") {
            guard data.count < maximum else { throw Problem("播放列表过大，无法安全检查。") }
            return try variants(body, base: url, title: title)
        }
        guard allowPage && (type == "text/html" || body.hasPrefix("<")) else {
            throw Problem("未识别到可导出的 MP4、MOV 文件或 HLS 点播清单。")
        }

        let regex = try NSRegularExpression(
            pattern: #"<(?:video|source)\b[^>]*?\s+src\s*=\s*["']([^"']+)["']"#, options: .caseInsensitive)
        var seen = Set<URL>()
        let matches = regex.matches(in: body, range: NSRange(body.startIndex..., in: body))
        let choices: [MediaChoice] = matches.compactMap { match in
            guard let range = Range(match.range(at: 1), in: body),
                  let media = try? resolve(String(body[range]).replacingOccurrences(of: "&amp;", with: "&"), base: url),
                  seen.insert(media).inserted else { return nil }
            return MediaChoice(url: media, title: "视频 \(seen.count) · " + media.lastPathComponent,
                               kind: .candidate, summary: media.host ?? "")
        }
        guard !choices.isEmpty else { throw Problem("未找到可保存的视频。请从来源获取公开直链，动态网页或登录内容无法直接读取。") }
        return Array(choices.prefix(30))
    }

    static func retryChoice(_ choice: MediaChoice) async throws -> MediaChoice {
        if let page = choice.sharePage, Douyin.accepts(page) {
            return try await douyin(page, taskID: choice.id)
        }
        try await verifySelected(choice)
        return choice
    }

    private static func douyin(_ link: URL, taskID: UUID = UUID()) async throws -> MediaChoice {
        let playback = try await Douyin.resolve(link)
        var summary = "抖音 · MP4"
        if let duration = playback.video.duration { summary += " · \(Int(duration.rounded())) 秒" }
        if let size = playback.size {
            summary += " · " + ByteCountFormatter.string(fromByteCount: size, countStyle: .file)
        }
        return MediaChoice(url: playback.url, title: playback.video.title, kind: .file, summary: summary,
                           suffix: "mp4", sharePage: playback.page, id: taskID)
    }

    static func checkAsset(_ url: URL) async throws -> (height: Int, duration: Double) {
        let asset = AVURLAsset(url: url)
        guard try await !asset.load(.hasProtectedContent),
              try await asset.load(.isPlayable),
              let video = try await asset.loadTracks(withMediaType: .video).first
        else { throw Problem("视频受保护或系统无法播放。") }
        let duration = try await asset.load(.duration).seconds
        let height = try await video.load(.naturalSize).height
        guard duration.isFinite, duration > 0, duration < 31_536_000, height > 0, height < 65536
        else { throw Problem("无法验证视频时长或分辨率。") }
        return (Int(height), duration)
    }

    private static func prefix(_ link: URL) async throws -> (Data, HTTPURLResponse) {
        _ = try PickRequest.checkedURL(link.absoluteString)
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.timeoutIntervalForRequest = 20
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        var request = URLRequest(url: link)
        request.setValue("bytes=0-\(maximum - 1)", forHTTPHeaderField: "Range")
        let (stream, response) = try await session.bytes(for: request)
        guard let http = response as? HTTPURLResponse, let target = http.url,
              (try? PickRequest.checkedURL(target.absoluteString)) != nil,
              [200, 206].contains(http.statusCode)
        else { throw Problem("来源拒绝访问或链接已过期，请重新获取授权地址。") }
        var data = Data()
        for try await byte in stream {
            data.append(byte)
            if data.count == 12, String(decoding: data[4..<8], as: UTF8.self) == "ftyp" { break }
            if data.count >= maximum { break }
        }
        return (data, http)
    }

    private static func resolve(_ ref: String, base: URL) throws -> URL {
        guard let value = URL(string: ref, relativeTo: base)?.absoluteURL else { throw Problem("无效的媒体地址。") }
        return try PickRequest.checkedURL(value.absoluteString)
    }

    private static func variants(_ text: String, base: URL, title: String) throws -> [MediaChoice] {
        guard !text.contains("#EXT-X-KEY:"), !text.contains("#EXT-X-SESSION-KEY:") else {
            throw Problem("不支持加密或受 DRM 保护的播放列表。")
        }
        let lines = text.components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        var choices: [MediaChoice] = []
        for (index, line) in lines.enumerated() where line.hasPrefix("#EXT-X-STREAM-INF:") {
            guard index + 1 < lines.count, !lines[index + 1].hasPrefix("#") else { continue }
            // A child playlist would lose external audio. Never offer it as a complete video.
            if line.contains("AUDIO=") && lines.contains(where: {
                $0.hasPrefix("#EXT-X-MEDIA:") && $0.contains("TYPE=AUDIO") && $0.contains("URI=")
            }) { continue }
            let child = try resolve(lines[index + 1], base: base)
            let resolution = line.components(separatedBy: "RESOLUTION=").dropFirst().first?
                .components(separatedBy: ",").first
            let height = resolution?.split(separator: "x").last.flatMap { Int($0) }
            let label = resolution ?? "版本 \(choices.count + 1)"
            choices.append(MediaChoice(url: child, title: title, kind: .offline,
                                       summary: "\(label) · HLS · 内置音轨", height: height))
        }
        if text.contains("#EXT-X-STREAM-INF:") {
            guard !choices.isEmpty else { throw Problem("此清单包含外置音轨或无可用版本，请使用桌面端选轨。") }
            return choices
        }
        try verifyVOD(lines, base: base)
        return [MediaChoice(url: base, title: title, kind: .offline, summary: "HLS · 原始点播流")]
    }

    static func verifySelected(_ choice: MediaChoice) async throws {
        guard choice.kind == .offline else { return }
        let (data, response) = try await prefix(choice.url)
        guard data.count < maximum, let url = response.url else { throw Problem("无法完整读取清单。") }
        let lines = String(decoding: data, as: UTF8.self).components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        try verifyVOD(lines, base: url)
    }

    private static func verifyVOD(_ lines: [String], base: URL) throws {
        guard lines.first == "#EXTM3U", lines.contains("#EXT-X-ENDLIST"),
              lines.contains(where: { $0.hasPrefix("#EXTINF:") }),
              !lines.contains(where: {
                  $0.hasPrefix("#EXT-X-KEY:") || $0.hasPrefix("#EXT-X-SESSION-KEY:") ||
                  $0.hasPrefix("#EXT-X-STREAM-INF:") || $0.hasPrefix("#EXT-X-PART:")
              })
        else { throw Problem("仅支持未加密且已结束的 HLS 点播视频。") }
        for line in lines {
            if !line.hasPrefix("#") { _ = try resolve(line, base: base) }
            if let range = line.range(of: "URI=\""), let ref = line[range.upperBound...].split(separator: "\"").first {
                _ = try resolve(String(ref), base: base)
            }
        }
    }
}
