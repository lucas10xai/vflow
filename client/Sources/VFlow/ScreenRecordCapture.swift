import AppKit
@preconcurrency import AVFoundation
@preconcurrency import ScreenCaptureKit
import VFlowCore

struct ScreenRecordDisplay: Equatable {
    let id: CGDirectDisplayID
    let frame: CGRect
    let visibleFrame: CGRect
    let scale: CGFloat
    let name: String

    @MainActor init?(_ screen: NSScreen) {
        guard let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else { return nil }
        id = number.uint32Value
        frame = screen.frame
        visibleFrame = screen.visibleFrame
        scale = screen.backingScaleFactor
        name = screen.localizedName
    }

    @MainActor static func underMouse() -> Self? {
        let position = NSEvent.mouseLocation
        return (NSScreen.screens.first { $0.frame.contains(position) } ?? NSScreen.main).flatMap(Self.init)
    }

    @MainActor var isAvailable: Bool {
        NSScreen.screens.compactMap(Self.init).contains { $0.id == id && $0.frame == frame && $0.scale == scale }
    }

    /// Loại cả ứng dụng để các cửa sổ vflow MỞ SAU khi bắt đầu quay cũng không lọt vào hình.
    static func filter(display: SCDisplay, content: SCShareableContent) throws -> SCContentFilter {
        guard let own = content.applications.first(where: { $0.processID == getpid() }) else {
            throw ScreenRecordIssue.message("Không tìm thấy ứng dụng vflow trong danh sách loại trừ khi ghi màn hình.")
        }
        return SCContentFilter(display: display, excludingApplications: [own], exceptingWindows: [])
    }
}

@MainActor
enum ScreenRecordPermission {
    static func ensure(defaults: UserDefaults) -> Bool {
        if ScreenshotCapture.hasPermission { return true }
        guard PermissionKind.promptsEnabled else { return false }
        if !defaults.bool(forKey: "screenCapturePermissionAsked") {
            defaults.set(true, forKey: "screenCapturePermissionAsked")
            return ScreenshotCapture.requestPermission()
        }
        let alert = NSAlert()
        alert.messageText = "vflow cần quyền Ghi màn hình"
        alert.informativeText = "Bật vflow trong Cài đặt hệ thống › Quyền riêng tư & Bảo mật › Ghi màn hình, sau đó thoát hẳn và mở lại vflow."
        alert.addButton(withTitle: "Mở Cài đặt")
        alert.addButton(withTitle: "Để sau")
        if alert.runModal() == .alertFirstButtonReturn { ScreenshotCapture.openSettings() }
        return false
    }
}

/// Stream SCK và luồng micro macOS 14 đẩy vào cùng một hàng đợi ghi. Chỉ hàng đợi này được đụng writer
/// hay đồng hồ media; các lời gọi AVCaptureSession có thể chặn nên chạy trên hàng đợi điều khiển riêng.
final class ScreenRecordCapture: NSObject, SCStreamOutput, SCStreamDelegate, AVCaptureAudioDataOutputSampleBufferDelegate, @unchecked Sendable {
    struct Options: Sendable {
        let dimensions: ScreenRecordDimensions
        let fps: Int
        let systemAudio: Bool
        let microphone: Bool
        let maxSeconds: Double?
        /// Quay để dựng: không nướng con trỏ vào hình, micro và tiếng máy ở hai track riêng (micro trước).
        var layered = false
        /// Nơi ghi hình webcam, nếu có.
        var cameraURL: URL?
    }

    private let queue = DispatchQueue(label: "org.aios.vflow.screen-record.media", qos: .userInitiated)
    private let micQueue = DispatchQueue(label: "org.aios.vflow.screen-record.microphone", qos: .userInitiated)
    private let options: Options
    private let url: URL
    private let onFirstFrame: @Sendable (Double) -> Void
    private let onIssue: @Sendable (String) -> Void
    private var stream: SCStream!
    // Các mục này chỉ nằm trên hàng đợi micro; đồng hồ capture chỉ được cài và đọc trên hàng đợi media.
    private var micSession: AVCaptureSession?
    private var micObservers: [NSObjectProtocol] = []
    private var micClock: CMClock?
    private var writer: ScreenRecordMovieWriter?
    /// Mỗi bộ trộn ứng với track tiếng cùng thứ tự.
    private var mixers: [ScreenRecordAudioMixer] = []
    private var cameraWriter: ScreenRecordMovieWriter?
    private var cameraNote: String?
    private var timeline: ScreenRecordTimeline?
    private var holding = false
    private var stopping = false
    private var reported = false
    private var seenSystem = false
    private var seenMic = false
    private var lastVideoTime: Double = 0
    private var resumedAt: Double?
    private var microphoneListening = false
    private var lastGIFSlot = -1

    static func now() -> Double { CMClockGetTime(CMClockGetHostTimeClock()).seconds }

    init(filter: SCContentFilter, sourceRect: CGRect?, options: Options, url: URL,
         onFirstFrame: @escaping @Sendable (Double) -> Void, onIssue: @escaping @Sendable (String) -> Void) throws {
        self.options = options
        self.url = url
        self.onFirstFrame = onFirstFrame
        self.onIssue = onIssue
        super.init()
        let cfg = SCStreamConfiguration()
        cfg.width = options.dimensions.width
        cfg.height = options.dimensions.height
        cfg.pixelFormat = kCVPixelFormatType_32BGRA
        cfg.minimumFrameInterval = CMTime(value: 1, timescale: CMTimeScale(options.fps))
        cfg.queueDepth = 4
        // Mặc định là hệ màu của màn hình (thường là Display P3), mà video H.264 được đọc như Rec. 709: màu đậm sẽ nhạt đi.
        cfg.colorSpaceName = CGColorSpace.itur_709
        cfg.showsCursor = !options.layered
        cfg.ignoreShadowsSingleWindow = options.layered // bóng do bộ dựng vẽ; kèm bóng thì con trỏ lệch so với hình
        if let sourceRect { cfg.sourceRect = sourceRect }
        cfg.capturesAudio = options.systemAudio
        cfg.excludesCurrentProcessAudio = true
        cfg.sampleRate = ScreenRecordAudioMixer.sampleRate
        cfg.channelCount = 2
        stream = SCStream(filter: filter, configuration: cfg, delegate: self)
        try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue)
        if options.systemAudio { try stream.addStreamOutput(self, type: .audio, sampleHandlerQueue: queue) }
    }

    func start() async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            queue.async { [self] in
                do {
                    guard !stopping else { throw CancellationError() }
                    let sources = (options.systemAudio ? 1 : 0) + (options.microphone ? 1 : 0)
                    let tracks = options.layered ? sources : min(1, sources)
                    writer = try ScreenRecordMovieWriter(url: url, dimensions: options.dimensions, fps: options.fps, audioTracks: tracks)
                    mixers = try (0..<tracks).map { _ in try ScreenRecordAudioMixer() }
                    continuation.resume()
                } catch { continuation.resume(throwing: error) }
            }
        }
        try Task.checkCancellation()
        if options.microphone { try await startMicrophone() }
        try Task.checkCancellation()
        try await stream.startCapture()
        if Task.isCancelled { try? await stream.stopCapture(); throw CancellationError() }
    }

    func setPaused(_ value: Bool, at now: Double) {
        queue.async { [self] in
            guard !stopping else { return }
            holding = value
            if value {
                timeline?.pause(at: now)
                if let timeline { mixers.forEach { $0.discard(after: timeline.elapsed(at: now)) } }
            } else {
                resumedAt = now
                timeline?.resume(at: now)
            }
        }
    }

    func keepAlive(at now: Double) {
        queue.async { [self] in
            // Một cảnh đứng im không có frame mới. Tiếp tục phát fragment MP4 để có phần
            // khôi phục nếu tiến trình chết khi màn hình đứng yên lâu.
            guard !stopping, !holding, let writer, let time = timeline?.mediaTime(for: now - 0.1),
                  time - lastVideoTime >= 1, time < (options.maxSeconds ?? .infinity) else { return }
            do {
                if options.maxSeconds != nil {
                    let slot = Int(time * Double(options.fps))
                    if try writer.repeatFrame(at: CMTime(value: CMTimeValue(slot), timescale: CMTimeScale(options.fps))) {
                        lastGIFSlot = slot
                        lastVideoTime = Double(slot) / Double(options.fps)
                    }
                } else if try writer.repeatFrame(at: CMTime(seconds: time, preferredTimescale: 60000)) { lastVideoTime = time }
                try flushAudio(at: time)
            } catch { report(error.localizedDescription) }
        }
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        queue.async { [self] in report("Đã mất nguồn quay: \(error.localizedDescription)") }
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sample: CMSampleBuffer, of type: SCStreamOutputType) {
        guard !stopping, !holding, sample.isValid else { return }
        do {
            if type == .screen { try receiveVideo(sample) }
            else if type == .audio { try receiveAudio(sample, microphone: false, timestamp: sample.presentationTimeStamp) }
        } catch { report(error.localizedDescription) }
    }

    private func receiveVideo(_ sample: CMSampleBuffer) throws {
        guard let pixels = sample.imageBuffer, let writer,
              let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
              let raw = attachments.first?[.status] as? Int, let status = SCFrameStatus(rawValue: raw),
              status == .complete || status == .started else { return }
        let timestamp = sample.presentationTimeStamp.seconds
        guard timestamp.isFinite, timestamp >= (resumedAt ?? timestamp) else { return }
        if timeline == nil {
            timeline = ScreenRecordTimeline(origin: timestamp)
            onFirstFrame(timestamp)
        }
        guard let time = timeline?.mediaTime(for: timestamp), time < (options.maxSeconds ?? .infinity) else { return }
        if options.maxSeconds != nil {
            let slot = Int(time * Double(options.fps))
            guard slot > lastGIFSlot else { return }
            if try writer.appendVideo(pixels, at: CMTime(value: CMTimeValue(slot), timescale: CMTimeScale(options.fps))) {
                lastGIFSlot = slot
                lastVideoTime = Double(slot) / Double(options.fps)
            }
        } else if try writer.appendVideo(pixels, at: CMTime(seconds: time, preferredTimescale: 60000)) { lastVideoTime = time }
        try flushAudio(at: time)
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sample: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard !stopping, !holding, microphoneListening, let micClock, sample.isValid else { return }
        let timestamp = CMSyncConvertTime(sample.presentationTimeStamp, from: micClock, to: CMClockGetHostTimeClock())
        do { try receiveAudio(sample, microphone: true, timestamp: timestamp) }
        catch { report("Micro: \(error.localizedDescription)") }
    }

    private func receiveAudio(_ sample: CMSampleBuffer, microphone: Bool, timestamp: CMTime) throws {
        guard let time = timeline?.mediaTime(for: timestamp.seconds), let mixer = microphone ? mixers.first : mixers.last else { return }
        try mixer.add(sample, at: time, microphone: microphone)
        if microphone { seenMic = true } else { seenSystem = true }
        try flushAudio(at: time)
    }

    private func flushAudio(at time: Double, final: Bool = false) throws {
        guard let writer else { return }
        for (track, mixer) in mixers.enumerated() { try mixer.flush(upTo: time, final: final) { try writer.appendAudio($0, track: track) } }
    }

    /// Webcam hỏng giữa chừng thì bản quay màn hình vẫn đi tiếp.
    func attach(_ camera: ScreenRecordCamera) {
        camera.setFrameHandler { [weak self] sample, hostTime in
            nonisolated(unsafe) let frame = sample
            self?.queue.async { [weak self] in self?.receiveCamera(frame, at: hostTime) }
        }
    }

    private func receiveCamera(_ sample: CMSampleBuffer, at hostTime: CMTime) {
        guard !stopping, !holding, cameraNote == nil, let url = options.cameraURL, let pixels = sample.imageBuffer,
              let time = timeline?.mediaTime(for: hostTime.seconds) else { return }
        do {
            if cameraWriter == nil {
                guard let size = ScreenRecordDimensions(width: Double(CVPixelBufferGetWidth(pixels)), height: Double(CVPixelBufferGetHeight(pixels)),
                                                        pointPixelScale: 1, maxEdge: 1920) else { return }
                cameraWriter = try ScreenRecordMovieWriter(url: url, dimensions: size, fps: 30)
            }
            try cameraWriter?.appendVideo(pixels, at: CMTime(seconds: time, preferredTimescale: 60000))
        } catch { cameraNote = "Webcam: \(error.localizedDescription)" }
    }

    private func report(_ reason: String) {
        guard !stopping, !reported else { return }
        reported = true
        onIssue(reason)
    }

    private func startMicrophone() async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            micQueue.async { [self] in
                do {
                    guard queue.sync(execute: { !stopping }) else { throw CancellationError() }
                    guard let device = AVCaptureDevice.default(for: .audio) else {
                        throw ScreenRecordIssue.message("Không tìm thấy micro mặc định.")
                    }
                    let session = AVCaptureSession()
                    let input = try AVCaptureDeviceInput(device: device)
                    let output = AVCaptureAudioDataOutput()
                    output.audioSettings = [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: ScreenRecordAudioMixer.sampleRate,
                                            AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true, AVLinearPCMIsNonInterleaved: false]
                    output.setSampleBufferDelegate(self, queue: queue)
                    guard session.canAddInput(input), session.canAddOutput(output) else {
                        throw ScreenRecordIssue.message("Không mở được luồng micro để quay màn hình.")
                    }
                    session.beginConfiguration()
                    session.addInput(input)
                    session.addOutput(output)
                    session.commitConfiguration()
                    micObservers = [
                        NotificationCenter.default.addObserver(forName: AVCaptureSession.runtimeErrorNotification, object: session, queue: nil) { [weak self] _ in
                            guard let self else { return }
                            self.queue.async { self.report("Mất luồng âm thanh từ micro.") }
                        },
                        NotificationCenter.default.addObserver(forName: AVCaptureDevice.wasDisconnectedNotification, object: device, queue: nil) { [weak self] _ in
                            guard let self else { return }
                            self.queue.async { self.report("Micro đã bị ngắt kết nối.") }
                        },
                    ]
                    micSession = session
                    session.startRunning()
                    guard session.isRunning, let clock = session.synchronizationClock else {
                        throw ScreenRecordIssue.message("Micro không bắt đầu ghi được.")
                    }
                    queue.async { [self] in
                        micClock = clock
                        microphoneListening = true
                    }
                    continuation.resume()
                } catch { continuation.resume(throwing: error) }
            }
        }
    }

    /// Chặn mẫu mới ngay, chốt writer độc lập với việc SCK/AVCapture đang đóng thiết bị.
    func finish(at time: Double, completion: @escaping @Sendable (String?) -> Void) {
        queue.async { [self] in
            guard !stopping else { return }
            stopping = true
            let elapsed = min(timeline?.elapsed(at: time) ?? 0, options.maxSeconds ?? .infinity)
            let end = min(max(elapsed, lastVideoTime + 1.0 / Double(options.fps)), options.maxSeconds ?? .infinity)
            var notes: [String] = []
            do { try flushAudio(at: end, final: true) }
            catch { notes.append(error.localizedDescription) }
            if options.microphone, !seenMic { notes.append("Không nhận được tiếng micro.") }
            if options.systemAudio, !seenSystem { notes.append("Không nhận được âm thanh hệ thống.") }
            if mixers.contains(where: \.hadBackpressure) { notes.append("Một phần âm thanh không kịp mã hóa.") }
            if let cameraNote { notes.append(cameraNote) }
            else if options.cameraURL != nil, cameraWriter == nil { notes.append("Không nhận được hình từ webcam.") }
            let audioNotes = notes
            guard let writer else { completion("Chưa mở được bộ ghi."); return }
            let time = CMTime(seconds: end, preferredTimescale: 60000), hold = options.maxSeconds == nil
            let finishScreen: @Sendable (String?) -> Void = { [queue] cameraReason in
                queue.async {
                    writer.finish(at: time, holdLast: hold) { reason in
                        let all = audioNotes + [cameraReason.map { "Webcam: \($0)" }, reason].compactMap { $0 }
                        completion(all.isEmpty ? nil : all.joined(separator: " "))
                    }
                }
            }
            if let cameraWriter { cameraWriter.finish(at: time, completion: finishScreen) } else { finishScreen(nil) }
        }
    }

    func stopStream() async { try? await stream.stopCapture() }

    func stopMicrophone() async {
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            micQueue.async { [self] in
                for observer in micObservers { NotificationCenter.default.removeObserver(observer) }
                micObservers.removeAll()
                micSession?.stopRunning()
                micSession = nil
                done.resume()
            }
        }
    }
}
