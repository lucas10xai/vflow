import Foundation

public struct ScreenshotBackdrop: Codable, Equatable, Sendable {
    public enum Fill: String, CaseIterable, Codable, Sendable {
        case dusk, ocean, peach, ink, paper

        public var title: String {
            switch self {
            case .dusk: "Tím hoàng hôn"
            case .ocean: "Xanh đại dương"
            case .peach: "Cam đào"
            case .ink: "Đen than"
            case .paper: "Trắng ngà"
            }
        }
    }

    public enum Aspect: String, CaseIterable, Codable, Sendable {
        case original, square, landscape, portrait

        public var title: String {
            switch self {
            case .original: "Theo ảnh"
            case .square: "1:1"
            case .landscape: "16:9"
            case .portrait: "9:16"
            }
        }

        var ratio: Double? {
            switch self {
            case .original: nil
            case .square: 1
            case .landscape: 16.0 / 9
            case .portrait: 9.0 / 16
            }
        }
    }

    public var fill: Fill
    public var aspect: Aspect
    public var margin: Int
    public var corner: Int
    public var shadow: Bool

    public init(fill: Fill = .dusk, aspect: Aspect = .original, margin: Int = 36, corner: Int = 14, shadow: Bool = true) {
        self.fill = fill; self.aspect = aspect; self.margin = margin; self.corner = corner; self.shadow = shadow
    }
}

/// Tất cả là pixel. Thêm nền bằng cách mở rộng khung, không thu/phóng ảnh gốc.
public struct ScreenshotFrameLayout: Equatable, Sendable {
    public var width: Int
    public var height: Int
    public var image: ShotRect
    public var cornerRadius: Double
    public var shadowRadius: Double

    public static func make(width: Int, height: Int, scale: Double, backdrop: ScreenshotBackdrop) -> Self? {
        guard width > 0, height > 0, scale.isFinite, (0.1...16).contains(scale) else { return nil }
        let margin = (Double(min(max(backdrop.margin, 0), 128)) * scale).rounded(.up)
        var w = Double(width) + margin * 2, h = Double(height) + margin * 2
        if let ratio = backdrop.aspect.ratio {
            if w / h < ratio { w = ceil(h * ratio) } else { h = ceil(w / ratio) }
        }
        // Tránh xin cấp phát một bitmap khổng lồ nếu ép ảnh cuộn dài vào khung ngang.
        guard w * h <= 80_000_000 else { return nil }
        let x = floor((w - Double(width)) / 2), y = floor((h - Double(height)) / 2)
        let corner = min(Double(min(max(backdrop.corner, 0), 64)) * scale, Double(min(width, height)) / 2)
        return Self(width: Int(w), height: Int(h), image: ShotRect(minX: x, minY: y, width: Double(width), height: Double(height)),
                    cornerRadius: corner, shadowRadius: backdrop.shadow ? min(min(x, y) / 2, 20 * scale) : 0)
    }
}

/// Tìm cỡ chữ lớn nhất còn vừa khung, theo đơn vị 1/4 điểm (hàm đo do bộ vẽ cung cấp).
public enum ScreenshotTextFit {
    public static func fontSize(maximum: Double, fits: (Double) -> Bool) -> Double? {
        guard maximum.isFinite, maximum >= 0.25 else { return nil }
        var low = 1, high = Int(min(maximum, 512) * 4), best = 0
        while low <= high {
            let mid = (low + high) / 2
            if fits(Double(mid) / 4) {
                best = mid
                low = mid + 1
            } else {
                high = mid - 1
            }
        }
        return best == 0 ? nil : Double(best) / 4
    }
}

public enum ScreenshotCodeLink {
    /// Không sửa, cắt, đoán scheme hay mở loại liên kết khác. Hiện `absoluteString` trước khi cho bấm mở.
    public static func webURL(for payload: String) -> URL? {
        guard !payload.isEmpty, !payload.contains("\\"),
              payload.unicodeScalars.allSatisfy({ !CharacterSet.whitespacesAndNewlines.contains($0)
                  && !CharacterSet.controlCharacters.contains($0) && $0.properties.generalCategory != .format }),
              let url = URL(string: payload, encodingInvalidCharacters: false),
              let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let scheme = parts.scheme?.lowercased(), scheme == "http" || scheme == "https",
              let host = parts.host, !host.isEmpty,
              parts.user == nil, parts.password == nil,
              parts.port.map({ (1...65_535).contains($0) }) ?? true else { return nil }
        var bytes = payload.utf8.makeIterator()
        func hex(_ byte: UInt8?) -> Bool {
            guard let byte else { return false }
            return (48...57).contains(byte) || (65...70).contains(byte) || (97...102).contains(byte)
        }
        while let byte = bytes.next() {
            if byte == 37, !hex(bytes.next()) || !hex(bytes.next()) { return nil }
        }
        return url
    }
}
