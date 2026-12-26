import AVFoundation
import CoreMedia
import Foundation
@preconcurrency import ScreenCaptureKit
import VFlowCore

private enum MeetingSource: String, Sendable {
    case mic, system

    var title: String { self == .mic ? "Micro" : "Tiếng máy" }
}

/// Đường ghi hữu hạn: tap chỉ gửi khối PCM, không chờ đĩa; writer sở hữu toàn bộ trạng thái WAV.
private final class MeetingTrack: @unchecked Sendable {
    private let source: MeetingSource
    private let epoch: Double
    private let url: URL
    private let report: @Sendable (String) -> Void
    private let lock = NSLock()
    private var open = true
    private var queuedBytes = 0
    private var written = false
    private let queue: DispatchQueue
    private var writer: MeetingWAVWriter?
    private var diskFailed = false

    init(source: MeetingSource, directory: URL, epoch: Double, report: @escaping @Sendable (String) -> Void) {
        self.source = source
        self.epoch = epoch
        url = directory.appendingPathComponent(source.rawValue + ".wav")
        queue = DispatchQueue(label: "org.aios.vflow.meeting.wav." + source.rawValue, qos: .userInitiated)
        self.report = report
    }

    var isOpen: Bool { lock.withLock { open } }
    var hasAudio: Bool { lock.withLock { written } }

    func fail(_ message: String) {
        let wasOpen = lock.withLock { () -> Bool in
            guard open else { return false }
            open = false
            return true
        }
        if wasOpen { report("\(source.title): \(message)") }
    }

    func enqueue(_ pcm: Data, timestamp: Double) {
        guard !pcm.isEmpty else { return }
        lock.lock()
        guard open else { lock.unlock(); return }
        guard queuedBytes + pcm.count <= 320_000 else {
            open = false
            lock.unlock()
            report("\(source.title): \(MeetingWAVError.overrun.localizedDescription)")
            return
        }
        queuedBytes += pcm.count
        queue.async { [self] in
            defer { lock.withLock { queuedBytes -= pcm.count } }
            guard !diskFailed else { return }
            do {
                let count = pcm.count / 2
                guard let placement = MeetingTimeline.place(timestamp: timestamp, epoch: epoch,
                                                           written: writer?.sampleFrames ?? 0, incoming: count) else {
                    throw MeetingWAVError.missingTimestamp
                }
                guard placement.skipFrames < count else { return }
                if writer == nil { writer = try MeetingWAVWriter(url: url) }
                try writer?.append(pcm, droppingFrames: placement.skipFrames, silenceFrames: placement.silenceFrames)
                lock.withLock { written = true }
            } catch {
                diskFailed = true
                lock.withLock { open = false }
                report("\(source.title): \(error.localizedDescription)")
            }
        }
        lock.unlock()
    }

    func finish(in group: DispatchGroup) {
        lock.withLock { open = false }
        group.enter()
        queue.async { [self] in
            defer { group.leave() }
            do { try writer?.close() }
            catch { report("\(source.title): \(error.localizedDescription)") }
            writer = nil
        }
    }
}

private final class MeetingMic: @unchecked Sendable {
    private let track: MeetingTrack
    private let queue = DispatchQueue(label: "org.aios.vflow.meeting.micro", qos: .userInitiated)
    // Chỉ dùng trên queue. Bộ chuyển đổi ở callback tap chỉ được dùng tuần tự bởi một tap.
    private var engine: AVAudioEngine?
    private var observer: NSObjectProtocol?

    init(track: MeetingTrack) { self.track = track }

    func start() {
        queue.async { [self] in
            guard track.isOpen else { return }
            do {
                let engine = AVAudioEngine()
                let input = engine.inputNode
                let format = input.outputFormat(forBus: 0)
                nonisolated(unsafe) let converter = try PCM16StreamConverter(source: format)
                guard track.isOpen else { return }
                input.installTap(onBus: 0, bufferSize: 2048, format: format) { [track] buffer, time in
                    guard track.isOpen else { return }
                    guard time.isHostTimeValid else {
                        track.fail(MeetingWAVError.missingTimestamp.localizedDescription)
                        return
                    }
                    do {
                        track.enqueue(try converter.convert(buffer), timestamp: AVAudioTime.seconds(forHostTime: time.hostTime))
                    } catch { track.fail(error.localizedDescription) }
                }
                self.engine = engine
                observer = NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine,
                                                                  queue: nil) { [track] _ in
                    track.fail("Thiết bị micro đã thay đổi giữa buổi ghi.")
                }
                engine.prepare()
                try engine.start()
                if !track.isOpen { close() }
            } catch {
                track.fail(error.localizedDescription)
                close()
            }
        }
        // CoreAudio có thể treo khi mở đầu vào; không để đường tiếng máy bị kẹt theo.
        queueWatchdog()
    }

    private func queueWatchdog() {
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 8) { [track] in
            if track.isOpen, !track.hasAudio { track.fail("Không có dữ liệu từ micro sau 8 giây.") }
        }
    }

    func stop() { queue.async { [self] in close() } }

    private func close() {
        if let observer { NotificationCenter.default.removeObserver(observer) }
        observer = nil
        guard let engine else { return }
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        self.engine = nil
    }
}

private final class MeetingSystemAudio: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    let queue = DispatchQueue(label: "org.aios.vflow.meeting.system", qos: .userInitiated)
    private let track: MeetingTrack
    // Chỉ dùng trên queue của SCStreamOutput.
    private var converter: PCM16StreamConverter?

    init(track: MeetingTrack) { self.track = track }

    func stream(_ stream: SCStream, didStopWithError error: Error) { track.fail(error.localizedDescription) }

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .audio, track.isOpen, sampleBuffer.isValid, CMSampleBufferDataIsReady(sampleBuffer),
              CMSampleBufferGetNumSamples(sampleBuffer) > 0 else { return }
        do {
            let input = try PCM16StreamConverter.buffer(copying: sampleBuffer)
            if converter?.source != input.format { converter = try PCM16StreamConverter(source: input.format) }
            guard let converter else { return }
            // ScreenCaptureKit dùng PTS theo host clock, cùng đơn vị với hostTime của AVAudioTime.
            let presentation = CMSampleBufferGetPresentationTimeStamp(sampleBuffer).seconds
            track.enqueue(try converter.convert(input), timestamp: presentation)
        } catch { track.fail(error.localizedDescription) }
    }
}

/// Giới hạn chờ đóng đĩa, không ràng buộc vào lời gọi CoreAudio/SCK đang kẹt.
private final class MeetingCloseGate: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Void, Never>?

    init(_ continuation: CheckedContinuation<Void, Never>) { self.continuation = continuation }

    func finish() {
        let reply = lock.withLock { () -> CheckedContinuation<Void, Never>? in
            defer { continuation = nil }
            return continuation
        }
        reply?.resume()
    }
}

@MainActor
final class MeetingCapture {
    let id: String
    private let micTrack: MeetingTrack
    private let systemTrack: MeetingTrack
    private let mic: MeetingMic
    private let system: MeetingSystemAudio
    private var micTask: Task<Void, Never>?
    private var systemTask: Task<Void, Never>?
    private var stream: SCStream?
    private var finishTask: Task<Void, Never>?

    var hasMic: Bool { micTrack.hasAudio }
    var hasSystem: Bool { systemTrack.hasAudio }

    init(id: String, home: String, report: @escaping @Sendable (String) -> Void) throws {
        self.id = id
        let root = URL(fileURLWithPath: home, isDirectory: true).appendingPathComponent("meetings", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let directory = root.appendingPathComponent(id, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        let epoch = CMClockGetTime(CMClockGetHostTimeClock()).seconds
        micTrack = MeetingTrack(source: .mic, directory: directory, epoch: epoch, report: report)
        systemTrack = MeetingTrack(source: .system, directory: directory, epoch: epoch, report: report)
        mic = MeetingMic(track: micTrack)
        system = MeetingSystemAudio(track: systemTrack)
    }

    func start() {
        micTask = Task { [weak self] in
            guard let self else { return }
            let status = AVCaptureDevice.authorizationStatus(for: .audio)
            let granted = status == .authorized ? true : await AVCaptureDevice.requestAccess(for: .audio)
            guard !Task.isCancelled, micTrack.isOpen else { return }
            if granted { mic.start() }
            else { micTrack.fail("Chưa cấp quyền Micro trong Cài đặt hệ thống → Quyền riêng tư & bảo mật.") }
        }
        systemTask = Task { [weak self] in await self?.startSystemAudio() }
    }

    private func startSystemAudio() async {
        do {
            let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
            guard systemTrack.isOpen, !Task.isCancelled else { return }
            guard let display = content.displays.first else {
                systemTrack.fail("Không tìm thấy màn hình để mở nguồn âm thanh hệ thống.")
                return
            }
            let filter = SCContentFilter(display: display, excludingApplications: [], exceptingWindows: [])
            let config = SCStreamConfiguration()
            config.capturesAudio = true
            config.excludesCurrentProcessAudio = true
            config.sampleRate = 48_000
            config.channelCount = 1
            // Không đăng ký `.screen`: không nhận, không lưu bất kỳ hình ảnh nào.
            config.width = 2
            config.height = 2
            config.minimumFrameInterval = CMTime(value: 1, timescale: 1)
            let candidate = SCStream(filter: filter, configuration: config, delegate: system)
            try candidate.addStreamOutput(system, type: .audio, sampleHandlerQueue: system.queue)
            try await candidate.startCapture()
            if systemTrack.isOpen, !Task.isCancelled { stream = candidate }
            else { try await candidate.stopCapture() }
        } catch {
            systemTrack.fail("\(error.localizedDescription) Kiểm tra quyền Ghi màn hình và âm thanh hệ thống trong Cài đặt hệ thống.")
        }
    }

    /// Chỉ hoàn tất khi cả hai hàng đợi đã đóng tệp; không chờ kết thúc lời gọi phần cứng.
    func close() async {
        if let finishTask { await finishTask.value; return }
        let group = DispatchGroup()
        micTrack.finish(in: group)
        systemTrack.finish(in: group)
        micTask?.cancel()
        systemTask?.cancel()
        mic.stop()
        if let stream {
            self.stream = nil
            Task { try? await stream.stopCapture() }
        }
        let task = Task {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                group.notify(queue: .global()) { continuation.resume() }
            }
        }
        finishTask = task
        await task.value
    }

    func closeForShutdown() async {
        await withCheckedContinuation { continuation in
            let gate = MeetingCloseGate(continuation)
            Task { await close(); gate.finish() }
            DispatchQueue.global().asyncAfter(deadline: .now() + 9) { gate.finish() }
        }
    }
}
