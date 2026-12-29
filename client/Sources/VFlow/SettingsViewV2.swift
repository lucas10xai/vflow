import AppKit
import SwiftUI
import VFlowCore

/// Mục "Giọng nói": phím tắt (giữ để nói, Command Mode, chèn lại câu), dấu câu bằng giọng, nói nhỏ, xem
/// chữ chạy trực tiếp, ký hiệu theo ngữ cảnh, tự dừng khi im lặng, giọng điệu (Gọn/Thư), nhấn Enter bằng
/// giọng. `GET/PUT /v1/settings` — hiệu lực ngay. (Gộp từ "Phím tắt" + "Giọng nói" cũ.)
struct VoiceSettingsTab: View {
    let model: StatusModel
    let controller: AppController

    @State private var loaded = false
    @State private var loadError: ClientError?
    @State private var voicePunctuation = true
    @State private var whisperMode = false
    @State private var livePreview = true
    @State private var tone: Tone = .neutral
    @State private var cloudLlm = true
    @State private var contextSymbols = true
    @State private var actionsEnabled = true
    @State private var sttLanguage: SpeechLanguage = .vietnamese
    @State private var supportedLanguages: [String]? = nil
    @State private var autoDetect: Bool? = nil
    @State private var holdKey: HoldModifierKey = .leftOption
    @State private var commandKey = HotkeyKeyConfig.defaultConfig.commandKey
    @State private var reinsertPreset: ReinsertChordPreset = .optionCommandV
    @State private var screenshotEnabled = true
    @State private var screenshotPreset: ScreenshotChordPreset = .controlCommandA
    @State private var screenshotRepeatPreset: ScreenshotRepeatChordPreset = .controlCommandR
    @State private var shotHistoryEnabled = false
    @State private var shotHistoryDays = 7
    @State private var shotHistoryMaxMB = 500
    @State private var shotHistoryBytes = 0
    @State private var confirmClearShotHistory = false
    @State private var saveError: String?
    @State private var settings: AppSettings?
    @State private var drawEnabled = true
    @State private var recordEnabled = true
    @State private var readEnabled = true
    @State private var drawChord = HotkeyChord.talkDrawDefault
    @State private var recordChord = HotkeyChord.screenRecordDefault
    @State private var readChord = HotkeyChord.readAloudDefault
    @State private var noteEnabled = true
    @State private var noteChord = HotkeyChord.quickNoteDefault
    @AppStorage("quickTranslateEnabled") private var quickTranslate = true
    @AppStorage("screenshotThumbnailEnabled") private var screenshotThumbnail = true

    var body: some View {
        Form {
            if model.engineReady && !model.engineBlocked {
                ModelPickerSection(controller: controller) { Task { await load() } }
            }
            hotkeySections
            body_
        }
        .formStyle(.grouped)
        .task { loadHotkeys() }
        .task(id: model.engineReady) {
            guard model.engineReady, !loaded else { return }
            await load()
        }
        .onReceive(NotificationCenter.default.publisher(for: .vflowSettingsChanged, object: controller)) { _ in
            settings = controller.cachedSettings
            cloudLlm = controller.cachedSettings.cloudLlm
        }
    }

    @ViewBuilder private var body_: some View {
        if model.engineBlocked {
            Section { Text(model.engineSummary).foregroundStyle(Color.red) }
        } else if !model.engineReady {
            Section { Text("Đang chờ engine khởi động…").foregroundStyle(.secondary) }
        } else if let e = loadError {
            Section {
                Text(ErrorText.message(e)).foregroundStyle(Color.red)
                Button("Thử lại") { Task { await load() } }
            }
        } else if !loaded {
            Section { Text("Đang tải…").foregroundStyle(.secondary) }
        } else {
            form
        }
    }

    @ViewBuilder private var form: some View {
        Section("Ngôn ngữ khi nói") {
            Picker("Ngôn ngữ khi nói", selection: $sttLanguage) {
                ForEach(SpeechLanguage.allCases, id: \.self) { language in
                    Text(language.title).tag(language).disabled(!languageEnabled(language))
                }
            }
            .onChange(of: sttLanguage) { _, value in Task { await save(.init(sttLanguage: value)) } }
            if let reason = disabledLanguageReason {
                Text(reason).font(.footnote).foregroundStyle(Theme.warningText)
                Button("Mở màn hình chọn model…") { controller.openModelManagement() }
                    .font(.footnote)
            }
            if DictionaryEffectivenessCaveat.appliesTo(modelID: controller.selectedModelID) {
                Text(DictionaryEffectivenessCaveat.text)
                    .font(.footnote).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
        Section("Lệnh dấu câu bằng giọng") {
            Toggle("Ra lệnh dấu câu bằng giọng", isOn: $voicePunctuation)
                .onChange(of: voicePunctuation) { _, v in Task { await save(.init(voicePunctuation: v)) } }
            VStack(alignment: .leading, spacing: 4) {
                Text("Ví dụ: nói \u{201C}xuống dòng\u{201D} để xuống dòng, \u{201C}dấu phẩy\u{201D} để chèn dấu phẩy.")
                    .font(.footnote).foregroundStyle(.secondary)
                Text("Chỉ các cụm ≥ 2 từ mới kích hoạt — lời nói thường như \u{201C}chấm điểm\u{201D}, \u{201C}câu hỏi\u{201D} không bị nhầm.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            .fixedSize(horizontal: false, vertical: true)
        }
        Section("Nói nhỏ") {
            Toggle("Chế độ nói nhỏ", isOn: $whisperMode)
                .onChange(of: whisperMode) { _, v in Task { await save(.init(whisperMode: v)) } }
            Text("Tự khuếch đại âm lượng hoàn toàn trong máy trước khi nhận dạng — dùng khi cần nói rất nhỏ (họp, nơi công cộng).")
                .font(.footnote).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        Section("Xem chữ chạy trực tiếp") {
            Toggle("Hiện chữ đang nghe lúc nói", isOn: $livePreview)
                .onChange(of: livePreview) { _, v in Task { await save(.init(livePreview: v)) } }
            Text("Chữ mờ hiện tạm trên HUD trong lúc đang ghi âm — KHÔNG dán vào ô đang gõ; kết quả cuối vẫn là bản dịch đầy đủ sau khi nhả phím.")
                .font(.footnote).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        Section("Ký hiệu theo ngữ cảnh") {
            Toggle("Hiểu ký hiệu theo ngữ cảnh", isOn: $contextSymbols)
                .onChange(of: contextSymbols) { _, v in Task { await save(.init(contextSymbols: v)) } }
            Text("Ví dụ: \u{201C}gạch chéo\u{201D} ⇒ \u{201C}/\u{201D}, \u{201C}a còng\u{201D} ⇒ \u{201C}@\u{201D} — CHỈ có hiệu lực trong app lập trình/terminal/AI (vd. VS Code, Terminal, Claude) và Slack/Discord/Teams. Ở các app khác (soạn email, ghi chú…), vẫn ra đúng chữ bình thường (\u{201C}gạch chéo\u{201D}, \u{201C}a còng\u{201D}).")
                .font(.footnote).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        Section("Tự dừng khi im lặng") {
            SilenceStopSection(model: model, controller: controller)
        }
        if let settings {
            SettingsSmartTextSection(settings: settings) { patch in await save(patch) }
            Section("Định dạng số") {
                Toggle("Đổi số nói thành chữ số", isOn: Binding(get: { settings.numberFormat }, set: { value in
                    Task { await save(.init(numberFormat: value)) }
                }))
                Text("Ví dụ: “hai mươi ba” → “23”. Giữ nguyên khi cách nói còn nhập nhằng.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
        }
        Section("Giọng điệu") {
            Picker("Giọng điệu", selection: $tone) {
                ForEach(Tone.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            .labelsHidden()
            .disabled(!cloudLlm && settings?.llmProvider != .local)
            .onChange(of: tone) { _, v in
                if v != settings?.tone { Task { await save(.init(tone: v)) } }
            }
            if settings?.llmProvider == .local || cloudLlm {
                Text("Chỉ áp dụng cho Gọn và Thư; không đổi Thường, Làm sạch và Lập trình.")
                    .font(.footnote).foregroundStyle(.secondary)
            } else {
                Text("Đám mây đang tắt. Chọn LLM trong máy hoặc bật 9Router ở Cài đặt › Nâng cao để dùng giọng điệu.")
                    .font(.footnote).foregroundStyle(Theme.warningText)
            }
        }
        Section("Hành động bằng giọng") {
            Toggle("Cho phép hành động bằng giọng", isOn: $actionsEnabled)
                .onChange(of: actionsEnabled) { _, v in
                    if v != settings?.actionsEnabled { Task { await save(.init(actionsEnabled: v)) } }
                }
            Text("Nói \u{201C}nhấn enter\u{201D} ở cuối câu để tự động gửi phím Return sau khi dán.")
                .font(.footnote).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        if let settings {
            VoiceCommandSection(settings: settings) { patch in await save(patch) }
        }
        if let saveError {
            Section { Text(saveError).foregroundStyle(Color.red) }
        }
    }

    private func load() async {
        switch await controller.fetchSettings() {
        case .success(let s): apply(s); loadError = nil
        case .failure(let e): loadError = e
        }
        loaded = true
    }

    private func apply(_ s: AppSettings) {
        settings = s
        voicePunctuation = s.voicePunctuation
        whisperMode = s.whisperMode
        livePreview = s.livePreview
        tone = s.tone
        cloudLlm = s.cloudLlm
        contextSymbols = s.contextSymbols
        actionsEnabled = s.actionsEnabled
        sttLanguage = s.sttLanguage
        supportedLanguages = controller.engineLanguages
        autoDetect = controller.engineAutoDetect
    }

    private func languageEnabled(_ language: SpeechLanguage) -> Bool {
        SpeechLanguageAvailability.isEnabled(language, supportedLanguages: supportedLanguages, autoDetect: autoDetect)
    }

    private var disabledLanguageReason: String? {
        SpeechLanguageAvailability.disabledReason(.english, supportedLanguages: supportedLanguages, autoDetect: autoDetect)
            ?? SpeechLanguageAvailability.disabledReason(.automatic, supportedLanguages: supportedLanguages, autoDetect: autoDetect)
    }

    @discardableResult private func save(_ patch: SettingsPatch) async -> Bool {
        switch await controller.applySettingsPatch(patch) {
        case .success(let s): apply(s); saveError = nil; return true
        case .failure(let e): saveError = ErrorText.message(e); return false
        }
    }

    // MARK: phím tắt (gộp từ mục "Phím tắt" cũ) — áp dụng NGAY cho lần ghi kế tiếp, lưu qua
    // `AppController.hotkeyConfig`/`reinsertChord` (UserDefaults, cô lập theo `VFLOW_HOME`).

    private func loadHotkeys() {
        let cfg = controller.hotkeyConfig
        holdKey = cfg.holdKey
        commandKey = cfg.commandKey
        reinsertPreset = ReinsertChordPreset.matching(controller.reinsertChord) ?? .optionCommandV
        screenshotEnabled = controller.screenshotEnabled
        screenshotPreset = ScreenshotChordPreset.matching(controller.screenshotChord) ?? ScreenshotChordPreset.defaultPreset
        screenshotRepeatPreset = ScreenshotRepeatChordPreset.matching(controller.screenshotRepeatChord) ?? ScreenshotRepeatChordPreset.defaultPreset
        shotHistoryEnabled = controller.screenshotHistoryEnabled
        shotHistoryDays = controller.screenshotHistoryDays
        shotHistoryMaxMB = controller.screenshotHistoryMaxMB
        shotHistoryBytes = controller.screenshotHistoryBytes
        drawEnabled = controller.talkDrawEnabled
        recordEnabled = controller.screenRecordEnabled
        readEnabled = controller.readAloudEnabled
        drawChord = controller.talkDrawChord
        recordChord = controller.screenRecordChord
        readChord = controller.readAloudChord
        noteEnabled = controller.quickNoteEnabled
        noteChord = controller.quickNoteChord
    }

    private var hotkeyConflicts: [[String]] {
        var bindings: [(String, HotkeyChord?)] = [
            ("Chèn lại câu", reinsertPreset.chord),
            ("Chụp màn hình", screenshotEnabled ? screenshotPreset.chord : nil),
            ("Chụp lại vùng", screenshotEnabled ? screenshotRepeatPreset.chord : nil),
            ("Vẽ và nói", drawEnabled ? drawChord : nil),
            ("Quay màn hình", recordEnabled ? recordChord : nil),
            ("Đọc to", readEnabled ? readChord : nil),
            ("Ghi nhanh", noteEnabled ? noteChord : nil),
            ("Thoát ứng dụng", HotkeyChord(command: true, keyCode: 12)),
            ("Đóng cửa sổ", HotkeyChord(command: true, keyCode: 13)),
            ("Sao chép", HotkeyChord(command: true, keyCode: 8))
        ]
        for tab in MainTab.allCases {
            if let digit = SettingsHotkeys.keys.first(where: { $0.label == String(tab.shortcutKey) }) {
                bindings.append(("Mở \(tab.title)", HotkeyChord(command: true, keyCode: digit.code)))
            }
        }
        return SettingsHotkeys.conflicts(bindings)
    }

    private func saveHotkeys() {
        controller.hotkeyConfig = HotkeyKeyConfig(holdKey: holdKey, commandKey: commandKey)
    }

    @ViewBuilder private var hotkeySections: some View {
        Section("Giữ để nói") {
            Picker("Phím giữ để nói", selection: $holdKey) {
                ForEach(HoldModifierKey.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            .onChange(of: holdKey) { _, _ in saveHotkeys() }
            Text("Giữ phím này, nói, nhả để chèn — đúp phím này để ghi hands-free.")
                .font(.footnote).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        Section("Command Mode (sửa/soạn văn bản bằng lời)") {
            Picker("Phím thứ hai (cùng phím giữ để nói)", selection: $commandKey) {
                ForEach(HoldModifierKey.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            .onChange(of: commandKey) { _, _ in saveHotkeys() }
            Text("Giữ phím giữ-để-nói rồi bấm thêm phím này trong 400 ms đầu.")
                .font(.footnote).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        Section("Dịch một lần") {
            Toggle("Dịch câu đang nói bằng phím", isOn: $quickTranslate)
            LabeledContent("Giữ phím nói, chạm ⇧ trái",
                           value: TranslationTarget.title(for: TranslationTarget.preferredKey(controller.cachedSettings.translateTarget)))
            LabeledContent("Giữ phím nói, chạm ⌃ trái",
                           value: HotkeyKeyConfig(holdKey: holdKey, commandKey: commandKey).controlTranslates
                               ? TranslationTarget.chinese.title : "Không dùng được: ⌃ trái đang có việc khác")
            Text("Chạm trong 400 ms đầu. Chạm nhầm thì chạm phím kia để đổi. Không đổi chế độ mặc định của bạn.")
                .font(.footnote).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        if let warning = HotkeyConfigValidation.conflictMessage(HotkeyKeyConfig(holdKey: holdKey, commandKey: commandKey)) {
            Section { Text(warning).foregroundStyle(Color.red).font(.footnote).fixedSize(horizontal: false, vertical: true) }
        }
        Section("Chèn lại câu vừa rồi") {
            Picker("Tổ hợp phím", selection: $reinsertPreset) {
                ForEach(ReinsertChordPreset.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            .onChange(of: reinsertPreset) { _, v in controller.reinsertChord = v.chord }
        }
        Section("Chụp màn hình") {
            Toggle("Bật phím tắt chụp màn hình", isOn: $screenshotEnabled)
                .onChange(of: screenshotEnabled) { _, v in controller.screenshotEnabled = v }
            Picker("Tổ hợp phím", selection: $screenshotPreset) {
                ForEach(ScreenshotChordPreset.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            .disabled(!screenshotEnabled)
            .onChange(of: screenshotPreset) { _, v in controller.screenshotChord = v.chord }
            Picker("Chụp lại vùng vừa chụp", selection: $screenshotRepeatPreset) {
                ForEach(ScreenshotRepeatChordPreset.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            .disabled(!screenshotEnabled)
            .onChange(of: screenshotRepeatPreset) { _, v in controller.screenshotRepeatChord = v.chord }
            Toggle("Hiện ảnh thu nhỏ sau khi chụp", isOn: $screenshotThumbnail)
            Button("Chụp ngay") { controller.startScreenshot(afterDelay: 0.5) }
            Text("Kéo để chọn vùng, bấm để chọn cả cửa sổ, rồi vẽ chú thích (khung, mũi tên, số bước, bút dạ, chữ, làm mờ, che kín…) và Sao chép, Lưu hoặc Ghim lên màn hình. Cần quyền Ghi màn hình; ảnh chỉ nằm trong máy. Chụp cuộn cần thêm quyền Trợ năng. Dịch chỉ xử lý chữ đã nhận dạng khi bạn bấm nút.")
                .font(.footnote).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        Section("Phím tắt công cụ") {
            SettingsHotkeyChordRow(title: "Bật phím tắt Vẽ và nói", enabled: Binding(get: { drawEnabled }, set: {
                drawEnabled = $0; controller.talkDrawEnabled = $0
            }), chord: Binding(get: { drawChord }, set: { drawChord = $0; controller.talkDrawChord = $0 }))
            SettingsHotkeyChordRow(title: "Bật phím tắt Quay màn hình", enabled: Binding(get: { recordEnabled }, set: {
                recordEnabled = $0; controller.screenRecordEnabled = $0
            }), chord: Binding(get: { recordChord }, set: { recordChord = $0; controller.screenRecordChord = $0 }))
            SettingsHotkeyChordRow(title: "Bật phím tắt Đọc to", enabled: Binding(get: { readEnabled }, set: {
                readEnabled = $0; controller.readAloudEnabled = $0
            }), chord: Binding(get: { readChord }, set: { readChord = $0; controller.readAloudChord = $0 }))
            SettingsHotkeyChordRow(title: "Bật phím tắt Ghi nhanh vào Obsidian", enabled: Binding(get: { noteEnabled }, set: {
                noteEnabled = $0; controller.quickNoteEnabled = $0
            }), chord: Binding(get: { noteChord }, set: { noteChord = $0; controller.quickNoteChord = $0 }))
            let conflicts = hotkeyConflicts
            ForEach(conflicts.indices, id: \.self) { index in
                Text("Trùng tổ hợp: \(conflicts[index].joined(separator: " · ")). Hãy chọn phím khác.")
                    .font(.footnote).foregroundStyle(Color.red)
            }
        }
        Section("Lịch sử ảnh chụp") {
            Toggle("Lưu ảnh chụp vào thư mục riêng", isOn: $shotHistoryEnabled)
                .onChange(of: shotHistoryEnabled) { _, v in controller.screenshotHistoryEnabled = v }
            Stepper("Giữ tối đa \(shotHistoryDays) ngày", value: $shotHistoryDays, in: 1...365)
                .onChange(of: shotHistoryDays) { _, v in controller.screenshotHistoryDays = v }
            Stepper("Tối đa \(shotHistoryMaxMB) MB", value: $shotHistoryMaxMB, in: 10...5000, step: 50)
                .onChange(of: shotHistoryMaxMB) { _, v in controller.screenshotHistoryMaxMB = v }
            Text("Đang dùng \(ByteCountFormatter.string(fromByteCount: Int64(shotHistoryBytes), countStyle: .file)). Tắt mặc định. Ảnh và bản chỉnh sửa riêng nằm trong thư mục dữ liệu (chỉ bạn đọc được); bản chỉnh sửa giữ ảnh gốc, kể cả phần đã che. Tắt lưu sẽ xoá bản chỉnh sửa, còn PNG tự xoá theo hạn và dung lượng.")
                .font(.footnote).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Button("Mở thư mục") { controller.openScreenshotHistoryFolder() }
            Button("Xoá toàn bộ ảnh chụp đã lưu…", role: .destructive) { confirmClearShotHistory = true }
                .alert("Xoá toàn bộ ảnh chụp đã lưu?", isPresented: $confirmClearShotHistory) {
                    Button("Xoá", role: .destructive) {
                        controller.clearScreenshotHistory()
                        shotHistoryBytes = controller.screenshotHistoryBytes
                    }
                    Button("Huỷ", role: .cancel) {}
                } message: { Text("Không thể hoàn tác.") }
        }
        Section {
            Button("Đặt lại phím tắt về mặc định") {
                controller.resetHotkeysToDefault()
                loadHotkeys()
            }
        }
    }
}

/// Mục "Ứng dụng" (V2): trình sửa `app_rules` — bundle id → chế độ, ghi đè `auto` cho từng ứng dụng.
struct AppsSettingsTab: View {
    let model: StatusModel
    let controller: AppController

    @State private var loaded = false
    @State private var loadError: ClientError?
    @State private var rules: [AppRule] = []
    @State private var settings: AppSettings?
    @State private var saveError: String?
    @State private var addError: String?
    @State private var showRunningAppsMenu = false

    var body: some View {
        Form {
            body_
        }
        .formStyle(.grouped)
        .task(id: model.engineReady) {
            guard model.engineReady, !loaded else { return }
            await load()
        }
        .onReceive(NotificationCenter.default.publisher(for: .vflowSettingsChanged, object: controller)) { _ in
            settings = controller.cachedSettings
            rules = controller.cachedSettings.appRules
        }
    }

    @ViewBuilder private var body_: some View {
        if model.engineBlocked {
            Section { Text(model.engineSummary).foregroundStyle(Color.red) }
        } else if !model.engineReady {
            Section { Text("Đang chờ engine khởi động…").foregroundStyle(.secondary) }
        } else if let e = loadError {
            Section {
                Text(ErrorText.message(e)).foregroundStyle(Color.red)
                Button("Thử lại") { Task { await load() } }
            }
        } else if !loaded {
            Section { Text("Đang tải…").foregroundStyle(.secondary) }
        } else {
            form
        }
    }

    @ViewBuilder private var form: some View {
        Section("Luật theo ứng dụng") {
            Text("Ghi đè chế độ \u{201C}Tự động\u{201D} cho từng ứng dụng cụ thể — vd. luôn dùng Lập trình trong một IDE, hoặc Dịch sang tiếng Trung trong app nhắn tin với khách. Chỉ có tác dụng khi chế độ đang chọn là Tự động.")
                .font(.footnote).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if rules.isEmpty {
                Text("Chưa có luật nào.").font(.footnote).foregroundStyle(.secondary)
            } else {
                ForEach(rules) { rule in
                    AppRuleRow(rule: rule, settings: settings ?? controller.cachedSettings,
                              onChangeMode: { mode in Task { await updateMode(rule.bundleId, mode) } },
                              onDelete: { Task { await remove(rule.bundleId) } })
                }
            }
        }
        Section {
            HStack {
                Button("Chọn ứng dụng…") { pickAppFromOpenPanel() }
                Button("Từ ứng dụng đang chạy…") { showRunningAppsMenu = true }
                    .popover(isPresented: $showRunningAppsMenu) { runningAppsPicker }
            }
            if let addError { Text(addError).font(.footnote).foregroundStyle(Color.red) }
        }
        if let settings {
            SettingsAgentAppsSection(settings: settings) { patch in await save(patch) }
            SettingsNoteSection(settings: settings, controller: controller) { patch in await save(patch) }
            ModeRulesSections(settings: settings, controller: controller) { patch in await save(patch) }
            SettingsFileTagSection(settings: settings) { patch in await save(patch) }
        }
        if let saveError {
            Section { Text(saveError).foregroundStyle(Color.red) }
        }
    }

    private var runningAppsPicker: some View {
        let apps = NSWorkspace.shared.runningApplications
            .compactMap { app -> (name: String, bundleId: String)? in
                guard let id = app.bundleIdentifier, let name = app.localizedName,
                      AppRuleValidation.isValidBundleId(id) else { return nil }
                return (name, id)
            }
            .sorted { $0.name < $1.name }
        return List(apps, id: \.bundleId) { app in
            Button(app.name) {
                showRunningAppsMenu = false
                Task { await add(bundleId: app.bundleId) }
            }
            .buttonStyle(.plain)
        }
        .frame(minWidth: 240, minHeight: 200)
    }

    private func pickAppFromOpenPanel() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.application]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        guard panel.runModal() == .OK, let url = panel.url, let bundle = Bundle(url: url),
              let bundleId = bundle.bundleIdentifier else { return }
        Task { await add(bundleId: bundleId) }
    }

    private func add(bundleId: String) async {
        if rules.contains(where: { $0.bundleId == bundleId }) {
            addError = "Ứng dụng này đã có luật."
            return
        }
        if let error = AppRuleValidation.error(bundleId: bundleId, currentCount: rules.count) {
            addError = error
            return
        }
        addError = nil
        await save(.init(appRules: rules + [AppRule(bundleId: bundleId, mode: .normal)]))
    }

    private func updateMode(_ bundleId: String, _ mode: AppRuleMode) async {
        var next = rules
        guard let i = next.firstIndex(where: { $0.bundleId == bundleId }) else { return }
        next[i].mode = mode
        await save(.init(appRules: next))
    }

    private func remove(_ bundleId: String) async {
        await save(.init(appRules: rules.filter { $0.bundleId != bundleId }))
    }

    @discardableResult private func save(_ patch: SettingsPatch) async -> Bool {
        switch await controller.applySettingsPatch(patch) {
        case .success(let s): rules = s.appRules; settings = s; saveError = nil; return true
        case .failure(let e): saveError = ErrorText.message(e); return false
        }
    }

    private func load() async {
        switch await controller.fetchSettings() {
        case .success(let s): rules = s.appRules; settings = s; loadError = nil
        case .failure(let e): loadError = e
        }
        loaded = true
    }
}

private struct AppRuleRow: View {
    let rule: AppRule
    let settings: AppSettings
    let onChangeMode: (AppRuleMode) -> Void
    let onDelete: () -> Void

    private var icon: NSImage? { StatsAppIdentity.icon(bundleId: rule.bundleId) }
    private var name: String { StatsAppIdentity.displayName(bundleId: rule.bundleId) }

    var body: some View {
        HStack(spacing: Theme.Spacing.sm) {
            Group {
                if let icon { Image(nsImage: icon).resizable() } else { Image(systemName: "app.dashed").resizable().foregroundStyle(.secondary) }
            }
            .frame(width: 20, height: 20)
            VStack(alignment: .leading, spacing: 1) {
                Text(name).font(.callout)
                Text(rule.bundleId).font(.caption2).foregroundStyle(.secondary)
            }
            Spacer()
            // Closure `{ onChangeMode($0) }` thay vì `set: onChangeMode` — cùng lý do với `ModeSection`
            // (SettingsView.swift): tránh reabstraction thunk làm swift-frontend 6.3.3 sập lúc IRGen
            // (run lỗi https://github.com/lucas10xai/vflow/actions/runs/40461536988). Đừng "dọn" ngược lại.
            Picker("", selection: Binding(get: { rule.mode }, set: { onChangeMode($0) })) {
                ForEach(AppRuleMode.allCases + settings.customModes.compactMap { AppRuleMode(rawValue: $0.engineMode) }, id: \.self) { mode in
                    Text(mode.title(customModes: settings.customModes)).tag(mode)
                }
                if rule.mode.rawValue.hasPrefix("custom:"), !settings.customModes.contains(where: { $0.engineMode == rule.mode.rawValue }) {
                    Text("Chế độ đã mất").tag(rule.mode)
                }
                if rule.mode.translationCode != nil, !AppRuleMode.allCases.contains(rule.mode) {
                    Text(rule.mode.title(customModes: [])).tag(rule.mode)
                }
            }
            .labelsHidden()
            .frame(width: 190)
            if rule.mode.sendsTextToCloud {
                let privacy = ModeCloudLabel.text(usesLlm: true, provider: settings.llmProvider, cloudLlm: settings.cloudLlm)
                Label(privacy, systemImage: privacy == ModeCloudLabel.cloud ? "cloud" : "lock.fill")
                    .font(.caption2).foregroundStyle(.secondary)
            }
            Button(action: onDelete) { Image(systemName: "trash") }
                .buttonStyle(.plain).accessibilityLabel("Xoá luật \(name)")
        }
    }
}

/// Mục "Dữ liệu & Riêng tư": lịch sử (lưu/xoá), riêng tư, thống kê, lưu âm thanh để nghe lại, xuất/nhập,
/// chẩn đoán. (Gộp từ "Lịch sử & riêng tư" + "Dữ liệu" cũ.)
struct DataSettingsTab: View {
    let model: StatusModel
    let controller: AppController

    @State private var loaded = false
    @State private var loadError: ClientError?
    @State private var statsEnabled = true
    @State private var learnFromEdits = true
    @State private var includeHistoryOnExport = false
    @State private var saveError: String?
    @State private var confirmClearStats = false
    @State private var clearStatsError: String?
    @State private var exportError: String?
    @State private var importError: String?
    @State private var importResultText: String?
    @State private var diagnosticsCopiedAt: Date?
    @State private var diagnosticsError: String?
    @State private var confirmClearHistory = false
    @State private var clearHistoryError: String?
    // Lưu âm thanh để nghe lại (V3)
    /// Cùng khoá/kho với `AppController.historyEnabled` (công tắc "Lưu lịch sử" ngay trong mục này).
    @AppStorage("historyEnabled", store: VFlowDefaults.resolve()) private var historyEnabled = true
    @AppStorage("learnInPlace") private var learnInPlace = false
    @State private var audioHistory = false
    @State private var audioMb = 200
    @State private var audioDays = 7
    /// Giá trị engine đang giữ (để không gửi lại giới hạn y hệt sau khi nhận phản hồi).
    @State private var serverAudioMb = 200
    @State private var serverAudioDays = 7
    @State private var audioSummary: AudioHistorySummary?
    @State private var audioSummaryError: String?
    @State private var confirmEnableAudio = false
    @State private var confirmDeleteAudio = false
    @State private var audioError: String?
    @State private var audioNotice: String?
    @State private var audioLimitTask: Task<Void, Never>?
    @State private var audioExporting = false

    /// Lịch sử + Riêng tư (gộp từ mục "Lịch sử & riêng tư" cũ) — không cần engine nên luôn hiện.
    @ViewBuilder private var historySections: some View {
        Section("Lịch sử") {
            Toggle("Lưu lịch sử", isOn: Binding(
                get: { historyEnabled },
                set: { controller.historyEnabled = $0; historyEnabled = $0 }))
            Text("Tắt: không ghi mục mới, không xoá lịch sử đã có. Lịch sử chỉ lưu văn bản; lưu giọng nói để nghe lại là tuỳ chọn riêng (tắt mặc định) ở mục \u{201C}Lưu âm thanh để nghe lại\u{201D} bên dưới.")
                .font(.footnote).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Button("Xoá toàn bộ lịch sử…", role: .destructive) { confirmClearHistory = true }
            if let e = clearHistoryError {
                Text(e).font(.footnote).foregroundStyle(Color.red)
            }
        }
        Section("Riêng tư") {
            Label("Âm thanh không rời máy này. Mặc định vflow không lưu âm thanh; chỉ khi bạn bật \u{201C}Lưu âm thanh để nghe lại\u{201D} thì giọng nói mới được lưu trên máy (~/.vflow/audio).", systemImage: "waveform.badge.exclamationmark")
                .font(.footnote)
                .fixedSize(horizontal: false, vertical: true)
            Label("Khi chọn LLM trong máy, chữ không rời máy; khi cho phép LLM từ xa, chỉ gửi chữ tới máy chủ đã cấu hình. Xem Cài đặt › Nâng cao.", systemImage: "text.bubble")
                .font(.footnote)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    var body: some View {
        Form {
            historySections
            body_
        }
        .formStyle(.grouped)
        .task(id: model.engineReady) {
            guard model.engineReady, !loaded else { return }
            await load()
        }
        .alert("Xoá toàn bộ thống kê?", isPresented: $confirmClearStats) {
            Button("Xoá", role: .destructive) { Task { await clearStats() } }
            Button("Huỷ", role: .cancel) {}
        } message: {
            Text("Không thể hoàn tác — không ảnh hưởng lịch sử, từ điển hay snippets.")
        }
        .onChange(of: historyEnabled) { _, now in
            // Lịch sử vừa TẮT ⇒ tắt luôn lưu âm thanh (không có mục lịch sử nào để gắn bản ghi). Bật lại
            // Lịch sử KHÔNG tự bật lưu âm thanh: `reconcilePatch` không bao giờ trả `true`.
            if let patch = AudioHistoryPolicy.reconcilePatch(historyEnabled: now, engineAudioHistory: audioHistory) {
                audioNotice = "Đã tự tắt lưu âm thanh vì Lịch sử đang tắt."
                Task { await save(patch) }
            }
        }
        .alert("Bật lưu âm thanh để nghe lại?", isPresented: $confirmEnableAudio) {
            Button("Bật lưu âm thanh") { Task { await save(.init(audioHistory: true, audioHistoryMb: audioMb, audioHistoryDays: audioDays)) } }
            Button("Huỷ", role: .cancel) {}
        } message: {
            Text("vflow sẽ lưu giọng nói của từng câu bạn đọc chính tả vào thư mục ~/.vflow/audio trên máy này. Âm thanh không gửi đi đâu. Chỉ lưu khi Lịch sử đang bật.\n\nGiới hạn: tối đa \(audioMb) MB (chỉnh được 50–2000 MB) và giữ \(audioDays) ngày (chỉnh được 1–90 ngày) — vượt thì bản cũ nhất bị xoá trước. Tệp quyền 0600: chỉ tài khoản của bạn đọc được. Bạn xoá được bất cứ lúc nào ở đây hoặc trong tab Lịch sử.")
        }
        .alert("Xoá toàn bộ âm thanh?", isPresented: $confirmDeleteAudio) {
            Button("Xoá", role: .destructive) { Task { await deleteAllAudio() } }
            Button("Huỷ", role: .cancel) {}
        } message: {
            Text("Xoá mọi bản ghi giọng nói đã lưu trong ~/.vflow/audio. Câu chữ trong Lịch sử vẫn còn, chỉ mất nút nghe lại. Không thể hoàn tác.")
        }
        .alert("Xoá toàn bộ lịch sử?", isPresented: $confirmClearHistory) {
            Button("Xoá", role: .destructive) {
                do { try controller.clearHistory() } catch { clearHistoryError = "Không xoá được lịch sử: \(error.localizedDescription)" }
            }
            Button("Huỷ", role: .cancel) {}
        } message: {
            Text("Không thể hoàn tác. Toàn bộ các câu đã đọc chính tả được lưu ở thiết bị này sẽ bị xoá.")
        }
    }

    @ViewBuilder private var body_: some View {
        if model.engineBlocked {
            Section { Text(model.engineSummary).foregroundStyle(Color.red) }
        } else if !model.engineReady {
            Section { Text("Đang chờ engine khởi động…").foregroundStyle(.secondary) }
        } else if let e = loadError {
            Section {
                Text(ErrorText.message(e)).foregroundStyle(Color.red)
                Button("Thử lại") { Task { await load() } }
            }
        } else if !loaded {
            Section { Text("Đang tải…").foregroundStyle(.secondary) }
        } else {
            form
        }
    }

    @ViewBuilder private var form: some View {
        Section("Thống kê") {
            Toggle("Thu thập thống kê (số từ, chuỗi ngày, ứng dụng)", isOn: $statsEnabled)
                .onChange(of: statsEnabled) { _, v in Task { await save(.init(statsEnabled: v)) } }
            Button("Xoá thống kê…", role: .destructive) { confirmClearStats = true }
            if let clearStatsError { Text(clearStatsError).font(.footnote).foregroundStyle(Color.red) }
        }
        Section("Học từ lần sửa") {
            Toggle("Học từ lần sửa (gợi ý từ điển)", isOn: $learnFromEdits)
                .onChange(of: learnFromEdits) { _, v in Task { await save(.init(learnFromEdits: v)) } }
            Toggle("Gợi ý từ điển từ chỉnh sửa tại chỗ", isOn: $learnInPlace)
                .disabled(!learnFromEdits)
            Text("Đọc ô vừa dán qua quyền Trợ năng, bỏ qua ô mật khẩu và yêu cầu engine trong máy gợi ý từ điển từ phần trước/sau; không lưu nội dung ô.")
                .font(.footnote).foregroundStyle(.secondary)
        }
        audioSection
        ImportLibrarySection(controller: controller)
        Section("Xuất/nhập dữ liệu") {
            Toggle("Gồm lịch sử khi xuất", isOn: $includeHistoryOnExport)
            Button("Xuất dữ liệu…") { exportData() }
            if let exportError { Text(exportError).font(.footnote).foregroundStyle(Color.red) }
            Button("Nhập dữ liệu…") { importDataMerge() }
            Button("Nhập và THAY THẾ toàn bộ…") { importDataReplace() }
                .foregroundStyle(Theme.warningText)
            if let importError { Text(importError).font(.footnote).foregroundStyle(Color.red) }
            if let importResultText { Text(importResultText).font(.footnote).foregroundStyle(.secondary) }
        }
        Section("Chẩn đoán") {
            Button("Sao chép chẩn đoán") { copyDiagnostics() }
            Button("Lưu chẩn đoán…") { saveDiagnostics() }
            if let diagnosticsCopiedAt {
                Text("Đã sao chép lúc \(diagnosticsCopiedAt.formatted(date: .omitted, time: .standard)).")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            if let diagnosticsError { Text(diagnosticsError).font(.footnote).foregroundStyle(Color.red) }
        }
        if let saveError {
            Section { Text(saveError).foregroundStyle(Color.red) }
        }
    }

    private func load() async {
        switch await controller.fetchSettings() {
        case .success(let s):
            applySettings(s)
            loadError = nil
            // Lịch sử đang tắt mà engine còn nhớ audio_history=true (vd. tắt Lịch sử khi tab này không mở) ⇒ sửa ngay.
            if let patch = AudioHistoryPolicy.reconcilePatch(historyEnabled: controller.historyEnabled, engineAudioHistory: s.audioHistory) {
                audioNotice = "Đã tự tắt lưu âm thanh vì Lịch sử đang tắt."
                await save(patch)
            }
        case .failure(let e): loadError = e
        }
        loaded = true
        await refreshAudioSummary()
    }

    private func applySettings(_ s: AppSettings) {
        statsEnabled = s.statsEnabled
        learnFromEdits = s.learnFromEdits
        audioHistory = s.audioHistory
        audioMb = s.audioHistoryMb
        audioDays = s.audioHistoryDays
        serverAudioMb = s.audioHistoryMb
        serverAudioDays = s.audioHistoryDays
    }

    private func save(_ patch: SettingsPatch) async {
        switch await controller.applySettingsPatch(patch) {
        case .success(let s):
            applySettings(s)
            saveError = nil
            if patch.audioHistory != nil || patch.audioHistoryMb != nil || patch.audioHistoryDays != nil {
                await refreshAudioSummary()
            }
        case .failure(let e):
            saveError = ErrorText.message(e)
            // Gửi lỗi thì công tắc/giới hạn phải trở về giá trị engine thật, không giữ giá trị người dùng vừa chỉnh.
            audioMb = serverAudioMb
            audioDays = serverAudioDays
        }
    }

    // MARK: lưu âm thanh để nghe lại

    @ViewBuilder private var audioSection: some View {
        let canEnable = AudioHistoryPolicy.canEnable(historyEnabled: historyEnabled)
        let on = AudioHistoryPolicy.effectiveToggle(historyEnabled: historyEnabled, engineAudioHistory: audioHistory)
        Section("Lưu âm thanh để nghe lại") {
            Toggle("Lưu giọng nói của từng câu để nghe lại trong Lịch sử", isOn: Binding(
                get: { on },
                set: { v in
                    audioNotice = nil
                    if v { confirmEnableAudio = true } else { Task { await save(.init(audioHistory: false)) } }
                }))
                .disabled(!canEnable)
            if let reason = AudioHistoryPolicy.disabledReason(historyEnabled: historyEnabled) {
                Text(reason).font(.footnote).foregroundStyle(.secondary)
            }
            Text("Tắt mặc định. Khi bật, giọng nói lưu trong ~/.vflow/audio trên máy này (quyền 0600), không gửi đi đâu.")
                .font(.footnote).foregroundStyle(.secondary)
            if on {
                Stepper(value: $audioMb, in: AudioHistoryValidation.minMb...AudioHistoryValidation.maxMb, step: 50) {
                    Text("Giới hạn dung lượng: \(audioMb) MB")
                }
                .onChange(of: audioMb) { _, _ in scheduleAudioLimitSave() }
                Stepper(value: $audioDays, in: AudioHistoryValidation.minDays...AudioHistoryValidation.maxDays) {
                    Text("Giữ tối đa \(audioDays) ngày")
                }
                .onChange(of: audioDays) { _, _ in scheduleAudioLimitSave() }
            }
            if let s = audioSummary {
                Text(AudioHistoryFormat.usageText(s)).font(.footnote).foregroundStyle(.secondary)
                    .accessibilityLabel("Âm thanh đã lưu: \(AudioHistoryFormat.usageText(s))")
            } else if let audioSummaryError {
                Text(audioSummaryError).font(.footnote).foregroundStyle(Color.red)
            }
            Button("Xoá toàn bộ âm thanh…", role: .destructive) { confirmDeleteAudio = true }
                .disabled((audioSummary?.count ?? 0) == 0)
            Button(audioExporting ? "Đang xuất…" : "Xuất ZIP…") { exportAudioZip() }
                .disabled((audioSummary?.count ?? 0) == 0 || audioExporting)
            if let audioError { Text(audioError).font(.footnote).foregroundStyle(Color.red) }
            if let audioNotice { Text(audioNotice).font(.footnote).foregroundStyle(.secondary) }
        }
    }

    private func refreshAudioSummary() async {
        switch await controller.fetchAudioHistory() {
        case .success(let s):
            audioSummary = s
            audioSummaryError = nil
        case .failure(let e):
            audioSummary = nil
            audioSummaryError = "Không đọc được thông tin âm thanh đã lưu: \(ErrorText.message(e))"
        }
    }

    /// Gom các lần bấm Stepper (mỗi lần bấm đổi 1 đơn vị) thành MỘT lần `PUT /v1/settings` sau 0,6 giây.
    private func scheduleAudioLimitSave() {
        guard audioMb != serverAudioMb || audioDays != serverAudioDays else { return }
        audioLimitTask?.cancel()
        audioLimitTask = Task {
            try? await Task.sleep(nanoseconds: 600_000_000)
            guard !Task.isCancelled else { return }
            if case .failure(let e) = AudioHistoryValidation.validateMb(audioMb) { saveError = e.message; return }
            if case .failure(let e) = AudioHistoryValidation.validateDays(audioDays) { saveError = e.message; return }
            await save(.init(audioHistoryMb: audioMb, audioHistoryDays: audioDays))
        }
    }

    private func deleteAllAudio() async {
        switch await controller.deleteAllAudioHistory() {
        case .success(let n):
            audioError = nil
            audioNotice = "Đã xoá \(n) tệp âm thanh."
        case .failure(let e):
            audioError = "Không xoá được âm thanh: \(ErrorText.message(e))"
        }
        await refreshAudioSummary()
    }

    private func exportAudioZip() {
        if let s = audioSummary, s.bytes > AudioHistoryFormat.maxExportBytes {
            audioError = "Âm thanh đang chiếm \(AudioHistoryFormat.sizeText(bytes: s.bytes)) — quá lớn để xuất một lần (tối đa \(AudioHistoryFormat.sizeText(bytes: AudioHistoryFormat.maxExportBytes))). Giảm giới hạn dung lượng hoặc xoá bớt rồi xuất lại."
            return
        }
        audioExporting = true
        Task {
            defer { audioExporting = false }
            switch await controller.fetchAudioExport() {
            case .failure(let e):
                audioError = "Không xuất được âm thanh: \(ErrorText.message(e))"
            case .success(let data):
                let panel = NSSavePanel()
                panel.allowedContentTypes = [.zip]
                panel.nameFieldStringValue = "vflow-audio.zip"
                guard panel.runModal() == .OK, let url = panel.url else { return }
                do {
                    try AudioExportWriter.write(data, to: url)
                    audioError = nil
                    audioNotice = "Đã lưu \(url.lastPathComponent) (quyền 0600)."
                } catch {
                    audioError = "Không lưu được tệp ZIP: \(error)"
                }
            }
        }
    }

    private func clearStats() async {
        switch await controller.deleteStats() {
        case .success: clearStatsError = nil
        case .failure(let e): clearStatsError = ErrorText.message(e)
        }
    }

    private func exportData() {
        Task {
            switch await controller.fetchExport(includeHistory: includeHistoryOnExport) {
            case .failure(let e): exportError = ErrorText.message(e)
            case .success(let data):
                let panel = NSSavePanel()
                panel.allowedContentTypes = [.json]
                panel.nameFieldStringValue = "vflow-export.json"
                guard panel.runModal() == .OK, let url = panel.url else { return }
                do {
                    try data.write(to: url, options: .atomic)
                    try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
                    exportError = nil
                } catch {
                    exportError = "Không lưu được tệp: \(error.localizedDescription)"
                }
            }
        }
    }

    private func importDataMerge() { pickAndImport(mode: .merge) }
    private func importDataReplace() { pickAndImport(mode: .replace) }

    private func pickAndImport(mode: ImportMode) {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        guard let data = try? Data(contentsOf: url) else {
            importError = "Không đọc được tệp đã chọn"
            return
        }
        Task {
            switch await controller.sendImport(mode: mode, data: data) {
            case .success(let applied):
                importError = nil
                importResultText = "Đã nhập: từ điển \(applied.dictionary), snippets \(applied.snippets), cài đặt \(applied.settings), thống kê \(applied.statsDays) ngày, lịch sử \(applied.history)."
                    + (applied.ignored.isEmpty ? "" : " Bỏ qua: \(applied.ignored.joined(separator: ", ")).")
                await load()
            case .failure(let e):
                importResultText = nil
                importError = ErrorText.message(e)
            }
        }
    }

    private func copyDiagnostics() {
        Task {
            switch await controller.fetchDiagnostics() {
            case .success(let d):
                let pb = NSPasteboard.general
                pb.clearContents()
                pb.setString(d.prettyText, forType: .string)
                diagnosticsCopiedAt = Date()
                diagnosticsError = nil
            case .failure(let e):
                diagnosticsError = ErrorText.message(e)
            }
        }
    }

    private func saveDiagnostics() {
        Task {
            switch await controller.fetchDiagnostics() {
            case .success(let d):
                let panel = NSSavePanel()
                panel.allowedContentTypes = [.json]
                panel.nameFieldStringValue = "vflow-diagnostics.json"
                guard panel.runModal() == .OK, let url = panel.url else { return }
                do {
                    try d.prettyText.write(to: url, atomically: true, encoding: .utf8)
                    try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
                    diagnosticsError = nil
                } catch {
                    diagnosticsError = "Không lưu được tệp: \(error.localizedDescription)"
                }
            case .failure(let e):
                diagnosticsError = ErrorText.message(e)
            }
        }
    }
}
