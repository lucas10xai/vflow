import AppKit
import CoreGraphics
@preconcurrency import ScreenCaptureKit
import VFlowCore

/// Ảnh chụp ĐÓNG BĂNG của một màn hình (chụp một lần lúc bắt đầu; người dùng chọn vùng trên chính ảnh này).
struct DisplayShot: @unchecked Sendable {
    let image: CGImage
    /// Pixel / điểm (Retina = 2).
    let scale: CGFloat
    /// Kích thước màn hình tính bằng điểm.
    let size: CGSize
    /// Khung AppKit (gốc dưới-trái màn hình chính) — để đặt cửa sổ phủ.
    let appKitFrame: NSRect
    /// Gốc Quartz toàn cục (góc trên-trái, y xuống) — để đối chiếu với danh sách cửa sổ.
    let quartzOrigin: ShotPoint
    /// Mã màn hình hệ thống — để chụp lại đúng màn hình này (chụp cuộn).
    var displayID: CGDirectDisplayID = 0

    var bounds: ShotRect { ShotRect(minX: 0, minY: 0, width: Double(size.width), height: Double(size.height)) }
}

enum ScreenshotCaptureError: Error {
    case noDisplay
    case failed(String)
}

enum ScreenshotCapture {
    /// Quyền Ghi màn hình (Screen Recording). Chỉ KIỂM, không hiện hộp thoại.
    static var hasPermission: Bool {
        if let o = ProcessInfo.processInfo.environment["VFLOW_DEMO_PERMISSIONS"] { return o == "granted" }
        return CGPreflightScreenCaptureAccess()
    }

    /// Hiện hộp thoại hệ thống xin quyền (chỉ lần đầu; sau đó hệ thống không hỏi lại). Trả về trạng thái hiện tại.
    @discardableResult static func requestPermission() -> Bool {
        guard PermissionKind.promptsEnabled else { return hasPermission }
        return CGRequestScreenCaptureAccess()
    }

    @MainActor
    static func openSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
            NSWorkspace.shared.open(url)
        }
    }

    /// Chụp mọi màn hình cùng lúc (không có con trỏ). Phải gọi TRƯỚC khi hiện cửa sổ phủ.
    @MainActor
    static func captureAllDisplays(excludingWindowID: Int?) async throws -> [DisplayShot] {
        let screens = NSScreen.screens
        guard let primary = screens.first else { throw ScreenshotCaptureError.noDisplay }
        let primaryHeight = Double(primary.frame.height)
        // Chỉ lấy mô tả thuần (Sendable) trên luồng chính; phần gọi ScreenCaptureKit chạy ngoài.
        let targets: [(id: CGDirectDisplayID, scale: CGFloat, frame: NSRect)] = screens.compactMap { s in
            guard let n = s.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else { return nil }
            return (CGDirectDisplayID(n.uint32Value), s.backingScaleFactor, s.frame)
        }
        let images = try await captureImages(targets.map { ($0.id, $0.scale) }, excludingWindowID: excludingWindowID)
        var shots: [DisplayShot] = []
        for t in targets {
            guard let image = images[t.id] else { continue }
            let frame = ShotRect(minX: Double(t.frame.minX), minY: Double(t.frame.minY),
                                 width: Double(t.frame.width), height: Double(t.frame.height))
            shots.append(DisplayShot(image: image, scale: t.scale, size: t.frame.size, appKitFrame: t.frame,
                                     quartzOrigin: WindowPicker.quartzOrigin(ofScreenFrame: frame, primaryScreenHeight: primaryHeight),
                                     displayID: t.id))
        }
        guard !shots.isEmpty else { throw ScreenshotCaptureError.failed("không chụp được màn hình nào") }
        return shots
    }

    private static func captureImages(_ displays: [(CGDirectDisplayID, CGFloat)], excludingWindowID: Int?) async throws -> [CGDirectDisplayID: CGImage] {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        let excluded = content.windows.filter { Int($0.windowID) == excludingWindowID }
        var out: [CGDirectDisplayID: CGImage] = [:]
        for (id, scale) in displays {
            guard let display = content.displays.first(where: { $0.displayID == id }) else { continue }
            let cfg = SCStreamConfiguration()
            cfg.width = Int((CGFloat(display.width) * scale).rounded())   // `display.width` tính bằng điểm
            cfg.height = Int((CGFloat(display.height) * scale).rounded())
            cfg.showsCursor = false
            let filter = SCContentFilter(display: display, excludingWindows: excluded)
            out[id] = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: cfg)
        }
        return out
    }

    /// Cửa sổ đang hiển thị, TRƯỚC→SAU, toạ độ Quartz toàn cục. Không cần quyền Ghi màn hình (chỉ lấy khung, không lấy nội dung).
    static func windowList() -> [WindowInfo] {
        guard let raw = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else { return [] }
        return raw.compactMap { d in
            guard let id = d[kCGWindowNumber as String] as? Int,
                  let pid = d[kCGWindowOwnerPID as String] as? Int,
                  let layer = d[kCGWindowLayer as String] as? Int,
                  let boundsDict = d[kCGWindowBounds as String] as? NSDictionary,
                  let r = CGRect(dictionaryRepresentation: boundsDict) else { return nil }
            let alpha = (d[kCGWindowAlpha as String] as? Double) ?? 1
            return WindowInfo(id: id, ownerPID: pid, layer: layer, alpha: alpha,
                              frame: ShotRect(minX: Double(r.minX), minY: Double(r.minY), width: Double(r.width), height: Double(r.height)))
        }
    }
}
