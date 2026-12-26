import AppKit
import Combine
import UniformTypeIdentifiers
import VFlowCore

/// Thẻ kết quả hiện giữa vùng chọn (chữ nhận dạng được / bản dịch) — có nút Sao chép và Đóng.
struct ScreenshotResultCard: Equatable {
    enum Extra: Equatable { case codes([String]), table(ScreenshotOCRTable), annotations }
    var title: String
    var text: String
    var note: String?
    var extra: Extra? = nil
}

struct ScreenshotEditSource: @unchecked Sendable {
    let image: CGImage
    let scale: CGFloat
    let annotations: [Annotation]
    let backdrop: ScreenshotBackdrop?

    func document() throws -> ScreenshotDocument {
        guard let png = ScreenshotRenderer.pngData(image) else { throw CocoaError(.fileWriteUnknown) }
        return ScreenshotDocument(originalPNG: png, scale: scale, annotations: annotations, backdrop: backdrop)
    }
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
    let editingImage: Bool

    @Published var backdrop: ScreenshotBackdrop?
    @Published var showsBackdrop = false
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
    var onCodes: (() -> Void)?
    var onTable: (() -> Void)?
    var onSuggestMask: (() -> Void)?
    var onTranslate: (() -> Void)?
    var onPin: (() -> Void)?
    var onScrollCapture: (() -> Void)?
    /// Chốt chữ đang gõ dở trước khi xuất ảnh.
    var onBeforeExport: (() -> Void)?

    /// Phím C: chép mã màu dưới con trỏ (kính lúp).
    var onCopyColor: (() -> Void)?
    private var toastTask: Task<Void, Never>?

    init(shots: [DisplayShot], windows: [WindowInfo], edit: ScreenshotEditSource? = nil) {
        self.shots = shots
        self.windows = windows
        self.editingImage = edit != nil
        if let edit, let shot = shots.first {
            backdrop = edit.backdrop
            stack = AnnotationStack(restoring: edit.annotations)
            activeDisplay = 0
            selection = shot.bounds
        }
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

    func changeAnnotation(at index: Int, to shape: Annotation.Shape?) { stack.replace(at: index, with: shape) }

    private func allowsAdding(_ count: Int) -> Bool {
        // Không bao giờ tự gỡ một ô che chỉ vì người dùng vừa thêm một chú thích mới.
        guard annotations.count + count <= AnnotationStack.maxCount else {
            draft = nil
            showToast("Đã tới giới hạn chú thích; hãy xoá hoặc hoàn tác bớt chú thích không cần dùng", seconds: 4)
            return false
        }
        return true
    }

    func commit(_ shape: Annotation.Shape) {
        guard allowsAdding(1) else { return }
        stack.add(Annotation(shape: shape, color: color, width: strokeWidth))
        draft = nil
    }

    /// Thêm nhiều chú thích như MỘT bước hoàn tác (vd. các ô che do "Gợi ý che").
    @discardableResult
    func commitGroup(_ shapes: [Annotation.Shape], color: ShotColor = .black) -> Bool {
        guard allowsAdding(shapes.count) else { return false }
        stack.addGroup(shapes.map { Annotation(shape: $0, color: color, width: strokeWidth) })
        draft = nil
        return !shapes.isEmpty
    }

    func copy() { onCopy?() }
    func save() { onSave?() }
    func cancel() {
        if showsBackdrop { showsBackdrop = false }
        else if card != nil { dismissCard() }
        else { onCancel?() }
    }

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

    var selectedShot: DisplayShot? { activeDisplay.flatMap { shots.indices.contains($0) ? shots[$0] : nil } }

    /// Vùng làm tròn ra ngoài theo pixel nguồn, cùng hệ tọa độ với chú thích.
    var cropRect: ShotRect? {
        guard let sel = selection, let shot = selectedShot,
              let pixels = ScreenshotRenderer.selectionPixels(source: shot.image, scale: shot.scale, selection: sel) else { return nil }
        return pixels.applying(CGAffineTransform(scaleX: 1 / shot.scale, y: 1 / shot.scale)).shotRect
    }

    func renderResult(previewLimit: CGFloat? = nil, previewBackdrop: ScreenshotBackdrop? = nil) -> CGImage? {
        guard let sel = selection, let shot = selectedShot else { return nil }
        return ScreenshotRenderer.export(source: shot.image, scale: shot.scale, selection: sel, annotations: annotations,
                                         backdrop: previewBackdrop ?? backdrop, previewLimit: previewLimit)
    }

    /// OCR lấy ảnh gốc nhưng biến mọi lớp làm mờ thành che đặc, kể cả khi dịch qua dịch vụ ngoài máy.
    func analysisImage() -> CGImage? {
        guard let sel = selection, let shot = selectedShot else { return nil }
        let masks = annotations.compactMap { annotation in
            annotation.shape.privacyMask.map { Annotation(shape: .redact($0), color: .black, width: .medium) }
        }
        return ScreenshotRenderer.export(source: shot.image, scale: shot.scale, selection: sel, annotations: masks)
    }

    func editSource() -> ScreenshotEditSource? {
        guard let sel = selection, let shot = selectedShot,
              let pixels = ScreenshotRenderer.selectionPixels(source: shot.image, scale: shot.scale, selection: sel),
              let cropped = shot.image.cropping(to: pixels) else { return nil }
        let local = annotations.map {
            Annotation(shape: $0.shape.offsetBy(dx: -pixels.minX / shot.scale, dy: -pixels.minY / shot.scale),
                       color: $0.color, width: $0.width, group: $0.group)
        }
        return ScreenshotEditSource(image: cropped, scale: shot.scale, annotations: local, backdrop: backdrop)
    }

    func pointSize(of image: CGImage) -> CGSize {
        let scale = selectedShot?.scale ?? 1
        return CGSize(width: CGFloat(image.width) / scale, height: CGFloat(image.height) / scale)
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
        guard let image = renderResult(), let png = ScreenshotRenderer.pngData(image) else {
            showToast("Không dựng được ảnh để kéo")
            return NSItemProvider()
        }
        return Self.dragProvider(png: png)
    }

    static func dragProvider(png: Data) -> NSItemProvider {
        let provider = NSItemProvider()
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
        guard let image = renderResult(previewLimit: 360) else { return nil }
        let size = pointSize(of: image)
        let shrink = min(1, 180 / max(size.width, size.height))
        return NSImage(cgImage: image, size: NSSize(width: size.width * shrink, height: size.height * shrink))
    }
}

/// Thư mục tạm cho tệp kéo-thả. Ảnh chụp có thể nhạy cảm nên: thư mục 0700, tệp 0600, xoá khi lượt chụp kết thúc và khi
/// app khởi động (phòng trường hợp app thoát đột ngột).
enum ScreenshotDragStaging {
    static var directory: URL { FileManager.default.temporaryDirectory.appendingPathComponent("vflow-drag", isDirectory: true) }

    static func write(_ data: Data, named name: String) throws -> URL {
        let fm = FileManager.default
        try fm.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        // Tên thư mục riêng mỗi lần kéo: hai ảnh trong cùng giây không ghi đè nhau.
        let sub = directory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: sub, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        let url = sub.appendingPathComponent(name)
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
