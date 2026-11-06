import Foundation

// Mở micro KHÔNG BAO GIỜ được chặn luồng chính. Đo thật (`sample`): khi coreaudiod phản hồi chậm/kẹt,
// `AVAudioEngine.inputNode` chờ mach_msg vô hạn — chạy trên luồng chính thì treo cả UI + phím nóng + timer.
// Mọi lời gọi CoreAudio chạy trên hàng đợi nền; luồng chính chỉ chờ kết quả có HẠN CHÓT, hết hạn thì
// coi là thất bại và BỎ engine đang kẹt (không chờ, không để nó ghi đè lượt sau). Logic thuần ở đây
// test được; `AVAudioEngine` nằm ở `AudioRecorder`.

public enum MicOpenPolicy {
    /// Mở engine (tạo + ghim thiết bị + tap + start) quá ngần này giây ⇒ thất bại.
    public static let deadlineSeconds: TimeInterval = 3.0
    /// Nguyên nhân đưa vào thông điệp lỗi khi hết hạn (đi qua `MicRecoveryPolicy.outcome`).
    public static let timeoutDetail = "micro hoặc âm thanh hệ thống không phản hồi"
}

/// Sổ cái "thế hệ" của các lần mở/dựng lại engine. Mỗi `begin()` cấp một token mới và vô hiệu mọi token
/// cũ; một token chỉ được "thắng" (`finish`/`expire`) đúng MỘT lần và chỉ khi còn là token hiện hành.
/// Kết quả trễ của thế hệ cũ (hoặc đến sau khi đã hết hạn) thua ⇒ người gọi bỏ qua.
public struct MicLaunchTracker: Sendable {
    private var current = 0
    private var pending = false

    public init() {}

    public var isPending: Bool { pending }

    public mutating func begin() -> Int {
        current += 1
        pending = true
        return current
    }

    /// true = kết quả của `token` được nhận (token còn hiện hành và chưa được giải quyết).
    public mutating func finish(_ token: Int) -> Bool { settle(token) }

    /// true = `token` hết hạn trước khi có kết quả; từ đây kết quả của nó (nếu về) sẽ thua.
    public mutating func expire(_ token: Int) -> Bool { settle(token) }

    /// Huỷ lượt đang chờ (nhả phím/huỷ). Trả true nếu có lượt đang chờ.
    @discardableResult
    public mutating func invalidate() -> Bool {
        current += 1
        defer { pending = false }
        return pending
    }

    private mutating func settle(_ token: Int) -> Bool {
        guard pending, token == current else { return false }
        pending = false
        return true
    }
}

/// Chạy `work` (có thể kẹt vô hạn) trên một hàng đợi nền và chờ kết quả có hạn chót, từ luồng chính.
/// Luôn trả về đúng một lần: giá trị, hết hạn, hoặc bị huỷ.
@MainActor
public final class MicLaunchRunner<Value: Sendable> {
    public enum Outcome: Sendable {
        case value(Value)
        case timedOut
        case cancelled
    }

    private var tracker = MicLaunchTracker()
    private var resume: ((Outcome) -> Void)?
    private let deadline: TimeInterval

    public init(deadline: TimeInterval = MicOpenPolicy.deadlineSeconds) {
        self.deadline = deadline
    }

    public var isPending: Bool { tracker.isPending }

    /// `onTimeout` chạy trên luồng chính NGAY khi hết hạn (trước khi `run` trả về) để bỏ engine đang kẹt.
    /// Lượt đang chờ trước đó (nếu có) bị huỷ.
    public func run(on queue: DispatchQueue,
                    work: @escaping @Sendable () -> Value,
                    onTimeout: @escaping @MainActor () -> Void = {}) async -> Outcome {
        cancel()
        let token = tracker.begin()
        return await withCheckedContinuation { (cont: CheckedContinuation<Outcome, Never>) in
            resume = { cont.resume(returning: $0) }
            // Hạn chót được đặt TRƯỚC khi đẩy việc sang hàng đợi nền.
            DispatchQueue.main.asyncAfter(deadline: .now() + deadline) {
                MainActor.assumeIsolated {
                    guard self.tracker.expire(token) else { return }
                    onTimeout()
                    self.fire(.timedOut)
                }
            }
            queue.async {
                let value = work()
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        guard self.tracker.finish(token) else { return } // đã hết hạn/bị thay/bị huỷ: bỏ
                        self.fire(.value(value))
                    }
                }
            }
        }
    }

    /// Huỷ lượt đang chờ (nếu có): `run` đang await trả `.cancelled`.
    public func cancel() {
        if tracker.invalidate() { fire(.cancelled) }
    }

    private func fire(_ outcome: Outcome) {
        let r = resume
        resume = nil
        r?(outcome)
    }
}
