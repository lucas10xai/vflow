import Foundation

/// Hình học của HUD kiểu "Dynamic Island" — MỘT VIÊN THUỐC đen mọc ra từ notch, lơ lửng ngay dưới notch
/// (máy không notch: ngay dưới thanh menu). Hàm THUẦN (không AppKit), test được; lớp AppKit
/// (`OverlayPanel.swift`) đo notch/chữ thật rồi đưa vào đây.
///
/// Bố cục một hàng: [biểu tượng] [nhãn — chỉ khi có] [sóng âm — chỉ khi đang nghe]; chữ chạy trực tiếp
/// nằm dưới hàng đó. Một dòng ⇒ viên thuốc tròn đầu; nhiều dòng ⇒ khối bo góc `maxCornerRadius`.
public enum IslandLayout {
    public static let pillHeight = 36.0
    public static let minWidth = 56.0
    public static let horizontalPadding = 16.0
    public static let verticalPadding = 9.0
    public static let iconSize = 16.0
    /// 7 vạch × 2,5 pt + 6 khe × 2,5 pt (xem `LevelMeter` ở dạng Island) làm tròn lên.
    public static let meterWidth = 33.0
    public static let meterHeight = 14.0
    public static let itemSpacing = 10.0
    public static let bodySpacing = 4.0
    /// Khe giữa đáy notch (hoặc thanh menu) và viên thuốc — viên thuốc LƠ LỬNG, không dính notch.
    public static let topGap = 8.0
    public static let maxCornerRadius = 22.0
    /// Lề trong suốt quanh hình để bóng đổ không bị cắt bởi mép panel.
    public static let shadowMargin = 24.0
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
        /// Tung độ đỉnh viên thuốc trong panel khi mở / khi thu (thu: nằm lọt trong notch).
        public var topOffset: Double
        public var collapsedTopOffset: Double
        public var hasLabel: Bool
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

    /// Bề rộng tối đa của nhãn: phần còn lại của hàng sau lề, biểu tượng và (nếu có) sóng âm.
    public static func labelMaxWidth(showsMeter: Bool, maxWidth: Double) -> Double {
        let fixed = 2 * horizontalPadding + iconSize + itemSpacing + (showsMeter ? itemSpacing + meterWidth : 0)
        return max(0, maxWidth - fixed)
    }

    /// `label`/`preview`: kích thước ĐÃ ĐO (`nil` = không có). `maxWidth`: trần bề rộng cả viên
    /// (`OverlaySize.maxContainerWidth`); không bao giờ nhỏ hơn hàng gọn.
    public static func metrics(notch: Notch?, label: Body?, preview: Body?, showsMeter: Bool,
                               maxWidth: Double) -> Metrics {
        let topInset = notch?.height ?? 0
        let rowWidth = 2 * horizontalPadding + iconSize
            + (label.map { itemSpacing + $0.width } ?? 0)
            + (showsMeter ? itemSpacing + meterWidth : 0)
        let previewWidth = preview.map { $0.width + 2 * horizontalPadding } ?? 0
        let natural = max(minWidth, rowWidth, previewWidth)
        let width = min(natural, max(maxWidth, minWidth, rowWidth))
        let rowHeight = max(iconSize, showsMeter ? meterHeight : 0, label?.height ?? 0)
        let contentHeight = rowHeight + (preview.map { bodySpacing + $0.height } ?? 0)
        let height = max(pillHeight, contentHeight + 2 * verticalPadding)
        return Metrics(width: width, height: height, cornerRadius: min(height / 2, maxCornerRadius),
                       topOffset: topInset + topGap, collapsedTopOffset: topInset - collapsedHeight,
                       hasLabel: label != nil)
    }

    /// Chiều cao tối đa của viên thuốc: nhãn tối đa 2 dòng + chữ chạy trực tiếp tối đa `previewLines` dòng.
    public static func maxPillHeight(previewLines: Int) -> Double {
        2 * verticalPadding + 2 * textLineHeight
            + (previewLines > 0 ? bodySpacing + Double(previewLines) * previewLineHeight : 0)
    }

    /// Khung panel cố định (trong suốt, bấm xuyên) đủ chứa viên thuốc ở cỡ lớn nhất + lề bóng — panel
    /// KHÔNG đổi cỡ theo nội dung, hoạt ảnh mở/đóng chạy hoàn toàn trong SwiftUI.
    public static func canvasSize(notch: Notch?, maxWidth: Double, previewLines: Int) -> (width: Double, height: Double) {
        (maxWidth + 2 * shadowMargin,
         (notch?.height ?? 0) + topGap + maxPillHeight(previewLines: previewLines) + shadowMargin)
    }
}
