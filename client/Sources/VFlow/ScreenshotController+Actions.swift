import AppKit
import VFlowCore

/// Hành động trên thanh công cụ ngoài Sao chép/Lưu/Huỷ: đọc chữ (OCR), gợi ý che, dịch, ghim, và đưa giọng nói vào ô chú
/// thích. Mọi việc nặng chạy nền; kết quả chỉ áp dụng nếu lượt chụp VẪN CÒN và vùng chọn không đổi.
extension ScreenshotController {
    // MARK: lịch sử

    /// Chỉ mã hoá ảnh gốc ra tài liệu nếu lịch sử đang bật.
    func recordHistory(png: Data, edit: ScreenshotEditSource?) {
        guard let store = historyStore() else { return }
        do { try store.add(png: png, document: edit?.document(), policy: historyPolicy()) } catch {
            Self.log.error("history: không ghi được ảnh hoặc tài liệu chỉnh sửa")
        }
    }

    // MARK: OCR

    /// Việc nền chỉ được áp kết quả/gửi chữ nếu vùng ảnh và các lớp che vẫn giống lúc người dùng bấm nút.
    private func analyzeSelection(_ label: String,
                                  action: @escaping @MainActor (ScreenshotModel, CGImage, ShotRect, @MainActor () -> Bool) async throws -> Void) {
        guard let m = model, !m.isBusy else { return }
        canvases.forEach { $0.commitText() }
        guard let image = m.analysisImage(), let crop = m.cropRect else { m.showToast("Hãy chọn vùng trước"); return }
        let selection = m.selection, display = m.activeDisplay
        let masks = m.annotations.compactMap(\.shape.privacyMask)
        m.card = nil
        m.showsBackdrop = false
        m.busyLabel = label
        analysisJob = Task { @MainActor [weak self] in
            defer {
                if self?.model === m {
                    m.busyLabel = nil
                    self?.analysisJob = nil
                }
            }
            let current: @MainActor () -> Bool = { [weak self] in
                guard !Task.isCancelled, self?.model === m else { return false }
                guard m.selection == selection, m.activeDisplay == display, m.annotations.compactMap(\.shape.privacyMask) == masks else {
                    m.showToast("Vùng chọn hoặc lớp che đã đổi — hãy bấm lại", seconds: 3)
                    return false
                }
                return true
            }
            do { try await action(m, image, crop, current) }
            catch { if current() { m.showToast(error.localizedDescription, seconds: 4) } }
        }
    }

    func runOCR() {
        analyzeSelection("Đang đọc chữ…") { m, image, _, current in
            let result = try await ScreenshotOCR.analyze(image, detectSensitive: false)
            guard current() else { return }
            let text = result.text
            guard !text.isEmpty else { m.showToast("Không thấy chữ nào trong vùng này"); return }
            NSPasteboard.general.clearContents()
            let copied = NSPasteboard.general.setString(text, forType: .string)
            m.card = ScreenshotResultCard(title: "Chữ trong ảnh", text: text,
                                          note: copied ? "Đã sao chép \(OCRText.lineCount(text)) dòng" : "Không ghi được vào clipboard")
        }
    }

    func runCodes() {
        analyzeSelection("Đang đọc QR / mã vạch…") { m, image, _, current in
            let result = try await ScreenshotOCR.codes(image)
            guard current() else { return }
            guard !result.payloads.isEmpty || result.unreadable > 0 else {
                m.showToast("Không thấy QR hoặc mã vạch trong vùng này")
                return
            }
            let note = result.unreadable > 0 ? "\(result.unreadable) mã không có nội dung dạng chữ" : "Đọc trên máy"
            m.card = ScreenshotResultCard(title: "QR / mã vạch", text: "", note: note, extra: .codes(result.payloads))
        }
    }

    func runTable() {
        analyzeSelection("Đang tìm hàng và cột…") { m, image, _, current in
            let result = try await ScreenshotOCR.analyze(image, detectSensitive: false, forTable: true)
            guard current() else { return }
            guard !result.boxes.isEmpty else { m.showToast("Không thấy chữ nào trong vùng này"); return }
            if let table = ScreenshotOCRTable.infer(result.tableWords) {
                m.card = ScreenshotResultCard(title: "Bảng trong ảnh", text: table.tsv,
                                              note: "Kiểm tra lại hàng/cột trước khi dùng", extra: .table(table))
            } else {
                m.card = ScreenshotResultCard(title: "Không đủ căn cứ nhận dạng bảng", text: result.text,
                                              note: "Chỉ hiện chữ đã đọc; chưa xuất TSV hoặc Markdown")
            }
        }
    }

    /// "Gợi ý che": tìm email/SĐT/số dài/mật khẩu/OTP/khoá bí mật trong vùng chọn rồi che kín cả nhóm (⌘Z gỡ một lần).
    func runSuggestMask() {
        analyzeSelection("Đang tìm thông tin nhạy cảm…") { m, image, crop, current in
            let result = try await ScreenshotOCR.analyze(image, detectSensitive: true)
            guard current() else { return }
            let shapes: [Annotation.Shape] = result.masks.compactMap { hit in
                let r = OCRGeometry.toScreen(x: hit.x, y: hit.y, width: hit.width, height: hit.height, crop: crop)
                return OCRGeometry.padded(r, by: 3, within: crop).map { .redact($0) }
            }
            guard !shapes.isEmpty else {
                m.showToast("Không thấy thông tin nhạy cảm. Cần che gì thêm thì dùng công cụ Che kín.", seconds: 3)
                return
            }
            guard m.commitGroup(shapes) else { return }
            let kinds = Set(result.masks.map(\.kind)).sorted { $0.rawValue < $1.rawValue }.map(\.title).joined(separator: ", ")
            m.showToast("Đã che \(shapes.count) chỗ (\(kinds)) — ⌘Z để bỏ", seconds: 4)
        }
    }

    // MARK: dịch

    /// Đọc chữ trên máy; chỉ chuyển chữ chưa che tới dịch vụ đã cấu hình sau khi người dùng bấm nút.
    func runTranslate() {
        if let reason = translateUnavailableReason() { model?.showToast(reason, seconds: 4); return }
        guard let translate else { model?.showToast("Chưa có dịch vụ dịch"); return }
        analyzeSelection("Đang đọc chữ để dịch…") { [weak self] m, image, crop, current in
            let result = try await ScreenshotOCR.analyze(image, detectSensitive: false)
            guard current() else { return }
            let boxes = result.boxes.compactMap { box -> (String, ShotRect)? in
                let text = box.text.trimmingCharacters(in: .whitespacesAndNewlines)
                let rect = OCRGeometry.toScreen(x: box.x, y: box.y, width: box.width, height: box.height, crop: crop)
                guard !text.isEmpty, let padded = OCRGeometry.padded(rect, by: 1, within: crop) else { return nil }
                return (text, padded)
            }
            guard !boxes.isEmpty else { m.showToast("Không thấy chữ nào để dịch"); return }
            guard boxes.count <= AnnotationStack.maxCount else {
                m.showToast("Quá nhiều khối chữ; hãy dịch vùng nhỏ hơn", seconds: 4)
                return
            }
            var shapes: [Annotation.Shape] = []
            shapes.reserveCapacity(boxes.count)
            // Một yêu cầu cho mỗi khối: không nhờ dịch vụ giữ dấu phân cách hay thứ tự khối.
            for (i, box) in boxes.enumerated() {
                guard current(), let self else { return }
                if let reason = self.translateUnavailableReason() { m.showToast(reason, seconds: 4); return }
                m.busyLabel = "Đang dịch khối \(i + 1)/\(boxes.count)…"
                let response = await translate(box.0)
                guard current() else { return }
                switch response {
                case .success(let translated):
                    let value = translated.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !value.isEmpty, value.count <= 32_000 else {
                        m.showToast("Khối chữ dịch trả về rỗng hoặc quá dài — chưa thay đổi ảnh", seconds: 4)
                        return
                    }
                    guard ScreenshotRenderer.translationLayout(value, in: ScreenshotRenderer.cgRect(box.1)) != nil else {
                        m.showToast("Bản dịch không vừa khung chữ — chưa thay đổi ảnh", seconds: 4)
                        return
                    }
                    shapes.append(.translatedText(value, rect: box.1))
                case .failure(let error):
                    m.showToast(ErrorText.message(error), seconds: 4)
                    return
                }
            }
            guard m.commitGroup(shapes) else { return }
            m.showToast("Đã dịch \(shapes.count) khối chữ lên ảnh — ⌘Z để bỏ", seconds: 4)
        }
    }

    // MARK: ghim

    /// Ghim ảnh (đã cắt + chú thích) thành cửa sổ nổi, đặt ĐÚNG chỗ vùng vừa chọn trên màn hình.
    func pinResult() {
        guard let m = model, let selected = m.selectionAppKitFrame, let display = m.selectedShot, let r = renderResult() else { return }
        // Giữ tâm cũ khi ghim, nhưng dùng tỉ lệ của PNG (có thể đã thêm nền hoặc là ảnh rất dài mở lại từ tệp).
        let screen = display.appKitFrame
        let factor = min(1, screen.width / r.size.width, screen.height / r.size.height)
        let size = CGSize(width: r.size.width * factor, height: r.size.height * factor)
        let x = m.editingImage ? screen.midX : selected.midX
        let y = m.editingImage ? screen.midY : selected.midY
        let frame = NSRect(x: min(max(x - size.width / 2, screen.minX), screen.maxX - size.width),
                           y: min(max(y - size.height / 2, screen.minY), screen.maxY - size.height),
                           width: size.width, height: size.height)
        pins.pin(image: r.image, pointSize: r.size, frame: frame)
        recordHistory(png: r.png, edit: r.edit)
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
