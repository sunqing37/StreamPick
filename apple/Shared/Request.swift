import Foundation

struct Problem: LocalizedError {
    let text: String
    init(_ text: String) { self.text = text }
    var errorDescription: String? { text }
}

struct PickRequest: Codable, Identifiable {
    let version: Int
    let requestId: UUID
    let pageUrl: String
    let title: String
    let mediaUrl: String?

    var id: UUID { requestId }
    var source: String { mediaUrl ?? pageUrl }

    init(url: URL, title: String = "") {
        version = 1
        requestId = UUID()
        pageUrl = url.absoluteString
        self.title = title
        mediaUrl = nil
    }

    static func checkedURL(_ text: String) throws -> URL {
        guard text.utf8.count <= 16384,
              let url = URL(string: text, encodingInvalidCharacters: false),
              ["http", "https"].contains(url.scheme?.lowercased() ?? ""),
              url.user == nil, url.password == nil,
              url.host?.isEmpty == false
        else { throw Problem("请输入完整的 HTTP 或 HTTPS 视频链接。") }
        return url
    }

    private static let shareLinks = try! NSRegularExpression(
        pattern: #"https?://[^\s<>"，。；：！？、（）【】《》「」『』“”]+"#,
        options: .caseInsensitive
    )

    static func linkFromShareText(_ text: String) throws -> URL {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let url = try? checkedURL(trimmed) { return url }

        let punctuation = CharacterSet(charactersIn: ".,;!?'\u{2019}")
        for match in shareLinks.matches(in: trimmed, range: NSRange(trimmed.startIndex..., in: trimmed)) {
            guard let range = Range(match.range, in: trimmed) else { continue }
            let candidate = trimmed[range].trimmingCharacters(in: punctuation)
            if let url = try? checkedURL(candidate) { return url }
        }
        throw Problem("请输入完整的 HTTP 或 HTTPS 视频链接。")
    }

    static func parse(_ data: Data) throws -> Self {
        guard data.count <= 65536,
              let dict = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              Set(dict.keys).isSubset(of: ["version", "requestId", "pageUrl", "title", "mediaUrl"]),
              let request = try? JSONDecoder().decode(Self.self, from: data),
              request.version == 1, request.title.count <= 1024
        else { throw Problem("不支持的请求，请检查扩展版本。") }
        _ = try checkedURL(request.pageUrl)
        if let selected = request.mediaUrl { _ = try checkedURL(selected) }
        return request
    }
}

enum Inbox {
    static func sharedDirectory() throws -> URL {
        guard let id = Bundle.main.object(forInfoDictionaryKey: "SharedGroup") as? String,
              let group = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: id)
        else { throw Problem("无法访问共享空间，请检查 App Group 配置。") }
        return group.appendingPathComponent("Incoming")
    }

    static func support() throws -> URL {
        try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                    appropriateFor: nil, create: true)
            .appendingPathComponent("StreamPick")
    }

    static func save(_ data: Data, to file: URL) throws {
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(),
                                                withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        try data.write(to: file, options: .atomic)
    }

    static func send(_ request: PickRequest, to directory: URL) throws {
        let data = try JSONEncoder().encode(request)
        _ = try PickRequest.parse(data)
        try save(data, to: directory.appendingPathComponent(request.id.uuidString + ".json"))
    }

    // Remove only after the receiver has persisted the task and its request ID.
    static func consume(_ directory: URL, accept: (PickRequest) throws -> Void) throws {
        let fm = FileManager.default
        guard fm.fileExists(atPath: directory.path) else { return }
        let files = try fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        for file in files where file.pathExtension == "json" {
            guard let request = try? PickRequest.parse(Data(contentsOf: file)),
                  request.id.uuidString == file.deletingPathExtension().lastPathComponent
            else { continue }
            try accept(request)
            try fm.removeItem(at: file)
        }
    }
}
