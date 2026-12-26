import Foundation

public enum DictationCue: String, CaseIterable, Sendable {
    case start, done, cancel, error

    public struct Sound: Equatable, Sendable {
        public let path: String
        /// Hệ số để đỉnh âm quanh −18 dBFS: đủ nghe mà ít lọt từ loa vào micro.
        public let volume: Float
    }

    /// Âm có sẵn của macOS, thử lần lượt. Tệp đầu nằm trong thành phần hệ thống nên có thể đổi chỗ giữa
    /// các bản macOS; tệp sau thuộc bộ âm cảnh báo công khai.
    public var sounds: [Sound] {
        let system = "/System/Library/Components/CoreAudio.component/Contents/SharedSupport/SystemSounds/system/"
        let alerts = "/System/Library/Sounds/"
        return switch self {
        case .start: [Sound(path: system + "begin_record.caf", volume: 1), Sound(path: alerts + "Tink.aiff", volume: 0.35)]
        case .done: [Sound(path: system + "end_record.caf", volume: 1), Sound(path: alerts + "Pop.aiff", volume: 0.45)]
        case .cancel: [Sound(path: system + "mic_mute.caf", volume: 0.5), Sound(path: alerts + "Bottle.aiff", volume: 0.5)]
        case .error: [Sound(path: alerts + "Basso.aiff", volume: 0.45)]
        }
    }
}

/// Cổng âm thanh gọi duy nhất từ hàng đợi của `RecordingAudioFeedback`, không gọi trên luồng giao diện.
public protocol RecordingAudioOutput: Sendable {
    func playCue(_ cue: DictationCue)
    func stopCue()
    func reduceOutput()
    func restoreOutput()
}

/// Không chờ thiết bị âm thanh khi mở/dừng micro. Giảm rồi trả âm lượng luôn theo thứ tự gửi lệnh.
public final class RecordingAudioFeedback: Sendable {
    private let output: any RecordingAudioOutput
    private let queue = DispatchQueue(label: "org.aios.vflow.dictation.feedback", qos: .userInitiated)

    public init(output: any RecordingAudioOutput) { self.output = output }

    public func start(duck: Bool, cue: Bool) {
        guard duck || cue else { return }
        queue.async { [output] in
            if cue { output.playCue(.start) }
            if duck { output.reduceOutput() }
        }
    }

    public func play(_ cue: DictationCue) { queue.async { [output] in output.playCue(cue) } }
    public func restoreOutput() { queue.async { [output] in output.restoreOutput() } }

    /// Chờ tối đa 1 giây; nếu CoreAudio bị kẹt, lượt phục hồi vẫn xếp sau các lần giảm âm đã gửi.
    public func finishForShutdown(timeout: DispatchTimeInterval = .seconds(1)) async -> Bool {
        let (result, completion) = AsyncStream<Bool>.makeStream(bufferingPolicy: .bufferingOldest(1))
        queue.async { [output] in
            output.restoreOutput()
            completion.yield(true)
            completion.finish()
            output.stopCue()
        }
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout) {
            completion.yield(false)
            completion.finish()
        }
        var iterator = result.makeAsyncIterator()
        return await iterator.next() ?? false
    }
}
