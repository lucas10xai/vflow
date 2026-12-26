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
        let plain = event.modifierFlags.intersection(.deviceIndependentFlagsMask).isEmpty
        switch event.keyCode {
        case 53: model.cancel()          // Esc
        case 36, 76: // Return / Enter
            if model.card == nil && !model.showsBackdrop { model.copy() } else { super.keyDown(with: event) }
        case 8 where plain: model.onCopyColor?() // C: chép mã màu dưới con trỏ (kính lúp)
        default: super.keyDown(with: event)
        }
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        // Đang gõ chữ: ⌘Z/⌘C… thuộc về ô nhập, không phải thanh công cụ.
        guard !model.isEditingText, model.card == nil, !model.showsBackdrop, flags.contains(.command) else {
            return super.performKeyEquivalent(with: event)
        }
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
    /// Con trỏ (toạ độ màn hình) khi đang nằm trên màn hình này; `nil` khi ở ngoài.
    private(set) var mousePoint: ShotPoint?
    private var cardHost: NSHostingView<ScreenshotResultCardView>?
    private var backdropHost: NSHostingView<ScreenshotBackdropView>?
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

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil { modelChanged() }
    }

    private var imageTransform: CGAffineTransform {
        guard model.editingImage else { return .identity }
        let scale = max(0.001, min(1, (bounds.width - 40) / shot.size.width, (bounds.height - 160) / shot.size.height))
        let x = (bounds.width - shot.size.width * scale) / 2
        let y = (bounds.height - 112 - shot.size.height * scale) / 2
        return CGAffineTransform(a: scale, b: 0, c: 0, d: scale, tx: x, ty: y)
    }
    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        for t in trackingAreas { removeTrackingArea(t) }
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self, userInfo: nil))
    }

    // MARK: cập nhật khi model đổi

    private func modelChanged() {
        needsDisplay = true
        layoutToolbar()
        layoutCard()
        layoutBackdrop()
        if let f = textField {
            if model.tool != .text { commitText(); return }
            f.font = .systemFont(ofSize: CGFloat(model.strokeWidth.fontSize) * imageTransform.a, weight: .semibold)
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
        let shownSelection = ScreenshotRenderer.cgRect(sel).applying(imageTransform).shotRect
        let o = ScreenshotSelection.toolbarOrigin(selection: shownSelection, toolbar: (Double(size.width), Double(size.height)), within: bounds.shotRect)
        toolbarHost.frame = NSRect(x: o.x, y: o.y, width: size.width, height: size.height)
    }

    /// Thẻ kết quả (chữ OCR/bản dịch) ở giữa vùng chọn, kẹp trong màn hình; nằm TRÊN thanh công cụ.
    private func layoutCard() {
        guard showsToolbar, !model.showsBackdrop, let card = model.card, model.activeDisplay == index else {
            cardHost?.removeFromSuperview()
            cardHost = nil
            return
        }
        let root = ScreenshotResultCardView(model: model, card: card)
        if let h = cardHost { h.rootView = root } else {
            let h = NSHostingView(rootView: root)
            addSubview(h)
            cardHost = h
        }
        guard let host = cardHost else { return }
        centerCard(host)
    }

    private func layoutBackdrop() {
        guard showsToolbar, model.showsBackdrop, model.activeDisplay == index else {
            backdropHost?.removeFromSuperview()
            backdropHost = nil
            return
        }
        if backdropHost == nil {
            let host = NSHostingView(rootView: ScreenshotBackdropView(model: model))
            addSubview(host)
            backdropHost = host
        }
        if let backdropHost { centerCard(backdropHost) }
    }

    private func centerCard<Content>(_ host: NSHostingView<Content>) {
        host.isHidden = false
        let size = host.fittingSize
        let area = model.selection.map { ScreenshotRenderer.cgRect($0).applying(imageTransform).shotRect } ?? bounds.shotRect
        let x = min(max(area.midX - Double(size.width) / 2, 8), max(8, Double(bounds.width - size.width) - 8))
        let y = min(max(area.midY - Double(size.height) / 2, 8), max(8, Double(bounds.height - size.height) - 8))
        host.frame = NSRect(x: x, y: y, width: size.width, height: size.height)
    }

    // MARK: vẽ

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        drawScene(ctx)
        drawPickingAids(ctx)
        drawToast(ctx)
        drawDictationBadge(ctx)
    }

    private func drawScene(_ ctx: CGContext) {
        let image = shot.image
        let target = ScreenshotRenderer.cgRect(shot.bounds)
        if model.editingImage {
            ctx.setFillColor(CGColor(gray: 0.12, alpha: 1))
            ctx.fill(bounds)
            ctx.saveGState()
            ctx.concatenate(imageTransform)
            ctx.clip(to: target)
            ScreenshotRenderer.drawUpright(image, in: target, ctx: ctx)
            ScreenshotRenderer.draw(model.annotations, in: ctx, source: image, scale: shot.scale, bounds: target, draft: model.draft)
            ctx.restoreGState()
            return
        }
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
            let crop = ScreenshotRenderer.selectionPixels(source: image, scale: shot.scale, selection: lit)?
                .applying(CGAffineTransform(scaleX: 1 / shot.scale, y: 1 / shot.scale))
            ScreenshotRenderer.draw(model.annotations, in: ctx, source: image, scale: shot.scale, bounds: crop ?? litRect, draft: model.draft)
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
        let text = "Kéo để chọn vùng  ·  Bấm để chọn cửa sổ  ·  C: chép mã màu  ·  Esc để huỷ" as NSString
        let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 12.5, weight: .medium), .foregroundColor: NSColor.white]
        let ts = text.size(withAttributes: attrs)
        let r = NSRect(x: (bounds.width - ts.width) / 2 - 14, y: 56, width: ts.width + 28, height: ts.height + 14)
        NSColor.black.withAlphaComponent(0.7).setFill()
        NSBezierPath(roundedRect: r, xRadius: r.height / 2, yRadius: r.height / 2).fill()
        text.draw(at: NSPoint(x: r.minX + 14, y: r.minY + 7), withAttributes: attrs)
    }

    // MARK: chuột

    private func point(_ event: NSEvent) -> ShotPoint {
        let p = convert(event.locationInWindow, from: nil).applying(imageTransform.inverted())
        return ShotPoint(x: Double(p.x), y: Double(p.y))
    }

    override func mouseMoved(with event: NSEvent) {
        let p = point(event)
        trackMouse(p)
        if model.selection == nil { model.updateHover(display: index, at: p) }
        updateCursor(at: p)
    }

    override func mouseEntered(with event: NSEvent) { trackMouse(point(event)) }
    override func mouseExited(with event: NSEvent) { trackMouse(nil) }

    private func updateCursor(at p: ShotPoint) {
        guard let sel = model.selection, model.activeDisplay == index else { NSCursor.crosshair.set(); return }
        if let t = model.tool {
            (sel.contains(p) ? (t == .text ? NSCursor.iBeam : NSCursor.crosshair) : NSCursor.arrow).set()
            return
        }
        if model.editingImage { NSCursor.arrow.set(); return }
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
                switch tool {
                case .text: beginText(at: p)
                case .step: model.commit(.step(number: model.nextStepNumber, center: p)) // bấm là đặt ngay, không kéo
                default: drag = .drawing(start: p, pen: tool.isFreehand ? [p] : [])
                }
                return
            }
            if model.editingImage { return }
            switch ScreenshotSelection.hit(p, selection: sel) {
            case .handle(let h): drag = .resizing(handle: h, original: sel); layoutToolbar(); return
            case .inside: drag = .moving(start: p, original: sel); layoutToolbar(); return
            case .outside: break
            }
        }
        // Chọn vùng mới (bỏ chú thích cũ — làm lại từ đầu).
        model.clearAnnotations()
        model.dismissCard()
        model.showsBackdrop = false
        model.selection = nil
        model.activeDisplay = index
        drag = .newSelection(anchor: p)
    }

    override func mouseDragged(with event: NSEvent) {
        let p = point(event)
        trackMouse(p)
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
            if tool.isFreehand {
                AnnotationDraft.penAppend(&pen, p)
                drag = .drawing(start: start, pen: pen)
                let shape = tool == .highlighter ? AnnotationDraft.highlightShape(pen) : AnnotationDraft.penShape(pen)
                model.draft = shape.map { Annotation(shape: $0, color: model.color, width: model.strokeWidth) }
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
            let shape = tool == .highlighter ? AnnotationDraft.highlightShape(pen)
                : (tool == .pen ? AnnotationDraft.penShape(pen)
                : AnnotationDraft.shape(tool: tool, from: start, to: p, constrain: event.modifierFlags.contains(.shift)))
            if let shape { model.commit(shape) } else { model.draft = nil }
        default:
            break
        }
    }

    // MARK: chữ

    private func beginText(at p: ShotPoint) {
        let shown = CGPoint(x: p.x, y: p.y).applying(imageTransform)
        let f = Self.makeTextField(at: ShotPoint(x: shown.x, y: shown.y), width: model.strokeWidth, color: model.color)
        let fs = CGFloat(model.strokeWidth.fontSize) * imageTransform.a
        f.font = .systemFont(ofSize: fs, weight: .semibold)
        f.frame.size.height = ceil(fs * 1.4)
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
        let shown = Self.annotationOrigin(for: f)
        let point = CGPoint(x: shown.x, y: shown.y).applying(imageTransform.inverted())
        let origin = ShotPoint(x: point.x, y: point.y)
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

    // MARK: đường ngắm, kính lúp, thông báo, nhãn giọng nói

    /// Đang chọn vùng/đổi cỡ (chưa có công cụ vẽ, chưa gõ chữ, chưa có thẻ kết quả) ⇒ hiện đường ngắm + kính lúp.
    private var pickingAidsActive: Bool {
        guard !model.editingImage, mousePoint != nil, !model.isEditingText, model.card == nil else { return false }
        switch drag {
        case .newSelection, .resizing: return true
        case .none: return model.selection == nil
        default: return false
        }
    }

    /// Cập nhật vị trí con trỏ và chỉ vẽ lại những vùng nhỏ bị ảnh hưởng (đường ngắm + kính lúp), không vẽ lại cả
    /// màn hình 5K mỗi lần chuột nhúc nhích.
    private func trackMouse(_ p: ShotPoint?) {
        let before = pickingAidDirtyRects()
        mousePoint = p
        let after = pickingAidDirtyRects()
        for r in before + after { setNeedsDisplay(r) }
    }

    private func pickingAidDirtyRects() -> [NSRect] {
        guard pickingAidsActive, let p = mousePoint else { return [] }
        let m = ScreenshotRenderer.cgRect(MagnifierLayout.rect(cursor: p, bounds: shot.bounds)).insetBy(dx: -16, dy: -16)
        return [NSRect(x: p.x - 3, y: 0, width: 6, height: bounds.height), NSRect(x: 0, y: p.y - 3, width: bounds.width, height: 6), m]
    }

    private func drawPickingAids(_ ctx: CGContext) {
        guard pickingAidsActive, let p = mousePoint else { return }
        // Đường ngắm: lớp phủ không kích hoạt vflow nên KHÔNG đổi được hình con trỏ hệ thống (macOS bỏ qua) — tự vẽ.
        ctx.saveGState()
        ctx.setStrokeColor(CGColor(gray: 1, alpha: 0.38))
        ctx.setLineWidth(1)
        ctx.move(to: CGPoint(x: p.x + 0.5, y: 0))
        ctx.addLine(to: CGPoint(x: p.x + 0.5, y: bounds.height))
        ctx.move(to: CGPoint(x: 0, y: p.y + 0.5))
        ctx.addLine(to: CGPoint(x: bounds.width, y: p.y + 0.5))
        ctx.strokePath()
        ctx.restoreGState()
        drawMagnifier(ctx, at: p)
    }

    /// Màu pixel (sRGB) tại điểm màn hình `p` trên ảnh đóng băng.
    func pixel(at p: ShotPoint) -> (r: UInt8, g: UInt8, b: UInt8)? {
        let s = Double(shot.scale)
        let px = Int(floor(p.x * s)), py = Int(floor(p.y * s))
        guard px >= 0, py >= 0, px < shot.image.width, py < shot.image.height,
              let one = shot.image.cropping(to: CGRect(x: px, y: py, width: 1, height: 1)) else { return nil }
        var data = [UInt8](repeating: 0, count: 4)
        guard let ctx = CGContext(data: &data, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.draw(one, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        return (data[0], data[1], data[2])
    }

    /// Phím C: chép mã màu "#RRGGBB" của pixel dưới con trỏ.
    func copyColorUnderCursor() {
        guard let p = mousePoint, let c = pixel(at: p) else { return }
        let hex = ColorHex.format(r: c.r, g: c.g, b: c.b)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(hex, forType: .string)
        model.showToast("Đã chép mã màu \(hex)")
    }

    private func drawMagnifier(_ ctx: CGContext, at p: ShotPoint) {
        let scale = Double(shot.scale)
        let cx = Int(floor(p.x * scale)), cy = Int(floor(p.y * scale))
        guard let win = MagnifierSampling.window(centerPixelX: cx, centerPixelY: cy, imageWidth: shot.image.width, imageHeight: shot.image.height),
              let crop = shot.image.cropping(to: CGRect(x: win.rect.x, y: win.rect.y, width: win.rect.width, height: win.rect.height)) else { return }
        let box = ScreenshotRenderer.cgRect(MagnifierLayout.rect(cursor: p, bounds: shot.bounds))
        let lens = CGRect(x: box.minX, y: box.minY, width: box.width, height: CGFloat(MagnifierLayout.size))
        let zoom = CGFloat(MagnifierLayout.zoom)
        let corner: CGFloat = 10
        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: 3), blur: 12, color: CGColor(gray: 0, alpha: 0.55))
        ctx.addPath(CGPath(roundedRect: box, cornerWidth: corner, cornerHeight: corner, transform: nil))
        ctx.setFillColor(CGColor(gray: 0.07, alpha: 0.96))
        ctx.fillPath()
        ctx.restoreGState()

        ctx.saveGState()
        ctx.addPath(CGPath(roundedRect: lens, cornerWidth: corner, cornerHeight: corner, transform: nil))
        ctx.clip()
        ctx.interpolationQuality = .none // giữ ô pixel vuông, sắc cạnh
        ScreenshotRenderer.drawUpright(crop, in: lens, ctx: ctx)
        ctx.setStrokeColor(CGColor(gray: 1, alpha: 0.10))
        ctx.setLineWidth(0.5)
        for i in 1..<win.rect.width {
            let o = CGFloat(i) * zoom
            ctx.move(to: CGPoint(x: lens.minX + o, y: lens.minY)); ctx.addLine(to: CGPoint(x: lens.minX + o, y: lens.maxY))
            ctx.move(to: CGPoint(x: lens.minX, y: lens.minY + o)); ctx.addLine(to: CGPoint(x: lens.maxX, y: lens.minY + o))
        }
        ctx.strokePath()
        // Ô pixel dưới con trỏ: viền đen + trắng để thấy trên mọi nền.
        let cell = CGRect(x: lens.minX + CGFloat(win.centerColumn) * zoom, y: lens.minY + CGFloat(win.centerRow) * zoom, width: zoom, height: zoom)
        ctx.setStrokeColor(CGColor(gray: 0, alpha: 0.9)); ctx.setLineWidth(2.5); ctx.stroke(cell.insetBy(dx: -0.5, dy: -0.5))
        ctx.setStrokeColor(CGColor(gray: 1, alpha: 1)); ctx.setLineWidth(1.2); ctx.stroke(cell.insetBy(dx: -0.5, dy: -0.5))
        ctx.restoreGState()

        let color = pixel(at: p)
        let hex = color.map { ColorHex.format(r: $0.r, g: $0.g, b: $0.b) } ?? "—"
        let mono: [NSAttributedString.Key: Any] = [.font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .medium), .foregroundColor: NSColor.white]
        let dim: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 10), .foregroundColor: NSColor.white.withAlphaComponent(0.55)]
        ("X \(cx)  Y \(cy)" as NSString).draw(at: NSPoint(x: box.minX + 10, y: lens.maxY + 3), withAttributes: mono)
        if let c = color {
            NSColor(srgbRed: CGFloat(c.r) / 255, green: CGFloat(c.g) / 255, blue: CGFloat(c.b) / 255, alpha: 1).setFill()
            let sw = NSRect(x: box.minX + 10, y: lens.maxY + 19, width: 10, height: 10)
            NSBezierPath(ovalIn: sw).fill()
            NSColor.white.withAlphaComponent(0.6).setStroke()
            NSBezierPath(ovalIn: sw).stroke()
        }
        (hex as NSString).draw(at: NSPoint(x: box.minX + 26, y: lens.maxY + 17), withAttributes: mono)
        ("C: chép" as NSString).draw(at: NSPoint(x: box.maxX - 46, y: lens.maxY + 18), withAttributes: dim)
    }

    private func drawPill(_ text: String, centerX: CGFloat, y: CGFloat, fill: NSColor = NSColor.black.withAlphaComponent(0.8)) {
        let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 13, weight: .medium), .foregroundColor: NSColor.white]
        let size = (text as NSString).size(withAttributes: attrs)
        let r = NSRect(x: centerX - size.width / 2 - 14, y: y, width: size.width + 28, height: size.height + 14)
        fill.setFill()
        NSBezierPath(roundedRect: r, xRadius: r.height / 2, yRadius: r.height / 2).fill()
        (text as NSString).draw(at: NSPoint(x: r.minX + 14, y: r.minY + 7), withAttributes: attrs)
    }

    /// Thông báo ngắn (lớp phủ che HUD của vflow nên tự vẽ).
    private func drawToast(_ ctx: CGContext) {
        guard let text = model.toast, index == (model.activeDisplay ?? 0) else { return }
        drawPill(text, centerX: bounds.midX, y: bounds.height - 72)
    }

    /// Đang đọc chú thích bằng giọng (giữ phím đọc chính tả): HUD thường bị lớp phủ che nên báo ngay tại đây.
    private func drawDictationBadge(_ ctx: CGContext) {
        guard let badge = model.dictation, index == (model.activeDisplay ?? 0) else { return }
        let text = badge == .listening ? "Đang nghe… thả phím để chèn chữ vào ô chú thích" : "Đang xử lý giọng nói…"
        drawPill(text, centerX: bounds.midX, y: 96, fill: badge == .listening ? NSColor.systemRed.withAlphaComponent(0.88) : NSColor.black.withAlphaComponent(0.8))
    }

    /// Chèn chữ nhận dạng từ GIỌNG NÓI vào ô chú thích (tạo ô ở góc vùng chọn nếu chưa có). `false` nếu chưa có vùng
    /// chọn trên màn hình này.
    @discardableResult
    func insertDictatedText(_ text: String) -> Bool {
        guard let sel = model.selection, model.activeDisplay == index else { return false }
        if textField == nil {
            model.tool = .text
            beginText(at: ShotPoint(x: sel.minX + 18, y: sel.minY + 18))
        }
        guard let editor = textField?.currentEditor() as? NSTextView else { return false }
        editor.insertText(text, replacementRange: NSRange(location: NSNotFound, length: 0))
        fitTextField()
        return true
    }

    // MARK: chụp ảnh ngoài màn hình

    /// Chụp nội dung khung vẽ ra PNG mà KHÔNG hiện cửa sổ (xem `OffscreenRender`).
    func snapshot(to path: String) {
        let wasShown = showsToolbar
        showsToolbar = false
        toolbarHost.isHidden = true
        cardHost?.isHidden = true
        backdropHost?.isHidden = true
        defer { showsToolbar = wasShown }
        guard let rep = bitmapImageRepForCachingDisplay(in: bounds) else { return }
        cacheDisplay(in: bounds, to: rep)
        if let data = rep.representation(using: .png, properties: [:]), (try? data.write(to: URL(fileURLWithPath: path))) != nil {
            print("VFLOW_OFFSCREEN_SAVED \(path)")
        }
    }
}
