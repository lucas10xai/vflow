import Foundation

// Kính lúp khi kéo chọn vùng: phóng to lưới pixel quanh con trỏ để căn chính xác, kèm mã màu pixel. Hình học thuần.

public enum MagnifierLayout {
    /// Số pixel mỗi cạnh của lưới được phóng (lẻ để có một ô chính giữa).
    public static let gridSize = 15
    public static let zoom = 8.0
    /// Cạnh vùng phóng (điểm màn hình).
    public static var size: Double { Double(gridSize) * zoom }
    /// Dải chữ bên dưới (toạ độ + mã màu).
    public static let footerHeight = 34.0
    public static let offset = 22.0

    public static var totalHeight: Double { size + footerHeight }

    /// Khung kính lúp: mặc định phía dưới-phải con trỏ cách `offset`; hết chỗ bên phải thì lật sang trái, hết chỗ dưới
    /// thì lật lên trên; luôn nằm trong `bounds`.
    public static func rect(cursor: ShotPoint, bounds: ShotRect) -> ShotRect {
        var x = cursor.x + offset
        var y = cursor.y + offset
        if x + size > bounds.maxX { x = cursor.x - offset - size }
        if y + totalHeight > bounds.maxY { y = cursor.y - offset - totalHeight }
        x = min(max(x, bounds.minX), max(bounds.minX, bounds.maxX - size))
        y = min(max(y, bounds.minY), max(bounds.minY, bounds.maxY - totalHeight))
        return ShotRect(minX: x, minY: y, width: size, height: totalHeight)
    }
}

public enum MagnifierSampling {
    public struct Window: Equatable, Sendable {
        /// Vùng pixel `grid × grid` lấy từ ảnh gốc.
        public var rect: PixelRect
        /// Cột/hàng (trong lưới) của pixel dưới con trỏ — khác chính giữa khi con trỏ sát mép ảnh.
        public var centerColumn: Int
        public var centerRow: Int
    }

    /// Cửa sổ lưới quanh pixel `(cx, cy)` (gốc trên-trái). Sát mép thì DỊCH vào trong (lưới luôn đủ `grid × grid`,
    /// không co lại). `nil` nếu ảnh nhỏ hơn lưới hoặc điểm nằm ngoài ảnh.
    public static func window(centerPixelX cx: Int, centerPixelY cy: Int, imageWidth: Int, imageHeight: Int,
                              grid: Int = MagnifierLayout.gridSize) -> Window? {
        guard grid > 0, imageWidth >= grid, imageHeight >= grid,
              cx >= 0, cy >= 0, cx < imageWidth, cy < imageHeight else { return nil }
        let half = grid / 2
        let x = min(max(cx - half, 0), imageWidth - grid)
        let y = min(max(cy - half, 0), imageHeight - grid)
        return Window(rect: PixelRect(x: x, y: y, width: grid, height: grid), centerColumn: cx - x, centerRow: cy - y)
    }
}

public enum ColorHex {
    /// "#RRGGBB" chữ HOA.
    public static func format(r: UInt8, g: UInt8, b: UInt8) -> String {
        String(format: "#%02X%02X%02X", Int(r), Int(g), Int(b))
    }
}
