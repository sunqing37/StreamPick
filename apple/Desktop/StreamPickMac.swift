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

    var body: some Scene {
        Window("拾流 · 下载队列", id: "queue") {
            QueueView(model: queue)
                .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in
                    queue.terminate()
                }
        }
        .defaultSize(width: 800, height: 580)
        MenuBarExtra("拾流", systemImage: "arrow.down.circle") {
            QuickActions(model: queue)
        }
        Settings {
            AppSettings()
                .frame(width: 440, height: 340)
                .tint(.lagoon)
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

private struct QueueView: View {
    @ObservedObject var model: MacQueue
    @State private var selection: MacJob?

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Masthead(caption: "从浏览器发送，或将授权点播链接拖到窗口")
            HStack {
                TextField("粘贴链接或分享文案", text: $model.draft)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit { model.submit(model.draft) }
                Button("粘贴") { model.draft = NSPasteboard.general.string(forType: .string) ?? "" }
                Button("解析链接") { model.submit(model.draft) }
                    .buttonStyle(.borderedProminent).disabled(model.draft.isEmpty)
            }
            .controlSize(.large)
            HStack {
                Text("下载队列 · \(model.jobs.count)").font(.headline)
                Spacer()
                SettingsLink {
                    Label("设置", systemImage: "gearshape")
                }
                Button("连接 Chrome / Edge", systemImage: "puzzlepiece.extension") { model.install() }
            }
            if model.jobs.isEmpty {
                ContentUnavailableView("等待视频链接", systemImage: "square.and.arrow.down",
                                       description: Text("仅保存你有权下载的视频。请先安装 yt-dlp 和 FFmpeg。"))
            } else {
                List(model.jobs) { job in
                    HStack(spacing: 12) {
                        Image(systemName: job.phase == .done ? "checkmark.circle.fill" : "film")
                            .font(.title2).foregroundStyle(Color.lagoon)
                        VStack(alignment: .leading, spacing: 5) {
                            Text(job.title).font(.headline).lineLimit(1)
                            Text(job.phase.rawValue + (job.detail.isEmpty ? "" : "  ·  " + job.detail))
                                .font(.callout).foregroundStyle(.secondary).lineLimit(3)
                        }
                        Spacer()
                        actions(job)
                    }.padding(.vertical, 9)
                }
                .listStyle(.inset)
            }
            Text("下载位置 · 系统「下载」文件夹     移除已完成记录会保留原文件。")
                .font(.caption).foregroundStyle(.secondary)
        }
        .padding(22)
        .frame(minWidth: 660, minHeight: 430)
        .tint(.lagoon)
        .dropDestination(for: DroppedLink.self) { items, _ in
            for item in items.prefix(20) { model.submit(item.text) }
            return !items.isEmpty
        }
        .sheet(item: $selection) { item in
            if let info = item.info {
                TrackPicker(info: info) { model.select(item.id, plan: $0) }
            }
        }
        .alert("拾流", isPresented: Binding(get: { model.notice != nil }, set: { if !$0 { model.notice = nil } })) {
            Button("知道了") { model.notice = nil }
        } message: { Text(model.notice ?? "") }
    }

    @ViewBuilder
    private func actions(_ job: MacJob) -> some View {
        switch job.phase {
        case .ready:
            Button("选择轨道") { selection = job }.buttonStyle(.borderedProminent)
        case .done:
            if let url = job.output {
                Button("在访达中显示") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
                if model.exporting[job.id] != nil {
                    ProgressView().controlSize(.small)
                    Button("取消导出") { model.cancelExport(job.id) }
                } else {
                    Menu("导出") {
                        ForEach(VideoFormat.allCases, id: \.self) { format in
                            Button(format.rawValue + "…") { model.chooseFolder(for: job, format: format) }
                        }
                    }.fixedSize()
                }
            }
        case .failed:
            if job.plan != nil { Button("重试") { model.retry(job.id, fresh: false) } }
            Button("重新解析") { model.retry(job.id, fresh: true) }
        case .paused, .transferring:
            Button(job.phase == .paused ? "继续" : "暂停") { model.pause(job.id) }
        default: ProgressView().controlSize(.small)
        }
        if job.phase != .stopping && model.exporting[job.id] == nil {
            Button(job.phase == .done ? "移除记录" : "取消") { model.remove(job.id) }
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
