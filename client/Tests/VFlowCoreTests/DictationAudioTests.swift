import AVFoundation
import Foundation
import Testing
@testable import VFlowCore

private final class FakeRecordingAudioOutput: RecordingAudioOutput, @unchecked Sendable {
    enum Event: Equatable {
        case reduced, restored, cue(DictationCue, Float), stopped
    }

    private let lock = NSLock()
    private var levels: Float = 0.8
    private var events: [Event] = []
    private var calledFromMain = false
    let slowReduce: DispatchSemaphore?
    let slowRestore: DispatchSemaphore?
    /// Chỉ để test hỏng không treo mãi; phải dài hơn hẳn mọi lần máy CI nghẽn.
    static let safetyLimit = DispatchTimeInterval.seconds(30)

    init(slowReduce: DispatchSemaphore? = nil, slowRestore: DispatchSemaphore? = nil) {
        self.slowReduce = slowReduce
        self.slowRestore = slowRestore
    }

    var trace: [Event] { lock.withLock { events } }
    var volume: Float { lock.withLock { levels } }
    var ranOnMainThread: Bool { lock.withLock { calledFromMain } }

    private func record(_ event: () -> Event) {
        lock.withLock {
            if Thread.isMainThread { calledFromMain = true }
            events.append(event())
        }
    }

    func reduceOutput() {
        _ = slowReduce?.wait(timeout: .now() + Self.safetyLimit)
        record { levels = 0.2; return .reduced }
    }

    func restoreOutput() {
        _ = slowRestore?.wait(timeout: .now() + Self.safetyLimit)
        record { levels = 0.8; return .restored }
    }

    func playCue(_ cue: DictationCue) { record { .cue(cue, levels) } }
    func stopCue() { record { .stopped } }
}

@Suite struct DictationAudioFeedbackTests {
    @MainActor @Test func cancellingImmediatelyRestoresBeforeTheCancelCue() async {
        let releaseReduce = DispatchSemaphore(value: 0)
        let port = FakeRecordingAudioOutput(slowReduce: releaseReduce)
        let feedback = RecordingAudioFeedback(output: port)
        feedback.start(duck: true, cue: true)
        feedback.restoreOutput()
        feedback.play(.cancel)
        // Cho phép cổng giả hoàn tất việc giảm SAU KHI giao diện đã yêu cầu huỷ.
        releaseReduce.signal()
        let finished = await feedback.finishForShutdown(timeout: FakeRecordingAudioOutput.safetyLimit)
        #expect(finished)
        #expect(!port.ranOnMainThread)
        #expect(Array(port.trace.prefix(4)) == [.cue(.start, 0.8), .reduced, .restored, .cue(.cancel, 0.8)])
        #expect(port.volume == 0.8)
    }

    @Test func timedOutShutdownLeavesTheRestoreQueued() async {
        let releaseRestore = DispatchSemaphore(value: 0)
        let port = FakeRecordingAudioOutput(slowRestore: releaseRestore)
        let feedback = RecordingAudioFeedback(output: port)
        feedback.start(duck: true, cue: false)
        let finished = await feedback.finishForShutdown(timeout: .milliseconds(25))
        #expect(!finished)
        releaseRestore.signal()
        releaseRestore.signal()
        let drained = await feedback.finishForShutdown(timeout: FakeRecordingAudioOutput.safetyLimit)
        #expect(drained)
        #expect(port.trace.filter { $0 == .restored }.count == 2)
        #expect(port.volume == 0.8)
    }

    /// Âm dự phòng phải luôn có; mọi âm có trên máy phải đọc được, đủ nghe nhưng không lấn giọng nói khi lọt vào micro.
    @Test(arguments: DictationCue.allCases)
    func cueUsesReadableQuietSystemSounds(_ cue: DictationCue) throws {
        let present = cue.sounds.filter { FileManager.default.fileExists(atPath: $0.path) }
        #expect(present.last == cue.sounds.last)
        for sound in present {
            let file = try AVAudioFile(forReading: URL(fileURLWithPath: sound.path))
            let buffer = try #require(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)))
            try file.read(into: buffer)
            let channels = try #require(buffer.floatChannelData)
            var peak: Float = 0
            for channel in 0..<Int(buffer.format.channelCount) {
                for frame in 0..<Int(buffer.frameLength) { peak = max(peak, abs(channels[channel][frame])) }
            }
            #expect((0.05...0.2).contains(peak * sound.volume), "\(sound.path): \(peak * sound.volume)")
        }
    }
}
