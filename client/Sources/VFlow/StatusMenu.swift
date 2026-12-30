import AppKit
import VFlowCore

/// Biểu tượng menu bar và menu.
@MainActor
final class StatusMenu: NSObject, NSMenuDelegate {
    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    private unowned let controller: AppController
    private let menu = NSMenu()
    private lazy var fullScreenHost = FullScreenMenuHost()
    private var shownLabel: String?
    private var model = StatusModel.build(engineState: .stopped, configError: nil, lastError: nil,
                                          permissions: PermissionKind.allCases.map { PermissionItem(kind: $0, granted: false) },
                                          mode: .auto, canRetryLast: false, launchAtLogin: false, conflictWarning: nil,
                                          hotkeysActive: false)

    init(controller: AppController) {
        self.controller = controller
        super.init()
        menu.delegate = self
        menu.autoenablesItems = false
        item.menu = menu
        setStableAutosaveName()
        refresh(model)
    }

    /// Công tắc "Hiện biểu tượng trên thanh menu" (Cài đặt). Biểu tượng vẫn tồn tại, chỉ ẩn/hiện —
    /// app luôn có chỗ đứng chính ở cửa sổ chính + Dock.
    func setVisible(_ visible: Bool) { item.isVisible = visible }

    /// Khung cửa sổ THẬT của biểu tượng — dùng để dò bị che (notch/thanh menu đầy, xem
    /// `VFlowCore.MenuBarOcclusion`); `nil` khi AppKit chưa gán cửa sổ (vd. mới khởi động).
    var itemWindowFrame: NSRect? { item.button?.window?.frame }

    /// `autosaveName` ổn định để macOS nhớ vị trí biểu tượng qua các lần chạy (cơ chế "Preferred
    /// Position" không công khai, xem README mục Phím tắt/biểu tượng — chỉ đặt tên ổn định, KHÔNG
    /// tự ghi đè vị trí mò vào defaults, vì chưa kiểm chứng được cơ chế đó hoạt động đúng).
    func setStableAutosaveName() { item.autosaveName = "org.aios.vflow.statusItem" }

    /// Cùng một `StatusModel` với `StatusWindow`: menu và cửa sổ không bao giờ nói khác nhau.
    func refresh(_ model: StatusModel) {
        self.model = model
        let (symbol, badge, label) = iconState()
        guard label != shownLabel else { return } // mỗi nhãn ứng với đúng một biểu tượng
        shownLabel = label
        // Có logo thương hiệu đóng gói ⇒ dùng (logo + chấm trạng thái phủ góc, xem `BrandIcon`);
        // không có (vd. chạy `swift build` không qua `build-app.sh`) ⇒ rơi về SF Symbol cũ.
        let img = BrandIcon.statusImage(badge: badge) ?? {
            let i = NSImage(systemSymbolName: symbol, accessibilityDescription: label)
            i?.isTemplate = true
            return i
        }()
        item.button?.image = img
        item.button?.toolTip = label
        item.button?.setAccessibilityLabel(label)
    }

    private func iconState() -> (symbol: String, badge: MenuBarBadge, label: String) {
        switch controller.phase {
        case .recording: return ("mic.fill", .listening, "vflow: đang nghe")
        case .recordingLocked: return ("mic.fill", .listening, "vflow: đang nghe (đã khoá)")
        case .recordingCommand: return ("command", .command, "vflow: đang nghe lệnh")
        case .busy, .busyCommand: return ("waveform", .busy, "vflow: đang dịch")
        default: break
        }
        if model.conflictWarning != nil { return ("exclamationmark.triangle", .warning, "vflow: xung đột phím ⌥") }
        if model.missingPermissions.isEmpty == false || !model.hotkeysActive { return ("exclamationmark.triangle", .warning, "vflow: cần xử lý lỗi") }
        if model.models.contains(where: \.isUsable) { return ("mic", .none, "vflow: sẵn sàng") }
        if model.engineHasFailed { return ("exclamationmark.triangle", .warning, "vflow: engine lỗi") }
        if !model.models.isEmpty { return ("mic.badge.xmark", .warning, "vflow: engine chạy nhưng chưa có model sẵn sàng") }
        return ("mic.slash", .warning, "vflow: engine chưa sẵn sàng")
    }

    // Các hàm dưới cũng nhận sự kiện của menu con.
    func menuNeedsUpdate(_ menu: NSMenu) { if menu === self.menu { rebuild() } }
    func menuWillOpen(_ menu: NSMenu) { if let anchor = itemWindowFrame { fullScreenHost.adoptOpeningMenu(at: anchor) } }
    func menuDidClose(_ menu: NSMenu) { if menu === self.menu { fullScreenHost.release() } }

    private func rebuild() {
        menu.removeAllItems()
        Self.populate(menu, model: model, controller: controller)
        for case let submenu? in menu.items.map(\.submenu) { submenu.delegate = self }
    }

    /// Nội dung menu — dùng CHUNG cho biểu tượng thanh menu VÀ menu Dock (`applicationDockMenu`,
    /// xem `main.swift`) để hai nơi không bao giờ lệch mục/logic (xem mục 4a trong yêu cầu).
    static func populate(_ menu: NSMenu, model: StatusModel, controller: AppController) {
        // Dòng trạng thái đầu menu — cùng câu với thẻ trạng thái lớn ở Tổng quan (một nguồn duy nhất).
        menu.addItem(disabled("vflow — \(model.engineSummary)", symbol: statusLineSymbol(model)))
        if let w = model.conflictWarning { menu.addItem(disabled(w, symbol: "exclamationmark.triangle.fill")) }
        if let e = model.lastError { menu.addItem(disabled("Lỗi gần nhất: \(e)", symbol: "exclamationmark.triangle")) }
        menu.addItem(.separator())
        menu.addItem(action("Mở cửa sổ vflow", symbol: "macwindow") { [weak controller] in controller?.openStatusWindow() })
        menu.addItem(action("Chèn lại câu vừa rồi", symbol: "arrow.uturn.backward") { [weak controller] in controller?.reinsertLastSentence() })
        menu.addItem(action("Ghi nhanh vào Obsidian", symbol: "square.and.pencil") { [weak controller] in controller?.toggleQuickNote() })
        let undo = action("Hoàn tác huỷ lượt nói", symbol: "arrow.uturn.backward.circle") { [weak controller] in controller?.undoCancelledDictation() }
        undo.isEnabled = model.canUndoCancelledDictation
        menu.addItem(undo)
        menu.addItem(action(controller.talkDraw.isActive ? "Kết thúc vẽ và nói" : "Vẽ và nói", symbol: "pencil.line") { [weak controller] in controller?.toggleTalkDraw() })
        menu.addItem(action(controller.screenRecord.isActive ? "Dừng quay màn hình" : "Quay màn hình", symbol: "record.circle") { [weak controller] in controller?.toggleScreenRecord() })
        menu.addItem(action(controller.isRecordingMeeting ? "Dừng ghi cuộc họp" : "Ghi cuộc họp", symbol: "person.2") { [weak controller] in controller?.toggleMeeting() })
        menu.addItem(action(controller.readAloud.isActive ? "Dừng đọc to" : "Đọc to", symbol: "speaker.wave.2") { [weak controller] in controller?.toggleReadAloud() })
        menu.addItem(action("Chụp màn hình", symbol: "camera.viewfinder") { [weak controller] in controller?.startScreenshot(afterDelay: 0.3) })
        let again = action("Chụp lại vùng vừa chụp", symbol: "arrow.counterclockwise") { [weak controller] in controller?.repeatLastScreenshot(afterDelay: 0.3) }
        again.isEnabled = controller.hasLastScreenshotRegion
        menu.addItem(again)
        let timer = NSMenuItem(title: "Chụp màn hình hẹn giờ", action: nil, keyEquivalent: "")
        timer.image = NSImage(systemSymbolName: "timer", accessibilityDescription: nil)
        let timerMenu = NSMenu()
        for seconds in [3, 5, 10] {
            timerMenu.addItem(action("Sau \(seconds) giây") { [weak controller] in controller?.startScreenshotCountdown(seconds: seconds) })
        }
        timer.submenu = timerMenu
        menu.addItem(timer)
        if controller.pinnedScreenshotCount > 0 {
            menu.addItem(action("Đóng tất cả ảnh ghim (\(controller.pinnedScreenshotCount))", symbol: "pin.slash") { [weak controller] in controller?.closeAllPinnedScreenshots() })
        }
        if controller.screenshotHistoryEnabled {
            let recent = NSMenuItem(title: "Ảnh chụp gần đây", action: nil, keyEquivalent: "")
            recent.image = NSImage(systemSymbolName: "photo.on.rectangle", accessibilityDescription: nil)
            let sub = NSMenu()
            let items = controller.screenshotHistoryItems(limit: 8)
            if items.isEmpty { sub.addItem(disabled("Chưa có ảnh nào")) }
            let f = DateFormatter()
            f.dateFormat = "dd/MM HH:mm:ss"
            for it in items {
                sub.addItem(action("\(f.string(from: it.entry.date))  ·  \(ByteCountFormatter.string(fromByteCount: Int64(it.entry.bytes), countStyle: .file))") { [weak controller] in controller?.openScreenshotFile(it.url) })
            }
            sub.addItem(.separator())
            sub.addItem(action("Mở thư mục ảnh chụp") { [weak controller] in controller?.openScreenshotHistoryFolder() })
            recent.submenu = sub
            menu.addItem(recent)
        }

        let missing = model.missingPermissions
        if !missing.isEmpty || !model.hotkeysActive {
            menu.addItem(sectionHeader("Cần xử lý"))
            for p in missing {
                menu.addItem(action("Thiếu quyền \(p.kind.title) — mở Cài đặt…", symbol: "lock") { p.kind.request(); p.kind.openSettings() })
            }
            if missing.isEmpty && !model.hotkeysActive {
                menu.addItem(disabled("Chưa nghe được phím ⌥ (thử thoát và mở lại app sau khi cấp quyền)"))
            }
        }
        menu.addItem(.separator())

        menu.addItem(sectionHeader("Chế độ"))
        let settings = controller.cachedSettings
        let customID = controller.defaults.string(forKey: "customModeId")
        let localInstalled = controller.selectedLocalLlmInstalled
        for m in DictationMode.allCases where m != .translate {
            let privacy = ModeCloudLabel.text(m, provider: settings.llmProvider, cloudLlm: settings.cloudLlm)
            let it = action(m.title, symbol: privacy == ModeCloudLabel.cloud ? "cloud" : "lock.fill") { [weak controller] in controller?.mode = m }
            it.state = customID == nil && controller.mode == m ? .on : .off
            it.toolTip = privacy
            if let reason = ModeAvailability.disabledReason(m, provider: settings.llmProvider,
                                                             cloudLlm: settings.cloudLlm, localModelInstalled: localInstalled) {
                it.isEnabled = false
                it.toolTip = reason
            }
            menu.addItem(it)
        }
        let translationOff = ModeAvailability.disabledReason(.translate, provider: settings.llmProvider,
                                                              cloudLlm: settings.cloudLlm, localModelInstalled: localInstalled)
        var targets = [TranslationTarget.english.rawValue, TranslationTarget.chinese.rawValue]
        if !targets.contains(settings.translateTarget) { targets.append(settings.translateTarget) }
        for code in targets {
            let privacy = ModeCloudLabel.text(.translate, provider: settings.llmProvider, cloudLlm: settings.cloudLlm)
            let item = action(TranslationTarget.action(for: code), symbol: privacy == ModeCloudLabel.cloud ? "cloud" : "lock.fill") { [weak controller] in
                controller?.translate(to: code)
            }
            item.state = customID == nil && controller.mode == .translate && settings.translateTarget == code ? .on : .off
            item.toolTip = translationOff ?? privacy
            item.isEnabled = translationOff == nil
            menu.addItem(item)
        }
        for mode in settings.customModes {
            let item = action(mode.name, symbol: "slider.horizontal.3") { [weak controller] in
                controller?.defaults.set(mode.id, forKey: "customModeId")
            }
            item.state = customID == mode.id ? .on : .off
            item.toolTip = ModeCloudLabel.text(usesLlm: true, provider: settings.llmProvider, cloudLlm: settings.cloudLlm)
            if settings.llmProvider == .local, let reason = ModeAvailability.localDisabledReason(localInstalled) {
                item.isEnabled = false
                item.toolTip = reason
            }
            menu.addItem(item)
        }
        if translationOff != nil {
            menu.addItem(action("Thiết lập dịch ở Cài đặt…", symbol: "gearshape") { [weak controller] in controller?.openSettings(tab: .advanced) })
        }
        menu.addItem(.separator())

        let modelMenu = NSMenu()
        modelMenu.addItem(disabled("Model do engine chọn (cấu hình default_model)"))
        if model.models.isEmpty {
            modelMenu.addItem(disabled("Chưa đọc được /healthz"))
        } else {
            for m in model.models {
                modelMenu.addItem(disabled(EngineAPI.menuLine(m), symbol: m.isUsable ? "checkmark.circle" : "xmark.circle"))
            }
        }
        let modelItem = NSMenuItem(title: "Model", action: nil, keyEquivalent: "")
        modelItem.image = NSImage(systemSymbolName: "cpu", accessibilityDescription: nil)
        modelItem.submenu = modelMenu
        menu.addItem(modelItem)

        let retry = action("Thử lại lần cuối", symbol: "arrow.counterclockwise") { [weak controller] in controller?.retryLast() }
        retry.isEnabled = model.canRetryLast
        menu.addItem(retry)
        if model.engineHasFailed {
            menu.addItem(action("Khởi động lại engine", symbol: "arrow.clockwise") { [weak controller] in controller?.restartEngine() })
        }
        menu.addItem(.separator())

        menu.addItem(sectionHeader("Khác"))
        let login = action("Bật khi đăng nhập") { [weak controller] in controller?.toggleLaunchAtLogin() }
        login.state = model.launchAtLogin ? .on : .off
        menu.addItem(login)
        menu.addItem(action("Cài đặt…", symbol: "gearshape") { [weak controller] in controller?.openSettings() })
        if let tag = controller.updateChecker.available?.tagName {
            menu.addItem(action("Có bản vflow \(tag)…", symbol: "arrow.down.circle") { [weak controller] in
                controller?.openSettings(tab: .advanced)
            })
        }
        menu.addItem(action("Mở thư mục dữ liệu (~/.vflow)", symbol: "folder") { [weak controller] in controller?.openDataFolder() })
        menu.addItem(action("Hướng dẫn cấp quyền…", symbol: "questionmark.circle") { [weak controller] in controller?.openStatusWindow() })
        menu.addItem(.separator())
        menu.addItem(action("Thoát vflow", symbol: "power", key: "q") { NSApp.terminate(nil) })
    }

    /// Biểu tượng cho dòng trạng thái đầu menu — khớp cảm giác với huy hiệu thanh menu
    /// (`BrandIcon.statusImage`), không dựa vào `controller.phase` để tránh nhập nhằng với trạng
    /// thái đang ghi/dịch (dòng này chỉ nói engine/model, không nói đang ghi âm).
    private static func statusLineSymbol(_ model: StatusModel) -> String {
        if model.engineHasFailed || model.conflictWarning != nil { return "exclamationmark.triangle" }
        if model.models.contains(where: \.isUsable) { return "checkmark.circle" }
        return "ellipsis.circle"
    }

    /// Tiêu đề nhóm trong menu (macOS 14+: `NSMenuItem.sectionHeader`, chữ nhỏ không bấm được) —
    /// đỡ phải phân biệt mục nào thuộc mục nào chỉ bằng dấu phân cách.
    private static func sectionHeader(_ title: String) -> NSMenuItem { .sectionHeader(title: title) }

    private static func disabled(_ title: String, symbol: String? = nil) -> NSMenuItem {
        let it = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        it.isEnabled = false
        if let symbol { it.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil) }
        return it
    }

    private static func action(_ title: String, symbol: String? = nil, key: String = "", _ run: @escaping @MainActor () -> Void) -> NSMenuItem {
        let it = ClosureMenuItem(title: title, keyEquivalent: key, run: run)
        if let symbol { it.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil) }
        return it
    }
}

/// Cho menu của biểu tượng thanh menu hiện được khi app khác đang toàn màn hình.
///
/// macOS (đo trên bản 27) không đưa cửa sổ `NSMenu` của app có biểu tượng Dock sang màn hình toàn màn hình của app khác:
/// biểu tượng sáng lên nhưng không thấy menu. `NSPanel` không kích hoạt app thì sang được, và cửa sổ con đi theo cửa sổ
/// cha, nên gắn cửa sổ menu làm con của một panel vô hình.
@MainActor
private final class FullScreenMenuHost {
    private let panel: NSPanel = {
        let panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        panel.level = .popUpMenu
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        return panel
    }()

    /// Gọi từ `menuWillOpen`. Cửa sổ menu chỉ có mặt ở vòng lặp kế tiếp, lúc đó vòng lặp đang ở chế độ theo dõi menu.
    func adoptOpeningMenu(at anchor: NSRect) {
        panel.setFrame(NSRect(x: anchor.minX, y: anchor.minY, width: anchor.width, height: 1), display: false)
        panel.orderFrontRegardless()
        RunLoop.main.perform(inModes: [.eventTracking, .common]) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.panel.isVisible else { return }
                for window in NSApp.windows where window.level == .popUpMenu && window.isVisible && window.parent == nil && !(window is NSPanel) {
                    self.panel.addChildWindow(window, ordered: .above)
                }
            }
        }
    }

    func release() {
        panel.childWindows?.forEach(panel.removeChildWindow)
        panel.orderOut(nil)
    }
}

@MainActor
final class ClosureMenuItem: NSMenuItem {
    private let run: @MainActor () -> Void
    init(title: String, keyEquivalent: String, run: @escaping @MainActor () -> Void) {
        self.run = run
        super.init(title: title, action: #selector(fire), keyEquivalent: keyEquivalent)
        target = self
    }
    required init(coder: NSCoder) { fatalError("không dùng") }
    @objc private func fire() { run() }
}
