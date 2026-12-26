import AppKit
import SwiftUI
import UniformTypeIdentifiers
import VFlowCore

struct SettingsInputSections: View {
    let controller: AppController
    @AppStorage("soundsEnabled") private var sounds = true
    @AppStorage("pauseMediaWhileRecording") private var duckMedia = false
    @AppStorage("undoCancelEnabled") private var undoCancel = true
    @AppStorage("typingMode") private var typingMode = "auto"
    @State private var typeApps: [String] = []

    var body: some View {
        Group {
            Section("Âm thanh khi ghi") {
                Toggle("Phát âm báo khi bắt đầu hoặc kết thúc", isOn: $sounds)
                Toggle("Giảm âm lượng đầu ra khi nói", isOn: $duckMedia)
                Text("Giảm âm lượng thiết bị đầu ra, không dừng trình phát. vflow không ghi đè nếu bạn tự chỉnh âm lượng trong lúc ghi.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            Section("Chèn văn bản") {
                Picker("Cách chèn", selection: $typingMode) {
                    Text("Tự động theo ứng dụng").tag("auto")
                    Text("Dán qua bảng tạm").tag("paste")
                    Text("Gõ trực tiếp").tag("type")
                }
                Toggle("Cho phép hoàn tác huỷ lượt nói", isOn: $undoCancel)
                Text("Chạm ngắn phím giữ để nói hoặc dùng menu Hoàn tác huỷ lượt nói. Lượt âm thanh vừa huỷ chỉ giữ tạm trong phiên.")
                    .font(.footnote).foregroundStyle(.secondary)
                if typingMode == "auto" {
                    ForEach(typeApps, id: \.self) { id in
                        HStack {
                            LabeledContent(StatsAppIdentity.displayName(bundleId: id), value: id)
                            Button("Bỏ", role: .destructive) { put(typeApps.filter { $0 != id }) }
                        }
                    }
                    Button("Thêm ứng dụng gõ trực tiếp…") { pickApplication() }
                }
            }
        }
        .onAppear { typeApps = controller.defaults.stringArray(forKey: "typeDirectlyApps") ?? [] }
    }

    private func pickApplication() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.application]
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url, let id = Bundle(url: url)?.bundleIdentifier,
              !typeApps.contains(id) else { return }
        put((typeApps + [id]).sorted())
    }

    private func put(_ ids: [String]) { typeApps = ids; controller.defaults.set(ids, forKey: "typeDirectlyApps") }
}

struct SettingsHotkeyChordRow: View {
    let title: String
    @Binding var enabled: Bool
    @Binding var chord: HotkeyChord

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.sm) {
            Toggle(title, isOn: $enabled)
            if enabled {
                HStack {
                    Toggle("⌃", isOn: $chord.control).help("Control").accessibilityLabel("Control")
                        .disabled(chord.control && !chord.option && !chord.command)
                    Toggle("⌥", isOn: $chord.option).help("Option").accessibilityLabel("Option")
                        .disabled(chord.option && !chord.control && !chord.command)
                    Toggle("⇧", isOn: $chord.shift).help("Shift").accessibilityLabel("Shift")
                    Toggle("⌘", isOn: $chord.command).help("Command").accessibilityLabel("Command")
                        .disabled(chord.command && !chord.control && !chord.option)
                    Picker("Phím", selection: $chord.keyCode) {
                        ForEach(SettingsHotkeys.keys, id: \.code) { key in Text(key.label).tag(key.code) }
                        if !SettingsHotkeys.keys.contains(where: { $0.code == chord.keyCode }) {
                            Text("Phím \(chord.keyCode)").tag(chord.keyCode)
                        }
                    }
                    .fixedSize()
                    Spacer()
                    Text(SettingsHotkeys.label(for: chord)).monospaced().foregroundStyle(.secondary)
                }
            }
        }
    }
}
