import AppKit
import Combine
import SwiftUI
import VFlowCore

/// Cửa sổ phủ toàn màn hình, không viền, nhận chuột + phím MÀ KHÔNG kích hoạt vflow (`.nonactivatingPanel`): kích hoạt
/// từ phím tắt toàn cục khiến ứng dụng đang dùng (nhất là trình duyệt) giành lại focus chỉ vài chục ms sau, làm lớp phủ
/// không bao giờ dùng được. Phím tắt đi qua panel (không qua view) để vẫn chạy sau khi người dùng bấm một nút trên
/// thanh công cụ SwiftUI (nút không giữ first responder).
final class ScreenshotPanel: NSPanel {
    unowned let model: ScreenshotModel

    init(model: ScreenshotModel, frame: NSRect) {
        self.model = model
        super.init(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isFloatingPanel = true
        becomesKeyOnlyIfNeeded = false
        level = .screenSaver
        isOpaque = true
        backgroundColor = .black
        hasShadow = false
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        acceptsMouseMovedEvents = true
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
    /// AppKit mặc định đẩy cửa sổ phủ xuống dưới thanh menu/vào trong màn hình ⇒ ảnh đóng băng bị co lệch; trả nguyên khung.
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }

    override func cancelOperation(_ sender: Any?) { model.cancel() }

    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 53: model.cancel()          // Esc
        case 36, 76: model.copy()        // Return / Enter
        default: super.keyDown(with: event)
        }
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        // Đang gõ chữ: ⌘Z/⌘C… thuộc về ô nhập, không phải thanh công cụ.
        guard !model.isEditingText, flags.contains(.command) else { return super.performKeyEquivalent(with: event) }
        switch event.charactersIgnoringModifiers?.lowercased() {
        case "z": flags.contains(.shift) ? model.redo() : model.undo(); return true
        case "s": model.save(); return true
        case "c": model.copy(); return true
        default: return super.performKeyEquivalent(with: event)
        }
    }
}

/// Mặt vẽ + xử lý chuột của một màn hình: ảnh đóng băng, lớp tối, vùng sáng đang chọn, tay nắm, chú thích, nhãn kích
/// thước. Toạ độ view = toạ độ cục bộ màn hình (góc trên-trái, y xuống) nhờ `isFlipped`.
@MainActor
final class ScreenshotCanvasView: NSView, NSTextFieldDelegate {
    private enum Drag {
        case none
        case newSelection(anchor: ShotPoint)
        case moving(start: ShotPoint, original: ShotRect)
        case resizing(handle: SelectionHandle, original: ShotRect)
        case drawing(start: ShotPoint, pen: [ShotPoint])
    }

    let index: Int
    private let model: ScreenshotModel
    private var drag: Drag = .none
    private let toolbarHost: NSHostingView<ScreenshotToolbar>
    private var textField: NSTextField?
    private var committingText = false
    private var cancellable: AnyCancellable?
    /// `false` khi chụp ảnh ngoài màn hình: NSHostingView không chụp được bằng `cacheDisplay`.
    var showsToolbar = true
    /// Ảnh gốc đã phủ lớp tối — dựng MỘT lần; mỗi khung hình chỉ vẽ ảnh này + phần sáng (đã cắt theo vùng chọn), nên
    /// kéo vùng chọn trên màn hình 5K vẫn mượt.
    private lazy var dimmedImage: CGImage? = Self.makeDimmed(shot.image)

    private static func makeDimmed(_ image: CGImage) -> CGImage? {
        let space = image.colorSpace.flatMap { $0.model == .rgb ? $0 : nil } ?? CGColorSpace(name: CGColorSpace.sRGB)!
        guard let ctx = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        let full = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        ctx.draw(image, in: full)
        ctx.setFillColor(CGColor(gray: 0, alpha: 0.5))
        ctx.fill(full)
        return ctx.makeImage()
    }

    /// Ô nhập chữ tại điểm bấm `p`: không viền, nền trong, viền mảnh trắng để thấy vùng gõ. Dùng CHUNG cho lúc gõ thật
    /// và cho test căn chỗ chữ.
    static func makeTextField(at p: ShotPoint, width: StrokeWidth, color: ShotColor) -> NSTextField {
        let fs = CGFloat(width.fontSize)
        let f = NSTextField(frame: NSRect(x: p.x - 2, y: p.y - 2, width: 120, height: ceil(fs * 1.4)))
        f.isBordered = false
        f.drawsBackground = false
        f.focusRingType = .none
        f.font = .systemFont(ofSize: fs, weight: .semibold)
        f.textColor = ScreenshotRenderer.nsColor(color)
        f.cell?.usesSingleLineMode = true
        f.wantsLayer = true
        f.layer?.borderWidth = 1
        f.layer?.borderColor = NSColor.white.withAlphaComponent(0.65).cgColor
        f.layer?.cornerRadius = 3
        return f
    }

    /// Gốc chữ (góc trên-trái của dòng chữ, toạ độ màn hình) mà ô nhập `f` đang vẽ — lấy từ chính ô chữ của nó, để chữ
    /// đã CHỐT nằm đúng chỗ người dùng vừa gõ ở mọi cỡ chữ. `NSTextFieldCell` vẽ chữ lệch ngang `cellTextInset` so với
    /// `drawingRect` (đo bằng `ScreenshotRendererTests.committedTextLandsWhereTheEditingFieldShowedIt`; hệ điều hành đổi
    /// ⇒ test đỏ).
    static let cellTextInset: CGFloat = 1.5
    static func annotationOrigin(for f: NSTextField) -> ShotPoint {
        guard let cell = f.cell as? NSTextFieldCell else { return ShotPoint(x: Double(f.frame.minX), y: Double(f.frame.minY)) }
        let r = cell.drawingRect(forBounds: f.bounds)
        let top = f.isFlipped ? r.minY : f.bounds.height - r.maxY
        return ShotPoint(x: Double(f.frame.minX + r.minX + cellTextInset), y: Double(f.frame.minY + top))
    }

    private var shot: DisplayShot { model.shots[index] }
    private var accent: NSColor { .controlAccentColor }

    init(index: Int, model: ScreenshotModel, frame: NSRect) {
        self.index = index
        self.model = model
        toolbarHost = NSHostingView(rootView: ScreenshotToolbar(model: model))
        super.init(frame: frame)
        toolbarHost.isHidden = true
        addSubview(toolbarHost)
        cancellable = model.objectWillChange.sink { [weak self] _ in
            // `objectWillChange` phát TRƯỚC khi giá trị đổi — đợi một nhịp để đọc giá trị mới.
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.modelChanged() } }
        }
    }

    required init?(coder: NSCoder) { fatalError("không dùng storyboard") }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        for t in trackingAreas { removeTrackingArea(t) }
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .activeAlways, .inVisibleRect], owner: self, userInfo: nil))
    }

    // MARK: cập nhật khi model đổi

    private func modelChanged() {
        needsDisplay = true
        layoutToolbar()
        if let f = textField {
            if model.tool != .text { commitText(); return }
            f.font = .systemFont(ofSize: CGFloat(model.strokeWidth.fontSize), weight: .semibold)
            f.textColor = ScreenshotRenderer.nsColor(model.color)
            fitTextField()
        }
    }

    private var isInteracting: Bool {
        switch drag {
        case .newSelection, .moving, .resizing: true
        default: false
        }
    }

    private func layoutToolbar() {
        let show = showsToolbar && model.activeDisplay == index && model.selection != nil && !isInteracting
        toolbarHost.isHidden = !show
        guard show, let sel = model.selection else { return }
        let size = toolbarHost.fittingSize
        let o = ScreenshotSelection.toolbarOrigin(selection: sel, toolbar: (Double(size.width), Double(size.height)), within: shot.bounds)
        toolbarHost.frame = NSRect(x: o.x, y: o.y, width: size.width, height: size.height)
    }

    // MARK: vẽ

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let image = shot.image
        if let dimmed = dimmedImage {
            ScreenshotRenderer.drawUpright(dimmed, in: bounds, ctx: ctx)
        } else {
            ScreenshotRenderer.drawUpright(image, in: bounds, ctx: ctx)
            ctx.setFillColor(CGColor(gray: 0, alpha: 0.5))
            ctx.fill(bounds)
        }

        let isActive = model.activeDisplay == index
        let selection = isActive ? model.selection : nil
        let hover = (model.selection == nil && model.hoverDisplay == index) ? model.hover : nil
        guard let lit = selection ?? hover else {
            if model.selection == nil { drawHint(ctx) }
            return
        }
        let litRect = ScreenshotRenderer.cgRect(lit)

        ctx.saveGState()
        ctx.clip(to: litRect)
        ScreenshotRenderer.drawUpright(image, in: bounds, ctx: ctx)
        if selection != nil {
            ScreenshotRenderer.draw(model.annotations, in: ctx, source: image, scale: shot.scale)
            if let d = model.draft { ScreenshotRenderer.draw(d, in: ctx, source: image, scale: shot.scale) }
        }
        ctx.restoreGState()

        ctx.setStrokeColor(accent.cgColor)
        ctx.setLineWidth(selection != nil ? 1.5 : 2.5)
        ctx.stroke(litRect.insetBy(dx: -0.75, dy: -0.75))

        if let s = selection {
            drawHandles(ctx, selection: s)
            drawSizeLabel(selection: s)
        }
        if model.selection == nil { drawHint(ctx) }
    }

    private func drawHandles(_ ctx: CGContext, selection s: ShotRect) {
        guard model.tool == nil else { return } // đang vẽ: ẩn tay nắm cho đỡ vướng
        let small = s.width < 60 || s.height < 60
        for h in SelectionHandle.allCases {
            if small && h.xEdge * h.yEdge == 0 { continue } // vùng nhỏ: chỉ giữ 4 góc
            let p = h.position(in: s)
            let r = CGRect(x: p.x - 4.5, y: p.y - 4.5, width: 9, height: 9)
            ctx.setFillColor(CGColor(gray: 1, alpha: 1))
            ctx.fillEllipse(in: r)
            ctx.setStrokeColor(accent.cgColor)
            ctx.setLineWidth(1.5)
            ctx.strokeEllipse(in: r.insetBy(dx: 0.75, dy: 0.75))
        }
    }

    private func drawSizeLabel(selection s: ShotRect) {
        let text = ScreenshotPixels.sizeText(selection: s, scale: Double(shot.scale)) as NSString
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .medium), .foregroundColor: NSColor.white]
        let ts = text.size(withAttributes: attrs)
        let pill = (width: Double(ts.width) + 14, height: Double(ts.height) + 6)
        let o = ScreenshotSelection.sizeLabelOrigin(selection: s, label: pill, within: shot.bounds)
        let r = NSRect(x: o.x, y: o.y, width: pill.width, height: pill.height)
        NSColor.black.withAlphaComponent(0.72).setFill()
        NSBezierPath(roundedRect: r, xRadius: r.height / 2, yRadius: r.height / 2).fill()
        text.draw(at: NSPoint(x: r.minX + 7, y: r.minY + 3), withAttributes: attrs)
    }

    private func drawHint(_ ctx: CGContext) {
        let text = "Kéo để chọn vùng  ·  Bấm để chọn cửa sổ  ·  Esc để huỷ" as NSString
        let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 12.5, weight: .medium), .foregroundColor: NSColor.white]
        let ts = text.size(withAttributes: attrs)
        let r = NSRect(x: (bounds.width - ts.width) / 2 - 14, y: 56, width: ts.width + 28, height: ts.height + 14)
        NSColor.black.withAlphaComponent(0.7).setFill()
        NSBezierPath(roundedRect: r, xRadius: r.height / 2, yRadius: r.height / 2).fill()
        text.draw(at: NSPoint(x: r.minX + 14, y: r.minY + 7), withAttributes: attrs)
    }

    // MARK: chuột

    private func point(_ event: NSEvent) -> ShotPoint {
        let p = convert(event.locationInWindow, from: nil)
        return ShotPoint(x: Double(p.x), y: Double(p.y))
    }

    override func mouseMoved(with event: NSEvent) {
        let p = point(event)
        if model.selection == nil { model.updateHover(display: index, at: p) }
        updateCursor(at: p)
    }

    private func updateCursor(at p: ShotPoint) {
        guard let sel = model.selection, model.activeDisplay == index else { NSCursor.crosshair.set(); return }
        if let t = model.tool {
            (sel.contains(p) ? (t == .text ? NSCursor.iBeam : NSCursor.crosshair) : NSCursor.arrow).set()
            return
        }
        switch ScreenshotSelection.hit(p, selection: sel) {
        case .handle(let h): Self.cursor(for: h).set()
        case .inside: NSCursor.openHand.set()
        case .outside: NSCursor.crosshair.set()
        }
    }

    private static func cursor(for h: SelectionHandle) -> NSCursor {
        if #available(macOS 15, *) {
            let pos: NSCursor.FrameResizePosition = switch h {
            case .topLeft: .topLeft
            case .topRight: .topRight
            case .bottomLeft: .bottomLeft
            case .bottomRight: .bottomRight
            case .top: .top
            case .bottom: .bottom
            case .left: .left
            case .right: .right
            }
            return NSCursor.frameResize(position: pos, directions: .all)
        }
        switch h {
        case .left, .right: return .resizeLeftRight
        case .top, .bottom: return .resizeUpDown
        default: return .crosshair
        }
    }

    override func mouseDown(with event: NSEvent) {
        commitText()
        window?.makeFirstResponder(self)
        let p = point(event)
        if let sel = model.selection, model.activeDisplay == index {
            if let tool = model.tool {
                guard sel.contains(p) else { return }
                if tool == .text { beginText(at: p) } else { drag = .drawing(start: p, pen: tool == .pen ? [p] : []) }
                return
            }
            switch ScreenshotSelection.hit(p, selection: sel) {
            case .handle(let h): drag = .resizing(handle: h, original: sel); layoutToolbar(); return
            case .inside: drag = .moving(start: p, original: sel); layoutToolbar(); return
            case .outside: break
            }
        }
        // Chọn vùng mới (bỏ chú thích cũ — làm lại từ đầu).
        model.clearAnnotations()
        model.selection = nil
        model.activeDisplay = index
        drag = .newSelection(anchor: p)
    }

    override func mouseDragged(with event: NSEvent) {
        let p = point(event)
        switch drag {
        case .none:
            break
        case .newSelection(let a):
            if !ScreenshotSelection.isClick(from: a, to: p) {
                model.clearHover()
                model.selection = ScreenshotSelection.rect(from: a, to: p, within: shot.bounds)
                layoutToolbar()
            }
        case .moving(let start, let original):
            model.selection = ScreenshotSelection.move(original, dx: p.x - start.x, dy: p.y - start.y, within: shot.bounds)
        case .resizing(let h, let original):
            model.selection = ScreenshotSelection.resize(original, handle: h, to: p, within: shot.bounds)
        case .drawing(let start, var pen):
            guard let tool = model.tool else { return }
            if tool == .pen {
                AnnotationDraft.penAppend(&pen, p)
                drag = .drawing(start: start, pen: pen)
                model.draft = AnnotationDraft.penShape(pen).map { Annotation(shape: $0, color: model.color, width: model.strokeWidth) }
            } else {
                let constrain = event.modifierFlags.contains(.shift)
                model.draft = AnnotationDraft.shape(tool: tool, from: start, to: p, constrain: constrain)
                    .map { Annotation(shape: $0, color: model.color, width: model.strokeWidth) }
            }
        }
    }

    override func mouseUp(with event: NSEvent) {
        let p = point(event)
        defer { drag = .none; layoutToolbar(); updateCursor(at: p) }
        switch drag {
        case .newSelection(let a):
            if ScreenshotSelection.isClick(from: a, to: p) {
                // Bấm không kéo: chọn cả cửa sổ đang dưới con trỏ (nếu có).
                model.updateHover(display: index, at: a)
                if let h = model.hover, model.hoverDisplay == index { model.selection = h } else { model.selection = nil }
                model.clearHover()
            } else if let s = model.selection, s.width < ScreenshotSelection.dragThreshold || s.height < ScreenshotSelection.dragThreshold {
                model.selection = nil
            }
        case .drawing(let start, let pen):
            guard let tool = model.tool else { return }
            let shape = tool == .pen
                ? AnnotationDraft.penShape(pen)
                : AnnotationDraft.shape(tool: tool, from: start, to: p, constrain: event.modifierFlags.contains(.shift))
            if let shape { model.commit(shape) } else { model.draft = nil }
        default:
            break
        }
    }

    // MARK: chữ

    private func beginText(at p: ShotPoint) {
        let f = Self.makeTextField(at: p, width: model.strokeWidth, color: model.color)
        f.delegate = self
        addSubview(f)
        textField = f
        model.isEditingText = true
        window?.makeFirstResponder(f)
    }

    private func fitTextField() {
        guard let f = textField, let font = f.font else { return }
        let w = ceil((f.stringValue as NSString).size(withAttributes: [.font: font]).width) + 24
        f.frame.size.width = min(max(w, 80), max(80, bounds.maxX - f.frame.minX - 4))
        f.frame.size.height = ceil(font.pointSize * 1.4)
    }

    /// Kết thúc việc gõ: tạo chú thích chữ (nếu có chữ) rồi gỡ ô nhập. An toàn khi gọi nhiều lần.
    func commitText() {
        guard let f = textField, !committingText else { return }
        committingText = true
        defer { committingText = false }
        window?.makeFirstResponder(self) // chốt luôn chữ đang gõ dở (gõ dấu tiếng Việt)
        let value = f.stringValue
        let origin = Self.annotationOrigin(for: f)
        f.removeFromSuperview()
        textField = nil
        model.isEditingText = false
        if let shape = AnnotationDraft.textShape(value, origin: origin) {
            model.commit(shape)
        }
    }

    private func cancelText() {
        textField?.removeFromSuperview()
        textField = nil
        model.isEditingText = false
        window?.makeFirstResponder(self)
    }

    func controlTextDidChange(_ obj: Notification) { fitTextField() }

    func controlTextDidEndEditing(_ obj: Notification) {
        // Bấm ra ngoài ô nhập ⇒ chốt chữ (Return/Esc đã được xử lý riêng ở `doCommandBy`).
        if textField != nil, !committingText { commitText() }
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        if selector == #selector(NSResponder.insertNewline(_:)) { commitText(); return true }
        if selector == #selector(NSResponder.cancelOperation(_:)) { cancelText(); return true }
        return false
    }

    // MARK: chụp ảnh ngoài màn hình

    /// Chụp nội dung khung vẽ ra PNG mà KHÔNG hiện cửa sổ (xem `OffscreenRender`).
    func snapshot(to path: String) {
        let wasShown = showsToolbar
        showsToolbar = false
        toolbarHost.isHidden = true
        defer { showsToolbar = wasShown }
        guard let rep = bitmapImageRepForCachingDisplay(in: bounds) else { return }
        cacheDisplay(in: bounds, to: rep)
        if let data = rep.representation(using: .png, properties: [:]) {
            try? data.write(to: URL(fileURLWithPath: path))
            print("VFLOW_OFFSCREEN_SAVED \(path)")
        }
    }
}
