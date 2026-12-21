import Foundation
import SwiftUI

struct AppSettings: View {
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
