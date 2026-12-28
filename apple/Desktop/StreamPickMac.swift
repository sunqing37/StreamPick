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

    @FocusState private var linkFocused: Bool
    @State private var dragging = false

    var body: some View {
        NavigationSplitView {
            List(selection: $section) {
                Section("下载") {
                    categoryRow(.all)
                    categoryRow(.downloads)
                    categoryRow(.failed)
                }
                Section("视频") { categoryRow(.library) }
            }
            .listStyle(.sidebar)
            .navigationSplitViewColumnWidth(min: 150, ideal: 184, max: 230)
            .safeAreaInset(edge: .bottom) {
                SettingsLink { Label("设置", systemImage: "gearshape") }
                    .buttonStyle(.plain)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding()
            }
        } detail: {
            VStack(spacing: 0) {
                if current == .library {
                    library.overlay { if results.isEmpty { placeholder } }
                } else if model.jobs.isEmpty && current == .all && query.isEmpty {
                    VideoImport(text: $model.draft, submit: { submit(model.draft) }, focus: $linkFocused)
                } else {
                    LinkComposer(text: $model.draft, submit: { submit(model.draft) }, focus: $linkFocused)
                        .padding(.horizontal, 16).padding(.vertical, 12)
                    Divider()
                    taskList
                }
                Divider()
                statusBar
            }
            .navigationTitle(current.rawValue)
            .searchable(text: $query, prompt: "搜索视频")
            .toolbar {
                ToolbarItemGroup {
                    Button("添加链接", systemImage: "plus") {
                        section = .all
                        query = ""
                        Task { @MainActor in
                            await Task.yield()
                            linkFocused = true
                        }
                    }
                    .keyboardShortcut("l", modifiers: .command)
                    .help("添加链接 (⌘L)")
                    Button("连接 Chrome / Edge", systemImage: "puzzlepiece.extension") { model.install() }
                        .help("连接 Chrome / Edge")
                }
            }
        }
        .frame(minWidth: 740, minHeight: 430)
        .overlay {
            if dragging {
                RoundedRectangle(cornerRadius: 12)
                    .strokeBorder(Color.accentColor, lineWidth: 3)
                    .padding(6).allowsHitTesting(false)
            }
        }
        .dropDestination(for: DroppedLink.self) { items, _ in
            for item in items.prefix(20) { submit(item.text) }
            return !items.isEmpty
        } isTargeted: { dragging = $0 }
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

    private func categoryRow(_ category: CollectionID) -> some View {
        Label(category.rawValue, systemImage: category.icon)
            .badge(model.jobs.filter(category.includes).count)
            .tag(category)
    }

    private var statusBar: some View {
        HStack {
            Text("\(results.count) 项").monospacedDigit()
            Spacer()
            Text("移除记录会保留原件。")
            Button("打开下载文件夹", systemImage: "folder") {
                if let folder = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first {
                    NSWorkspace.shared.open(folder)
                }
            }.buttonStyle(.link)
        }
        .font(.callout).foregroundStyle(.secondary)
        .padding(.horizontal, 16).padding(.vertical, 8)
    }

    private var taskList: some View {
        let jobs = results
        return List {
            if current == .all {
                ForEach([CollectionID.failed, .downloads, .library], id: \.self) { group in
                    let rows = jobs.filter(group.includes)
                    if !rows.isEmpty {
                        Section(group == .library ? "已保存" : group.rawValue) {
                            ForEach(rows) { taskRow($0) }
                        }
                    }
                }
            } else {
                ForEach(jobs) { taskRow($0) }
            }
        }
        .listStyle(.inset)
        .overlay { if jobs.isEmpty { placeholder } }
    }

    private func taskRow(_ job: MacJob) -> some View {
        HStack(spacing: 12) {
            if job.phase == .done {
                Button { startPlayback(job) } label: {
                    VideoCover(id: job.id, url: playbackURL(job), compact: true).frame(width: 94)
                }.buttonStyle(.plain).help("播放 " + job.title)
            } else {
                statusIcon(job)
            }
            VStack(alignment: .leading, spacing: 5) {
                Text(job.title).font(.headline).lineLimit(1).help(job.title)
                if !job.detail.isEmpty && job.detail != job.plan?.selector {
                    Text(job.detail).font(.callout).foregroundStyle(.secondary)
                        .lineLimit(2).help(job.detail).monospacedDigit()
                }
                if job.phase == .transferring || job.phase == .paused,
                   job.detail.hasSuffix("%"), let percent = Double(job.detail.dropLast()), percent.isFinite {
                    ProgressView(value: min(100, max(0, percent)), total: 100)
                        .controlSize(.small).accessibilityLabel(job.phase.rawValue)
                } else if job.phase != .done && job.phase != .ready && job.phase != .failed {
                    Text(job.phase.rawValue).font(.caption).foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 0)
            actions(job)
        }
        .padding(.vertical, 7)
        .contextMenu {
            if job.phase == .done {
                Button("播放", systemImage: "play.fill") { startPlayback(job) }
                exportActions(job)
                Divider()
                fileActions(job)
            } else {
                actions(job)
            }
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
            ContentUnavailableView(current == .failed ? "没有需要处理的任务" : "没有正在下载的视频",
                                   systemImage: current == .failed ? "checkmark.circle" : current.icon,
                                   description: Text(current == .failed ? "待选轨道和下载失败的任务会显示在这里。" : "粘贴链接，或将链接拖入窗口。"))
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

    @ViewBuilder
    private func fileActions(_ job: MacJob) -> some View {
        if let url = job.output {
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
    }

    private func moreActions(_ job: MacJob) -> some View {
        Menu {
            if current == .library {
                exportActions(job)
                Divider()
            }
            fileActions(job)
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
                    .labelStyle(.iconOnly).help("播放")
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
            Label("选择轨道", systemImage: "slider.horizontal.3").font(.title2.bold())
            Text(info.title).font(.headline).lineLimit(2).help(info.title)
            if let seconds = info.duration, seconds.isFinite, seconds > 0 {
                Label(Duration.seconds(seconds).formatted(.time(pattern: seconds >= 3600 ? .hourMinuteSecond : .minuteSecond)), systemImage: "clock")
                    .foregroundStyle(.secondary).monospacedDigit()
            }
            Divider()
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
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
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
