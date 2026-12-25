import CoreTransferable
import SwiftUI

private struct DroppedLink: Transferable {
    let text: String

    static var transferRepresentation: some TransferRepresentation {
        ProxyRepresentation(importing: { (url: URL) in DroppedLink(text: url.absoluteString) })
        ProxyRepresentation(importing: { (text: String) in DroppedLink(text: text) })
    }
}

@main
struct StreamPickMac: App {
    @StateObject private var queue = MacQueue()
    @State private var playing: LocalVideo?

    var body: some Scene {
        Window("拾流", id: "queue") {
            QueueView(model: queue, playing: $playing)
                .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in
                    queue.terminate()
                }
        }
        .defaultSize(width: 960, height: 620)
        Window("播放器", id: "playback") {
            VStack(spacing: 0) {
                if let playing {
                    PlaybackView(video: playing)
                        .id(playing.url)
                } else {
                    ContentUnavailableView("未选择视频", systemImage: "play.rectangle",
                                           description: Text("在资料库中选择要播放的视频。"))
                }
            }
            .frame(minWidth: 480, minHeight: 320)
            .onDisappear { playing = nil }
        }
        .defaultSize(width: 880, height: 540)
        .commandsRemoved()
        MenuBarExtra("拾流", systemImage: "arrow.down.circle") {
            QuickActions(model: queue)
        }
        Settings {
            AppSettings()
                .frame(width: 440, height: 340)
        }
    }
}

private struct QuickActions: View {
    @ObservedObject var model: MacQueue
    @Environment(\.openWindow) private var openWindow

    private func present() {
        openWindow(id: "queue")
        NSApp.activate(ignoringOtherApps: true)
    }

    var body: some View {
        Button("打开下载队列") { present() }
        Button("从剪贴板解析链接") {
            present()
            model.submit(NSPasteboard.general.string(forType: .string) ?? "")
        }
        Divider()
        Button("退出拾流") { model.terminate(); NSApp.terminate(nil) }
    }
}

private enum CollectionID: String, CaseIterable {
    case all = "全部任务", downloads = "下载中", failed = "需要处理", library = "资料库"

    var icon: String {
        switch self {
        case .all: return "tray.full"
        case .downloads: return "arrow.down.circle"
        case .failed: return "exclamationmark.triangle"
        case .library: return "play.rectangle.on.rectangle"
        }
    }

    func includes(_ job: MacJob) -> Bool {
        switch self {
        case .all: return true
        case .downloads: return job.phase != .done && job.phase != .failed && job.phase != .ready
        case .failed: return job.phase == .failed || job.phase == .ready
        case .library: return job.phase == .done
        }
    }
}

private struct QueueView: View {
    @ObservedObject var model: MacQueue
    @Binding var playing: LocalVideo?
    @Environment(\.openWindow) private var openWindow
    @State private var selection: MacJob?
    @State private var section: CollectionID? = .all
    @State private var query = ""

    private var current: CollectionID { section ?? .all }
    private var results: [MacJob] {
        model.jobs.filter { current.includes($0) && (query.isEmpty || $0.title.localizedCaseInsensitiveContains(query)) }
    }

    var body: some View {
        Group {
            if model.jobs.isEmpty {
                VideoImport(text: $model.draft) { submit(model.draft) }
                    .navigationTitle("拾流")
            } else {
                browser
            }
        }
        .toolbar {
            ToolbarItem {
                Button("连接 Chrome / Edge", systemImage: "puzzlepiece.extension") { model.install() }
                    .help("连接 Chrome / Edge")
            }
            if model.jobs.isEmpty {
                ToolbarItem {
                    SettingsLink { Label("设置", systemImage: "gearshape") }
                }
            }
        }
        .frame(minWidth: 740, minHeight: 430)
        .dropDestination(for: DroppedLink.self) { items, _ in
            for item in items.prefix(20) { submit(item.text) }
            return !items.isEmpty
        }
        .sheet(item: $selection) { item in
            if let info = item.info {
                TrackPicker(info: info) {
                    model.select(item.id, plan: $0)
                    section = .all
                }
            }
        }
        .alert("拾流", isPresented: Binding(get: { model.notice != nil }, set: { if !$0 { model.notice = nil } })) {
            Button("知道了") { model.notice = nil }
        } message: { Text(model.notice ?? "") }
    }

    private var browser: some View {
        NavigationSplitView {
            List(CollectionID.allCases, id: \.self, selection: $section) { category in
                Label(category.rawValue, systemImage: category.icon)
                    .badge(model.jobs.filter(category.includes).count)
                    .tag(category)
            }
            .navigationSplitViewColumnWidth(min: 145, ideal: 180, max: 230)
            .safeAreaInset(edge: .bottom) {
                SettingsLink { Label("设置", systemImage: "gearshape") }
                    .buttonStyle(.plain)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding()
            }
        } detail: {
            VStack(spacing: 0) {
                if current == .library {
                    library
                } else {
                    LinkComposer(text: $model.draft) { submit(model.draft) }
                        .padding(.horizontal, 20).padding(.vertical, 16)
                    taskList
                }
                Divider()
                HStack {
                    Text("\(results.count) 项")
                    Spacer()
                    Text("保存在「下载」文件夹，移除记录将保留原件。")
                }.font(.caption).foregroundStyle(.secondary)
                    .padding(.horizontal, 16).padding(.vertical, 8)
            }
            .overlay {
                if results.isEmpty && current == .library { placeholder }
            }
            .navigationTitle(current.rawValue)
            .searchable(text: $query, prompt: "搜索视频")
        }
    }

    private var taskList: some View {
        List(results) { job in
            HStack(spacing: 12) {
                if job.phase == .done {
                    Button { startPlayback(job) } label: {
                        VideoCover(id: job.id, url: playbackURL(job), compact: true)
                            .frame(width: 98)
                    }.buttonStyle(.plain)
                } else {
                    statusIcon(job)
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text(job.title).font(.headline).lineLimit(1).help(job.title)
                    Text(job.phase.rawValue + (job.detail.isEmpty ? "" : " · " + job.detail))
                        .font(.callout).foregroundStyle(.secondary).lineLimit(2)
                }
                Spacer()
                actions(job)
            }.padding(.vertical, 7)
        }
        .listStyle(.inset)
        .overlay {
            if results.isEmpty { placeholder }
        }
    }

    private var library: some View {
        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 220, maximum: 370), spacing: 18)],
                      alignment: .leading, spacing: 22) {
                ForEach(results.reversed()) { job in
                    VStack(alignment: .leading, spacing: 8) {
                        Button { startPlayback(job) } label: {
                            VideoCover(id: job.id, url: playbackURL(job))
                        }.buttonStyle(.plain).help("播放 " + job.title)
                        HStack {
                            Text(job.title).font(.headline).lineLimit(1).help(job.title)
                            Spacer(minLength: 0)
                            if model.exporting[job.id] != nil {
                                ProgressView().controlSize(.small)
                            }
                            moreActions(job)
                        }
                    }
                }
            }.padding(20)
        }
    }

    private func playbackURL(_ job: MacJob) -> URL? {
        if let copy = job.mp4Copy, FileManager.default.isReadableFile(atPath: copy.path) { return copy }
        return job.output
    }

    private func startPlayback(_ job: MacJob) {
        guard let url = playbackURL(job) else {
            model.notice = "找不到本地视频，请重新下载。"
            return
        }
        playing = LocalVideo(id: job.id, title: job.title, url: url)
        openWindow(id: "playback")
    }

    private func submit(_ text: String) {
        model.submit(text)
        section = .all
        query = ""
    }

    @ViewBuilder
    private var placeholder: some View {
        if !query.isEmpty {
            ContentUnavailableView.search(text: query)
        } else if current == .library {
            ContentUnavailableView("暂无视频", systemImage: "film",
                                   description: Text("下载完成后，可以在这里播放和导出。"))
        } else {
            ContentUnavailableView("暂无任务", systemImage: current.icon)
        }
    }

    @ViewBuilder
    private func statusIcon(_ job: MacJob) -> some View {
        Group {
            switch job.phase {
            case .done: Image(systemName: "film").foregroundStyle(.tint)
            case .failed: Image(systemName: "exclamationmark.triangle").foregroundStyle(.orange)
            case .paused: Image(systemName: "pause.circle")
            case .ready: Image(systemName: "slider.horizontal.3").foregroundStyle(.tint)
            default: Image(systemName: "arrow.down.circle").foregroundStyle(.secondary)
            }
        }.font(.title2).frame(width: 26)
    }

    @ViewBuilder
    private func exportActions(_ job: MacJob) -> some View {
        if model.exporting[job.id] != nil {
            Button("取消导出") { model.cancelExport(job.id) }
        } else {
            Menu("导出") {
                ForEach(VideoFormat.allCases, id: \.self) { format in
                    Button(format.rawValue + "…") { model.chooseFolder(for: job, format: format) }
                }
            }
        }
    }

    private func moreActions(_ job: MacJob) -> some View {
        Menu {
            if let url = job.output {
                if current == .library {
                    exportActions(job)
                    Divider()
                }
                Button("在访达中显示", systemImage: "folder") {
                    NSWorkspace.shared.activateFileViewerSelecting([url])
                }
                Button("用默认应用打开", systemImage: "arrow.up.forward.app") {
                    if !NSWorkspace.shared.open(url) { model.notice = "无法打开原件，请检查文件位置和默认应用。" }
                }
                Divider()
            }
            Button("移除记录", role: .destructive) { model.remove(job.id) }
                .disabled(model.exporting[job.id] != nil || playing?.id == job.id)
        } label: {
            Label("更多操作", systemImage: "ellipsis.circle").labelStyle(.iconOnly)
        }
        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
    }

    @ViewBuilder
    private func actions(_ job: MacJob) -> some View {
        switch job.phase {
        case .ready:
            Button("选择轨道") { selection = job }.buttonStyle(.borderedProminent)
        case .done:
            if job.output != nil {
                Button("播放", systemImage: "play.fill") { startPlayback(job) }
                    .buttonStyle(.borderedProminent)
                if model.exporting[job.id] != nil {
                    ProgressView().controlSize(.small)
                }
                exportActions(job).fixedSize()
                moreActions(job)
            } else {
                Button("移除记录") { model.remove(job.id) }
            }
        case .failed:
            if job.plan != nil { Button("重试") { model.retry(job.id, fresh: false) } }
            Button("重新解析") { model.retry(job.id, fresh: true) }
        case .paused, .transferring:
            Button(job.phase == .paused ? "继续" : "暂停") { model.pause(job.id) }
        default: ProgressView().controlSize(.small)
        }
        if job.phase != .stopping && job.phase != .done {
            Button("取消") { model.remove(job.id) }
        }
    }
}

private struct TrackPicker: View {
    let info: SourceInfo
    let confirm: (DownloadPlan) -> Void
    @State private var selectedVideo = 0
    @State private var selectedAudio = 0
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let video = info.videos[selectedVideo]
        VStack(alignment: .leading, spacing: 16) {
            Text(info.title).font(.title3.bold()).lineLimit(2)
            if let seconds = info.duration { Text("时长约 \(Int(seconds)) 秒").foregroundStyle(.secondary) }
            Picker("画面", selection: $selectedVideo) {
                ForEach(info.videos.indices, id: \.self) { i in Text(info.videos[i].label).tag(i) }
            }
            if video.hasAudio {
                Text("使用视频内置音轨")
            } else if !info.audios.isEmpty {
                Picker("音轨", selection: $selectedAudio) {
                    ForEach(info.audios.indices, id: \.self) { i in Text(info.audios[i].label).tag(i) }
                }
            } else {
                Text("该来源只提供无声画面。").foregroundStyle(.orange)
            }
            HStack {
                Button("返回") { dismiss() }
                Spacer()
                Button("保存到下载文件夹") {
                    let audio = video.hasAudio || info.audios.isEmpty ? nil : info.audios[selectedAudio]
                    confirm(DownloadPlan(video: video, audio: audio, duration: info.duration))
                    dismiss()
                }.keyboardShortcut(.defaultAction)
            }
        }.padding(24).frame(width: 530)
    }
}
