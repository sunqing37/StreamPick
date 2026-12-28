import SwiftUI

#if os(iOS)
struct VideoImport: View {
    @Binding var text: String
    let submit: () -> Void
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.verticalSizeClass) private var heightClass
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        ScrollView {
            let wide = (sizeClass == .regular || heightClass == .compact) && !typeSize.isAccessibilitySize
            let layout = wide ? AnyLayout(HStackLayout(spacing: 32)) : AnyLayout(VStackLayout(spacing: 24))
            layout {
                Image("stream_art")
                    .resizable().scaledToFit()
                    .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 16) {
                    Text("添加视频").font(.title2.bold())
                    LinkComposer(text: $text, submit: submit)
                    Label("也可以在其他 App 中轻点“分享”，选择“发送到拾流”。",
                          systemImage: "square.and.arrow.up")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: wide ? 900 : 440)
            .padding(20)
            .frame(maxWidth: .infinity)
        }
        .background(Color(uiColor: .systemGroupedBackground))
        .scrollDismissesKeyboard(.interactively)
    }
}
#else
struct VideoImport: View {
    @Binding var text: String
    let submit: () -> Void
    let focus: FocusState<Bool>.Binding

    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: "square.and.arrow.down")
                .font(.system(size: 44, weight: .light))
                .foregroundStyle(.tint)
                .accessibilityHidden(true)
            Text("添加视频").font(.title.bold())
            Text("在下方粘贴链接或分享文案，也可以直接拖入链接。")
                .foregroundStyle(.secondary)
            LinkComposer(text: $text, submit: submit, focus: focus)
                .controlSize(.large).padding(.top, 12)
        }
        .frame(maxWidth: 460)
        .padding(28)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
#endif

struct LinkComposer: View {
    @Binding var text: String
    let submit: () -> Void
    #if os(iOS)
    @FocusState private var focused: Bool
    #else
    let focus: FocusState<Bool>.Binding
    #endif
    @State private var emptyClipboard = false

    var body: some View {
        #if os(iOS)
        VStack(spacing: 12) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Image(systemName: "link")
                    .foregroundStyle(focused ? Color.accentColor : .secondary)
                    .accessibilityHidden(true)
                TextField("视频链接或分享文案", text: $text)
                    .focused($focused)
                    .textContentType(.URL).keyboardType(.URL)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                    .submitLabel(.go)
                    .onSubmit { send() }
                    .padding(.vertical, 14)
                if !text.isEmpty {
                    Button { text = ""; focused = true } label: {
                        Label("清除", systemImage: "xmark.circle.fill").labelStyle(.iconOnly)
                            .foregroundStyle(.secondary)
                            .frame(minWidth: 44, minHeight: 44)
                    }.buttonStyle(.plain)
                }
            }
            .padding(.leading, 14).padding(.trailing, text.isEmpty ? 14 : 2)
            .background(Color(uiColor: .secondarySystemGroupedBackground),
                        in: RoundedRectangle(cornerRadius: 12))
            Button(action: text.isEmpty ? paste : send) {
                Label(text.isEmpty ? "粘贴链接" : "解析视频",
                      systemImage: text.isEmpty ? "doc.on.clipboard" : "arrow.right.circle")
                    .font(.headline)
                    .frame(maxWidth: .infinity, minHeight: 24)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
        }
        .alert("剪贴板中没有链接或文字", isPresented: $emptyClipboard) {
            Button("知道了") { focused = true }
        }
        #else
        HStack(spacing: 8) {
            TextField("视频链接或分享文案", text: $text)
                .textFieldStyle(.roundedBorder)
                .focused(focus)
                .onSubmit { send() }
            if !text.isEmpty {
                Button("清除", systemImage: "xmark.circle.fill") { text = ""; focus.wrappedValue = true }
                    .labelStyle(.iconOnly).buttonStyle(.plain).foregroundStyle(.secondary)
                    .help("清除输入")
            }
            Button(text.isEmpty ? "粘贴链接" : "解析视频", action: text.isEmpty ? paste : send)
                .buttonStyle(.borderedProminent).fixedSize()
        }
        .alert("剪贴板中没有链接或文字", isPresented: $emptyClipboard) {
            Button("知道了") { focus.wrappedValue = true }
        }
        #endif
    }

    private func send() {
        guard !text.isEmpty else { return }
        #if os(iOS)
        focused = false
        #else
        focus.wrappedValue = false
        #endif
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
