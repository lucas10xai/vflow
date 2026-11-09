import Foundation

/// Hình học của HUD kiểu "Dynamic Island": MỘT VIÊN THUỐC đen lơ lửng ngay dưới notch (máy không notch: ngay
/// dưới thanh menu), mọc ra từ notch khi bắt đầu ghi. Nhãn trạng thái nằm giữa viên, ánh sáng chạy dọc mép
/// dưới; chữ chạy trực tiếp (nếu có) nằm dưới nhãn. Một dòng ⇒ viên thuốc tròn đầu; nhiều dòng ⇒ khối bo
/// góc `maxCornerRadius`. Hàm THUẦN (không AppKit), test được; lớp AppKit (`OverlayPanel.swift`,
/// `IslandView.swift`) đo notch/chữ thật rồi đưa vào đây.
public enum IslandLayout {
    public static let pillHeight = 44.0
    public static let minWidth = 176.0
    public static let horizontalPadding = 24.0
    public static let verticalPadding = 12.0
    public static let bodySpacing = 4.0
    /// Khe giữa đáy notch (hoặc thanh menu) và viên thuốc — viên LƠ LỬNG, không dính notch.
    public static let topGap = 8.0
    public static let maxCornerRadius = 24.0
    /// Lề trong suốt quanh hình để bóng đổ không bị cắt bởi mép panel.
    public static let shadowMargin = 28.0
    /// Chiều cao một dòng nhãn (13 pt) / một dòng chữ chạy trực tiếp (12 pt).
    public static let textLineHeight = 17.0
    public static let previewLineHeight = 15.0
    /// Trạng thái THU (trước khi mở / sau khi đóng): viên nhỏ chìm trong notch.
    public static let collapsedWidth = 56.0
    public static let collapsedHeight = 12.0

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
        /// Kích thước viên thuốc khi đã mở.
        public var width: Double
        public var height: Double
        public var cornerRadius: Double
        /// Tung độ đỉnh viên trong panel khi mở / khi thu (thu: nằm lọt trong notch).
        public var topOffset: Double
        public var collapsedTopOffset: Double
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

    /// Bề rộng tối đa của một khối chữ: trần cả viên trừ hai lề.
    public static func textMaxWidth(maxWidth: Double) -> Double {
        max(0, maxWidth - 2 * horizontalPadding)
    }

    /// `label`/`preview`: kích thước ĐÃ ĐO (`nil` = không có). `maxWidth`: trần bề rộng cả viên
    /// (`OverlaySize.maxContainerWidth`); không bao giờ nhỏ hơn `minWidth`.
    public static func metrics(notch: Notch?, label: Body?, preview: Body?, maxWidth: Double) -> Metrics {
        let topInset = notch?.height ?? 0
        let textWidth = max(label?.width ?? 0, preview?.width ?? 0)
        let natural = max(minWidth, textWidth + 2 * horizontalPadding)
        let width = min(natural, max(maxWidth, minWidth))
        let contentHeight = (label?.height ?? 0)
            + (preview.map { (label == nil ? 0 : bodySpacing) + $0.height } ?? 0)
        let height = max(pillHeight, contentHeight + 2 * verticalPadding)
        return Metrics(width: width, height: height, cornerRadius: min(height / 2, maxCornerRadius),
                       topOffset: topInset + topGap, collapsedTopOffset: topInset - collapsedHeight)
    }

    /// Chiều cao tối đa của viên: nhãn tối đa 2 dòng + chữ chạy trực tiếp tối đa `previewLines` dòng.
    public static func maxPillHeight(previewLines: Int) -> Double {
        max(pillHeight, 2 * verticalPadding + 2 * textLineHeight
            + (previewLines > 0 ? bodySpacing + Double(previewLines) * previewLineHeight : 0))
    }

    /// Khung panel cố định (trong suốt, bấm xuyên) đủ chứa viên ở cỡ lớn nhất + lề bóng — panel KHÔNG đổi
    /// cỡ theo nội dung, hoạt ảnh mở/đóng chạy hoàn toàn trong SwiftUI.
    public static func canvasSize(notch: Notch?, maxWidth: Double, previewLines: Int) -> (width: Double, height: Double) {
        (maxWidth + 2 * shadowMargin,
         (notch?.height ?? 0) + topGap + maxPillHeight(previewLines: previewLines) + shadowMargin)
    }
}
