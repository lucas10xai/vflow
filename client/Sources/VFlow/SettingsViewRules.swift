import AppKit
import SwiftUI
import VFlowCore

struct ModeRulesSections: View {
    let settings: AppSettings
    let controller: AppController
    let save: @MainActor (SettingsPatch) async -> Bool
    @AppStorage("customModeId") private var selectedModeID: String?
    @State private var resetNotice: String?
    @State private var editor: Editor?
    @State private var pendingDeletion: CustomMode?
    @State private var saving = false

    private enum Editor: Identifiable {
        case custom(CustomMode?), site(String?)
        var id: String {
            switch self {
            case .custom(let mode): "custom:\(mode?.id ?? "")"
            case .site(let host): "site:\(host ?? "")"
            }
        }
    }

    var body: some View {
        Group {
            Section("Chế độ tự tạo") {
                Text(settings.llmProvider == .local
                     ? "Dùng model trong máy để viết lại theo chỉ dẫn của bạn."
                     : "Viết lại theo chỉ dẫn của bạn. Khi cho phép đám mây, gửi chữ (không gửi âm thanh) tới máy chủ đã cấu hình.")
                    .font(.footnote).foregroundStyle(.secondary)
                ForEach(settings.customModes) { mode in
                    HStack {
                        VStack(alignment: .leading) {
                            Text(mode.name)
                            Text(mode.prompt).lineLimit(1).font(.footnote).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("Sửa…") { editor = .custom(mode) }
                        Button("Xoá…", role: .destructive) { pendingDeletion = mode }
                    }
                }
                Button("Thêm chế độ…") { editor = .custom(nil) }.disabled(settings.customModes.count >= 20)
                if let resetNotice { Text(resetNotice).font(.footnote).foregroundStyle(.secondary) }
            }
            Section("Luật theo website") {
                Text("Khi dùng Tự động, luật tên miền ưu tiên hơn luật ứng dụng. Nếu nhiều luật cùng khớp, dùng tên miền cụ thể nhất.")
                    .font(.footnote).foregroundStyle(.secondary)
                ForEach(settings.siteRules.keys.sorted(), id: \.self) { host in
                    HStack {
                        LabeledContent(host, value: title(for: settings.siteRules[host]))
                        Button("Sửa…") { editor = .site(host) }
                        Button("Xoá", role: .destructive) {
                            var next = settings.siteRules
                            next.removeValue(forKey: host)
                            Task { await apply(.init(siteRules: next)) }
                        }
                    }
                }
                Button("Thêm website…") { editor = .site(nil) }.disabled(settings.siteRules.count >= 100)
            }
        }
        .disabled(saving)
        .sheet(item: $editor) { item in
            switch item {
            case .custom(let mode):
                SettingsCustomModeEditor(mode: mode) { value in
                    var next = settings.customModes
                    if let index = next.firstIndex(where: { $0.id == value.id }) { next[index] = value }
                    else { next.append(value) }
                    return await apply(.init(customModes: next))
                }
            case .site(let host):
                SettingsSiteRuleEditor(host: host, settings: settings) { hostname, mode in
                    var next = settings.siteRules
                    if let host { next.removeValue(forKey: host) }
                    next[hostname] = mode
                    return await apply(.init(siteRules: next))
                }
            }
        }
        .confirmationDialog("Xoá chế độ tự tạo?", isPresented: Binding(
            get: { pendingDeletion != nil }, set: { if !$0 { pendingDeletion = nil } }
        ), titleVisibility: .visible, presenting: pendingDeletion) { mode in
            Button("Xoá \(mode.name)", role: .destructive) {
                Task {
                    let ok = await apply(.init(appRules: settings.appRules.filter { $0.mode.rawValue != mode.engineMode },
                                               customModes: settings.customModes.filter { $0.id != mode.id },
                                               siteRules: settings.siteRules.filter { $0.value != mode.engineMode }))
                    if ok, selectedModeID == mode.id {
                        controller.mode = .auto
                        resetNotice = "Đã xoá chế độ đang dùng. vflow đã trở về Tự động."
                    }
                }
            }
        } message: { _ in
            Text("Những luật website và ứng dụng dùng chế độ này cũng sẽ bị xoá.")
        }
    }

    private func title(for raw: String?) -> String {
        guard let raw else { return "—" }
        return AppRuleMode(rawValue: raw)?.title(customModes: settings.customModes) ?? raw
    }

    @discardableResult private func apply(_ patch: SettingsPatch) async -> Bool {
        guard !saving else { return false }
        saving = true
        defer { saving = false }
        return await save(patch)
    }
}

private struct SettingsCustomModeEditor: View {
    let mode: CustomMode?
    let save: @MainActor (CustomMode) async -> Bool
    @State private var name: String
    @State private var prompt: String

    init(mode: CustomMode?, save: @escaping @MainActor (CustomMode) async -> Bool) {
        self.mode = mode; self.save = save
        _name = State(initialValue: mode?.name ?? "")
        _prompt = State(initialValue: mode?.prompt ?? "")
    }

    var body: some View {
        let title = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let instructions = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        let valid = (1...60).contains(title.utf16.count) && (1...4000).contains(instructions.utf16.count)
        return SettingsEditSheet(title: mode == nil ? "Thêm chế độ tự tạo" : "Sửa chế độ tự tạo", valid: valid) {
            TextField("Tên chế độ (tối đa 60 ký tự)", text: $name)
            Text("Chỉ dẫn viết lại (tối đa 4.000 ký tự)").font(.subheadline)
            TextEditor(text: $prompt).frame(minHeight: 140).accessibilityLabel("Chỉ dẫn viết lại")
        } save: {
            await save(CustomMode(id: mode?.id ?? UUID().uuidString.lowercased(), name: title, prompt: instructions))
        }
    }
}

private struct SettingsSiteRuleEditor: View {
    let host: String?
    let settings: AppSettings
    let save: @MainActor (String, String) async -> Bool
    @State private var hostname: String
    @State private var mode: String

    init(host: String?, settings: AppSettings, save: @escaping @MainActor (String, String) async -> Bool) {
        self.host = host; self.settings = settings; self.save = save
        _hostname = State(initialValue: host ?? "")
        _mode = State(initialValue: host.flatMap { settings.siteRules[$0] } ?? AppRuleMode.normal.rawValue)
    }

    var body: some View {
        let trimmed = hostname.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let normalized = trimmed.hasPrefix("www.") ? String(trimmed.dropFirst(4)) : trimmed
        let validHost = !normalized.hasPrefix("www.") && normalized.utf8.count <= 253 && normalized.range(
            of: #"^(?:[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\.)*[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?$"#,
            options: .regularExpression) != nil
        let duplicate = normalized != host && settings.siteRules[normalized] != nil
        var available = AppRuleMode.allCases + settings.customModes.compactMap { AppRuleMode(rawValue: $0.engineMode) }
        // Luật dịch sang ngôn ngữ khác Anh/Trung chỉ đặt được qua API; vẫn phải hiện và giữ được khi sửa.
        if let saved = host.flatMap({ settings.siteRules[$0] }).flatMap(AppRuleMode.init(rawValue:)), saved.translationCode != nil,
           !available.contains(saved) { available.append(saved) }
        return SettingsEditSheet(title: host == nil ? "Thêm luật website" : "Sửa luật website",
                                 valid: validHost && !duplicate && available.contains { $0.rawValue == mode }) {
            TextField("Tên miền", text: $hostname, prompt: Text("vd. example.com"))
            Text(duplicate ? "Tên miền này đã có luật." : "Chỉ tên miền, không có https:// hay đường dẫn. Tự bỏ tiền tố www.")
                .font(.footnote).foregroundStyle(duplicate ? Color.red : Color.secondary)
            Picker("Chế độ", selection: $mode) {
                ForEach(available, id: \.rawValue) { item in Text(item.title(customModes: settings.customModes)).tag(item.rawValue) }
            }
        } save: { await save(normalized, mode) }
    }
}

struct VoiceCommandSection: View {
    let settings: AppSettings
    let save: @MainActor (SettingsPatch) async -> Bool
    @State private var editor: CommandEditor?
    @State private var deleting = false

    private struct CommandEditor: Identifiable {
        let index: Int?
        var id: Int { index ?? -1 }
    }

    var body: some View {
        Section("Lệnh thoại tự tạo") {
            Text("Nói cụm từ ở cuối câu để gửi phím hoặc chèn văn bản. Chỉ thêm phím bạn muốn vflow gửi vào ứng dụng đang gõ.")
                .font(.footnote).foregroundStyle(.secondary)
            if !settings.actionsEnabled {
                Text("Hành động bằng giọng đang tắt. Bật ở mục trên để dùng lệnh tự tạo.")
                    .font(.footnote).foregroundStyle(Theme.warningText)
            }
            ForEach(settings.voiceCommands.indices, id: \.self) { index in
                let command = settings.voiceCommands[index]
                HStack {
                    LabeledContent(command.phrase) {
                        switch command.action {
                        case .key(let combo): Text(combo).monospaced()
                        case .text(let text): Text(text).lineLimit(1)
                        }
                    }
                    Button("Sửa…") { editor = CommandEditor(index: index) }
                    Button("Xoá", role: .destructive) {
                        var next = settings.voiceCommands
                        next.remove(at: index)
                        deleting = true
                        Task { _ = await save(.init(voiceCommands: next)); deleting = false }
                    }
                }
            }
            Button("Thêm lệnh…") { editor = CommandEditor(index: nil) }.disabled(settings.voiceCommands.count >= 50)
        }
        .disabled(deleting)
        .sheet(item: $editor) { item in
            SettingsVoiceCommandEditor(command: item.index.map { settings.voiceCommands[$0] },
                                       others: settings.voiceCommands.enumerated().compactMap { $0.offset == item.index ? nil : $0.element }) { command in
                var next = settings.voiceCommands
                if let index = item.index { next[index] = command } else { next.append(command) }
                return await save(.init(voiceCommands: next))
            }
        }
    }
}

private struct SettingsVoiceCommandEditor: View {
    let others: [VoiceCommand]
    let save: @MainActor (VoiceCommand) async -> Bool
    @State private var phrase: String
    @State private var sendsKey: Bool
    @State private var combo: String
    @State private var text: String

    init(command: VoiceCommand?, others: [VoiceCommand], save: @escaping @MainActor (VoiceCommand) async -> Bool) {
        self.others = others; self.save = save
        _phrase = State(initialValue: command?.phrase ?? "")
        switch command?.action {
        case .key(let combo): _sendsKey = State(initialValue: true); _combo = State(initialValue: combo); _text = State(initialValue: "")
        case .text(let text): _sendsKey = State(initialValue: false); _combo = State(initialValue: ""); _text = State(initialValue: text)
        case nil: _sendsKey = State(initialValue: true); _combo = State(initialValue: ""); _text = State(initialValue: "")
        }
    }

    var body: some View {
        let words = phrase.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalized = Self.match(words)
        let duplicate = others.contains { Self.match($0.phrase) == normalized }
        let wordCount = words.split { !$0.isLetter && !$0.isNumber }.count
        let keyCombo = combo.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let valid = (2...60).contains(words.utf16.count) && wordCount >= 2 && !duplicate
            && (sendsKey ? Self.validCombo(keyCombo) : (1...5000).contains(text.utf16.count))
        return SettingsEditSheet(title: "Lệnh thoại", valid: valid) {
            TextField("Cụm từ (2–60 ký tự, ít nhất hai từ)", text: $phrase)
            if duplicate { Text("Cụm từ này đã có lệnh.").font(.footnote).foregroundStyle(Color.red) }
            Picker("Hành động", selection: $sendsKey) {
                Text("Gửi phím").tag(true)
                Text("Chèn chữ").tag(false)
            }
            if sendsKey {
                TextField("Tổ hợp phím", text: $combo, prompt: Text("cmd+shift+k"))
                Text("Phím bổ trợ: cmd, ctrl, alt, shift. Ví dụ: cmd+shift+k, ctrl+enter, escape.")
                    .font(.footnote).foregroundStyle(.secondary)
            } else {
                Text("Văn bản chèn (tối đa 5.000 ký tự)").font(.subheadline)
                TextEditor(text: $text).frame(minHeight: 100).accessibilityLabel("Văn bản chèn")
            }
        } save: { await save(.init(phrase: words, action: sendsKey ? .key(combo: keyCombo) : .text(text))) }
    }

    private static func match(_ phrase: String) -> String {
        phrase.precomposedStringWithCanonicalMapping.split(whereSeparator: \.isWhitespace).joined(separator: " ").lowercased()
    }

    private static func validCombo(_ combo: String) -> Bool {
        let parts = combo.split(separator: "+", omittingEmptySubsequences: false)
        guard let key = parts.last, combo.count <= 30 else { return false }
        let modifiers = parts.dropLast()
        guard Set(modifiers).count == modifiers.count, modifiers.allSatisfy({ ["cmd", "ctrl", "alt", "shift"].contains($0) }) else { return false }
        if ["enter", "tab", "space", "escape", "backspace", "delete", "home", "end", "pageup", "pagedown", "left", "right", "up", "down"].contains(key) { return true }
        return !modifiers.isEmpty && key.range(of: #"^(?:[a-z0-9]|f(?:[1-9]|1[0-9]|20))$"#, options: .regularExpression) != nil
    }
}

struct SettingsFileTagSection: View {
    let settings: AppSettings
    let save: @MainActor (SettingsPatch) async -> Bool
    @State private var saving = false

    var body: some View {
        Section("Gắn thẻ tệp khi nói") {
            Toggle("Đổi tên tệp được nhận ra thành @đường/dẫn", isOn: Binding(get: { settings.fileTags }, set: { value in
                apply(.init(fileTags: value))
            }))
            Text("Chỉ trong terminal, trình soạn mã và công cụ AI; chỉ khi tìm được duy nhất một tệp trong các thư mục này.")
                .font(.footnote).foregroundStyle(.secondary)
            ForEach(settings.fileTagRoots, id: \.self) { path in
                HStack {
                    Text(path).lineLimit(1).truncationMode(.middle).help(path)
                    Spacer()
                    Button("Bỏ thư mục", role: .destructive) {
                        apply(.init(fileTagRoots: settings.fileTagRoots.filter { $0 != path }))
                    }
                }
            }
            Button("Thêm thư mục…") {
                let window = NSOpenPanel()
                window.canChooseDirectories = true; window.canChooseFiles = false
                window.allowsMultipleSelection = false
                guard window.runModal() == .OK, let path = window.url?.standardizedFileURL.path,
                      !settings.fileTagRoots.contains(path) else { return }
                apply(.init(fileTagRoots: settings.fileTagRoots + [path]))
            }
            .disabled(settings.fileTagRoots.count >= 10)
        }
        .disabled(saving)
    }

    private func apply(_ patch: SettingsPatch) {
        saving = true
        Task { _ = await save(patch); saving = false }
    }
}

private struct SettingsEditSheet<Fields: View>: View {
    let title: String
    let valid: Bool
    @ViewBuilder let fields: () -> Fields
    let save: @MainActor () async -> Bool
    @Environment(\.dismiss) private var dismiss
    @State private var busy = false
    @State private var failed = false

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.md) {
            Text(title).font(.headline)
            fields().disabled(busy)
            if failed { Text("Chưa lưu được. Hãy xem lỗi từ engine trong Cài đặt.").font(.footnote).foregroundStyle(Color.red) }
            HStack {
                Button("Huỷ", role: .cancel) { dismiss() }.disabled(busy)
                Spacer()
                if busy { ProgressView().controlSize(.small) }
                Button("Lưu") {
                    busy = true; failed = false
                    Task {
                        let saved = await save()
                        busy = false
                        if saved { dismiss() } else { failed = true }
                    }
                }
                .keyboardShortcut(.defaultAction).buttonStyle(.borderedProminent).disabled(!valid || busy)
            }
        }
        .padding(Theme.Spacing.lg)
        .frame(width: 500)
        .interactiveDismissDisabled(busy)
    }
}
