import Foundation

/// Sáu mục của cửa sổ chính "vflow" (Cài đặt là CỬA SỔ RIÊNG chuẩn macOS — xem `SettingsWindow.swift`
/// — không còn nằm trong thanh bên này). `flag` khớp `--open-tab <tongquan|thongke|lichsu|chupmanhinh|tudien|snippet>`;
/// `caidat` vẫn được chấp nhận ở `main.swift` nhưng mở cửa sổ Cài đặt thay vì chọn mục thanh bên
/// (dùng để chụp ảnh từng mục).
enum MainTab: String, CaseIterable, Identifiable {
    case overview, stats, history, screenshot, dictionary, snippets

    var id: String { rawValue }

    var title: String {
        switch self {
        case .overview: "Tổng quan"
        case .stats: "Thống kê"
        case .history: "Lịch sử"
        case .screenshot: "Chụp màn hình"
        case .dictionary: "Từ điển"
        case .snippets: "Snippets"
        }
    }

    var symbol: String {
        switch self {
        case .overview: "gauge.with.dots.needle.50percent"
        case .stats: "chart.bar.xaxis"
        case .history: "clock.arrow.circlepath"
        case .screenshot: "camera.viewfinder"
        case .dictionary: "book.closed"
        case .snippets: "text.badge.plus"
        }
    }

    /// Nhóm thanh bên: "Sử dụng" (Tổng quan, Thống kê, Lịch sử), "Công cụ" (Chụp màn hình), "Cá nhân hoá" (Từ điển, Snippets).
    enum Group: String, CaseIterable, Identifiable {
        case usage = "Sử dụng"
        case tools = "Công cụ"
        case personalization = "Cá nhân hoá"
        var id: String { rawValue }
    }

    var group: Group {
        switch self {
        case .overview, .stats, .history: .usage
        case .screenshot: .tools
        case .dictionary, .snippets: .personalization
        }
    }

    /// Phím tắt chuyển mục (⌘1…⌘6, theo thứ tự `allCases`).
    var keyboardShortcutDigit: Character {
        switch self {
        case .overview: "1"
        case .stats: "2"
        case .history: "3"
        case .screenshot: "4"
        case .dictionary: "5"
        case .snippets: "6"
        }
    }

    init?(flag: String) {
        switch flag {
        case "tongquan": self = .overview
        case "thongke": self = .stats
        case "lichsu": self = .history
        case "chupmanhinh": self = .screenshot
        case "tudien": self = .dictionary
        case "snippet": self = .snippets
        default: return nil
        }
    }
}
