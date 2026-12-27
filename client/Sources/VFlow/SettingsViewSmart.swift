import AppKit
import SwiftUI
import UniformTypeIdentifiers
import VFlowCore

struct SettingsSmartTextSection: View {
    let settings: AppSettings
    let save: @MainActor (SettingsPatch) async -> Bool

    var body: some View {
        Section("Nghe và sửa thông minh") {
            Toggle("Nhận từ điển cả khi nghe lệch vài âm", isOn: binding(settings.dictionaryFuzzy) { .init(dictionaryFuzzy: $0) })
            Toggle("Sửa câu vừa nói bằng lời", isOn: binding(settings.voiceEdit) { .init(voiceEdit: $0) })
            Text("Ngay sau khi chèn, nói “đổi A thành B”, “bỏ câu cuối”, “viết hoa A” hoặc “xoá câu vừa nói”. Chỉ có tác dụng trong 30 giây và khi bạn chưa bấm phím hay chuột nào.")
                .font(.footnote).foregroundStyle(.secondary)
            Toggle("Hiểu chữ quanh con trỏ", isOn: binding(settings.cursorContext) { .init(cursorContext: $0) })
            Text("Đọc đoạn chữ sát con trỏ để viết đúng tên riêng và nối câu cho khớp. Chỉ xử lý trong máy, không lưu, không gửi đi; bỏ qua ô mật khẩu.")
                .font(.footnote).foregroundStyle(.secondary)
        }
    }

    private func binding(_ value: Bool, _ patch: @escaping (Bool) -> SettingsPatch) -> Binding<Bool> {
        Binding(get: { value }, set: { next in Task { _ = await save(patch(next)) } })
    }
}

struct SettingsAgentAppsSection: View {
    let settings: AppSettings
    let save: @MainActor (SettingsPatch) async -> Bool

    var body: some View {
        Section("Giao việc cho agent") {
            Text("Trong các ứng dụng này, lời nói dài (từ khoảng 20 từ) được viết lại thành yêu cầu gọn: mục tiêu, ràng buộc, tệp liên quan. Câu ngắn giữ nguyên chế độ đang chọn.")
                .font(.footnote).foregroundStyle(.secondary)
            Text(privacy).font(.footnote).foregroundStyle(settings.llmProvider == .local ? Color.secondary : Theme.warningText)
            ForEach(settings.agentApps, id: \.self) { id in
                HStack {
                    LabeledContent(StatsAppIdentity.displayName(bundleId: id), value: id)
                    Button("Bỏ", role: .destructive) { put(settings.agentApps.filter { $0 != id }) }
                }
            }
            Menu("Thêm ứng dụng…") {
                ForEach(candidates, id: \.id) { app in Button(app.name) { put(settings.agentApps + [app.id]) } }
                Divider()
                Button("Chọn từ thư mục Ứng dụng…") { pick() }
            }
            .fixedSize()
            .disabled(settings.agentApps.count >= 20)
        }
    }

    private var privacy: String {
        if settings.llmProvider == .local { return "Viết lại bằng model trong máy; chữ không rời máy." }
        return settings.cloudLlm ? "Phần viết lại gửi chữ (không gửi âm thanh) tới máy chủ LLM đã cấu hình."
            : "Đám mây đang tắt nên chưa viết lại. Bật ở Nâng cao hoặc chọn LLM trong máy."
    }

    private var candidates: [(name: String, id: String)] {
        NSWorkspace.shared.runningApplications.compactMap { app in
            guard app.activationPolicy == .regular, let id = app.bundleIdentifier, let name = app.localizedName,
                  id != Bundle.main.bundleIdentifier, AppRuleValidation.isValidBundleId(id), !settings.agentApps.contains(id) else { return nil }
            return (name, id)
        }.sorted { $0.name < $1.name }
    }

    private func pick() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.application]
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url, let id = Bundle(url: url)?.bundleIdentifier,
              !settings.agentApps.contains(id) else { return }
        put(settings.agentApps + [id])
    }

    private func put(_ ids: [String]) { Task { _ = await save(.init(agentApps: ids)) } }
}

struct SettingsNoteSection: View {
    let settings: AppSettings
    let controller: AppController
    let save: @MainActor (SettingsPatch) async -> Bool
    @State private var vaults: [ObsidianVault] = []
    @State private var folder = ""
    @State private var heading = ""

    var body: some View {
        Section("Ghi nhanh vào Obsidian") {
            Text("Bấm \(SettingsHotkeys.label(for: controller.quickNoteChord)), nói, rồi bấm phím nói để xong. Câu vào nhật ký ngày; câu có hẹn giờ (“nhắc tôi 3 giờ chiều mai gọi khách”) thì tạo thêm Lời nhắc.")
                .font(.footnote).foregroundStyle(.secondary)
            Picker("Vault", selection: Binding(get: { settings.noteVault }, set: { path in Task { _ = await save(.init(noteVault: .some(path))) } })) {
                Text("Chưa chọn").tag(String?.none)
                ForEach(vaults, id: \.path) { Text($0.name).tag(Optional($0.path)) }
                if let path = settings.noteVault, !vaults.contains(where: { $0.path == path }) {
                    Text((path as NSString).lastPathComponent).tag(Optional(path))
                }
            }
            Button("Chọn thư mục vault khác…") { pick() }
            if settings.noteVault != nil {
                field("Thư mục nhật ký", text: $folder, prompt: "Theo cài đặt Daily notes của Obsidian", changed: folder != settings.noteFolder ?? "") {
                    let path = folder.trimmingCharacters(in: .whitespaces)
                    _ = await save(.init(noteFolder: .some(path.isEmpty ? nil : path)))
                }
                field("Ghi dưới tiêu đề", text: $heading, prompt: "Ghi nhanh", changed: !heading.isEmpty && heading != settings.noteHeading) {
                    _ = await save(.init(noteHeading: heading))
                }
            }
        }
        .task { await loadVaults() }
        .onChange(of: settings.noteFolder, initial: true) { _, value in folder = value ?? "" }
        .onChange(of: settings.noteHeading, initial: true) { _, value in heading = value }
    }

    private func field(_ title: String, text: Binding<String>, prompt: String, changed: Bool,
                       commit: @escaping @MainActor () async -> Void) -> some View {
        HStack {
            TextField(title, text: text, prompt: Text(prompt))
            Button("Lưu") { Task { await commit() } }.disabled(!changed)
        }
    }

    private func pick() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        guard panel.runModal() == .OK, let path = panel.url?.standardizedFileURL.path else { return }
        Task { _ = await save(.init(noteVault: .some(path))) }
    }

    private func loadVaults() async {
        guard case .success(let port) = controller.resolvedPort(), case .success(let token) = controller.readToken(),
              let (data, response) = try? await controller.session.data(for: EngineAPI.vaultsRequest(port: port, token: token)),
              case .success(let list) = EngineAPI.parseVaults(status: (response as? HTTPURLResponse)?.statusCode ?? 0, data: data) else { return }
        vaults = list
    }
}
