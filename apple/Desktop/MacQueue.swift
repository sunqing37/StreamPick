import AppKit
import Combine

struct MacJob: Codable, Identifiable {
    enum Phase: String, Codable {
        case incoming = "待解析", inspecting = "正在解析", ready = "待选轨道", queued = "排队中"
        case transferring = "下载中", paused = "已暂停", stopping = "正在取消", failed = "需要处理", done = "已保存"
    }

    let request: PickRequest
    var info: SourceInfo?
    var plan: DownloadPlan?
    var phase: Phase = .incoming
    var detail = ""
    var output: URL?
    var autoMP4Target: URL?
    var mp4Copy: URL?
    var id: UUID { request.id }
    var title: String {
        if let name = info?.title, !name.isEmpty { return name }
        if !request.title.isEmpty { return request.title }
        return URL(string: request.source)?.host ?? "视频"
    }
}

private struct MacArchive: Codable {
    var jobs: [MacJob]
    var accepted: Set<UUID>
}

@MainActor
final class MacQueue: ObservableObject {
    @Published private(set) var jobs: [MacJob] = []
    @Published private(set) var exporting: [UUID: Engine] = [:]
    @Published var notice: String?
    @Published var draft = ""
    private var accepted = Set<UUID>()
    private var active: (id: UUID, runner: Engine)?
    private var operation: Task<Void, Never>?
    private var timer: Timer?
    private var usable = true
    private var terminating = false
    private var database: URL { get throws { try Inbox.support().appendingPathComponent("MacQueue.json") } }

    init() {
        do {
            if FileManager.default.fileExists(atPath: try database.path) {
                let saved = try JSONDecoder().decode(MacArchive.self, from: Data(contentsOf: database))
                jobs = saved.jobs
                accepted = saved.accepted
                for index in jobs.indices {
                    switch jobs[index].phase {
                    case .inspecting, .transferring, .paused, .stopping:
                        jobs[index].phase = .failed
                        jobs[index].detail = "上次任务中断，请重试或重新解析。"
                    case .done:
                        if let file = jobs[index].output, !FileManager.default.fileExists(atPath: file.path) {
                            jobs[index].detail = "文件已移动或移除。"
                        }
                    default: break
                    }
                }
            }
        } catch {
            usable = false
            notice = "队列记录无法读取。已保留原文件，请检查应用支持目录。"
            return
        }
        for job in jobs where job.phase == .done {
            if let target = job.autoMP4Target { export(job.id, as: .mp4, to: target, automatic: true) }
        }
        importPending()
        timer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.importPending() }
        }
    }

    private func write() throws {
        guard usable else { throw Problem("队列不可用。") }
        let data = try JSONEncoder().encode(MacArchive(jobs: jobs, accepted: accepted))
        try Inbox.save(data, to: database)
    }

    private func persist() {
        do { try write() } catch { notice = "保存队列失败，请检查磁盘空间。" }
    }

    private func accept(_ request: PickRequest) throws {
        guard !accepted.contains(request.id) else { return }
        let duplicate = jobs.contains { $0.request.source == request.source && $0.phase != .done }
        if !duplicate { jobs.append(MacJob(request: request)) }
        accepted.insert(request.id)
        do { try write() } catch {
            accepted.remove(request.id)
            jobs.removeAll { $0.id == request.id }
            throw error
        }
        if duplicate { notice = "这个视频已在队列中。" }
    }

    func importPending() {
        guard usable else { return }
        do {
            try Inbox.consume(Inbox.support().appendingPathComponent("Incoming"), accept: accept)
            if let shared = try? Inbox.sharedDirectory() {
                try Inbox.consume(shared, accept: accept)
            }
        } catch { notice = "读取浏览器任务失败，请检查磁盘权限。" }
        advance()
    }

    func submit(_ text: String) {
        do {
            let link = try PickRequest.linkFromShareText(text)
            try accept(PickRequest(url: link))
            draft = ""
            advance()
        } catch { notice = (error as? Problem)?.text ?? "无法写入队列，请检查磁盘空间。" }
    }

    func install() {
        do {
            try BrowserRegistration.install()
            notice = "已写入 Chrome 和 Edge 本机连接配置。重新打开浏览器后即可发送链接。"
        } catch { notice = (error as? Problem)?.text ?? "无法写入浏览器配置。" }
    }

    func select(_ id: UUID, plan: DownloadPlan) {
        guard let i = jobs.firstIndex(where: { $0.id == id && $0.phase == .ready }) else { return }
        jobs[i].plan = plan
        jobs[i].phase = .queued
        jobs[i].detail = plan.selector
        persist()
        advance()
    }

    func retry(_ id: UUID, fresh: Bool) {
        guard let i = jobs.firstIndex(where: { $0.id == id }), active?.id != id else { return }
        if fresh {
            clean(id)
            jobs[i].info = nil
            jobs[i].plan = nil
        }
        jobs[i].phase = jobs[i].plan == nil ? .incoming : .queued
        jobs[i].detail = ""
        persist()
        advance()
    }

    func pause(_ id: UUID) {
        guard active?.id == id, let i = jobs.firstIndex(where: { $0.id == id }) else { return }
        let paused = jobs[i].phase == .transferring
        guard active?.runner.setPaused(paused) == true else { return }
        jobs[i].phase = paused ? .paused : .transferring
        persist()
    }

    func remove(_ id: UUID) {
        guard exporting[id] == nil, let i = jobs.firstIndex(where: { $0.id == id }) else { return }
        if active?.id == id {
            jobs[i].phase = .stopping
            operation?.cancel()
            active?.runner.cancel()
        } else {
            clean(id)
            LocalVideo.forget(id)
            jobs.remove(at: i)
        }
        persist()
        advance()
    }

    func terminate() {
        terminating = true
        operation?.cancel()
        active?.runner.cancel()
        for runner in exporting.values { runner.cancel() }
        persist()
    }

    func chooseFolder(for job: MacJob, format: VideoFormat) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "导出"
        panel.message = "选择\(format.rawValue)导出位置，同名文件会自动改名。"
        guard panel.runModal() == .OK, let folder = panel.url, let source = job.output else { return }
        export(job.id, as: format, to: Engine.exportDestination(for: source, as: format, in: folder))
    }

    func cancelExport(_ id: UUID) {
        guard let runner = exporting[id] else { return }
        runner.cancel()
        if let i = jobs.firstIndex(where: { $0.id == id }), jobs[i].autoMP4Target != nil {
            jobs[i].autoMP4Target = nil
            persist()
        }
    }

    private func export(_ id: UUID, as format: VideoFormat, to target: URL, automatic: Bool = false) {
        guard !terminating, exporting[id] == nil, let source = jobs.first(where: { $0.id == id })?.output else { return }
        let runner = Engine()
        exporting[id] = runner
        Task {
            defer { exporting[id] = nil }
            let detail: String
            var savedMP4 = false
            do {
                // A previous process may have published the copy before saving the queue.
                if !automatic || !FileManager.default.fileExists(atPath: target.path) {
                    try await Task.detached { try runner.export(source, as: format, to: target) }.value
                }
                detail = "已导出 \(target.lastPathComponent)"
                savedMP4 = format == .mp4
                if !automatic { NSWorkspace.shared.activateFileViewerSelecting([target]) }
            } catch is CancellationError {
                detail = "已取消导出"
            } catch {
                detail = (error as? Problem)?.text ?? "导出失败，请检查原文件、磁盘权限和空间。"
            }
            if !terminating, let i = jobs.firstIndex(where: { $0.id == id }) {
                if automatic { jobs[i].autoMP4Target = nil }
                if savedMP4 { jobs[i].mp4Copy = target }
                jobs[i].detail = detail + " · 原件 " + source.lastPathComponent
                persist()
            }
        }
    }

    private func staging(_ id: UUID) throws -> URL {
        try Inbox.support().appendingPathComponent("Staging").appendingPathComponent(id.uuidString)
    }

    private func clean(_ id: UUID) {
        if let folder = try? staging(id) { try? FileManager.default.removeItem(at: folder) }
    }

    private func advance() {
        guard active == nil, usable,
              let i = jobs.firstIndex(where: { $0.phase == .incoming || $0.phase == .queued })
        else { return }
        let job = jobs[i]
        let runner = Engine()
        active = (job.id, runner)
        jobs[i].phase = job.plan == nil ? .inspecting : .transferring
        persist()
        operation = Task {
            defer {
                operation = nil
                active = nil
                persist()
                advance()
            }
            do {
                // Re-resolve the share page at download time so a queued CDN URL cannot expire.
                let page = try PickRequest.checkedURL(job.request.pageUrl)
                let source = try PickRequest.checkedURL(job.request.source)
                let link = job.info?.sharePage ?? (Douyin.accepts(page) ? page : source)
                let playback: Douyin.Playback?
                if Douyin.accepts(link), job.plan == nil || job.info?.sharePage != nil {
                    playback = try await Douyin.resolve(link)
                } else {
                    playback = nil
                }
                try Task.checkCancellation()
                let target = playback?.url ?? source
                if let plan = job.plan {
                    let folder = try staging(job.id)
                    let temporary = try await Task.detached { [weak self] in
                        try runner.download(target, plan: plan, in: folder, fromShare: playback != nil) { line in
                            Task { @MainActor in self?.update(job.id, line) }
                        }
                    }.value
                    guard let index = jobs.firstIndex(where: { $0.id == job.id }),
                          jobs[index].phase != .stopping else { throw CancellationError() }
                    let output = try deliver(temporary, for: job)
                    jobs[index].output = output
                    jobs[index].phase = .done
                    jobs[index].detail = output.lastPathComponent
                    clean(job.id)
                    if VideoFormat.autoMP4, output.pathExtension.lowercased() != "mp4" {
                        let target = Engine.exportDestination(for: output, as: .mp4, in: output.deletingLastPathComponent())
                        jobs[index].autoMP4Target = target
                        do {
                            try write()
                            export(job.id, as: .mp4, to: target, automatic: true)
                        } catch {
                            notice = "保存队列失败，请检查磁盘空间。"
                        }
                    }
                } else {
                    let info = try await Task.detached { try runner.inspect(target, playback: playback) }.value
                    guard let index = jobs.firstIndex(where: { $0.id == job.id }),
                          jobs[index].phase != .stopping else { throw CancellationError() }
                    jobs[index].info = info
                    jobs[index].phase = .ready
                    jobs[index].detail = "\(info.videos.count) 条视频轨道 · \(info.audios.count) 条独立音轨"
                }
            } catch {
                guard let index = jobs.firstIndex(where: { $0.id == job.id }) else { return }
                if jobs[index].phase == .stopping {
                    jobs.remove(at: index)
                    clean(job.id)
                } else {
                    jobs[index].phase = .failed
                    jobs[index].detail = (error as? Problem)?.text ?? "处理失败，请检查磁盘权限和可用空间。"
                }
            }
        }
    }

    private func update(_ id: UUID, _ line: String) {
        guard let i = jobs.firstIndex(where: { $0.id == id && $0.phase == .transferring }) else { return }
        jobs[i].detail = line
    }

    private func deliver(_ file: URL, for job: MacJob) throws -> URL {
        let base = job.title.components(separatedBy: CharacterSet(charactersIn: "/:\\").union(.controlCharacters))
            .joined(separator: "-").trimmingCharacters(in: CharacterSet(charactersIn: ". "))
        let folder = try FileManager.default.url(for: .downloadsDirectory, in: .userDomainMask,
                                                appropriateFor: nil, create: true)
        let title = String(String(decoding: base.utf8.prefix(145), as: UTF8.self).drop(while: { $0 == "." }))
        let target = folder.appendingPathComponent("\(title.isEmpty ? "拾流" : title)-\(job.id.uuidString.prefix(8))")
            .appendingPathExtension(file.pathExtension)
        try FileManager.default.moveItem(at: file, to: target)
        return target
    }
}
