import Foundation

/// URL không chứa tham số hay dữ liệu. Chỉ nhận đúng một lệnh trong danh sách công khai.
public enum UrlCommand: String, CaseIterable, Sendable {
    case start, stop, toggle, cancel, screenshot, draw, record, meeting, read, note

    public init?(url: URL) {
        let prefix = "vflow://"
        let value = url.absoluteString
        guard value.hasPrefix(prefix) else { return nil }
        self.init(rawValue: String(value.dropFirst(prefix.count)))
    }
}
