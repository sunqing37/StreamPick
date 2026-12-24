import AVKit
import SwiftUI

final class ApplicationDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication, handleEventsForBackgroundURLSession identifier: String,
                     completionHandler: @escaping () -> Void) {
        TransferCenter.shared.attachCompletion(identifier, handler: completionHandler)
    }
}

@main
@MainActor
struct StreamPickMobile: App {
    @UIApplicationDelegateAdaptor(ApplicationDelegate.self) private var delegate
    @StateObject private var center = TransferCenter.shared
    @Environment(\.scenePhase) private var phase

    var body: some Scene {
        WindowGroup {
            MobileHome(center: center)
                .tint(.lagoon)
                .onChange(of: phase, initial: true) { _, value in
                    if value == .active {
                        center.receiveShares()
                        center.resumeAutomaticConversions()
                    } else if value == .background {
                        center.pauseAutomaticConversions()
                    }
                }
        }
    }
}

private struct LocalMedia: Identifiable {
    let id = UUID()
    let url: URL
}

private struct MobileHome: View {
    @ObservedObject var center: TransferCenter
    @State private var draft = ""
    @State private var selection: PickRequest?
    @State private var export: LocalMedia?
    @State private var temporaryExportDirectory: URL?
    @State private var play: LocalMedia?
    @State private var removing: MobileTransfer?
    @State private var retrying: UUID?

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Masthead(caption: "收下授权视频，随时离线观看")
                        .listRowBackground(Color.clear).listRowInsets(EdgeInsets())
                }
                Section {
                    HStack {
                        TextField("粘贴链接或分享文案", text: $draft)
                            .textContentType(.URL).keyboardType(.URL)
                            .textInputAutocapitalization(.never).autocorrectionDisabled()
                            .onSubmit { inspect() }
                        PasteButton(payloadType: String.self) { items in
                            guard let text = items.first else { return }
                            draft = (try? PickRequest.linkFromShareText(text))?.absoluteString ?? text
                        }
                        .labelStyle(.iconOnly)
                    }
                    Button { inspect() } label: {
                        Label("检查来源与清晰度", systemImage: "magnifyingglass")
                            .frame(maxWidth: .infinity)
                    }.buttonStyle(.borderedProminent).disabled(draft.isEmpty || center.restoring)
                } footer: {
                    Text("可粘贴抖音分享文案、MP4、MOV 或未加密 HLS 点播链接。仅保存你有权下载的内容。")
                }
                if !center.incoming.isEmpty {
                    Section("来自分享") {
                        ForEach(center.incoming) { request in
                            Button { selection = request } label: {
                                Label(URL(string: request.source)?.host ?? "分享链接", systemImage: "safari")
                            }
                            .swipeActions {
                                Button("移除", role: .destructive) { center.dismissShare(request.id) }
                            }
                        }
                    }
                }
                Section("下载与离线资料库") {
                    if center.restoring {
                        ProgressView("正在核对系统下载任务")
                    } else if center.transfers.isEmpty {
                        ContentUnavailableView("暂无视频", systemImage: "tray",
                                               description: Text("也可以在 Safari 分享菜单中选择「发送到拾流」。"))
                    } else {
                        ForEach(center.transfers) { item in row(item) }
                    }
                }
            }
            .navigationTitle("拾流").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    NavigationLink {
                        AppSettings().navigationTitle("设置")
                    } label: {
                        Label("设置", systemImage: "gearshape").labelStyle(.iconOnly)
                    }
                }
            }
            .refreshable { center.receiveShares() }
            .sheet(item: $selection) { request in
                ChoiceSheet(center: center, request: request) { draft = "" }
                    .presentationDetents([.medium, .large]).presentationDragIndicator(.visible)
            }
            .sheet(item: $export, onDismiss: {
                if let temporaryExportDirectory { try? FileManager.default.removeItem(at: temporaryExportDirectory) }
                temporaryExportDirectory = nil
            }) { file in DocumentExport(url: file.url) }
            .fullScreenCover(item: $play) { file in Playback(url: file.url) }
            .alert("拾流", isPresented: Binding(get: { center.notice != nil }, set: { if !$0 { center.notice = nil } })) {
                Button("知道了") { center.notice = nil }
            } message: { Text(center.notice ?? "") }
            .confirmationDialog("移除记录并删除应用内视频？",
                                isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }),
                                titleVisibility: .visible, presenting: removing) { item in
                Button("删除应用内视频", role: .destructive) { center.remove(item.id) }
            } message: { _ in Text("已经导出到「文件」的副本将保留。") }
        }
    }

    private func inspect() {
        do {
            let link = try PickRequest.linkFromShareText(draft)
            selection = PickRequest(url: link)
        } catch { center.notice = error.localizedDescription }
    }

    private func row(_ item: MobileTransfer) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Label(item.choice.title, systemImage: item.choice.kind == .offline ? "play.rectangle" : "doc")
                .font(.headline).lineLimit(2)
            Text(item.choice.kind.rawValue + " · " + item.stage.rawValue)
                .font(.subheadline.bold()).foregroundStyle(Color.lagoon)
            if !item.message.isEmpty { Text(item.message).font(.footnote).foregroundStyle(.secondary) }
            if item.stage == .complete, item.choice.kind == .offline {
                Text("HLS 离线包仅限应用内播放，无法转换或导出。").font(.footnote).foregroundStyle(.secondary)
            }
            if item.stage == .active || item.stage == .paused {
                ProgressView(value: item.progress)
            }
            HStack(spacing: 20) {
                switch item.stage {
                case .complete:
                    if let file = item.file {
                        Button("播放") { play = LocalMedia(url: item.mp4Copy ?? file) }
                        if item.choice.kind == .file {
                            if center.conversions[item.id] != nil {
                                ProgressView()
                                Button("取消转换") { center.cancelConversion(item.id) }
                            } else {
                                Menu("导出到文件") {
                                    ForEach(VideoFormat.allCases, id: \.self) { format in
                                        Button(format.rawValue) {
                                            center.convert(item, to: format) { url, directory in
                                                temporaryExportDirectory = directory
                                                export = LocalMedia(url: url)
                                            }
                                        }
                                    }
                                }.disabled(center.preparingExport)
                            }
                        }
                    }
                case .checking: ProgressView()
                case .active, .paused:
                    Button(item.stage == .active ? "暂停" : "继续") { center.pause(item.id) }
                case .failed:
                    Button("重试") {
                        retrying = item.id
                        Task {
                            defer { retrying = nil }
                            do {
                                let choice = try await MediaProbe.retryChoice(item.choice)
                                try center.start(choice, replacing: item.id)
                            } catch { center.notice = (error as? Problem)?.text ?? "重试失败，请重新获取链接。" }
                        }
                    }.disabled(retrying != nil)
                }
                Spacer()
                Button(item.stage == .complete ? "删除" : "取消", role: .destructive) {
                    if item.stage == .complete { removing = item } else { center.remove(item.id) }
                }.disabled(retrying == item.id || center.conversions[item.id] != nil)
            }.buttonStyle(.borderless)
        }.padding(.vertical, 6)
    }
}

private struct ChoiceSheet: View {
    @ObservedObject var center: TransferCenter
    let request: PickRequest
    let onStart: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var choices: [MediaChoice] = []
    @State private var message: String?
    @State private var busy = true
    @State private var current: MediaChoice?
    @State private var operation: Task<Void, Never>?

    var body: some View {
        NavigationStack {
            List {
                if busy {
                    ProgressView("正在检查来源…")
                } else {
                    if let message {
                        Text(message).foregroundStyle(.secondary)
                        Button("重新检查来源") { inspect(nil) }
                    }
                    ForEach(choices) { item in
                        Button {
                            if item.kind == .candidate { inspect(item) } else { save(item) }
                        } label: {
                            VStack(alignment: .leading, spacing: 7) {
                                Text(item.title).font(.headline).foregroundStyle(.primary).lineLimit(2)
                                Text(item.summary).font(.footnote).foregroundStyle(.secondary)
                                Label(item.kind.rawValue, systemImage: item.kind == .candidate ? "chevron.right" : "arrow.down.circle")
                            }.padding(.vertical, 6)
                        }
                    }
                    if choices.contains(where: { $0.kind == .offline }) {
                        Text("HLS 使用系统离线包，仅限应用内播放，不能导出为 MP4。")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                }
            }
            .navigationTitle("选择保存方式").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { operation?.cancel(); dismiss() }
                }
                if current != nil {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("返回列表") { inspect(nil) }
                    }
                }
            }
        }
        .onAppear { inspect(nil) }
        .onDisappear { operation?.cancel() }
    }

    private func inspect(_ selected: MediaChoice?) {
        operation?.cancel()
        current = selected
        busy = true
        message = nil
        choices = []
        operation = Task {
            do {
                let url = try PickRequest.checkedURL(selected?.url.absoluteString ?? request.source)
                let result = try await MediaProbe.inspect(url, allowPage: selected == nil)
                try Task.checkCancellation()
                choices = result
            } catch {
                if Task.isCancelled { return }
                message = (error as? Problem)?.text ?? "无法访问来源，请检查网络或获取新链接。"
            }
            busy = false
        }
    }

    private func save(_ item: MediaChoice) {
        busy = true
        operation = Task {
            do {
                try await MediaProbe.verifySelected(item)
                try Task.checkCancellation()
                try center.start(item)
                center.dismissShare(request.id)
                onStart()
                dismiss()
            } catch {
                if Task.isCancelled { return }
                message = (error as? Problem)?.text ?? "无法创建任务，请检查网络。"
                busy = false
            }
        }
    }
}

private struct DocumentExport: UIViewControllerRepresentable {
    let url: URL

    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        UIDocumentPickerViewController(forExporting: [url], asCopy: true)
    }

    func updateUIViewController(_ uiViewController: UIDocumentPickerViewController, context: Context) {}
}

private struct Playback: View {
    @Environment(\.dismiss) private var dismiss
    @State private var player: AVPlayer

    init(url: URL) { _player = State(initialValue: AVPlayer(url: url)) }

    var body: some View {
        VideoPlayer(player: player)
            .background(Color.black.ignoresSafeArea())
            .overlay(alignment: .topTrailing) {
                Button("完成") { player.pause(); dismiss() }.buttonStyle(.borderedProminent).padding()
            }
            .onAppear { player.play() }
            .onDisappear { player.pause() }
    }
}
