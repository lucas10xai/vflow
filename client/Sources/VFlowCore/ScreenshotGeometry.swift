import Foundation

// Chụp màn hình (kiểu Zalo): kéo chọn vùng hoặc bấm chọn cả cửa sổ, vẽ chú thích rồi sao chép/lưu.
// File này CHỈ chứa hình học/logic thuần (không AppKit, không CoreGraphics) để test được; mọi toạ độ là
// "điểm" (point) theo hệ GÓC TRÊN-TRÁI, trục y hướng XUỐNG, gốc ở góc trên-trái của MÀN HÌNH đang chụp
// (trừ khi ghi rõ là toạ độ Quartz toàn cục). Lớp AppKit (`ScreenshotCanvasView`…) đổi từ/đến NSView/NSScreen.

public struct ShotPoint: Codable, Equatable, Sendable {
    public var x: Double
    public var y: Double
    public init(x: Double, y: Double) { self.x = x; self.y = y }
}

public struct ShotRect: Codable, Equatable, Sendable {
    public var minX: Double
    public var minY: Double
    public var width: Double
    public var height: Double

    public init(minX: Double, minY: Double, width: Double, height: Double) {
        self.minX = minX; self.minY = minY; self.width = width; self.height = height
    }

    public var maxX: Double { minX + width }
    public var maxY: Double { minY + height }
    public var midX: Double { minX + width / 2 }
    public var midY: Double { minY + height / 2 }
    public var isEmpty: Bool { width <= 0 || height <= 0 }

    public func contains(_ p: ShotPoint) -> Bool { p.x >= minX && p.x <= maxX && p.y >= minY && p.y <= maxY }

    /// Hình chữ nhật chuẩn hoá đi qua hai điểm bất kỳ (kéo theo chiều nào cũng ra width/height ≥ 0).
    public static func between(_ a: ShotPoint, _ b: ShotPoint) -> ShotRect {
        ShotRect(minX: min(a.x, b.x), minY: min(a.y, b.y), width: abs(a.x - b.x), height: abs(a.y - b.y))
    }

    public func offsetBy(dx: Double, dy: Double) -> ShotRect {
        ShotRect(minX: minX + dx, minY: minY + dy, width: width, height: height)
    }

    /// Phần giao; `nil` nếu rỗng.
    public func intersection(_ o: ShotRect) -> ShotRect? {
        let x0 = max(minX, o.minX), y0 = max(minY, o.minY)
        let x1 = min(maxX, o.maxX), y1 = min(maxY, o.maxY)
        guard x1 > x0, y1 > y0 else { return nil }
        return ShotRect(minX: x0, minY: y0, width: x1 - x0, height: y1 - y0)
    }

    /// Tịnh tiến để nằm trọn trong `bounds`; lớn hơn `bounds` thì thu nhỏ vừa khít.
    public func clamped(to bounds: ShotRect) -> ShotRect {
        let w = min(width, bounds.width), h = min(height, bounds.height)
        let x = min(max(minX, bounds.minX), bounds.maxX - w)
        let y = min(max(minY, bounds.minY), bounds.maxY - h)
        return ShotRect(minX: x, minY: y, width: w, height: h)
    }
}

/// Tám tay nắm đổi cỡ vùng chọn. Thứ tự: 4 góc rồi 4 cạnh — vùng chọn nhỏ thì tay nắm chồng nhau và góc
/// được ưu tiên (`ScreenshotSelection.hit` duyệt theo thứ tự này).
public enum SelectionHandle: CaseIterable, Sendable {
    case topLeft, topRight, bottomRight, bottomLeft, top, right, bottom, left

    /// -1 = cạnh trái, 0 = không đổi theo trục x, 1 = cạnh phải.
    public var xEdge: Int {
        switch self {
        case .topLeft, .bottomLeft, .left: -1
        case .topRight, .bottomRight, .right: 1
        case .top, .bottom: 0
        }
    }

    /// -1 = cạnh trên, 0 = không đổi theo trục y, 1 = cạnh dưới (y hướng xuống).
    public var yEdge: Int {
        switch self {
        case .topLeft, .topRight, .top: -1
        case .bottomLeft, .bottomRight, .bottom: 1
        case .left, .right: 0
        }
    }

    public func position(in r: ShotRect) -> ShotPoint {
        ShotPoint(x: xEdge < 0 ? r.minX : (xEdge > 0 ? r.maxX : r.midX),
                  y: yEdge < 0 ? r.minY : (yEdge > 0 ? r.maxY : r.midY))
    }
}

public enum SelectionHit: Equatable, Sendable {
    case handle(SelectionHandle)
    case inside
    case outside
}

public enum ScreenshotSelection {
    /// Kéo ngắn hơn ngưỡng này (cả hai trục) coi là BẤM — chọn cả cửa sổ đang rê qua thay vì vùng.
    public static let dragThreshold = 4.0
    /// Cạnh tối thiểu của vùng chọn sau khi đổi cỡ.
    public static let minSize = 8.0
    public static let handleHitRadius = 9.0

    public static func isClick(from a: ShotPoint, to b: ShotPoint) -> Bool {
        abs(a.x - b.x) < dragThreshold && abs(a.y - b.y) < dragThreshold
    }

    /// Vùng kéo từ `a` tới `b`, đã kẹp trong `bounds` (màn hình đang chụp).
    public static func rect(from a: ShotPoint, to b: ShotPoint, within bounds: ShotRect) -> ShotRect {
        ShotRect.between(clamp(a, to: bounds), clamp(b, to: bounds))
    }

    public static func clamp(_ p: ShotPoint, to bounds: ShotRect) -> ShotPoint {
        ShotPoint(x: min(max(p.x, bounds.minX), bounds.maxX), y: min(max(p.y, bounds.minY), bounds.maxY))
    }

    public static func hit(_ p: ShotPoint, selection: ShotRect, handleRadius: Double = handleHitRadius) -> SelectionHit {
        for h in SelectionHandle.allCases {
            let hp = h.position(in: selection)
            if hypot(p.x - hp.x, p.y - hp.y) <= handleRadius { return .handle(h) }
        }
        return selection.contains(p) ? .inside : .outside
    }

    /// Kéo tay nắm `handle` tới `p`. Kéo vượt qua cạnh đối diện thì vùng LẬT sang bên kia (không kẹt), cạnh
    /// đối diện đứng yên. Luôn nằm trong `bounds` và không nhỏ hơn `minSize`.
    public static func resize(_ r: ShotRect, handle: SelectionHandle, to p: ShotPoint, within bounds: ShotRect,
                              minSize: Double = minSize) -> ShotRect {
        var x0 = r.minX, x1 = r.maxX, y0 = r.minY, y1 = r.maxY
        let c = clamp(p, to: bounds)
        if handle.xEdge != 0 {
            (x0, x1) = axis(moving: c.x, fixed: handle.xEdge < 0 ? r.maxX : r.minX, minSize: minSize, lo: bounds.minX, hi: bounds.maxX)
        }
        if handle.yEdge != 0 {
            (y0, y1) = axis(moving: c.y, fixed: handle.yEdge < 0 ? r.maxY : r.minY, minSize: minSize, lo: bounds.minY, hi: bounds.maxY)
        }
        return ShotRect(minX: x0, minY: y0, width: x1 - x0, height: y1 - y0)
    }

    private static func axis(moving m: Double, fixed f: Double, minSize: Double, lo: Double, hi: Double) -> (Double, Double) {
        var a = min(m, f), b = max(m, f)
        if b - a < minSize {
            if m >= f {
                b = f + minSize
                if b > hi { b = hi; a = hi - minSize } else { a = f }
            } else {
                a = f - minSize
                if a < lo { a = lo; b = lo + minSize } else { b = f }
            }
        }
        return (a, b)
    }

    /// Dời cả vùng chọn, kẹp để không ra ngoài `bounds`.
    public static func move(_ r: ShotRect, dx: Double, dy: Double, within bounds: ShotRect) -> ShotRect {
        r.offsetBy(dx: dx, dy: dy).clamped(to: bounds)
    }

    /// Góc trên-trái của thanh công cụ: ưu tiên NGAY DƯỚI vùng chọn, căn phải; hết chỗ dưới thì lên TRÊN; cả hai
    /// đều hết (vùng chọn gần như cả màn hình) thì nằm TRONG vùng chọn, sát đáy. Luôn kẹp ngang trong `bounds`.
    public static func toolbarOrigin(selection s: ShotRect, toolbar size: (width: Double, height: Double),
                                     within bounds: ShotRect, margin: Double = 8) -> ShotPoint {
        let x = min(max(s.maxX - size.width, bounds.minX), max(bounds.minX, bounds.maxX - size.width))
        let below = s.maxY + margin
        if below + size.height <= bounds.maxY { return ShotPoint(x: x, y: below) }
        let above = s.minY - margin - size.height
        if above >= bounds.minY { return ShotPoint(x: x, y: above) }
        return ShotPoint(x: x, y: max(bounds.minY, s.maxY - margin - size.height))
    }

    /// Nhãn kích thước ("1280 × 720"): ngay TRÊN góc trên-trái vùng chọn; sát mép trên màn hình thì nằm TRONG.
    public static func sizeLabelOrigin(selection s: ShotRect, label size: (width: Double, height: Double),
                                       within bounds: ShotRect, margin: Double = 6) -> ShotPoint {
        let x = min(max(s.minX, bounds.minX), max(bounds.minX, bounds.maxX - size.width))
        let above = s.minY - margin - size.height
        return ShotPoint(x: x, y: above >= bounds.minY ? above : s.minY + margin)
    }
}

// MARK: chọn cửa sổ

/// Một cửa sổ trên màn hình (từ `CGWindowListCopyWindowInfo`), toạ độ Quartz TOÀN CỤC: gốc ở góc trên-trái của
/// màn hình CHÍNH, y hướng xuống.
public struct WindowInfo: Equatable, Sendable {
    public var id: Int
    public var ownerPID: Int
    public var layer: Int
    public var alpha: Double
    public var frame: ShotRect

    public init(id: Int, ownerPID: Int, layer: Int, alpha: Double, frame: ShotRect) {
        self.id = id; self.ownerPID = ownerPID; self.layer = layer; self.alpha = alpha; self.frame = frame
    }
}

public enum WindowPicker {
    /// Cửa sổ NGOÀI CÙNG chứa `point` (toạ độ Quartz toàn cục) trong danh sách đã xếp TRƯỚC→SAU (đúng thứ tự
    /// `CGWindowListCopyWindowInfo`). Chỉ cửa sổ thường (layer 0, thanh menu/Dock/overlay bị bỏ), không trong suốt,
    /// đủ lớn (`minSide`), và không phải của `excludingPID` (chính vflow).
    public static func pick(at point: ShotPoint, windows: [WindowInfo], excludingPID: Int?, minSide: Double = 40) -> WindowInfo? {
        windows.first { w in
            w.layer == 0 && w.alpha > 0.01 && w.ownerPID != excludingPID
                && w.frame.width >= minSide && w.frame.height >= minSide && w.frame.contains(point)
        }
    }

    /// Gốc Quartz (góc trên-trái, y xuống) của một màn hình, từ khung AppKit của nó (gốc DƯỚI-trái màn hình chính,
    /// y hướng LÊN) và chiều cao màn hình chính.
    public static func quartzOrigin(ofScreenFrame f: ShotRect, primaryScreenHeight: Double) -> ShotPoint {
        ShotPoint(x: f.minX, y: primaryScreenHeight - f.maxY)
    }

    /// Khung cửa sổ trong toạ độ CỤC BỘ của màn hình (gốc trên-trái màn hình đó), đã cắt theo `display`.
    public static func localFrame(of w: WindowInfo, displayQuartzOrigin o: ShotPoint, display: ShotRect) -> ShotRect? {
        w.frame.offsetBy(dx: -o.x, dy: -o.y).intersection(display)
    }
}

// MARK: cắt ảnh theo pixel

public struct PixelRect: Equatable, Sendable {
    public var x: Int
    public var y: Int
    public var width: Int
    public var height: Int
    public init(x: Int, y: Int, width: Int, height: Int) { self.x = x; self.y = y; self.width = width; self.height = height }
}

public enum ScreenshotPixels {
    /// Vùng cắt trên ảnh gốc (pixel, gốc trên-trái) cho vùng chọn tính bằng điểm: nhân `scale` (Retina = 2), làm
    /// tròn RA NGOÀI (không mất viền), kẹp trong ảnh. `nil` nếu rỗng.
    public static func cropRect(selection s: ShotRect, scale: Double, imageWidth: Int, imageHeight: Int) -> PixelRect? {
        let x0 = max(0, Int((s.minX * scale).rounded(.down)))
        let y0 = max(0, Int((s.minY * scale).rounded(.down)))
        let x1 = min(imageWidth, Int((s.maxX * scale).rounded(.up)))
        let y1 = min(imageHeight, Int((s.maxY * scale).rounded(.up)))
        guard x1 > x0, y1 > y0 else { return nil }
        return PixelRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0)
    }

    /// "1280 × 720" — kích thước hiện trên nhãn: tính bằng PIXEL THẬT của ảnh xuất ra (Retina nhân đôi).
    public static func sizeText(selection s: ShotRect, scale: Double) -> String {
        "\(Int((s.width * scale).rounded())) × \(Int((s.height * scale).rounded()))"
    }
}

// MARK: đổi hệ toạ độ

public enum ScreenshotSpace {
    /// Vùng cục bộ của màn hình (gốc TRÊN-trái, y xuống) → khung AppKit toàn cục (gốc DƯỚI-trái màn hình chính, y lên).
    /// `displayFrame`: khung AppKit của màn hình đó. Dùng để đặt ảnh ghim đúng chỗ vùng vừa chọn.
    public static func appKitRect(forLocal r: ShotRect, displayFrame f: ShotRect) -> ShotRect {
        ShotRect(minX: f.minX + r.minX, minY: f.minY + (f.height - r.maxY), width: r.width, height: r.height)
    }

    /// Chiều ngược lại: khung AppKit toàn cục → vùng cục bộ của màn hình có khung `displayFrame`.
    public static func localRect(forAppKit r: ShotRect, displayFrame f: ShotRect) -> ShotRect {
        ShotRect(minX: r.minX - f.minX, minY: f.height - (r.maxY - f.minY), width: r.width, height: r.height)
    }
}
