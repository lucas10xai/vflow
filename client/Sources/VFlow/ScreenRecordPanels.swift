import AppKit
@preconcurrency import ScreenCaptureKit
import VFlowCore

@MainActor
final class ScreenRecordPanel: NSPanel {
    var onEscape: (() -> Void)?
    override var canBecomeKey: Bool { true }
    override func cancelOperation(_ sender: Any?) { onEscape?() }

    func place(_ stack: NSStackView, width: CGFloat) {
        let content = NSView(frame: CGRect(x: 0, y: 0, width: width, height: 120))
        stack.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 14),
            stack.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -14),
            stack.topAnchor.constraint(equalTo: content.topAnchor, constant: 14),
            stack.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -14),
        ])
        contentView = content
        let height = stack.fittingSize.height + 28
        setContentSize(NSSize(width: width, height: height))
    }
}

@MainActor
final class ScreenRecordRegionView: NSView {
    let onSelect: (CGRect) -> Void
    private var start: NSPoint?
    private var region: CGRect?

    init(frame: CGRect, onSelect: @escaping (CGRect) -> Void) {
        self.onSelect = onSelect
        super.init(frame: frame)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("Khởi tạo bằng mã") }

    private func point(_ event: NSEvent) -> CGPoint {
        let p = convert(event.locationInWindow, from: nil)
        return CGPoint(x: min(max(0, p.x), bounds.width), y: min(max(0, p.y), bounds.height))
    }

    override func mouseDown(with event: NSEvent) {
        start = point(event)
        region = nil
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        guard let start else { return }
        let p = point(event)
        region = CGRect(x: min(start.x, p.x), y: min(start.y, p.y), width: abs(p.x - start.x), height: abs(p.y - start.y))
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        mouseDragged(with: event)
        guard let region, region.width >= 4, region.height >= 4, let window else { return }
        onSelect(window.convertToScreen(convert(region, to: nil)))
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        ctx.clear(dirtyRect)
        ctx.setFillColor(NSColor.black.withAlphaComponent(0.3).cgColor)
        ctx.fill(bounds)
        if let region {
            ctx.clear(region)
            ctx.setLineWidth(2)
            ctx.setStrokeColor(NSColor.systemRed.cgColor)
            ctx.stroke(region)
        }
    }
}