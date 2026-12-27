import AppKit
import ImageIO
import SwiftUI
import VFlowCore

/// Tab "Chụp màn hình" của cửa sổ chính: nơi bấm chụp (thay vì chỉ phím tắt/menu), xem mọi công cụ có trong lúc chụp,
/// trạng thái quyền, và ảnh chụp gần đây (khi bật lịch sử). Quyết định chụp nằm ở `AppController`; view chỉ hiển thị.
struct ScreenshotView: View {
    let model: StatusModel
    let controller: AppController
    @State private var recent: [ScreenshotHistoryStore.Item] = []
    @State private var historyEnabled = false
    @State private var historyBytes = 0
    @State private var screenAccess = ScreenshotCapture.hasPermission
    @State private var accessibilityAccess = PermissionKind.accessibility.granted

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.lg) {
            PageHeader(title: "Chụp màn hình", subtitle: "Chụp vùng, cửa sổ hoặc trang cuộn rồi chú thích, che, đọc chữ")
            CaptureCard(controller: controller)
            ToolsCard()
            AccessCard(screen: screenAccess, accessibility: accessibilityAccess)
            HistoryCard(controller: controller, enabled: $historyEnabled, recent: recent, bytes: historyBytes, reload: reload)
        }
        .onAppear(perform: reload)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in reload() }
    }

    private func reload() {
        historyEnabled = controller.screenshotHistoryEnabled
        recent = historyEnabled ? controller.screenshotHistoryItems(limit: 6) : []
        historyBytes = controller.screenshotHistoryBytes
        screenAccess = ScreenshotCapture.hasPermission
        accessibilityAccess = PermissionKind.accessibility.granted
    }
}

// MARK: - Chụp

private struct CaptureCard: View {
    let controller: AppController

    private func keys(_ chord: HotkeyChord) -> [String] {
        var out: [String] = []
        if chord.control { out.append("⌃") }
        if chord.option { out.append("⌥") }
        if chord.command { out.append("⌘") }
        out.append(Self.letter(for: Int(chord.keyCode)))
        return out
    }

    private static func letter(for keyCode: Int) -> String {
        switch keyCode { case 0: "A"; case 1: "S"; case 15: "R"; default: "#\(keyCode)" }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.md) {
            HStack(alignment: .center, spacing: Theme.Spacing.md) {
                Image(systemName: "camera.viewfinder")
                    .font(.system(size: 34))
                    .foregroundStyle(Theme.accent)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: Theme.Spacing.xs) {
                    Text("Chụp màn hình").font(.title3.weight(.semibold))
                    Text("Kéo để chọn vùng hoặc bấm để chọn cả cửa sổ, vẽ chú thích rồi sao chép, lưu hoặc ghim. Ảnh chỉ nằm trong máy.")
                        .font(.callout).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }

            HStack(spacing: Theme.Spacing.sm) {
                Button {
                    controller.startScreenshot(afterDelay: 0.4, hidingWindows: true)
                } label: {
                    Label("Chụp ngay", systemImage: "camera.viewfinder").frame(minWidth: 110)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                HStack(spacing: 4) {
                    if controller.screenshotEnabled { ForEach(keys(controller.screenshotChord), id: \.self) { Keycap(symbol: $0) } }
                    else { Text("Phím tắt đang tắt").font(.caption).foregroundStyle(.secondary) }
                }
                Spacer(minLength: 0)
            }

            Divider()

            HStack(spacing: Theme.Spacing.sm) {
                Button {
                    controller.chooseScreenshotImageToEdit()
                } label: {
                    Label("Mở ảnh để sửa…", systemImage: "photo")
                }
                Button {
                    controller.repeatLastScreenshot(afterDelay: 0.4, hidingWindows: true)
                } label: { Label("Chụp lại vùng vừa chụp", systemImage: "arrow.counterclockwise") }
                    .disabled(!controller.hasLastScreenshotRegion)
                    .help(controller.hasLastScreenshotRegion ? "Mở lớp phủ với vùng lần trước đã chọn sẵn" : "Chưa có vùng nào — chụp một lần trước")
                if controller.screenshotEnabled { HStack(spacing: 4) { ForEach(keys(controller.screenshotRepeatChord), id: \.self) { Keycap(symbol: $0) } } }

                Menu {
                    ForEach([3, 5, 10], id: \.self) { s in
                        Button("Sau \(s) giây") { controller.startScreenshotCountdown(seconds: s, hidingWindows: true) }
                    }
                } label: { Label("Hẹn giờ", systemImage: "timer") }
                    .fixedSize()
                    .help("Đếm ngược rồi chụp — để kịp mở menu/tooltip trong ứng dụng khác")

                Spacer(minLength: 0)

                if controller.pinnedScreenshotCount > 0 {
                    Button(role: .destructive) { controller.closeAllPinnedScreenshots() } label: {
                        Label("Đóng \(controller.pinnedScreenshotCount) ảnh ghim", systemImage: "pin.slash")
                    }
                }
            }
        }
        .cardBackground()
    }
}

// MARK: - Công cụ trong lúc chụp

private struct ToolsCard: View {
    private struct Row: Identifiable {
        let symbol: String, title: String, text: String
        var id: String { title }
    }

    private let rows: [Row] = [
        Row(symbol: "pencil.and.outline", title: "Chú thích", text: "Khung, elip, mũi tên (thẳng/cong), bút, bút dạ, chữ, số bước ①②③. Giữ ⇧ để vuông/tròn/45°. ⌘Z hoàn tác."),
        Row(symbol: "rectangle.fill", title: "Che kín & Mosaic", text: "Che kín = khối đen đặc, không lộ chữ bên dưới. Mosaic ô lớn để làm mờ."),
        Row(symbol: "shield.lefthalf.filled", title: "Gợi ý che", text: "Tự tìm email, số điện thoại, số thẻ/tài khoản, mật khẩu/OTP trong vùng chọn và che — vẫn nên tự xem lại."),
        Row(symbol: "text.viewfinder", title: "Chữ, bảng và mã vạch", text: "Đọc trên máy. Sao chép chữ hoặc bảng dạng TSV/Markdown; chỉ mở địa chỉ HTTP(S) từ QR khi bạn xem địa chỉ và bấm mở."),
        Row(symbol: "character.bubble", title: "Dịch đè lên ảnh", text: "Chỉ xử lý chữ chưa che khi bạn bấm. Dùng model trong máy hoặc máy chủ do bạn cấu hình; không gửi ảnh."),
        Row(symbol: "viewfinder", title: "Spotlight", text: "Kéo một vùng để giữ sáng, làm tối bên ngoài. ⌘Z để hoàn tác."),
        Row(symbol: "rectangle.on.rectangle.angled", title: "Nền đẹp", text: "Xem thử lề, bo góc, bóng và khung màu hoặc gradient. Ảnh gốc giữ độ phân giải."),
        Row(symbol: "photo", title: "Ảnh thu nhỏ", text: "Sau khi sao chép hoặc lưu, ảnh nổi ở góc để sửa tiếp, sao chép, lưu hoặc kéo ra."),
        Row(symbol: "pin", title: "Ghim lên màn hình", text: "Ảnh nổi đúng chỗ vùng chọn: kéo, cuộn để phóng/thu, chuột phải đổi độ trong suốt, nhấp đúp để đóng."),
        Row(symbol: "arrow.up.and.down.text.horizontal", title: "Chụp cuộn", text: "Tự cuộn và ghép trang dài thành một ảnh. Esc để dừng. Cần quyền Trợ năng."),
        Row(symbol: "hand.draw", title: "Kéo ảnh ra", text: "Kéo nút này thả thẳng vào Zalo, Mail, Finder, trình duyệt."),
        Row(symbol: "eyedropper", title: "Kính lúp & mã màu", text: "Rê chuột thấy kính lúp và mã #RRGGBB; bấm C để chép mã màu."),
        Row(symbol: "mic", title: "Đọc chú thích bằng giọng", text: "Đang gõ chữ chú thích, giữ phím nói như thường — chữ vào ô chú thích, không dán vào ứng dụng khác."),
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.sm) {
            SectionTitle(text: "Công cụ trong lúc chụp")
            ForEach(rows) { row in
                HStack(alignment: .top, spacing: Theme.Spacing.md) {
                    Image(systemName: row.symbol)
                        .frame(width: 24)
                        .foregroundStyle(Theme.accent)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(row.title).font(.callout.weight(.medium))
                        Text(row.text).font(.caption).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 0)
                }
            }
        }
        .cardBackground()
    }
}

// MARK: - Quyền

private struct AccessCard: View {
    let screen: Bool
    let accessibility: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.sm) {
            SectionTitle(text: "Quyền cần cho chụp màn hình")
            row("Ghi màn hình", ok: screen, detail: screen ? "Đã cấp" : "Chưa cấp — bấm Chụp ngay để xin, rồi thoát hẳn và mở lại vflow",
                pane: "Privacy_ScreenCapture")
            row("Trợ năng (chỉ cho Chụp cuộn)", ok: accessibility, detail: accessibility ? "Đã cấp" : "Chưa cấp — chụp cuộn sẽ báo lỗi cho tới khi bật",
                pane: "Privacy_Accessibility")
        }
        .cardBackground()
    }

    private func row(_ title: String, ok: Bool, detail: String, pane: String) -> some View {
        HStack(spacing: Theme.Spacing.sm) {
            Image(systemName: ok ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                .foregroundStyle(ok ? Color.green : Theme.warningText)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.callout)
                Text(detail).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            if !ok {
                Button("Mở Cài đặt") {
                    if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)") { NSWorkspace.shared.open(url) }
                }
            }
        }
    }
}

// MARK: - Lịch sử ảnh chụp

private struct HistoryCard: View {
    let controller: AppController
    @Binding var enabled: Bool
    let recent: [ScreenshotHistoryStore.Item]
    let bytes: Int
    let reload: () -> Void

    private static let dateFormat: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "dd/MM/yyyy HH:mm:ss"
        return f
    }()

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.sm) {
            SectionTitle(text: "Ảnh chụp gần đây")
            Toggle("Lưu ảnh chụp vào thư mục riêng", isOn: Binding(
                get: { enabled },
                set: { controller.screenshotHistoryEnabled = $0; reload() }))
            Text(enabled
                 ? "Giữ \(controller.screenshotHistoryDays) ngày, tối đa \(controller.screenshotHistoryMaxMB) MB (đang dùng \(ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file))). Bản chỉnh sửa riêng giữ ảnh gốc, kể cả vùng đã che. Tắt lịch sử sẽ xoá bản chỉnh sửa, giữ PNG đến hạn. Chỉnh giới hạn ở Cài đặt › Phím tắt."
                 : "Đang TẮT: không lưu bản gốc chỉnh sửa mới. Bật để giữ ảnh vừa sao chép/lưu/ghim và có thể sửa lại chú thích.")
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            if enabled {
                if recent.isEmpty {
                    Text("Chưa có ảnh nào.").font(.callout).foregroundStyle(.secondary)
                } else {
                    ForEach(recent, id: \.url) { item in
                        HStack(spacing: Theme.Spacing.md) {
                            Thumbnail(url: item.url)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(Self.dateFormat.string(from: item.entry.date)).font(.callout)
                                Text(ByteCountFormatter.string(fromByteCount: Int64(item.entry.bytes), countStyle: .file))
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button("Sửa tiếp") { controller.editScreenshotFile(item.url, fromHistory: true) }
                            Button("Mở PNG") { controller.openScreenshotFile(item.url) }
                            Button("Hiện trong Finder") { NSWorkspace.shared.activateFileViewerSelecting([item.url]) }
                        }
                    }
                }
                HStack {
                    Button("Mở thư mục") { controller.openScreenshotHistoryFolder() }
                    Spacer()
                }
            }
        }
        .cardBackground()
    }
}

private struct Thumbnail: View {
    let url: URL
    @State private var image: NSImage?

    var body: some View {
        Group {
            if let image { Image(nsImage: image).resizable().scaledToFill() } else { Color.secondary.opacity(0.15) }
        }
        .frame(width: 56, height: 40)
        .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 5, style: .continuous).strokeBorder(.secondary.opacity(0.3)))
        .accessibilityHidden(true)
        .task(id: url) {
            // Đọc bản thu nhỏ ở luồng nền: ảnh Retina cả màn hình có thể vài MB.
            image = await Task.detached(priority: .utility) { Self.load(url) }.value
        }
    }

    private nonisolated static func load(_ url: URL) -> NSImage? {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let opts: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: 160,
                                     kCGImageSourceCreateThumbnailWithTransform: true]
        guard let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary) else { return nil }
        return NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
    }
}
