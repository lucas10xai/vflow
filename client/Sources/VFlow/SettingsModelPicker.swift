import SwiftUI
import VFlowCore

/// Ô chọn model nhận dạng ngay trong Cài đặt › Giọng nói (không cần mở màn hình quản lý). Chỉ liệt kê model ĐÃ TẢI;
/// tải thêm/xoá/xem giấy phép vẫn ở "Quản lý model…". Chọn xong thì nạp thử ngay (lỗi hiện tại chỗ), rồi mới lưu lựa chọn.
struct ModelPickerSection: View {
    let controller: AppController
    /// Gọi sau khi đổi model thành công — Cài đặt đọc lại danh sách ngôn ngữ hợp lệ của model mới.
    let onChanged: () -> Void

    @State private var rows: [ModelPickerRow] = []
    @State private var choice: String?
    @State private var busy = false
    @State private var error: String?
    @State private var loaded = false

    private var selectable: [ModelPickerRow] { ModelPickerBuilder.selectable(rows) }
    private var current: ModelPickerRow? { rows.first { $0.id == choice } }

    var body: some View {
        Section("Model nhận dạng") {
            if !loaded {
                Text("Đang tải danh sách model…").foregroundStyle(.secondary)
            } else if selectable.isEmpty, choice == nil {
                if error == nil { Text("Chưa có model nào chọn được.").foregroundStyle(.secondary) }
            } else {
                Picker("Model", selection: Binding(get: { choice }, set: { change(to: $0) })) {
                    Text("Mặc định của engine").tag(String?.none)
                    ForEach(selectable) { row in
                        Text(Self.name(row)).tag(Optional(row.id))
                    }
                    if let choice, !selectable.contains(where: { $0.id == choice }) {
                        Text("Không khả dụng: \(choice)").tag(Optional(choice)).disabled(true)
                    }
                }
                .disabled(busy)
                if busy {
                    HStack(spacing: 6) { ProgressView().controlSize(.small); Text("Đang nạp model…").font(.footnote).foregroundStyle(.secondary) }
                }
                if let row = current, let c = row.catalog {
                    Text(c.tradeoffLine).font(.footnote).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    Text(c.measuredCaveat).font(.footnote).foregroundStyle(.tertiary).fixedSize(horizontal: false, vertical: true)
                } else if choice == nil {
                    Text("Dùng model mặc định trong cấu hình engine (`default_model`).").font(.footnote).foregroundStyle(.secondary)
                }
            }
            ForEach(rows.filter { $0.availability.runtimeUnsupported }) { row in
                Text("\(Self.name(row)): \(row.availability.statusText).")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            if let error {
                Text(error).font(.footnote).foregroundStyle(Color.red).fixedSize(horizontal: false, vertical: true)
                Button("Thử lại") { Task { await reload() } }
            }
            HStack {
                Button("Hiệu chỉnh theo giọng…") { controller.openCalibration() }
                Button("Quản lý model…") { controller.openModelManagement() }
            }
            Text("Hiệu chỉnh: đọc khoảng 30 câu để vflow chấm model nào hợp giọng bạn nhất.")
                .font(.footnote).foregroundStyle(.secondary)
        }
        .task { await reload() }
    }

    private static func name(_ row: ModelPickerRow) -> String {
        guard let t = row.catalog?.title else { return row.id }
        // Bỏ phần ngoặc kỹ thuật cho gọn: "Zipformer-30M-RNNT-6000h (sherpa-onnx, int8)" → "Zipformer-30M-RNNT-6000h".
        return t.split(separator: "(").first.map { $0.trimmingCharacters(in: .whitespaces) } ?? t
    }

    private func reload() async {
        switch await controller.fetchModels() {
        case .success(let models):
            rows = ModelPickerBuilder.rows(models: models, selectedID: controller.selectedModelID)
            choice = controller.selectedModelID
            error = nil
        case .failure(let failure):
            error = ErrorText.message(failure)
        }
        loaded = true
    }

    private func change(to id: String?) {
        guard id != choice, !busy else { return }
        error = nil
        guard let id else {
            controller.selectedModelID = nil
            choice = nil
            onChanged()
            return
        }
        guard selectable.contains(where: { $0.id == id }) else { return }
        busy = true
        Task {
            let result = await controller.activateModel(id)
            busy = false
            switch result {
            case .success:
                controller.selectedModelID = id
                choice = id
                await reload()
                onChanged()
            case .failure(let e):
                error = ErrorText.message(e) // giữ lựa chọn cũ
            }
        }
    }
}
