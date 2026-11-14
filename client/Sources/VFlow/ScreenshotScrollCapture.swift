import AppKit
import CoreGraphics
@preconcurrency import ScreenCaptureKit
import VFlowCore

/// Phần "thế giới ngoài" của chụp cuộn — tách riêng để bộ điều phối kiểm thử được bằng backend GIẢ (trang giả cuộn được).
protocol ScrollCaptureBackend: AnyObject, Sendable {
    /// Chụp vùng chọn NGAY LÚC NÀY ở pixel thật.
    func captureFrame() async throws -> CGImage
    /// Cuộn nội dung `points` điểm: > 0 = cuộn XUỐNG (nội dung dịch lên), < 0 = ngược lại. Backend tự quyết dấu thật gửi cho
    /// hệ thống (và có thể bị đảo — bộ điều phối tự phát hiện).
    func scroll(points: Int) async
}

enum ScrollCaptureStop: Equatable {
    case reachedEnd        // hai khung giống hệt: hết trang
    case notScrollable     // cuộn cả hai chiều mà không đổi
    case lostAlignment     // nội dung đổi hẳn giữa hai khung (video, quảng cáo, trang tải thêm…) — giữ phần đã ghép
    case maxFrames
    case maxHeight
    case cancelled
}

struct ScrollCaptureResult {
    var image: CGImage
    var frameCount: Int
    var stop: ScrollCaptureStop
    /// Chiều cuộn mặc định bị đảo (vd. cuộn tự nhiên) và đã được tự sửa.
    var flippedDirection: Bool
}

/// Chữ ký hàng: mỗi hàng pixel của một khung nén thành một số 64 bit (độ sáng lượng tử hoá) để so khớp nhanh.
enum RowSignature {
    static func make(_ image: CGImage) -> [UInt64] {
        let w = image.width, h = image.height
        guard w > 0, h > 0 else { return [] }
        var data = [UInt8](repeating: 0, count: w * h)
        guard let ctx = CGContext(data: &data, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
                                  space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return [] }
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        var out = [UInt64](repeating: 0, count: h)
        data.withUnsafeBufferPointer { buf in
            for y in 0..<h {
                var hash: UInt64 = 14_695_981_039_346_656_037 // FNV-1a
                let base = y * w
                for x in 0..<w { hash = (hash ^ UInt64(buf[base + x] >> 2)) &* 1_099_511_628_211 }
                out[y] = hash
            }
        }
        return out
    }
}

enum ScrollComposer {
    /// Bản sao ĐỘC LẬP của `rows` hàng cuối của `image` (không giữ tham chiếu tới bitmap cha để nhả RAM sớm).
    static func bottomSlice(of image: CGImage, rows: Int) -> CGImage? {
        guard rows > 0, rows <= image.height, let crop = image.cropping(to: CGRect(x: 0, y: image.height - rows, width: image.width, height: rows)),
              let ctx = CGContext(data: nil, width: image.width, height: rows, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: image.colorSpace.flatMap { $0.model == .rgb ? $0 : nil } ?? CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.draw(crop, in: CGRect(x: 0, y: 0, width: image.width, height: rows))
        return ctx.makeImage()
    }

    /// Xếp các mảnh (cùng bề rộng) từ TRÊN xuống thành một ảnh.
    static func compose(_ slices: [CGImage]) -> CGImage? {
        guard let first = slices.first else { return nil }
        let width = first.width
        let total = slices.reduce(0) { $0 + $1.height }
        guard slices.allSatisfy({ $0.width == width }),
              let ctx = CGContext(data: nil, width: width, height: total, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: first.colorSpace.flatMap { $0.model == .rgb ? $0 : nil } ?? CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        var yFromTop = 0
        for s in slices {
            ctx.draw(s, in: CGRect(x: 0, y: total - yFromTop - s.height, width: width, height: s.height)) // gốc dưới-trái
            yFromTop += s.height
        }
        return ctx.makeImage()
    }
}

/// Bộ điều phối chụp cuộn: chụp khung đầu, rồi lặp "cuộn → đợi nội dung đứng yên → chụp → tìm độ dịch → nối". Tự xử lý:
/// chiều cuộn bị đảo (thử chiều ngược lại), hết trang, vùng không cuộn được, nội dung đổi hẳn, trần số khung/chiều cao.
@MainActor
final class ScrollCaptureEngine {
    private let backend: ScrollCaptureBackend
    private let stepPoints: Int
    private let settleInterval: Duration
    private let settleMaxPolls: Int
    var isCancelled: () -> Bool = { false }

    init(backend: ScrollCaptureBackend, stepPoints: Int, settleInterval: Duration = .milliseconds(110), settleMaxPolls: Int = 12) {
        self.backend = backend
        self.stepPoints = stepPoints
        self.settleInterval = settleInterval
        self.settleMaxPolls = settleMaxPolls
    }

    /// Đợi cuộn xong: chụp liên tiếp tới khi hai khung giống hệt (cuộn mượt của trình duyệt mất vài trăm ms).
    private func settledFrame() async throws -> (image: CGImage, signature: [UInt64]) {
        try await Task.sleep(for: settleInterval)
        var image = try await backend.captureFrame()
        var sig = RowSignature.make(image)
        for _ in 0..<settleMaxPolls {
            try await Task.sleep(for: settleInterval)
            let next = try await backend.captureFrame()
            let nextSig = RowSignature.make(next)
            if nextSig == sig { return (next, nextSig) }
            image = next
            sig = nextSig
        }
        return (image, sig)
    }

    func run() async throws -> ScrollCaptureResult {
        let first = try await backend.captureFrame()
        var previous = RowSignature.make(first)
        var slices: [CGImage] = [first]
        var shifts: [Int] = []
        var direction = 1
        var triedFlip = false
        var flipped = false
        var multiplier = 1          // sau khi đảo chiều vì thấy cuộn ngược, cuộn 2 bước để vượt qua vị trí gốc
        var stop = ScrollCaptureStop.maxFrames

        loop: for _ in 1..<ScrollCapturePolicy.maxFrames {
            if isCancelled() { stop = .cancelled; break }
            await backend.scroll(points: direction * stepPoints * multiplier)
            multiplier = 1
            let (frame, sig) = try await settledFrame()
            switch ScrollStitch.compare(previous: previous, next: sig) {
            case .scrolledDown(let d):
                guard let slice = ScrollComposer.bottomSlice(of: frame, rows: d) else { stop = .lostAlignment; break loop }
                slices.append(slice)
                shifts.append(d)
                previous = sig
                if ScrollStitch.totalHeight(frameHeight: first.height, shifts: shifts) >= ScrollCapturePolicy.maxHeightPixels {
                    stop = .maxHeight
                    break loop
                }
            case .identical:
                if shifts.isEmpty, !triedFlip {   // chưa cuộn được lần nào: thử chiều ngược một lần
                    triedFlip = true; direction = -direction; flipped = true
                    continue
                }
                stop = shifts.isEmpty ? .notScrollable : .reachedEnd
                break loop
            case .scrolledUp:
                if shifts.isEmpty, !triedFlip { // nội dung đi NGƯỢC chiều mong muốn: đảo dấu, cuộn bù 2 bước
                    triedFlip = true; direction = -direction; flipped = true; multiplier = 2
                    continue
                }
                stop = .lostAlignment
                break loop
            case .unrelated:
                stop = .lostAlignment
                break loop
            }
        }
        guard let image = ScrollComposer.compose(slices) else { throw ScrollCaptureFailure.composeFailed }
        return ScrollCaptureResult(image: image, frameCount: slices.count, stop: stop, flippedDirection: flipped)
    }
}

enum ScrollCaptureFailure: Error, LocalizedError {
    case composeFailed
    case noDisplay
    var errorDescription: String? {
        switch self {
        case .composeFailed: "Không ghép được ảnh cuộn (quá lớn hoặc thiếu bộ nhớ)"
        case .noDisplay: "Không tìm thấy màn hình để chụp cuộn"
        }
    }
}

/// Backend THẬT: ScreenCaptureKit cho khung (loại trừ cửa sổ của vflow), CGEvent cuộn chuột tại tâm vùng chọn.
final class RealScrollBackend: ScrollCaptureBackend, @unchecked Sendable {
    private let displayID: CGDirectDisplayID
    private let selection: CGRect       // điểm, cục bộ màn hình (gốc trên-trái)
    private let scale: CGFloat
    private let quartzCenter: CGPoint   // tâm vùng chọn, toạ độ Quartz toàn cục — nơi đặt con trỏ và gửi sự kiện cuộn
    private var cached: (display: SCDisplay, apps: [SCRunningApplication])?

    init(displayID: CGDirectDisplayID, selection: ShotRect, scale: CGFloat, quartzCenter: CGPoint) {
        self.displayID = displayID
        self.selection = CGRect(x: selection.minX, y: selection.minY, width: selection.width, height: selection.height)
        self.scale = scale
        self.quartzCenter = quartzCenter
    }

    private func resolve() async throws -> (display: SCDisplay, apps: [SCRunningApplication]) {
        if let c = cached { return c }
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        guard let display = content.displays.first(where: { $0.displayID == displayID }) else { throw ScrollCaptureFailure.noDisplay }
        let me = ProcessInfo.processInfo.processIdentifier
        let c = (display, content.applications.filter { $0.processID == me })
        cached = c
        return c
    }

    func captureFrame() async throws -> CGImage {
        let (display, apps) = try await resolve()
        let cfg = SCStreamConfiguration()
        cfg.sourceRect = selection
        cfg.width = Int((selection.width * scale).rounded())
        cfg.height = Int((selection.height * scale).rounded())
        cfg.showsCursor = false
        let filter = SCContentFilter(display: display, excludingApplications: apps, exceptingWindows: [])
        return try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: cfg)
    }

    /// Đưa con trỏ vào giữa vùng chọn để cuộn đúng cửa sổ ở đó; trả về vị trí cũ để khôi phục.
    func moveCursorIntoPlace() -> CGPoint? {
        let old = CGEvent(source: nil)?.location
        CGWarpMouseCursorPosition(quartzCenter)
        return old
    }

    func restoreCursor(_ p: CGPoint?) {
        if let p { CGWarpMouseCursorPosition(p) }
    }

    func scroll(points: Int) async {
        // Gửi thành nhiều sự kiện nhỏ (≤ 120 điểm) — một sự kiện lớn dễ bị ứng dụng cắt bớt hoặc cuộn giật.
        var remaining = points
        while remaining != 0 {
            let n = max(-120, min(120, remaining))
            // dấu: points > 0 = cuộn xuống ⇒ giá trị bánh xe ÂM.
            let event = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: Int32(-n), wheel2: 0, wheel3: 0)
            event?.location = quartzCenter
            event?.post(tap: .cghidEventTap)
            remaining -= n
            try? await Task.sleep(for: .milliseconds(8))
        }
    }
}
