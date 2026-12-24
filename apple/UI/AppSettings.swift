import Foundation
import SwiftUI

enum VideoFormat: String, CaseIterable {
    case original = "原格式", mp4 = "MP4", mov = "MOV"
    #if os(macOS)
    case mkv = "MKV", webm = "WebM", avi = "AVI"
    #else
    case m4v = "M4V"
    #endif

    static let autoMP4Key = "convertDownloadsToMP4"
    static var autoMP4: Bool { UserDefaults.standard.bool(forKey: autoMP4Key) }
    var suffix: String { rawValue.lowercased() }
}

struct AppSettings: View {
    @AppStorage(VideoFormat.autoMP4Key) private var autoMP4 = false
    private static let version = Release.current.isEmpty ? "未知" : Release.current
    private static let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "未知"

    private static let feedbackURL: URL = {
        var components = URLComponents()
        components.scheme = "https"
        components.host = "github.com"
        components.path = "/sunqing37/StreamPick/issues/new"
        #if os(macOS)
        let platform = "macOS"
        #else
        let platform = "iOS / iPadOS"
        #endif
        components.queryItems = [
            URLQueryItem(name: "body", value: "平台：\(platform)\n版本：\(version)（构建 \(build)）\n\n")
        ]
        return components.url!
    }()

    var body: some View {
        Form {
            Section {
                Toggle("下载完成后自动转为 MP4", isOn: $autoMP4)
            } footer: {
                #if os(macOS)
                Text("保留原件和 MP4 副本。原文件是 MP4 时跳过转换。")
                #else
                Text("保留原件和 MP4 副本。跳过 MP4 和 HLS 离线包。转换时请保持应用在前台。")
                #endif
            }
            Section("关于拾流") {
                LabeledContent("版本", value: "\(Self.version)（构建 \(Self.build)）")
                UpdateButton()
            }
            Section {
                Link("意见反馈", destination: Self.feedbackURL)
            } footer: {
                Text("打开 GitHub 后，可编辑并自行提交公开反馈。")
            }
        }
        .formStyle(.grouped)
    }
}
