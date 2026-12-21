#if os(macOS)
import Foundation

enum BrowserRegistration {
    static let origin = "chrome-extension://kopdcdobpahlbolbclhjkcinmmfdolok/"
    static let name = "io.streampick.host"

    static func install() throws {
        let fm = FileManager.default
        guard let host = Bundle.main.executableURL?.deletingLastPathComponent()
            .appendingPathComponent("StreamPickHost"), fm.isExecutableFile(atPath: host.path)
        else { throw Problem("未找到随应用安装的本机宿主。") }
        let manifest: [String: Any] = [
            "name": name, "description": "StreamPick", "type": "stdio",
            "path": host.path, "allowed_origins": [origin]
        ]
        let data = try JSONSerialization.data(withJSONObject: manifest, options: .prettyPrinted)
        let support = try fm.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                 appropriateFor: nil, create: true)
        for folder in ["Google/Chrome", "Microsoft Edge"] {
            try Inbox.save(data, to: support.appendingPathComponent("\(folder)/NativeMessagingHosts/\(name).json"))
        }
    }
}
#endif
