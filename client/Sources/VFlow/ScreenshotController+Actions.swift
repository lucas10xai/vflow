import AppKit
import VFlowCore

/// Hành động trên thanh công cụ ngoài Sao chép/Lưu/Huỷ: đọc chữ (OCR), gợi ý che, dịch, ghim, và đưa giọng nói vào ô chú
/// thích. Mọi việc nặng chạy nền; kết quả chỉ áp dụng nếu lượt chụp VẪN CÒN và vùng chọn không đổi.
extension ScreenshotController {
    // MARK: lịch sử

    /// Ghi ảnh vào lịch sử nếu người dùng đã bật (mặc định TẮT). Lỗi chỉ ghi log, không chặn việc sao chép/lưu.
    func recordHistory(png: Data) {
        guard let store = historyStore() else { return }
        do { try store.add(png: png, policy: historyPolicy()) } catch {
            Self.log.error("history: không ghi được (\(error.localizedDescription, privacy: .public))")
        }
    }

    // MARK: OCR

    /// Vùng ẢNH THẬT mà `renderPlainSelection` cắt (pixel làm tròn ra ngoài), tính bằng điểm — để đổi toạ độ chuẩn hoá của
    /// Vision về toạ độ màn hình đúng từng pixel.
    private func cropRectPoints() -> ShotRect? {
        guard let m = model, let sel = m.selection, let i = m.activeDisplay, i < m.shots.count else { return nil }
        let shot = m.shots[i]
        let s = Double(shot.scale)
        guard let pr = ScreenshotPixels.cropRect(selection: sel, scale: s, imageWidth: shot.image.width, imageHeight: shot.image.height) else { return nil }
        return ShotRect(minX: Double(pr.x) / s, minY: Double(pr.y) / s, width: Double(pr.width) / s, height: Double(pr.height) / s)
    }

    /// "Sao chép chữ": đọc chữ trong vùng chọn (ảnh GỐC, không tính chú thích), chép vào clipboard và hiện thẻ kết quả.
    func runOCR() {
        guard let m = model, !m.isBusy else { return }
        canvases.forEach { $0.commitText() }
        guard let image = m.renderPlainSelection() else { m.showToast("Hãy chọn vùng trước"); return }
        let sel = m.selection
        m.busyLabel = "Đang đọc chữ…"
        Task { @MainActor [weak self] in
            defer { if self?.model === m { m.busyLabel = nil } }
            do {
                let result = try await ScreenshotOCR.analyze(image, detectSensitive: false)
                guard self?.model === m else { return }
                let text = result.text
                guard !text.isEmpty else { m.showToast("Không thấy chữ nào trong vùng này"); return }
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(text, forType: .string)
                let lines = OCRText.lineCount(text)
                m.card = ScreenshotResultCard(kind: .ocr, title: "Chữ trong ảnh", text: text, note: "Đã sao chép \(lines) dòng")
                Self.log.info("ocr: lines=\(lines) selectionKept=\(m.selection == sel)")
            } catch {
                if self?.model === m { m.showToast(error.localizedDescription) }
            }
        }
    }

    /// "Gợi ý che": tìm email/SĐT/số dài/mật khẩu/OTP/khoá bí mật trong vùng chọn rồi che kín cả nhóm (⌘Z gỡ một lần).
    func runSuggestMask() {
        guard let m = model, !m.isBusy else { return }
        canvases.forEach { $0.commitText() }
        guard let image = m.renderPlainSelection(), let crop = cropRectPoints(), let sel = m.selection else {
            m.showToast("Hãy chọn vùng trước")
            return
        }
        m.busyLabel = "Đang tìm thông tin nhạy cảm…"
        Task { @MainActor [weak self] in
            defer { if self?.model === m { m.busyLabel = nil } }
            do {
                let result = try await ScreenshotOCR.analyze(image, detectSensitive: true)
                guard self?.model === m else { return }
                guard m.selection == sel else { m.showToast("Vùng chọn đã đổi trong lúc đọc — bấm lại để tìm"); return }
                let shapes: [Annotation.Shape] = result.masks.compactMap { hit in
                    let r = OCRGeometry.toScreen(x: hit.x, y: hit.y, width: hit.width, height: hit.height, crop: crop)
                    return OCRGeometry.padded(r, by: 3, within: sel).map { .redact($0) }
                }
                guard !shapes.isEmpty else {
                    m.showToast("Không thấy thông tin nhạy cảm. Cần che gì thêm thì dùng công cụ Che kín.", seconds: 3)
                    return
                }
                m.commitGroup(shapes)
                let kinds = Set(result.masks.map(\.kind)).sorted { $0.rawValue < $1.rawValue }.map(\.title).joined(separator: ", ")
                m.showToast("Đã che \(shapes.count) chỗ (\(kinds)) — ⌘Z để bỏ", seconds: 4)
                Self.log.info("suggest-mask: count=\(shapes.count)")
            } catch {
                if self?.model === m { m.showToast(error.localizedDescription) }
            }
        }
    }

    // MARK: dịch

    /// Đọc chữ (trên máy) rồi GỬI CHỮ — không phải ảnh — tới máy chủ dịch do người dùng cấu hình. Chỉ khi người dùng bấm nút
    /// và đã bật "Dịch" ở Cài đặt (xem `translateUnavailableReason`).
    func runTranslate() {
        guard let m = model, !m.isBusy else { return }
        if let reason = translateUnavailableReason() { m.showToast(reason, seconds: 3.5); return }
        guard let translate else { m.showToast("Chưa có dịch vụ dịch"); return }
        canvases.forEach { $0.commitText() }
        guard let image = m.renderPlainSelection() else { m.showToast("Hãy chọn vùng trước"); return }
        m.busyLabel = "Đang đọc chữ…"
        Task { @MainActor [weak self] in
            defer { if self?.model === m { m.busyLabel = nil } }
            do {
                let result = try await ScreenshotOCR.analyze(image, detectSensitive: false)
                guard self?.model === m else { return }
                let text = result.text
                guard !text.isEmpty else { m.showToast("Không thấy chữ nào để dịch"); return }
                m.busyLabel = "Đang dịch…"
                switch await translate(text) {
                case .success(let translated):
                    guard self?.model === m else { return }
                    m.card = ScreenshotResultCard(kind: .translation, title: "Bản dịch", text: translated,
                                                  note: "Chữ (không phải ảnh) đã gửi tới máy chủ dịch của bạn")
                    Self.log.info("translate: ok chars=\(text.count)")
                case .failure(let error):
                    if self?.model === m { m.showToast(ErrorText.message(error), seconds: 4) }
                }
            } catch {
                if self?.model === m { m.showToast(error.localizedDescription) }
            }
        }
    }

    // MARK: ghim

    /// Ghim ảnh (đã cắt + chú thích) thành cửa sổ nổi, đặt ĐÚNG chỗ vùng vừa chọn trên màn hình.
    func pinResult() {
        guard let m = model, let frame = m.selectionAppKitFrame, let r = renderResult() else { return }
        pins.pin(image: r.image, pointSize: r.size, frame: frame)
        recordHistory(png: r.png)
        end(.pinned, reason: "pinned")
    }

    // MARK: giọng nói

    /// Có lượt chụp đang mở ⇒ giọng nói (giữ phím đọc chính tả) đi vào ô chú thích thay vì dán vào ứng dụng ở phía sau.
    var acceptsDictation: Bool { isActive && model != nil }

    /// Chèn chữ nhận dạng được vào ô chú thích. Luôn "nuốt" chữ khi có lượt chụp (để KHÔNG dán vào ứng dụng nền); chưa có
    /// vùng chọn thì báo người dùng.
    @discardableResult
    func insertDictatedText(_ text: String) -> Bool {
        guard let m = model else { return false }
        guard m.selection != nil, let i = m.activeDisplay, canvases.indices.contains(i) else {
            m.showToast("Chọn vùng trước, rồi mới đọc chú thích bằng giọng")
            return true
        }
        if !canvases[i].insertDictatedText(text) { m.showToast("Không chèn được chữ vào ô chú thích") }
        return true
    }

    func setDictationBadge(_ badge: ScreenshotDictationBadge?) { model?.dictation = badge }
}
