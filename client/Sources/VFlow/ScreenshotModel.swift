import AppKit
import Combine
import VFlowCore

/// Trạng thái dùng chung của MỘT lượt chụp màn hình (mọi cửa sổ phủ, mọi màn hình, và thanh công cụ cùng đọc/ghi
/// vào đây). Toạ độ vùng chọn/chú thích luôn là toạ độ CỤC BỘ của màn hình `activeDisplay` (xem `ScreenshotGeometry`).
@MainActor
final class ScreenshotModel: ObservableObject {
    let shots: [DisplayShot]
    /// Cửa sổ lúc bắt đầu chụp (Quartz toàn cục, trước→sau) — để bấm chọn cả cửa sổ.
    let windows: [WindowInfo]

    @Published var tool: AnnotationTool?
    @Published var color: ShotColor = .red
    @Published var strokeWidth: StrokeWidth = .medium
    @Published private(set) var stack = AnnotationStack()
    @Published var selection: ShotRect?
    @Published var activeDisplay: Int?
    /// Cửa sổ đang rê chuột qua (chưa bấm) — vùng sáng dự kiến.
    @Published var hover: ShotRect?
    @Published var hoverDisplay: Int?
    /// Hình đang kéo dở (chưa thả chuột).
    @Published var draft: Annotation?
    @Published var isEditingText = false

    var onCopy: (() -> Void)?
    var onSave: (() -> Void)?
    var onCancel: (() -> Void)?

    init(shots: [DisplayShot], windows: [WindowInfo]) {
        self.shots = shots
        self.windows = windows
    }

    var canUndo: Bool { stack.canUndo }
    var canRedo: Bool { stack.canRedo }
    var annotations: [Annotation] { stack.items }
    var hasSelection: Bool { selection != nil }

    func undo() { stack.undo() }
    func redo() { stack.redo() }
    func clearAnnotations() { stack = AnnotationStack() }

    func commit(_ shape: Annotation.Shape) {
        stack.add(Annotation(shape: shape, color: color, width: strokeWidth))
        draft = nil
    }

    func copy() { onCopy?() }
    func save() { onSave?() }
    func cancel() { onCancel?() }

    /// Chọn/bỏ công cụ: bấm lại công cụ đang dùng thì BỎ chọn (về lại chế độ dời/đổi cỡ vùng).
    func toggle(_ t: AnnotationTool) { tool = (tool == t) ? nil : t }

    /// Rê chuột trên màn hình `display` ở điểm `p` (khi CHƯA có vùng chọn): tìm cửa sổ ngoài cùng dưới con trỏ.
    func updateHover(display: Int, at p: ShotPoint) {
        guard display < shots.count else { return }
        let shot = shots[display]
        let global = ShotPoint(x: shot.quartzOrigin.x + p.x, y: shot.quartzOrigin.y + p.y)
        // Không loại cửa sổ của vflow: cửa sổ phủ chưa tồn tại lúc chụp danh sách, và người dùng có thể muốn chụp chính vflow.
        let found = WindowPicker.pick(at: global, windows: windows, excludingPID: nil)
            .flatMap { WindowPicker.localFrame(of: $0, displayQuartzOrigin: shot.quartzOrigin, display: shot.bounds) }
        if found != hover || hoverDisplay != (found == nil ? nil : display) {
            hover = found
            hoverDisplay = found == nil ? nil : display
        }
    }

    func clearHover() {
        if hover != nil { hover = nil }
        if hoverDisplay != nil { hoverDisplay = nil }
    }

    /// Ảnh cuối cùng (cắt + chú thích). `nil` nếu chưa có vùng chọn.
    func renderResult() -> CGImage? {
        guard let sel = selection, let i = activeDisplay, i < shots.count else { return nil }
        return ScreenshotRenderer.export(source: shots[i].image, scale: shots[i].scale, selection: sel, annotations: annotations)
    }

    /// Kích thước điểm của ảnh xuất ra (để NSImage giữ đúng cỡ trên Retina).
    var resultPointSize: CGSize? {
        guard let sel = selection else { return nil }
        return CGSize(width: sel.width, height: sel.height)
    }
}
