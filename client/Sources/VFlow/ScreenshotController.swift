import AppKit
import Combine
import CoreImage
import CoreImage.CIFilterBuiltins
import SwiftUI
import os
import UniformTypeIdentifiers
import VFlowCore

enum ScreenshotOutcome {
    case copied
    case saved(URL)
    case pinned
    case copiedText(lines: Int)
    case scrolled(width: Int, height: Int, note: String?)
    case cancelled
    case failed(String)

    /// Tên ngắn đưa vào log chẩn đoán (KHÔNG chứa nội dung ảnh hay đường dẫn).
    var logName: String {
        switch self {
        case .copied: "copied"
        case .saved: "saved"
        case .pinned: "pinned"
        case .copiedText: "copied-text"
        case .scrolled: "scrolled"
        case .cancelled: "cancelled"
        case .failed: "failed"
        }
    }

    /// Lượt chụp đã cho ra MỘT ẢNH (để nhớ vùng "chụp lại" và ghi lịch sử).
    var producedImage: Bool {
        switch self {
        case .copied, .saved, .pinned, .scrolled: true
        default: false
        }
    }
}

/// Vùng chụp gần nhất (khung màn hình AppKit + vùng cục bộ) — cho "Chụp lại vùng vừa chụp".
struct ScreenshotRegionMemory: Equatable {
    var displayFrame: ShotRect
    var rect: ShotRect
}

/// Một lượt chụp màn hình: chụp đóng băng mọi màn hình → phủ cửa sổ chọn vùng/chú thích → sao chép hoặc lưu.
/// Ảnh chỉ nằm trong RAM; chỉ ghi ra đĩa khi người dùng bấm Lưu, và chỉ lên clipboard khi bấm Sao chép. Không gửi đi
/// đâu, không ghi log nội dung.
@MainActor
final class ScreenshotController {
    var model: ScreenshotModel?
    var panels: [ScreenshotPanel] = []
    private var previousApp: NSRunningApplication?
    var completion: ((ScreenshotOutcome) -> Void)?
    private var observers: [NSObjectProtocol] = []
    /// Esc khi một ứng dụng KHÁC đang giữ bàn phím (lớp phủ không kích hoạt vflow, xem `ScreenshotPanel`).
    private var escMonitor: Any?
    /// Chẩn đoán lượt chụp — chỉ ghi SỰ KIỆN (bắt đầu/đã chụp/đóng vì lý do gì), không ghi nội dung ảnh. Đọc bằng
    /// `log show --predicate 'subsystem == "org.aios.vflow" AND category == "screenshot"'`.
    static let log = Logger(subsystem: "org.aios.vflow", category: "screenshot")
    let defaults: UserDefaults
    var busy = false
    var analysisJob: Task<Void, Never>?
    let thumbnail = ScreenshotThumbnailController()
    private var thumbnailPreference: AnyCancellable?
    var canOpenEditor: () -> Bool = { true }

    static let saveDirectoryKey = "screenshotSaveDirectory"
    static let thumbnailEnabledKey = "screenshotThumbnailEnabled"
    var thumbnailEnabled: Bool { defaults.object(forKey: Self.thumbnailEnabledKey) as? Bool ?? true }

    /// Vùng của lượt chụp gần nhất đã cho ra ảnh (giữ trong RAM, không lưu đĩa).
    private(set) var lastRegion: ScreenshotRegionMemory?
    /// Chính sách dọn lịch sử (số ngày/dung lượng) — do `AppController` cấp từ Cài đặt.
    var historyPolicy: () -> ScreenshotHistoryPolicy = { .default }
    let pins = ScreenshotPinController()
    /// Kho lịch sử ảnh chụp — `nil` khi người dùng chưa bật (mặc định TẮT). Do `AppController` cấp.
    var historyStore: () -> ScreenshotHistoryStore? = { nil }
    /// Dịch chữ bằng model trong máy hoặc máy chủ đã cấu hình; không chuyển ảnh. Do `AppController` cấp.
    var translate: ((String) async -> Result<String, ClientError>)?
    /// Lý do không dịch được (vd. chưa bật "Dịch" ở Cài đặt); `nil` = dùng được.
    var translateUnavailableReason: () -> String? = { nil }
    /// Chụp cuộn đang chạy (sau khi lớp phủ đã đóng) — vẫn tính là "đang bận" để không bắt đầu lượt thứ hai.
    var scrollJob: Task<Void, Never>?
    /// Báo tiến độ chụp cuộn (HUD của app — cửa sổ của vflow được loại khỏi ảnh chụp cuộn). Do `AppController` cấp.
    var onScrollProgress: ((String) -> Void)?

    init(defaults: UserDefaults = VFlowDefaults.resolve()) {
        self.defaults = defaults
        thumbnailPreference = NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification, object: defaults)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                MainActor.assumeIsolated {
                    if let self, !self.thumbnailEnabled { self.thumbnail.dismiss() }
                }
            }
    }

    /// Đang chụp hoặc đang hiện lớp phủ — chặn bắt đầu lượt thứ hai.
    var isActive: Bool { busy || scrollJob != nil }

    /// Bắt đầu lượt chụp. Gọi sau khi đã có quyền Ghi màn hình (`ScreenshotCapture.hasPermission`).
    /// `preselectLastRegion`: mở lớp phủ với VÙNG VỪA CHỤP đã chọn sẵn ("Chụp lại vùng vừa chụp").
    func begin(preselectLastRegion: Bool = false, completion: @escaping (ScreenshotOutcome) -> Void) {
        guard !isActive, !OffscreenRender.enabled else { return }
        let thumbnailID = thumbnail.windowID
        thumbnail.dismiss()
        busy = true
        Self.log.info("begin: frontmost=\(NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? "?", privacy: .public) screens=\(NSScreen.screens.count)")
        self.completion = completion
        let front = NSWorkspace.shared.frontmostApplication
        previousApp = front?.processIdentifier == ProcessInfo.processInfo.processIdentifier ? nil : front
        let windows = ScreenshotCapture.windowList().filter { $0.id != thumbnailID }
        Task { @MainActor in
            do {
                let shots = try await ScreenshotCapture.captureAllDisplays(excludingWindowID: thumbnailID)
                Self.log.info("captured: displays=\(shots.count)")
                present(shots: shots, windows: windows, preselect: preselectLastRegion)
            } catch {
                end(.failed("Không chụp được màn hình (\(error.localizedDescription))"), reason: "capture-error: \(error.localizedDescription)")
            }
        }
    }

    func present(shots: [DisplayShot], windows: [WindowInfo], preselect: Bool, edit: ScreenshotEditSource? = nil) {
        if edit != nil {
            let front = NSWorkspace.shared.frontmostApplication
            previousApp = front?.processIdentifier == ProcessInfo.processInfo.processIdentifier ? nil : front
        }
        let m = ScreenshotModel(shots: shots, windows: windows, edit: edit)
        m.onCopy = { [weak self] in self?.copyResult() }
        m.onSave = { [weak self] in self?.saveResult() }
        m.onCancel = { [weak self] in self?.end(.cancelled, reason: "user-cancel") }
        m.onOCR = { [weak self] in self?.runOCR() }
        m.onCodes = { [weak self] in self?.runCodes() }
        m.onTable = { [weak self] in self?.runTable() }
        m.onSuggestMask = { [weak self] in self?.runSuggestMask() }
        m.onTranslate = { [weak self] in self?.runTranslate() }
        m.onPin = { [weak self] in self?.pinResult() }
        m.onScrollCapture = { [weak self] in self?.runScrollCapture() }
        m.onBeforeExport = { [weak self] in self?.canvases.forEach { $0.commitText() } }
        m.onCopyColor = { [weak self] in self?.canvases.first { $0.mousePoint != nil }?.copyColorUnderCursor() }
        m.translateHint = translateUnavailableReason()
        if preselect {
            if let mem = lastRegion, let i = shots.firstIndex(where: { $0.appKitFrame.shotRect == mem.displayFrame }) {
                m.activeDisplay = i
                m.selection = mem.rect.clamped(to: shots[i].bounds)
            } else {
                m.showToast("Chưa có vùng nào để chụp lại — hãy chọn vùng mới")
            }
        }
        model = m
        panels = shots.enumerated().map { i, shot in
            let p = ScreenshotPanel(model: m, frame: shot.appKitFrame)
            p.contentView = ScreenshotCanvasView(index: i, model: m, frame: NSRect(origin: .zero, size: shot.appKitFrame.size))
            return p
        }
        // Chỉ bỏ lượt khi CẤU HÌNH màn hình thật sự đổi (rút/cắm màn hình, đổi độ phân giải). Không bỏ khi vflow mất
        // focus: trình duyệt (Brave/Chrome) giành lại focus chỉ vài chục ms sau khi ta kích hoạt — trước đây điều đó
        // làm lớp phủ tắt ngay ("bấm mà không có gì xảy ra"). Thông báo này còn bắn khi chỉ ĐỘ SÁNG/EDR đổi, nên so
        // sánh khung màn hình thật thay vì tin thông báo.
        let capturedFrames = NSScreen.screens.map(\.frame)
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
            MainActor.assumeIsolated { self?.model?.cancel() }
        }
        // KHÔNG `NSApp.activate`: kích hoạt vflow từ phím tắt toàn cục làm ứng dụng đang dùng (nhất là trình duyệt) giành
        // lại focus và Space/toàn màn hình nhảy lung tung. Panel `.nonactivatingPanel` vẫn nhận chuột và bàn phím.
        let mouse = NSEvent.mouseLocation
        let keyIndex = shots.firstIndex { $0.appKitFrame.contains(mouse) } ?? 0
        for (i, p) in panels.enumerated() where i != keyIndex { p.orderFrontRegardless() }
        panels[keyIndex].makeKeyAndOrderFront(nil)
        panels[keyIndex].makeFirstResponder(panels[keyIndex].contentView)
        // Viền cửa sổ dưới con trỏ hiện NGAY (không đợi con trỏ nhúc nhích).
        if edit == nil {
            let frame = shots[keyIndex].appKitFrame
            m.updateHover(display: keyIndex, at: ShotPoint(x: Double(mouse.x - frame.minX), y: Double(frame.maxY - mouse.y)))
        }
        Self.log.info("presented: panels=\(self.panels.count) keyScreen=\(keyIndex)")
    }

    // MARK: kết quả

    var canvases: [ScreenshotCanvasView] { panels.compactMap { $0.contentView as? ScreenshotCanvasView } }

    /// Chốt chữ đang gõ dở rồi dựng ảnh cuối + PNG. `nil` ⇒ chưa có vùng chọn.
    func renderResult() -> ScreenshotImageOutput? {
        canvases.forEach { $0.commitText() }
        guard let m = model, m.selection != nil else { model?.showToast("Hãy chọn vùng trước"); return nil }
        guard let image = m.renderResult(), let png = ScreenshotRenderer.pngData(image) else {
            m.showToast("Không dựng được ảnh — hãy thử giảm kích thước khung nền", seconds: 4)
            return nil
        }
        return ScreenshotImageOutput(image: image, png: png, size: m.pointSize(of: image),
                                     edit: (thumbnailEnabled || historyStore() != nil) ? m.editSource() : nil)
    }

    private func copyResult() {
        guard let r = renderResult() else { return }
        guard r.copyToClipboard() else { model?.showToast("Không sao chép được ảnh"); return }
        let frame = model?.selectedShot?.appKitFrame
        recordHistory(png: r.png, edit: r.edit)
        end(.copied, reason: "copied")
        showThumbnail(r, near: frame)
    }

    private func saveResult() {
        guard let r = renderResult() else { return }
        let host = panels.indices.contains(model?.activeDisplay ?? 0) ? panels[model?.activeDisplay ?? 0] : panels.first
        guard let host else { return }
        // Người dùng vừa bấm "Lưu": lúc này mới kích hoạt vflow để hộp thoại Lưu nhận được bàn phím.
        NSApp.activate()
        let sheet = makeSavePanel()
        sheet.beginSheetModal(for: host) { [weak self] response in
            MainActor.assumeIsolated {
                guard let self, response == .OK, let url = sheet.url else { return } // Huỷ hộp thoại ⇒ quay lại chỉnh sửa
                do {
                    try self.savePNG(r.png, to: url)
                    let frame = self.model?.selectedShot?.appKitFrame
                    self.recordHistory(png: r.png, edit: r.edit)
                    self.end(.saved(url), reason: "saved")
                    self.showThumbnail(r, near: frame)
                } catch {
                    self.model?.showToast("Không lưu được ảnh (\(error.localizedDescription))", seconds: 4)
                }
            }
        }
    }

    func savePNG(_ png: Data, to url: URL) throws {
        try png.write(to: url, options: .atomic)
        defaults.set(url.deletingLastPathComponent().path, forKey: Self.saveDirectoryKey)
    }

    func makeSavePanel() -> NSSavePanel {
        let sheet = NSSavePanel()
        sheet.allowedContentTypes = [.png]
        sheet.canCreateDirectories = true
        sheet.nameFieldStringValue = ScreenshotNaming.fileName(date: Date())
        sheet.directoryURL = lastSaveDirectory()
        return sheet
    }

    /// Thư mục lưu lần trước; chưa có thì Pictures (Desktop/Documents bị macOS hỏi quyền riêng nên tránh).
    private func lastSaveDirectory() -> URL? {
        if let path = defaults.string(forKey: Self.saveDirectoryKey), FileManager.default.fileExists(atPath: path) {
            return URL(fileURLWithPath: path, isDirectory: true)
        }
        return FileManager.default.urls(for: .picturesDirectory, in: .userDomainMask).first
    }

    // MARK: kết thúc

    func end(_ outcome: ScreenshotOutcome, reason: String? = nil, notify: Bool = true) {
        guard busy else { return }
        busy = false
        if outcome.producedImage, let m = model, !m.editingImage, let sel = m.selection, let shot = m.selectedShot {
            lastRegion = ScreenshotRegionMemory(displayFrame: shot.appKitFrame.shotRect, rect: sel)
        }
        analysisJob?.cancel()
        analysisJob = nil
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
        ScreenshotDragStaging.cleanup()
        let app = previousApp
        previousApp = nil
        // Lớp phủ không kích hoạt vflow; chỉ khi vflow đã thành ứng dụng đang dùng (vd. mở hộp thoại Lưu) mới trả focus.
        if NSApp.isActive { app?.activate() }
        let done = completion
        completion = nil
        if notify { done?(outcome) }
    }
}

// MARK: ảnh mẫu cho công cụ chụp giao diện ngoài màn hình

/// `--demo-screenshot --render-offscreen --out <tiền tố>`: dựng một lượt chụp GIẢ (ảnh tổng hợp, KHÔNG chụp màn hình
/// thật, không cần quyền) rồi ghi ra `<tiền tố>-canvas.png` (lớp phủ), `<tiền tố>-toolbar.png` (thanh công cụ) và
/// `<tiền tố>-export.png` (ảnh cuối cùng sao chép/lưu) cùng các mẫu nền, mã QR, bảng, ảnh mở lại và ảnh thu nhỏ.
@MainActor
enum ScreenshotDemo {
    static func qrImage(_ text: String) -> CGImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        guard let output = filter.outputImage, let image = CIContext().createCGImage(output, from: output.extent) else { return nil }
        let w = image.width * 8, h = image.height * 8
        guard let bitmap = CGContext(data: nil, width: w + 64, height: h + 64, bitsPerComponent: 8, bytesPerRow: 0,
                                     space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                     bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        bitmap.setFillColor(CGColor(gray: 1, alpha: 1))
        bitmap.fill(CGRect(x: 0, y: 0, width: w + 64, height: h + 64))
        bitmap.interpolationQuality = .none
        bitmap.draw(image, in: CGRect(x: 32, y: 32, width: w, height: h))
        return bitmap.makeImage()
    }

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
        if let qr = qrImage("https://example.org/vflow?anh=mau") {
            ctx.interpolationQuality = .none
            ctx.draw(qr, in: CGRect(x: win.maxX - 125, y: win.minY + 30, width: 95, height: 95))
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
        m.color = .yellow
        m.commit(.highlight((0..<14).map { ShotPoint(x: 170 + Double($0) * 16, y: 142) }))
        m.color = .red
        m.commit(.step(number: m.nextStepNumber, center: ShotPoint(x: 160, y: 188)))
        m.commit(.step(number: m.nextStepNumber, center: ShotPoint(x: 160, y: 292)))
        m.color = .blue
        m.commit(.curvedArrow(from: ShotPoint(x: 620, y: 330), to: ShotPoint(x: 520, y: 252)))
        m.commit(.redact(ShotRect(minX: 470, minY: 252, width: 150, height: 24)))
        m.commit(.spotlight(ShotRect(minX: 156, minY: 131, width: 574, height: 256)))
        m.commitGroup([.translatedText("Third-quarter revenue report", rect: ShotRect(minX: 148, minY: 139, width: 310, height: 22)),
                       .translatedText("Quarterly growth: 12%", rect: ShotRect(minX: 148, minY: 310, width: 211, height: 20))])
        m.tool = .rectangle

        let canvas = ScreenshotCanvasView(index: 0, model: m, frame: NSRect(origin: .zero, size: size))
        canvas.snapshot(to: "\(outPrefix)-canvas.png")
        OffscreenRender.capture(ScreenshotToolbar(model: m).padding(12), size: CGSize(width: 520, height: 210),
                                colorScheme: .dark, to: "\(outPrefix)-toolbar.png")
        if let result = m.renderResult() { save(result, to: "\(outPrefix)-export.png") }
        m.backdrop = ScreenshotBackdrop(aspect: .landscape)
        OffscreenRender.capture(ScreenshotBackdropView(model: m), size: CGSize(width: 384, height: 344), fixedHeight: false,
                                colorScheme: .dark, to: "\(outPrefix)-background-preview.png")
        if let result = m.renderResult() {
            save(result, to: "\(outPrefix)-background.png")
            let thumb = ScreenshotThumbnailView(preview: NSImage(cgImage: result, size: m.pointSize(of: result)),
                                               edit: {}, copy: {}, save: {}, close: {}, drag: { NSItemProvider() }, hover: { _ in })
            OffscreenRender.capture(thumb.padding(8), size: CGSize(width: 244, height: 180), colorScheme: .dark,
                                    to: "\(outPrefix)-thumbnail.png")
        }
        if let edit = m.editSource(), let doc = try? ScreenshotDocument.decode(edit.document().encode()),
           let reopened = NSBitmapImageRep(data: doc.originalPNG)?.cgImage {
            let pointSize = CGSize(width: CGFloat(reopened.width) / doc.scale, height: CGFloat(reopened.height) / doc.scale)
            let s = DisplayShot(image: reopened, scale: doc.scale, size: pointSize, appKitFrame: shot.appKitFrame, quartzOrigin: shot.quartzOrigin)
            let restored = ScreenshotEditSource(image: reopened, scale: doc.scale, annotations: doc.annotations, backdrop: doc.backdrop)
            let editor = ScreenshotModel(shots: [s], windows: [], edit: restored)
            ScreenshotCanvasView(index: 0, model: editor, frame: NSRect(origin: .zero, size: size)).snapshot(to: "\(outPrefix)-reopen.png")
        }
        let code = ScreenshotResultCard(title: "QR / mã vạch", text: "", note: "Nội dung mẫu", extra: .codes(["https://example.org/vflow?anh=mau", "EAN: 9780306406157"]))
        OffscreenRender.capture(ScreenshotResultCardView(model: m, card: code), size: CGSize(width: 400, height: 280), fixedHeight: false,
                                colorScheme: .dark, to: "\(outPrefix)-codes.png")
        let boxes = [["Mặt hàng", "Số lượng"], ["Bút", "12"], ["Vở", "9"]].enumerated().flatMap { row, cells in
            cells.enumerated().map { column, value in
                OCRBox(text: value, x: 0.1 + Double(column) * 0.5, y: 0.8 - Double(row) * 0.2, width: 0.2, height: 0.08)
            }
        }
        if let table = ScreenshotOCRTable.infer(boxes) {
            let card = ScreenshotResultCard(title: "Bảng trong ảnh", text: table.tsv, note: "Bố cục mẫu", extra: .table(table))
            OffscreenRender.capture(ScreenshotResultCardView(model: m, card: card), size: CGSize(width: 400, height: 280), fixedHeight: false,
                                    colorScheme: .dark, to: "\(outPrefix)-table.png")
        }
        // Hai trạng thái còn lại: vùng chọn với tay nắm (chưa chọn công cụ) và lúc đang rê chọn cửa sổ (chưa có vùng chọn).
        m.tool = nil
        canvas.snapshot(to: "\(outPrefix)-handles.png")
        let picking = ScreenshotModel(shots: [shot], windows: [])
        picking.hover = ShotRect(minX: 120, minY: 70, width: 660, height: 410)
        picking.hoverDisplay = 0
        ScreenshotCanvasView(index: 0, model: picking, frame: NSRect(origin: .zero, size: size)).snapshot(to: "\(outPrefix)-picking.png")
    }

    private static func save(_ image: CGImage, to path: String) {
        guard let png = ScreenshotRenderer.pngData(image) else { return }
        do {
            try png.write(to: URL(fileURLWithPath: path))
            print("VFLOW_OFFSCREEN_SAVED \(path) (\(image.width)×\(image.height))")
        } catch {
            FileHandle.standardError.write(Data("VFLOW_OFFSCREEN: không lưu được ảnh mẫu\n".utf8))
        }
    }
}
