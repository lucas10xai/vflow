import AppKit
import SwiftUI
import os
import UniformTypeIdentifiers
import VFlowCore

enum ScreenshotOutcome {
    case copied
    case saved(URL)
    case cancelled
    case failed(String)

    /// Tên ngắn đưa vào log chẩn đoán (KHÔNG chứa nội dung ảnh hay đường dẫn).
    var logName: String {
        switch self {
        case .copied: "copied"
        case .saved: "saved"
        case .cancelled: "cancelled"
        case .failed: "failed"
        }
    }
}

/// Một lượt chụp màn hình: chụp đóng băng mọi màn hình → phủ cửa sổ chọn vùng/chú thích → sao chép hoặc lưu.
/// Ảnh chỉ nằm trong RAM; chỉ ghi ra đĩa khi người dùng bấm Lưu, và chỉ lên clipboard khi bấm Sao chép. Không gửi đi
/// đâu, không ghi log nội dung.
@MainActor
final class ScreenshotController {
    private var model: ScreenshotModel?
    private var panels: [ScreenshotPanel] = []
    private var previousApp: NSRunningApplication?
    private var completion: ((ScreenshotOutcome) -> Void)?
    private var observers: [NSObjectProtocol] = []
    /// Esc khi một ứng dụng KHÁC đang giữ bàn phím (lớp phủ không kích hoạt vflow, xem `ScreenshotPanel`).
    private var escMonitor: Any?
    /// Chẩn đoán lượt chụp — chỉ ghi SỰ KIỆN (bắt đầu/đã chụp/đóng vì lý do gì), không ghi nội dung ảnh. Đọc bằng
    /// `log show --predicate 'subsystem == "org.aios.vflow" AND category == "screenshot"'`.
    private static let log = Logger(subsystem: "org.aios.vflow", category: "screenshot")
    private let defaults: UserDefaults
    private var busy = false

    static let saveDirectoryKey = "screenshotSaveDirectory"

    init(defaults: UserDefaults = VFlowDefaults.resolve()) { self.defaults = defaults }

    /// Đang chụp hoặc đang hiện lớp phủ — chặn bắt đầu lượt thứ hai.
    var isActive: Bool { busy }

    /// Bắt đầu lượt chụp. Gọi sau khi đã có quyền Ghi màn hình (`ScreenshotCapture.hasPermission`).
    func begin(completion: @escaping (ScreenshotOutcome) -> Void) {
        guard !busy, !OffscreenRender.enabled else { return }
        busy = true
        Self.log.info("begin: frontmost=\(NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? "?", privacy: .public) screens=\(NSScreen.screens.count)")
        self.completion = completion
        let front = NSWorkspace.shared.frontmostApplication
        previousApp = front?.processIdentifier == ProcessInfo.processInfo.processIdentifier ? nil : front
        let windows = ScreenshotCapture.windowList()
        Task { @MainActor in
            do {
                let shots = try await ScreenshotCapture.captureAllDisplays()
                Self.log.info("captured: displays=\(shots.count)")
                present(shots: shots, windows: windows)
            } catch {
                end(.failed("Không chụp được màn hình (\(error.localizedDescription))"), reason: "capture-error: \(error.localizedDescription)")
            }
        }
    }

    private func present(shots: [DisplayShot], windows: [WindowInfo]) {
        let m = ScreenshotModel(shots: shots, windows: windows)
        m.onCopy = { [weak self] in self?.copyResult() }
        m.onSave = { [weak self] in self?.saveResult() }
        m.onCancel = { [weak self] in self?.end(.cancelled, reason: "user-cancel") }
        model = m
        panels = shots.enumerated().map { i, shot in
            let p = ScreenshotPanel(model: m, frame: shot.appKitFrame)
            p.contentView = ScreenshotCanvasView(index: i, model: m, frame: NSRect(origin: .zero, size: shot.size))
            return p
        }
        // Chỉ bỏ lượt khi CẤU HÌNH màn hình thật sự đổi (rút/cắm màn hình, đổi độ phân giải). Không bỏ khi vflow mất
        // focus: trình duyệt (Brave/Chrome) giành lại focus chỉ vài chục ms sau khi ta kích hoạt — trước đây điều đó
        // làm lớp phủ tắt ngay ("bấm mà không có gì xảy ra"). Thông báo này còn bắn khi chỉ ĐỘ SÁNG/EDR đổi, nên so
        // sánh khung màn hình thật thay vì tin thông báo.
        let capturedFrames = shots.map(\.appKitFrame)
        observers = [
            NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard NSScreen.screens.map(\.frame) != capturedFrames else { return }
                    self?.end(.cancelled, reason: "screens-changed")
                }
            },
        ]
        escMonitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard event.keyCode == 53 else { return }
            MainActor.assumeIsolated { self?.end(.cancelled, reason: "esc-global") }
        }
        // KHÔNG `NSApp.activate`: kích hoạt vflow từ phím tắt toàn cục làm ứng dụng đang dùng (nhất là trình duyệt) giành
        // lại focus và Space/toàn màn hình nhảy lung tung. Panel `.nonactivatingPanel` vẫn nhận chuột và bàn phím.
        let mouse = NSEvent.mouseLocation
        let keyIndex = shots.firstIndex { $0.appKitFrame.contains(mouse) } ?? 0
        for (i, p) in panels.enumerated() where i != keyIndex { p.orderFrontRegardless() }
        panels[keyIndex].makeKeyAndOrderFront(nil)
        panels[keyIndex].makeFirstResponder(panels[keyIndex].contentView)
        // Viền cửa sổ dưới con trỏ hiện NGAY (không đợi con trỏ nhúc nhích).
        let frame = shots[keyIndex].appKitFrame
        m.updateHover(display: keyIndex, at: ShotPoint(x: Double(mouse.x - frame.minX), y: Double(frame.maxY - mouse.y)))
        Self.log.info("presented: panels=\(self.panels.count) keyScreen=\(keyIndex)")
    }

    // MARK: kết quả

    private var canvases: [ScreenshotCanvasView] { panels.compactMap { $0.contentView as? ScreenshotCanvasView } }

    /// Chốt chữ đang gõ dở rồi dựng ảnh cuối + PNG. `nil` ⇒ chưa có vùng chọn.
    private func renderResult() -> (image: CGImage, png: Data, size: CGSize)? {
        canvases.forEach { $0.commitText() }
        guard let m = model, m.selection != nil else { NSSound.beep(); return nil }
        guard let image = m.renderResult(), let size = m.resultPointSize, let png = ScreenshotRenderer.pngData(image) else {
            end(.failed("Không dựng được ảnh chụp"), reason: "render-failed")
            return nil
        }
        return (image, png, size)
    }

    private func copyResult() {
        guard let r = renderResult() else { return }
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.declareTypes([.png, .tiff], owner: nil)
        pb.setData(r.png, forType: .png)
        if let tiff = NSImage(cgImage: r.image, size: r.size).tiffRepresentation { pb.setData(tiff, forType: .tiff) }
        end(.copied, reason: "copied")
    }

    private func saveResult() {
        guard let r = renderResult() else { return }
        let host = panels.indices.contains(model?.activeDisplay ?? 0) ? panels[model?.activeDisplay ?? 0] : panels.first
        guard let host else { return }
        // Người dùng vừa bấm "Lưu": lúc này mới kích hoạt vflow để hộp thoại Lưu nhận được bàn phím.
        NSApp.activate()
        let sheet = NSSavePanel()
        sheet.allowedContentTypes = [.png]
        sheet.canCreateDirectories = true
        sheet.nameFieldStringValue = ScreenshotNaming.fileName(date: Date())
        sheet.directoryURL = lastSaveDirectory()
        sheet.beginSheetModal(for: host) { [weak self] response in
            MainActor.assumeIsolated {
                guard let self, response == .OK, let url = sheet.url else { return } // Huỷ hộp thoại ⇒ quay lại chỉnh sửa
                do {
                    try r.png.write(to: url, options: .atomic)
                    self.defaults.set(url.deletingLastPathComponent().path, forKey: Self.saveDirectoryKey)
                    self.end(.saved(url), reason: "saved")
                } catch {
                    self.end(.failed("Không lưu được ảnh (\(error.localizedDescription))"), reason: "save-failed")
                }
            }
        }
    }

    /// Thư mục lưu lần trước; chưa có thì Pictures (Desktop/Documents bị macOS hỏi quyền riêng nên tránh).
    private func lastSaveDirectory() -> URL? {
        if let path = defaults.string(forKey: Self.saveDirectoryKey), FileManager.default.fileExists(atPath: path) {
            return URL(fileURLWithPath: path, isDirectory: true)
        }
        return FileManager.default.urls(for: .picturesDirectory, in: .userDomainMask).first
    }

    // MARK: kết thúc

    private func end(_ outcome: ScreenshotOutcome, reason: String? = nil) {
        guard busy else { return }
        busy = false
        Self.log.info("end: outcome=\(outcome.logName, privacy: .public) reason=\(reason ?? outcome.logName, privacy: .public)")
        observers.forEach { NotificationCenter.default.removeObserver($0) }
        observers = []
        if let m = escMonitor { NSEvent.removeMonitor(m) }
        escMonitor = nil
        panels.forEach { p in
            p.orderOut(nil)
            p.contentView = nil // gỡ view ⇒ nhả ảnh chụp khỏi RAM
        }
        panels = []
        model = nil
        let app = previousApp
        previousApp = nil
        // Lớp phủ không kích hoạt vflow; chỉ khi vflow đã thành ứng dụng đang dùng (vd. mở hộp thoại Lưu) mới trả focus.
        if NSApp.isActive { app?.activate() }
        let done = completion
        completion = nil
        done?(outcome)
    }
}

// MARK: ảnh mẫu cho công cụ chụp giao diện ngoài màn hình

/// `--demo-screenshot --render-offscreen --out <tiền tố>`: dựng một lượt chụp GIẢ (ảnh tổng hợp, KHÔNG chụp màn hình
/// thật, không cần quyền) rồi ghi ra `<tiền tố>-canvas.png` (lớp phủ), `<tiền tố>-toolbar.png` (thanh công cụ) và
/// `<tiền tố>-export.png` (ảnh cuối cùng sao chép/lưu). Dùng để nhìn bố cục mà không bao giờ hiện cửa sổ.
@MainActor
enum ScreenshotDemo {
    static func syntheticScreen(width: Int, height: Int, scale: Int) -> CGImage? {
        let w = width * scale, h = height * scale
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.scaleBy(x: CGFloat(scale), y: CGFloat(scale)) // đơn vị = điểm, gốc DƯỚI-trái
        let gc = NSGraphicsContext(cgContext: ctx, flipped: false)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = gc
        let sky = NSGradient(colors: [NSColor(srgbRed: 0.30, green: 0.42, blue: 0.62, alpha: 1), NSColor(srgbRed: 0.62, green: 0.50, blue: 0.66, alpha: 1)])
        sky?.draw(in: NSRect(x: 0, y: 0, width: width, height: height), angle: 315)
        // Một "cửa sổ" giả: thanh tiêu đề + vài dòng chữ, trong đó có một dòng "nhạy cảm" để thử làm mờ.
        let win = NSRect(x: 120, y: 70, width: CGFloat(width) - 240, height: CGFloat(height) - 150)
        NSColor.white.setFill()
        NSBezierPath(roundedRect: win, xRadius: 10, yRadius: 10).fill()
        NSColor(white: 0.93, alpha: 1).setFill()
        NSBezierPath(roundedRect: NSRect(x: win.minX, y: win.maxY - 34, width: win.width, height: 34), xRadius: 10, yRadius: 10).fill()
        for (i, c) in [NSColor.systemRed, .systemYellow, .systemGreen].enumerated() {
            c.setFill()
            NSBezierPath(ovalIn: NSRect(x: win.minX + 14 + CGFloat(i) * 20, y: win.maxY - 24, width: 12, height: 12)).fill()
        }
        let title: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 20, weight: .bold), .foregroundColor: NSColor.black]
        let body: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 15), .foregroundColor: NSColor(white: 0.25, alpha: 1)]
        let lines = ["Báo cáo doanh thu quý 3", "Doanh thu: 4.250.000.000 đ   Lợi nhuận: 810.000.000 đ",
                     "Tài khoản: 0123 4567 8901   Mật khẩu: hunter2-secret", "Ghi chú: gửi lại cho anh Nghĩa trước thứ Sáu.",
                     "Tổng kết: tăng 12% so với quý trước."]
        for (i, s) in lines.enumerated() {
            (s as NSString).draw(at: NSPoint(x: win.minX + 28, y: win.maxY - 80 - CGFloat(i) * 36), withAttributes: i == 0 ? title : body)
        }
        NSGraphicsContext.restoreGraphicsState()
        return ctx.makeImage()
    }

    static func run(outPrefix: String) {
        let width = 900, height = 560, scale = 2
        guard let image = syntheticScreen(width: width, height: height, scale: scale) else {
            FileHandle.standardError.write(Data("VFLOW_OFFSCREEN: không dựng được ảnh mẫu\n".utf8))
            return
        }
        let size = CGSize(width: width, height: height)
        let shot = DisplayShot(image: image, scale: CGFloat(scale), size: size, appKitFrame: NSRect(origin: .zero, size: size),
                               quartzOrigin: ShotPoint(x: 0, y: 0))
        let m = ScreenshotModel(shots: [shot], windows: [])
        m.activeDisplay = 0
        m.selection = ShotRect(minX: 140, minY: 90, width: 620, height: 340)
        m.color = .red
        m.strokeWidth = .medium
        m.commit(.rectangle(ShotRect(minX: 142, minY: 172, width: 444, height: 32)))
        m.commit(.arrow(from: ShotPoint(x: 660, y: 130), to: ShotPoint(x: 590, y: 178)))
        m.color = .blue
        m.commit(.ellipse(ShotRect(minX: 140, minY: 272, width: 290, height: 40)))
        m.color = .red
        m.commit(.text("Kiểm tra lại số này!", origin: ShotPoint(x: 540, y: 100)))
        m.color = .green
        m.commit(.pen((0..<24).map { ShotPoint(x: 480 + Double($0) * 10, y: 370 + 12 * sin(Double($0) / 2.2)) }))
        m.commit(.mosaic(ShotRect(minX: 362, minY: 210, width: 210, height: 28)))
        m.tool = .rectangle

        let canvas = ScreenshotCanvasView(index: 0, model: m, frame: NSRect(origin: .zero, size: size))
        canvas.snapshot(to: "\(outPrefix)-canvas.png")
        OffscreenRender.capture(ScreenshotToolbar(model: m).padding(12), size: CGSize(width: 520, height: 120),
                                colorScheme: .dark, to: "\(outPrefix)-toolbar.png")
        if let result = m.renderResult(), let png = ScreenshotRenderer.pngData(result) {
            try? png.write(to: URL(fileURLWithPath: "\(outPrefix)-export.png"))
            print("VFLOW_OFFSCREEN_SAVED \(outPrefix)-export.png (\(result.width)×\(result.height))")
        }
        // Hai trạng thái còn lại: vùng chọn với tay nắm (chưa chọn công cụ) và lúc đang rê chọn cửa sổ (chưa có vùng chọn).
        m.tool = nil
        canvas.snapshot(to: "\(outPrefix)-handles.png")
        let picking = ScreenshotModel(shots: [shot], windows: [])
        picking.hover = ShotRect(minX: 120, minY: 70, width: 660, height: 410)
        picking.hoverDisplay = 0
        ScreenshotCanvasView(index: 0, model: picking, frame: NSRect(origin: .zero, size: size)).snapshot(to: "\(outPrefix)-picking.png")
    }
}
