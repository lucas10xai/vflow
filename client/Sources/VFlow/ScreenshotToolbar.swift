import SwiftUI
import VFlowCore

/// Thanh công cụ nổi dưới vùng chọn: hàng chính (công cụ vẽ · hoàn tác/làm lại · Huỷ/Lưu/Sao chép) và, khi đã
/// chọn một công cụ, hàng tuỳ chọn (màu + độ dày). Luôn nền tối như các lớp phủ khác của vflow.
struct ScreenshotToolbar: View {
    @ObservedObject var model: ScreenshotModel

    private static let panel = Color(white: 0.11).opacity(0.96)
    private static let hairline = Color.white.opacity(0.12)

    var body: some View {
        VStack(alignment: .trailing, spacing: 6) {
            mainRow
            if let tool = model.tool { optionsRow(tool) }
        }
        .environment(\.colorScheme, .dark)
        .fixedSize()
    }

    private var mainRow: some View {
        HStack(spacing: 2) {
            ForEach(AnnotationTool.allCases, id: \.self) { t in
                iconButton(t.symbol, help: t.title, selected: model.tool == t) { model.toggle(t) }
            }
            separator
            iconButton("arrow.uturn.backward", help: "Hoàn tác (⌘Z)", enabled: model.canUndo) { model.undo() }
            iconButton("arrow.uturn.forward", help: "Làm lại (⇧⌘Z)", enabled: model.canRedo) { model.redo() }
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
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Self.panel))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Self.hairline, lineWidth: 0.5))
    }

    private func optionsRow(_ tool: AnnotationTool) -> some View {
        HStack(spacing: 10) {
            if tool.usesColor {
                HStack(spacing: 6) {
                    ForEach(ShotColor.allCases, id: \.self) { c in colorDot(c) }
                }
                separator
            }
            HStack(spacing: 4) {
                ForEach(StrokeWidth.allCases, id: \.self) { w in widthDot(w, tool: tool) }
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 7)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Self.panel))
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
        return Button { model.strokeWidth = w } label: {
            Circle().fill(Color.white.opacity(on ? 1 : 0.55))
                .frame(width: d, height: d)
                .frame(width: 24, height: 24)
                .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(on ? Color.white.opacity(0.14) : Color.clear))
        }
        .buttonStyle(.plain)
        .help(tool == .text ? "Cỡ chữ: \(w.title)" : (tool == .mosaic ? "Cỡ ô: \(w.title)" : "Nét \(w.title)"))
        .accessibilityLabel("Độ dày \(w.title)")
    }
}
