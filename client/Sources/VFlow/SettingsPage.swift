import SwiftUI
import VFlowCore

enum SettingsSubpage { case models, calibration }

/// Mục Cài đặt trong cửa sổ chính: hàng chọn 5 nhóm ở đầu trang, bên dưới là `Form` tự cuộn của nhóm đang chọn.
/// Trang con (chọn model, hiệu chỉnh giọng) thay chỗ toàn bộ nội dung đó, có nút quay lại.
struct SettingsPage: View {
    /// macOS giới hạn bề rộng thẻ của `Form` nhóm và đặt giữa; mọi thứ khác trong trang theo cùng cột đó.
    static let columnWidth: CGFloat = 704

    let model: StatusModel
    let controller: AppController
    @Binding var pane: SettingsCategory
    @Binding var subpage: SettingsSubpage?

    var body: some View {
        switch subpage {
        case .models: ModelManagementView(viewModel: controller.modelManagement) { subpage = nil }
        case .calibration: CalibrationView(controller: controller) { subpage = nil }
        case nil: settings
        }
    }

    private var settings: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.md) {
            Group {
                PageHeader(title: "Cài đặt")
                Picker("Nhóm cài đặt", selection: $pane) {
                    ForEach(SettingsCategory.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .controlSize(.large)
            }
            .frame(maxWidth: Self.columnWidth)
            .frame(maxWidth: .infinity)
            content
                .scrollContentBackground(.hidden)
                // `Form` nhóm tự chừa lề 20 pt hai bên; bù lại để thẻ thẳng mép với tiêu đề.
                .padding(.horizontal, -20)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    @ViewBuilder private var content: some View {
        switch pane {
        case .general: GeneralSettingsTab(model: model, controller: controller)
        case .voice: VoiceSettingsTab(model: model, controller: controller)
        case .apps: AppsSettingsTab(model: model, controller: controller)
        case .data: DataSettingsTab(model: model, controller: controller)
        case .advanced: AdvancedSettingsTab(model: model, controller: controller)
        }
    }
}
