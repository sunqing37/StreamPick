import Foundation

// Inspect short-link destinations before fetching a page. Never follow an arbitrary URL
// from share metadata or send a playback request outside the supported CDN hosts.
private final class ShareRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        guard let source = task.originalRequest?.url, Douyin.isPlayback(source),
              let next = request.url, Douyin.isPlayback(next) else {
            completionHandler(nil)
            return
        }
        completionHandler(request)
    }
}

extension Douyin {
    struct Playback {
        let page: URL
        let url: URL
        let video: Video
        let size: Int64?
    }

    static func resolve(_ link: URL) async throws -> Playback {
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.timeoutIntervalForRequest = 18
        config.timeoutIntervalForResource = 35
        config.httpAdditionalHeaders = ["User-Agent": Douyin.agent]
        let session = URLSession(configuration: config, delegate: ShareRedirects(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        var current = link
        for _ in 0..<4 {
            try Task.checkCancellation()
            guard Douyin.accepts(current) else { break }
            guard let id = Douyin.videoID(current) else {
                let (_, response) = try await session.bytes(from: current)
                guard let http = response as? HTTPURLResponse, (300..<400).contains(http.statusCode),
                      let location = http.value(forHTTPHeaderField: "Location"),
                      let next = URL(string: location, relativeTo: current)?.absoluteURL else { break }
                current = next
                continue
            }
            guard let page = URL(string: "https://www.iesdouyin.com/share/video/\(id)/") else { break }
            let (stream, response) = try await session.bytes(from: page)
            let limit = 2_097_152
            guard (response as? HTTPURLResponse)?.statusCode == 200,
                  response.expectedContentLength <= Int64(limit) else { break }
            var data = Data()
            for try await byte in stream {
                guard data.count < limit else { throw Problem("抖音分享页过大，无法读取。") }
                data.append(byte)
            }
            let video = try Douyin.parse(String(decoding: data, as: UTF8.self), id: id)
            for url in video.urls.prefix(3) {
                try Task.checkCancellation()
                var request = URLRequest(url: url)
                request.setValue("bytes=0-1023", forHTTPHeaderField: "Range")
                do {
                    let (bytes, result) = try await session.bytes(for: request)
                    guard let http = result as? HTTPURLResponse, [200, 206].contains(http.statusCode),
                          let target = result.url, Douyin.isPlayback(target) else { continue }
                    var header = Data()
                    for try await byte in bytes {
                        header.append(byte)
                        if header.count == 12 { break }
                    }
                    guard header.count == 12, header[4..<8].elementsEqual("ftyp".utf8) else { continue }
                    let size = http.value(forHTTPHeaderField: "Content-Range")?.split(separator: "/").last
                        .flatMap { Int64($0) } ?? (http.statusCode == 200 ? http.expectedContentLength : -1)
                    return Playback(page: page, url: target, video: video, size: size > 0 ? size : nil)
                } catch { try Task.checkCancellation() }
            }
            throw Problem("已找到抖音作品，但播放地址暂时不可用，请稍后重新检查。")
        }
        throw Problem("无法打开抖音分享链接，请从公开的视频作品重新复制链接。")
    }
}
