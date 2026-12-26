import Foundation

public struct ScreenRecordState: Equatable, Sendable {
    public enum Phase: Equatable, Sendable { case idle, selecting, starting, recording, paused, finishing }
    public enum Action: Equatable, Sendable { case select, start, ready, pause, resume, stop, close }
    public private(set) var phase: Phase = .idle

    public init() {}

    @discardableResult public mutating func apply(_ action: Action) -> Bool {
        switch (phase, action) {
        case (.idle, .select): phase = .selecting
        case (.selecting, .start): phase = .starting
        case (.starting, .ready): phase = .recording
        case (.recording, .pause): phase = .paused
        case (.paused, .resume): phase = .recording
        case (.starting, .stop), (.recording, .stop), (.paused, .stop): phase = .finishing
        case (.selecting, .close), (.finishing, .close): phase = .idle
        default: return false
        }
        return true
    }
}

/// Đồng hồ đơn điệu của luồng capture; âm thanh và hình ảnh mượn cùng một gốc.
/// Mẫu từ trước lần resume (đã xếp hàng) không được đưa vào tệp sau resume.
public struct ScreenRecordTimeline: Sendable {
    private let origin: TimeInterval
    private var resumedAt: TimeInterval
    private var pausedAt: TimeInterval?
    private var excluded: TimeInterval = 0

    public init(origin: TimeInterval) {
        self.origin = origin
        resumedAt = origin
    }

    public mutating func pause(at time: TimeInterval) {
        guard pausedAt == nil, time >= resumedAt else { return }
        pausedAt = time
    }

    public mutating func resume(at time: TimeInterval) {
        guard let pausedAt, time >= pausedAt else { return }
        excluded += time - pausedAt
        resumedAt = time
        self.pausedAt = nil
    }

    public func mediaTime(for time: TimeInterval) -> TimeInterval? {
        guard pausedAt == nil, time >= resumedAt else { return nil }
        return elapsed(at: time)
    }

    public func elapsed(at time: TimeInterval) -> TimeInterval {
        max(0, (pausedAt ?? time) - origin - excluded)
    }
}

public struct ScreenRecordDimensions: Equatable, Sendable {
    public static let mp4MaxEdge = 3840
    public static let gifMaxEdge = 720
    public static let gifFPS = 10
    public static let gifMaxSeconds = 15
    public let width: Int
    public let height: Int

    /// `width` và `height` là điểm logic; xuất pixel Retina với tỉ lệ gốc, không phóng to khi kẹp cạnh.
    public init?(width: Double, height: Double, pointPixelScale: Double, maxEdge: Int) {
        let w = width * pointPixelScale, h = height * pointPixelScale
        guard w.isFinite, h.isFinite, w >= 2, h >= 2, maxEdge >= 2 else { return nil }
        let scale = min(1, Double(maxEdge) / max(w, h))
        self.width = max(2, Int((w * scale / 2).rounded(.down)) * 2)
        self.height = max(2, Int((h * scale / 2).rounded(.down)) * 2)
    }

    /// Đổi vùng chọn gốc dưới-trái của AppKit sang điểm cục bộ gốc trên-trái của ScreenCaptureKit.
    public static func sourceRect(selection: CGRect, display: CGRect) -> CGRect? {
        let selection = selection.standardized.intersection(display)
        guard !selection.isNull, selection.width >= 2, selection.height >= 2 else { return nil }
        return CGRect(x: selection.minX - display.minX, y: display.maxY - selection.maxY,
                      width: selection.width, height: selection.height)
    }
}
