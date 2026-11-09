import Foundation

/// Hình học của HUD kiểu "Dynamic Island" — thanh ghi âm mọc ra từ notch. Hàm THUẦN (không AppKit),
/// test được. Lớp AppKit (`OverlayPanel.swift`) đo notch/chữ thật rồi đưa vào đây.
///
/// Bố cục: một HÀNG notch (cao đúng notch; hai "cánh" trái/phải cạnh notch chứa biểu tượng trạng thái và
/// sóng âm) + một THÂN tuỳ chọn bên dưới (nhãn chế độ/thông báo + chữ chạy trực tiếp). Hình đen liền
/// với notch phần cứng; hai góc trên loe ra ngoài `flare` điểm (như notch thật hoà vào thanh menu).
public enum IslandLayout {
    /// Bề rộng mỗi cánh (biểu tượng ở cánh trái, sóng âm ở cánh phải).
    public static let wingWidth = 44.0
    /// Độ loe của hai góc trên — hình rộng hơn nội dung `flare` mỗi bên.
    public static let flare = 6.0
    /// Máy KHÔNG notch: chiều cao hàng đảo và khe giữa hai cánh.
    public static let fallbackRowHeight = 30.0
    public static let fallbackGap = 24.0
    /// Bo góc dưới: hàng gọn ≈ góc dưới notch thật; có thân thì bo lớn hơn.
    public static let compactBottomRadius = 12.0
    public static let expandedBottomRadius = 22.0
    public static let bodyHorizontalPadding = 14.0
    public static let bodyTopPadding = 2.0
    public static let bodyBottomPadding = 12.0
    /// Lề trong suốt quanh hình để bóng đổ không bị cắt bởi mép panel.
    public static let shadowMargin = 24.0
    /// Chiều cao một dòng nhãn (13 pt) / một dòng chữ chạy trực tiếp (12 pt) / khoảng cách giữa hai khối.
    public static let textLineHeight = 17.0
    public static let previewLineHeight = 15.0
    public static let bodySpacing = 4.0

    public struct Notch: Equatable, Sendable {
        public var width: Double
        public var height: Double
        public init(width: Double, height: Double) { self.width = width; self.height = height }
    }

    public struct Body: Equatable, Sendable {
        public var width: Double
        public var height: Double
        public init(width: Double, height: Double) { self.width = width; self.height = height }
    }

    public struct Metrics: Equatable, Sendable {
        /// Kích thước hình khi đã mở (gồm phần loe).
        public var width: Double
        public var height: Double
        public var rowHeight: Double
        /// Khe giữa hai cánh = chiều rộng notch (hoặc `fallbackGap`).
        public var gap: Double
        /// Kích thước lúc CHƯA mở: đúng bằng notch (chìm vào phần cứng) — máy không notch thu về 0 cao.
        public var collapsedWidth: Double
        public var collapsedHeight: Double
        public var bottomRadius: Double
        public var hasBody: Bool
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

    /// `body`: kích thước ĐÃ ĐO của nhãn + chữ chạy trực tiếp (`nil` = chỉ có hàng notch).
    /// `maxWidth`: trần bề rộng cả hình (`OverlaySize.maxContainerWidth`); không bao giờ nhỏ hơn hàng gọn.
    public static func metrics(notch: Notch?, body: Body?, maxWidth: Double) -> Metrics {
        let rowHeight = notch?.height ?? fallbackRowHeight
        let gap = notch?.width ?? fallbackGap
        let rowWidth = gap + 2 * wingWidth + 2 * flare
        let bodyWidth = body.map { $0.width + 2 * bodyHorizontalPadding + 2 * flare } ?? 0
        let width = min(max(rowWidth, bodyWidth), max(maxWidth, rowWidth))
        let height = rowHeight + (body.map { $0.height + bodyTopPadding + bodyBottomPadding } ?? 0)
        return Metrics(width: width, height: height, rowHeight: rowHeight, gap: gap,
                       collapsedWidth: notch?.width ?? rowWidth * 0.5,
                       collapsedHeight: notch?.height ?? 0,
                       bottomRadius: body == nil ? compactBottomRadius : expandedBottomRadius,
                       hasBody: body != nil)
    }

    /// Chiều cao tối đa của thân: nhãn tối đa 2 dòng + chữ chạy trực tiếp tối đa `previewLines` dòng.
    public static func maxBodyHeight(previewLines: Int) -> Double {
        2 * textLineHeight + (previewLines > 0 ? bodySpacing + Double(previewLines) * previewLineHeight : 0)
    }

    /// Khung panel cố định (trong suốt, bấm xuyên) đủ chứa hình ở cỡ lớn nhất + lề bóng — panel KHÔNG đổi
    /// cỡ theo nội dung, hoạt ảnh mở/đóng chạy hoàn toàn trong SwiftUI.
    public static func canvasSize(rowHeight: Double, maxWidth: Double, previewLines: Int) -> (width: Double, height: Double) {
        (maxWidth + 2 * shadowMargin,
         rowHeight + maxBodyHeight(previewLines: previewLines) + bodyTopPadding + bodyBottomPadding + shadowMargin)
    }
}
