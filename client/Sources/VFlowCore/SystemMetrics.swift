import Foundation

/// Bộ đếm nhịp CPU cộng dồn từ lúc bật máy (32 bit, tự quay vòng).
public struct CPUTicks: Equatable, Sendable {
    public var user: UInt32, system: UInt32, idle: UInt32, nice: UInt32

    public init(user: UInt32, system: UInt32, idle: UInt32, nice: UInt32) {
        self.user = user
        self.system = system
        self.idle = idle
        self.nice = nice
    }

    /// Mức dùng giữa hai lần đọc; `nil` khi chưa có nhịp mới nào.
    public func load(since earlier: CPUTicks) -> CPULoad? {
        let user = Double(user &- earlier.user) + Double(nice &- earlier.nice)
        let system = Double(system &- earlier.system)
        let total = user + system + Double(idle &- earlier.idle)
        return total > 0 ? CPULoad(user: user / total, system: system / total) : nil
    }
}

/// Phần CPU đang dùng, 0…1 trên toàn bộ các nhân.
public struct CPULoad: Equatable, Sendable {
    public var user: Double, system: Double
    public var total: Double { user + system }

    public init(user: Double, system: Double) {
        self.user = user
        self.system = system
    }
}

public enum MemoryPressure: Int, Sendable {
    case normal = 1, warning = 2, critical = 4

    public var title: String {
        switch self {
        case .normal: "Áp lực bình thường"
        case .warning: "Áp lực cao"
        case .critical: "Áp lực rất cao"
        }
    }
}

public struct MemoryUsage: Equatable, Sendable {
    public var used: UInt64, total: UInt64, swap: UInt64
    public var pressure: MemoryPressure?
    public var fraction: Double { total > 0 ? min(1, Double(used) / Double(total)) : 0 }

    public init(used: UInt64, total: UInt64, swap: UInt64, pressure: MemoryPressure?) {
        self.used = used
        self.total = total
        self.swap = swap
        self.pressure = pressure
    }
}

/// Tổng byte đã nhận/gửi của các cổng mạng vật lý từ lúc bật máy.
public struct NetworkCounters: Equatable, Sendable {
    public var received: UInt64, sent: UInt64

    public init(received: UInt64, sent: UInt64) {
        self.received = received
        self.sent = sent
    }

    /// Byte mỗi giây; bộ đếm tụt lại (rút cổng mạng) tính là 0.
    public func rate(since earlier: NetworkCounters, seconds: Double) -> NetworkRate? {
        guard seconds > 0 else { return nil }
        func rate(_ now: UInt64, _ before: UInt64) -> Double { now >= before ? Double(now - before) / seconds : 0 }
        return NetworkRate(received: rate(received, earlier.received), sent: rate(sent, earlier.sent))
    }
}

public struct NetworkRate: Equatable, Sendable {
    public var received: Double, sent: Double

    public init(received: Double, sent: Double) {
        self.received = received
        self.sent = sent
    }
}

public struct DiskUsage: Equatable, Sendable {
    public var free: Int64, total: Int64
    public var fraction: Double { total > 0 ? min(1, max(0, 1 - Double(free) / Double(total))) : 0 }

    public init(free: Int64, total: Int64) {
        self.free = free
        self.total = total
    }
}

public struct BatteryStatus: Equatable, Sendable {
    public var fraction: Double
    public var isCharging: Bool, onAC: Bool
    /// Phút tới khi cạn (dùng pin) hoặc đầy (đang sạc); `nil` khi macOS chưa ước tính xong.
    public var minutesRemaining: Int?

    public init(fraction: Double, isCharging: Bool, onAC: Bool, minutesRemaining: Int?) {
        self.fraction = fraction
        self.isCharging = isCharging
        self.onAC = onAC
        self.minutesRemaining = minutesRemaining
    }

    public var detail: String {
        let time = minutesRemaining.map { $0 >= 60 ? "\($0 / 60) giờ \($0 % 60) phút" : "\($0) phút" }
        if isCharging { return time.map { "Đang sạc, đầy sau \($0)" } ?? "Đang sạc" }
        if onAC { return "Đang cắm sạc" }
        return time.map { "Còn khoảng \($0)" } ?? "Đang dùng pin"
    }
}

/// Các mẫu gần nhất, cũ trước mới sau.
public struct MetricHistory: Equatable, Sendable {
    public static let capacity = 60
    public private(set) var values: [Double] = []

    public init() {}

    /// `points`: số điểm liên tiếp mà lần đo này đại diện.
    public mutating func append(_ value: Double, points: Int = 1) {
        values.append(contentsOf: repeatElement(value, count: points))
        if values.count > Self.capacity { values.removeFirst(values.count - Self.capacity) }
    }
}

/// Dê chạy: máy càng bận chạy càng nhanh.
public enum RunnerPace {
    /// macOS bình thường đã dùng cỡ này bộ nhớ để làm bộ đệm; chỉ phần vượt lên mới là máy đang nặng.
    private static let usualMemory = 0.7

    /// Độ bận chung 0…1. Cộng chứ không lấy số lớn hơn, để CPU đổi vẫn thấy dê đổi tốc độ khi bộ nhớ đang đầy.
    public static func load(cpu: Double, memory: Double) -> Double {
        clamp(clamp(cpu) + 0.4 * clamp((memory - usualMemory) / (1 - usualMemory)))
    }

    /// Số vòng chân mỗi giây cho độ bận 0…1. Mỗi vòng là 8 lần hệ thống vẽ lại thanh menu ở mọi màn hình, nên giữ dưới 25
    /// lần mỗi giây kể cả khi máy bận hết cỡ.
    public static func strides(load: Double) -> Double { 0.5 + 2.5 * clamp(load) }

    private static func clamp(_ value: Double) -> Double { value.isFinite ? min(1, max(0, value)) : 0 }
}

/// Số hiện cạnh dê trên thanh menu.
public enum RunnerText: String, CaseIterable, Sendable {
    case none, cpu, memory

    public var title: String {
        switch self {
        case .none: "Không"
        case .cpu: "CPU"
        case .memory: "Bộ nhớ"
        }
    }
}

/// Lựa chọn lưu trong `UserDefaults` của app. Dê mặc định tắt: thanh menu của máy có notch rất chật.
public enum SystemMonitorPreferences {
    public static let runnerKey = "menuBarRunnerEnabled"
    public static let textKey = "menuBarRunnerText"

    public static func text(from defaults: UserDefaults) -> RunnerText {
        defaults.string(forKey: textKey).flatMap(RunnerText.init(rawValue:)) ?? .none
    }
}

public enum MetricFormat {
    private static let locale = Locale(identifier: "vi_VN")

    public static func percent(_ fraction: Double) -> String { "\(Int((fraction * 100).rounded()))%" }

    /// Bộ nhớ tính theo 1.024 như Activity Monitor.
    public static func memory(_ bytes: UInt64) -> String {
        Int64(clamping: bytes).formatted(.byteCount(style: .memory, spellsOutZero: false).locale(locale))
    }

    /// Ổ đĩa và mạng tính theo 1.000 như Finder.
    public static func file(_ bytes: Int64) -> String {
        bytes.formatted(.byteCount(style: .file, spellsOutZero: false).locale(locale))
    }

    public static func rate(_ bytesPerSecond: Double) -> String { file(Int64(bytesPerSecond.rounded())) + "/giây" }
}
