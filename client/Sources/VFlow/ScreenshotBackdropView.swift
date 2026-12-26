import SwiftUI
import VFlowCore

struct ScreenshotBackdropView: View {
    @ObservedObject var model: ScreenshotModel
    @State private var draft: ScreenshotBackdrop

    init(model: ScreenshotModel) {
        self.model = model
        _draft = State(initialValue: model.backdrop ?? ScreenshotBackdrop())
    }

    var body: some View {
        let preview = model.renderResult(previewLimit: 500, previewBackdrop: draft)
        VStack(alignment: .leading, spacing: 10) {
            Text("Nền đẹp").font(.headline)
            Group {
                if let preview {
                    Image(decorative: preview, scale: 1).resizable().scaledToFit().accessibilityLabel("Xem trước ảnh có nền")
                } else {
                    Text("Khung quá lớn ở tỉ lệ này. Chọn tỉ lệ hoặc lề nhỏ hơn.")
                        .font(.callout).foregroundStyle(.secondary)
                }
            }
            .frame(width: 356, height: 148)
            HStack {
                Picker("Màu nền", selection: $draft.fill) {
                    ForEach(ScreenshotBackdrop.Fill.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                Picker("Tỉ lệ", selection: $draft.aspect) {
                    ForEach(ScreenshotBackdrop.Aspect.allCases, id: \.self) { Text($0.title).tag($0) }
                }
            }
            HStack {
                Picker("Lề", selection: $draft.margin) {
                    ForEach([0, 16, 36, 64, 96, 128], id: \.self) { Text("\($0) pt").tag($0) }
                }
                Picker("Bo góc", selection: $draft.corner) {
                    ForEach([0, 8, 14, 24, 40, 64], id: \.self) { Text("\($0) pt").tag($0) }
                }
                Toggle("Bóng", isOn: $draft.shadow)
            }
            Text("Thêm khung, giữ nguyên số pixel của ảnh.").font(.caption).foregroundStyle(.secondary)
            HStack {
                if model.backdrop != nil {
                    Button("Bỏ nền") { model.backdrop = nil; model.showsBackdrop = false }
                }
                Spacer()
                Button("Huỷ") { model.showsBackdrop = false }
                Button("Áp dụng") { model.backdrop = draft; model.showsBackdrop = false }
                    .buttonStyle(.borderedProminent)
                    .disabled(preview == nil)
            }
        }
        .padding(14)
        .frame(width: 384)
        .background(Color(white: 0.11), in: RoundedRectangle(cornerRadius: 14))
        .environment(\.colorScheme, .dark)
    }
}
