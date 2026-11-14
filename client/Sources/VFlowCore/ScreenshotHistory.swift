import Foundation

// Lịch sử ảnh chụp (TUỲ CHỌN, mặc định TẮT — cùng nguyên tắc riêng tư với "Lưu âm thanh để nghe lại"): khi bật, ảnh vừa
// sao chép/lưu/ghim được giữ ở `<VFLOW_HOME>/screenshots/`, thư mục 0700, tệp 0600, tự xoá theo số ngày/dung lượng/số
// lượng. Không gửi đi đâu.

public struct ScreenshotHistoryEntry: Equatable, Sendable {
    public var name: String
    public var date: Date
    public var bytes: Int
    public init(name: String, date: Date, bytes: Int) { self.name = name; self.date = date; self.bytes = bytes }
}

public struct ScreenshotHistoryPolicy: Equatable, Sendable {
    public static let daysRange = 1...365
    public static let megabytesRange = 10...5000
    public static let maxCount = 300
    public static let `default` = ScreenshotHistoryPolicy(maxAgeDays: 7, maxMegabytes: 500)

    public var maxAgeDays: Int
    public var maxMegabytes: Int

    /// Giá trị ngoài khoảng cho phép bị KẸP về khoảng (dữ liệu cài đặt hỏng không được làm xoá sạch hay giữ vô hạn).
    public init(maxAgeDays: Int, maxMegabytes: Int) {
        self.maxAgeDays = min(max(maxAgeDays, Self.daysRange.lowerBound), Self.daysRange.upperBound)
        self.maxMegabytes = min(max(maxMegabytes, Self.megabytesRange.lowerBound), Self.megabytesRange.upperBound)
    }

    var maxBytes: Int { maxMegabytes * 1_048_576 }

    /// Tên tệp cần xoá: (1) quá hạn; (2) rồi cũ nhất trước cho tới khi tổng dung lượng và số lượng đều trong mức.
    /// Ảnh MỚI nhất không bao giờ bị xoá vì dung lượng (một ảnh lớn hơn cả trần vẫn được giữ).
    public func prune(entries: [ScreenshotHistoryEntry], now: Date) -> [String] {
        let cutoff = now.addingTimeInterval(-Double(maxAgeDays) * 86_400)
        var remove = Set(entries.filter { $0.date < cutoff }.map(\.name))
        var kept = entries.filter { !remove.contains($0.name) }.sorted { $0.date > $1.date } // mới → cũ
        var total = kept.reduce(0) { $0 + $1.bytes }
        while kept.count > 1, total > maxBytes || kept.count > Self.maxCount {
            let oldest = kept.removeLast()
            total -= oldest.bytes
            remove.insert(oldest.name)
        }
        return entries.map(\.name).filter(remove.contains)
    }
}

public final class ScreenshotHistoryStore: @unchecked Sendable {
    public struct Item: Equatable, Sendable {
        public var entry: ScreenshotHistoryEntry
        public var url: URL
    }

    public let directory: URL
    private let fm: FileManager

    public init(directory: URL, fileManager: FileManager = .default) {
        self.directory = directory
        self.fm = fileManager
    }

    /// Ghi một ảnh PNG rồi dọn theo `policy`. Trả về đường dẫn tệp.
    @discardableResult
    public func add(png: Data, at date: Date = Date(), policy: ScreenshotHistoryPolicy = .default) throws -> URL {
        try fm.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path) // thư mục đã có sẵn với quyền rộng hơn
        var url = directory.appendingPathComponent(ScreenshotNaming.fileName(date: date))
        var n = 2
        while fm.fileExists(atPath: url.path) {
            let base = (ScreenshotNaming.fileName(date: date) as NSString).deletingPathExtension
            url = directory.appendingPathComponent("\(base)-\(n).png")
            n += 1
        }
        try png.write(to: url, options: .atomic)
        try fm.setAttributes([.posixPermissions: 0o600, .modificationDate: date], ofItemAtPath: url.path)
        _ = prune(policy: policy, now: date)
        return url
    }

    /// Mới nhất trước.
    public func list() -> [Item] {
        guard let urls = try? fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.contentModificationDateKey, .fileSizeKey]) else { return [] }
        return urls.compactMap { url -> Item? in
            guard url.pathExtension == "png", url.lastPathComponent.hasPrefix("vflow-screenshot-"),
                  let v = try? url.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey]),
                  let date = v.contentModificationDate else { return nil }
            return Item(entry: ScreenshotHistoryEntry(name: url.lastPathComponent, date: date, bytes: v.fileSize ?? 0), url: url)
        }.sorted { $0.entry.date > $1.entry.date }
    }

    public func totalBytes() -> Int { list().reduce(0) { $0 + $1.entry.bytes } }

    /// Xoá theo chính sách; trả về số tệp đã xoá.
    @discardableResult
    public func prune(policy: ScreenshotHistoryPolicy, now: Date = Date()) -> Int {
        let items = list()
        let doomed = Set(policy.prune(entries: items.map(\.entry), now: now))
        var removed = 0
        for item in items where doomed.contains(item.entry.name) {
            if (try? fm.removeItem(at: item.url)) != nil { removed += 1 }
        }
        return removed
    }

    /// Xoá TOÀN BỘ ảnh trong lịch sử; trả về số tệp đã xoá.
    @discardableResult
    public func removeAll() -> Int {
        var removed = 0
        for item in list() where (try? fm.removeItem(at: item.url)) != nil { removed += 1 }
        return removed
    }
}
