import AVFoundation
import UIKit

struct MobileTransfer: Identifiable, Codable {
    enum Stage: String, Codable {
        case active = "传输中", paused = "已暂停", checking = "正在校验", failed = "需要处理", complete = "已完成"
    }
    let choice: MediaChoice
    var stage = Stage.active
    var progress: Double?
    var message = ""
    var relativePath: String?
    var autoMP4Pending: Bool?
    var id: UUID { choice.id }

    // iOS may change the sandbox's absolute path across launches.
    var file: URL? {
        guard let relativePath else { return nil }
        let home = URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)
        let candidate = home.appendingPathComponent(relativePath).standardizedFileURL
        return candidate.path.hasPrefix(home.path + "/") ? candidate : nil
    }

    var mp4Copy: URL? {
        guard choice.kind == .file, let file, file.pathExtension.lowercased() != "mp4" else { return nil }
        let copy = file.deletingPathExtension().appendingPathExtension("mp4")
        return FileManager.default.fileExists(atPath: copy.path) ? copy : nil
    }
}

private struct MobileArchive: Codable {
    var incoming: [PickRequest]
    var transfers: [MobileTransfer]
}

@MainActor
final class TransferCenter: NSObject, ObservableObject, URLSessionDownloadDelegate, AVAssetDownloadDelegate {
    static let shared = TransferCenter()
    @Published private(set) var incoming: [PickRequest] = []
    @Published private(set) var transfers: [MobileTransfer] = []
    @Published var notice: String?
    @Published private(set) var restoring = true
    @Published private(set) var conversions = [UUID: Task<Void, Never>]()
    @Published private(set) var preparingExport = false

    private var usable = true
    private var tasks: [UUID: URLSessionTask] = [:]
    private var completions: [String: () -> Void] = [:]
    private var finishedSessions = Set<String>()
    private var checking = Set<UUID>()
    private var automaticConversions = Set<UUID>()
    private var interruptedConversions = Set<UUID>()
    private let fm = FileManager.default
    private var database: URL { get throws { try Inbox.support().appendingPathComponent("Transfers.json") } }

    private func configuration(_ kind: String) -> URLSessionConfiguration {
        let config = URLSessionConfiguration.background(withIdentifier: (Bundle.main.bundleIdentifier ?? "io.streampick.mobile") + "." + kind)
        config.sessionSendsLaunchEvents = true
        config.isDiscretionary = false
        config.httpShouldSetCookies = false
        return config
    }

    private lazy var files = URLSession(configuration: configuration("files"), delegate: self, delegateQueue: .main)
    private lazy var assets = AVAssetDownloadURLSession(configuration: configuration("hls"),
                                                       assetDownloadDelegate: self, delegateQueue: .main)

    private override init() {
        super.init()
        do {
            if fm.fileExists(atPath: try database.path) {
                let archive = try JSONDecoder().decode(MobileArchive.self, from: Data(contentsOf: database))
                incoming = archive.incoming
                transfers = archive.transfers
            }
        } catch {
            usable = false
            notice = "任务记录无法读取，已保留原文件。"
        }
        Task { await restore() }
    }

    private func restore() async {
        defer {
            restoring = false
            resumeAutomaticConversions()
        }
        let downloads = await files.allTasks
        let streams = await assets.allTasks
        guard usable else { return }
        for task in downloads + streams {
            guard let value = task.taskDescription, let id = UUID(uuidString: value),
                  let index = transfers.firstIndex(where: { $0.id == id }),
                  task.state == .running || task.state == .suspended
            else { continue }
            tasks[id] = task
            transfers[index].stage = task.state == .running ? .active : .paused
        }
        for i in transfers.indices {
            let item = transfers[i]
            guard tasks[item.id] == nil else { continue }
            // A background download can finish moving the file just before the app is terminated.
            if item.choice.kind == .file, item.relativePath == nil,
               let saved = try? destination(for: item), fm.fileExists(atPath: saved.path) {
                try? record(saved, for: i)
            }
            if let file = transfers[i].file, fm.fileExists(atPath: file.path) {
                if item.stage != .complete { validate(item.id) }
            } else if item.stage != .failed {
                transfers[i].stage = .failed
                transfers[i].message = "系统任务或本地文件已失效，请重试。"
                transfers[i].relativePath = nil
            }
        }
        persist()
        receiveShares()
    }

    func receiveShares() {
        guard usable else { return }
        do {
            try Inbox.consume(Inbox.sharedDirectory()) { request in
                if !incoming.contains(where: { $0.id == request.id || $0.source == request.source }) {
                    incoming.insert(request, at: 0)
                }
                try write()
            }
        } catch { notice = "无法读取分享内容，请检查 App Group 和可用空间。" }
    }

    func dismissShare(_ id: UUID) {
        incoming.removeAll { $0.id == id }
        persist()
    }

    private func write() throws {
        guard usable else { throw Problem("任务记录不可用。") }
        let data = try JSONEncoder().encode(MobileArchive(incoming: incoming, transfers: transfers))
        let path = try database
        try Inbox.save(data, to: path)
        var folder = path.deletingLastPathComponent()
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? folder.setResourceValues(values)
    }

    private func persist() {
        do { try write() } catch { notice = "无法保存任务记录，请检查设备剩余空间。" }
    }

    private func resumeFile(_ id: UUID) throws -> URL {
        try Inbox.support().appendingPathComponent("Resume/\(id.uuidString).data")
    }

    private func destination(for item: MobileTransfer) throws -> URL {
        guard ["mp4", "mov"].contains(item.choice.suffix) else { throw Problem("不支持的文件类型。") }
        return try Inbox.support().appendingPathComponent("Media", isDirectory: true)
            .appendingPathComponent(item.id.uuidString).appendingPathExtension(item.choice.suffix)
    }

    func start(_ choice: MediaChoice, replacing: UUID? = nil) throws {
        guard usable, !restoring else { throw Problem("任务尚未恢复，请稍后再试。") }
        if let id = replacing {
            guard id == choice.id, tasks[id] == nil, !checking.contains(id),
                  transfers.contains(where: { $0.id == id && $0.stage == .failed }) else {
                throw Problem("任务状态已改变，请刷新后重试。")
            }
        }
        guard !transfers.contains(where: {
            $0.id != replacing && ($0.choice.url == choice.url ||
                (choice.sharePage != nil && $0.choice.sharePage == choice.sharePage))
        }) else {
            throw Problem("该视频已在资料库或下载队列中。")
        }
        let task: URLSessionTask
        switch choice.kind {
        case .offline:
            let asset = AVURLAsset(url: choice.url)
            guard let transfer = assets.makeAssetDownloadTask(asset: asset, assetTitle: choice.title,
                                                              assetArtworkData: nil, options: nil)
            else { throw Problem("系统无法为此视频创建离线任务。") }
            task = transfer
        case .file:
            if let id = replacing, choice.sharePage == nil,
               let resume = try? resumeFile(id), let data = try? Data(contentsOf: resume) {
                task = files.downloadTask(withResumeData: data)
            } else {
                var request = URLRequest(url: choice.url)
                if choice.sharePage != nil { request.setValue(Douyin.agent, forHTTPHeaderField: "User-Agent") }
                task = files.downloadTask(with: request)
            }
        case .candidate: throw Problem("请先检查视频来源。")
        }
        task.taskDescription = choice.id.uuidString
        let previous = transfers
        if let id = replacing { transfers.removeAll { $0.id == id } }
        transfers.insert(MobileTransfer(choice: choice), at: 0)
        do { try write() } catch {
            transfers = previous
            task.taskDescription = nil
            task.cancel()
            throw Problem("无法写入任务，请检查可用空间。")
        }
        if let id = replacing, let resume = try? resumeFile(id) { try? fm.removeItem(at: resume) }
        tasks[choice.id] = task
        task.resume()
    }

    func pause(_ id: UUID) {
        guard let task = tasks[id], let i = transfers.firstIndex(where: { $0.id == id }) else { return }
        if task.state == .running {
            task.suspend()
            transfers[i].stage = .paused
        } else if task.state == .suspended {
            task.resume()
            transfers[i].stage = .active
        }
        persist()
    }

    func remove(_ id: UUID) {
        guard conversions[id] == nil, let i = transfers.firstIndex(where: { $0.id == id }) else { return }
        tasks.removeValue(forKey: id)?.cancel()
        if let file = transfers[i].file, fm.fileExists(atPath: file.path) {
            do {
                if let copy = transfers[i].mp4Copy { try fm.removeItem(at: copy) }
                try fm.removeItem(at: file)
            } catch {
                notice = "系统无法删除本地视频，请稍后重试。"
                return
            }
        }
        if let resume = try? resumeFile(id) { try? fm.removeItem(at: resume) }
        LocalVideo.forget(id)
        transfers.remove(at: i)
        persist()
    }

    private func index(_ task: URLSessionTask) -> Int? {
        guard let description = task.taskDescription, let id = UUID(uuidString: description) else { return nil }
        if let active = tasks[id], active !== task { return nil }
        return transfers.firstIndex { $0.id == id }
    }

    private func record(_ location: URL, for index: Int) throws {
        let prefix = URL(fileURLWithPath: NSHomeDirectory()).standardizedFileURL.path + "/"
        let path = location.standardizedFileURL.path
        guard path.hasPrefix(prefix) else { throw Problem("系统离线资源位置不可用。") }
        transfers[index].relativePath = String(path.dropFirst(prefix.count))
        transfers[index].stage = .checking
        persist()
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didFinishDownloadingTo location: URL) {
        guard let i = index(downloadTask) else { return }
        do {
            guard let response = downloadTask.response as? HTTPURLResponse,
                  [200, 206].contains(response.statusCode),
                  let url = response.url, (try? PickRequest.checkedURL(url.absoluteString)) != nil
            else { throw Problem("来源链接失效，请重新获取授权地址。") }
            let target = try destination(for: transfers[i])
            try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            if fm.fileExists(atPath: target.path) {
                _ = try fm.replaceItemAt(target, withItemAt: location)
            } else {
                try fm.moveItem(at: location, to: target)
            }
            try record(target, for: i)
        } catch {
            transfers[i].stage = .failed
            transfers[i].message = (error as? Problem)?.text ?? "写入失败，请检查剩余空间。"
            persist()
        }
    }

    func urlSession(_ session: URLSession, assetDownloadTask: AVAssetDownloadTask,
                    didFinishDownloadingTo location: URL) {
        guard let i = index(assetDownloadTask) else { return }
        do { try record(location, for: i) } catch {
            transfers[i].stage = .failed
            transfers[i].message = "无法记住离线资源的位置，请重试。"
            persist()
        }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didWriteData bytesWritten: Int64, totalBytesWritten: Int64,
                    totalBytesExpectedToWrite: Int64) {
        guard let i = index(downloadTask), totalBytesExpectedToWrite > 0 else { return }
        transfers[i].progress = min(1, Double(totalBytesWritten) / Double(totalBytesExpectedToWrite))
    }

    func urlSession(_ session: URLSession, assetDownloadTask: AVAssetDownloadTask, didLoad timeRange: CMTimeRange,
                    totalTimeRangesLoaded loadedTimeRanges: [NSValue], timeRangeExpectedToLoad: CMTimeRange) {
        let expected = timeRangeExpectedToLoad.duration.seconds
        let duration = loadedTimeRanges.reduce(0) { $0 + $1.timeRangeValue.duration.seconds }
        guard let i = index(assetDownloadTask), expected.isFinite, expected > 0, duration.isFinite else { return }
        transfers[i].progress = min(1, max(0, duration / expected))
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let i = index(task) else { return }
        let id = transfers[i].id
        tasks.removeValue(forKey: id)
        if let error {
            if transfers[i].choice.sharePage == nil,
               let data = (error as NSError).userInfo[NSURLSessionDownloadTaskResumeData] as? Data,
               let file = try? resumeFile(id) { try? Inbox.save(data, to: file) }
            transfers[i].stage = .failed
            transfers[i].message = (error as NSError).code == NSURLErrorCannotWriteToFile
                ? "无法写入，请检查设备剩余空间。" : "传输中断，请检查网络或重新获取授权链接。"
        } else if transfers[i].stage == .checking {
            validate(id)
        } else if transfers[i].stage != .failed {
            transfers[i].stage = .failed
            transfers[i].message = "未取得可用的视频文件。"
        }
        persist()
    }

    private func validate(_ id: UUID) {
        guard let index = transfers.firstIndex(where: { $0.id == id }), let file = transfers[index].file,
              checking.insert(id).inserted else { return }
        transfers[index].stage = .checking
        transfers[index].message = ""
        let item = transfers[index]
        func currentIndex() -> Int? {
            transfers.firstIndex { $0.id == id && $0.stage == .checking && $0.file == file }
        }
        Task {
            defer {
                checking.remove(id)
                persist()
                finishEvents()
            }
            do {
                if item.choice.kind == .offline, AVURLAsset(url: file).assetCache?.isPlayableOffline != true {
                    throw Problem("离线视频不完整，无法断网播放。")
                }
                let info = try await MediaProbe.checkAsset(file)
                guard item.choice.height == nil || item.choice.height == info.height else {
                    throw Problem("实际分辨率与来源不符，请重新选择。")
                }
                guard let i = currentIndex() else { return }
                transfers[i].stage = .complete
                transfers[i].message = "\(info.height)p · \(Int(info.duration)) 秒"
                transfers[i].progress = 1
                if VideoFormat.autoMP4, item.choice.kind == .file, file.pathExtension.lowercased() != "mp4" {
                    transfers[i].autoMP4Pending = true
                    resumeAutomaticConversions()
                }
            } catch {
                guard let i = currentIndex() else { return }
                try? fm.removeItem(at: file)
                transfers[i].relativePath = nil
                transfers[i].stage = .failed
                transfers[i].message = (error as? Problem)?.text ?? "本地视频校验失败，请重新获取链接。"
            }
        }
    }

    func resumeAutomaticConversions() {
        guard usable, !restoring, UIApplication.shared.applicationState == .active else { return }
        for item in transfers where item.autoMP4Pending == true {
            convert(item, to: .mp4)
        }
    }

    func pauseAutomaticConversions() {
        for id in automaticConversions {
            guard let item = transfers.first(where: { $0.id == id }), item.autoMP4Pending == true else { continue }
            interruptedConversions.insert(id)
            conversions[id]?.cancel()
        }
    }

    func cancelConversion(_ id: UUID) {
        interruptedConversions.remove(id)
        if automaticConversions.contains(id), let i = transfers.firstIndex(where: { $0.id == id }) {
            transfers[i].autoMP4Pending = nil
            persist()
        }
        conversions[id]?.cancel()
    }

    // Automatic exports stay in the library. The picker owns manual export directories until it closes.
    func convert(_ item: MobileTransfer, to format: VideoFormat, present: ((URL, URL?) -> Void)? = nil) {
        let id = item.id
        let automatic = present == nil
        guard item.stage == .complete, item.choice.kind == .file, let file = item.file,
              conversions[id] == nil else { return }
        if automatic {
            guard UIApplication.shared.applicationState == .active, format == .mp4,
                  file.pathExtension.lowercased() != "mp4" else { return }
            automaticConversions.insert(id)
        } else {
            guard !preparingExport else { return }
            preparingExport = true
        }
        conversions[id] = Task {
            defer {
                conversions[id] = nil
                automaticConversions.remove(id)
                interruptedConversions.remove(id)
                if !automatic { preparingExport = false }
                resumeAutomaticConversions()
            }
            let result: String
            do {
                try Task.checkCancellation()
                if format == .original {
                    present?(file, nil)
                    return
                }
                let copy = format == .mp4 ? item.mp4Copy : nil
                if !automatic || copy == nil {
                    let folder = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
                    try fm.createDirectory(at: folder, withIntermediateDirectories: false)
                    var handedOff = false
                    defer { if !handedOff { try? fm.removeItem(at: folder) } }
                    let temp = folder.appendingPathComponent(exportTitle(item.choice.title))
                        .appendingPathExtension(format.suffix)
                    if let copy {
                        try fm.copyItem(at: copy, to: temp)
                    } else {
                        try await transcode(file, to: temp, format: format)
                    }
                    try Task.checkCancellation()
                    if let present {
                        present(temp, folder)
                        handedOff = true
                    } else {
                        try fm.moveItem(at: temp, to: file.deletingPathExtension().appendingPathExtension("mp4"))
                    }
                }
                result = "已保留原件和 MP4 副本"
            } catch {
                if automatic, transfers.first(where: { $0.id == id })?.autoMP4Pending == true,
                   interruptedConversions.contains(id) || UIApplication.shared.applicationState == .background { return }
                if error is CancellationError {
                    result = "已取消转换"
                } else {
                    result = (error as? Problem)?.text ?? "转换失败，请检查设备空间，或尝试其他格式。"
                    if !automatic { notice = result }
                }
            }
            if automatic, let i = transfers.firstIndex(where: { $0.id == id }) {
                transfers[i].autoMP4Pending = nil
                transfers[i].message += " · " + result
                persist()
            }
        }
    }

    private func exportTitle(_ title: String) -> String {
        let sanitized = title.components(separatedBy: CharacterSet(charactersIn: "/:\\").union(.controlCharacters))
            .joined(separator: "-")
        let name = String(decoding: sanitized.utf8.prefix(145), as: UTF8.self)
            .trimmingCharacters(in: CharacterSet(charactersIn: ". "))
        return name.isEmpty ? "视频" : name
    }

    private func transcode(_ source: URL, to output: URL, format: VideoFormat) async throws {
        let asset = AVURLAsset(url: source)
        let type: AVFileType = format == .mov ? .mov : (format == .m4v ? .m4v : .mp4)
        guard try await !asset.load(.hasProtectedContent), try await asset.load(.isExportable),
              let session = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetHighestQuality),
              session.supportedFileTypes.contains(type) else {
            throw Problem("系统不支持将该视频转换为 \(format.rawValue)，请尝试其他格式。")
        }
        session.outputURL = output
        session.outputFileType = type
        session.shouldOptimizeForNetworkUse = true
        try await withTaskCancellationHandler {
            try Task.checkCancellation()
            await session.export()
        } onCancel: {
            session.cancelExport()
        }
        try Task.checkCancellation()
        guard session.status == .completed else { throw Problem("转换失败，请检查可用空间或导出原格式。") }
        _ = try await MediaProbe.checkAsset(output)
    }

    func attachCompletion(_ identifier: String, handler: @escaping () -> Void) {
        completions[identifier] = handler
        _ = files
        _ = assets
        finishEvents()
    }

    func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
        if let identifier = session.configuration.identifier { finishedSessions.insert(identifier) }
        finishEvents()
    }

    private func finishEvents() {
        guard checking.isEmpty else { return }
        for key in finishedSessions where completions[key] != nil {
            finishedSessions.remove(key)
            completions.removeValue(forKey: key)?()
        }
    }
}
