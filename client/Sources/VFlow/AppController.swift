import AppKit
import ServiceManagement
import VFlowCore

/// Nối các phần: phím nóng ⇒ micro ⇒ engine ⇒ dán ⇒ thanh trạng thái.
@MainActor
final class AppController: NSObject {
    let overlay = OverlayController()
    private let hotkeys = HotkeyMonitor()
    let recorder = AudioRecorder()
    private let pasteboard = SystemPasteboard()
    var machine = HotkeyStateMachine()
    private var retry = RetryBuffer()
    private var retryTarget: RecordingTarget?
    private var cancelled = CancelledRecordingBuffer<CancelledTake>()
    private var cancelExpiry: Task<Void, Never>?
    private var warmTask: Task<Void, Never>?
    private lazy var audioFeedback = RecordingAudioFeedback(output: SystemRecordingAudioOutput(defaults: defaults))
    private let inPlaceCorrections = InPlaceCorrectionObserver()
    lazy var talkDraw = TalkDrawController(app: self)
    lazy var screenRecord = ScreenRecordController(app: self)
    private(set) lazy var studio = StudioController(app: self)
    lazy var meeting = MeetingController(app: self)
    /// Có ⇒ mọi lối vào "Cuộc họp" (thanh bên, menu, phím tắt, URL) chuyển sang module này.
    let meetingModule = OffscreenRender.enabled && OffscreenRender.moduleItem == nil ? nil : LocalModules.makeMeetingModule()
    lazy var readAloud = ReadAloudController(app: self)
    lazy var fileTranscriptions = FileTranscribeQueue(app: self)
    lazy var urlCommandRouter = UrlCommandRouter(app: self)
    lazy var updateChecker = UpdateChecker(app: self)
    private(set) lazy var systemMonitor = SystemMonitor(defaults: defaults)
    private(set) lazy var fileJobs = FileJobs(app: self)
    private(set) lazy var fileWheel = FileWheel(jobs: fileJobs)
    /// Vòng chọn khi kéo tệp, mặc định tắt.
    static let fileWheelKey = "fileWheelEnabled"
    private var supervisor: EngineSupervisor?
    /// Spec engine đã resolve (nếu thành công) — nguồn duy nhất cho cổng thật, tách khỏi
    /// `supervisor` để `resolvedPort()` không bao giờ suy đoán cổng mặc định (xem `EnginePortResolution`).
    private var engineSpec: EngineLaunchSpec?
    private var menu: StatusMenu!
    private var statusWindow: StatusWindowController!
    private var welcomeWindow: WelcomeWindowController!
    private var tickTimer: Timer?
    private var healthTimer: Timer?
    /// Thanh ghi âm chỉ hiện vài dòng cuối, nên chữ chạy trực tiếp chỉ cần nhận dạng đoạn cuối này.
    private static let previewSeconds = 20
    private var previewVoice = VoiceActivityDetector()
    /// Có tiếng nói mới từ lần xem trước gần nhất.
    private var previewHasSpeech = false
    private var hotkeyRetryTimer: Timer?
    private var inflight: Task<Void, Never>?
    private var shuttingDown = false
    private var shownModel: StatusModel?
    private struct RecordingTarget: Sendable {
        let app: String?
        let model: String?
        let site: Task<String?, Never>?
        let screenshotAnnotation: Bool
        /// Chữ quanh con trỏ lúc bắt đầu nói (chỉ đọc khi đã bật).
        let cursor: Task<CursorContext?, Never>?
        /// Câu vừa chèn còn sửa được bằng lời lúc bắt đầu nói.
        let previous: LastInsertion?

        var context: CursorContext? {
            get async {
                let around = await cursor?.value
                guard around != nil || previous != nil else { return nil }
                return CursorContext(before: around?.before, after: around?.after, previous: previous?.text)
            }
        }
    }
    private enum RecordingKind: Sendable { case dictation, command, drawing, note }
    private struct CancelledTake: Sendable {
        let target: RecordingTarget
        let mode: String
        let kind: RecordingKind
        let selection: Task<String?, Never>?
        let audioStartedAt: TimeInterval?
    }
    private var recordingTarget: RecordingTarget?
    private var recordingKind: RecordingKind?
    /// Lượt ghi sắp bắt đầu là ghi nhanh (đặt quanh `startLocked`, đọc trong `beginRecording`).
    private var startingNote = false
    private var lastInsertion: LastInsertion?
    lazy var calibrationSession = CalibrationSession(controller: self)
    private var recordingMode = DictationMode.auto.rawValue
    /// Ngôn ngữ mà chế độ Dịch hoặc luật ứng dụng đã chọn cho lượt này; giữ tới lượt sau vì `finishRecording` xoá đích trước khi gửi.
    private var recordingTranslation: String?
    private var drawingAudioStartedAt: TimeInterval?
    /// Lấy đoạn đang chọn (AX/⌘C) chạy song song với ghi âm lệnh Command Mode (xem `SelectionCapture`).
    private var commandSelectionTask: Task<String?, Never>?
    /// Đã hiện cảnh báo "còn ~20s" cho lần ghi hiện tại chưa (tránh lặp lại mỗi tick).
    private var warnedApproachingLimit = false
    /// Văn bản cuối cùng đã chèn (dictation hoặc Command Mode) — CHỈ TRONG PHIÊN CHẠY (không ghi
    /// đĩa), dùng cho "Chèn lại câu vừa rồi" khi Lưu lịch sử đang TẮT (xem `VFlowCore.LastSpokenText`).
    private var lastSpokenTextMemory: String?
    /// UID micro đã báo "không còn" một lần trong phiên này (tránh báo lặp lại mỗi lần ghi).
    private var warnedMissingMicUIDs: Set<String> = []
    /// Nhắc nhẹ micro đang chờ hiện ngay sau HUD "Đang nghe" (xem `showPendingMicNotice`).
    private var pendingMicNotice: String?
    /// VAD đang chạy CHỈ khi ghi khoá (hands-free) và `silence_stop_seconds` > 0 (xem contract mục 7b).
    private var vad: VoiceActivityDetector?
    /// "Xem chữ chạy trực tiếp" (`POST /v1/partial`) — chỉ tồn tại trong lúc đang ghi dictation
    /// (không phải Command Mode); `nil` khi không áp dụng (xem contract mục cùng tên, bất biến 17).
    private var livePreview: LivePreviewCoordinator?
    private var livePreviewTimer: Timer?
    private var lastVadTickAt: TimeInterval?
    /// Giây đã báo đếm ngược gần nhất (tránh hiện lại cùng một số).
    private var lastAnnouncedVadCountdown: Int?
    /// Cache của `GET/PUT /v1/settings` — dùng để quyết định gửi Enter (xem `EnterAction`); mặc
    /// định khớp `DEFAULT_SETTINGS` của engine cho tới khi đọc được bản thật.
    private(set) var cachedSettings = AppSettings(cloudLlm: true, llmModel: nil, llmTimeoutMs: 8000, actionsEnabled: true) {
        didSet { if !cachedSettings.learnFromEdits { inPlaceCorrections.stop() } }
    }
    private var hasLoadedSettings = false
    var localLlmStatus: LocalLlmStatus?
    let session: URLSession
    private let home = FileManager.default.homeDirectoryForCurrentUser.path
    /// `<VFLOW_HOME>` thật (mặc định `~/.vflow`) — token, lịch sử… Tôn trọng biến môi trường để
    /// thử nghiệm không đụng dữ liệu thật (xem `VFlowHome`).
    let vflowHome = VFlowHome.resolve()
    /// UserDefaults DUY NHẤT của app — `.standard` nếu không có `VFLOW_HOME` (hành vi cũ, app
    /// thật), suite riêng cô lập nếu có (xem `VFlowCore.VFlowDefaults`). TẤT CẢ truy cập
    /// UserDefaults trong lớp AppKit đi qua đây, không gọi `UserDefaults.standard` trực tiếp nơi
    /// khác.
    let defaults = VFlowDefaults.resolve()
    lazy var historyStore = HistoryStore(path: vflowHome + "/history.jsonl")
    private let conflictDetector = ConflictDetector()
    private let runningApps: RunningAppsProvider = WorkspaceRunningApps()

    /// Đường dẫn dữ liệu hiện dùng (hiện ở tab Cài đặt).
    var dataHomePath: String { vflowHome }

    var historyEnabled: Bool {
        get { (defaults.object(forKey: "historyEnabled") as? Bool) ?? true }
        set {
            defaults.set(newValue, forKey: "historyEnabled")
            // Tắt Lịch sử ⇒ engine cũng phải ngừng lưu âm thanh NGAY (không đợi tab Dữ liệu mở): bản ghi
            // âm không còn mục lịch sử nào để gắn vào. Bật lại KHÔNG tự bật (xem `AudioHistoryEnforcer`).
            if !newValue {
                Task { [weak self] in
                    guard let self else { return }
                    _ = await self.audioHistoryEnforcer.historyEnabledChanged(to: false)
                }
            }
        }
    }

    private lazy var audioHistoryEnforcer = AudioHistoryEnforcer(send: { [weak self] patch in
        guard let self else { return .failure(.engineNotRunning) }
        return await self.applySettingsPatch(patch)
    })

    /// Công tắc "Hiện biểu tượng trên thanh menu" (mặc định bật).
    var showMenuBarIcon: Bool {
        get { (defaults.object(forKey: "showMenuBarIcon") as? Bool) ?? true }
        set { defaults.set(newValue, forKey: "showMenuBarIcon"); menu?.setVisible(newValue) }
    }

    private(set) var engineState: EngineState = .stopped
    private(set) var configError: ClientError?
    private(set) var lastError: String?
    /// Trạng thái chép/tải model (M4b/Phần 2, O1); `nil` = không có gì đáng nói (xem `ModelProvisioning`).
    private(set) var modelBootstrapStatus: String?

    var mode: DictationMode {
        get { DictationMode(rawValue: defaults.string(forKey: "mode") ?? "") ?? .auto }
        set {
            defaults.set(newValue.rawValue, forKey: "mode")
            defaults.removeObject(forKey: "customModeId")
        }
    }

    /// Công tắc "Hiện cửa sổ này khi mở app" (mặc định bật).
    var showWindowOnLaunch: Bool {
        get { ShowWindowPreference.resolve(stored: defaults.object(forKey: "showWindowOnLaunch") as? Bool) }
        set { defaults.set(newValue, forKey: "showWindowOnLaunch") }
    }

    /// Phím "giữ để nói" + phím Command Mode (Cài đặt › Phím tắt) — mặc định ⌥ trái / ⌥ phải.
    /// Đổi áp dụng ngay (xem `HotkeyMonitor.keyConfig`/`ActiveHotkeyConfig`).
    var hotkeyConfig: HotkeyKeyConfig {
        get {
            HotkeyKeyConfig(holdKey: HoldModifierKey(rawValue: defaults.string(forKey: "hotkeyHoldKey") ?? "") ?? .leftOption,
                            commandKey: HoldModifierKey(rawValue: defaults.string(forKey: "hotkeyCommandKey") ?? "") ?? HotkeyKeyConfig.defaultConfig.commandKey)
        }
        set {
            defaults.set(newValue.holdKey.rawValue, forKey: "hotkeyHoldKey")
            defaults.set(newValue.commandKey.rawValue, forKey: "hotkeyCommandKey")
            hotkeys.keyConfig = newValue
        }
    }

    /// Tổ hợp "Chèn lại câu vừa rồi" (mặc định ⌥⌘V) — Cài đặt › Phím tắt.
    var reinsertChord: HotkeyChord {
        get {
            guard let data = defaults.data(forKey: "hotkeyReinsertChord"),
                  let chord = try? JSONDecoder().decode(HotkeyChord.self, from: data) else { return .reinsertDefault }
            return chord
        }
        set {
            if let data = try? JSONEncoder().encode(newValue) { defaults.set(data, forKey: "hotkeyReinsertChord") }
            hotkeys.reinsertChord = newValue
        }
    }

    /// Đặt lại phím tắt về mặc định (nút "Đặt lại mặc định" ở Cài đặt › Phím tắt).
    func resetHotkeysToDefault() {
        hotkeyConfig = .defaultConfig
        reinsertChord = .reinsertDefault
        screenshotChord = ScreenshotChordPreset.defaultChord
        screenshotRepeatChord = ScreenshotRepeatChordPreset.defaultChord
        screenshotEnabled = true
        talkDrawChord = .talkDrawDefault
        screenRecordChord = .screenRecordDefault
        readAloudChord = .readAloudDefault
        quickNoteChord = .quickNoteDefault
        talkDrawEnabled = true
        screenRecordEnabled = true
        readAloudEnabled = true
        quickNoteEnabled = true
    }

    var talkDrawEnabled: Bool {
        get { enabled(byDefault: "talkDrawEnabled") }
        set { defaults.set(newValue, forKey: "talkDrawEnabled"); hotkeys.talkDrawChord = newValue ? talkDrawChord : nil }
    }

    var screenRecordEnabled: Bool {
        get { enabled(byDefault: "screenRecordEnabled") }
        set { defaults.set(newValue, forKey: "screenRecordEnabled"); hotkeys.screenRecordChord = newValue ? screenRecordChord : nil }
    }

    var readAloudEnabled: Bool {
        get { enabled(byDefault: "readAloudEnabled") }
        set { defaults.set(newValue, forKey: "readAloudEnabled"); hotkeys.readAloudChord = newValue ? readAloudChord : nil }
    }

    var talkDrawChord: HotkeyChord {
        get { storedChord("hotkeyTalkDrawChord") ?? .talkDrawDefault }
        set { storeChord(newValue, key: "hotkeyTalkDrawChord"); if talkDrawEnabled { hotkeys.talkDrawChord = newValue } }
    }

    var screenRecordChord: HotkeyChord {
        get { storedChord("hotkeyScreenRecordChord") ?? .screenRecordDefault }
        set { storeChord(newValue, key: "hotkeyScreenRecordChord"); if screenRecordEnabled { hotkeys.screenRecordChord = newValue } }
    }

    var readAloudChord: HotkeyChord {
        get { storedChord("hotkeyReadAloudChord") ?? .readAloudDefault }
        set { storeChord(newValue, key: "hotkeyReadAloudChord"); if readAloudEnabled { hotkeys.readAloudChord = newValue } }
    }

    var quickNoteEnabled: Bool {
        get { enabled(byDefault: "quickNoteEnabled") }
        set { defaults.set(newValue, forKey: "quickNoteEnabled"); hotkeys.quickNoteChord = newValue ? quickNoteChord : nil }
    }

    var quickNoteChord: HotkeyChord {
        get { storedChord("hotkeyQuickNoteChord") ?? .quickNoteDefault }
        set { storeChord(newValue, key: "hotkeyQuickNoteChord"); if quickNoteEnabled { hotkeys.quickNoteChord = newValue } }
    }

    private func enabled(byDefault key: String) -> Bool { defaults.object(forKey: key) as? Bool ?? true }

    private var screenshotAvailable: Bool { !screenshot.isActive && screenshotCountdown == nil && !screenshotScheduled }

    func toggleTalkDraw() {
        if talkDraw.isActive { talkDraw.toggle(); return }
        guard machine.phase == .idle, screenshotAvailable, !screenRecord.isActive else { return }
        clearCancelledTake()
        talkDraw.toggle()
    }

    func toggleScreenRecord() {
        if screenRecord.isActive { screenRecord.toggle(); return }
        guard machine.phase == .idle, screenshotAvailable, !talkDraw.isActive else { return }
        clearCancelledTake()
        screenRecord.toggle()
    }

    var isRecordingMeeting: Bool { meetingModule?.isRecording ?? meeting.isActive }

    func toggleMeeting() {
        if !isRecordingMeeting { calibrationSession.interruptRecording() }
        if let meetingModule { meetingModule.toggle(); return }
        guard !screenRecord.reservesMicrophone else {
            setError("Đang quay màn hình có micro. Dừng quay trước khi ghi cuộc họp.", showOverlay: true)
            return
        }
        meeting.toggle()
    }

    func toggleReadAloud() {
        guard !machine.isRecording else { return }
        readAloud.toggle()
    }

    /// Ghi nhanh vào nhật ký Obsidian: một lượt ghi khoá, xong bằng phím nói hoặc bằng chính lệnh này.
    func toggleQuickNote() {
        if recordingKind == .note { stopDictation(); return }
        guard machine.phase == .idle, screenshotAvailable, !talkDraw.isActive else { return }
        guard !hasLoadedSettings || cachedSettings.noteVault != nil else {
            setError("Chưa chọn vault Obsidian để ghi nhanh", showOverlay: true)
            openSettings(tab: .apps)
            return
        }
        startingNote = true
        startDictation()
        startingNote = false
    }

    func handleOpenURL(_ url: URL) {
        guard !shuttingDown else { return }
        urlCommandRouter.handle(url)
    }

    // MARK: chụp màn hình (Cài đặt › Phím tắt; xem `ScreenshotController`)

    let screenshot = ScreenshotController()
    private var screenshotCountdown: Task<Void, Never>?
    private var screenshotScheduled = false

    /// Phím tắt chụp màn hình (và "chụp lại vùng trước") bật/tắt (mặc định BẬT).
    var screenshotEnabled: Bool {
        get { defaults.object(forKey: "screenshotEnabled") as? Bool ?? true }
        set {
            defaults.set(newValue, forKey: "screenshotEnabled")
            hotkeys.screenshotChord = newValue ? screenshotChord : nil
            hotkeys.screenshotRepeatChord = newValue ? screenshotRepeatChord : nil
        }
    }

    /// Tổ hợp chụp màn hình (mặc định ⌃⌘A).
    var screenshotChord: HotkeyChord {
        get { storedChord("hotkeyScreenshotChord") ?? ScreenshotChordPreset.defaultChord }
        set {
            storeChord(newValue, key: "hotkeyScreenshotChord")
            if screenshotEnabled { hotkeys.screenshotChord = newValue }
        }
    }

    /// Tổ hợp "Chụp lại vùng vừa chụp" (mặc định ⌃⌘R).
    var screenshotRepeatChord: HotkeyChord {
        get { storedChord("hotkeyScreenshotRepeatChord") ?? ScreenshotRepeatChordPreset.defaultChord }
        set {
            storeChord(newValue, key: "hotkeyScreenshotRepeatChord")
            if screenshotEnabled { hotkeys.screenshotRepeatChord = newValue }
        }
    }

    private func storedChord(_ key: String) -> HotkeyChord? {
        defaults.data(forKey: key).flatMap { try? JSONDecoder().decode(HotkeyChord.self, from: $0) }
    }

    private func storeChord(_ chord: HotkeyChord, key: String) {
        if let data = try? JSONEncoder().encode(chord) { defaults.set(data, forKey: key) }
    }

    // MARK: lịch sử ảnh chụp (TUỲ CHỌN, mặc định TẮT)

    var screenshotHistoryEnabled: Bool {
        get { defaults.object(forKey: "screenshotHistoryEnabled") as? Bool ?? false }
        set {
            defaults.set(newValue, forKey: "screenshotHistoryEnabled")
            if !newValue { screenshotHistoryStore.removeEditableDocuments() }
        }
    }

    var screenshotHistoryDays: Int {
        get { defaults.object(forKey: "screenshotHistoryDays") as? Int ?? ScreenshotHistoryPolicy.default.maxAgeDays }
        set { defaults.set(newValue, forKey: "screenshotHistoryDays") }
    }

    var screenshotHistoryMaxMB: Int {
        get { defaults.object(forKey: "screenshotHistoryMaxMB") as? Int ?? ScreenshotHistoryPolicy.default.maxMegabytes }
        set { defaults.set(newValue, forKey: "screenshotHistoryMaxMB") }
    }

    /// Luôn đi qua `init` của chính sách để giá trị hỏng trong cài đặt bị kẹp về khoảng hợp lệ.
    private var screenshotHistoryPolicy: ScreenshotHistoryPolicy {
        ScreenshotHistoryPolicy(maxAgeDays: screenshotHistoryDays, maxMegabytes: screenshotHistoryMaxMB)
    }

    private var screenshotHistoryStore: ScreenshotHistoryStore {
        ScreenshotHistoryStore(directory: URL(fileURLWithPath: vflowHome).appendingPathComponent("screenshots", isDirectory: true))
    }

    func screenshotHistoryItems(limit: Int) -> [ScreenshotHistoryStore.Item] { Array(screenshotHistoryStore.list().prefix(limit)) }
    var screenshotHistoryBytes: Int { screenshotHistoryStore.totalBytes() }

    func openScreenshotHistoryFolder() {
        let dir = screenshotHistoryStore.directory
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        NSWorkspace.shared.open(dir)
    }

    @discardableResult func clearScreenshotHistory() -> Int { screenshotHistoryStore.removeAll() }
    func openScreenshotFile(_ url: URL) { NSWorkspace.shared.open(url) }

    func editScreenshotFile(_ url: URL, fromHistory: Bool = false) {
        guard machine.phase == .idle, screenshotAvailable, !talkDraw.isActive, !screenRecord.isActive else { return }
        screenshot.openImage(url, fromHistory: fromHistory)
    }

    func chooseScreenshotImageToEdit() {
        guard machine.phase == .idle, screenshotAvailable, !talkDraw.isActive, !screenRecord.isActive else { return }
        screenshot.chooseImageToEdit()
    }

    /// Có bộ dịch dùng được ngay (đám mây đang bật, hoặc model trong máy đã tải).
    var canTranslate: Bool {
        ModeAvailability.disabledReason(.translate, provider: cachedSettings.llmProvider, cloudLlm: cachedSettings.cloudLlm,
                                        localModelInstalled: selectedLocalLlmInstalled) == nil
    }

    /// Lấy cổng engine và cài đặt cho `--convert` mà không bật giao diện, phím tắt hay engine.
    func prepareForCommandLine() async {
        if case .success(let spec) = ClientConfig.resolve(home: home, vflowHome: vflowHome, bundlePath: Bundle.main.bundlePath, fs: .live) { engineSpec = spec }
        _ = await fetchSettings()
        await fileJobs.detectCapabilities()
    }

    // MARK: ảnh ghim, vùng gần nhất

    var pinnedScreenshotCount: Int { screenshot.pins.count }
    func closeAllPinnedScreenshots() { screenshot.pins.closeAll() }
    var hasLastScreenshotRegion: Bool { screenshot.lastRegion != nil }

    /// Nối các móc của lượt chụp với phần còn lại của app (lịch sử, dịch, HUD, giọng nói). Gọi một lần ở `start()`.
    private func configureScreenshot() {
        screenshot.canOpenEditor = { [weak self] in
            guard let self else { return false }
            return !self.shuttingDown && self.machine.phase == .idle && !self.talkDraw.isActive && !self.screenRecord.isActive
        }
        screenshot.historyStore = { [weak self] in
            guard let self, self.screenshotHistoryEnabled else { return nil }
            return self.screenshotHistoryStore
        }
        screenshot.historyPolicy = { [weak self] in self?.screenshotHistoryPolicy ?? .default }
        screenshot.translateUnavailableReason = { [weak self] in
            guard let self else { return nil }
            return ModeAvailability.disabledReason(.translate, provider: self.cachedSettings.llmProvider,
                                                   cloudLlm: self.cachedSettings.cloudLlm,
                                                   localModelInstalled: self.selectedLocalLlmInstalled)
        }
        screenshot.translate = { [weak self] text in
            guard let self else { return .failure(.network("vflow đã đóng")) }
            let target = self.cachedSettings.translateTarget
            let formality = self.cachedSettings.translateFormality
            switch await self.translateHistory(text: text, target: target, formality: formality) {
            case .success(let r): return .success(r.text)
            case .failure(let e): return .failure(e)
            }
        }
        screenshot.onScrollProgress = { [weak self] text in self?.overlay.show(.notice(text)) }
        screenshot.pins.onCountChange = { [weak self] in self?.refreshUI() }
        // Giọng nói đang nghe/xử lý trong lúc mở lớp phủ ⇒ báo ngay trong lớp phủ (HUD thường bị lớp phủ che).
        overlay.onStateChange = { [weak self] state in
            guard let self, self.screenshot.acceptsDictation else { return }
            switch state {
            case .listening?, .listeningLocked?, .listeningCommand?, .listeningNote?, .listeningTranslate?: self.screenshot.setDictationBadge(.listening)
            case .transcribing?: self.screenshot.setDictationBadge(.processing)
            default: self.screenshot.setDictationBadge(nil)
            }
        }
        // Dọn ảnh quá hạn ngay khi khởi động, kể cả khi người dùng đã tắt lịch sử (không để ảnh nằm lại vô thời hạn).
        screenshotHistoryStore.prune(policy: screenshotHistoryPolicy)
        if !screenshotHistoryEnabled { screenshotHistoryStore.removeEditableDocuments() }
        ScreenshotDragStaging.cleanup() // tệp kéo-thả còn sót từ lần chạy trước (app thoát đột ngột)
    }

    /// Bắt đầu chụp màn hình (menu thanh trạng thái/Dock/Cài đặt hoặc phím tắt). `afterDelay`: đợi menu vừa chọn đóng
    /// hẳn trước khi chụp để menu không lọt vào ảnh. `repeatLast`: mở với VÙNG VỪA CHỤP đã chọn sẵn. `hidingWindows`:
    /// bấm từ cửa sổ vflow ⇒ ẩn cửa sổ chính/Cài đặt trước để chúng không lọt vào ảnh. Bỏ qua khi đang ghi âm/dịch,
    /// đang đếm ngược, hoặc đã có một lượt chụp.
    func startScreenshot(afterDelay: TimeInterval = 0, repeatLast: Bool = false, hidingWindows: Bool = false) {
        guard machine.phase == .idle, screenshotAvailable, !talkDraw.isActive, !screenRecord.isActive else { return }
        guard ScreenshotCapture.hasPermission else { handleMissingScreenCapturePermission(); return }
        if hidingWindows { hideAppWindowsForCapture() }
        clearCancelledTake()
        screenshotScheduled = true
        let begin = { [weak self] in
            guard let self else { return }
            self.screenshotScheduled = false
            guard !self.shuttingDown, self.machine.phase == .idle, self.screenshotAvailable,
                  !self.talkDraw.isActive, !self.screenRecord.isActive else { return }
            self.screenshot.begin(preselectLastRegion: repeatLast) { [weak self] outcome in self?.screenshotFinished(outcome) }
        }
        if afterDelay > 0 { DispatchQueue.main.asyncAfter(deadline: .now() + afterDelay) { MainActor.assumeIsolated { begin() } } } else { begin() }
    }

    /// "Chụp lại vùng vừa chụp": mở lớp phủ với vùng cũ đã chọn sẵn (Enter để sao chép ngay, hoặc chú thích tiếp).
    func repeatLastScreenshot(afterDelay: TimeInterval = 0, hidingWindows: Bool = false) {
        startScreenshot(afterDelay: afterDelay, repeatLast: true, hidingWindows: hidingWindows)
    }

    /// Cửa sổ chính của vflow nằm trên màn hình nên sẽ lọt vào ảnh nếu bấm chụp từ chính nó.
    private func hideAppWindowsForCapture() {
        statusWindow.window.orderOut(nil)
    }

    /// Quay để dựng: cửa sổ vflow không lọt vào hình nhưng che mất thứ người dùng định quay.
    func hideMainWindow() { statusWindow.window.orderOut(nil) }

    /// Mở một dự án quay màn hình trong trình dựng.
    func openStudio(_ folder: StudioFolder) {
        studio.open(folder)
        openStatusWindow(tab: .record)
    }

    /// Chụp có hẹn giờ: đếm ngược trên HUD, thu HUD về hẳn rồi mới chụp (để HUD không lọt vào ảnh) — dùng để chụp menu,
    /// tooltip, trạng thái chỉ hiện khi rê chuột.
    func startScreenshotCountdown(seconds: Int, hidingWindows: Bool = false) {
        guard machine.phase == .idle, screenshotAvailable, !talkDraw.isActive, !screenRecord.isActive, seconds > 0 else { return }
        guard ScreenshotCapture.hasPermission else { handleMissingScreenCapturePermission(); return }
        if hidingWindows { hideAppWindowsForCapture() }
        screenshotCountdown = Task { @MainActor [weak self] in
            for n in stride(from: seconds, to: 0, by: -1) {
                self?.overlay.show(.notice("Chụp màn hình sau \(n) giây…"))
                try? await Task.sleep(for: .seconds(1))
                if Task.isCancelled { self?.screenshotCountdown = nil; return }
            }
            self?.overlay.hide()
            try? await Task.sleep(for: .milliseconds(700)) // HUD thu về notch xong hẳn
            self?.screenshotCountdown = nil
            self?.startScreenshot()
        }
    }

    /// Lần đầu: hộp thoại hệ thống (tự thêm vflow vào danh sách Ghi màn hình). Các lần sau (hệ thống không hỏi lại):
    /// hướng dẫn bật trong Cài đặt hệ thống.
    private func handleMissingScreenCapturePermission() {
        guard PermissionKind.promptsEnabled else { return }
        if !defaults.bool(forKey: "screenCapturePermissionAsked") {
            defaults.set(true, forKey: "screenCapturePermissionAsked")
            ScreenshotCapture.requestPermission()
            return
        }
        let alert = NSAlert()
        alert.messageText = "vflow cần quyền Ghi màn hình để chụp ảnh"
        alert.informativeText = "Bật vflow trong Cài đặt hệ thống › Quyền riêng tư & Bảo mật › Ghi màn hình, rồi thoát hẳn và mở lại vflow. Ảnh chụp chỉ nằm trong máy, không gửi đi đâu."
        alert.addButton(withTitle: "Mở Cài đặt")
        alert.addButton(withTitle: "Để sau")
        if alert.runModal() == .alertFirstButtonReturn { ScreenshotCapture.openSettings() }
    }

    private func screenshotFinished(_ outcome: ScreenshotOutcome) {
        switch outcome {
        case .copied: overlay.show(.notice("Đã sao chép ảnh chụp"))
        case .saved: overlay.show(.notice("Đã lưu ảnh chụp"))
        case .pinned: overlay.show(.notice("Đã ghim ảnh — nhấp đúp để đóng"))
        case .copiedText(let lines): overlay.show(.notice("Đã sao chép \(lines) dòng chữ"))
        case .scrolled(let w, let h, let note):
            overlay.show(.notice("Đã chụp cuộn \(w) × \(h) và sao chép" + (note.map { " (\($0))" } ?? "")))
        case .cancelled: break
        case .failed(let message): overlay.show(.error(message))
        }
    }

    // MARK: micro (Cài đặt › Chung, xem contract mục 7a)

    /// UID micro đã chọn — `nil` = "Mặc định hệ thống".
    var micDeviceUID: String? {
        get { defaults.string(forKey: "micDeviceUID") }
        set { defaults.set(newValue, forKey: "micDeviceUID") }
    }

    func availableMicDevices() -> [MicrophoneSelection.Device] { AudioRecorder.availableDevices() }

    /// UID thật sự dùng khi bắt đầu ghi — thiết bị đã chọn biến mất ⇒ rơi về mặc định VÀ báo một
    /// lần bằng HUD (không lặp lại mỗi lần ghi); gọi ngay trước `recorder.start()`.
    private func resolvedMicDeviceUIDForRecording() -> String? {
        guard let micDeviceUID else { return nil }
        switch MicrophoneSelection.resolve(configuredUID: micDeviceUID, availableDevices: availableMicDevices()) {
        case .systemDefault: return nil
        case .configured(let d): return d.uid
        case .fallbackDeviceMissing(let previousUID):
            if warnedMissingMicUIDs.insert(previousUID).inserted {
                pendingMicNotice = MicRecoveryPolicy.deviceMissingNotice
            }
            self.micDeviceUID = nil
            return nil
        }
    }

    /// Mô hình thuần dùng chung cho menu và cửa sổ trạng thái — một nguồn duy nhất.
    var statusModel: StatusModel {
        StatusModel.build(engineState: engineState, configError: configError, lastError: lastError,
                           permissions: PermissionKind.items, mode: mode, canRetryLast: canRetry,
                           launchAtLogin: launchAtLogin, conflictWarning: conflictWarning(), hotkeysActive: hotkeysActive,
                           modelBootstrapStatus: modelBootstrapStatus, menuBarIconReminder: menuBarIconReminderMessage(),
                           canUndoCancelledDictation: canUndoCancelledDictation)
    }

    /// Khả năng CỦA MODEL ĐANG DÙNG; `nil` khi chưa đọc được, để UI không đoán là model hỗ trợ thêm
    /// tiếng. Tra THEO ĐÚNG `selectedModelID` (nếu người dùng đã chọn thẳng ở màn hình chọn model) —
    /// KHÔNG dùng "model đầu tiên đã nạp" nữa, vì `ensure()` không giải phóng model cũ nên sau khi đổi
    /// model có thể có NHIỀU model cùng `loaded:true` trong engine (xem `EngineLanguageResolution`).
    var engineLanguages: [String]? {
        guard case .running(_, let health) = engineState else { return nil }
        return EngineLanguageResolution.resolve(models: health.models, selectedID: selectedModelID,
                                                fallbackLanguages: health.languages, fallbackAutoDetect: health.autoDetect).languages
    }
    var engineAutoDetect: Bool? {
        guard case .running(_, let health) = engineState else { return nil }
        return EngineLanguageResolution.resolve(models: health.models, selectedID: selectedModelID,
                                                fallbackLanguages: health.languages, fallbackAutoDetect: health.autoDetect).autoDetect
    }

    // MARK: màn hình chọn model (Cài đặt › Nâng cao)

    /// Model người dùng đã CHỌN THẲNG để dùng cho dictation — lựa chọn CỤC BỘ của client (không có
    /// trường `default_model` ghi được qua `PUT /v1/settings` trong hợp đồng; chọn model hoạt động
    /// bằng cách gửi `?model=<id>` ở từng yêu cầu, xem contract/engine-api.md mục POST /v1/transcribe).
    /// `nil` = chưa chọn, dùng `default_model` hiện có của engine.
    var selectedModelID: String? {
        get { defaults.string(forKey: "selectedModelID") }
        set { defaults.set(newValue, forKey: "selectedModelID") }
    }

    /// `GET /v1/models` cho màn hình chọn model — tách khỏi `/healthz` (đang dùng cho vòng lặp trạng
    /// thái) để màn hình chỉ tải khi mở, không đổi chu kỳ poll chung.
    func fetchModels() async -> Result<[ModelStatus], ClientError> {
        switch resolvedPort() {
        case .failure(let e): return .failure(e)
        case .success(let port):
            switch readToken() {
            case .failure(let e): return .failure(e)
            case .success(let token):
                do {
                    let (data, resp) = try await session.data(for: EngineAPI.modelsRequest(port: port, token: token))
                    return EngineAPI.parseModelList(status: (resp as? HTTPURLResponse)?.statusCode ?? 0, data: data)
                } catch {
                    return .failure(.network(error.localizedDescription))
                }
            }
        }
    }

    /// Làm nóng model qua API riêng; không gửi âm thanh, không ảnh hưởng lịch sử/thống kê.
    func activateModel(_ id: String) async -> Result<Void, ClientError> { await warmModel(id) }

    private func warmModel(_ id: String?) async -> Result<Void, ClientError> {
        switch resolvedPort() {
        case .failure(let e): return .failure(e)
        case .success(let port):
            switch readToken() {
            case .failure(let e): return .failure(e)
            case .success(let token):
                do {
                    let (data, resp) = try await session.data(for: EngineAPI.modelWarmRequest(port: port, token: token, model: id))
                    switch EngineAPI.parseModelWarm(status: (resp as? HTTPURLResponse)?.statusCode ?? 0, data: data) {
                    case .success: return .success(())
                    case .failure(let e): return .failure(e)
                    }
                } catch {
                    return .failure(.network(error.localizedDescription))
                }
            }
        }
    }

    /// Xoá model đã tải khỏi `<VFLOW_HOME>/models/<id>` — THUẦN THAO TÁC ĐĨA, không có endpoint HTTP
    /// xoá model trong hợp đồng (xem `ModelDeletion`). `loadedIDs`: id các model engine đang báo
    /// `loaded:true` lúc gọi (chặn xoá model đang nạp trong bộ nhớ).
    func deleteModel(_ id: String, loadedIDs: Set<String>) -> Result<Void, ModelDeletion.Error> {
        if let blocked = ModelDeletion.guardDelete(id: id, selectedID: selectedModelID, loadedIDs: loadedIDs) {
            return .failure(blocked)
        }
        return ModelDeletion.delete(modelsDir: vflowHome + "/models", id: id, fs: .live)
    }

    /// Thư mục model (dùng để tải model mới ở màn hình chọn model — `ModelDownloader(modelID:)`).
    var modelsDirPath: String { vflowHome + "/models" }

    /// Tạo một `ModelDownloader` cho model TUỲ CHỌN (khác `offerModelDownload`, chỉ dùng cho model
    /// bắt buộc lúc khởi động) — `nil` nếu chưa resolve được cấu hình engine (chưa biết `node`/`script`).
    func makeModelDownloader(modelID: String) -> ModelDownloader? {
        guard let spec = engineSpec else { return nil }
        return ModelDownloader(spec: spec, home: vflowHome, modelID: modelID)
    }

    private func conflictWarning() -> String? {
        ConflictText.warning(for: conflictDetector.detect(runningBundleIDs: runningApps.runningBundleIDs()))
    }

    /// Biểu tượng thanh menu có đang bị che (notch, hoặc hệ thống co về 0 vì thanh menu đầy) không —
    /// xem `VFlowCore.MenuBarOcclusion`; `false` khi công tắc "Hiện biểu tượng" đang TẮT (không có
    /// gì để che) hoặc chưa đọc được khung cửa sổ/màn hình.
    var isMenuBarIconOccluded: Bool {
        // CHỈ để chụp ảnh thẻ nhắc (U4) — không có tác dụng gì khi không đặt, không bao giờ dùng
        // khi chạy thật (giống `VFLOW_DEMO_PERMISSIONS`); toạ độ màn hình thật lúc kiểm tự động
        // không đoán trước được có notch/đủ chật để tự nhiên bị che hay không.
        if ProcessInfo.processInfo.environment["VFLOW_DEMO_MENUBAR_OCCLUDED"] == "1" { return true }
        guard showMenuBarIcon, let screen = NSScreen.main, let itemFrame = menu?.itemWindowFrame else { return false }
        func rect(_ r: NSRect) -> MenuBarOcclusion.Rect { .init(minX: r.minX, maxX: r.maxX) }
        return MenuBarOcclusion.isOccluded(itemFrame: rect(itemFrame), screenFrame: rect(screen.frame),
                                           auxiliaryLeft: screen.auxiliaryTopLeftArea.map(rect),
                                           auxiliaryRight: screen.auxiliaryTopRightArea.map(rect))
    }

    /// Ngày đóng gần nhất của thẻ nhắc "biểu tượng bị che" ở Tổng quan (xem `MenuBarOcclusionReminder`).
    var menuBarOcclusionReminderDismissedDay: String? {
        get { defaults.string(forKey: "menuBarOcclusionReminderDismissedDay") }
        set { defaults.set(newValue, forKey: "menuBarOcclusionReminderDismissedDay") }
    }

    private func menuBarIconReminderMessage() -> String? {
        let today = MenuBarOcclusionReminder.dayKey(for: Date())
        guard MenuBarOcclusionReminder.shouldShow(isOccluded: isMenuBarIconOccluded, todayKey: today,
                                                  dismissedOnDayKey: menuBarOcclusionReminderDismissedDay) else { return nil }
        return MenuBarOcclusionReminder.message
    }

    /// Đóng thẻ nhắc "biểu tượng bị che" — nhớ theo NGÀY (hiện lại hôm sau nếu vẫn bị che).
    func dismissMenuBarOcclusionReminder() {
        menuBarOcclusionReminderDismissedDay = MenuBarOcclusionReminder.dayKey(for: Date())
        refreshUI()
    }

    override init() {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.connectionProxyDictionary = [:] // chỉ 127.0.0.1, không qua proxy hệ thống
        cfg.urlCache = nil
        cfg.httpCookieStorage = nil
        session = URLSession(configuration: cfg)
        super.init()
    }

    static var now: TimeInterval { ProcessInfo.processInfo.systemUptime }

    /// `initialTab`: mục thanh bên dựng NGAY TỪ ĐẦU (mặc định Tổng quan) — CHỈ `--render-offscreen`
    /// (U3) cần đổi, để dựng thẳng đúng mục cần chụp thay vì Tổng quan rồi mới chuyển. Đã THỬ coi
    /// đây là nguyên nhân khiến hàng trong `List` (Lịch sử/Từ điển/Snippets) không hiện khi chụp
    /// ngoài màn hình — ĐO LẠI vẫn không hiện ngay cả khi dựng thẳng mục đó (xem ghi chú ở
    /// `StatusWindowController.captureOffscreen`, giới hạn đã biết, không phải nguyên nhân). Giữ
    /// tham số này vì vẫn hợp lý về mặt thiết kế (không cần chuyển mục thừa khi đã biết trước).
    func start(initialTab: MainTab = .overview) {
        menu = StatusMenu(controller: self)
        menu.setVisible(showMenuBarIcon)
        systemMonitor.start { [weak self] in self?.openStatusWindow(tab: .system) }
        if !OffscreenRender.enabled { fileWheel.enabled = defaults.bool(forKey: Self.fileWheelKey) }
        statusWindow = StatusWindowController(controller: self, initialTab: initialTab, mounted: OffscreenRender.enabled)
        welcomeWindow = WelcomeWindowController(controller: self)
        recorder.onLevel = { [weak self] l in
            guard let self else { return }
            overlay.setLevel(l)
            processVoiceActivity(level: l)
            if livePreview != nil, previewVoice.process(level: l, chunkSeconds: 0) { previewHasSpeech = true }
        }
        recorder.onEvent = { [weak self] event in self?.micEvent(event) }
        // Khung âm thanh đầu tiên của lượt (luồng audio, mốc đơn điệu) ⇒ chốt mẫu đo độ trễ bắt đầu ghi.
        recorder.onFirstBuffer = { arrivedAt in RecordingLatencyStore.shared.firstBufferReceived(at: arrivedAt) }
        hotkeys.onInput = { [weak self] input in self?.handle(input) }
        hotkeys.onTapDisabled = { [weak self] in self?.tapDisabled() }
        hotkeys.onStandaloneChord = { [weak self] in self?.machine.prepareForStandaloneChord() }
        hotkeys.onReinsertChord = { [weak self] in self?.reinsertLastSentence() }
        hotkeys.isIdle = { [weak self] in self?.machine.phase == .idle }
        hotkeys.keyConfig = hotkeyConfig
        hotkeys.reinsertChord = reinsertChord
        hotkeys.onScreenshotChord = { [weak self] in self?.startScreenshot() }
        hotkeys.onScreenshotRepeatChord = { [weak self] in self?.repeatLastScreenshot() }
        hotkeys.screenshotChord = screenshotEnabled ? screenshotChord : nil
        hotkeys.screenshotRepeatChord = screenshotEnabled ? screenshotRepeatChord : nil
        hotkeys.talkDrawChord = talkDrawEnabled ? talkDrawChord : nil
        hotkeys.screenRecordChord = screenRecordEnabled ? screenRecordChord : nil
        hotkeys.readAloudChord = readAloudEnabled ? readAloudChord : nil
        hotkeys.onTalkDrawChord = { [weak self] in self?.toggleTalkDraw() }
        hotkeys.onScreenRecordChord = { [weak self] in self?.toggleScreenRecord() }
        hotkeys.onReadAloudChord = { [weak self] in self?.toggleReadAloud() }
        hotkeys.quickNoteChord = quickNoteEnabled ? quickNoteChord : nil
        hotkeys.onQuickNoteChord = { [weak self] in self?.toggleQuickNote() }
        hotkeys.quickTranslateEnabled = { [weak self] in self?.enabled(byDefault: "quickTranslateEnabled") ?? false }
        configureScreenshot()
        if !OffscreenRender.enabled {
            audioFeedback.restoreOutput()
            screenRecord.recoverInterruptedRecording()
            updateChecker.checkIfDue()
        }

        if AudioRecorder.permission() == .notDetermined { PermissionKind.microphone.request() }
        startHotkeys()
        runModelBootstrapIfNeeded()

        switch ClientConfig.resolve(home: home, vflowHome: vflowHome, bundlePath: Bundle.main.bundlePath, fs: .live) {
        case .failure(let e):
            configError = e
            setError(ErrorText.message(e), showOverlay: true)
        case .success(let spec):
            engineSpec = spec
            let port = spec.port
            let sup = EngineSupervisor(spec: spec, launcher: FoundationProcessLauncher(),
                                       probe: { [session] in await Self.probe(session: session, port: port) },
                                       sleep: { try? await Task.sleep(for: $0) },
                                       now: { Self.now })
            sup.onStateChange = { [weak self] s in self?.engineStateChanged(s) }
            supervisor = sup
            Task { await sup.start() }
            scheduleHealthCheck()
            Task { _ = await self.fetchSettings() } // best-effort; cachedSettings giữ mặc định nếu lỗi
        }
        // Màn hình/menu thay đổi (cắm/rút màn hình ngoài, đổi độ phân giải…) ⇒ dò lại ngay xem
        // biểu tượng thanh menu có bị che không (xem mục 4b trong yêu cầu).
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification,
                                               object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.refreshUI() }
        }
        // Người dùng có thể vừa đổi mục đăng nhập trong Cài đặt hệ thống rồi quay lại app.
        NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification,
                                               object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.refreshLaunchAtLogin() }
        }
        refreshLaunchAtLogin()
        meetingModule?.start(passive: OffscreenRender.enabled) { [weak self] in self?.openStatusWindow(tab: .meetings) }
        refreshUI()
        if showWindowOnLaunch { openStatusWindow() }
        if WelcomeDecision.shouldAutoShow(hasSeenWelcome: hasSeenWelcome, permissions: PermissionKind.items),
           !CommandLine.arguments.contains("--no-welcome") {
            openWelcome()
        }
    }

    /// Cờ "đã từng xem Chào mừng" (UserDefaults, tách biệt khỏi "đã cấp đủ quyền" — xem
    /// `VFlowCore.WelcomeDecision`).
    var hasSeenWelcome: Bool {
        get { (defaults.object(forKey: "hasSeenWelcome") as? Bool) ?? false }
        set { defaults.set(newValue, forKey: "hasSeenWelcome") }
    }

    /// UserDefaults dùng cho cả lớp SwiftUI (`@AppStorage`) — xem `defaultAppStorage(_:)` ở
    /// `MainWindowView`/`SettingsRootView`/`WelcomeView`, cùng nguồn với `defaults` ở trên.
    var appStorageDefaults: UserDefaults { defaults }

    func openWelcome() {
        refreshUI()
        welcomeWindow.show()
    }

    /// Đóng tờ Chào mừng (nút "Bắt đầu dùng vflow") — đánh dấu đã xem, giống hành vi đóng cửa sổ
    /// (nút đỏ) qua `windowWillClose`.
    func closeWelcome() {
        welcomeWindow.window?.close()
    }

    func markWelcomeSeen() {
        hasSeenWelcome = true
    }

    /// Mở mục Hướng dẫn; `topic` `nil` là danh sách bài.
    func openGuide(topic: String? = nil) {
        refreshUI()
        statusWindow.showGuide(topic: topic)
        if !OffscreenRender.enabled { NSApp.activate() }
    }

    private func shutdownMeetingModule() async { await meetingModule?.shutdown() }

    /// Thoát: đóng các lượt thu trước, engine con cuối cùng.
    func shutdown() async {
        shuttingDown = true
        systemMonitor.stop()
        fileWheel.enabled = false
        fileJobs.cancelAll()
        hotkeys.stop()
        hotkeyRetryTimer?.invalidate()
        tickTimer?.invalidate()
        healthTimer?.invalidate()
        screenshotCountdown?.cancel()
        warmTask?.cancel()
        recorder.cancel()
        readAloud.stop()
        clearCancelledTake()
        commandSelectionTask?.cancel()
        stopLivePreview()
        inPlaceCorrections.stop()
        inflight?.cancel()
        talkDraw.cancel()
        let feedback = OffscreenRender.enabled ? nil : audioFeedback
        async let screen: Void = screenRecord.finishForShutdown()
        async let meetingAudio: Void = meeting.finishForShutdown()
        async let module: Void = shutdownMeetingModule()
        async let outputRestored = feedback?.finishForShutdown()
        _ = await (screen, meetingAudio, module, outputRestored)
        await supervisor?.stop()
    }

    /// Cách điều khiển chính không phụ thuộc biểu tượng thanh menu: bấm biểu tượng Dock/`open
    /// VFlow.app` khi đang chạy, menu ứng dụng/menu thanh trạng thái, hoặc (nếu bật) tự mở khi
    /// khởi động. `tab`: dùng cho `--open-tab` (chụp ảnh từng tab).
    func openStatusWindow(tab: MainTab? = nil, settingsPane: SettingsCategory? = nil) {
        refreshUI()
        statusWindow.show(tab: tab, settingsPane: settingsPane)
        if !OffscreenRender.enabled { NSApp.activate() }
    }

    /// Mở mục Cài đặt trong cửa sổ chính (⌘, và mọi nút/menu "Cài đặt"). `tab` `nil`: giữ nhóm đang xem.
    func openSettings(tab: SettingsCategory? = nil) {
        openStatusWindow(tab: .settings, settingsPane: tab)
    }

    /// `--render-offscreen`: chụp nội dung cửa sổ chính mà KHÔNG BAO GIỜ hiện lên màn hình.
    func captureStatusWindowOffscreen(tab: MainTab, to path: String) async {
        refreshUI()
        await statusWindow.captureOffscreen(tab: tab, to: path)
    }

    /// `--render-offscreen tudien:them-loi`: sheet Thêm mục từ điển với lỗi hợp lệ, không hiện.
    func captureDictionaryAddInvalidOffscreen(to path: String) {
        refreshUI()
        statusWindow.captureDictionaryAddInvalidOffscreen(to: path)
    }

    /// `--render-offscreen dich-sheet`: sheet "Dịch câu này" dựng ĐỘC LẬP — KHÔNG qua `.sheet` thật
    /// đính vào cửa sổ chính (`NSWindow.beginSheet` cần cửa sổ cha `isVisible`, không an toàn khi
    /// chụp ngoài màn hình — xem giới hạn đã ghi ở `captureDictionaryAddInvalidOffscreen`). Thay vào
    /// đó chụp thẳng cây SwiftUI của `TranslationSheet` bằng `OffscreenRender.capture`, giống HUD
    /// (`OverlayPanel.captureOffscreen`) — câu mẫu không có tên riêng/khoá thật.
    func captureTranslationSheetOffscreen(to path: String) {
        let entry = HistoryEntry(at: Date(), mode: "normal", model: "zipformer-vi-30m",
                                 textRaw: "hôm nay tôi học xong bài về cấu trúc dữ liệu",
                                 text: "Hôm nay tôi học xong bài về cấu trúc dữ liệu.")
        OffscreenRender.capture(TranslationSheet(controller: self, entry: entry, dismiss: {}),
                                size: CGSize(width: 480, height: 1), fixedHeight: false,
                                colorScheme: OffscreenRender.colorScheme, to: path)
    }

    /// `--render-offscreen`: chụp nội dung tờ Chào mừng mà KHÔNG BAO GIỜ hiện lên màn hình.
    func captureWelcomeOffscreen(to path: String) {
        refreshUI()
        welcomeWindow.captureOffscreen(to: path)
    }

    func openDataFolder() {
        NSWorkspace.shared.open(URL(fileURLWithPath: vflowHome))
    }

    /// CHỈ dùng cho test hồi quy bố cục & công cụ `--snapshot` (U3) — truy cập cửa sổ chính THẬT
    /// (cùng `StatusWindowController` sản phẩm dùng) mà không qua `show()`/`openStatusWindow()`.
    var statusWindowForTesting: StatusWindowController { statusWindow }

    private func refreshUI() { show(statusModel) }

    /// Cho các nhịp định kỳ (quyền mỗi 2 giây, engine mỗi 5 giây): không đổi gì thì không vẽ lại.
    func refreshUIIfChanged() {
        let model = statusModel
        // Biểu tượng còn phụ thuộc `phase`, vốn không nằm trong model.
        if model == shownModel { menu.refresh(model) } else { show(model) }
    }

    private func show(_ model: StatusModel) {
        shownModel = model
        menu.refresh(model)
        statusWindow.update(model)
        welcomeWindow.update(model)
    }

    // MARK: model (M4b/Phần 2 — bản kèm model; O1 — bản công khai KHÔNG kèm model)

    /// Quyết định bằng hàm thuần `ModelProvisioning.decide` (chỉ vài lệnh `stat` + đọc manifest, không băm
    /// model mỗi lần mở app):
    /// - `<VFLOW_HOME>/models/<id>` đã đủ ⇒ `.ready`: KHÔNG chép, KHÔNG tải, KHÔNG hỏi, KHÔNG hiện gì
    ///   (đây là trường hợp của bản chủ dự án đang dùng, kể cả khi bản dựng không kèm model);
    /// - chưa có nhưng bundle có ⇒ chép từ bundle như trước nay (không bao giờ đè model đã có);
    /// - không có ở đâu ⇒ MỚI hiện màn hình xin tải (cần đồng ý giấy phép CC-BY-NC-ND-4.0).
    /// Ghi MỘT dòng JSON ra stderr (quyết định, không có gì riêng tư) để kiểm tự động.
    private func runModelBootstrapIfNeeded() {
        let bundleModels = Bundle.main.bundlePath + "/Contents/Resources/models"
        let home = vflowHome
        Task.detached(priority: .utility) { [weak self] in
            let decision = ModelProvisioning.decide(home: ModelProvisioning.inspect(modelsDir: home + "/models"),
                                                    bundle: ModelProvisioning.inspect(modelsDir: bundleModels))
            FileHandle.standardError.write(Data("{\"event\":\"model_provisioning\",\"decision\":\"\(decision.logLabel)\"}\n".utf8))
            switch decision {
            case .ready:
                return
            case .copyFromBundle:
                await MainActor.run { self?.modelBootstrapStatus = "Đang chuẩn bị model lần đầu…"; self?.refreshUI() }
                let outcome = ModelBootstrap.installIfNeeded(vflowHome: home, modelID: ModelProvisioning.modelID,
                                                              bundleModelsDir: bundleModels, fs: .live)
                await MainActor.run {
                    guard let self else { return }
                    switch outcome {
                    case .alreadyPresent, .noBundledSource, .copied:
                        self.modelBootstrapStatus = nil
                    case .failed(let e):
                        self.modelBootstrapStatus = "Chép model lần đầu lỗi: \(e)"
                    }
                    self.refreshUI()
                }
            case .needsDownload(let reason):
                await MainActor.run { self?.offerModelDownload(reason) }
            }
        }
    }

    private var modelDownloader: ModelDownloader?
    private var modelDownloadWindow: ModelDownloadWindowController?
    /// Còn thiếu model và có thể mở màn hình tải (nil = không có gì phải làm).
    private(set) var modelDownloadReason: ModelProvisioning.DownloadReason?

    var canOpenModelDownload: Bool { modelDownloadReason != nil && modelDownloadWindow != nil }

    func openModelDownload() {
        refreshUI()
        modelDownloadWindow?.show()
    }

    private func offerModelDownload(_ reason: ModelProvisioning.DownloadReason) {
        guard let spec = engineSpec else {
            modelBootstrapStatus = "Chưa có model nhận dạng giọng nói, và cấu hình engine đang lỗi nên chưa tải được."
            refreshUI()
            return
        }
        modelDownloadReason = reason
        let downloader = ModelDownloader(spec: spec, home: vflowHome)
        let vm = ModelDownloadViewModel(reason: reason)
        vm.onAccept = { [weak downloader] in downloader?.start() } // CHỈ chạy khi người dùng bấm "Đồng ý và tải"
        vm.onCancel = { [weak downloader] in downloader?.cancel() }
        vm.onClose = { [weak self] in self?.modelDownloadWindow?.close() }
        downloader.onState = { [weak self, weak vm] s in
            vm?.state = s
            self?.modelDownloadStateChanged(s)
        }
        modelDownloader = downloader
        modelDownloadWindow = ModelDownloadWindowController(viewModel: vm)
        modelBootstrapStatus = "Chưa có model nhận dạng giọng nói — cần tải một lần (mở từ mục Hệ thống)."
        refreshUI()
        modelDownloadWindow?.show()
    }

    private func modelDownloadStateChanged(_ s: ModelDownloadState) {
        switch s {
        case .idle:
            break
        case .downloading(let p):
            if let p {
                let total = p.totalMB.map { String(format: " / %.1f", $0) } ?? ""
                modelBootstrapStatus = String(format: "Đang tải model… %.1f", p.doneMB) + total + " MB"
            } else {
                modelBootstrapStatus = "Đang tải model… (đang kết nối)"
            }
        case .verifying:
            modelBootstrapStatus = "Đang kiểm mã băm model…"
        case .done:
            modelBootstrapStatus = nil
            modelDownloadReason = nil
            restartEngine() // engine nạp model vừa tải
        case .cancelled:
            modelBootstrapStatus = "Đã huỷ tải model — chưa đọc chính tả được (mở lại từ mục Hệ thống)."
        case .failed(let message):
            modelBootstrapStatus = "Tải model lỗi: \(message)"
        }
        refreshUI()
    }

    /// `--render-offscreen modeldownload[:tiendo|:loi|:xong]`: chụp màn hình xin tải KHÔNG hiện cửa sổ.
    func captureModelDownloadOffscreen(variant: String, to path: String) {
        let state: ModelDownloadState
        switch variant {
        case "tiendo": state = .downloading(ModelPullOutput.Progress(doneMB: 11.3, totalMB: 25.2))
        case "loi": state = .failed("Không tải được model — lỗi mạng hoặc máy chủ (fetch failed). Kiểm tra kết nối rồi thử lại.")
        case "xong": state = .done
        default: state = .idle
        }
        let vm = ModelDownloadViewModel(reason: .notInstalled, state: state)
        ModelDownloadWindowController(viewModel: vm).captureOffscreen(to: path)
    }

    // MARK: trang chọn model trong mục Cài đặt — KHÁC `offerModelDownload` (chỉ model bắt buộc
    // lúc khởi động): trang này cho xem/tải/chọn/xoá BẤT KỲ model nào engine biết.

    /// Sống lâu hơn trang: rời trang giữa chừng thì lượt tải vẫn chạy và quay lại vẫn thấy tiến độ.
    private(set) lazy var modelManagement = ModelManagementViewModel(controller: self)

    func openModelManagement() {
        refreshUI()
        statusWindow.show(.models)
        if !OffscreenRender.enabled { NSApp.activate() }
    }

    func openCalibration() {
        refreshUI()
        statusWindow.show(.calibration)
        if !OffscreenRender.enabled { NSApp.activate() }
    }

    /// `--render-offscreen models[:dangtai]`: chụp trang chọn model KHÔNG hiện cửa sổ — dữ liệu
    /// THẬT từ engine đang chạy (`fetchModels()`), biến thể `dangtai` giả một lượt tải đang chạy trên
    /// dòng đầu tiên CHƯA tải (không tải thật gì để chụp ảnh).
    func captureModelManagementOffscreen(variant: String, to path: String) async {
        let vm = modelManagement
        await vm.load()
        if variant == "dangtai", let first = vm.rows.first(where: { !$0.availability.isDownloaded }) {
            vm.downloadingID = first.id
            vm.downloadState = .downloading(ModelPullOutput.Progress(doneMB: 11.3, totalMB: 25.2))
        }
        openModelManagement()
        await captureStatusWindowOffscreen(tab: .settings, to: path)
    }

    // MARK: engine

    nonisolated static func probe(session: URLSession, port: Int) async -> HealthProbe {
        do {
            let (data, resp) = try await session.data(for: EngineAPI.healthRequest(port: port))
            let status = (resp as? HTTPURLResponse)?.statusCode ?? 0
            if let h = EngineAPI.parseHealth(status: status, data: data) { return .engine(h) }
            return .foreign
        } catch {
            return .unreachable
        }
    }

    /// Engine con chết thì `onExit` báo ngay, nên nhịp này chỉ để làm mới danh sách model: dày khi có người xem cửa sổ,
    /// thưa khi không. Engine chạy sẵn bên ngoài không có `onExit` nên luôn phải hỏi dày.
    private func scheduleHealthCheck() {
        healthTimer?.invalidate()
        let interval: TimeInterval = statusWindow.isOnScreen || !engineOwned ? 5 : 60
        let timer = Timer(timeInterval: interval, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.checkEngine() }
        }
        timer.tolerance = interval / 5
        RunLoop.main.add(timer, forMode: .common)
        healthTimer = timer
    }

    private func checkEngine() {
        guard !shuttingDown, let supervisor else { return }
        Task {
            await supervisor.refresh()
            if !shuttingDown { scheduleHealthCheck() }
        }
    }

    /// Cửa sổ chính vừa hiện ra hoặc vừa khuất: hiện thì làm mới ngay để không ai thấy số liệu cũ.
    func mainWindowVisibilityChanged() {
        guard supervisor != nil, !shuttingDown else { return }
        if statusWindow.isOnScreen { checkEngine() } else { scheduleHealthCheck() }
    }

    private func engineStateChanged(_ s: EngineState) {
        engineState = s
        if case .failed(let e) = s { setError(ErrorText.message(e), showOverlay: true) }
        refreshUIIfChanged()
    }

    func restartEngine() {
        guard let s = supervisor else { return }
        Task { await s.stop(); await s.start() }
    }

    var health: Health? {
        if case .running(_, let h) = engineState { return h }
        return nil
    }

    var engineOwned: Bool { supervisor?.ownsChild ?? false }

    // MARK: phím nóng

    private func startHotkeys() {
        // Chỉ tạo event tap khi đã có quyền (tapCreate khi chưa có quyền tự bật hộp thoại hệ thống).
        if PermissionKind.inputMonitoring.granted, hotkeys.start() {
            hotkeyRetryTimer?.invalidate()
            hotkeyRetryTimer = nil
            refreshUI()
            return
        }
        // Thiếu quyền: hỏi một lần (thêm app vào danh sách), thử lại định kỳ.
        PermissionKind.inputMonitoring.request()
        setError(ErrorText.message(.inputMonitoringDenied), showOverlay: true)
        if hotkeyRetryTimer == nil {
            hotkeyRetryTimer = Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, PermissionKind.inputMonitoring.granted, self.hotkeys.start() else { return }
                    self.hotkeyRetryTimer?.invalidate()
                    self.hotkeyRetryTimer = nil
                    self.lastError = nil
                    self.refreshUI()
                }
            }
        }
    }

    var hotkeysActive: Bool { hotkeys.isRunning }

    /// Mốc phím xuống của cử chỉ ghi hiện tại (đo độ trễ bắt đầu ghi, xem `RecordingLatencyGesture`).
    private var latencyGesture = RecordingLatencyGesture()

    func startDictation() {
        perform(machine.startLocked(at: Self.now))
        updateTicking()
    }

    func stopDictation() {
        guard machine.isRecording else { return }
        perform(machine.stopRecording(at: Self.now))
        updateTicking()
    }

    func toggleDictation() {
        if machine.isRecording { stopDictation() } else { startDictation() }
    }

    func cancelDictation() {
        if machine.isRecording { perform(machine.reset(optionHeld: hotkeys.leftOptionHeldNow())) }
        updateTicking()
    }

    /// Esc của lớp vẽ cũng là Esc của lượt ghi; chỉ đóng bản vẽ khi không có lượt đang nói.
    func handleTalkDrawEscape() {
        if readAloud.isActive { readAloud.stop(); return }
        switch machine.phase {
        case .armed, .recording, .recordingLocked, .recordingCommand:
            perform(machine.handle(.escape, at: Self.now))
            updateTicking()
        default:
            talkDraw.cancel()
            clearCancelledTake()
            refreshUI()
        }
    }

    private func handle(_ input: KeyInput) {
        let now = Self.now // systemUptime: đơn điệu, lấy NGAY khi nhận sự kiện phím, trước mọi việc khác
        if [.keyDown, .mouseDown, .escape].contains(input) { lastInsertion = nil } // con trỏ có thể đã đổi chỗ
        if input == .escape {
            if talkDraw.isActive { return } // TalkDrawPanel nhận cùng sự kiện Esc từ AppKit.
            if readAloud.isActive { readAloud.stop(); return }
        }
        if input == .mouseDown, talkDraw.acceptsDictation { return } // Vẽ trong lúc nói không huỷ ghi.
        // Bấm lại tổ hợp ghi nhanh để kết thúc: các phím bổ trợ của nó xuống trước, không được huỷ lượt.
        if recordingKind == .note, [.leftControlDown, .leftShiftDown, .translateControlDown, .otherModifierDown].contains(input) { return }
        if !enabled(byDefault: "undoCancelEnabled"), machine.offersCancelUndo { clearCancelledTake() }
        machine.quickTranslateEnabled = enabled(byDefault: "quickTranslateEnabled") && !talkDraw.isActive
        let previous = machine.phase
        latencyGesture.observe(input, phase: previous, at: now)
        perform(machine.handle(input, at: now), allowCancelUndo: input != .mouseDown)
        if machine.offersCancelUndo, previous == .suppressed, machine.phase == .idle { refreshUI() }
        updateTicking()
    }

    private func tapDisabled() {
        perform(machine.reset(optionHeld: hotkeys.leftOptionHeldNow()))
        updateTicking()
    }

    private func updateTicking() {
        if machine.needsTicks, tickTimer == nil {
            tickTimer = Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    let previous = self.machine.phase
                    self.perform(self.machine.tick(at: Self.now, optionHeld: self.hotkeys.leftOptionHeldNow()))
                    if self.machine.offersCancelUndo, previous == .suppressed, self.machine.phase == .idle { self.refreshUI() }
                    self.checkApproachingLimit()
                    self.updateTicking()
                }
            }
        } else if !machine.needsTicks, let t = tickTimer {
            t.invalidate()
            tickTimer = nil
        }
    }

    /// Cảnh báo một lần trước khi tự gửi vì hết giờ — giữ phím thường ở ~20s còn lại (giây 100/120,
    /// không đổi hành vi cũ); ghi khoá (hands-free, có thể dài hơn 120s — xem contract mục 7c) ở
    /// ~30s còn lại (`RecordingLimit.warnAtRemainingSeconds`).
    private func checkApproachingLimit() {
        let warnAt: TimeInterval = machine.isLocked ? TimeInterval(RecordingLimit.warnAtRemainingSeconds) : 20
        guard let remaining = machine.secondsRemaining(at: Self.now), remaining <= warnAt, !warnedApproachingLimit else { return }
        warnedApproachingLimit = true
        overlay.show(.notice("Còn khoảng \(Int(warnAt)) giây sẽ tự gửi"), thenRestore: currentListeningOverlay())
    }

    private var translationTarget: String? {
        TranslationTarget.selected(machine.quickTranslation, preferred: cachedSettings.translateTarget, active: recordingTranslation)
    }

    /// Luật ứng dụng để engine tự tra (luật website thắng luật ứng dụng); chỉ phím dịch mới gửi thẳng ngôn ngữ.
    private var effectiveRecordingMode: String {
        guard machine.quickTranslation != nil, let target = translationTarget else { return recordingMode }
        return TranslationTarget.engineMode(for: target)
    }

    /// Bật chế độ Dịch với ngôn ngữ này cho mọi câu sau.
    func translate(to code: String) {
        Task {
            if cachedSettings.translateTarget != code {
                if case .failure(let e) = await applySettingsPatch(.init(translateTarget: code)) {
                    setError(ErrorText.message(e), showOverlay: true)
                    return
                }
            }
            mode = .translate
            refreshUI()
        }
    }

    private func currentListeningOverlay() -> OverlayState {
        if recordingKind == .note { return .listeningNote(level: 0) }
        switch machine.phase {
        case .recordingLocked: return .listeningLocked(level: 0)
        case .recordingCommand: return .listeningCommand(level: 0)
        default:
            if recordingKind == .dictation, let target = translationTarget {
                return .listeningTranslate(target: TranslationTarget.title(for: target), level: 0)
            }
            return .listening(level: 0)
        }
    }

    private func perform(_ action: HotkeyAction, allowCancelUndo: Bool = true) {
        switch action {
        case .none: break
        case .startRecording, .startCommandRecording:
            // Đo độ trễ: lượt ghi THẬT bắt đầu (kể cả Command Mode — cùng đường ghi, được đo). Mốc phím xuống
            // là của cử chỉ (giữ ⌥/đúp ⌥/⌥+⌃), không phải lúc máy trạng thái ra lệnh. Bắt đầu TRƯỚC mọi kiểm
            // tra quyền/engine để lỗi quyền cũng đi qua `abortRecording` ⇒ `cancel` (không tạo mẫu).
            RecordingLatencyStore.shared.begin(keyDownAt: latencyGesture.consumeKeyDownAt() ?? Self.now)
            if case .startRecording = action { beginRecording() } else { beginCommandRecording() }
        case .stopAndSend: finishRecording()
        case .stopAndSendCommand: finishCommandRecording()
        case .showQuickTranslation: overlay.show(currentListeningOverlay())
        case .undoCancellation: undoCancelledDictation()
        case .cancel(let reason):
            cancelRecording(reason, allowUndo: allowCancelUndo)
        case .busyTimedOut:
            inflight?.cancel()
            inflight = nil
            playCue(.error)
            setError("Engine không phản hồi, đã bỏ yêu cầu", showOverlay: true)
        }
    }

    private func abortRecording(_ error: ClientError) {
        _ = machine.reset(optionHeld: hotkeys.leftOptionHeldNow())
        commandSelectionTask?.cancel()
        commandSelectionTask = nil
        pendingMicNotice = nil
        if recordingKind == .drawing { talkDraw.cancelDictation() }
        drawingAudioStartedAt = nil
        recordingKind = nil
        recordingTarget = nil
        RecordingLatencyStore.shared.cancel() // không phải lượt ghi (lỗi quyền/engine/mic): không tạo mẫu
        recorder.cancel()
        restoreOutputVolume()
        stopLivePreview()
        playCue(.error)
        setError(ErrorText.message(error), showOverlay: true)
        updateTicking()
    }

    private func prepareRecording(kind: RecordingKind, reuseTarget: Bool = false) {
        clearCancelledTake()
        inPlaceCorrections.stop()
        readAloud.stop()
        recordingKind = kind
        let customID = defaults.string(forKey: "customModeId")
        recordingMode = customID.flatMap { $0.isEmpty ? nil : "custom:\($0)" } ?? mode.rawValue
        if !reuseTarget {
            let frontmost = NSWorkspace.shared.frontmostApplication
            let site: Task<String?, Never>?
            let inserts = kind == .dictation && !screenshot.acceptsDictation
            let previous = inserts && cachedSettings.voiceEdit
                ? lastInsertion.flatMap { $0.isEditable(pid: frontmost?.processIdentifier, at: Self.now) ? $0 : nil } : nil
            if kind != .drawing, let app = frontmost, BrowserSite.supports(app.bundleIdentifier) {
                let pid = app.processIdentifier
                site = Task.detached { BrowserSite.host(pid: pid) }
            } else {
                site = nil
            }
            recordingTarget = RecordingTarget(app: frontmost?.bundleIdentifier, model: selectedModelID,
                                              site: site, screenshotAnnotation: screenshot.acceptsDictation,
                                              cursor: inserts && cachedSettings.cursorContext ? Task.detached { AXCursor.read() } : nil,
                                              previous: previous)
            recordingTranslation = switch DictationMode(rawValue: recordingMode) {
            case .translate?: cachedSettings.translateTarget
            case .auto?: cachedSettings.appRules.first { $0.bundleId == frontmost?.bundleIdentifier }?.mode.translationCode
            default: nil
            }
            warmTask?.cancel()
            let model = recordingTarget?.model
            warmTask = Task { [weak self] in _ = await self?.warmModel(model) }
        }
    }

    private var canPlayCue: Bool {
        !OffscreenRender.enabled && enabled(byDefault: "soundsEnabled")
            && !meeting.isActive && !meeting.isClosing && !screenRecord.isActive
    }

    private func playCue(_ cue: DictationCue) {
        if canPlayCue { audioFeedback.play(cue) }
    }

    private func restoreOutputVolume() {
        if !OffscreenRender.enabled { audioFeedback.restoreOutput() }
    }

    private func startMicrophone(replacing: Bool = false) {
        calibrationSession.interruptRecording()
        let uid = resolvedMicDeviceUIDForRecording()
        let started = Self.now
        RecordingLatencyStore.shared.recorderStartCalled(at: started)
        recorder.start(deviceUID: uid)
        if recordingKind == .drawing {
            drawingAudioStartedAt = started
            talkDraw.beginDictation(at: started)
        }
        if !replacing, !OffscreenRender.enabled {
            // Việc mở mic đã được yêu cầu; CoreAudio/AVAudioPlayer không được chặn phím nóng hoặc HUD.
            audioFeedback.start(duck: defaults.bool(forKey: "pauseMediaWhileRecording"), cue: canPlayCue)
        }
    }

    private func cancelRecording(_ reason: CancelReason, allowUndo: Bool) {
        let selection = commandSelectionTask
        commandSelectionTask = nil
        warmTask?.cancel()
        warmTask = nil
        RecordingLatencyStore.shared.cancel()
        stopLivePreview()
        clearCancelledTake()
        let cancelledAt = Self.now
        if allowUndo, reason != .reset, enabled(byDefault: "undoCancelEnabled"),
           let target = recordingTarget, let kind = recordingKind {
            let take = CancelledTake(target: target, mode: effectiveRecordingMode, kind: kind, selection: selection,
                                     audioStartedAt: drawingAudioStartedAt)
            cancelled.store(pcm: recorder.stop(), context: take, reason: reason, at: cancelledAt)
        } else {
            recorder.cancel()
        }
        if recordingKind == .drawing { talkDraw.cancelDictation() }
        drawingAudioStartedAt = nil
        recordingKind = nil
        recordingTarget = nil
        restoreOutputVolume()
        machine.offersCancelUndo = cancelled.isAvailable(at: Self.now)
        if machine.offersCancelUndo {
            let remaining = max(0, CancelledRecordingBuffer<CancelledTake>.lifetime - (Self.now - cancelledAt))
            cancelExpiry = Task { [weak self] in
                do { try await Task.sleep(for: .seconds(remaining)) } catch { return }
                self?.clearCancelledTake()
                self?.updateTicking()
                self?.refreshUI()
            }
            overlay.show(.notice(OverlayController.undoCancellationMessage), autoHideAfter: remaining)
        } else {
            cancelled.clear()
            selection?.cancel()
            overlay.show(.notice(OverlayText.cancelled))
        }
        playCue(.cancel)
        refreshUI()
    }

    private func clearCancelledTake() {
        cancelExpiry?.cancel()
        cancelExpiry = nil
        cancelled.clear()
        machine.offersCancelUndo = false
        overlay.dismissUndoNotice()
    }

    var canUndoCancelledDictation: Bool {
        machine.phase == .idle && enabled(byDefault: "undoCancelEnabled") && cancelled.isAvailable(at: Self.now)
    }

    func undoCancelledDictation() {
        let now = Self.now
        guard canUndoCancelledDictation, let take = cancelled.take(at: now),
              machine.beginExternalJob(at: now) else { return }
        clearCancelledTake()
        updateTicking()
        switch take.context.kind {
        case .dictation:
            submitDictation(take.pcm, mode: take.context.mode, target: take.context.target)
        case .command:
            sendCommand(pcm: take.pcm, target: take.context.target, selectionTask: take.context.selection)
        case .note:
            sendNote(pcm: take.pcm, target: take.context.target)
        case .drawing:
            if talkDraw.acceptsDictation {
                talkDraw.beginDictation(at: take.context.audioStartedAt ?? now)
                talkDraw.finishDictation(pcm: take.pcm, model: take.context.target.model)
                playCue(.done)
            } else {
                overlay.show(.notice("Bản vẽ đã đóng — không chèn bản ghi vừa huỷ"))
            }
            finishExternalJob()
        }
    }

    private func beginRecording() {
        if meeting.isActive || meeting.isClosing {
            return abortRecording(.micUnavailable("Micro đang dùng cho cuộc họp. Dừng ghi cuộc họp để đọc chính tả."))
        }
        if screenRecord.reservesMicrophone {
            return abortRecording(.micUnavailable("Đang quay màn hình có micro. Dừng quay để đọc chính tả."))
        }
        if screenshotScheduled || screenshotCountdown != nil || (screenshot.isActive && !screenshot.acceptsDictation)
            || (talkDraw.isActive && !talkDraw.acceptsDictation) {
            return abortRecording(.micUnavailable("Chưa thể đọc chính tả trong bước chọn vùng màn hình."))
        }
        switch AudioRecorder.permission() {
        case .authorized: break
        case .notDetermined:
            PermissionKind.microphone.request()
            return abortRecording(.micDenied)
        default:
            return abortRecording(.micDenied)
        }
        guard engineState.isReady else {
            if let e = configError { return abortRecording(e) }
            if case .failed(let e) = engineState { return abortRecording(e) }
            return abortRecording(.engineNotRunning)
        }
        let kind: RecordingKind = startingNote ? .note : talkDraw.acceptsDictation ? .drawing : .dictation
        prepareRecording(kind: kind)
        startMicrophone()
        warnedApproachingLimit = false
        // Ghi khoá (hands-free) được phép dài hơn 120s nếu engine báo giới hạn lớn hơn, và CHỈ ghi
        // khoá mới chạy VAD tự dừng khi im lặng (xem contract mục 7b/7c) — giữ phím thường KHÔNG đổi.
        if machine.isLocked {
            machine.maxRecording = Double(RecordingLimit.resolve(engineMaxAudioSeconds: currentMaxAudioSeconds))
            vad = cachedSettings.silenceStopSeconds > 0 ? VoiceActivityDetector() : nil
        } else {
            machine.maxRecording = HotkeyStateMachine.defaultMaxRecording
            vad = nil
        }
        lastVadTickAt = nil
        lastAnnouncedVadCountdown = nil
        overlay.setLevel(0)
        overlay.show(currentListeningOverlay())
        showPendingMicNotice()
        if kind == .dictation { startLivePreviewIfEnabled() }
        refreshUI()
    }

    /// `live_preview` bật + model trong máy đã sẵn sàng ⇒ gửi `/v1/partial` mỗi ~1 giây trong lúc
    /// ghi (xem contract mục "Xem chữ chạy trực tiếp"); KHÔNG áp dụng cho Command Mode.
    private func startLivePreviewIfEnabled() {
        guard cachedSettings.livePreview, localModelAvailable else { return }
        let coordinator = LivePreviewCoordinator()
        livePreview = coordinator
        previewVoice = VoiceActivityDetector(voiceMargin: 0.04)
        previewHasSpeech = true
        overlay.setLivePreviewText(nil)
        livePreviewTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { _ = Task { await self?.tickLivePreview(coordinator) } }
        }
    }

    private func stopLivePreview() {
        livePreviewTimer?.invalidate()
        livePreviewTimer = nil
        livePreview?.cancelForNewRecording()
        livePreview = nil
        overlay.setLivePreviewText(nil)
    }

    /// Đã nạp, hoặc đã tải mà engine tạm nhả khi rảnh: `prepareRecording` nạp trước ngay lúc bắt đầu ghi.
    private var localModelAvailable: Bool {
        guard case .running(_, let h) = engineState else { return false }
        return h.models.contains { $0.kind == "local" && $0.isUsable }
    }

    private func tickLivePreview(_ coordinator: LivePreviewCoordinator) async {
        // Đang nghỉ giữa câu thì chữ không đổi, không nhận dạng lại. Nói thầm dễ bị coi là im lặng nên luôn nhận dạng.
        guard machine.isRecording, livePreview === coordinator, !coordinator.hasInFlightRequest,
              previewHasSpeech || cachedSettings.whisperMode else { return }
        let pcm = recorder.snapshotPCM(lastSeconds: Self.previewSeconds)
        guard !pcm.isEmpty, case .success(let port) = resolvedPort(), case .success(let token) = readToken() else { return }
        previewHasSpeech = false
        let session = self.session
        let model = selectedModelID
        let result = await LivePreviewTick.attempt(coordinator, pcm: pcm) { pcm in
            await Self.requestPartial(session: session, port: port, token: token, pcm: pcm, model: model)
        }
        guard let result, machine.isRecording, livePreview === coordinator else { return }
        if case .success(let p) = result { overlay.setLivePreviewText(p.text) }
        // Lỗi/bận: giữ nguyên chữ mờ đang hiện (không xoá vì một lượt lỗi), không báo lỗi chính.
    }

    private func beginCommandRecording() {
        if meeting.isActive || meeting.isClosing {
            return abortRecording(.micUnavailable("Micro đang dùng cho cuộc họp. Dừng ghi cuộc họp để đọc chính tả."))
        }
        if screenRecord.reservesMicrophone {
            return abortRecording(.micUnavailable("Đang quay màn hình có micro. Dừng quay để đọc chính tả."))
        }
        if talkDraw.isActive || screenshot.isActive || screenshotScheduled || screenshotCountdown != nil {
            return abortRecording(.micUnavailable("Không dùng lệnh chỉnh văn bản khi đang mở công cụ màn hình."))
        }
        switch AudioRecorder.permission() {
        case .authorized: break
        case .notDetermined:
            PermissionKind.microphone.request()
            return abortRecording(.micDenied)
        default:
            return abortRecording(.micDenied)
        }
        guard engineState.isReady else {
            if let e = configError { return abortRecording(e) }
            if case .failed(let e) = engineState { return abortRecording(e) }
            return abortRecording(.engineNotRunning)
        }
        let replacing = recordingKind != nil
        if replacing { recorder.cancel(); stopLivePreview() }
        prepareRecording(kind: .command, reuseTarget: replacing)
        startMicrophone(replacing: replacing)
        warnedApproachingLimit = false
        // Command Mode không dùng giới hạn/VAD mở rộng — đảm bảo không "ăn ké" cấu hình còn sót lại
        // từ lượt ghi khoá trước đó.
        machine.maxRecording = HotkeyStateMachine.defaultMaxRecording
        vad = nil
        overlay.setLevel(0)
        overlay.show(.listeningCommand(level: 0))
        showPendingMicNotice()
        refreshUI()
        // Lấy đoạn đang chọn NGAY LÚC BẮT ĐẦU, song song với ghi âm lệnh (xem contract/engine-api.md,
        // mục Command Mode, bước a) — chờ ở `finishCommandRecording` nếu chưa xong.
        let pb = pasteboard
        commandSelectionTask = Task {
            await SelectionCapture.capture(
                ax: { AXSelection.selectedText() },
                pasteboard: pb,
                sendCopy: { CopyKeystroke.send() },
                now: { Self.now },
                sleep: { try? await Task.sleep(for: $0) })
        }
    }

    /// Giới hạn ghi của engine hiện biết (`max_audio_seconds` ở `/healthz`, chưa có trong contract
    /// hiện tại ⇒ thường `nil` — xem `RecordingLimit.resolve`).
    private var currentMaxAudioSeconds: Int? {
        if case .running(_, let h) = engineState { return h.maxAudioSeconds }
        return nil
    }

    /// VAD năng lượng CHỈ áp dụng cho ghi khoá (hands-free, đúp ⌥) — KHÔNG áp dụng cho kiểu giữ
    /// phím thường (xem contract mục 7b). Tự dừng = feed `.leftOptionUp` logic, Y HỆT hiệu ứng khi
    /// người dùng bấm phím giữ một lần nữa để kết thúc ghi khoá.
    private func processVoiceActivity(level: Float) {
        guard machine.isLocked, vad != nil else { return }
        let now = Self.now
        let dt = lastVadTickAt.map { now - $0 } ?? 0.1
        lastVadTickAt = now
        vad?.process(level: level, chunkSeconds: dt)
        guard let v = vad else { return }
        let limit = Double(cachedSettings.silenceStopSeconds)
        if let remaining = v.secondsUntilStop(limitSeconds: limit) {
            let whole = Int(remaining.rounded(.up))
            if whole <= 5, whole != lastAnnouncedVadCountdown {
                lastAnnouncedVadCountdown = whole
                overlay.show(.notice("Im lặng — tự dừng sau \(whole) giây"), thenRestore: currentListeningOverlay())
            }
        } else {
            lastAnnouncedVadCountdown = nil
        }
        if v.shouldStop(afterSilenceSeconds: limit) {
            vad = nil
            perform(machine.handle(.leftOptionUp, at: now))
            updateTicking()
        }
    }

    /// Sự kiện từ `AudioRecorder` GIỮA lượt ghi (Q2). KHÔNG BAO GIỜ huỷ lượt vì thông báo cấu hình:
    /// `.recovered` ⇒ ghi tiếp (im lặng, trừ khi phải rơi về micro mặc định ⇒ nhắc nhẹ MỘT lần);
    /// `.failed` ⇒ mọi bước khôi phục đã hỏng: đã có ≥ 0,5 s thì GỬI ĐI + nhắc ngắn (không mất câu nói),
    /// chưa có gì thì mới báo lỗi đỏ với đúng nguyên nhân.
    private func micEvent(_ event: AudioRecorder.Event) {
        guard machine.isRecording else { return }
        switch event {
        case .recovered(let fellBackFromUID):
            if let uid = fellBackFromUID { noteMicFellBack(from: uid) }
        case .failed(let detail, let deviceName, let collectedSeconds, let neverStarted):
            switch MicRecoveryPolicy.outcome(collectedSeconds: collectedSeconds, deviceName: deviceName,
                                             neverStarted: neverStarted, detail: detail) {
            case .error(let message):
                abortRecording(.micUnavailable(message))
            case .sendCollected(let notice):
                let drawing = recordingKind == .drawing
                perform(machine.stopRecording(at: Self.now))
                updateTicking()
                if !drawing { overlay.show(.notice(notice), thenRestore: .transcribing) }
            }
        }
    }

    /// Micro đã chọn không dùng lại được giữa lượt ⇒ đã rơi về mặc định hệ thống. Nhắc nhẹ MỘT lần
    /// (không phải lỗi đỏ); nếu thiết bị thật sự không còn thì cập nhật luôn lựa chọn trong Cài đặt.
    private func noteMicFellBack(from uid: String) {
        let stillExists = availableMicDevices().contains { $0.uid == uid }
        if !stillExists, micDeviceUID == uid { micDeviceUID = nil }
        if warnedMissingMicUIDs.insert(uid).inserted {
            let text = stillExists ? "Micro đã chọn đang không dùng được — tạm dùng micro mặc định" : MicRecoveryPolicy.deviceMissingNotice
            overlay.show(.notice(text), thenRestore: currentListeningOverlay())
        }
    }

    /// Nhắc nhẹ chuẩn bị ở `resolvedMicDeviceUIDForRecording`, hiện SAU khi HUD "Đang nghe" đã lên (hiện
    /// trước thì bị "Đang nghe" đè mất sau vài mili giây — trước đây thông báo thiết bị mất không ai thấy).
    private func showPendingMicNotice() {
        guard let text = pendingMicNotice else { return }
        pendingMicNotice = nil
        overlay.show(.notice(text), thenRestore: currentListeningOverlay())
    }

    private func finishRecording() {
        let pcm = recorder.stop()
        restoreOutputVolume()
        stopLivePreview()
        let kind = recordingKind
        drawingAudioStartedAt = nil
        recordingKind = nil
        guard let target = recordingTarget else { finishExternalJob(); return }
        recordingTarget = nil
        if pcm.isEmpty {
            if kind == .drawing { talkDraw.cancelDictation() }
            overlay.show(.notice(OverlayText.heardNothing))
            playCue(.done)
            finishExternalJob()
        } else if kind == .drawing {
            if talkDraw.acceptsDictation { talkDraw.finishDictation(pcm: pcm, model: target.model) }
            overlay.hide()
            playCue(.done)
            finishExternalJob()
        } else if kind == .note {
            sendNote(pcm: pcm, target: target)
        } else {
            submitDictation(pcm, mode: effectiveRecordingMode, target: target)
        }
    }

    private func submitDictation(_ pcm: Data, mode: String, target: RecordingTarget) {
        retry.store(pcm: pcm, mode: mode, app: target.app, at: Self.now)
        retryTarget = target
        send(pcm: pcm, mode: mode, target: target)
    }

    /// Command Mode: dừng ghi lệnh, chờ đoạn đã chọn (nếu chưa xong), rồi
    /// `POST /v1/transcribe?mode=normal` lấy chữ lệnh, sau đó `POST /v1/command`.
    private func finishCommandRecording() {
        let pcm = recorder.stop()
        restoreOutputVolume()
        let selectionTask = commandSelectionTask
        commandSelectionTask = nil
        recordingKind = nil
        let target = recordingTarget
        recordingTarget = nil
        guard !pcm.isEmpty, let target else {
            selectionTask?.cancel()
            overlay.show(.notice(OverlayText.heardNothing))
            playCue(.done)
            finishExternalJob()
            return
        }
        sendCommand(pcm: pcm, target: target, selectionTask: selectionTask)
    }

    private func sendCommand(pcm: Data, target: RecordingTarget, selectionTask: Task<String?, Never>?) {
        let app = target.app
        overlay.show(.transcribing)
        refreshUI()
        let portResult = resolvedPort()
        inflight = Task { [session] in
            let selection = await selectionTask?.value
            let site = await target.site?.value
            guard !Task.isCancelled else { return }
            let result: Result<CommandDeliveryResult, ClientError>
            switch portResult {
            case .failure(let e):
                result = .failure(e)
            case .success(let port):
                switch readToken() {
                case .failure(let e):
                    result = .failure(e)
                case .success(let token):
                    let transcribed = await Self.transcribe(session: session, port: port, token: token, pcm: pcm,
                                                           mode: DictationMode.normal.rawValue, app: app, model: target.model, site: site)
                    switch transcribed {
                    case .failure(let e):
                        result = .failure(e)
                    case .success(let r):
                        // Command Mode: mục lịch sử chỉ lưu lệnh + kết quả, KHÔNG gắn âm thanh ⇒ bản ghi âm của
                        // lệnh (nếu engine đã lưu) phải xoá ngay, kể cả khi bước `/v1/command` sau đó lỗi.
                        self.discardAudio(HistoryGate.decide(enabled: true, insertedText: r.text, audioId: r.audioId, entryCarriesAudio: false).discardAudioId)
                        guard !Task.isCancelled else { return }
                        let instruction = r.text.trimmingCharacters(in: .whitespacesAndNewlines)
                        if r.silence || instruction.isEmpty {
                            result = .success(CommandDeliveryResult(instruction: "", command: nil, audioMs: r.audioMs))
                        } else {
                            let cmdResult = await Self.command(session: session, port: port, token: token, instruction: instruction,
                                                               selection: selection ?? "", context: "", app: app)
                            switch cmdResult {
                            case .failure(let e): result = .failure(e)
                            case .success(let c): result = .success(CommandDeliveryResult(instruction: instruction, command: c, audioMs: r.audioMs))
                            }
                        }
                    }
                }
            }
            guard !Task.isCancelled else { return }
            await self.deliverCommand(result, target: target)
        }
    }

    /// Ghi nhanh: chép lời ở chế độ Làm sạch rồi ghi vào nhật ký; câu có hẹn giờ thì tạo thêm Lời nhắc.
    /// Ghi hỏng thì câu vẫn còn trong Lịch sử và lệnh "Chèn lại câu vừa rồi".
    private func sendNote(pcm: Data, target: RecordingTarget) {
        overlay.show(.transcribing)
        refreshUI()
        inflight = Task { [session] in
            let state: OverlayState
            switch (resolvedPort(), readToken()) {
            case (.failure(let e), _), (_, .failure(let e)):
                state = .error(ErrorText.message(e))
            case (.success(let port), .success(let token)):
                let result = await Self.transcribe(session: session, port: port, token: token, pcm: pcm,
                                                   mode: DictationMode.clean.rawValue, app: nil, model: target.model)
                switch result {
                case .failure(let e):
                    state = .error(ErrorText.message(e))
                case .success(let r) where r.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty:
                    state = .notice(OverlayText.heardNothing)
                case .success(let r):
                    lastSpokenTextMemory = r.text
                    recordHistoryIfNeeded(result: result, insertedText: r.text, app: nil)
                    NotificationCenter.default.post(name: .vflowStatsMayHaveChanged, object: nil)
                    state = await QuickNote.save(r.text, session: session, port: port, token: token)
                }
            }
            guard !Task.isCancelled else { return }
            lastError = LastErrorPolicy.after(overlay: state)
            overlay.show(state, autoHideAfter: lastError == nil ? 3 : nil)
            playCue(lastError == nil ? .done : .error)
            finishExternalJob()
        }
    }

    func retryLast() {
        guard !talkDraw.isActive, let e = retry.current(at: Self.now), let target = retryTarget,
              machine.beginExternalJob(at: Self.now) else { return }
        updateTicking()
        send(pcm: e.pcm, mode: e.mode, target: target)
    }

    var canRetry: Bool {
        var r = retry
        return r.current(at: Self.now) != nil && machine.phase == .idle && !talkDraw.isActive
    }

    /// "Chèn lại câu vừa rồi" (menu thanh trạng thái/Dock, phím tắt ⌥⌘V mặc định) — dùng CÙNG
    /// nguồn/đường chèn với dictation (xem `VFlowCore.LastSpokenText`). Im lặng bỏ qua nếu đang ghi
    /// âm/dịch (không chồng lên việc khác đang chạy).
    func reinsertLastSentence() {
        guard machine.phase == .idle, !talkDraw.isActive else { return }
        let historyTop = (try? historyStore.list())?.entries.first?.text
        guard let text = LastSpokenText.resolve(historyEnabled: historyEnabled, historyTopText: historyTop, inMemoryText: lastSpokenTextMemory) else {
            overlay.show(.notice(LastSpokenText.noSentenceMessage))
            return
        }
        guard machine.beginExternalJob(at: Self.now) else { return }
        updateTicking()
        let app = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
        inflight = Task {
            let (outcome, _) = await insertText(text, targetApp: app)
            guard !Task.isCancelled else { return }
            let overlayState = DictationDecision.overlay(after: outcome, planned: .done)
            lastError = LastErrorPolicy.after(overlay: overlayState)
            overlay.show(overlayState)
            finishExternalJob()
        }
    }

    /// Sheet dịch lại dùng cùng đường chèn với dictation; không gửi văn bản đi.
    func insertTranslationText(_ text: String) async -> PasteOutcome {
        let (outcome, _) = await insertText(text, targetApp: NSWorkspace.shared.frontmostApplication?.bundleIdentifier)
        if case .error(let message) = DictationDecision.overlay(after: outcome, planned: .done) {
            setError(message, showOverlay: true)
        }
        return outcome
    }

    private func send(pcm: Data, mode: String, target: RecordingTarget) {
        overlay.show(.transcribing)
        refreshUI()
        let portResult = resolvedPort()
        inflight = Task { [session] in
            let site = await target.site?.value
            let cursor = await target.context
            guard !Task.isCancelled else { return }
            let result: Result<TranscribeResult, ClientError>
            switch portResult {
            case .failure(let e):
                result = .failure(e)
            case .success(let port):
                switch readToken() {
                case .success(let token):
                    result = await Self.transcribe(session: session, port: port, token: token, pcm: pcm,
                                                   mode: mode, app: target.app, model: target.model, site: site, cursor: cursor)
                case .failure(let e):
                    result = .failure(e)
                }
            }
            guard !Task.isCancelled else {
                // Người dùng huỷ sau khi engine đã trả kết quả: không còn mục lịch sử nào, xoá bản ghi âm (nếu có).
                if case .success(let r) = result { self.discardAudio(r.audioId) }
                return
            }
            await self.deliver(result, target: target)
        }
    }

    /// Cổng thật để gọi engine, hoặc lỗi — KHÔNG BAO GIỜ âm thầm dùng `ClientConfig.defaultPort`
    /// khi cấu hình chưa biết/lỗi (xem `EnginePortResolution`).
    func resolvedPort() -> Result<Int, ClientError> {
        switch EnginePortResolution.resolve(spec: engineSpec, configError: configError) {
        case .port(let p): return .success(p)
        case .blocked(let e): return .failure(e)
        }
    }

    /// Token đọc từ `<VFLOW_HOME>/token` ở MỖI lần gửi (engine tự tạo khi chạy lần đầu).
    func readToken() -> Result<String, ClientError> {
        let tokenPath = vflowHome + "/token"
        guard let contents = try? String(contentsOfFile: tokenPath, encoding: .utf8) else {
            return .failure(.tokenMissing(path: tokenPath))
        }
        guard let token = EngineAPI.parseToken(contents) else { return .failure(.tokenInvalid(path: tokenPath)) }
        return .success(token)
    }

    nonisolated static func transcribe(session: URLSession, port: Int, token: String, pcm: Data,
                                       mode: String, app: String?, model: String? = nil, site: String? = nil,
                                       cursor: CursorContext? = nil) async -> Result<TranscribeResult, ClientError> {
        let req = EngineAPI.transcribeRequest(port: port, token: token, pcm: pcm, mode: mode, app: app, model: model, site: site, cursor: cursor)
        do {
            let (data, resp) = try await session.data(for: req)
            return EngineAPI.parseTranscribe(status: (resp as? HTTPURLResponse)?.statusCode ?? 0, data: data)
        } catch let e as URLError where e.code == .cannotConnectToHost || e.code == .networkConnectionLost {
            return .failure(.engineNotRunning)
        } catch let e as URLError where e.code == .timedOut {
            return .failure(.engine(status: 0, code: "timeout", message: "hết thời gian chờ"))
        } catch {
            return .failure(.network(error.localizedDescription))
        }
    }

    nonisolated static func command(session: URLSession, port: Int, token: String, instruction: String,
                                    selection: String, context: String, app: String?) async -> Result<CommandResult, ClientError> {
        let req = EngineAPI.commandRequest(port: port, token: token, instruction: instruction, selection: selection, context: context, app: app)
        do {
            let (data, resp) = try await session.data(for: req)
            return EngineAPI.parseCommand(status: (resp as? HTTPURLResponse)?.statusCode ?? 0, data: data)
        } catch let e as URLError where e.code == .cannotConnectToHost || e.code == .networkConnectionLost {
            return .failure(.engineNotRunning)
        } catch let e as URLError where e.code == .timedOut {
            return .failure(.engine(status: 0, code: "timeout", message: "hết thời gian chờ"))
        } catch {
            return .failure(.network(error.localizedDescription))
        }
    }

    /// AX chỉ được đọc để học sau lần dán; không bao giờ dùng kết quả AX để quyết định có dán hay không.
    private func insertText(_ text: String, targetApp: String?, learn: Bool = false) async -> (PasteOutcome, pid_t?) {
        guard !text.isEmpty else { return (.nothingToPaste, nil) }
        await PasteTargetActivator.reactivateIfNeeded(target: targetApp)
        guard !Task.isCancelled else { return (.nothingToPaste, nil) }
        let frontmost = NSWorkspace.shared.frontmostApplication
        let typingMode = TypingMode(rawValue: defaults.string(forKey: "typingMode") ?? "") ?? .auto
        if typingMode.usesDirectTyping(frontmost: frontmost?.bundleIdentifier, directApps: defaults.stringArray(forKey: "typeDirectlyApps") ?? []) {
            let secure = PostedKeystroke.secureInput
            if !secure, PostedKeystroke.type(text) { return (.typed, frontmost?.processIdentifier) }
            _ = pasteboard.writeText(text, markerTypes: ClipboardInserter.markerTypes)
            return (.typingFailedTextLeftOnClipboard(secureInput: secure), nil)
        }

        var pastedTo: pid_t?
        let inserter = ClipboardInserter(pasteboard: pasteboard, sendPaste: { [self] in
            pastedTo = NSWorkspace.shared.frontmostApplication?.processIdentifier
            let anchor = learn && self.inPlaceLearningEnabled && PasteKeystroke.allowed()
                ? self.inPlaceCorrections.anchor(for: text) : nil
            let pasted = PasteKeystroke.send()
            if pasted, let anchor {
                self.inPlaceCorrections.monitor(anchor, isEnabled: { [weak self] in self?.inPlaceLearningEnabled ?? false },
                                                send: { [weak self] before, after in
                    _ = await self?.fetchCorrectionSuggestions(before: before, after: after)
                })
            }
            return pasted
        }, wait: { try? await Task.sleep(for: $0) })
        let outcome = await inserter.insert(text)
        return (outcome, pastedTo)
    }

    private var inPlaceLearningEnabled: Bool {
        hasLoadedSettings && cachedSettings.learnFromEdits && defaults.bool(forKey: "learnInPlace")
    }

    private func voiceActionError(_ actions: [String], pastedTo: pid_t?) async -> String? {
        guard cachedSettings.actionsEnabled,
              actions.contains(where: { $0 == "enter" || $0.hasPrefix("key:") }) else { return nil }
        try? await Task.sleep(for: .milliseconds(150)) // Để app xử lý sự kiện chèn trước phím lệnh.
        guard !Task.isCancelled else { return nil }
        guard let pastedTo, NSWorkspace.shared.frontmostApplication?.processIdentifier == pastedTo,
              !PostedKeystroke.secureInput else { return "Không gửi phím lệnh vì ô nhập đã đổi hoặc đang bảo mật" }
        var sentEnter = false
        for action in actions {
            if action == "enter" {
                guard !sentEnter else { continue }
                sentEnter = true
                guard ReturnKeystroke.send() else { return ErrorText.message(.enterKeystrokeFailed) }
            } else if action.hasPrefix("key:") {
                guard let chord = VoiceKeyCombo.resolve(String(action.dropFirst(4))) else { return "Tổ hợp phím lệnh không hợp lệ" }
                guard PostedKeystroke.send(chord) else { return "Không gửi được phím lệnh (kiểm tra quyền Trợ năng)" }
            }
        }
        return nil
    }

    private func finishExternalJob() {
        inflight = nil
        machine.finished(optionHeld: hotkeys.leftOptionHeldNow())
        updateTicking()
        refreshUI()
    }

    /// Câu vừa nói là lệnh sửa câu trước: xoá lùi phần khác nhau rồi chèn phần mới.
    private func deliverEdit(_ text: String, previous: LastInsertion) async -> OverlayState {
        let around = await Task.detached { AXCursor.read() }.value
        guard lastInsertion == previous, previous.pid == NSWorkspace.shared.frontmostApplication?.processIdentifier,
              !previous.cursorMoved(before: around?.before, after: around?.after) else {
            return .notice("Không sửa được vì con trỏ đã rời câu vừa nói")
        }
        lastInsertion = nil
        let edit = EditPlan(from: previous.text, to: text)
        guard !PostedKeystroke.secureInput, await BackspaceKeystroke.send(count: edit.deletions) else {
            return .error("Không sửa được câu vừa nói (kiểm tra quyền Trợ năng)")
        }
        let (outcome, pid) = await insertText(edit.insertion, targetApp: nil)
        let state = DictationDecision.overlay(after: outcome, planned: .notice(text.isEmpty ? "Đã xoá câu vừa nói" : "Đã sửa câu vừa nói"))
        guard case .notice = state else { return state }
        lastInsertion = LastInsertion(text: text, pid: pid ?? previous.pid, actions: [], at: Self.now)
        if let top = try? historyStore.list().entries.first, top.text == previous.text {
            if text.isEmpty { try? deleteHistory(id: top.id) } else {
                var edited = top
                edited.text = text
                _ = try? historyStore.replace(top, with: edited)
            }
        }
        lastSpokenTextMemory = text.isEmpty ? nil : text
        return state
    }

    private func deliver(_ result: Result<TranscribeResult, ClientError>, target: RecordingTarget) async {
        if case .success(let r) = result, r.isEdit, let previous = target.previous {
            retry.clear()
            retryTarget = nil
            let state = await deliverEdit(r.text, previous: previous)
            guard !Task.isCancelled else { return }
            lastError = LastErrorPolicy.after(overlay: state)
            overlay.show(state)
            playCue(lastError == nil ? .done : .error)
            finishExternalJob()
            return
        }
        let plan = DictationDecision.plan(for: result)
        if plan.clearRetry { retry.clear(); retryTarget = nil }
        var overlayState = plan.overlay
        var historyText = plan.insert
        if let text = plan.insert {
            if talkDraw.acceptsDictation {
                talkDraw.insertDictatedText(text)
                historyText = nil
            } else if screenshot.acceptsDictation {
                screenshot.insertDictatedText(text) // không dán vào ứng dụng ở phía sau
                screenshot.setDictationBadge(nil)
            } else if target.screenshotAnnotation {
                historyText = nil
                overlayState = .notice("Ảnh chụp đã đóng — không chèn bản ghi")
            } else {
                let (outcome, pid) = await insertText(text, targetApp: target.app, learn: true)
                overlayState = DictationDecision.overlay(after: outcome, planned: plan.overlay)
                if outcome.inserted, case .success(let r) = result {
                    lastInsertion = pid.flatMap { LastInsertion(text: text, pid: $0, actions: r.actions, at: Self.now) }
                    if let message = await voiceActionError(r.actions, pastedTo: pid) {
                        overlayState = .error(message)
                    } else if r.hookError != nil {
                        switch overlayState {
                        case .done: overlayState = .notice("Script hook lỗi, đã dùng chữ trước hook")
                        case .notice(let prior): overlayState = .notice("\(prior) · Script hook lỗi, đã dùng chữ trước hook")
                        default: break
                        }
                    }
                }
            }
        } else if case .success(let r) = result, !r.silence, cachedSettings.actionsEnabled, !r.degraded,
                  r.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  !target.screenshotAnnotation, !screenshot.isActive, !talkDraw.isActive {
            // Một câu chỉ chứa lệnh thoại không có chữ nào để chèn. Vẫn gửi phím nếu còn đúng app đích.
            let keys = r.actions.filter { $0.hasPrefix("key:") }
            if !keys.isEmpty {
                await PasteTargetActivator.reactivateIfNeeded(target: target.app)
                let frontmost = NSWorkspace.shared.frontmostApplication
                let pid = frontmost?.bundleIdentifier == target.app ? frontmost?.processIdentifier : nil
                if let message = await voiceActionError(keys, pastedTo: pid) { overlayState = .error(message) }
                else { overlayState = .done }
            }
        }
        guard !Task.isCancelled else {
            if case .success(let r) = result { discardAudio(r.audioId) }
            return
        }
        lastError = LastErrorPolicy.after(overlay: overlayState)
        if let text = historyText { lastSpokenTextMemory = text }
        recordHistoryIfNeeded(result: result, insertedText: historyText, app: target.app)
        // Engine cộng thống kê kể cả khi client tắt lịch sử.
        if plan.insert != nil { NotificationCenter.default.post(name: .vflowStatsMayHaveChanged, object: nil) }
        overlay.show(overlayState)
        playCue(lastError == nil ? .done : .error)
        finishExternalJob()
    }

    /// Kết quả Command Mode: `instruction` rỗng ⇒ không nghe thấy gì (đã dừng trước khi gọi `/v1/command`).
    private struct CommandDeliveryResult {
        var instruction: String
        var command: CommandResult?
        var audioMs: Int?
    }

    private func deliverCommand(_ result: Result<CommandDeliveryResult, ClientError>, target: RecordingTarget) async {
        switch result {
        case .failure(let e):
            lastError = ErrorText.message(e)
            overlay.show(.error(lastError!))
        case .success(let r):
            if r.instruction.isEmpty || r.command == nil {
                overlay.show(.notice(OverlayText.heardNothing))
                lastError = nil
            } else {
                let cmd = r.command!
                let (outcome, _) = await insertText(cmd.text, targetApp: target.app)
                guard !Task.isCancelled else { return }
                let overlayState = DictationDecision.overlay(after: outcome, planned: .done)
                lastError = LastErrorPolicy.after(overlay: overlayState)
                lastSpokenTextMemory = cmd.text
                overlay.show(overlayState)
                recordCommandHistory(instruction: r.instruction, command: cmd, audioMs: r.audioMs, app: target.app)
            }
        }
        playCue(lastError == nil ? .done : .error)
        finishExternalJob()
    }

    /// CHỈ lưu lệnh và kết quả — TUYỆT ĐỐI không lưu đoạn đang chọn (xem contract/engine-api.md,
    /// mục Command Mode).
    private func recordCommandHistory(instruction: String, command: CommandResult, audioMs: Int?, app: String?) {
        guard historyEnabled else { return }
        let entry = HistoryEntry(at: Date(), appBundleId: app, mode: "command:\(command.kind)",
                                 model: "", textRaw: instruction, text: command.text, audioMs: audioMs, totalMs: nil)
        do { try historyStore.append(entry) } catch {
            if lastError == nil { lastError = "Không ghi được lịch sử: \(error)" }
        }
    }

    /// Kết quả lỗi/im lặng không bao giờ vào lịch sử (`insertedText == nil` lúc đó). CHỈ lưu văn
    /// bản (text_raw, text, mode, app, model, audio_ms, timings) — tuyệt đối không có âm thanh.
    private func recordHistoryIfNeeded(result: Result<TranscribeResult, ClientError>, insertedText: String?, app: String?) {
        guard case .success(let r) = result else { return }
        // Không ghi mục lịch sử (Lịch sử tắt, kết quả rỗng/im lặng…) ⇒ `audio_id` (nếu có) trỏ vào hư vô: xoá.
        let decision = HistoryGate.decide(enabled: historyEnabled, insertedText: insertedText, audioId: r.audioId)
        discardAudio(decision.discardAudioId)
        guard decision.record else { return }
        let entry = HistoryEntry(at: Date(), appBundleId: app, mode: r.mode, model: r.model,
                                 textRaw: r.textRaw, text: r.text, audioMs: r.audioMs, totalMs: r.totalMs,
                                 degradedReason: r.degraded ? r.degradedReason : nil,
                                 audioId: r.audioId)
        do { try historyStore.append(entry) } catch {
            if lastError == nil { lastError = "Không ghi được lịch sử: \(error)" }
            discardAudio(r.audioId) // mục không được ghi ⇒ không ai trỏ tới bản ghi âm
        }
    }

    /// Xoá bản ghi âm không còn mục lịch sử nào trỏ tới — BEST-EFFORT, chạy nền, lỗi không ảnh hưởng luồng.
    private func discardAudio(_ audioId: String?) {
        guard let audioId else { return }
        Task {
            _ = await AudioDisposal.discard(audioId: audioId, delete: { await self.deleteAudioBestEffort(id: $0) })
        }
    }

    func setError(_ message: String, showOverlay: Bool) {
        lastError = message
        if showOverlay { overlay.show(.error(message)) }
        refreshUI()
    }

    var phase: HotkeyPhase { machine.phase }

    // MARK: lịch sử

    func listHistory(query: String?) throws -> HistoryStore.ReadResult { try historyStore.list(query: query) }

    /// Xoá một mục; có bản ghi âm đi kèm ⇒ dọn phía engine BEST-EFFORT (lỗi mạng không chặn việc
    /// xoá mục lịch sử — engine tự đuổi theo ngân sách/hạn ngày nếu lần dọn này không thành).
    func deleteHistory(id: String) throws {
        let removed = try historyStore.delete(id: id)
        if let audioId = removed?.audioId { Task { await deleteAudioBestEffort(id: audioId) } }
    }

    func clearHistory() throws {
        let removed = try historyStore.clearAll()
        let audioIds = removed.compactMap(\.audioId)
        guard !audioIds.isEmpty else { return }
        Task { for id in audioIds { await deleteAudioBestEffort(id: id) } }
    }

    // MARK: từ điển + gợi ý sửa (đọc-sửa-ghi qua `DictionaryOrchestration`)

    func fetchDictionary() async -> Result<[DictionaryEntry], ClientError> {
        switch resolvedPort() {
        case .failure(let e): return .failure(e)
        case .success(let port):
            switch readToken() {
            case .failure(let e): return .failure(e)
            case .success(let token): return await Self.requestDictionaryList(session: session, port: port, token: token)
            }
        }
    }

    func applyDictionaryChange(_ change: DictionaryChange) async -> Result<[DictionaryEntry], ClientError> {
        switch resolvedPort() {
        case .failure(let e): return .failure(e)
        case .success(let port):
            switch readToken() {
            case .failure(let e): return .failure(e)
            case .success(let token):
                let session = self.session // không bắt `self` (MainActor) vào closure @Sendable
                return await DictionaryOrchestration.applyChange(
                    change,
                    get: { await Self.requestDictionaryList(session: session, port: port, token: token) },
                    put: { entries in await Self.requestDictionaryPut(session: session, port: port, token: token, entries: entries) })
            }
        }
    }

    /// "Dạy từ bằng giọng" (V3) — đọc-sửa-ghi qua `DictionaryOrchestration.applyTeachWord` (đọc lại
    /// MỚI NHẤT trước khi ghi, không dùng danh sách tĩnh lúc mở sheet).
    func applyTeachWord(term: String, selectedVariants: [String]) async -> Result<[DictionaryEntry], ClientError> {
        switch resolvedPort() {
        case .failure(let e): return .failure(e)
        case .success(let port):
            switch readToken() {
            case .failure(let e): return .failure(e)
            case .success(let token):
                let session = self.session
                return await DictionaryOrchestration.applyTeachWord(
                    term: term, selectedVariants: selectedVariants,
                    get: { await Self.requestDictionaryList(session: session, port: port, token: token) },
                    put: { entries in await Self.requestDictionaryPut(session: session, port: port, token: token, entries: entries) })
            }
        }
    }

    func acceptSuggestion(_ suggestion: CorrectionSuggestion) async -> Result<[DictionaryEntry], ClientError> {
        switch resolvedPort() {
        case .failure(let e): return .failure(e)
        case .success(let port):
            switch readToken() {
            case .failure(let e): return .failure(e)
            case .success(let token):
                let session = self.session
                return await DictionaryOrchestration.acceptSuggestion(
                    suggestion,
                    get: { await Self.requestDictionaryList(session: session, port: port, token: token) },
                    put: { entries in await Self.requestDictionaryPut(session: session, port: port, token: token, entries: entries) })
            }
        }
    }

    func fetchCorrectionSuggestions(before: String, after: String) async -> Result<[CorrectionSuggestion], ClientError> {
        switch resolvedPort() {
        case .failure(let e): return .failure(e)
        case .success(let port):
            switch readToken() {
            case .failure(let e): return .failure(e)
            case .success(let token):
                return await Self.requestCorrections(session: session, port: port, token: token, before: before, after: after)
            }
        }
    }

    nonisolated static func requestDictionaryList(session: URLSession, port: Int, token: String) async -> Result<[DictionaryEntry], ClientError> {
        do {
            let (data, resp) = try await session.data(for: EngineAPI.dictionaryGetRequest(port: port, token: token))
            return EngineAPI.parseDictionaryList(status: (resp as? HTTPURLResponse)?.statusCode ?? 0, data: data)
        } catch {
            return .failure(.network(error.localizedDescription))
        }
    }

    nonisolated static func requestDictionaryPut(session: URLSession, port: Int, token: String, entries: [DictionaryEntry]) async -> Result<[DictionaryEntry], ClientError> {
        do {
            let (data, resp) = try await session.data(for: EngineAPI.dictionaryPutRequest(port: port, token: token, entries: entries))
            return EngineAPI.parseDictionaryList(status: (resp as? HTTPURLResponse)?.statusCode ?? 0, data: data)
        } catch {
            return .failure(.network(error.localizedDescription))
        }
    }

    nonisolated static func requestCorrections(session: URLSession, port: Int, token: String, before: String, after: String) async -> Result<[CorrectionSuggestion], ClientError> {
        do {
            let (data, resp) = try await session.data(for: EngineAPI.correctionsRequest(port: port, token: token, before: before, after: after))
            return EngineAPI.parseCorrections(status: (resp as? HTTPURLResponse)?.statusCode ?? 0, data: data)
        } catch {
            return .failure(.network(error.localizedDescription))
        }
    }

    // MARK: snippets (đọc-sửa-ghi qua `SnippetOrchestration`, giống từ điển)

    func fetchSnippets() async -> Result<[SnippetEntry], ClientError> {
        switch resolvedPort() {
        case .failure(let e): return .failure(e)
        case .success(let port):
            switch readToken() {
            case .failure(let e): return .failure(e)
            case .success(let token): return await Self.requestSnippetsList(session: session, port: port, token: token)
            }
        }
    }

    func applySnippetChange(_ change: SnippetChange) async -> Result<[SnippetEntry], ClientError> {
        switch resolvedPort() {
        case .failure(let e): return .failure(e)
        case .success(let port):
            switch readToken() {
            case .failure(let e): return .failure(e)
            case .success(let token):
                let session = self.session
                return await SnippetOrchestration.applyChange(
                    change,
                    get: { await Self.requestSnippetsList(session: session, port: port, token: token) },
                    put: { entries in await Self.requestSnippetsPut(session: session, port: port, token: token, entries: entries) })
            }
        }
    }

    nonisolated static func requestSnippetsList(session: URLSession, port: Int, token: String) async -> Result<[SnippetEntry], ClientError> {
        do {
            let (data, resp) = try await session.data(for: EngineAPI.snippetsGetRequest(port: port, token: token))
            return EngineAPI.parseSnippetList(status: (resp as? HTTPURLResponse)?.statusCode ?? 0, data: data)
        } catch {
            return .failure(.network(error.localizedDescription))
        }
    }

    nonisolated static func requestSnippetsPut(session: URLSession, port: Int, token: String, entries: [SnippetEntry]) async -> Result<[SnippetEntry], ClientError> {
        do {
            let (data, resp) = try await session.data(for: EngineAPI.snippetsPutRequest(port: port, token: token, entries: entries))
            return EngineAPI.parseSnippetList(status: (resp as? HTTPURLResponse)?.statusCode ?? 0, data: data)
        } catch {
            return .failure(.network(error.localizedDescription))
        }
    }

    // MARK: cài đặt đám mây (GET/PUT /v1/settings)

    func fetchSettings() async -> Result<AppSettings, ClientError> {
        switch resolvedPort() {
        case .failure(let e): return .failure(e)
        case .success(let port):
            switch readToken() {
            case .failure(let e): return .failure(e)
            case .success(let token):
                let r = await Self.requestSettingsGet(session: session, port: port, token: token)
                if case .success(let s) = r {
                    hasLoadedSettings = true
                    cachedSettings = s
                    if s.llmProvider == .local { await refreshLocalLlmAvailability() }
                }
                return r
            }
        }
    }

    func applySettingsPatch(_ patch: SettingsPatch) async -> Result<AppSettings, ClientError> {
        switch resolvedPort() {
        case .failure(let e): return .failure(e)
        case .success(let port):
            switch readToken() {
            case .failure(let e): return .failure(e)
            case .success(let token):
                let r = await Self.requestSettingsPut(session: session, port: port, token: token, patch: patch)
                if case .success(let s) = r {
                    hasLoadedSettings = true
                    cachedSettings = s
                    if s.llmProvider == .local { await refreshLocalLlmAvailability() }
                    NotificationCenter.default.post(name: .vflowSettingsChanged, object: self)
                }
                return r
            }
        }
    }

    nonisolated static func requestSettingsGet(session: URLSession, port: Int, token: String) async -> Result<AppSettings, ClientError> {
        do {
            let (data, resp) = try await session.data(for: EngineAPI.settingsGetRequest(port: port, token: token))
            return EngineAPI.parseSettings(status: (resp as? HTTPURLResponse)?.statusCode ?? 0, data: data)
        } catch {
            return .failure(.network(error.localizedDescription))
        }
    }

    nonisolated static func requestSettingsPut(session: URLSession, port: Int, token: String, patch: SettingsPatch) async -> Result<AppSettings, ClientError> {
        do {
            let (data, resp) = try await session.data(for: EngineAPI.settingsPutRequest(port: port, token: token, patch: patch))
            return EngineAPI.parseSettings(status: (resp as? HTTPURLResponse)?.statusCode ?? 0, data: data)
        } catch {
            return .failure(.network(error.localizedDescription))
        }
    }

    func translateHistory(text: String, target: String, formality: Tone) async -> Result<TranslationResult, ClientError> {
        guard TranslationValidation.isValidISOCode(target) else { return .failure(.engine(status: 400, code: "bad_request", message: "Mã ISO không hợp lệ")) }
        switch (resolvedPort(), readToken()) {
        case (.success(let port), .success(let token)):
            return await Self.requestTranslate(session: session, port: port, token: token, text: text, target: target, formality: formality)
        case (.failure(let error), _), (_, .failure(let error)): return .failure(error)
        }
    }

    nonisolated static func requestTranslate(session: URLSession, port: Int, token: String, text: String, target: String, formality: Tone) async -> Result<TranslationResult, ClientError> {
        do {
            let (data, response) = try await session.data(for: EngineAPI.translateRequest(port: port, token: token, text: text, target: target, formality: formality))
            return EngineAPI.parseTranslate(status: (response as? HTTPURLResponse)?.statusCode ?? 0, data: data)
        } catch { return .failure(.network(error.localizedDescription)) }
    }

    // MARK: đăng nhập

    /// Bản nhớ của `SMAppService.status`: mỗi lần hỏi thật chặn luồng gọi 0,2–0,4 giây, không được hỏi
    /// trong `statusModel` (dựng lại ở mỗi lượt đọc chính tả).
    private(set) var launchAtLogin = false

    private nonisolated static func readLaunchAtLogin() -> Bool { SMAppService.mainApp.status == .enabled }

    private func refreshLaunchAtLogin() {
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let enabled = Self.readLaunchAtLogin()
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    self?.launchAtLogin = enabled
                    self?.refreshUIIfChanged()
                }
            }
        }
    }

    func toggleLaunchAtLogin() {
        do {
            if Self.readLaunchAtLogin() { try SMAppService.mainApp.unregister() } else { try SMAppService.mainApp.register() }
        } catch {
            setError("Không đổi được “Bật khi đăng nhập”: \(error.localizedDescription)", showOverlay: true)
        }
        launchAtLogin = Self.readLaunchAtLogin()
        refreshUI()
    }

    // MARK: thống kê (GET/DELETE /v1/stats) — V2

    func fetchStats(weeks: Int = 16) async -> Result<StatsSummary, ClientError> {
        switch resolvedPort() {
        case .failure(let e): return .failure(e)
        case .success(let port):
            switch readToken() {
            case .failure(let e): return .failure(e)
            case .success(let token): return await Self.requestStats(session: session, port: port, token: token, weeks: weeks)
            }
        }
    }

    func deleteStats() async -> Result<Void, ClientError> {
        switch resolvedPort() {
        case .failure(let e): return .failure(e)
        case .success(let port):
            switch readToken() {
            case .failure(let e): return .failure(e)
            case .success(let token): return await Self.requestStatsDelete(session: session, port: port, token: token)
            }
        }
    }

    nonisolated static func requestStats(session: URLSession, port: Int, token: String, weeks: Int) async -> Result<StatsSummary, ClientError> {
        do {
            let (data, resp) = try await session.data(for: EngineAPI.statsRequest(port: port, token: token, weeks: weeks))
            return EngineAPI.parseStats(status: (resp as? HTTPURLResponse)?.statusCode ?? 0, data: data)
        } catch {
            return .failure(.network(error.localizedDescription))
        }
    }

    nonisolated static func requestStatsDelete(session: URLSession, port: Int, token: String) async -> Result<Void, ClientError> {
        do {
            let (data, resp) = try await session.data(for: EngineAPI.statsDeleteRequest(port: port, token: token))
            return EngineAPI.parseOk(status: (resp as? HTTPURLResponse)?.statusCode ?? 0, data: data)
        } catch {
            return .failure(.network(error.localizedDescription))
        }
    }

    // MARK: gợi ý từ điển (GET /v1/dictionary/suggestions, POST .../dismiss) — V2

    func fetchDictionarySuggestions() async -> Result<[DictionarySuggestion], ClientError> {
        switch resolvedPort() {
        case .failure(let e): return .failure(e)
        case .success(let port):
            switch readToken() {
            case .failure(let e): return .failure(e)
            case .success(let token): return await Self.requestDictionarySuggestions(session: session, port: port, token: token)
            }
        }
    }

    func dismissDictionarySuggestion(term: String) async -> Result<Void, ClientError> {
        switch resolvedPort() {
        case .failure(let e): return .failure(e)
        case .success(let port):
            switch readToken() {
            case .failure(let e): return .failure(e)
            case .success(let token): return await Self.requestDismissSuggestion(session: session, port: port, token: token, term: term)
            }
        }
    }

    nonisolated static func requestDictionarySuggestions(session: URLSession, port: Int, token: String) async -> Result<[DictionarySuggestion], ClientError> {
        do {
            let (data, resp) = try await session.data(for: EngineAPI.dictionarySuggestionsRequest(port: port, token: token))
            return EngineAPI.parseDictionarySuggestions(status: (resp as? HTTPURLResponse)?.statusCode ?? 0, data: data)
        } catch {
            return .failure(.network(error.localizedDescription))
        }
    }

    nonisolated static func requestDismissSuggestion(session: URLSession, port: Int, token: String, term: String) async -> Result<Void, ClientError> {
        do {
            let (data, resp) = try await session.data(for: EngineAPI.dictionarySuggestionDismissRequest(port: port, token: token, term: term))
            return EngineAPI.parseOk(status: (resp as? HTTPURLResponse)?.statusCode ?? 0, data: data)
        } catch {
            return .failure(.network(error.localizedDescription))
        }
    }

    // MARK: chẩn đoán (GET /v1/diagnostics) — V2

    func fetchDiagnostics() async -> Result<DiagnosticsInfo, ClientError> {
        switch resolvedPort() {
        case .failure(let e): return .failure(e)
        case .success(let port):
            switch readToken() {
            case .failure(let e): return .failure(e)
            case .success(let token):
                do {
                    let (data, resp) = try await session.data(for: EngineAPI.diagnosticsRequest(port: port, token: token))
                    return EngineAPI.parseDiagnostics(status: (resp as? HTTPURLResponse)?.statusCode ?? 0, data: data)
                } catch {
                    return .failure(.network(error.localizedDescription))
                }
            }
        }
    }

    // MARK: xuất/nhập (GET /v1/export, POST /v1/import) — V2

    func fetchExport(includeHistory: Bool) async -> Result<Data, ClientError> {
        switch resolvedPort() {
        case .failure(let e): return .failure(e)
        case .success(let port):
            switch readToken() {
            case .failure(let e): return .failure(e)
            case .success(let token):
                do {
                    let (data, resp) = try await session.data(for: EngineAPI.exportRequest(port: port, token: token, includeHistory: includeHistory))
                    return EngineAPI.validateExportResponse(status: (resp as? HTTPURLResponse)?.statusCode ?? 0, data: data)
                } catch {
                    return .failure(.network(error.localizedDescription))
                }
            }
        }
    }

    func sendImport(mode: ImportMode, data: Data) async -> Result<ImportApplied, ClientError> {
        switch resolvedPort() {
        case .failure(let e): return .failure(e)
        case .success(let port):
            switch readToken() {
            case .failure(let e): return .failure(e)
            case .success(let token):
                do {
                    let (respData, resp) = try await session.data(for: EngineAPI.importRequest(port: port, token: token, mode: mode, data: data))
                    return EngineAPI.parseImportResult(status: (resp as? HTTPURLResponse)?.statusCode ?? 0, data: respData)
                } catch {
                    return .failure(.network(error.localizedDescription))
                }
            }
        }
    }

    // MARK: xem chữ chạy trực tiếp (POST /v1/partial) — V2

    nonisolated static func requestPartial(session: URLSession, port: Int, token: String, pcm: Data, model: String? = nil) async -> Result<PartialResult, ClientError> {
        do {
            let (data, resp) = try await session.data(for: EngineAPI.partialRequest(port: port, token: token, pcm: pcm, model: model))
            return EngineAPI.parsePartial(status: (resp as? HTTPURLResponse)?.statusCode ?? 0, data: data)
        } catch {
            return .failure(.network(error.localizedDescription))
        }
    }

    // MARK: Dạy từ bằng giọng (POST /v1/teach) — V3

    func teach(pcm: Data) async -> Result<TeachResult, ClientError> {
        switch resolvedPort() {
        case .failure(let e): return .failure(e)
        case .success(let port):
            switch readToken() {
            case .failure(let e): return .failure(e)
            case .success(let token):
                do {
                    let (data, resp) = try await session.data(for: EngineAPI.teachRequest(port: port, token: token, pcm: pcm))
                    return EngineAPI.parseTeach(status: (resp as? HTTPURLResponse)?.statusCode ?? 0, data: data)
                } catch {
                    return .failure(.network(error.localizedDescription))
                }
            }
        }
    }

    // MARK: Lịch sử âm thanh (GET/DELETE /v1/audio*) — V3

    func fetchAudioHistory() async -> Result<AudioHistorySummary, ClientError> {
        switch resolvedPort() {
        case .failure(let e): return .failure(e)
        case .success(let port):
            switch readToken() {
            case .failure(let e): return .failure(e)
            case .success(let token):
                do {
                    let (data, resp) = try await session.data(for: EngineAPI.audioListRequest(port: port, token: token))
                    return EngineAPI.parseAudioList(status: (resp as? HTTPURLResponse)?.statusCode ?? 0, data: data)
                } catch {
                    return .failure(.network(error.localizedDescription))
                }
            }
        }
    }

    /// `data` audio/wav khi thành công — client KHÔNG BAO GIỜ ghi tệp này vào `~/.vflow` thật (chỉ
    /// tệp tạm 0600, xoá ngay sau khi phát xong — xem `AudioPlaybackController`).
    func fetchAudioClip(id: String) async -> Result<Data, ClientError> {
        switch resolvedPort() {
        case .failure(let e): return .failure(e)
        case .success(let port):
            switch readToken() {
            case .failure(let e): return .failure(e)
            case .success(let token):
                do {
                    let (data, resp) = try await session.data(for: EngineAPI.audioGetRequest(port: port, token: token, id: id))
                    return EngineAPI.parseAudioGet(status: (resp as? HTTPURLResponse)?.statusCode ?? 0, data: data)
                } catch {
                    return .failure(.network(error.localizedDescription))
                }
            }
        }
    }

    /// Xoá MỘT bản ghi âm phía engine, best-effort (lỗi không chặn gọi tiếp) — gọi khi xoá mục lịch
    /// sử/hết hạn, hoặc khi phát gặp 404 (bản đã mất, chỉ cần dọn tham chiếu phía client).
    @discardableResult
    private func deleteAudioBestEffort(id: String) async -> Bool {
        switch resolvedPort() {
        case .failure: return false
        case .success(let port):
            switch readToken() {
            case .failure: return false
            case .success(let token):
                do {
                    let (data, resp) = try await session.data(for: EngineAPI.audioDeleteOneRequest(port: port, token: token, id: id))
                    if case .success = EngineAPI.parseOk(status: (resp as? HTTPURLResponse)?.statusCode ?? 0, data: data) { return true }
                    return false
                } catch {
                    return false
                }
            }
        }
    }

    /// Nút "Xoá âm thanh của câu này" (menu chuột phải Lịch sử): xoá phía engine rồi xoá tham chiếu
    /// `audioId` khỏi mục lịch sử (client không chờ engine xong mới gọi — cả hai luôn best-effort,
    /// không để lại `audioId` trỏ tới bản ghi đã xoá dù engine có lỗi tạm thời).
    func deleteHistoryAudio(entryId: String, audioId: String) async {
        _ = await deleteAudioBestEffort(id: audioId)
        try? historyStore.clearAudioId(id: entryId)
    }

    func deleteAllAudioHistory() async -> Result<Int, ClientError> {
        switch resolvedPort() {
        case .failure(let e): return .failure(e)
        case .success(let port):
            switch readToken() {
            case .failure(let e): return .failure(e)
            case .success(let token):
                do {
                    let (data, resp) = try await session.data(for: EngineAPI.audioDeleteAllRequest(port: port, token: token))
                    return EngineAPI.parseAudioDeleteAll(status: (resp as? HTTPURLResponse)?.statusCode ?? 0, data: data)
                } catch {
                    return .failure(.network(error.localizedDescription))
                }
            }
        }
    }

    func fetchAudioExport() async -> Result<Data, ClientError> {
        switch resolvedPort() {
        case .failure(let e): return .failure(e)
        case .success(let port):
            switch readToken() {
            case .failure(let e): return .failure(e)
            case .success(let token):
                do {
                    let (data, resp) = try await session.data(for: EngineAPI.audioExportRequest(port: port, token: token))
                    return EngineAPI.parseAudioExport(status: (resp as? HTTPURLResponse)?.statusCode ?? 0, data: data)
                } catch {
                    return .failure(.network(error.localizedDescription))
                }
            }
        }
    }
}

/// Phát khi có gì đó khiến thẻ Thống kê có thể đã đổi (dictation vừa xong) — tab Thống kê làm mới
/// theo sự kiện này + `.onAppear` + cửa sổ lấy lại focus, KHÔNG poll liên tục (xem `StatsView`).
extension Notification.Name {
    static let vflowStatsMayHaveChanged = Notification.Name("org.aios.vflow.statsMayHaveChanged")
}
