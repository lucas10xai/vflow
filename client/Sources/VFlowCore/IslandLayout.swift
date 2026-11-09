import Foundation

/// Hình học của HUD kiểu "Dynamic Island" (giao diện Siri): một khối đen bo tròn DÍNH vào mép trên màn
/// hình, liền với notch, và PHÌNH XUỐNG từ notch. Phía trên là vùng "ánh sáng" (vòng cung Siri nhiều màu
/// phản ứng theo giọng), phía dưới là nhãn trạng thái + chữ chạy trực tiếp. Hàm THUẦN (không AppKit), test
/// được; lớp AppKit (`OverlayPanel.swift`, `IslandView.swift`) đo notch/chữ thật rồi đưa vào đây.
public enum IslandLayout {
    public static let minWidth = 300.0
    /// Chiều cao vùng ánh sáng, ngay DƯỚI notch (máy không notch: ngay dưới mép trên).
    public static let glowHeight = 52.0
    public static let horizontalPadding = 22.0
    public static let bottomPadding = 16.0
    public static let bodySpacing = 4.0
    /// Hai góc trên loe ra ngoài để hoà vào thanh menu như notch thật; hai góc dưới bo lớn kiểu squircle.
    public static let flare = 8.0
    public static let bottomRadius = 34.0
    /// Lề trong suốt quanh hình để bóng đổ không bị cắt bởi mép panel.
    public static let shadowMargin = 28.0
    /// Chiều cao một dòng nhãn (13 pt) / một dòng chữ chạy trực tiếp (12 pt).
    public static let textLineHeight = 17.0
    public static let previewLineHeight = 15.0
    /// Máy không notch: bề rộng điểm xuất phát khi chưa mở.
    public static let fallbackCollapsedWidth = 120.0

    public struct Notch: Equatable, Sendable {
        public var width: Double
        public var height: Double
        public init(width: Double, height: Double) { self.width = width; self.height = height }
    }

    /// Kích thước ĐÃ ĐO của một khối chữ.
    public struct Body: Equatable, Sendable {
        public var width: Double
        public var height: Double
        public init(width: Double, height: Double) { self.width = width; self.height = height }
    }

    public struct Metrics: Equatable, Sendable {
        /// Kích thước hình khi đã mở (gồm phần loe) — đỉnh hình chạm đỉnh panel.
        public var width: Double
        public var height: Double
        /// Chiều cao phần notch phía trên (0 nếu máy không notch); vùng ánh sáng nằm ngay dưới nó.
        public var topInset: Double
        /// Kích thước lúc CHƯA mở: đúng bằng notch (chìm vào phần cứng); máy không notch thu về 0 cao.
        public var collapsedWidth: Double
        public var collapsedHeight: Double
    }

    /// Notch từ số đo của `NSScreen` (cùng quy ước với `OverlayLayout.auxiliaryAreas`); `nil` nếu máy
    /// không có notch (thiếu một trong hai dải phụ, hoặc `safeTop` ≤ 0, hoặc khe không dương).
    public static func notch(screenFrame: OverlayLayout.Rect, leftWidth: Double?, rightWidth: Double?,
                             safeTop: Double) -> Notch? {
        guard safeTop > 0,
              let aux = OverlayLayout.auxiliaryAreas(screenFrame: screenFrame, leftWidth: leftWidth,
                                                     rightWidth: rightWidth, height: safeTop) else { return nil }
        let width = aux.right.minX - aux.left.maxX
        guard width > 0 else { return nil }
        return Notch(width: width, height: safeTop)
    }

    /// Bề rộng tối đa của một khối chữ: trần cả hình trừ hai lề và hai phần loe.
    public static func textMaxWidth(maxWidth: Double) -> Double {
        max(0, maxWidth - 2 * horizontalPadding - 2 * flare)
    }

    /// `label`/`preview`: kích thước ĐÃ ĐO (`nil` = không có). `maxWidth`: trần bề rộng cả hình
    /// (`OverlaySize.maxContainerWidth`); không bao giờ nhỏ hơn `minWidth`.
    public static func metrics(notch: Notch?, label: Body?, preview: Body?, maxWidth: Double) -> Metrics {
        let topInset = notch?.height ?? 0
        let textWidth = max(label?.width ?? 0, preview?.width ?? 0)
        let natural = max(minWidth, textWidth + 2 * horizontalPadding + 2 * flare)
        let width = min(natural, max(maxWidth, minWidth))
        let height = topInset + glowHeight + (label?.height ?? 0)
            + (preview.map { (label == nil ? 0 : bodySpacing) + $0.height } ?? 0) + bottomPadding
        return Metrics(width: width, height: height, topInset: topInset,
                       collapsedWidth: notch?.width ?? fallbackCollapsedWidth, collapsedHeight: topInset)
    }

    /// Chiều cao tối đa của hình: nhãn tối đa 2 dòng + chữ chạy trực tiếp tối đa `previewLines` dòng.
    public static func maxHeight(notch: Notch?, previewLines: Int) -> Double {
        (notch?.height ?? 0) + glowHeight + 2 * textLineHeight
            + (previewLines > 0 ? bodySpacing + Double(previewLines) * previewLineHeight : 0) + bottomPadding
    }

    /// Khung panel cố định (trong suốt, bấm xuyên) đủ chứa hình ở cỡ lớn nhất + lề bóng — panel KHÔNG đổi
    /// cỡ theo nội dung, hoạt ảnh mở/đóng chạy hoàn toàn trong SwiftUI.
    public static func canvasSize(notch: Notch?, maxWidth: Double, previewLines: Int) -> (width: Double, height: Double) {
        (maxWidth + 2 * shadowMargin, maxHeight(notch: notch, previewLines: previewLines) + shadowMargin)
    }
}
