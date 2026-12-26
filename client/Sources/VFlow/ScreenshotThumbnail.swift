import AppKit
import ImageIO
import SwiftUI
import UniformTypeIdentifiers
import VFlowCore

struct ScreenshotImageOutput {
    let image: CGImage
    let png: Data
    let size: CGSize
    let edit: ScreenshotEditSource?

    @MainActor func copyToClipboard() -> Bool {
        let item = NSPasteboardItem()
        item.setData(png, forType: .png)
        // Tránh tạo thêm TIFF hàng trăm MB đối với ảnh chụp cuộn.
        if image.height <= 8000, let tiff = NSImage(cgImage: image, size: size).tiffRepresentation {
            item.setData(tiff, forType: .tiff)
        }
        NSPasteboard.general.clearContents()
        return NSPasteboard.general.writeObjects([item])
    }
}

@MainActor
final class ScreenshotThumbnailController {
    private final class Panel: NSPanel {
        override var canBecomeKey: Bool { false }
        override var canBecomeMain: Bool { false }
    }

    private final class Host: NSHostingView<ScreenshotThumbnailView> {
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    }

    private var panel: Panel?
    private var dismissal: Task<Void, Never>?
    private var pointerInside = false
    private var hasModal = false
    var windowID: Int? { panel?.windowNumber }

    func show(_ view: ScreenshotThumbnailView, on screen: NSScreen) {
        dismiss()
        let host = Host(rootView: view)
        let size = host.fittingSize
        let area = screen.visibleFrame
        let frame = NSRect(x: area.maxX - size.width - 18, y: area.minY + 18, width: size.width, height: size.height)
        let p = Panel(contentRect: frame, styleMask: [.nonactivatingPanel, .borderless], backing: .buffered, defer: false)
        p.level = .floating
        p.isFloatingPanel = true
        p.hidesOnDeactivate = false
        p.hasShadow = true
        p.isOpaque = false
        p.backgroundColor = .clear
        p.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary, .ignoresCycle]
        p.contentView = host
        p.orderFrontRegardless()
        panel = p
        restartTimer()
    }

    func hover(_ entered: Bool) {
        pointerInside = entered
        restartTimer()
    }

    func presentingSave(_ active: Bool) {
        hasModal = active
        restartTimer()
    }

    private func restartTimer() {
        dismissal?.cancel()
        dismissal = nil
        guard panel != nil, !pointerInside, !hasModal else { return }
        dismissal = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: .seconds(8)) } catch { return }
            self?.dismiss()
        }
    }

    func dismiss() {
        dismissal?.cancel()
        dismissal = nil
        panel?.orderOut(nil)
        panel?.contentView = nil
        panel = nil
        pointerInside = false
        hasModal = false
    }
}

struct ScreenshotThumbnailView: View {
    let preview: NSImage
    let edit: () -> Void
    let copy: () -> Void
    let save: () -> Void
    let close: () -> Void
    let drag: () -> NSItemProvider
    let hover: (Bool) -> Void

    var body: some View {
        VStack(spacing: 6) {
            Image(nsImage: preview).resizable().scaledToFit()
                .frame(width: 210, height: 117)
                .background(.black.opacity(0.25))
                .clipShape(RoundedRectangle(cornerRadius: 7))
                .onDrag(drag)
                .help("Kéo ảnh PNG vào ứng dụng khác")
                .accessibilityLabel("Bản xem trước ảnh chụp; có thể kéo ra")
            HStack(spacing: 9) {
                button("pencil", "Sửa tiếp", action: edit)
                button("doc.on.doc", "Sao chép ảnh", action: copy)
                button("square.and.arrow.down", "Lưu ảnh…", action: save)
                Spacer(minLength: 2)
                button("xmark", "Đóng ảnh thu nhỏ", action: close)
            }
            .frame(width: 210)
        }
        .padding(8)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 11))
        .environment(\.colorScheme, .dark)
        .fixedSize()
        .onHover(perform: hover)
    }

    private func button(_ symbol: String, _ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: symbol).frame(width: 28, height: 24) }
            .buttonStyle(.borderless)
            .help(title)
            .accessibilityLabel(title)
    }
}

extension ScreenshotController {
    func showThumbnail(_ output: ScreenshotImageOutput, near frame: NSRect?) {
        guard thumbnailEnabled, !isActive, !OffscreenRender.enabled,
              let screen = NSScreen.screens.first(where: { $0.frame == frame }) ?? NSScreen.main else { return }
        let preview = NSImage(cgImage: output.image, size: output.size)
        thumbnail.show(ScreenshotThumbnailView(preview: preview, edit: { [weak self] in
            self?.beginEditing(output.edit ?? ScreenshotEditSource(image: output.image, scale: 1, annotations: [], backdrop: nil))
        }, copy: { [weak self] in
            if !output.copyToClipboard() { self?.presentEditorError("Không sao chép được ảnh") }
        }, save: { [weak self] in
            self?.saveThumbnail(output)
        }, close: { [weak self] in
            self?.thumbnail.dismiss()
        }, drag: {
            ScreenshotModel.dragProvider(png: output.png)
        }, hover: { [weak self] entered in
            self?.thumbnail.hover(entered)
        }), on: screen)
    }

    private func saveThumbnail(_ output: ScreenshotImageOutput) {
        thumbnail.presentingSave(true)
        let sheet = makeSavePanel()
        NSApp.activate()
        sheet.begin { [weak self] response in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.thumbnail.presentingSave(false)
                guard response == .OK, let url = sheet.url else { return }
                do { try self.savePNG(output.png, to: url) }
                catch { self.presentEditorError("Không lưu được ảnh (\(error.localizedDescription))") }
            }
        }
    }

    func chooseImageToEdit() {
        guard !OffscreenRender.enabled else { return }
        guard !isActive, canOpenEditor() else { presentEditorError("Hãy kết thúc tác vụ đang chạy trước khi sửa ảnh"); return }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        panel.allowsMultipleSelection = false
        panel.message = "Mở một ảnh để thêm chú thích"
        panel.begin { [weak self] response in
            MainActor.assumeIsolated {
                if response == .OK, let url = panel.url { self?.openImage(url, fromHistory: false) }
            }
        }
    }

    func openImage(_ url: URL, fromHistory: Bool) {
        guard !OffscreenRender.enabled else { return }
        guard !isActive, canOpenEditor() else { presentEditorError("Hãy kết thúc tác vụ đang chạy trước khi sửa ảnh"); return }
        let store = fromHistory ? historyStore() : nil
        busy = true
        thumbnail.dismiss()
        Task { @MainActor [weak self] in
            let result = await Task.detached(priority: .userInitiated) { Self.loadEditSource(url, store: store) }.value
            guard let self else { return }
            self.busy = false
            // Không mở bản gốc đã đọc nếu người dùng vừa tắt lịch sử ngay trong lúc tải.
            guard store == nil || self.historyStore() != nil else { return }
            guard let edit = result.source else {
                self.presentEditorError("Không đọc được tệp ảnh đã chọn")
                return
            }
            self.beginEditing(edit)
            if result.documentFailed {
                self.model?.showToast("Không đọc được tài liệu chỉnh sửa. Đã mở bản PNG, không có chú thích cũ.", seconds: 5)
            }
        }
    }

    nonisolated private static func loadEditSource(_ url: URL, store: ScreenshotHistoryStore?) -> (source: ScreenshotEditSource?, documentFailed: Bool) {
        var documentFailed = false
        do {
            if let record = try store?.editableDocument(for: url) {
                if let s = CGImageSourceCreateWithData(record.originalPNG as CFData, nil), let image = CGImageSourceCreateImageAtIndex(s, 0, nil) {
                    return (ScreenshotEditSource(image: image, scale: record.scale, annotations: record.annotations, backdrop: record.backdrop), false)
                }
                documentFailed = true
            }
        } catch { documentFailed = true }
        guard let s = CGImageSourceCreateWithURL(url as CFURL, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(s, 0, nil) as? [CFString: Any],
              let w = properties[kCGImagePropertyPixelWidth] as? Int, let h = properties[kCGImagePropertyPixelHeight] as? Int else {
            return (nil, documentFailed)
        }
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                         kCGImageSourceThumbnailMaxPixelSize: max(w, h), kCGImageSourceCreateThumbnailWithTransform: true]
        guard let image = CGImageSourceCreateThumbnailAtIndex(s, 0, options as CFDictionary) else { return (nil, documentFailed) }
        return (ScreenshotEditSource(image: image, scale: 1, annotations: [], backdrop: nil), documentFailed)
    }

    private func beginEditing(_ edit: ScreenshotEditSource) {
        guard !isActive, canOpenEditor() else { presentEditorError("Hãy kết thúc tác vụ đang chạy trước khi sửa ảnh"); return }
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) }) ?? NSScreen.main else {
            presentEditorError("Không có màn hình để mở trình sửa ảnh")
            return
        }
        thumbnail.dismiss()
        busy = true
        let size = CGSize(width: CGFloat(edit.image.width) / edit.scale, height: CGFloat(edit.image.height) / edit.scale)
        let shot = DisplayShot(image: edit.image, scale: edit.scale, size: size, appKitFrame: screen.frame, quartzOrigin: ShotPoint(x: 0, y: 0))
        present(shots: [shot], windows: [], preselect: false, edit: edit)
    }

    private func presentEditorError(_ message: String) {
        let alert = NSAlert()
        alert.messageText = message
        alert.alertStyle = .warning
        if let host = NSApp.keyWindow { alert.beginSheetModal(for: host) }
        else { NSApp.activate(); alert.runModal() }
    }
}
