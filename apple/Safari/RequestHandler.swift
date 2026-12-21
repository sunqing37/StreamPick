import SafariServices

final class RequestHandler: NSObject, NSExtensionRequestHandling {
    func beginRequest(with context: NSExtensionContext) {
        let reply = NSExtensionItem()
        do {
            guard let item = context.inputItems.first as? NSExtensionItem,
                  let message = item.userInfo?[SFExtensionMessageKey] as? [String: Any]
            else { throw Problem("缺少页面信息。") }
            let request = try PickRequest.parse(JSONSerialization.data(withJSONObject: message))
            try Inbox.send(request, to: Inbox.sharedDirectory())
            let result: [String: Any] = ["ok": true, "taskId": request.id.uuidString]
            reply.userInfo = [SFExtensionMessageKey: result]
        } catch {
            let result: [String: Any] = ["ok": false, "error": "无法暂存，请检查 App Group 和链接。"]
            reply.userInfo = [SFExtensionMessageKey: result]
        }
        context.completeRequest(returningItems: [reply])
    }
}
