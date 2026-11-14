import Foundation

// Chụp cuộn: lặp "cuộn một bước → chụp vùng chọn", ghép các khung thành MỘT ảnh dài. Phần thuần ở đây là việc tìm độ dịch
// giữa hai khung liên tiếp từ "chữ ký hàng" (mỗi hàng pixel nén thành một số) — xem `VFlow/ScreenshotScrollCapture.swift`
// cho phần chụp/cuộn thật.

public enum ScrollStitch {
    /// Tối thiểu số hàng "có thông tin" (không phải nền trơn) phải khớp để tin một độ dịch.
    public static let minInformativeRows = 12
    /// Tỉ lệ khớp tối thiểu trên các hàng có thông tin. Dưới 100% vì header/footer cố định không dịch theo nội dung.
    public static let minMatchRatio = 0.85

    public enum Outcome: Equatable, Sendable {
        /// Hai khung giống hệt: không cuộn được nữa (hết trang) hoặc vùng không cuộn.
        case identical
        /// Nội dung đã dịch LÊN `d` hàng (khung sau = khung trước dịch lên d): cuộn xuống bình thường.
        case scrolledDown(Int)
        /// Nội dung dịch XUỐNG `d` hàng: đang cuộn NGƯỢC chiều (vd. cài đặt cuộn tự nhiên bị đảo).
        case scrolledUp(Int)
        /// Không khớp đủ tin cậy theo chiều nào (nội dung đổi hẳn, cuộn quá xa, video/quảng cáo đang chạy…).
        case unrelated
    }

    /// So khớp hai khung (cùng số hàng). `next[i] == previous[i + d]` với d > 0 ⇒ cuộn xuống d hàng.
    /// Hàng "tĩnh" (giống hệt ở CÙNG vị trí trong hai khung và không phải nền trơn — header/thanh bên/footer dính) không dịch
    /// theo nội dung nên bị loại khỏi phép so, nếu không header cao sẽ làm tụt tỉ lệ khớp của vùng chồng lấn.
    public static func compare(previous: [UInt64], next: [UInt64]) -> Outcome {
        guard previous.count == next.count, previous.count > 2 * minInformativeRows else { return .unrelated }
        if previous == next { return .identical }
        let blank = blankSignature(previous) ?? blankSignature(next)
        let fixed = (0..<previous.count).map { previous[$0] == next[$0] && previous[$0] != blank }
        if let d = bestShift(from: previous, to: next, blank: blank, fixed: fixed) { return .scrolledDown(d) }
        if let d = bestShift(from: next, to: previous, blank: blank, fixed: fixed) { return .scrolledUp(d) }
        return .unrelated
    }

    /// Hàng "nền" = chữ ký xuất hiện nhiều nhất trong khung nếu chiếm ≥ 30% (nền trắng/đen trơn khớp với mọi độ dịch nên
    /// không được tính). `nil` nếu không có nền trơn rõ rệt.
    static func blankSignature(_ rows: [UInt64]) -> UInt64? {
        var counts: [UInt64: Int] = [:]
        for r in rows { counts[r, default: 0] += 1 }
        guard let top = counts.max(by: { $0.value < $1.value }), Double(top.value) >= 0.3 * Double(rows.count) else { return nil }
        return top.key
    }

    /// Độ dịch d ∈ [1, h − minInformativeRows) làm `later[i] == earlier[i + d]` khớp nhiều nhất trên các hàng có thông tin.
    private static func bestShift(from earlier: [UInt64], to later: [UInt64], blank: UInt64?, fixed: [Bool]) -> Int? {
        let h = earlier.count
        var best: (d: Int, matched: Int, ratio: Double)?
        for d in 1..<(h - minInformativeRows) {
            var matched = 0, informative = 0
            for i in 0..<(h - d) {
                if fixed[i] || fixed[i + d] { continue }
                let a = earlier[i + d], b = later[i]
                if a == blank && b == blank { continue }
                informative += 1
                if a == b { matched += 1 }
            }
            guard informative >= minInformativeRows, matched >= minInformativeRows else { continue }
            let ratio = Double(matched) / Double(informative)
            guard ratio >= minMatchRatio else { continue }
            if best == nil || matched > best!.matched { best = (d, matched, ratio) }
        }
        return best?.d
    }

    /// Chiều cao ảnh ghép: khung đầu đủ `frameHeight` + mỗi khung sau đóng góp `d` hàng cuối.
    public static func totalHeight(frameHeight: Int, shifts: [Int]) -> Int { frameHeight + shifts.reduce(0, +) }
}

public enum ScrollCapturePolicy {
    public static let maxFrames = 40
    /// Trần chiều cao ảnh ghép (pixel) — chặn ngốn RAM với trang cuộn vô tận (feed).
    public static let maxHeightPixels = 24_000
    /// Quãng cuộn mỗi bước = 70% chiều cao vùng chọn (điểm): chừa 30% chồng lấn để khớp.
    public static func stepPoints(forSelectionHeight h: Double) -> Int { max(40, Int((h * 0.7).rounded())) }
}
