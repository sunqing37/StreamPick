import SwiftUI

struct VideoImport: View {
    @Binding var text: String
    let submit: () -> Void

    var body: some View {
        GeometryReader { space in
            ScrollView {
                VStack(spacing: 0) {
                    Color.clear
                        .aspectRatio(16.0 / 9.0, contentMode: .fit)
                        .overlay {
                            Image("stream_art").resizable().scaledToFill()
                        }
                        .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
                        .shadow(color: .black.opacity(0.12), radius: 14, y: 7)
                        #if os(iOS)
                        .frame(maxWidth: 320)
                        #else
                        .frame(maxWidth: 350)
                        #endif
                        .accessibilityHidden(true)
                    Text("添加视频")
                        .font(.largeTitle.bold())
                        .padding(.top, 24)
                    Group {
                        #if os(iOS)
                        Text("粘贴视频链接或分享文案，保存后离线观看。")
                        #else
                        Text("粘贴链接或将它拖入窗口，保存后离线观看。")
                        #endif
                    }
                    .font(.body)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(.top, 8)
                    LinkComposer(text: $text, submit: submit)
                        .padding(.top, 28)
                }
                .frame(maxWidth: 500)
                .padding(.horizontal, 24).padding(.vertical, 28)
                .frame(maxWidth: .infinity, minHeight: space.size.height)
            }
            .scrollBounceBehavior(.basedOnSize)
            #if os(iOS)
            .scrollDismissesKeyboard(.interactively)
            #endif
        }
    }
}

struct LinkComposer: View {
    @Binding var text: String
    let submit: () -> Void
    @FocusState private var focused: Bool
    @State private var emptyClipboard = false

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "link")
                .foregroundStyle(focused ? Color.accentColor : .secondary)
            TextField("视频链接或分享文案", text: $text)
                .textFieldStyle(.plain)
                .focused($focused)
                #if os(iOS)
                .textContentType(.URL).keyboardType(.URL)
                .textInputAutocapitalization(.never).autocorrectionDisabled()
                .submitLabel(.go)
                #endif
                .onSubmit { send() }
            if !text.isEmpty {
                Button("清除", systemImage: "xmark.circle.fill") { text = ""; focused = true }
                    .labelStyle(.iconOnly).buttonStyle(.plain).foregroundStyle(.secondary)
            }
            Button(action: text.isEmpty ? paste : send) {
                Text(text.isEmpty ? "粘贴" : "解析")
                    .fontWeight(.semibold)
                    .fixedSize()
                    .padding(.horizontal, 3)
            }
            .buttonStyle(.borderedProminent)
            .buttonBorderShape(.capsule)
            .controlSize(.large)
        }
        .padding(.leading, 16).padding(.trailing, 7).padding(.vertical, 7)
        .background {
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                #if os(iOS)
                .fill(Color(uiColor: .systemBackground))
                #else
                .fill(Color(nsColor: .textBackgroundColor))
                #endif
                .shadow(color: .black.opacity(0.08), radius: 14, y: 5)
        }
        .overlay {
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .strokeBorder(focused ? Color.accentColor : .secondary.opacity(0.2),
                              lineWidth: focused ? 1.5 : 1)
                .allowsHitTesting(false)
        }
        .alert("剪贴板中没有可用的链接或文字", isPresented: $emptyClipboard) {
            Button("知道了") { focused = true }
        }
    }

    private func send() {
        guard !text.isEmpty else { return }
        focused = false
        submit()
    }

    private func paste() {
        #if os(iOS)
        let value = UIPasteboard.general.string ?? UIPasteboard.general.url?.absoluteString
        #else
        let value = NSPasteboard.general.string(forType: .string) ?? NSPasteboard.general.string(forType: .URL)
        #endif
        guard let value, !value.isEmpty else { emptyClipboard = true; return }
        text = (try? PickRequest.linkFromShareText(value))?.absoluteString ?? value
    }
}
