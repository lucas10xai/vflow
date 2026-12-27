import Foundation

/// Thư mục tạm tự xoá. Giữ làm thuộc tính của suite: Swift Testing tạo suite mới cho từng test và bỏ nó
/// khi test xong, kể cả khi test hỏng.
final class TemporaryDirectory: Sendable {
    let url: URL

    init(_ prefix: String) {
        url = FileManager.default.temporaryDirectory.appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
    }

    /// Đường dẫn `name` trong một thư mục con mới, để các lần gọi trong cùng test không đụng nhau.
    func newPath(_ name: String) -> String {
        let folder = url.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder.appendingPathComponent(name).path
    }

    deinit { try? FileManager.default.removeItem(at: url) }
}
