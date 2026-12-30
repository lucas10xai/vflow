import AppKit
@preconcurrency import AVFoundation
import VFlowCore

/// Webcam cho lượt quay để dựng. Mở/đóng thiết bị có thể chặn lâu nên làm trên hàng đợi riêng.
final class ScreenRecordCamera: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate, @unchecked Sendable {
    typealias FrameHandler = @Sendable (CMSampleBuffer, CMTime) -> Void

    let session = AVCaptureSession()
    private let control = DispatchQueue(label: "org.aios.vflow.screen-record.camera", qos: .userInitiated)
    private let frames = DispatchQueue(label: "org.aios.vflow.screen-record.camera-frames", qos: .userInitiated)
    private let lock = NSLock()
    private var handler: FrameHandler?

    static func devices() -> [AVCaptureDevice] {
        AVCaptureDevice.DiscoverySession(deviceTypes: [.builtInWideAngleCamera, .external, .continuityCamera], mediaType: .video, position: .unspecified).devices
    }

    static func hasAccess() async -> Bool {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized: true
        case .notDetermined: PermissionKind.promptsEnabled ? await AVCaptureDevice.requestAccess(for: .video) : false
        default: false
        }
    }

    func setFrameHandler(_ handler: FrameHandler?) { lock.withLock { self.handler = handler } }

    func start(deviceID: String) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            control.async { [self] in
                do {
                    guard let device = AVCaptureDevice(uniqueID: deviceID) else { throw ScreenRecordIssue.message("Webcam đã bị ngắt kết nối.") }
                    let input = try AVCaptureDeviceInput(device: device), output = AVCaptureVideoDataOutput()
                    output.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange]
                    output.alwaysDiscardsLateVideoFrames = true
                    output.setSampleBufferDelegate(self, queue: frames)
                    session.beginConfiguration()
                    session.sessionPreset = session.canSetSessionPreset(.hd1920x1080) ? .hd1920x1080 : .high
                    guard session.canAddInput(input), session.canAddOutput(output) else {
                        session.commitConfiguration()
                        throw ScreenRecordIssue.message("Không mở được webcam.")
                    }
                    session.addInput(input)
                    session.addOutput(output)
                    session.commitConfiguration()
                    session.startRunning()
                    guard session.isRunning else { throw ScreenRecordIssue.message("Webcam không bắt đầu ghi được.") }
                    continuation.resume()
                } catch { continuation.resume(throwing: error) }
            }
        }
    }

    func stop() {
        setFrameHandler(nil)
        control.async { [self] in session.stopRunning() }
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sample: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard let handler = lock.withLock({ handler }), let clock = session.synchronizationClock else { return }
        handler(sample, CMSyncConvertTime(sample.presentationTimeStamp, from: clock, to: CMClockGetHostTimeClock()))
    }
}

/// Bong bóng xem trước webcam trong lúc quay. Kéo được, không lọt vào hình quay vì là cửa sổ của vflow.
@MainActor
final class ScreenRecordCameraBubble {
    private let panel: NSPanel

    init(session: AVCaptureSession, on screen: NSRect) {
        let side: CGFloat = 170
        panel = NSPanel(contentRect: NSRect(x: screen.maxX - side - 28, y: screen.minY + 28, width: side, height: side),
                        styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.level = .floating
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.isMovableByWindowBackground = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        let view = NSView(frame: NSRect(x: 0, y: 0, width: side, height: side))
        view.wantsLayer = true
        let preview = AVCaptureVideoPreviewLayer(session: session)
        preview.frame = view.bounds
        preview.videoGravity = .resizeAspectFill
        preview.cornerRadius = side / 2
        preview.masksToBounds = true
        preview.backgroundColor = NSColor.black.cgColor
        if let connection = preview.connection, connection.isVideoMirroringSupported {
            connection.automaticallyAdjustsVideoMirroring = false
            connection.isVideoMirrored = true
        }
        view.layer?.addSublayer(preview)
        panel.contentView = view
        panel.orderFrontRegardless()
    }

    func close() {
        panel.orderOut(nil)
        panel.contentView = nil
    }
}
