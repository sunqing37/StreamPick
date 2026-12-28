import UIKit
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
    @State private var play: LocalVideo?
    @State private var removing: MobileTransfer?
    @State private var retrying: UUID?
    @State private var section = SectionID.downloads
    @State private var query = ""
    @Environment(\.dynamicTypeSize) private var typeSize
    private var welcome: Bool { center.incoming.isEmpty && center.transfers.isEmpty && !center.restoring }

    private enum SectionID { case downloads, library }
    private var pending: [MobileTransfer] { center.transfers.filter { $0.stage != .complete } }
    private var saved: [MobileTransfer] { center.transfers.filter { $0.stage == .complete } }

    var body: some View {
        TabView(selection: $section) {
            NavigationStack {
                Group {
                    if welcome {
                        VideoImport(text: $draft, submit: inspect)
                            .refreshable { center.receiveShares() }
                    } else {
                        downloads
                    }
                }
                .navigationTitle("下载")
                .toolbar { settings }
            }
            .tabItem { Label("下载", systemImage: "arrow.down.circle") }
            .badge(pending.count + center.incoming.count)
            .tag(SectionID.downloads)
            NavigationStack {
                library
                    .navigationTitle("资料库")
                    .searchable(text: $query, prompt: "搜索视频")
                    .toolbar { settings }
            }
            .tabItem { Label("资料库", systemImage: "play.rectangle.on.rectangle") }
            .tag(SectionID.library)
        }
        .onChange(of: center.incoming.count) { old, new in
            if new > old { section = .downloads }
        }
        .sheet(item: $selection) { request in
            ChoiceSheet(center: center, request: request) {
                if !center.incoming.contains(where: { $0.id == request.id }) { draft = "" }
            }
                .presentationDetents([.medium, .large]).presentationDragIndicator(.visible)
        }
        .sheet(item: $export, onDismiss: {
            if let temporaryExportDirectory { try? FileManager.default.removeItem(at: temporaryExportDirectory) }
            temporaryExportDirectory = nil
        }) { file in DocumentExport(url: file.url) }
        .fullScreenCover(item: $play) { video in PlaybackView(video: video) }
        .alert("拾流", isPresented: Binding(get: { center.notice != nil }, set: { if !$0 { center.notice = nil } })) {
            Button("知道了") { center.notice = nil }
        } message: { Text(center.notice ?? "") }
        .confirmationDialog("移除记录并删除应用内视频？",
                            isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }),
                            titleVisibility: .visible, presenting: removing) { item in
            Button("删除应用内视频", role: .destructive) { center.remove(item.id) }
        } message: { _ in Text("已经导出到「文件」的副本将保留。") }
    }

    private var settings: some ToolbarContent {
        ToolbarItem(placement: .topBarTrailing) {
            NavigationLink {
                AppSettings().navigationTitle("设置").navigationBarTitleDisplayMode(.inline)
            } label: {
                Label("设置", systemImage: "gearshape")
            }
        }
    }

    private var downloads: some View {
        List {
            LinkComposer(text: $draft, submit: inspect)
                .listRowInsets(EdgeInsets())
                .listRowBackground(Color.clear)
                .disabled(center.restoring)
            if !center.incoming.isEmpty {
                Section("来自分享") {
                    ForEach(center.incoming) { request in
                        Button { selection = request } label: {
                            HStack(spacing: 12) {
                                Image(systemName: "square.and.arrow.down").font(.title2)
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(request.title.isEmpty ? "分享链接" : request.title)
                                        .foregroundStyle(.primary).lineLimit(2)
                                    Text(URL(string: request.source)?.host ?? "查看来源")
                                        .font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                                }
                                Spacer()
                                Image(systemName: "chevron.right").font(.footnote.weight(.semibold))
                                    .foregroundStyle(.secondary)
                            }.frame(minHeight: 44).contentShape(Rectangle())
                        }
                        .swipeActions {
                            Button("移除", role: .destructive) { center.dismissShare(request.id) }
                        }
                    }
                }
            }
            if center.restoring {
                ProgressView("正在核对系统下载任务")
            } else {
                if !pending.isEmpty {
                    let attention = pending.filter { $0.stage == .failed }
                    let queue = pending.filter { $0.stage != .failed }
                    if !attention.isEmpty {
                        Section("需要处理") { ForEach(attention) { item in transferRow(item) } }
                    }
                    if !queue.isEmpty {
                        Section("下载队列") { ForEach(queue) { item in transferRow(item) } }
                    }
                }
                if !saved.isEmpty {
                    Section("最近保存") {
                        ForEach(saved.prefix(3)) { item in videoRow(item) }
                        Button("查看资料库（\(saved.count)）") { section = .library }
                    }
                }
            }
        }
        .scrollDismissesKeyboard(.interactively)
        .refreshable { center.receiveShares() }
    }

    private var library: some View {
        let results = saved.filter { query.isEmpty || $0.choice.title.localizedCaseInsensitiveContains(query) }
        return ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: typeSize.isAccessibilitySize ? 280 : 148), spacing: 14)],
                      alignment: .leading, spacing: 20) {
                ForEach(results) { item in
                    VStack(alignment: .leading, spacing: 0) {
                        Button { startPlayback(item) } label: {
                            VideoCover(id: item.id, url: item.mp4Copy ?? item.file)
                        }.buttonStyle(.plain).accessibilityHint(item.choice.title)
                        HStack(spacing: 4) {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(item.choice.title).font(.subheadline.weight(.semibold)).lineLimit(2)
                                Text(metadata(item))
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer(minLength: 0)
                            videoMenu(item)
                        }.padding(.top, 3)
                    }
                }
            }.padding(.horizontal, 16).padding(.vertical, 12)
        }
        .disabled(center.restoring)
        .overlay {
            if center.restoring {
                ProgressView()
            } else if saved.isEmpty {
                ContentUnavailableView {
                    Label("暂无视频", systemImage: "film")
                } description: {
                    Text("下载完成后，视频会保存在这里，随时可以离线观看。")
                } actions: {
                    Button("添加下载") { section = .downloads }
                }
            } else if results.isEmpty {
                ContentUnavailableView.search(text: query)
            }
        }
    }

    private func inspect() {
        guard !center.restoring else { return }
        do {
            let link = try PickRequest.linkFromShareText(draft)
            selection = PickRequest(url: link)
        } catch { center.notice = error.localizedDescription }
    }

    private func startPlayback(_ item: MobileTransfer) {
        guard let url = item.mp4Copy ?? item.file else {
            center.notice = "找不到本地视频，请重新下载。"
            return
        }
        play = LocalVideo(id: item.id, title: item.choice.title, url: url,
                          offlinePackage: item.choice.kind == .offline)
    }

    private func metadata(_ item: MobileTransfer) -> String {
        let format = item.choice.kind == .offline ? "HLS 离线包" : item.choice.suffix.uppercased()
        return [format, item.message].filter { !$0.isEmpty }.joined(separator: " · ")
    }

    private func videoRow(_ item: MobileTransfer) -> some View {
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
            : AnyLayout(HStackLayout(spacing: 12))
        return HStack(spacing: 10) {
            Button { startPlayback(item) } label: {
                layout {
                    VideoCover(id: item.id, url: item.mp4Copy ?? item.file, compact: true)
                        .frame(width: 106)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(item.choice.title).font(.headline).lineLimit(2)
                        Text(metadata(item))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                }.contentShape(Rectangle())
            }.buttonStyle(.plain).accessibilityHint("播放视频")
            videoMenu(item)
        }
        .padding(.vertical, 4)
    }

    private func videoMenu(_ item: MobileTransfer) -> some View {
        Menu {
            if center.conversions[item.id] != nil {
                Button("取消转换") { center.cancelConversion(item.id) }
            } else if item.choice.kind == .file {
                Menu("导出到文件", systemImage: "square.and.arrow.up") {
                    ForEach(VideoFormat.allCases, id: \.self) { format in
                        Button(format.rawValue) {
                            center.convert(item, to: format) { url, directory in
                                temporaryExportDirectory = directory
                                export = LocalMedia(url: url)
                            }
                        }
                    }
                }.disabled(center.preparingExport)
            } else {
                Text("HLS 离线包仅限应用内播放")
            }
            Button("删除", systemImage: "trash", role: .destructive) { removing = item }
                .disabled(center.conversions[item.id] != nil)
        } label: {
            if center.conversions[item.id] != nil {
                ProgressView().controlSize(.small).frame(width: 44, height: 44)
            } else {
                Label("更多操作", systemImage: "ellipsis.circle").labelStyle(.iconOnly)
                    .font(.title3).frame(minWidth: 44, minHeight: 44)
            }
        }.buttonStyle(.borderless)
    }

    private func transferRow(_ item: MobileTransfer) -> some View {
        let failed = item.stage == .failed
        let active = item.stage == .active
        let paused = item.stage == .paused
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
            : AnyLayout(HStackLayout(spacing: 8))
        return VStack(alignment: .leading, spacing: 8) {
            layout {
                VStack(alignment: .leading, spacing: 5) {
                    Text(item.choice.title).font(.headline).lineLimit(2)
                    if failed {
                        Label("下载失败", systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(.red).font(.subheadline)
                    } else {
                        HStack {
                            Text(item.stage.rawValue)
                            if let progress = item.progress, active || paused {
                                Text(progress, format: .percent.precision(.fractionLength(0))).monospacedDigit()
                            }
                        }.font(.subheadline).foregroundStyle(.secondary)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                HStack(spacing: 0) {
                    if active || paused {
                        Button { center.pause(item.id) } label: {
                            Label(active ? "暂停" : "继续", systemImage: active ? "pause.circle" : "play.circle")
                                .labelStyle(.iconOnly).font(.title2).frame(minWidth: 44, minHeight: 44)
                        }
                    } else if failed && retrying != item.id {
                        Button("重试") { retry(item) }
                            .frame(minWidth: 44, minHeight: 44)
                            .disabled(retrying != nil)
                    } else {
                        ProgressView().controlSize(.small).frame(minWidth: 44, minHeight: 44)
                    }
                    Menu {
                        Button(failed ? "移除记录" : "取消下载", systemImage: "trash", role: .destructive) {
                            center.remove(item.id)
                        }
                    } label: {
                        Label("更多操作", systemImage: "ellipsis.circle").labelStyle(.iconOnly)
                            .font(.title3).frame(minWidth: 44, minHeight: 44)
                    }.disabled(retrying == item.id)
                }.buttonStyle(.borderless)
            }
            if active || paused {
                ProgressView(value: item.progress)
                    .progressViewStyle(.linear)
                    .tint(paused ? Color.secondary : Color.accentColor)
            }
            if !item.message.isEmpty {
                Text(item.message).font(.footnote).foregroundStyle(.secondary)
            }
        }.padding(.vertical, 6)
    }

    private func retry(_ item: MobileTransfer) {
        retrying = item.id
        Task {
            defer { retrying = nil }
            do {
                let choice = try await MediaProbe.retryChoice(item.choice)
                try center.start(choice, replacing: item.id)
            } catch { center.notice = (error as? Problem)?.text ?? "重试失败，请重新获取链接。" }
        }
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
                        .frame(maxWidth: .infinity).padding(.vertical, 24)
                        .listRowBackground(Color.clear)
                } else {
                    if let message {
                        Label(message, systemImage: "exclamationmark.triangle")
                            .foregroundStyle(.secondary)
                        Button("重新检查来源", systemImage: "arrow.clockwise") { inspect(nil) }
                    }
                    if !choices.isEmpty {
                        Section {
                            ForEach(choices) { item in
                                Button {
                                    if item.kind == .candidate { inspect(item) } else { save(item) }
                                } label: {
                                    HStack(spacing: 14) {
                                        VStack(alignment: .leading, spacing: 6) {
                                            Text(item.title).font(.headline).foregroundStyle(.primary).lineLimit(2)
                                            Text(item.summary).font(.subheadline).foregroundStyle(.secondary)
                                            Text(item.kind.rawValue).font(.subheadline.weight(.medium))
                                        }
                                        Spacer(minLength: 0)
                                        Image(systemName: item.kind == .candidate ? "chevron.right" : "arrow.down.circle")
                                            .font(.title2).accessibilityHidden(true)
                                    }.padding(.vertical, 6).contentShape(Rectangle())
                                }
                            }
                        } header: {
                            Text(URL(string: request.source)?.host ?? "视频来源").textCase(nil)
                        } footer: {
                            if choices.contains(where: { $0.kind == .offline }) {
                                Text("HLS 离线包仅限在拾流内播放，不能导出为 MP4。")
                            }
                        }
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
                onStart()
                center.dismissShare(request.id)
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
