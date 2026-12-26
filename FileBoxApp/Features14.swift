import SwiftUI

// MARK: - 文本/代码编辑（js 等）：修改、保存、分享导入其它应用

struct TextEditView: View {
    let url: URL
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @State private var loaded = false
    @State private var message: String?

    var body: some View {
        NavigationStack {
            TextEditor(text: $text)
                .font(.system(.body, design: .monospaced))
                .autocapitalization(.none)
                .autocorrectionDisabled()
                .padding(8)
                .navigationTitle(url.lastPathComponent)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("关闭") { dismiss() }
                    }
                    ToolbarItem(placement: .topBarTrailing) {
                        ShareLink(item: url) {
                            Label("导入应用", systemImage: "square.and.arrow.up")
                        }
                    }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("保存") { save() }
                            .bold()
                    }
                }
                .alert("提示", isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })) {
                    Button("好", role: .cancel) {}
                } message: {
                    Text(message ?? "")
                }
                .onAppear {
                    guard !loaded else { return }
                    loaded = true
                    text = FileConverter.readText(url) ?? ""
                    if text.isEmpty, let data = try? Data(contentsOf: url) {
                        text = String(decoding: data, as: UTF8.self)
                    }
                }
        }
    }

    func save() {
        do {
            try text.write(to: url, atomically: true, encoding: .utf8)
            message = "已保存到「\(url.lastPathComponent)」"
            notifyFilesChanged()
        } catch {
            message = "保存失败：\(error.localizedDescription)"
        }
    }
}
