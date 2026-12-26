import AppKit
import VFlowCore

/// Cờ huỷ đọc được từ closure của `NSEvent` monitor (chạy ngoài ngữ cảnh actor).
final class ScrollCancelFlag: @unchecked Sendable { var value = false }

extension ScreenshotController {
    /// "Chụp cuộn": đóng lớp phủ, đưa con trỏ vào giữa vùng chọn rồi cuộn xuống từng bước, chụp và ghép thành MỘT ảnh dài
    /// (sao chép vào clipboard). Esc để dừng sớm — phần đã ghép vẫn được giữ. Cần quyền Trợ năng để gửi sự kiện cuộn.
    func runScrollCapture() {
        guard let m = model, !m.isBusy, !m.editingImage, let sel = m.selection, let i = m.activeDisplay, i < m.shots.count else {
            model?.showToast("Hãy chọn vùng trước")
            return
        }
        guard PermissionKind.accessibility.granted else {
            m.showToast("Chụp cuộn cần quyền Trợ năng (để vflow cuộn trang) — bật ở Cài đặt hệ thống › Quyền riêng tư & Bảo mật", seconds: 4.5)
            return
        }
        canvases.forEach { $0.commitText() }
        let shot = m.shots[i]
        let center = CGPoint(x: shot.quartzOrigin.x + sel.midX, y: shot.quartzOrigin.y + sel.midY)
        let backend = RealScrollBackend(displayID: shot.displayID, selection: sel, scale: shot.scale, quartzCenter: center)
        let step = ScrollCapturePolicy.stepPoints(forSelectionHeight: sel.height)
        let done = completion
        end(.cancelled, reason: "scroll-capture-start", notify: false)
        Self.log.info("scroll-capture: start step=\(step)")
        onScrollProgress?("Đang chụp cuộn… (Esc để dừng)")

        let flag = ScrollCancelFlag()
        let escMonitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { event in
            if event.keyCode == 53 { flag.value = true }
        }
        let savedCursor = backend.moveCursorIntoPlace()
        scrollJob = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(350)) // đợi lớp phủ biến mất hẳn khỏi màn hình
            let engine = ScrollCaptureEngine(backend: backend, stepPoints: step)
            engine.isCancelled = { flag.value }
            let outcome: ScreenshotOutcome
            do {
                let r = try await engine.run()
                self?.scrollJob = nil
                outcome = self?.finishScroll(r, near: shot.appKitFrame, scale: shot.scale) ?? .cancelled
            } catch {
                outcome = .failed("Chụp cuộn lỗi (\(error.localizedDescription))")
            }
            if let escMonitor { NSEvent.removeMonitor(escMonitor) }
            backend.restoreCursor(savedCursor)
            self?.scrollJob = nil
            done?(outcome)
        }
    }

    /// Đưa ảnh ghép lên clipboard + lịch sử và đổi kết quả ghép thành thông báo cho người dùng.
    private func finishScroll(_ r: ScrollCaptureResult, near frame: NSRect, scale: CGFloat) -> ScreenshotOutcome {
        Self.log.info("scroll-capture: frames=\(r.frameCount) stop=\(String(describing: r.stop), privacy: .public) flipped=\(r.flippedDirection) size=\(r.image.width)x\(r.image.height)")
        if r.stop == .notScrollable {
            return .failed("Vùng này không cuộn được — hãy chọn vùng nằm trên nội dung cuộn được (trang web, tài liệu…)")
        }
        guard let png = ScreenshotRenderer.pngData(r.image) else { return .failed("Không mã hoá được ảnh cuộn") }
        // Ảnh cuộn chưa có chú thích; PNG lịch sử đã là bản gốc, không cần sao thêm một tệp phụ giống hệt.
        let output = ScreenshotImageOutput(image: r.image, png: png,
                                           size: CGSize(width: CGFloat(r.image.width) / scale, height: CGFloat(r.image.height) / scale),
                                           edit: ScreenshotEditSource(image: r.image, scale: scale, annotations: [], backdrop: nil))
        guard output.copyToClipboard() else { return .failed("Không sao chép được ảnh cuộn") }
        recordHistory(png: png, edit: nil)
        showThumbnail(output, near: frame)
        let note: String? = switch r.stop {
        case .lostAlignment: "dừng sớm vì nội dung đổi giữa chừng"
        case .maxHeight: "đạt giới hạn chiều cao"
        case .maxFrames: "đạt giới hạn số khung"
        case .cancelled: "dừng theo yêu cầu"
        default: nil
        }
        return .scrolled(width: r.image.width, height: r.image.height, note: note)
    }
}
