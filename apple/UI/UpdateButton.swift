import SwiftUI

struct UpdateButton: View {
    @State private var presented = false

    var body: some View {
        Button("检查更新") { presented = true }
            .sheet(isPresented: $presented) {
                #if os(macOS)
                UpdateSheet().frame(width: 420)
                #else
                ScrollView { UpdateSheet() }
                    .presentationDetents([.medium, .large])
                #endif
            }
    }
}

private struct UpdateSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var release: Release?
    @State private var busy = true
    @State private var error: String?
    @State private var attempt = 0
    #if os(macOS)
    @State private var archive: URL?
    #endif

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text("检查更新").font(.title2.bold())
                Spacer()
                Button("关闭") { dismiss() }
            }
            Text("当前版本 \(Release.current)").foregroundStyle(.secondary)
            if let release {
                Text("发现新版本 \(release.tag_name)").font(.headline)
            }
            if busy {
                ProgressView(release == nil ? "正在查询 GitHub…" : "正在下载并校验更新包…")
                    .frame(maxWidth: .infinity)
            } else {
                if let error {
                    Text(error).foregroundStyle(.red)
                    Button("重试") { attempt += 1 }
                } else if release == nil {
                    Text("当前已是最新版本。")
                }
                #if os(macOS)
                if let archive {
                    Text("校验通过。请退出拾流，解压下载的 ZIP，将 StreamPickMac.app 拖回原位置并确认替换。")
                    Button("在访达中显示") { NSWorkspace.shared.activateFileViewerSelecting([archive]) }
                } else if release != nil && error == nil {
                    Button("下载 Mac 更新包") { attempt += 1 }.buttonStyle(.borderedProminent)
                }
                #else
                if let store = Release.store {
                    Link(store.host == "apps.apple.com" ? "前往 App Store 更新" : "前往 TestFlight 更新",
                         destination: store)
                } else if let release {
                    if release.assets.contains(where: { $0.name == "StreamPick-ios.ipa" }) {
                        Text("此开发版需在电脑上从发布页下载 IPA，使用原开发团队和应用标识重新签名后覆盖安装。iOS 无法直接安装该文件。")
                    } else {
                        Text("该版本尚未提供 iOS 开发包。")
                    }
                }
                #endif
                Link("查看 GitHub 发布页", destination: release?.page ?? URL(string: Release.repository)!)
            }
        }
        .padding(24)
        .fixedSize(horizontal: false, vertical: true)
        .task(id: attempt) {
            busy = true
            error = nil
            defer { busy = false }
            do {
                #if os(macOS)
                if let release {
                    let url = try await release.download()
                    archive = url
                    NSWorkspace.shared.activateFileViewerSelecting([url])
                    return
                }
                #endif
                release = try await Release.available()
            } catch {
                if !Task.isCancelled { self.error = error.localizedDescription }
            }
        }
    }
}
