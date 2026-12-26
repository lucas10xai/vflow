import AppKit
@preconcurrency import ScreenCaptureKit
import VFlowCore

@MainActor
final class TalkDrawController: NSObject {
    private struct Turn {
        let id = UUID()
        let offset: Int
        var parts: [TalkDrawSpeech] = []
        var task: Task<Void, Never>?
    }

    private unowned let app: AppController
    private var panel: TalkDrawPanel?
    private var canvas: TalkDrawCanvas?
    private var target: NSRunningApplication?
    private var screen: ScreenRecordDisplay?
    private var startedAt: TimeInterval = 0
    private var turns: [Turn] = []
    private var listening = false
    private var reviewing = false
    private var captureTask: Task<Void, Never>?
    private var pasteTask: Task<Void, Never>?
    private var reviewImage: CGImage?
    private var reviewPNG: Data?
    private var editor: NSTextView?
    private var status: NSTextField?
    private var savedToHistory = false
    private var recognitionFailed = false

    init(app: AppController) { self.app = app }
    var isActive: Bool { panel != nil }
    var acceptsDictation: Bool { canvas != nil && !reviewing }

    func toggle() {
        if acceptsDictation { review() }
        else if isActive { cancel() }
        else { begin() }
    }

    func cancel() {
        for turn in turns { turn.task?.cancel() }
        turns.removeAll()
        captureTask?.cancel()
        pasteTask?.cancel()
        captureTask = nil
        pasteTask = nil
        canvas = nil
        panel?.orderOut(nil)
        panel = nil
        target = nil
        screen = nil
        editor = nil
        status = nil
        reviewImage = nil
        reviewPNG = nil
        reviewing = false
        listening = false
        savedToHistory = false
        recognitionFailed = false
    }

    func beginDictation(at uptime: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        guard acceptsDictation, !listening else { return }
        listening = true
        turns.append(Turn(offset: timeMs(uptime)))
        updateStatus()
    }

    func cancelDictation() {
        guard listening else { return }
        listening = false
        turns.removeLast()
        updateStatus()
    }

    func insertDictatedText(_ text: String) {
        guard acceptsDictation else { return }
        turns.append(Turn(offset: timeMs(ProcessInfo.processInfo.systemUptime), parts: [TalkDrawSpeech(text: text)]))
    }

    func finishDictation(pcm: Data, model: String?) {
        guard listening, let turn = turns.last else { return }
        listening = false
        guard !pcm.isEmpty else { updateStatus(); return }
        guard case .success(let port) = app.resolvedPort(), case .success(let token) = app.readToken() else {
            recognitionFailed = true
            app.setError("Không kết nối được engine để nhận dạng lời vẽ.", showOverlay: true)
            updateStatus()
            return
        }
        let session = app.session
        turns[turns.count - 1].task = Task { [weak self] in
            do {
                let parts = try await TalkDrawRecognition.recognize(session: session, port: port, token: token, pcm: pcm,
                                                                    offsetMs: turn.offset, model: model)
                guard !Task.isCancelled, let self, let index = self.turns.firstIndex(where: { $0.id == turn.id }) else { return }
                self.turns[index].parts = parts
                self.turns[index].task = nil
                self.updateStatus()
            } catch {
                guard !Task.isCancelled, let self, let index = self.turns.firstIndex(where: { $0.id == turn.id }) else { return }
                self.turns[index].task = nil
                self.recognitionFailed = true
                self.app.setError("Không nhận dạng được lời vẽ: \(error.localizedDescription)", showOverlay: true)
                self.updateStatus()
            }
        }
        updateStatus()
    }

    private func timeMs(_ uptime: TimeInterval) -> Int { max(0, Int(((uptime - startedAt) * 1000).rounded())) }

    private func begin() {
        guard ScreenRecordPermission.ensure(defaults: app.defaults) else { return }
        guard let display = ScreenRecordDisplay.underMouse() else {
            app.setError("Không tìm thấy màn hình để vẽ.", showOverlay: true)
            return
        }
        if let front = NSWorkspace.shared.frontmostApplication, front.processIdentifier != getpid() { target = front }
        screen = display
        startedAt = ProcessInfo.processInfo.systemUptime
        let panel = TalkDrawPanel(contentRect: display.frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.setFrame(display.frame, display: false)
        panel.level = .screenSaver
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.onEscape = { [weak app] in app?.handleTalkDrawEscape() }
        let canvas = TalkDrawCanvas(frame: CGRect(origin: .zero, size: display.frame.size))
        canvas.markTime = { [weak self] in self?.timeMs($0) ?? 0 }
        panel.contentView = canvas

        let tool = NSSegmentedControl(labels: ["Bút", "Khung", "Mũi tên"], trackingMode: .selectOne, target: self, action: #selector(changeTool(_:)))
        tool.selectedSegment = 0
        let hint = NSTextField(labelWithString: "")
        let tools = NSStackView(views: [tool, NSButton(title: "Hoàn tác nét", target: self, action: #selector(undo)),
                                        NSButton(title: "Xem lại…", target: self, action: #selector(review)),
                                        NSButton(title: "Hủy", target: self, action: #selector(dismiss)), hint])
        tools.orientation = .horizontal
        tools.edgeInsets = NSEdgeInsets(top: 10, left: 12, bottom: 10, right: 12)
        let bezel = NSVisualEffectView()
        bezel.material = .hudWindow
        bezel.blendingMode = .behindWindow
        bezel.state = .active
        bezel.wantsLayer = true
        bezel.layer?.cornerRadius = 12
        bezel.layer?.masksToBounds = true
        bezel.translatesAutoresizingMaskIntoConstraints = false
        tools.translatesAutoresizingMaskIntoConstraints = false
        canvas.addSubview(bezel)
        bezel.addSubview(tools)
        NSLayoutConstraint.activate([
            bezel.centerXAnchor.constraint(equalTo: canvas.centerXAnchor),
            bezel.topAnchor.constraint(equalTo: canvas.topAnchor, constant: display.frame.maxY - display.visibleFrame.maxY + 10),
            tools.topAnchor.constraint(equalTo: bezel.topAnchor), tools.bottomAnchor.constraint(equalTo: bezel.bottomAnchor),
            tools.leadingAnchor.constraint(equalTo: bezel.leadingAnchor), tools.trailingAnchor.constraint(equalTo: bezel.trailingAnchor),
        ])
        self.panel = panel
        self.canvas = canvas
        status = hint
        updateStatus()
        panel.makeKeyAndOrderFront(nil)
    }

    @objc private func changeTool(_ sender: NSSegmentedControl) { canvas?.tool = [.pen, .rectangle, .arrow][sender.selectedSegment] }
    @objc private func undo() { canvas?.undo() }
    @objc private func dismiss() { cancel() }

    private func updateStatus() {
        if reviewing { return }
        if listening { status?.stringValue = "Đang nghe — vẽ vị trí bạn nói tới" }
        else if turns.contains(where: { $0.task != nil }) { status?.stringValue = "Đang nhận dạng lời nói…" }
        else if recognitionFailed { status?.stringValue = "Có đoạn lỗi. Thử nói lại hoặc thêm chữ khi xem lại." }
        else { status?.stringValue = "Giữ phím đọc chính tả để nói khi vẽ" }
    }

    @objc private func review() {
        guard let canvas, let screen, !reviewing else { return }
        guard !listening else { status?.stringValue = "Thả phím đọc chính tả trước khi xem lại."; return }
        guard !turns.contains(where: { $0.task != nil }) else { updateStatus(); return }
        guard !canvas.strokes.isEmpty else { status?.stringValue = "Vẽ ít nhất một nét trước khi xem lại."; return }
        reviewing = true
        status?.stringValue = "Đang chụp màn hình và ghép nét…"
        let marks = canvas.strokes.map(\.mark)
        let annotations = canvas.annotations
        let prompt = TalkDrawPrompt.build(marks: marks, speech: turns.flatMap(\.parts))
        captureTask = Task { [weak self] in
            do {
                let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
                guard !Task.isCancelled, let self else { return }
                guard screen.isAvailable, let display = content.displays.first(where: { $0.displayID == screen.id }) else {
                    throw ScreenRecordIssue.message("Màn hình đã thay đổi hoặc không còn kết nối.")
                }
                let filter = try ScreenRecordDisplay.filter(display: display, content: content)
                let cfg = SCStreamConfiguration()
                cfg.width = Int((screen.frame.width * screen.scale).rounded())
                cfg.height = Int((screen.frame.height * screen.scale).rounded())
                cfg.showsCursor = false
                let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: cfg)
                guard !Task.isCancelled else { return }
                let bounds = ShotRect(minX: 0, minY: 0, width: screen.frame.width, height: screen.frame.height)
                guard let result = ScreenshotRenderer.export(source: image, scale: screen.scale, selection: bounds, annotations: annotations) else {
                    throw ScreenRecordIssue.message("Không kết xuất được ảnh có nét vẽ.")
                }
                self.captureTask = nil
                self.showReview(image: result, prompt: prompt)
            } catch {
                guard !Task.isCancelled, let self else { return }
                self.captureTask = nil
                self.reviewing = false
                self.status?.stringValue = "Chụp thất bại: \(error.localizedDescription)"
            }
        }
    }

    private func showReview(image: CGImage, prompt: String) {
        panel?.orderOut(nil)
        canvas = nil
        reviewImage = image
        let panel = TalkDrawPanel(contentRect: CGRect(x: 0, y: 0, width: 720, height: 620),
                                  styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        panel.title = "Xem lại ảnh và lời nhắc"
        panel.onEscape = { [weak app] in app?.handleTalkDrawEscape() }
        let imageView = NSImageView(image: NSImage(cgImage: image, size: .zero))
        imageView.imageScaling = .scaleProportionallyUpOrDown
        let editor = NSTextView(frame: CGRect(x: 0, y: 0, width: 600, height: 150))
        editor.string = prompt
        editor.isRichText = false
        editor.font = .systemFont(ofSize: NSFont.systemFontSize)
        editor.autoresizingMask = [.width]
        let scroll = NSScrollView()
        scroll.borderType = .bezelBorder
        scroll.hasVerticalScroller = true
        scroll.documentView = editor
        let reviewNote = recognitionFailed ? "Có đoạn chưa nhận dạng được. Hãy kiểm tra và bổ sung lời nhắc." : "Bạn có thể sửa lời nhắc trước khi sao chép hoặc dán."
        let destination = target?.localizedName.map { " Đích dán: \($0)." } ?? " Không xác định ứng dụng trước đó."
        let status = NSTextField(wrappingLabelWithString: reviewNote + destination)
        let paste = NSButton(title: "Dán vào agent", target: self, action: #selector(pasteIntoAgent))
        paste.isEnabled = target != nil
        paste.toolTip = target.map { "Dán chữ rồi ảnh vào \($0.localizedName ?? "ứng dụng trước đó"). Không bấm Enter." }
        let actions = NSStackView(views: [NSButton(title: "Sao chép ảnh + chữ", target: self, action: #selector(copyResult)),
                                          paste, NSButton(title: "Đóng", target: self, action: #selector(dismiss))])
        let content = NSView()
        let stack = NSStackView(views: [imageView, scroll, status, actions])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 10
        stack.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 14),
            stack.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -14),
            stack.topAnchor.constraint(equalTo: content.topAnchor, constant: 14),
            stack.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -14),
            imageView.widthAnchor.constraint(equalTo: stack.widthAnchor),
            scroll.widthAnchor.constraint(equalTo: stack.widthAnchor), scroll.heightAnchor.constraint(equalToConstant: 155),
            status.widthAnchor.constraint(equalTo: stack.widthAnchor),
        ])
        panel.minSize = CGSize(width: 490, height: 370)
        panel.contentView = content
        panel.center()
        self.panel = panel
        self.editor = editor
        self.status = status
        NSApp.activate()
        panel.makeKeyAndOrderFront(nil)
    }

    private func png() -> Data? {
        if let reviewPNG { return reviewPNG }
        reviewPNG = reviewImage.flatMap(ScreenshotRenderer.pngData)
        return reviewPNG
    }

    @objc private func copyResult() {
        guard let editor, let png = png() else { status?.stringValue = "Không mã hóa được ảnh PNG."; return }
        let pb = NSPasteboard.general
        let item = NSPasteboardItem()
        guard item.setString(editor.string, forType: .string), item.setData(png, forType: .png) else {
            status?.stringValue = "Không tạo được nội dung sao chép."
            return
        }
        pb.clearContents()
        guard pb.writeObjects([item]) else { status?.stringValue = "Không ghi được vào bảng nhớ tạm."; return }
        storeHistory(png)
        status?.stringValue = "Đã sao chép ảnh và lời nhắc."
    }

    @objc private func pasteIntoAgent() {
        guard pasteTask == nil, let panel, let target, !target.isTerminated, let editor else {
            status?.stringValue = "Ứng dụng trước đó không còn mở hoặc đang dán."
            return
        }
        guard PasteKeystroke.allowed() else { status?.stringValue = "Cần cấp quyền Trợ năng để dán."; return }
        guard let png = png() else { status?.stringValue = "Không mã hóa được ảnh PNG."; return }
        let text = editor.string
        pasteTask = Task { [weak self] in
            panel.orderOut(nil)
            NSApp.yieldActivation(to: target)
            target.activate()
            let pid = target.processIdentifier
            let result = await TalkDrawPaste.send(text: text, png: png, pid: pid)
            guard !Task.isCancelled, let self else { return }
            self.pasteTask = nil
            switch result {
            case .sent:
                self.storeHistory(png)
                self.cancel()
                self.app.overlay.show(.notice("Đã gửi lệnh dán chữ rồi ảnh. Không gửi Enter."))
            case .failed(let reason):
                self.status?.stringValue = reason
                NSApp.activate()
                panel.makeKeyAndOrderFront(nil)
            }
        }
    }

    private func storeHistory(_ png: Data) {
        guard !savedToHistory, app.screenshotHistoryEnabled else { return }
        app.screenshot.recordHistory(png: png, edit: nil)
        savedToHistory = true
    }
}
