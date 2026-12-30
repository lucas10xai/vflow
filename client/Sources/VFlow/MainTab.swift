import Foundation

/// Các mục của cửa sổ chính “vflow”. `flag` khớp `--open-tab`.
enum MainTab: String, CaseIterable, Identifiable {
    case overview, stats, history, screenshot, record, dictionary, snippets, files, convert, meetings, system, guide, settings

    static let openTabUsage = "dùng: --open-tab tongquan|thongke|lichsu|chupmanhinh|quaymanhinh|tudien|snippet|files|doitep|meetings|tainguyen|huongdan|caidat\n"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .overview: "Tổng quan"
        case .stats: "Thống kê"
        case .history: "Lịch sử"
        case .screenshot: "Chụp màn hình"
        case .record: "Quay màn hình"
        case .dictionary: "Từ điển"
        case .snippets: "Snippets"
        case .files: "Tệp âm thanh"
        case .convert: "Đổi tệp"
        case .meetings: "Cuộc họp"
        case .system: "Tài nguyên máy"
        case .guide: "Hướng dẫn"
        case .settings: "Cài đặt"
        }
    }

    var symbol: String {
        switch self {
        case .overview: "gauge.with.dots.needle.50percent"
        case .stats: "chart.bar.xaxis"
        case .history: "clock.arrow.circlepath"
        case .screenshot: "camera.viewfinder"
        case .record: "record.circle"
        case .dictionary: "book.closed"
        case .snippets: "text.badge.plus"
        case .files: "waveform"
        case .convert: "arrow.triangle.2.circlepath"
        case .meetings: "person.2"
        case .system: "waveform.path.ecg"
        case .guide: "questionmark.circle"
        case .settings: "gearshape"
        }
    }

    /// Nhóm thanh bên: "Sử dụng" (Tổng quan, Thống kê, Lịch sử), "Công cụ" (Chụp màn hình, Quay màn hình, Tệp âm thanh, Đổi tệp, Cuộc họp, Tài nguyên máy), "Cá nhân hoá" (Từ điển, Snippets).
    enum Group: String, CaseIterable, Identifiable {
        case usage = "Sử dụng"
        case tools = "Công cụ"
        case personalization = "Cá nhân hoá"
        var id: String { rawValue }
    }

    /// `nil`: Hướng dẫn và Cài đặt không thuộc nhóm nào, nằm cố định ở chân thanh bên.
    var group: Group? {
        switch self {
        case .overview, .stats, .history: .usage
        case .screenshot, .record, .files, .convert, .meetings, .system: .tools
        case .dictionary, .snippets: .personalization
        case .guide, .settings: nil
        }
    }

    /// Phím đi cùng ⌘ để mở mục.
    var shortcutKey: Character {
        switch self {
        case .overview: "1"
        case .stats: "2"
        case .history: "3"
        case .screenshot: "4"
        case .dictionary: "5"
        case .snippets: "6"
        case .files: "7"
        case .meetings: "8"
        case .system: "9"
        case .convert: "0"
        case .record: "r"
        case .guide: "/"
        case .settings: ","
        }
    }

    /// Mục có `List`/`Form`/khung chia tự cuộn: không được bọc thêm `ScrollView`, vì trong đó `List` chỉ cao 0 pt và mọi dòng biến mất.
    var scrollsItself: Bool {
        switch self {
        case .history, .record, .dictionary, .snippets, .files, .meetings, .guide, .settings: true
        case .overview, .stats, .screenshot, .convert, .system: false
        }
    }

    init?(flag: String) {
        switch flag {
        case "tongquan": self = .overview
        case "thongke": self = .stats
        case "lichsu": self = .history
        case "chupmanhinh": self = .screenshot
        case "quaymanhinh": self = .record
        case "tudien": self = .dictionary
        case "snippet": self = .snippets
        case "files", "tepamthanh": self = .files
        case "meetings", "cuochop": self = .meetings
        case "tainguyen": self = .system
        case "doitep": self = .convert
        case "huongdan": self = .guide
        case "caidat": self = .settings
        default: return nil
        }
    }
}
