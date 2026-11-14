import AppKit
import Combine
import UniformTypeIdentifiers
import VFlowCore

/// Thẻ kết quả hiện giữa vùng chọn (chữ nhận dạng được / bản dịch) — có nút Sao chép và Đóng.
struct ScreenshotResultCard: Equatable {
    enum Kind: Equatable { case ocr, translation }
    var kind: Kind
    var title: String
    var text: String
    /// Dòng phụ nhỏ (vd. "Đã sao chép 12 dòng", ngôn ngữ đích).
    var note: String?
}

/// Trạng thái giọng nói khi đang gõ chú thích bằng giọng (xem `ScreenshotController.insertDictatedText`).
enum ScreenshotDictationBadge: Equatable { case listening, processing }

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
    /// Thông báo ngắn trong lớp phủ (vd. "Đã chép #FF3B30"). Lớp phủ che mất HUD của vflow nên phải tự vẽ.
    @Published private(set) var toast: String?
    @Published var card: ScreenshotResultCard?
    /// Đang chạy việc nền (OCR/dịch/gợi ý che/chụp cuộn) — khoá các nút liên quan.
    @Published var busyLabel: String?
    @Published var dictation: ScreenshotDictationBadge?
    /// Dịch có dùng được không (cần bật "Dịch" ở Cài đặt — gửi chữ ra ngoài máy). Đặt bởi `AppController`.
    @Published var translateHint: String?

    var onCopy: (() -> Void)?
    var onSave: (() -> Void)?
    var onCancel: (() -> Void)?
    var onOCR: (() -> Void)?
    var onSuggestMask: (() -> Void)?
    var onTranslate: (() -> Void)?
    var onPin: (() -> Void)?
    var onScrollCapture: (() -> Void)?
    /// Chốt chữ đang gõ dở trước khi xuất ảnh.
    var onBeforeExport: (() -> Void)?

    /// Phím C: chép mã màu dưới con trỏ (kính lúp).
    var onCopyColor: (() -> Void)?
    private var toastTask: Task<Void, Never>?

    init(shots: [DisplayShot], windows: [WindowInfo]) {
        self.shots = shots
        self.windows = windows
    }

    var canUndo: Bool { stack.canUndo }
    var nextStepNumber: Int { stack.nextStepNumber }
    var canRedo: Bool { stack.canRedo }
    var annotations: [Annotation] { stack.items }
    var hasSelection: Bool { selection != nil }
    var isBusy: Bool { busyLabel != nil }

    func undo() { stack.undo() }
    func redo() { stack.redo() }
    func clearAnnotations() { stack = AnnotationStack() }

    func commit(_ shape: Annotation.Shape) {
        stack.add(Annotation(shape: shape, color: color, width: strokeWidth))
        draft = nil
    }

    /// Thêm nhiều chú thích như MỘT bước hoàn tác (vd. các ô che do "Gợi ý che").
    func commitGroup(_ shapes: [Annotation.Shape], color: ShotColor = .black) {
        stack.addGroup(shapes.map { Annotation(shape: $0, color: color, width: strokeWidth) })
        draft = nil
    }

    func copy() { onCopy?() }
    func save() { onSave?() }
    func cancel() { onCancel?() }

    /// Chọn/bỏ công cụ: bấm lại công cụ đang dùng thì BỎ chọn (về lại chế độ dời/đổi cỡ vùng).
    func toggle(_ t: AnnotationTool) { tool = (tool == t) ? nil : t }

    /// Hiện thông báo ngắn trong lớp phủ rồi tự tắt sau `seconds`.
    func showToast(_ text: String, seconds: Double = 1.8) {
        toast = text
        toastTask?.cancel()
        toastTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled else { return }
            self?.toast = nil
        }
    }

    func dismissCard() { card = nil }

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

    /// Ảnh GỐC của vùng chọn, KHÔNG có chú thích — cho OCR (chữ bị mosaic/che/vẽ đè sẽ không đọc được).
    func renderPlainSelection() -> CGImage? {
        guard let sel = selection, let i = activeDisplay, i < shots.count else { return nil }
        return ScreenshotRenderer.export(source: shots[i].image, scale: shots[i].scale, selection: sel, annotations: [])
    }

    /// Kích thước điểm của ảnh xuất ra (để NSImage giữ đúng cỡ trên Retina).
    var resultPointSize: CGSize? {
        guard let sel = selection else { return nil }
        return CGSize(width: sel.width, height: sel.height)
    }

    /// Khung vùng chọn trong toạ độ AppKit toàn cục (gốc dưới-trái màn hình chính) — nơi ảnh ghim hiện ra.
    var selectionAppKitFrame: NSRect? {
        guard let sel = selection, let i = activeDisplay, i < shots.count else { return nil }
        let r = ScreenshotSpace.appKitRect(forLocal: sel, displayFrame: shots[i].appKitFrame.shotRect)
        return NSRect(x: r.minX, y: r.minY, width: r.width, height: r.height)
    }

    // MARK: kéo ảnh ra khỏi thanh công cụ

    /// Gói dữ liệu cho thao tác kéo-thả: PNG qua `registerDataRepresentation` (trình duyệt, ứng dụng nhận dữ liệu ảnh)
    /// và qua tệp tạm (Finder, Mail…) — tệp tạm chỉ được GHI khi bên nhận thật sự đòi, và bị xoá khi lượt chụp kết thúc.
    func makeDragProvider() -> NSItemProvider {
        onBeforeExport?()
        let provider = NSItemProvider()
        guard let image = renderResult(), let png = ScreenshotRenderer.pngData(image) else { return provider }
        let name = ScreenshotNaming.fileName(date: Date())
        provider.suggestedName = (name as NSString).deletingPathExtension
        provider.registerDataRepresentation(forTypeIdentifier: UTType.png.identifier, visibility: .all) { completion in
            completion(png, nil)
            return nil
        }
        provider.registerFileRepresentation(forTypeIdentifier: UTType.png.identifier, fileOptions: [], visibility: .all) { completion in
            do { completion(try ScreenshotDragStaging.write(png, named: name), false, nil) } catch { completion(nil, false, error) }
            return nil
        }
        return provider
    }

    /// Ảnh thu nhỏ (≤ 180 pt) làm hình đi theo con trỏ khi kéo.
    func makeDragPreview() -> NSImage? {
        guard let image = renderResult(), let size = resultPointSize else { return nil }
        let scale = min(1, 180 / max(size.width, size.height))
        return NSImage(cgImage: image, size: NSSize(width: size.width * scale, height: size.height * scale))
    }
}

/// Thư mục tạm cho tệp kéo-thả. Ảnh chụp có thể nhạy cảm nên: thư mục 0700, tệp 0600, xoá khi lượt chụp kết thúc và khi
/// app khởi động (phòng trường hợp app thoát đột ngột).
enum ScreenshotDragStaging {
    static var directory: URL { FileManager.default.temporaryDirectory.appendingPathComponent("vflow-drag", isDirectory: true) }

    static func write(_ data: Data, named name: String) throws -> URL {
        let fm = FileManager.default
        try fm.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let url = directory.appendingPathComponent(name)
        try data.write(to: url, options: .atomic)
        try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        return url
    }

    static func cleanup() { try? FileManager.default.removeItem(at: directory) }
}

extension NSRect {
    /// Khung dạng `ShotRect` (cùng số, không đổi hệ toạ độ).
    var shotRect: ShotRect { ShotRect(minX: Double(minX), minY: Double(minY), width: Double(width), height: Double(height)) }
}
