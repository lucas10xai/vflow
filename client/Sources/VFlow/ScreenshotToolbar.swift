import SwiftUI
import VFlowCore

/// Thanh công cụ nổi dưới vùng chọn: hàng công cụ vẽ (+ hoàn tác/làm lại), hàng hành động (đọc chữ, gợi ý che, dịch ·
/// ghim, chụp cuộn, kéo ảnh ra · Huỷ/Lưu/Sao chép) và, khi đã chọn một công cụ, hàng tuỳ chọn (màu + độ dày).
/// Luôn nền tối như các lớp phủ khác của vflow.
struct ScreenshotToolbar: View {
    @ObservedObject var model: ScreenshotModel

    private static let panel = Color(white: 0.11).opacity(0.96)
    private static let hairline = Color.white.opacity(0.12)

    var body: some View {
        VStack(alignment: .trailing, spacing: 6) {
            if let label = model.busyLabel {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text(label).font(.system(size: 11.5, weight: .medium)).foregroundStyle(.white.opacity(0.85))
                }
                .padding(8)
                .background(card)
            }
            toolsRow
            actionsRow
            if let tool = model.tool, tool.usesColor || tool.usesWidth { optionsRow(tool) }
        }
        .environment(\.colorScheme, .dark)
        .fixedSize()
    }

    // MARK: hàng công cụ

    private var toolsRow: some View {
        HStack(spacing: 2) {
            ForEach(AnnotationTool.allCases, id: \.self) { t in
                iconButton(t.symbol, help: t.title, selected: model.tool == t) { model.toggle(t) }
            }
            separator
            if model.editingImage {
                iconButton("list.bullet.rectangle", help: "Sửa chữ hoặc xoá từng chú thích đã có", enabled: !model.annotations.isEmpty) {
                    model.onBeforeExport?()
                    model.showsBackdrop = false
                    model.card = ScreenshotResultCard(title: "Chú thích trên ảnh", text: "", note: nil, extra: .annotations)
                }
            }
            iconButton("arrow.uturn.backward", help: "Hoàn tác (⌘Z)", enabled: model.canUndo) { model.undo() }
            iconButton("arrow.uturn.forward", help: "Làm lại (⇧⌘Z)", enabled: model.canRedo) { model.redo() }
        }
        .padding(6)
        .background(card)
    }

    // MARK: hàng hành động

    private var actionsRow: some View {
        HStack(spacing: 2) {
            iconButton("text.viewfinder", help: "Sao chép chữ trong ảnh (đọc chữ trên máy, không gửi đi đâu)", enabled: !model.isBusy) { model.onOCR?() }
            iconButton("qrcode.viewfinder", help: "Đọc QR / mã vạch trên máy", enabled: !model.isBusy) { model.onCodes?() }
            iconButton("tablecells", help: "Đọc bảng trên máy để sao chép TSV hoặc Markdown", enabled: !model.isBusy) { model.onTable?() }
            iconButton("shield.lefthalf.filled", help: "Gợi ý che: tự tìm email, số điện thoại, số tài khoản/thẻ, mật khẩu rồi che kín", enabled: !model.isBusy) { model.onSuggestMask?() }
            iconButton("translate", help: model.translateHint ?? "Dịch đè lên ảnh (chỉ xử lý chữ chưa che, không gửi ảnh)",
                       enabled: !model.isBusy && model.translateHint == nil) { model.onTranslate?() }
            iconButton("rectangle.on.rectangle.angled", help: "Nền đẹp: màu, lề, bo góc, bóng và tỉ lệ", selected: model.backdrop != nil || model.showsBackdrop) {
                model.onBeforeExport?()
                model.dismissCard()
                model.showsBackdrop.toggle()
            }
            separator
            iconButton("pin", help: "Ghim ảnh lên màn hình (nhấp đúp ảnh ghim để đóng)", enabled: !model.isBusy) { model.onPin?() }
            if !model.editingImage {
                iconButton("arrow.up.and.down.square", help: "Chụp cuộn: tự cuộn vùng chọn rồi ghép thành một ảnh dài", enabled: !model.isBusy) { model.onScrollCapture?() }
            }
            dragHandle
            separator
            iconButton("xmark", help: "Huỷ (Esc)") { model.cancel() }
            iconButton("square.and.arrow.down", help: "Lưu ảnh… (⌘S)") { model.save() }
            Button { model.copy() } label: {
                Label("Sao chép", systemImage: "checkmark")
                    .font(.system(size: 12, weight: .semibold))
                    .padding(.horizontal, 10).frame(height: 28)
                    .foregroundStyle(.white)
                    .background(Capsule().fill(Color.accentColor))
            }
            .buttonStyle(.plain)
            .padding(.leading, 4)
            .help("Sao chép ảnh vào clipboard (Enter)")
            .accessibilityLabel("Sao chép ảnh")
        }
        .padding(6)
        .background(card)
    }

    /// Giữ chuột kéo biểu tượng này thả vào Zalo/Mail/Finder/trình duyệt để gửi ảnh ngay, khỏi dán hay lưu.
    private var dragHandle: some View {
        Image(systemName: "hand.draw")
            .font(.system(size: 13, weight: .medium))
            .frame(width: 30, height: 28)
            .foregroundStyle(Color.white.opacity(0.88))
            .contentShape(Rectangle())
            .onDrag {
                model.makeDragProvider()
            } preview: {
                if let img = model.makeDragPreview() {
                    Image(nsImage: img).resizable().aspectRatio(contentMode: .fit).frame(maxWidth: 180, maxHeight: 180)
                } else {
                    Image(systemName: "photo")
                }
            }
            .help("Kéo ảnh ra: giữ chuột rồi thả vào ứng dụng khác (Zalo, Mail, Finder, trình duyệt…)")
            .accessibilityLabel("Kéo ảnh ra ứng dụng khác")
    }

    // MARK: hàng tuỳ chọn

    private func optionsRow(_ tool: AnnotationTool) -> some View {
        HStack(spacing: 10) {
            if tool.usesColor {
                HStack(spacing: 6) { ForEach(ShotColor.allCases, id: \.self) { c in colorDot(c) } }
                if tool.usesWidth { separator }
            }
            if tool.usesWidth {
                HStack(spacing: 4) { ForEach(StrokeWidth.allCases, id: \.self) { w in widthDot(w, tool: tool) } }
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 7)
        .background(card)
    }

    // MARK: thành phần chung

    private var card: some View {
        RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Self.panel)
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Self.hairline, lineWidth: 0.5))
    }

    private var separator: some View {
        Rectangle().fill(Self.hairline).frame(width: 1, height: 18).padding(.horizontal, 4)
    }

    private func iconButton(_ symbol: String, help: String, selected: Bool = false, enabled: Bool = true,
                            action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 13, weight: .medium))
                .frame(width: 30, height: 28)
                .foregroundStyle(selected ? Color.white : Color.white.opacity(enabled ? 0.88 : 0.3))
                .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(selected ? Color.accentColor : Color.clear))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .help(help)
        .accessibilityLabel(help)
    }

    private func colorDot(_ c: ShotColor) -> some View {
        let on = model.color == c
        return Button { model.color = c } label: {
            Circle().fill(Color(.sRGB, red: c.rgb.r, green: c.rgb.g, blue: c.rgb.b))
                .frame(width: 16, height: 16)
                .overlay(Circle().strokeBorder(Color.white.opacity(c == .black ? 0.45 : 0.25), lineWidth: 0.5))
                .padding(3)
                .overlay(Circle().strokeBorder(on ? Color.white : Color.clear, lineWidth: 1.5))
        }
        .buttonStyle(.plain)
        .help(c.title)
        .accessibilityLabel("Màu \(c.title)")
    }

    private func widthDot(_ w: StrokeWidth, tool: AnnotationTool) -> some View {
        let on = model.strokeWidth == w
        let d: CGFloat = switch w { case .small: 6; case .medium: 10; case .large: 14 }
        let help: String = switch tool {
        case .text: "Cỡ chữ: \(w.title)"
        case .mosaic: "Cỡ ô: \(w.title) (ô càng lớn càng khó khôi phục)"
        case .highlighter: "Bề rộng bút dạ: \(w.title)"
        case .step: "Cỡ số: \(w.title)"
        default: "Nét \(w.title)"
        }
        return Button { model.strokeWidth = w } label: {
            Circle().fill(Color.white.opacity(on ? 1 : 0.55))
                .frame(width: d, height: d)
                .frame(width: 24, height: 24)
                .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(on ? Color.white.opacity(0.14) : Color.clear))
        }
        .buttonStyle(.plain)
        .help(help)
        .accessibilityLabel("Độ dày \(w.title)")
    }
}

/// Thẻ kết quả hiện giữa vùng chọn. Không tự mở liên kết hoặc sao chép kết quả QR/bảng.
struct ScreenshotResultCardView: View {
    @ObservedObject var model: ScreenshotModel
    let card: ScreenshotResultCard

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(card.title).font(.system(size: 13, weight: .semibold)).foregroundStyle(.white)
                Spacer()
                Button { model.dismissCard() } label: {
                    Image(systemName: "xmark").font(.system(size: 11, weight: .bold)).foregroundStyle(.white.opacity(0.7))
                        .frame(width: 22, height: 22).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Đóng")
                .accessibilityLabel("Đóng")
            }
            if case .codes(let payloads) = card.extra {
                if !payloads.isEmpty {
                    resultScroll {
                        VStack(alignment: .leading, spacing: 12) {
                            ForEach(payloads, id: \.self) { payload in
                                let link = ScreenshotCodeLink.webURL(for: payload)
                                VStack(alignment: .leading, spacing: 6) {
                                    Text(verbatim: link?.absoluteString ?? payload)
                                        .font(.system(size: 12, design: .monospaced))
                                        .textSelection(.enabled)
                                        .fixedSize(horizontal: false, vertical: true)
                                    HStack {
                                        Button("Sao chép") { copy(payload) }
                                        if let link {
                                            Button("Mở địa chỉ trên") {
                                                if !NSWorkspace.shared.open(link) { model.showToast("Không mở được địa chỉ") }
                                            }
                                        }
                                    }
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                            }
                        }
                    }
                }
                note
            } else if case .annotations = card.extra {
                ScreenshotAnnotationList(model: model)
            } else {
                resultScroll {
                    Text(verbatim: card.text)
                        .font(.system(size: 13))
                        .foregroundStyle(.white.opacity(0.92))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                ViewThatFits(in: .horizontal) {
                    HStack { note; Spacer(); copyButtons }
                    VStack(alignment: .leading, spacing: 6) { note; copyButtons }
                }
            }
        }
        .padding(14)
        .frame(width: 400)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color(white: 0.11).opacity(0.97))
                .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Color.white.opacity(0.12), lineWidth: 0.5))
        )
        .environment(\.colorScheme, .dark)
        .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder private func resultScroll<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        if OffscreenRender.enabled { content() } else { ScrollView(content: content).frame(maxHeight: 220) }
    }

    @ViewBuilder private var note: some View {
        if let note = card.note { Text(note).font(.system(size: 11)).foregroundStyle(.white.opacity(0.65)) }
    }

    @ViewBuilder private var copyButtons: some View {
        if case .table(let table) = card.extra {
            Button("Sao chép TSV") { copy(table.tsv) }
            Button("Sao chép Markdown") { copy(table.markdown) }
        } else {
            Button("Sao chép chữ") { copy(card.text) }
        }
    }

    private func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        let copied = NSPasteboard.general.setString(text, forType: .string)
        model.showToast(copied ? "Đã sao chép" : "Không sao chép được chữ")
    }
}
