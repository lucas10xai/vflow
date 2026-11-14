import Foundation

// Chú thích trên ảnh chụp (kiểu Zalo): hình chữ nhật, elip, mũi tên, bút tự do, chữ, làm mờ (mosaic).
// Toạ độ chú thích là toạ độ MÀN HÌNH (cùng hệ với vùng chọn, xem `ScreenshotGeometry`) — vùng chọn dời/đổi cỡ sau
// khi vẽ không làm lệch chú thích; lúc xuất ảnh mọi thứ bị cắt theo vùng chọn.

public enum AnnotationTool: String, CaseIterable, Sendable {
    case rectangle, ellipse, arrow, pen, text, mosaic

    public var title: String {
        switch self {
        case .rectangle: "Hình chữ nhật"
        case .ellipse: "Hình elip"
        case .arrow: "Mũi tên"
        case .pen: "Bút vẽ"
        case .text: "Chữ"
        case .mosaic: "Làm mờ"
        }
    }

    /// SF Symbol của nút công cụ.
    public var symbol: String {
        switch self {
        case .rectangle: "rectangle"
        case .ellipse: "circle"
        case .arrow: "arrow.up.right"
        case .pen: "pencil.tip"
        case .text: "textformat"
        case .mosaic: "squareshape.split.3x3"
        }
    }

    /// Công cụ có chọn được màu (làm mờ thì không).
    public var usesColor: Bool { self != .mosaic }
}

public enum ShotColor: String, CaseIterable, Sendable {
    case red, yellow, green, blue, white, black

    public var title: String {
        switch self {
        case .red: "Đỏ"
        case .yellow: "Vàng"
        case .green: "Xanh lá"
        case .blue: "Xanh dương"
        case .white: "Trắng"
        case .black: "Đen"
        }
    }

    /// Thành phần sRGB 0…1.
    public var rgb: (r: Double, g: Double, b: Double) {
        switch self {
        case .red: (1.00, 0.23, 0.19)
        case .yellow: (1.00, 0.80, 0.00)
        case .green: (0.20, 0.78, 0.35)
        case .blue: (0.04, 0.52, 1.00)
        case .white: (1, 1, 1)
        case .black: (0, 0, 0)
        }
    }
}

/// Ba mức nét. Một lựa chọn duy nhất quyết định luôn cỡ chữ và cỡ ô mosaic, để thanh công cụ chỉ cần một bộ chọn.
public enum StrokeWidth: String, CaseIterable, Sendable {
    case small, medium, large

    public var title: String {
        switch self {
        case .small: "Mỏng"
        case .medium: "Vừa"
        case .large: "Dày"
        }
    }

    public var lineWidth: Double {
        switch self { case .small: 2; case .medium: 4; case .large: 6 }
    }

    public var fontSize: Double {
        switch self { case .small: 16; case .medium: 22; case .large: 30 }
    }

    /// Cạnh một ô mosaic (điểm).
    public var mosaicBlock: Double {
        switch self { case .small: 8; case .medium: 14; case .large: 22 }
    }
}

public struct Annotation: Equatable, Sendable {
    public enum Shape: Equatable, Sendable {
        case rectangle(ShotRect)
        case ellipse(ShotRect)
        case arrow(from: ShotPoint, to: ShotPoint)
        case pen([ShotPoint])
        /// `origin` = góc trên-trái của khối chữ.
        case text(String, origin: ShotPoint)
        case mosaic(ShotRect)
    }

    public var shape: Shape
    public var color: ShotColor
    public var width: StrokeWidth

    public init(shape: Shape, color: ShotColor, width: StrokeWidth) {
        self.shape = shape; self.color = color; self.width = width
    }
}

/// Danh sách chú thích có hoàn tác/làm lại. Thêm mới sau khi hoàn tác thì xoá nhánh "làm lại" (như mọi trình soạn).
public struct AnnotationStack: Equatable, Sendable {
    public static let maxCount = 200
    public private(set) var items: [Annotation] = []
    private var redoItems: [Annotation] = []

    public init() {}

    public var canUndo: Bool { !items.isEmpty }
    public var canRedo: Bool { !redoItems.isEmpty }

    public mutating func add(_ a: Annotation) {
        if items.count >= Self.maxCount { items.removeFirst() }
        items.append(a)
        redoItems.removeAll()
    }

    @discardableResult public mutating func undo() -> Bool {
        guard let last = items.popLast() else { return false }
        redoItems.append(last)
        return true
    }

    @discardableResult public mutating func redo() -> Bool {
        guard let last = redoItems.popLast() else { return false }
        items.append(last)
        return true
    }
}

/// Dựng hình từ thao tác kéo chuột. `nil` khi quá nhỏ (một cú bấm không tạo ra hình rỗng).
public enum AnnotationDraft {
    public static let minExtent = 3.0
    public static let minArrowLength = 6.0
    public static let minPenStep = 1.5
    public static let maxPenPoints = 5000

    /// `constrain` (giữ ⇧): hình vuông/tròn đều, mũi tên khoá theo bội 45°.
    public static func shape(tool: AnnotationTool, from a: ShotPoint, to b: ShotPoint, constrain: Bool) -> Annotation.Shape? {
        switch tool {
        case .rectangle, .ellipse, .mosaic:
            let r = (constrain && tool != .mosaic) ? square(from: a, to: b) : ShotRect.between(a, b)
            guard r.width >= minExtent, r.height >= minExtent else { return nil }
            switch tool {
            case .rectangle: return .rectangle(r)
            case .ellipse: return .ellipse(r)
            default: return .mosaic(r)
            }
        case .arrow:
            let end = constrain ? snapTo45(from: a, to: b) : b
            guard hypot(end.x - a.x, end.y - a.y) >= minArrowLength else { return nil }
            return .arrow(from: a, to: end)
        case .pen, .text:
            return nil // bút dựng bằng `penAppend`; chữ dựng khi người dùng gõ xong
        }
    }

    /// Hình vuông có cạnh = trục dài hơn, bám góc `a` và hướng về phía `b`.
    public static func square(from a: ShotPoint, to b: ShotPoint) -> ShotRect {
        let dx = b.x - a.x, dy = b.y - a.y
        let side = max(abs(dx), abs(dy))
        let x1 = a.x + (dx >= 0 ? side : -side), y1 = a.y + (dy >= 0 ? side : -side)
        return ShotRect.between(a, ShotPoint(x: x1, y: y1))
    }

    public static func snapTo45(from a: ShotPoint, to b: ShotPoint) -> ShotPoint {
        let dx = b.x - a.x, dy = b.y - a.y
        let len = hypot(dx, dy)
        guard len > 0 else { return b }
        let step = Double.pi / 4
        let angle = (atan2(dy, dx) / step).rounded() * step
        return ShotPoint(x: a.x + len * cos(angle), y: a.y + len * sin(angle))
    }

    /// Thêm điểm cho nét bút; bỏ điểm quá gần điểm cuối (nét mượt, nhẹ) và dừng ở `maxPenPoints`.
    @discardableResult public static func penAppend(_ points: inout [ShotPoint], _ p: ShotPoint) -> Bool {
        guard points.count < maxPenPoints else { return false }
        if let last = points.last, hypot(p.x - last.x, p.y - last.y) < minPenStep { return false }
        points.append(p)
        return true
    }

    /// Một nét bút cần ≥ 2 điểm.
    public static func penShape(_ points: [ShotPoint]) -> Annotation.Shape? { points.count >= 2 ? .pen(points) : nil }

    /// Chữ rỗng/toàn khoảng trắng thì không tạo chú thích.
    public static func textShape(_ text: String, origin: ShotPoint) -> Annotation.Shape? {
        text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : .text(text, origin: origin)
    }
}

/// Mũi tên: thân + đầu tam giác đặc. Thân dừng ở sát đáy đầu mũi tên để không lòi qua mũi nhọn.
public struct ArrowGeometry: Equatable, Sendable {
    public var tail: ShotPoint
    public var shaftEnd: ShotPoint
    public var tip: ShotPoint
    public var left: ShotPoint
    public var right: ShotPoint

    public static func make(from a: ShotPoint, to b: ShotPoint, lineWidth: Double) -> ArrowGeometry? {
        let dx = b.x - a.x, dy = b.y - a.y
        let len = hypot(dx, dy)
        guard len >= 4 else { return nil }
        let ux = dx / len, uy = dy / len
        let headLength = min(len * 0.6, max(12, lineWidth * 4.5))
        let half = headLength * 0.45
        let bx = b.x - ux * headLength, by = b.y - uy * headLength
        // Pháp tuyến (-uy, ux).
        let left = ShotPoint(x: bx - uy * half, y: by + ux * half)
        let right = ShotPoint(x: bx + uy * half, y: by - ux * half)
        let shaftEnd = ShotPoint(x: bx + ux * headLength * 0.3, y: by + uy * headLength * 0.3)
        return ArrowGeometry(tail: a, shaftEnd: shaftEnd, tip: b, left: left, right: right)
    }
}

// MARK: tên tệp, phím tắt

public enum ScreenshotNaming {
    /// "vflow-screenshot-2026-11-14-103005.png" — giờ theo `timeZone` (mặc định múi giờ máy). Chỉ ASCII để mở
    /// được ở mọi nơi.
    public static func fileName(date: Date, timeZone: TimeZone = .current) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = timeZone
        f.dateFormat = "yyyy-MM-dd-HHmmss"
        return "vflow-screenshot-\(f.string(from: date)).png"
    }
}

/// Vài tổ hợp cố định chọn được cho "Chụp màn hình" (cùng cách làm với `ReinsertChordPreset`: không có ô ghi phím tự
/// do vì không kiểm được bàn phím thật). Luôn có ⌘ hoặc nhiều phím bổ trợ để không gõ ra ký tự khi tap chỉ NGHE
/// (không nuốt phím).
public enum ScreenshotChordPreset: String, CaseIterable, Sendable {
    case controlCommandA, optionCommandA, controlOptionCommandS

    public static let defaultPreset: ScreenshotChordPreset = .controlCommandA
    public static var defaultChord: HotkeyChord { defaultPreset.chord }

    public var chord: HotkeyChord {
        switch self {
        case .controlCommandA: HotkeyChord(command: true, control: true, keyCode: 0)
        case .optionCommandA: HotkeyChord(command: true, option: true, keyCode: 0)
        case .controlOptionCommandS: HotkeyChord(command: true, option: true, control: true, keyCode: 1)
        }
    }

    public var title: String {
        switch self {
        case .controlCommandA: "⌃⌘A (mặc định)"
        case .optionCommandA: "⌥⌘A"
        case .controlOptionCommandS: "⌃⌥⌘S"
        }
    }

    /// `nil` khi `chord` không khớp preset nào (dữ liệu cũ/hỏng) — Cài đặt rơi về mặc định.
    public static func matching(_ chord: HotkeyChord) -> ScreenshotChordPreset? {
        allCases.first { $0.chord == chord }
    }
}
