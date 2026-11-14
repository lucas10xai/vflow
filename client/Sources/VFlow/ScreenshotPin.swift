import AppKit
import UniformTypeIdentifiers
import VFlowCore

/// Quản lý các ảnh ghim (cửa sổ nổi chứa ảnh vừa chụp). Mỗi ảnh giữ một bitmap trong RAM nên có trần `PinPolicy.maxPins`.
@MainActor
final class ScreenshotPinController {
    private var pins: [PinnedImagePanel] = []
    /// Báo số ảnh ghim đổi (menu "Đóng tất cả ảnh ghim" hiện/ẩn theo đó).
    var onCountChange: (() -> Void)?

    var count: Int { pins.count }

    func pin(image: CGImage, pointSize: CGSize, frame: NSRect) {
        let panel = PinnedImagePanel(image: image, pointSize: pointSize, frame: frame)
        panel.onClose = { [weak self, weak panel] in
            guard let self, let panel else { return }
            self.pins.removeAll { $0 === panel }
            self.onCountChange?()
        }
        pins.append(panel)
        while pins.count > PinPolicy.maxPins { pins.removeFirst().dismiss(notify: false) }
        panel.orderFrontRegardless()
        onCountChange?()
    }

    func closeAll() {
        let all = pins
        pins = []
        all.forEach { $0.dismiss(notify: false) }
        onCountChange?()
    }
}

/// Cửa sổ ghim: không viền, nổi trên mọi cửa sổ, không kích hoạt vflow. Kéo để dời, cuộn chuột để phóng/thu, nhấp đúp
/// hoặc Esc để đóng, chuột phải cho Sao chép/Lưu/Độ trong suốt.
final class PinnedImagePanel: NSPanel {
    let image: CGImage
    private let originalSize: CGSize
    private var scale = 1.0
    private var opacity = PinOpacity.full
    var onClose: (() -> Void)?

    init(image: CGImage, pointSize: CGSize, frame: NSRect) {
        self.image = image
        self.originalSize = pointSize
        super.init(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isFloatingPanel = true
        level = .floating
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        isMovableByWindowBackground = true
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        scale = frame.width / max(1, pointSize.width)
        contentView = PinnedImageView(panel: self)
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    func dismiss(notify: Bool = true) {
        orderOut(nil)
        contentView = nil // nhả bitmap
        if notify { onClose?() }
    }

    override func cancelOperation(_ sender: Any?) { dismiss() }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { dismiss() } else { super.keyDown(with: event) }
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.modifierFlags.contains(.command), event.charactersIgnoringModifiers?.lowercased() == "c" { copyImage(); return true }
        return super.performKeyEquivalent(with: event)
    }

    // MARK: thao tác

    func zoom(byScrollDelta delta: Double) {
        applyScale(PinZoom.scale(current: scale, deltaY: delta, originalWidth: originalSize.width, originalHeight: originalSize.height))
    }

    func resetSize() { applyScale(1) }

    private func applyScale(_ s: Double) {
        scale = s
        let f = frame
        let r = PinZoom.resized(frame: ShotRect(minX: Double(f.minX), minY: Double(f.minY), width: Double(f.width), height: Double(f.height)),
                                originalWidth: Double(originalSize.width), originalHeight: Double(originalSize.height), scale: s)
        setFrame(NSRect(x: r.minX, y: r.minY, width: r.width, height: r.height), display: true, animate: false)
    }

    func setOpacity(_ o: PinOpacity) {
        opacity = o
        alphaValue = CGFloat(o.rawValue)
    }

    func copyImage() {
        guard let png = ScreenshotRenderer.pngData(image) else { return }
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.declareTypes([.png, .tiff], owner: nil)
        pb.setData(png, forType: .png)
        if let tiff = NSImage(cgImage: image, size: originalSize).tiffRepresentation { pb.setData(tiff, forType: .tiff) }
    }

    func saveImage() {
        guard let png = ScreenshotRenderer.pngData(image) else { return }
        NSApp.activate()
        let sheet = NSSavePanel()
        sheet.allowedContentTypes = [.png]
        sheet.nameFieldStringValue = ScreenshotNaming.fileName(date: Date())
        sheet.directoryURL = FileManager.default.urls(for: .picturesDirectory, in: .userDomainMask).first
        sheet.begin { response in
            guard response == .OK, let url = sheet.url else { return }
            try? png.write(to: url, options: .atomic)
        }
    }

    func contextMenu() -> NSMenu {
        let menu = NSMenu()
        let copy = NSMenuItem(title: "Sao chép ảnh", action: #selector(menuCopy), keyEquivalent: "c")
        copy.keyEquivalentModifierMask = .command
        menu.addItem(copy)
        menu.addItem(NSMenuItem(title: "Lưu ảnh…", action: #selector(menuSave), keyEquivalent: ""))
        let opacityItem = NSMenuItem(title: "Độ trong suốt", action: nil, keyEquivalent: "")
        let sub = NSMenu()
        for o in PinOpacity.allCases {
            let it = NSMenuItem(title: o.title, action: #selector(menuOpacity(_:)), keyEquivalent: "")
            it.representedObject = o.rawValue
            it.state = o == opacity ? .on : .off
            sub.addItem(it)
        }
        opacityItem.submenu = sub
        menu.addItem(opacityItem)
        menu.addItem(NSMenuItem(title: "Kích thước gốc (100%)", action: #selector(menuReset), keyEquivalent: ""))
        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "Đóng ảnh ghim", action: #selector(menuClose), keyEquivalent: ""))
        for item in menu.items { item.target = self }
        for item in sub.items { item.target = self }
        return menu
    }

    @objc private func menuCopy() { copyImage() }
    @objc private func menuSave() { saveImage() }
    @objc private func menuReset() { resetSize() }
    @objc private func menuClose() { dismiss() }
    @objc private func menuOpacity(_ sender: NSMenuItem) {
        if let raw = sender.representedObject as? Double, let o = PinOpacity(rawValue: raw) { setOpacity(o) }
    }
}

final class PinnedImageView: NSView {
    private unowned let panel: PinnedImagePanel
    private let closeButton = NSButton()

    init(panel: PinnedImagePanel) {
        self.panel = panel
        super.init(frame: NSRect(origin: .zero, size: panel.frame.size))
        autoresizingMask = [.width, .height]
        closeButton.isBordered = false
        closeButton.image = NSImage(systemSymbolName: "xmark.circle.fill", accessibilityDescription: "Đóng ảnh ghim")
        closeButton.symbolConfiguration = .init(pointSize: 18, weight: .semibold)
        closeButton.contentTintColor = .white
        closeButton.target = self
        closeButton.action = #selector(close)
        closeButton.isHidden = true
        closeButton.shadow = {
            let s = NSShadow(); s.shadowBlurRadius = 3; s.shadowColor = NSColor.black.withAlphaComponent(0.6); s.shadowOffset = .zero
            return s
        }()
        addSubview(closeButton)
        toolTip = "Kéo để dời · cuộn để phóng/thu · nhấp đúp để đóng · chuột phải để xem thêm"
    }

    required init?(coder: NSCoder) { fatalError("không dùng storyboard") }

    override func layout() {
        super.layout()
        closeButton.frame = NSRect(x: bounds.maxX - 26, y: bounds.maxY - 26, width: 22, height: 22)
    }

    override func draw(_ dirtyRect: NSRect) {
        NSImage(cgImage: panel.image, size: bounds.size).draw(in: bounds)
        NSColor.white.withAlphaComponent(0.35).setStroke()
        let border = NSBezierPath(rect: bounds.insetBy(dx: 0.5, dy: 0.5))
        border.lineWidth = 1
        border.stroke()
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        for t in trackingAreas { removeTrackingArea(t) }
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self, userInfo: nil))
    }

    override func mouseEntered(with event: NSEvent) { closeButton.isHidden = false }
    override func mouseExited(with event: NSEvent) { closeButton.isHidden = true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2 { panel.dismiss() } else { super.mouseDown(with: event) } // kéo cửa sổ: AppKit lo
    }

    override func scrollWheel(with event: NSEvent) {
        // Chuột có bánh xe cho delta thô (±1…3) — nhân lên để phóng/thu có cảm giác như bàn di chuột.
        let d = Double(event.scrollingDeltaY) * (event.hasPreciseScrollingDeltas ? 1 : 4)
        panel.zoom(byScrollDelta: d)
    }

    override func magnify(with event: NSEvent) {
        panel.zoom(byScrollDelta: Double(event.magnification) * 100) // cử chỉ chụm hai ngón
    }

    override func menu(for event: NSEvent) -> NSMenu? { panel.contextMenu() }

    @objc private func close() { panel.dismiss() }
}
