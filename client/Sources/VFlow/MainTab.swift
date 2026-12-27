import Foundation

/// Các mục của cửa sổ chính “vflow”. `flag` khớp `--open-tab`;
/// `caidat` vẫn được chấp nhận ở `main.swift` nhưng mở cửa sổ Cài đặt thay vì chọn mục thanh bên
/// (dùng để chụp ảnh từng mục).
enum MainTab: String, CaseIterable, Identifiable {
    case overview, stats, history, screenshot, dictionary, snippets, files, meetings

    static let openTabUsage = "dùng: --open-tab tongquan|thongke|lichsu|chupmanhinh|tudien|snippet|files|meetings|caidat\n"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .overview: "Tổng quan"
        case .stats: "Thống kê"
        case .history: "Lịch sử"
        case .screenshot: "Chụp màn hình"
        case .dictionary: "Từ điển"
        case .snippets: "Snippets"
        case .files: "Tệp âm thanh"
        case .meetings: "Cuộc họp"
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
        case .files: "waveform"
        case .meetings: "person.2"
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
        case .screenshot, .files, .meetings: .tools
        case .dictionary, .snippets: .personalization
        }
    }

    /// Giữ nguyên sáu phím tắt cũ, thêm ⌘7 và ⌘8.
    var keyboardShortcutDigit: Character {
        switch self {
        case .overview: "1"
        case .stats: "2"
        case .history: "3"
        case .screenshot: "4"
        case .dictionary: "5"
        case .snippets: "6"
        case .files: "7"
        case .meetings: "8"
        }
    }

    /// Mục có `List`/khung chia tự cuộn: không được bọc thêm `ScrollView`, vì trong đó `List` chỉ cao 0 pt và mọi dòng biến mất.
    var scrollsItself: Bool {
        switch self {
        case .history, .dictionary, .snippets, .files, .meetings: true
        case .overview, .stats, .screenshot: false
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
        case "files", "tepamthanh": self = .files
        case "meetings", "cuochop": self = .meetings
        default: return nil
        }
    }
}
