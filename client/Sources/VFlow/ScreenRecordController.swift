import AppKit
@preconcurrency import AVFoundation
@preconcurrency import ScreenCaptureKit
import UniformTypeIdentifiers
import VFlowCore

@MainActor
final class ScreenRecordController: NSObject {
    private enum Source {
        case display(ScreenRecordDisplay), region(ScreenRecordDisplay), window(CGWindowID, pid_t)
    }
    private enum Format: Int, CaseIterable {
        case studio, movie, gif
        var title: String {
            switch self {
            case .studio: "Quay rồi dựng · zoom, nền, webcam"
            case .movie: "MP4 · H.264"
            case .gif: "GIF · không có tiếng"
            }
        }
        var info: String {
            switch self {
            case .studio: "Dừng quay là mở trình dựng. Phím tắt được ghi để hiện lên hình; chữ gõ thường không bao giờ được ghi."
            case .movie: "Khi chọn micro, hãy dừng quay trước khi dùng đọc chính tả."
            case .gif: "GIF có thể rất nặng · tối đa \(ScreenRecordDimensions.gifMaxSeconds) giây, \(ScreenRecordDimensions.gifFPS) hình/giây, cạnh dài \(ScreenRecordDimensions.gifMaxEdge) px."
            }
        }
    }
    private struct Selection {
        let source: Source
        var rect: CGRect?
        let format: Format
        let systemAudio: Bool
        let microphone: Bool
        var camera: String?
        var keys = false
        var gif: Bool { format == .gif }
    }
    /// Việc làm với bản quay để dựng sau khi dừng.
    private enum Outcome { case keep, discard, restart }
    private struct Pending: Codable, Sendable {
        let id: UUID
        let destination: URL
        let gif: Bool
        /// Bản quay để dựng: tệp nằm trong thư mục dự án và giữ nguyên tên. `nil` ở nhật ký của bản vflow cũ.
        var studio: Bool?
        var movie: URL { stage("mp4") }
        var animation: URL { stage("gif") }

        private func stage(_ type: String) -> URL {
            destination.deletingLastPathComponent().appendingPathComponent(".vflow-\(id.uuidString).\(type)")
        }
    }
    private struct Publication: Sendable {
        let url: URL?
        let note: String?
        let retainJournal: Bool
    }

    private unowned let app: AppController
    private var state = ScreenRecordState()
    private var activeID: UUID?
    private var microphoneOwner: UUID?
    private var panel: ScreenRecordPanel?
    private var savePanel: NSSavePanel?
    private var clockLabel: NSTextField?
    private var pauseButton: NSButton?
    private var sourcePicker: NSPopUpButton?
    private var formatPicker: NSPopUpButton?
    private var systemButton: NSButton?
    private var micButton: NSButton?
    private var cameraPicker: NSPopUpButton?
    private var keysButton: NSButton?
    private var cameras: [AVCaptureDevice] = []
    private var camera: ScreenRecordCamera?
    private var bubble: ScreenRecordCameraBubble?
    private var inputRecorder: StudioInputRecorder?
    private var folder: StudioFolder?
    private var outcome = Outcome.keep
    private var infoLabel: NSTextField?
    private var nextButton: NSButton?
    private var sources: [Source] = []
    private var selection: Selection?
    private var capture: ScreenRecordCapture?
    private var current: Pending?
    private var timeline: ScreenRecordTimeline?
    private var timer: Timer?
    private var sleepObserver: NSObjectProtocol?
    private var work: Task<Void, Never>?
    private var sourceCheck: Task<Void, Never>?
    private var sourceCheckAt: Double = 0
    private var monitoringStartedAt: Double = 0
    private var shutdownWaiters: [UUID: CheckedContinuation<Void, Never>] = [:]
    private var shuttingDown = false

    private static let pendingKey = "screenRecordPendingFiles"
    private static let quitNoteKey = "screenRecordQuitNote"
    private static let formatKey = "screenRecordFormat"
    private static let systemKey = "screenRecordSystemAudio"
    private static let micKey = "screenRecordMicrophone"
    private static let cameraKey = "screenRecordCamera"
    private static let keysKey = "screenRecordKeys"

    init(app: AppController) { self.app = app }
    var isActive: Bool { state.phase != .idle }
    var reservesMicrophone: Bool { microphoneOwner != nil }

    func toggle() {
        switch state.phase {
        case .idle: choose()
        case .selecting: cancel()
        case .starting, .recording, .paused: stop()
        case .finishing: break
        }
    }

    func cancel() {
        if state.phase == .selecting {
            _ = state.apply(.close)
            clearControls()
        } else { stop() } // Với bản đang ghi, nút hủy không xóa phần đã quay.
    }

    func finishForShutdown() async {
        shuttingDown = true
        if state.phase == .selecting { cancel() }
        else { stop(reason: "vflow đang thoát.") }
        guard state.phase == .finishing else { return }
        let id = UUID()
        await withCheckedContinuation { continuation in
            shutdownWaiters[id] = continuation
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(10))
                guard let self, let stale = self.shutdownWaiters.removeValue(forKey: id) else { return }
                self.app.defaults.set("Quay màn hình chưa chốt kịp khi thoát. vflow sẽ kiểm tra phần còn lại trong lần mở sau.", forKey: Self.quitNoteKey)
                stale.resume()
            }
        }
    }

    func recoverInterruptedRecording() {
        let pending = loadPending()
        let note = app.defaults.string(forKey: Self.quitNoteKey)
        app.defaults.removeObject(forKey: Self.quitNoteKey)
        if let note { app.overlay.show(.notice(note)) }
        guard !pending.isEmpty else { return }
        Task { [weak self] in
            for item in pending {
                let result = await Self.publish(item, reason: "Lượt quay trước bị gián đoạn.", tryGIF: item.gif)
                guard let self else { return }
                if !result.retainJournal { self.forget(item.id) }
                self.show(result)
            }
        }
    }

    private func choose() {
        guard ScreenRecordPermission.ensure(defaults: app.defaults), state.apply(.select) else { return }
        let id = UUID()
        activeID = id
        // Gọi bằng phím tắt khi app khác đang đứng trước: macOS có thể không cho vflow lên trước, nên bảng phải tự hiện được.
        let panel = ScreenRecordPanel(contentRect: .zero, styleMask: [.titled, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.title = "Quay màn hình"
        panel.level = .floating
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.onEscape = { [weak self] in self?.cancel() }
        let source = NSPopUpButton(frame: .zero, pullsDown: false)
        source.addItem(withTitle: "Đang tìm màn hình và cửa sổ…")
        source.isEnabled = false
        let format = NSPopUpButton(frame: .zero, pullsDown: false)
        format.addItems(withTitles: Format.allCases.map(\.title))
        format.selectItem(at: Format(rawValue: app.defaults.integer(forKey: Self.formatKey))?.rawValue ?? 0)
        format.target = self
        format.action = #selector(updateFormat)
        let system = NSButton(checkboxWithTitle: "Tiếng máy", target: nil, action: nil)
        system.state = app.defaults.bool(forKey: Self.systemKey) ? .on : .off
        let mic = NSButton(checkboxWithTitle: "Micro mặc định", target: nil, action: nil)
        mic.state = app.defaults.bool(forKey: Self.micKey) ? .on : .off
        let keys = NSButton(checkboxWithTitle: "Phím tắt", target: nil, action: nil)
        keys.state = app.defaults.object(forKey: Self.keysKey) as? Bool ?? true ? .on : .off
        cameras = ScreenRecordCamera.devices()
        let camera = NSPopUpButton(frame: .zero, pullsDown: false)
        camera.addItems(withTitles: ["Không quay webcam"] + cameras.map { "Webcam: \($0.localizedName)" })
        if let saved = app.defaults.string(forKey: Self.cameraKey), let index = cameras.firstIndex(where: { $0.uniqueID == saved }) { camera.selectItem(at: index + 1) }
        let info = NSTextField(labelWithString: "")
        info.maximumNumberOfLines = 3
        info.lineBreakMode = .byWordWrapping
        let next = NSButton(title: "Tiếp tục…", target: self, action: #selector(chooseSource))
        next.isEnabled = false
        next.keyEquivalent = "\r"
        let cancel = NSButton(title: "Hủy", target: self, action: #selector(cancelSelection))
        cancel.keyEquivalent = "\u{1b}"
        let stack = NSStackView(views: [source, format, camera, NSStackView(views: [mic, system, keys]), info, NSStackView(views: [cancel, next])])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 10
        panel.place(stack, width: 530)
        source.widthAnchor.constraint(lessThanOrEqualTo: stack.widthAnchor).isActive = true
        info.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        sourcePicker = source
        formatPicker = format
        systemButton = system
        micButton = mic
        cameraPicker = camera
        keysButton = keys
        infoLabel = info
        nextButton = next
        self.panel = panel
        updateFormat()
        panel.center()
        panel.makeKeyAndOrderFront(nil)
        panel.orderFrontRegardless()

        work = Task { [weak self] in
            do {
                let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
                guard !Task.isCancelled, let self, self.activeID == id else { return }
                var items: [Source] = []
                var titles: [String] = []
                for screen in NSScreen.screens.compactMap(ScreenRecordDisplay.init) where content.displays.contains(where: { $0.displayID == screen.id }) {
                    items += [.display(screen), .region(screen)]
                    titles += ["Màn hình: \(screen.name)", "Chọn vùng trên: \(screen.name)"]
                }
                for window in content.windows where window.isOnScreen && window.windowLayer == 0 && window.frame.width >= 4 && window.frame.height >= 4 {
                    guard let owner = window.owningApplication, owner.processID != getpid() else { continue }
                    items.append(.window(window.windowID, owner.processID))
                    let title = window.title.map { " — \($0)" } ?? ""
                    titles.append("Cửa sổ: \(owner.applicationName)\(title)")
                }
                self.sources = items
                source.removeAllItems()
                source.addItems(withTitles: titles.enumerated().map { "\($0.offset + 1). \($0.element)" })
                source.isEnabled = !items.isEmpty
                next.isEnabled = !items.isEmpty
                if items.isEmpty { info.stringValue = "Không tìm thấy nguồn quay nào." }
            } catch {
                guard !Task.isCancelled, let self, self.activeID == id else { return }
                info.stringValue = "Không lấy được nguồn quay: \(error.localizedDescription)"
            }
        }
    }

    private var chosenFormat: Format { formatPicker.flatMap { Format(rawValue: $0.indexOfSelectedItem) } ?? .studio }

    @objc private func updateFormat() {
        let format = chosenFormat
        systemButton?.isEnabled = format != .gif
        micButton?.isEnabled = format != .gif
        cameraPicker?.isEnabled = format == .studio && !cameras.isEmpty
        keysButton?.isEnabled = format == .studio
        infoLabel?.stringValue = format.info
    }

    @objc private func cancelSelection() { cancel() }

    @objc private func chooseSource() {
        guard state.phase == .selecting, let index = sourcePicker?.indexOfSelectedItem, sources.indices.contains(index) else { return }
        let format = chosenFormat, cameraIndex = (cameraPicker?.indexOfSelectedItem ?? 0) - 1
        let camera = cameras.indices.contains(cameraIndex) ? cameras[cameraIndex].uniqueID : nil
        app.defaults.set(format.rawValue, forKey: Self.formatKey)
        app.defaults.set(systemButton?.state == .on, forKey: Self.systemKey)
        app.defaults.set(micButton?.state == .on, forKey: Self.micKey)
        app.defaults.set(keysButton?.state == .on, forKey: Self.keysKey)
        app.defaults.set(camera, forKey: Self.cameraKey)
        let choice = Selection(source: sources[index], format: format, systemAudio: format != .gif && systemButton?.state == .on,
                               microphone: format != .gif && micButton?.state == .on,
                               camera: format == .studio ? camera : nil, keys: format == .studio && keysButton?.state == .on)
        if case .region(let display) = choice.source { pickRegion(display, choice: choice) }
        else { proceed(choice) }
    }

    private func proceed(_ choice: Selection) {
        guard choice.format == .studio else { return chooseSaveLocation(choice) }
        panel?.orderOut(nil)
        panel = nil
        do {
            let folder = try StudioFolder.create(named: StudioFolder.dateName("Bản quay"))
            try JSONEncoder().encode(StudioFolder.Recording(microphone: choice.microphone, systemAudio: choice.systemAudio)).write(to: folder.recording)
            self.folder = folder
            app.hideMainWindow()
            begin(choice, destination: folder.screen)
        } catch {
            cancel()
            app.setError("Không tạo được dự án quay: \(error.localizedDescription)", showOverlay: true)
        }
    }

    private func pickRegion(_ display: ScreenRecordDisplay, choice: Selection) {
        guard display.isAvailable else { infoLabel?.stringValue = "Màn hình đã thay đổi; chọn lại nguồn quay."; return }
        panel?.orderOut(nil)
        let panel = ScreenRecordPanel(contentRect: display.frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.setFrame(display.frame, display: false)
        panel.level = .screenSaver
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.onEscape = { [weak self] in self?.cancel() }
        let region = ScreenRecordRegionView(frame: CGRect(origin: .zero, size: display.frame.size)) { [weak self] rect in
            var choice = choice
            choice.rect = ScreenRecordDimensions.sourceRect(selection: rect, display: display.frame)
            if choice.rect != nil { self?.proceed(choice) }
        }
        let hint = NSTextField(labelWithString: "Kéo để chọn vùng quay · Esc để hủy")
        hint.backgroundColor = .black
        hint.drawsBackground = true
        hint.textColor = .white
        hint.translatesAutoresizingMaskIntoConstraints = false
        region.addSubview(hint)
        NSLayoutConstraint.activate([hint.centerXAnchor.constraint(equalTo: region.centerXAnchor),
                                     hint.topAnchor.constraint(equalTo: region.topAnchor, constant: display.frame.maxY - display.visibleFrame.maxY + 24)])
        panel.contentView = region
        self.panel = panel
        panel.makeKeyAndOrderFront(nil)
    }

    private func chooseSaveLocation(_ choice: Selection) {
        guard savePanel == nil else { return }
        panel?.orderOut(nil)
        panel = nil
        let dialog = NSSavePanel()
        dialog.title = "Chọn nơi lưu bản quay"
        dialog.allowedContentTypes = [choice.gif ? .gif : .mpeg4Movie]
        dialog.canCreateDirectories = true
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd-HHmmss"
        dialog.nameFieldStringValue = "vflow-\(formatter.string(from: Date()))"
        let fm = FileManager.default
        let defaultDirectory = fm.homeDirectoryForCurrentUser.appendingPathComponent("Movies/vflow", isDirectory: true)
        do {
            try fm.createDirectory(at: defaultDirectory, withIntermediateDirectories: true)
            dialog.directoryURL = defaultDirectory
        } catch {
            dialog.message = "Không mở được thư mục mặc định Movies/vflow. Hãy chọn thư mục khác."
        }
        NSApp.activate()
        savePanel = dialog
        dialog.begin { [weak self] response in
            guard let self, self.savePanel === dialog else { return }
            self.savePanel = nil
            if response == .OK, let url = dialog.url { self.begin(choice, destination: url) }
            else { self.cancel() }
        }
    }

    private func begin(_ choice: Selection, destination: URL) {
        guard let id = activeID, state.apply(.start) else { return }
        selection = choice
        if choice.microphone {
            guard !reservesMicrophone, app.machine.phase == .idle, !app.meeting.isActive else {
                stop(reason: "Micro đang bận. Dừng đọc chính tả hoặc ghi cuộc họp rồi thử lại.")
                return
            }
            microphoneOwner = id
        }
        showControls()
        work = Task { [weak self] in
            guard let self else { return }
            do {
                if choice.microphone {
                    let permission = AVCaptureDevice.authorizationStatus(for: .audio)
                    var allowed = permission == .authorized
                    if permission == .notDetermined, PermissionKind.promptsEnabled { allowed = await AVCaptureDevice.requestAccess(for: .audio) }
                    guard allowed else { throw ScreenRecordIssue.message("Chưa cấp quyền Micro. Hãy cấp quyền hoặc quay không có micro.") }
                }
                if let deviceID = choice.camera {
                    guard await ScreenRecordCamera.hasAccess() else { throw ScreenRecordIssue.message("Chưa cấp quyền Camera. Hãy bật vflow ở Cài đặt hệ thống › Quyền riêng tư & Bảo mật › Camera, hoặc quay không có webcam.") }
                    let camera = ScreenRecordCamera()
                    self.camera = camera
                    try await camera.start(deviceID: deviceID)
                    guard !Task.isCancelled, self.activeID == id else { return }
                    self.bubble = ScreenRecordCameraBubble(session: camera.session, on: (NSScreen.main ?? NSScreen.screens[0]).visibleFrame)
                }
                if choice.format == .studio {
                    for seconds in [3, 2, 1] {
                        self.clockLabel?.stringValue = "Bắt đầu sau \(seconds)…"
                        try await Task.sleep(for: .seconds(1))
                    }
                    self.clockLabel?.stringValue = "Đang mở nguồn…"
                }
                let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
                guard !Task.isCancelled, self.activeID == id else { return }
                let filter = try self.filter(choice.source, in: content)
                let size = choice.rect?.size ?? filter.contentRect.size
                guard let dimensions = ScreenRecordDimensions(width: size.width, height: size.height,
                                                              pointPixelScale: Double(filter.pointPixelScale),
                                                              maxEdge: choice.gif ? ScreenRecordDimensions.gifMaxEdge : ScreenRecordDimensions.mp4MaxEdge) else {
                    throw ScreenRecordIssue.message("Vùng quay quá nhỏ hoặc không còn hợp lệ.")
                }
                let studio = choice.format == .studio
                let pending = Pending(id: id, destination: destination, gif: choice.gif, studio: studio)
                let options = ScreenRecordCapture.Options(dimensions: dimensions, fps: choice.gif ? ScreenRecordDimensions.gifFPS : studio ? 60 : 30,
                                                          systemAudio: choice.systemAudio, microphone: choice.microphone,
                                                          maxSeconds: choice.gif ? Double(ScreenRecordDimensions.gifMaxSeconds) : nil,
                                                          layered: studio, cameraURL: self.camera == nil ? nil : self.folder?.camera)
                let capture = try ScreenRecordCapture(filter: filter, sourceRect: choice.rect, options: options, url: pending.movie,
                    onFirstFrame: { [weak self] time in Task { @MainActor in self?.receiveFirstFrame(at: time, id: id) } },
                    onIssue: { [weak self] error in Task { @MainActor in
                        guard let self, self.activeID == id else { return }; self.stop(reason: error)
                    } })
                try self.remember(pending)
                self.current = pending
                self.capture = capture
                if let camera = self.camera { capture.attach(camera) }
                self.monitoringStartedAt = ScreenRecordCapture.now()
                self.startMonitoring()
                if choice.microphone { self.app.readAloud.stop() }
                try await capture.start()
            } catch {
                guard !Task.isCancelled, self.activeID == id else { return }
                self.stop(reason: "Không bắt đầu được lượt quay: \(error.localizedDescription)")
            }
        }
    }

    private func filter(_ source: Source, in content: SCShareableContent) throws -> SCContentFilter {
        switch source {
        case .display(let screen), .region(let screen):
            guard screen.isAvailable, let display = content.displays.first(where: { $0.displayID == screen.id }) else { break }
            return try ScreenRecordDisplay.filter(display: display, content: content)
        case .window(let id, let pid):
            guard let window = content.windows.first(where: { $0.windowID == id && $0.owningApplication?.processID == pid }) else { break }
            return SCContentFilter(desktopIndependentWindow: window)
        }
        throw ScreenRecordIssue.message("Nguồn quay đã đóng, đổi kích thước hoặc bị ngắt kết nối.")
    }

    /// Vùng đang quay theo toạ độ màn hình gốc trên-trái.
    private func capturedArea(_ choice: Selection) -> CGRect? {
        switch choice.source {
        case .display(let screen): return CGDisplayBounds(screen.id)
        case .region(let screen):
            let bounds = CGDisplayBounds(screen.id)
            return choice.rect.map { $0.offsetBy(dx: bounds.minX, dy: bounds.minY) }
        case .window(let id, _):
            let info = (CGWindowListCopyWindowInfo([.optionIncludingWindow], id) as? [[CFString: Any]])?.first?[kCGWindowBounds]
            return (info as? NSDictionary).flatMap { CGRect(dictionaryRepresentation: $0) }
        }
    }

    private func showControls() {
        let panel = ScreenRecordPanel(contentRect: .zero, styleMask: [.titled, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.title = "Quay màn hình · vflow"
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.hidesOnDeactivate = false
        let clock = NSTextField(labelWithString: "Đang mở nguồn…")
        clock.font = .monospacedDigitSystemFont(ofSize: 14, weight: .medium)
        let pause = NSButton(title: "Tạm dừng", target: self, action: #selector(togglePause))
        pause.isEnabled = false
        let stop = NSButton(title: "Dừng và lưu", target: self, action: #selector(stopPressed))
        var views: [NSView] = [clock, pause, stop]
        let studio = selection?.format == .studio
        if studio {
            stop.title = "Dừng và dựng"
            views += [NSButton(title: "Làm lại từ đầu", target: self, action: #selector(restartPressed)), NSButton(title: "Bỏ", target: self, action: #selector(discardPressed))]
        }
        let stack = NSStackView(views: views)
        stack.orientation = .horizontal
        stack.spacing = 8
        panel.place(stack, width: studio ? 590 : 378)
        // Giữa mép dưới: đặt giữa màn hình thì che đúng chỗ người dùng định quay.
        if let area = (NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main)?.visibleFrame {
            panel.setFrameOrigin(NSPoint(x: area.midX - panel.frame.width / 2, y: area.minY + 20))
        }
        panel.orderFrontRegardless()
        self.panel = panel
        clockLabel = clock
        pauseButton = pause
    }

    private func receiveFirstFrame(at time: Double, id: UUID) {
        guard activeID == id, state.apply(.ready) else { return }
        timeline = ScreenRecordTimeline(origin: time)
        pauseButton?.isEnabled = true
        if let choice = selection, let folder {
            inputRecorder = StudioInputRecorder(folder: folder, keys: choice.keys, area: { [weak self] in self?.capturedArea(choice) },
                                                mediaTime: { [weak self] in self?.timeline?.mediaTime(for: $0) })
        }
        tick()
    }

    @objc private func togglePause() {
        let now = ScreenRecordCapture.now()
        if state.apply(.pause) {
            timeline?.pause(at: now)
            capture?.setPaused(true, at: now)
            pauseButton?.title = "Tiếp tục"
        } else if state.apply(.resume) {
            timeline?.resume(at: now)
            capture?.setPaused(false, at: now)
            pauseButton?.title = "Tạm dừng"
        }
        tick()
    }

    private func startMonitoring() {
        sourceCheckAt = ScreenRecordCapture.now()
        timer = Timer.scheduledTimer(withTimeInterval: 0.2, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
        sleepObserver = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.stop(reason: "Máy chuyển sang chế độ ngủ.") }
        }
    }

    private func tick() {
        let now = ScreenRecordCapture.now()
        if state.phase == .starting, now - monitoringStartedAt > 10 {
            stop(reason: "Không nhận được khung hình từ nguồn quay trong 10 giây.")
            return
        }
        if let timeline {
            let elapsed = timeline.elapsed(at: now)
            capture?.keepAlive(at: now)
            let seconds = Int(elapsed)
            let clock = String(format: "%02d:%02d:%02d", seconds / 3600, seconds / 60 % 60, seconds % 60)
            clockLabel?.stringValue = (state.phase == .paused ? "Tạm dừng · " : "Đang quay · ") + clock
            if selection?.gif == true, elapsed >= Double(ScreenRecordDimensions.gifMaxSeconds) { stop(); return }
        }
        guard let selection else { return }
        switch selection.source {
        case .display(let screen), .region(let screen):
            if !screen.isAvailable { stop(reason: "Màn hình quay đã bị ngắt kết nối hoặc đổi kích thước.") }
        case .window(let windowID, let pid):
            guard now >= sourceCheckAt + 3, sourceCheck == nil else { return }
            sourceCheckAt = now
            let id = activeID
            sourceCheck = Task { [weak self] in
                let content = try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
                guard !Task.isCancelled, let self, self.activeID == id else { return }
                self.sourceCheck = nil
                if let content, !content.windows.contains(where: { $0.windowID == windowID && $0.owningApplication?.processID == pid }) {
                    self.stop(reason: "Cửa sổ đang quay đã đóng.")
                }
            }
        }
    }

    @objc private func stopPressed() { stop() }

    @objc private func restartPressed() {
        outcome = .restart
        stop()
    }

    @objc private func discardPressed() {
        outcome = .discard
        stop()
    }

    private func stop(reason: String? = nil) {
        guard let id = activeID, state.apply(.stop) else { return }
        timer?.invalidate()
        timer = nil
        work?.cancel()
        sourceCheck?.cancel()
        sourceCheck = nil
        if let sleepObserver { NSWorkspace.shared.notificationCenter.removeObserver(sleepObserver); self.sleepObserver = nil }
        clockLabel?.stringValue = "Đang chốt tệp…"
        pauseButton?.isEnabled = false
        inputRecorder?.finish()
        inputRecorder = nil
        bubble?.close()
        bubble = nil
        camera?.stop()
        camera = nil
        guard let capture, let pending = current else {
            if microphoneOwner == id { microphoneOwner = nil }
            finishUI(.init(url: nil, note: reason ?? "Đã dừng trước khi nhận được hình.", retainJournal: false))
            return
        }
        let now = ScreenRecordCapture.now()
        capture.finish(at: now) { [weak self] writerNote in
            Task { @MainActor in
                let interruptions = [reason, writerNote].compactMap { $0 }
                let result = await Self.publish(pending, reason: interruptions.isEmpty ? nil : interruptions.joined(separator: " "), tryGIF: pending.gif)
                guard let self else { return }
                if !result.retainJournal { self.forget(id) }
                self.finishUI(result)
            }
        }
        Task { await capture.stopStream() }
        if microphoneOwner == id {
            Task { [weak self] in
                await capture.stopMicrophone()
                if self?.microphoneOwner == id { self?.microphoneOwner = nil }
            }
        }
    }

    private func finishUI(_ result: Publication) {
        guard state.apply(.close) else { return }
        let folder = folder, outcome = outcome, choice = selection
        clearControls()
        if let folder {
            let kept = outcome == .keep && result.url != nil
            // Bỏ thì đưa vào Thùng rác, lỡ tay còn lấy lại được; thư mục chưa có hình thì xoá hẳn.
            if !kept, !result.retainJournal {
                if result.url == nil { try? FileManager.default.removeItem(at: folder.url) } else { NSWorkspace.shared.recycle([folder.url]) }
            }
            if outcome == .restart, let choice, !shuttingDown {
                Task { [weak self] in
                    // Micro đóng ở hàng đợi riêng; lượt mới phải chờ nó nhả hẳn.
                    for _ in 0..<100 where self?.reservesMicrophone == true { try? await Task.sleep(for: .milliseconds(50)) }
                    guard let self, !self.shuttingDown, self.state.apply(.select) else { return }
                    self.activeID = UUID()
                    self.proceed(choice)
                }
            } else if kept, !shuttingDown {
                if let note = result.note { app.overlay.show(.notice(note)) }
                app.openStudio(folder)
            } else if outcome == .keep { show(result) }
        } else { show(result) }
        let waiters = shutdownWaiters.values
        shutdownWaiters = [:]
        for waiter in waiters { waiter.resume() }
    }

    private func clearControls() {
        activeID = nil
        work?.cancel()
        work = nil
        let save = savePanel
        savePanel = nil
        save?.cancel(nil)
        panel?.orderOut(nil)
        panel = nil
        current = nil
        capture = nil
        timeline = nil
        selection = nil
        clockLabel = nil
        pauseButton = nil
        sources.removeAll()
        sourcePicker = nil
        formatPicker = nil
        systemButton = nil
        micButton = nil
        cameraPicker = nil
        keysButton = nil
        cameras = []
        folder = nil
        outcome = .keep
        nextButton = nil
        infoLabel = nil
    }

    private func show(_ result: Publication) {
        let detail: String
        if let url = result.url {
            detail = [result.note, "Đã lưu: \(url.lastPathComponent)"].compactMap { $0 }.joined(separator: " ")
        } else { detail = result.note ?? "Không có bản quay hợp lệ để lưu." }
        if shuttingDown { app.defaults.set(detail, forKey: Self.quitNoteKey) }
        else if result.url != nil, result.note == nil { app.overlay.show(.notice(detail)) }
        else { app.setError(detail, showOverlay: true) }
    }

    private func loadPending() -> [Pending] {
        guard let data = app.defaults.data(forKey: Self.pendingKey) else { return [] }
        return (try? JSONDecoder().decode([Pending].self, from: data)) ?? []
    }

    private func remember(_ item: Pending) throws {
        try app.defaults.set(JSONEncoder().encode(loadPending() + [item]), forKey: Self.pendingKey)
    }

    private func forget(_ id: UUID) {
        let remaining = loadPending().filter { $0.id != id }
        if remaining.isEmpty { app.defaults.removeObject(forKey: Self.pendingKey) }
        else if let data = try? JSONEncoder().encode(remaining) { app.defaults.set(data, forKey: Self.pendingKey) }
    }

    nonisolated private static func publish(_ item: Pending, reason: String?, tryGIF: Bool) async -> Publication {
        let fm = FileManager.default
        guard fm.fileExists(atPath: item.movie.path) else {
            let folder = item.movie.deletingLastPathComponent()
            if !fm.fileExists(atPath: folder.path) {
                return .init(url: nil, note: [reason, "Chưa truy cập được thư mục chứa bản quay tạm. vflow sẽ thử kiểm tra lại khi mở lần sau."].compactMap { $0 }.joined(separator: " "), retainJournal: true)
            }
            return .init(url: nil, note: [reason, "Không còn tệp quay tạm để xử lý."].compactMap { $0 }.joined(separator: " "), retainJournal: false)
        }
        if reason != nil { try? ScreenRecordMedia.trimBrokenTail(item.movie) }
        guard await ScreenRecordMedia.isPlayableMovie(item.movie) else {
            try? fm.removeItem(at: item.movie)
            try? fm.removeItem(at: item.animation)
            return .init(url: nil, note: [reason, "Không có đoạn video đọc được để giữ lại."].compactMap { $0 }.joined(separator: " "), retainJournal: false)
        }
        var note = reason
        var staged = item.movie
        if tryGIF {
            do {
                if fm.fileExists(atPath: item.animation.path) { try fm.removeItem(at: item.animation) }
                try await ScreenRecordMedia.writeGIF(movie: item.movie, to: item.animation)
                staged = item.animation
            } catch {
                note = [note, "Không xuất được GIF; giữ bản MP4: \(error.localizedDescription)"].compactMap { $0 }.joined(separator: " ")
                try? fm.removeItem(at: item.animation)
            }
        }
        let target: URL
        if item.studio != true, reason != nil || staged.pathExtension != item.destination.pathExtension.lowercased() {
            let root = item.destination.deletingPathExtension().lastPathComponent
            target = item.destination.deletingLastPathComponent()
                .appendingPathComponent("\(root) (giữ lại \(item.id.uuidString.prefix(8))).\(staged.pathExtension)")
        } else { target = item.destination }
        // Hai tệp cùng thư mục: rename nguyên tử, không chép thêm dung lượng, chỉ thay đích người dùng đã chọn.
        let code = staged.path.withCString { from in target.path.withCString { to in rename(from, to) } }
        guard code == 0 else {
            let detail = String(cString: strerror(errno))
            return .init(url: nil, note: [note, "Chưa đặt được tên bản quay: \(detail). Tệp tạm còn tại \(staged.path)."].compactMap { $0 }.joined(separator: " "), retainJournal: true)
        }
        if staged != item.movie { try? fm.removeItem(at: item.movie) }
        return .init(url: target, note: note, retainJournal: false)
    }
}
