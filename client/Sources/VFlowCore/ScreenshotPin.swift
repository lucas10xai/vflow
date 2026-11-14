import Foundation

// Ảnh ghim: cửa sổ nổi chứa ảnh vừa chụp, kéo được, phóng/thu bằng cuộn chuột, đổi độ trong suốt. Phần thuần.

public enum PinZoom {
    public static let minScale = 0.1
    public static let maxScale = 8.0
    /// Cạnh ngắn nhất (điểm) để cửa sổ ghim còn bấm/kéo được.
    public static let minSide = 48.0

    /// Tỉ lệ hiện tại (cạnh rộng so với ảnh gốc) sau khi cuộn `deltaY` điểm: cuộn lên (deltaY > 0) ⇒ phóng, xuống ⇒ thu.
    /// Kẹp trong [minScale, maxScale] và không để cạnh ngắn nhất nhỏ hơn `minSide`.
    public static func scale(current: Double, deltaY: Double, originalWidth: Double, originalHeight: Double) -> Double {
        let proposed = current * exp(deltaY * 0.01)
        let floorByShortSide = minSide / max(1, min(originalWidth, originalHeight))
        return min(maxScale, max(proposed, minScale, floorByShortSide))
    }

    /// Khung mới sau khi đổi tỉ lệ, GIỮ NGUYÊN TÂM cửa sổ.
    public static func resized(frame: ShotRect, originalWidth: Double, originalHeight: Double, scale: Double) -> ShotRect {
        let w = originalWidth * scale, h = originalHeight * scale
        return ShotRect(minX: frame.midX - w / 2, minY: frame.midY - h / 2, width: w, height: h)
    }
}

public enum PinOpacity: Double, CaseIterable, Sendable {
    case full = 1.0, high = 0.8, medium = 0.6, low = 0.4, faint = 0.2

    public var title: String { "\(Int(rawValue * 100))%" }
}

public enum PinPolicy {
    /// Số ảnh ghim tối đa cùng lúc; ghim thêm thì đóng cái CŨ nhất (mỗi ảnh giữ một bitmap trong RAM).
    public static let maxPins = 20
}
