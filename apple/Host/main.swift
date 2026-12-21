import AppKit

private func readExactly(_ count: Int) throws -> Data {
    var data = Data()
    while data.count < count {
        guard let block = try FileHandle.standardInput.read(upToCount: count - data.count),
              !block.isEmpty else { throw Problem("浏览器消息不完整。") }
        data.append(block)
    }
    return data
}

private func receive() throws -> PickRequest {
    guard CommandLine.arguments.dropFirst().first == BrowserRegistration.origin
    else { throw Problem("未注册的浏览器扩展。") }
    let header = try readExactly(4)
    let size = header.withUnsafeBytes { Int(UInt32(littleEndian: $0.loadUnaligned(as: UInt32.self))) }
    guard (1...65536).contains(size) else { throw Problem("消息长度无效。") }
    return try PickRequest.parse(readExactly(size))
}

private func respond(_ body: [String: Any]) {
    guard let data = try? JSONSerialization.data(withJSONObject: body) else { return }
    var size = UInt32(data.count).littleEndian
    var frame = withUnsafeBytes(of: &size) { Data($0) }
    frame.append(data)
    FileHandle.standardOutput.write(frame)
}

// One request per sendNativeMessage invocation. The queued file survives a failed launch.
do {
    let request = try receive()
    try Inbox.send(request, to: Inbox.support().appendingPathComponent("Incoming"))
    let bundle = URL(fileURLWithPath: CommandLine.arguments[0]).resolvingSymlinksInPath()
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    if bundle.pathExtension == "app" { NSWorkspace.shared.open(bundle) }
    respond(["ok": true, "taskId": request.id.uuidString])
} catch {
    respond(["ok": false, "error": (error as? Problem)?.text ?? "保存请求失败，请检查本机连接。"])
}
