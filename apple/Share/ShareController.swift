import UIKit
import UniformTypeIdentifiers

final class ShareController: UIViewController {
    private let label = UILabel()
    private let button = UIButton(type: .system)
    private var link: URL?

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        label.numberOfLines = 4
        label.textAlignment = .center
        label.text = "读取分享链接…"
        button.configuration = .filled()
        button.tintColor = .systemTeal
        button.setTitle("发送到拾流", for: .normal)
        button.isEnabled = false
        button.addTarget(self, action: #selector(sendLink), for: .touchUpInside)
        let close = UIButton(type: .system)
        close.setTitle("关闭", for: .normal)
        close.addTarget(self, action: #selector(finish), for: .touchUpInside)
        let stack = UIStackView(arrangedSubviews: [label, button, close])
        stack.axis = .vertical
        stack.spacing = 18
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.centerYAnchor.constraint(equalTo: view.safeAreaLayoutGuide.centerYAnchor),
            stack.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 28),
            stack.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -28)
        ])
        let inputs = extensionContext?.inputItems as? [NSExtensionItem] ?? []
        let providers = inputs.flatMap { $0.attachments ?? [] }
        Task {
            for type in [UTType.url.identifier, UTType.plainText.identifier] {
                for provider in providers where provider.hasItemConformingToTypeIdentifier(type) {
                    guard let item = try? await provider.loadItem(forTypeIdentifier: type, options: nil) else { continue }
                    if let url = item as? URL, let valid = try? PickRequest.checkedURL(url.absoluteString) {
                        showLink(valid)
                        return
                    }
                    if let text = item as? String ?? (item as? NSAttributedString)?.string,
                       let valid = try? PickRequest.linkFromShareText(text) {
                        showLink(valid)
                        return
                    }
                }
            }
            for input in inputs {
                if let text = input.attributedContentText?.string,
                   let valid = try? PickRequest.linkFromShareText(text) {
                    showLink(valid)
                    return
                }
            }
            label.text = "分享内容中没有可用的网页链接。"
        }
    }

    private func showLink(_ url: URL) {
        link = url
        label.text = url.host
        button.isEnabled = true
    }

    @objc private func sendLink() {
        guard let link else { return }
        do {
            try Inbox.send(PickRequest(url: link), to: Inbox.sharedDirectory())
            label.text = "已暂存，打开拾流即可选择保存方式。"
            button.isHidden = true
        } catch {
            label.text = "暂存失败，请检查共享空间或手动复制链接。"
        }
    }

    @objc private func finish() {
        extensionContext?.completeRequest(returningItems: [])
    }
}
