import Foundation

/// Chữ quanh con trỏ và câu vflow vừa chèn, gửi cho engine trong máy qua header `X-VFlow-Context`.
/// Engine chỉ dùng để viết đúng hoa/thường, tên riêng và để sửa câu vừa nói; không đưa vào LLM, log hay lịch sử.
public struct CursorContext: Equatable, Sendable {
    public static let headerName = "X-VFlow-Context"
    static let beforeLimit = 1000
    static let afterLimit = 300

    public var before: String?
    public var after: String?
    public var previous: String?

    public init(before: String? = nil, after: String? = nil, previous: String? = nil) {
        self.before = before.map { Self.clip($0.reversed(), Self.beforeLimit).reversed() }.map { String($0) }
        self.after = after.map { String(Self.clip($0, Self.afterLimit)) }
        self.previous = previous
    }

    /// Engine đếm theo UTF-16 như JavaScript; không cắt giữa một ký tự.
    private static func clip(_ text: some Sequence<Character>, _ limit: Int) -> [Character] {
        var used = 0
        return text.prefix { character in
            used += character.utf16.count
            return used <= limit
        }
    }

    /// base64url(JSON); `nil` khi không có gì để gửi.
    public var headerValue: String? {
        var object: [String: String] = [:]
        object["before"] = before
        object["after"] = after
        object["previous"] = previous
        guard !object.isEmpty, let data = try? JSONSerialization.data(withJSONObject: object) else { return nil }
        return data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }
}

/// Câu vflow vừa chèn, còn sửa được bằng lời. Con trỏ chỉ chắc chắn nằm ngay sau câu khi chưa có phím hay chuột nào
/// từ lúc chèn, nên nơi giữ giá trị này phải bỏ nó ở sự kiện đầu tiên.
public struct LastInsertion: Equatable, Sendable {
    public static let lifetime: TimeInterval = 30
    static let maxLength = 600

    public let text: String
    public let pid: Int32
    let at: TimeInterval

    /// `nil` khi không xoá lùi an toàn được: nhiều dòng hoặc quá dài (công cụ dòng lệnh thu gọn đoạn dán thành một thẻ),
    /// hoặc câu đã kèm phím lệnh như Enter.
    public init?(text: String, pid: Int32, actions: [String], at: TimeInterval) {
        guard !text.isEmpty, text.utf16.count <= Self.maxLength, !text.contains(where: \.isNewline), actions.isEmpty else { return nil }
        self.text = text
        self.pid = pid
        self.at = at
    }

    public func isEditable(pid: Int32?, at now: TimeInterval) -> Bool { pid == self.pid && now - at <= Self.lifetime }

    /// Ô đọc được mà câu cũ không nằm ngay trước con trỏ thì không được xoá. Ô trống hoặc không chứa câu cũ là loại
    /// không phơi nội dung ra (terminal, trình duyệt nhúng), khi đó dựa vào việc chưa có phím nào được bấm.
    public func cursorMoved(before: String?, after: String?) -> Bool {
        guard let before, (before + (after ?? "")).contains(text) else { return false }
        return !before.hasSuffix(text)
    }
}

/// Đổi `old` (ngay trước con trỏ) thành `new` bằng số lần xoá lùi ít nhất.
public struct EditPlan: Equatable, Sendable {
    public let deletions: Int
    public let insertion: String

    public init(from old: String, to new: String) {
        let shared = zip(old, new).prefix { $0 == $1 }.count
        deletions = old.count - shared
        insertion = String(new.dropFirst(shared))
    }
}
