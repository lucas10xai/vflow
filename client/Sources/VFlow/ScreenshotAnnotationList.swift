import SwiftUI
import VFlowCore

/// Sửa chữ tại chỗ hoặc bỏ riêng một chú thích, không làm phẳng các lớp còn lại.
struct ScreenshotAnnotationList: View {
    @ObservedObject var model: ScreenshotModel
    @State private var editing: (index: Int, annotation: Annotation)?
    @State private var text = ""

    var body: some View {
        if let editing, model.annotations.indices.contains(editing.index), model.annotations[editing.index] == editing.annotation {
            VStack(alignment: .leading, spacing: 6) {
                TextField("Chữ trên ảnh", text: $text, axis: .vertical).lineLimit(2...5)
                HStack {
                    Button("Quay lại") { self.editing = nil }
                    Spacer()
                    Button("Cập nhật chữ") { replaceText(editing.index, original: editing.annotation.shape) }
                        .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || text.count > 32_000)
                }
            }
        } else if model.annotations.isEmpty {
            Text("Không còn chú thích nào. ⌘Z để hoàn tác.").font(.callout)
        } else {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 6) {
                    ForEach(model.annotations.indices.reversed(), id: \.self) { i in
                        let annotation = model.annotations[i]
                        HStack {
                            Text(verbatim: title(annotation.shape)).lineLimit(2)
                            Spacer()
                            if let value = editableText(annotation.shape) {
                                Button("Sửa chữ") { editing = (i, annotation); text = value }
                            }
                            Button(annotation.shape.privacyMask == nil ? "Xoá" : "Bỏ che") {
                                model.changeAnnotation(at: i, to: nil)
                            }
                        }
                    }
                }
            }
            .frame(maxHeight: 235)
        }
    }

    private func replaceText(_ index: Int, original: Annotation.Shape) {
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        switch original {
        case .text(_, let origin): model.changeAnnotation(at: index, to: .text(value, origin: origin))
        case .translatedText(_, let rect): model.changeAnnotation(at: index, to: .translatedText(value, rect: rect))
        default: break
        }
        editing = nil
    }

    private func editableText(_ shape: Annotation.Shape) -> String? {
        switch shape {
        case .text(let text, _), .translatedText(let text, _): text
        default: nil
        }
    }

    private func title(_ shape: Annotation.Shape) -> String {
        switch shape {
        case .rectangle: AnnotationTool.rectangle.title
        case .ellipse: AnnotationTool.ellipse.title
        case .arrow: AnnotationTool.arrow.title
        case .curvedArrow: AnnotationTool.curvedArrow.title
        case .pen: AnnotationTool.pen.title
        case .highlight: AnnotationTool.highlighter.title
        case .text(let text, _): text
        case .translatedText(let text, _): "Bản dịch: \(text)"
        case .step(let n, _): "Bước \(n)"
        case .mosaic: AnnotationTool.mosaic.title
        case .redact: AnnotationTool.redact.title
        case .spotlight: AnnotationTool.spotlight.title
        }
    }
}
