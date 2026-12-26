import AppKit
import VFlowCore

@MainActor
final class TalkDrawPanel: NSPanel {
    var onEscape: (() -> Void)?
    override var canBecomeKey: Bool { true }
    override func cancelOperation(_ sender: Any?) {
        if let event = NSApp.currentEvent, event.type == .keyDown, event.isARepeat { return }
        onEscape?()
    }
}

@MainActor
final class TalkDrawCanvas: NSView {
    struct Stroke {
        let mark: TalkDrawMark
        let annotation: Annotation
        let badge: Annotation
    }

    private struct Drag {
        let from: ShotPoint
        let timestamp: TimeInterval
        var to: ShotPoint
        var points: [ShotPoint]

        mutating func move(to point: ShotPoint, pen: Bool) {
            to = point
            if pen { AnnotationDraft.penAppend(&points, point) }
        }
    }

    var tool: AnnotationTool = .pen
    var markTime: ((TimeInterval) -> Int)?
    private(set) var strokes: [Stroke] = []
    private var drag: Drag?
    override var isFlipped: Bool { true }

    var annotations: [Annotation] { strokes.map(\.annotation) + strokes.map(\.badge) }

    func undo() {
        _ = strokes.popLast()
        needsDisplay = true
    }

    private func point(_ event: NSEvent) -> ShotPoint {
        let p = convert(event.locationInWindow, from: nil)
        return ShotPoint(x: min(max(0, p.x), bounds.width), y: min(max(0, p.y), bounds.height))
    }

    override func mouseDown(with event: NSEvent) {
        let p = point(event)
        drag = Drag(from: p, timestamp: event.timestamp, to: p, points: [p])
    }

    override func mouseDragged(with event: NSEvent) {
        drag?.move(to: point(event), pen: tool == .pen)
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        defer { drag = nil; needsDisplay = true }
        mouseDragged(with: event)
        guard let drag, let annotation = draft(drag), let markTime else { return }
        let number = strokes.count + 1
        let x = min(max(14, drag.from.x - 12), bounds.width - 14)
        let y = min(max(14, drag.from.y - 12), bounds.height - 14)
        let badge = Annotation(shape: .step(number: number, center: ShotPoint(x: x, y: y)), color: .red, width: .medium)
        strokes.append(Stroke(mark: TalkDrawMark(number: number, timeMs: markTime(drag.timestamp)), annotation: annotation, badge: badge))
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        ctx.clear(dirtyRect)
        // Một lớp màu rất nhẹ giữ vùng trong suốt bắt được thao tác chuột trên macOS.
        ctx.setFillColor(NSColor.black.withAlphaComponent(0.05).cgColor)
        ctx.fill(dirtyRect)
        for stroke in strokes { ScreenshotRenderer.draw(stroke.annotation, in: ctx, source: nil, scale: 1) }
        for stroke in strokes { ScreenshotRenderer.draw(stroke.badge, in: ctx, source: nil, scale: 1) }
        if let drag, let annotation = draft(drag) { ScreenshotRenderer.draw(annotation, in: ctx, source: nil, scale: 1) }
    }

    private func draft(_ drag: Drag) -> Annotation? {
        let shape = tool == .pen ? AnnotationDraft.penShape(drag.points) : AnnotationDraft.shape(tool: tool, from: drag.from, to: drag.to, constrain: false)
        return shape.map { Annotation(shape: $0, color: .red, width: .medium) }
    }
}
