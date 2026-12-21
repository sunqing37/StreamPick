import Foundation
#if os(macOS)
import CoreServices
import CryptoKit
#endif

struct Release: Decodable {
    struct Asset: Decodable {
        let name: String
        let digest: String?
    }

    let tag_name: String
    let draft: Bool
    let prerelease: Bool
    let assets: [Asset]

    static let current = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
    static let repository = "https://github.com/sunqing37/StreamPick/releases"
    var page: URL { URL(string: "\(Self.repository)/tag/\(tag_name)")! }

    private static func components(_ version: String) throws -> [Int] {
        let parts = version.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 3 else { throw Problem("无法识别版本号，预期格式为 X.Y.Z。") }
        return try parts.map { part in
            guard part.utf8.allSatisfy({ (48...57).contains($0) }), let value = Int(part) else {
                throw Problem("无法识别版本号，预期格式为 X.Y.Z。")
            }
            return value
        }
    }

    static func available() async throws -> Release? {
        let endpoint = URL(string: "https://api.github.com/repos/sunqing37/StreamPick/releases/latest")!
        var request = URLRequest(url: endpoint, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("StreamPick/\(current)", forHTTPHeaderField: "User-Agent")
        let (data, response) = try await URLSession.shared.data(for: request)
        switch (response as? HTTPURLResponse)?.statusCode {
        case 200: break
        case 404: throw Problem("暂未找到公开的稳定版。")
        case 403, 429: throw Problem("GitHub 限制了访问，请稍后重试。")
        default: throw Problem("无法查询 GitHub 发布信息，请稍后重试。")
        }
        guard response.url == endpoint, let release = try? JSONDecoder().decode(Release.self, from: data),
              !release.draft, !release.prerelease, release.tag_name.hasPrefix("v") else {
            throw Problem("无法识别 GitHub 稳定版信息。")
        }
        let latest = try components(String(release.tag_name.dropFirst()))
        return try components(current).lexicographicallyPrecedes(latest) ? release : nil
    }

    #if os(macOS)
    func download() async throws -> URL {
        #if arch(arm64)
        let name = "StreamPick-mac-arm64.zip"
        guard let asset = assets.first(where: { $0.name == name }) else {
            throw Problem("此版本尚未提供 Apple 芯片 Mac 安装包。")
        }
        guard let digest = asset.digest?.lowercased(), digest.hasPrefix("sha256:"), digest.count == 71 else {
            throw Problem("发布页缺少有效的 SHA-256 校验值，已停止下载。")
        }
        let source = URL(string: "\(Self.repository)/download/\(tag_name)/\(name)")!
        let (file, response) = try await URLSession.shared.download(from: source)
        let manager = FileManager.default
        defer { try? manager.removeItem(at: file) }
        guard (response as? HTTPURLResponse)?.statusCode == 200, response.url?.scheme == "https" else {
            throw Problem("无法下载更新包，请稍后重试。")
        }
        try Task.checkCancellation()
        let data = try Data(contentsOf: file, options: .mappedIfSafe)
        let hash = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        guard digest == "sha256:" + hash else {
            throw Problem("更新包 SHA-256 校验失败，已丢弃下载文件。")
        }
        // Preserve Gatekeeper checks when Archive Utility extracts the application.
        let quarantine: [String: Any] = [
            kLSQuarantineTypeKey as String: kLSQuarantineTypeWebDownload,
            kLSQuarantineDataURLKey as String: source,
            kLSQuarantineOriginURLKey as String: page
        ]
        try (file as NSURL).setResourceValue(quarantine, forKey: .quarantinePropertiesKey)
        let downloads = try manager.url(for: .downloadsDirectory, in: .userDomainMask,
                                        appropriateFor: nil, create: true)
        let base = "StreamPick-\(tag_name)-mac-arm64"
        var destination = downloads.appendingPathComponent(base + ".zip")
        if manager.fileExists(atPath: destination.path) {
            destination = downloads.appendingPathComponent("\(base)-\(UUID().uuidString.prefix(8)).zip")
        }
        try Task.checkCancellation()
        try manager.moveItem(at: file, to: destination)
        return destination
        #else
        throw Problem("当前发行包仅支持搭载 Apple 芯片的 Mac。")
        #endif
    }
    #else
    static var store: URL? {
        guard let value = Bundle.main.object(forInfoDictionaryKey: "UpdateURL") as? String,
              let url = URL(string: value), url.scheme == "https", url.user == nil, url.password == nil,
              url.port == nil, url.host == "apps.apple.com" || url.host == "testflight.apple.com"
        else { return nil }
        return url
    }
    #endif
}
