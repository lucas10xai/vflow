import Foundation

// Chú thích trên ảnh chụp (kiểu Zalo): hình chữ nhật, elip, mũi tên (thẳng/cong), bút, bút dạ, chữ, đánh số bước, làm mờ
// (mosaic), che kín. Toạ độ chú thích là toạ độ MÀN HÌNH (cùng hệ với vùng chọn, xem `ScreenshotGeometry`) — vùng chọn
// dời/đổi cỡ sau khi vẽ không làm lệch chú thích; lúc xuất ảnh mọi thứ bị cắt theo vùng chọn.

public enum AnnotationTool: String, CaseIterable, Sendable {
    case rectangle, ellipse, arrow, curvedArrow, pen, highlighter, text, step, mosaic, redact, spotlight

    public var title: String {
        switch self {
        case .rectangle: "Hình chữ nhật"
        case .ellipse: "Hình elip"
        case .arrow: "Mũi tên"
        case .curvedArrow: "Mũi tên cong"
        case .pen: "Bút vẽ"
        case .highlighter: "Bút dạ (đánh dấu)"
        case .text: "Chữ"
        case .step: "Đánh số bước"
        case .mosaic: "Làm mờ (mosaic)"
        case .redact: "Che kín"
        case .spotlight: "Spotlight (làm tối bên ngoài)"
        }
    }

    /// SF Symbol của nút công cụ.
    public var symbol: String {
        switch self {
        case .rectangle: "rectangle"
        case .ellipse: "circle"
        case .arrow: "arrow.up.right"
        case .curvedArrow: "arrow.turn.up.right"
        case .pen: "pencil.tip"
        case .highlighter: "highlighter"
        case .text: "textformat"
        case .step: "1.circle"
        case .mosaic: "squareshape.split.3x3"
        case .redact: "rectangle.fill"
        case .spotlight: "viewfinder"
        }
    }

    public var usesColor: Bool { self != .mosaic && self != .redact && self != .spotlight }

    public var usesWidth: Bool { self != .redact && self != .spotlight }

    /// Vẽ tự do bằng cách rê chuột (nhiều điểm) thay vì kéo hai đầu.
    public var isFreehand: Bool { self == .pen || self == .highlighter }
}

public enum ShotColor: String, CaseIterable, Codable, Sendable {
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

/// Ba mức nét. Một lựa chọn duy nhất quyết định luôn cỡ chữ, cỡ ô mosaic, bề rộng bút dạ và cỡ số bước, để thanh công cụ
/// chỉ cần một bộ chọn.
public enum StrokeWidth: String, CaseIterable, Codable, Sendable {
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

    /// Cạnh một ô mosaic (điểm). Ô LỚN để chữ nhỏ bên dưới không đọc lại/khôi phục được (mosaic ô nhỏ có thể bị
    /// khôi phục); muốn chắc chắn hơn nữa thì dùng "Che kín".
    public var mosaicBlock: Double {
        switch self { case .small: 10; case .medium: 16; case .large: 24 }
    }

    /// Bề rộng nét bút dạ (điểm).
    public var highlightWidth: Double {
        switch self { case .small: 10; case .medium: 16; case .large: 24 }
    }
}

public struct Annotation: Codable, Equatable, Sendable {
    public enum Shape: Codable, Equatable, Sendable {
        case rectangle(ShotRect)
        case ellipse(ShotRect)
        case arrow(from: ShotPoint, to: ShotPoint)
        case curvedArrow(from: ShotPoint, to: ShotPoint)
        case pen([ShotPoint])
        /// Nét bút dạ: bề rộng lớn, nửa trong suốt, nhân màu để chữ bên dưới vẫn đọc được.
        case highlight([ShotPoint])
        /// `origin` = góc trên-trái của khối chữ.
        case text(String, origin: ShotPoint)
        /// Vòng tròn đánh số bước, `center` là tâm.
        case step(number: Int, center: ShotPoint)
        case mosaic(ShotRect)
        /// Khối đen đặc, che hẳn nội dung bên dưới.
        case redact(ShotRect)
        case spotlight(ShotRect)
        case translatedText(String, rect: ShotRect)
    }

    public var shape: Shape
    public var color: ShotColor
    public var width: StrokeWidth
    /// 0 = đứng riêng; ≠ 0 = thuộc một nhóm (vd. các ô che do "Gợi ý che" thêm cùng lúc) — hoàn tác/làm lại cả nhóm một lần.
    public var group: Int

    public init(shape: Shape, color: ShotColor, width: StrokeWidth, group: Int = 0) {
        self.shape = shape; self.color = color; self.width = width; self.group = group
    }
}

/// Danh sách chú thích có hoàn tác/làm lại. Thêm mới sau khi hoàn tác thì xoá nhánh "làm lại" (như mọi trình soạn).
/// Hoàn tác/làm lại lấy cả NHÓM (cùng `group` ≠ 0) trong một lần.
public struct AnnotationStack: Equatable, Sendable {
    public static let maxCount = 200
    public private(set) var items: [Annotation] = []

    private struct Change: Equatable, Sendable {
        var index: Int
        var removed: [Annotation]
        var inserted: [Annotation]
    }

    private var undos: [Change] = []
    private var redos: [Change] = []
    private var nextGroup = 1

    public init() {}

    public init(restoring items: [Annotation]) {
        self.items = Array(items.suffix(Self.maxCount))
        nextGroup = min(self.items.map(\.group).max() ?? 0, 1_000_000) + 1
        rebuildUndo()
    }

    public var canUndo: Bool { !undos.isEmpty }
    public var canRedo: Bool { !redos.isEmpty }

    /// Số đánh dấu bước kế tiếp: lớn nhất đang có + 1 (hoàn tác bước 3 rồi thêm thì lại ra 3).
    public var nextStepNumber: Int {
        let highest = items.compactMap { a -> Int? in
            if case .step(let n, _) = a.shape { return n }
            return nil
        }.max() ?? 0
        return highest + 1
    }

    public mutating func add(_ a: Annotation) { append([a]) }

    /// Thêm nhiều chú thích như MỘT bước (một lần hoàn tác gỡ hết). Mảng rỗng ⇒ không làm gì.
    public mutating func addGroup(_ new: [Annotation]) {
        guard !new.isEmpty else { return }
        let group = nextGroup
        nextGroup += 1
        append(new.suffix(Self.maxCount).map { item in
            var a = item
            a.group = group
            return a
        })
    }

    /// Sửa/xoá một chú thích tại vị trí cũ, không dời các chú thích còn lại.
    public mutating func replace(at index: Int, with shape: Annotation.Shape?) {
        guard items.indices.contains(index), items[index].shape != shape else { return }
        let old = items[index]
        let inserted = shape.map { [Annotation(shape: $0, color: old.color, width: old.width, group: old.group)] } ?? []
        let change = Change(index: index, removed: [old], inserted: inserted)
        apply(change, reversed: false)
        record(change)
    }

    private mutating func append(_ new: [Annotation]) {
        let overflow = max(0, items.count + new.count - Self.maxCount)
        if overflow > 0 {
            items.removeFirst(overflow)
            rebuildUndo()
        }
        let change = Change(index: items.count, removed: [], inserted: new)
        items.append(contentsOf: new)
        record(change)
    }

    private mutating func record(_ change: Change) {
        undos.append(change)
        redos.removeAll()
        if undos.count > Self.maxCount * 2 { undos.removeFirst() }
    }

    private mutating func rebuildUndo() {
        undos.removeAll(keepingCapacity: true)
        var i = 0
        while i < items.count {
            let group = items[i].group
            var end = i + 1
            while group != 0 && end < items.count && items[end].group == group { end += 1 }
            undos.append(Change(index: i, removed: [], inserted: Array(items[i..<end])))
            i = end
        }
    }

    private mutating func apply(_ change: Change, reversed: Bool) {
        let oldCount = reversed ? change.inserted.count : change.removed.count
        items.replaceSubrange(change.index..<(change.index + oldCount), with: reversed ? change.removed : change.inserted)
    }

    @discardableResult public mutating func undo() -> Bool {
        guard let change = undos.popLast() else { return false }
        apply(change, reversed: true)
        redos.append(change)
        return true
    }

    @discardableResult public mutating func redo() -> Bool {
        guard let change = redos.popLast() else { return false }
        apply(change, reversed: false)
        undos.append(change)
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
        case .rectangle, .ellipse, .mosaic, .redact, .spotlight:
            let square = constrain && (tool == .rectangle || tool == .ellipse || tool == .spotlight)
            let r = square ? Self.square(from: a, to: b) : ShotRect.between(a, b)
            guard r.width >= minExtent, r.height >= minExtent else { return nil }
            switch tool {
            case .rectangle: return .rectangle(r)
            case .ellipse: return .ellipse(r)
            case .mosaic: return .mosaic(r)
            case .spotlight: return .spotlight(r)
            default: return .redact(r)
            }
        case .arrow, .curvedArrow:
            let end = constrain ? snapTo45(from: a, to: b) : b
            guard hypot(end.x - a.x, end.y - a.y) >= minArrowLength else { return nil }
            return tool == .arrow ? .arrow(from: a, to: end) : .curvedArrow(from: a, to: end)
        case .pen, .highlighter, .text, .step:
            return nil // bút/bút dạ dựng bằng `penAppend`; chữ dựng khi gõ xong; số bước dựng khi bấm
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

    public static func highlightShape(_ points: [ShotPoint]) -> Annotation.Shape? { points.count >= 2 ? .highlight(points) : nil }

    /// Chữ rỗng/toàn khoảng trắng thì không tạo chú thích.
    public static func textShape(_ text: String, origin: ShotPoint) -> Annotation.Shape? {
        text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : .text(text, origin: origin)
    }
}

/// Vòng tròn đánh số bước: cỡ theo độ dày, màu chữ chọn theo độ tương phản với màu nền.
public enum StepMarker {
    public static func radius(for width: StrokeWidth) -> Double {
        switch width { case .small: 11; case .medium: 14; case .large: 18 }
    }

    /// Chữ đen trên nền sáng (vàng/trắng), chữ trắng trên các màu còn lại.
    public static func textColor(on color: ShotColor) -> ShotColor {
        switch color {
        case .yellow, .white: .black
        default: .white
        }
    }

    /// Số 2 chữ số nhỏ hơn một chút để vẫn nằm gọn trong vòng tròn.
    public static func fontSize(number: Int, radius: Double) -> Double {
        number >= 10 ? radius * 0.95 : radius * 1.15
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

/// Mũi tên cong: thân là đường cong bậc hai từ `tail` qua `control` tới `shaftEnd`; đầu mũi tên quay theo hướng tiếp
/// tuyến ở cuối đường cong (không phải hướng đoạn thẳng nối hai đầu), nên trông liền mạch.
public struct CurvedArrowGeometry: Equatable, Sendable {
    public var tail: ShotPoint
    public var control: ShotPoint
    public var shaftEnd: ShotPoint
    public var tip: ShotPoint
    public var left: ShotPoint
    public var right: ShotPoint

    /// `bend`: độ cong theo tỉ lệ chiều dài (mặc định 0,25); dấu quyết định cong về bên nào so với hướng kéo.
    public static func make(from a: ShotPoint, to b: ShotPoint, lineWidth: Double, bend: Double = 0.25) -> CurvedArrowGeometry? {
        let dx = b.x - a.x, dy = b.y - a.y
        let len = hypot(dx, dy)
        guard len >= 8 else { return nil }
        // Pháp tuyến của đoạn thẳng nối hai đầu.
        let nx = -dy / len, ny = dx / len
        let control = ShotPoint(x: (a.x + b.x) / 2 + nx * len * bend, y: (a.y + b.y) / 2 + ny * len * bend)
        // Tiếp tuyến ở cuối = hướng từ điểm điều khiển tới mũi tên.
        let tx = b.x - control.x, ty = b.y - control.y
        let tlen = hypot(tx, ty)
        guard tlen > 0 else { return nil }
        let ux = tx / tlen, uy = ty / tlen
        let headLength = min(len * 0.45, max(12, lineWidth * 4.5))
        let half = headLength * 0.45
        let bx = b.x - ux * headLength, by = b.y - uy * headLength
        return CurvedArrowGeometry(
            tail: a, control: control,
            shaftEnd: ShotPoint(x: bx + ux * headLength * 0.3, y: by + uy * headLength * 0.3),
            tip: b,
            left: ShotPoint(x: bx - uy * half, y: by + ux * half),
            right: ShotPoint(x: bx + uy * half, y: by - ux * half))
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

/// Tổ hợp "Chụp lại vùng vừa chụp" (mở lớp phủ với vùng cũ đã chọn sẵn).
public enum ScreenshotRepeatChordPreset: String, CaseIterable, Sendable {
    case controlCommandR, controlOptionCommandR

    public static let defaultPreset: ScreenshotRepeatChordPreset = .controlCommandR
    public static var defaultChord: HotkeyChord { defaultPreset.chord }

    public var chord: HotkeyChord {
        switch self {
        case .controlCommandR: HotkeyChord(command: true, control: true, keyCode: 15)
        case .controlOptionCommandR: HotkeyChord(command: true, option: true, control: true, keyCode: 15)
        }
    }

    public var title: String {
        switch self {
        case .controlCommandR: "⌃⌘R (mặc định)"
        case .controlOptionCommandR: "⌃⌥⌘R"
        }
    }

    public static func matching(_ chord: HotkeyChord) -> ScreenshotRepeatChordPreset? {
        allCases.first { $0.chord == chord }
    }
}
