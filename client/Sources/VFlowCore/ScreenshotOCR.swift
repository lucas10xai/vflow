import Foundation

// Đọc chữ trong ảnh chụp (OCR chạy TRÊN MÁY bằng Vision — xem `VFlow/ScreenshotOCR.swift`) và gợi ý che thông tin nhạy
// cảm. File này chỉ chứa phần thuần: gộp các khối chữ thành văn bản, đổi toạ độ Vision về toạ độ màn hình, và phát hiện
// email/số điện thoại/số tài khoản-thẻ/mật khẩu/OTP/khoá bí mật trong chuỗi.

/// Một khối chữ nhận dạng được. Toạ độ CHUẨN HOÁ 0…1 trong vùng ảnh đã cắt, gốc DƯỚI-trái (đúng quy ước của Vision).
public struct OCRBox: Equatable, Sendable {
    public var text: String
    public var x: Double
    public var y: Double
    public var width: Double
    public var height: Double

    public init(text: String, x: Double, y: Double, width: Double, height: Double) {
        self.text = text; self.x = x; self.y = y; self.width = width; self.height = height
    }

    var top: Double { y + height }
    var right: Double { x + width }
}

public enum OCRText {
    /// Khoảng cách ngang (tỉ lệ chiều rộng ảnh) lớn hơn ngưỡng này giữa hai khối cùng hàng thì ngăn bằng hai khoảng trắng
    /// (giữ cảm giác cột/bảng) thay vì một.
    public static let columnGap = 0.04

    /// Ghép các khối thành văn bản đúng thứ tự đọc: hàng từ TRÊN xuống, trong hàng từ TRÁI sang phải. Hai khối cùng hàng
    /// khi chồng lấn theo chiều dọc ≥ 50% chiều cao của khối thấp hơn. Khối rỗng bị bỏ.
    public static func join(_ boxes: [OCRBox]) -> String {
        rows(boxes).map { row in
            var line = ""
            var previousRight: Double?
            for b in row {
                if let r = previousRight { line += (b.x - r) > columnGap ? "  " : " " }
                line += b.text.trimmingCharacters(in: .whitespaces)
                previousRight = b.right
            }
            return line
        }.joined(separator: "\n")
    }

    static func rows(_ boxes: [OCRBox]) -> [[OCRBox]] {
        let usable = boxes.filter { $0.width > 0 && $0.height > 0 && !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        let ordered = usable.sorted { $0.top != $1.top ? $0.top > $1.top : $0.x < $1.x }
        var rows: [[OCRBox]] = []
        var rowBottom: [Double] = []   // đáy của khối đầu hàng — để đo chồng lấn
        var rowTop: [Double] = []
        for b in ordered {
            if let i = rows.indices.last, overlapRatio(top: rowTop[i], bottom: rowBottom[i], b) >= 0.5 {
                rows[i].append(b)
                rowTop[i] = max(rowTop[i], b.top)
                rowBottom[i] = min(rowBottom[i], b.y)
            } else {
                rows.append([b])
                rowTop.append(b.top)
                rowBottom.append(b.y)
            }
        }
        return rows.map { $0.sorted { $0.x < $1.x } }
    }

    private static func overlapRatio(top: Double, bottom: Double, _ b: OCRBox) -> Double {
        let overlap = min(top, b.top) - max(bottom, b.y)
        let smaller = min(top - bottom, b.height)
        guard overlap > 0, smaller > 0 else { return 0 }
        return overlap / smaller
    }

    public static func lineCount(_ text: String) -> Int {
        text.isEmpty ? 0 : text.split(separator: "\n", omittingEmptySubsequences: false).count
    }
}

public enum OCRGeometry {
    /// Hình chữ nhật chuẩn hoá (gốc dưới-trái) → toạ độ MÀN HÌNH (điểm, gốc trên-trái) của vùng cắt `crop`.
    public static func toScreen(x: Double, y: Double, width: Double, height: Double, crop: ShotRect) -> ShotRect {
        ShotRect(minX: crop.minX + x * crop.width,
                 minY: crop.minY + (1 - y - height) * crop.height,
                 width: width * crop.width,
                 height: height * crop.height)
    }

    /// Nới `r` mỗi phía `pad` điểm rồi kẹp trong `bounds` — ô che phải trùm hết nét chữ (dấu, chân chữ) chứ không sát mép.
    public static func padded(_ r: ShotRect, by pad: Double, within bounds: ShotRect) -> ShotRect? {
        ShotRect(minX: r.minX - pad, minY: r.minY - pad, width: r.width + 2 * pad, height: r.height + 2 * pad).intersection(bounds)
    }
}

// MARK: thông tin nhạy cảm

public enum SensitiveKind: String, Sendable, CaseIterable {
    case email, phone, longNumber, password, otp, secret

    public var title: String {
        switch self {
        case .email: "Email"
        case .phone: "Số điện thoại"
        case .longNumber: "Số dài (tài khoản/thẻ/CCCD)"
        case .password: "Mật khẩu"
        case .otp: "Mã OTP"
        case .secret: "Khoá/mã bí mật"
        }
    }
}

public struct SensitiveMatch: Equatable, Sendable {
    public var range: Range<String.Index>
    public var kind: SensitiveKind
}

/// Tìm thông tin nhạy cảm trong MỘT dòng chữ. Chỉ là GỢI Ý — có thể sót hoặc dư, nên lớp trên luôn cho hoàn tác cả nhóm.
public enum SensitiveDetector {
    private struct Rule {
        let kind: SensitiveKind
        let regex: NSRegularExpression
        /// Nhóm bắt cần che (0 = cả khớp).
        let group: Int
    }

    // Biên dịch một lần. `try!` an toàn: mẫu là hằng và được test.
    private static let rules: [Rule] = {
        func make(_ pattern: String, _ options: NSRegularExpression.Options = []) -> NSRegularExpression {
            try! NSRegularExpression(pattern: pattern, options: options)
        }
        return [
            Rule(kind: .email, regex: make(#"[A-Za-z0-9._%+\-]+@[A-Za-z0-9\-]+(?:\.[A-Za-z0-9\-]+)*\.[A-Za-z]{2,}"#), group: 0),
            Rule(kind: .secret, regex: make(#"eyJ[A-Za-z0-9_\-]{8,}\.[A-Za-z0-9_\-]{8,}\.[A-Za-z0-9_\-]{8,}"#), group: 0),
            Rule(kind: .secret, regex: make(#"\b(?:sk|pk|rk|ghp|gho|ghs|xox[abp])[-_][A-Za-z0-9_\-]{16,}"#), group: 0),
            Rule(kind: .secret, regex: make(#"\b[A-Fa-f0-9]{32,}\b"#), group: 0),
            // "mật khẩu: abc123", "password = abc123", "mk abc123" — che phần GIÁ TRỊ, giữ nhãn. Nhãn phải đứng riêng
            // (biên từ) và có dấu phân cách/khoảng trắng — "mkdir", "passport", "bypass" không được khớp.
            Rule(kind: .password, regex: make(#"\b(?:mật\s*khẩu|mat\s*khau|password|passwd|pwd|pass|mk)(?:\s*[:=\-]\s*|\s+)(\S{3,})"#, [.caseInsensitive]), group: 1),
            Rule(kind: .otp, regex: make(#"\b(?:otp|mã\s*(?:otp|xác\s*(?:nhận|thực)|bảo\s*mật))(?:\s*[:=\-]\s*|\s+)(\d{4,8})"#, [.caseInsensitive]), group: 1),
            Rule(kind: .phone, regex: make(#"(?<![\d.])(?:\+?84|0)(?:[\s.\-]?\d){8,10}(?![\d])"#), group: 0),
            Rule(kind: .longNumber, regex: make(#"(?<![\d.])\d(?:[\s\-]?\d){8,18}(?![\d])"#), group: 0),
        ]
    }()

    public static func matches(in text: String) -> [SensitiveMatch] {
        let ns = text as NSString
        let full = NSRange(location: 0, length: ns.length)
        var found: [(range: NSRange, kind: SensitiveKind, priority: Int)] = []
        for (priority, rule) in rules.enumerated() {
            rule.regex.enumerateMatches(in: text, options: [], range: full) { m, _, _ in
                guard let m else { return }
                let r = m.range(at: rule.group)
                guard r.location != NSNotFound, r.length > 0 else { return }
                let matched = ns.substring(with: r)
                let digits = matched.filter(\.isNumber).count
                switch rule.kind {
                case .phone:
                    // 0xxxxxxxxx (10 số) hoặc +84xxxxxxxxx (11 số) — số ít/nhiều hơn là số dài khác, để luật sau xử lý.
                    guard (10...11).contains(digits) else { return }
                case .longNumber:
                    guard (9...19).contains(digits) else { return }
                default: break
                }
                found.append((r, rule.kind, priority))
            }
        }
        // Luật đứng trước (email, khoá, mật khẩu…) thắng khi chồng lấn; cùng độ ưu tiên thì khớp dài hơn.
        found.sort { $0.priority != $1.priority ? $0.priority < $1.priority : $0.range.length > $1.range.length }
        var accepted: [(range: NSRange, kind: SensitiveKind)] = []
        for f in found where !accepted.contains(where: { NSIntersectionRange($0.range, f.range).length > 0 }) {
            accepted.append((f.range, f.kind))
        }
        return accepted.sorted { $0.range.location < $1.range.location }.compactMap { a in
            Range(a.range, in: text).map { SensitiveMatch(range: $0, kind: a.kind) }
        }
    }
}
