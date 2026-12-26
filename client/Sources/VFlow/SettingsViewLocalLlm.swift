import SwiftUI
import VFlowCore

extension AppController {
    var selectedLocalLlmInstalled: Bool? {
        localLlmStatus.map { status in
            status.models.contains { $0.installed && (cachedSettings.localLlmModel == nil || $0.id == cachedSettings.localLlmModel) }
        }
    }

    func requestLocalLlmStatus(_ make: (Int, String) -> URLRequest) async throws -> LocalLlmStatus {
        let request = try make(resolvedPort().get(), readToken().get())
        let (data, response) = try await session.data(for: request)
        return try EngineAPI.parseLocalLlm(status: (response as? HTTPURLResponse)?.statusCode ?? 0, data: data).get()
    }

    func setLocalLlmStatus(_ status: LocalLlmStatus?) {
        let previous = selectedLocalLlmInstalled
        localLlmStatus = status
        if previous != selectedLocalLlmInstalled {
            NotificationCenter.default.post(name: .vflowSettingsChanged, object: self)
        }
    }

    func refreshLocalLlmAvailability() async {
        do {
            let value = try await requestLocalLlmStatus { port, token in EngineAPI.localLlmRequest(port: port, token: token) }
            if !Task.isCancelled { setLocalLlmStatus(value) }
        } catch {
            if !Task.isCancelled { setLocalLlmStatus(nil) }
        }
    }
}

struct SettingsLocalLlmSection: View {
    let controller: AppController
    let settings: AppSettings
    let save: @MainActor (SettingsPatch) async -> Bool

    @State private var status: LocalLlmStatus?
    @State private var operation: String?
    @State private var selecting = false
    @State private var error: String?
    @State private var downloading: LocalLlmModel?
    @State private var removing: LocalLlmModel?

    private var polling: Bool { operation != nil || status?.pullingModel != nil }

    var body: some View {
        Group {
            Section("Xử lý văn bản bằng LLM") {
                Picker("Nơi xử lý", selection: Binding(get: { settings.llmProvider }, set: { provider in
                    selecting = true
                    Task { _ = await save(.init(llmProvider: provider)); selecting = false }
                })) {
                    Text("Máy chủ đã cấu hình").tag(LlmProvider.remote)
                    Text("Trong máy").tag(LlmProvider.local)
                }
                .disabled(selecting)
                Text("Trong máy: chữ không rời máy; dùng được dù tắt đám mây. Lần tải model và runtime cần Internet. Khi thiếu model, các chế độ dùng LLM không thể cho kết quả đầy đủ.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            Section("Model LLM trong máy") {
                if let status {
                    modelList(status)
                } else if error == nil {
                    ProgressView("Đang đọc danh sách model…").controlSize(.small)
                }
                if let error {
                    Text(error).foregroundStyle(Color.red).font(.footnote)
                    Button("Tải lại danh sách") { Task { await refresh() } }.disabled(operation != nil)
                }
            }
        }
        .task { await refresh() }
        .task(id: polling) {
            guard polling else { return }
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(1)) } catch { return }
                guard await refresh(reportError: false) else { return }
            }
        }
        .confirmationDialog("Tải model và runtime?", isPresented: binding(for: $downloading), titleVisibility: .visible, presenting: downloading) { model in
            Button("Chấp nhận giấy phép và tải") { Task { await changeModel(model.id, remove: false) } }
        } message: { model in
            Text("\(model.title) · \(model.license) · \(size(model.sizeBytes)). Tải trọng số và runtime từ Internet; lần tải này không gửi nội dung đọc chính tả.")
        }
        .confirmationDialog("Xoá model khỏi máy?", isPresented: binding(for: $removing), titleVisibility: .visible, presenting: removing) { model in
            Button("Xoá \(model.title)", role: .destructive) { Task { await changeModel(model.id, remove: true) } }
        } message: { _ in Text("Bạn có thể tải lại sau. Không xoá từ điển hay lịch sử.") }
    }

    @ViewBuilder private func modelList(_ status: LocalLlmStatus) -> some View {
        let installed = status.models.filter(\.installed)
        let missingSelection = settings.localLlmModel.flatMap { id in installed.contains { $0.id == id } ? nil : id }
        Picker("Model dùng khi xử lý trong máy", selection: Binding(get: { settings.localLlmModel }, set: { id in
            selecting = true
            Task { _ = await save(.init(localLlmModel: .some(id))); selecting = false }
        })) {
            Text("Tự chọn model đã tải").tag(String?.none)
            ForEach(installed) { Text($0.title).tag(Optional($0.id)) }
            if let missingSelection { Text("Chưa cài: \(missingSelection)").tag(Optional(missingSelection)).disabled(true) }
        }
        .disabled(selecting || operation != nil)
        Text(status.runtimeInstalled ? "Đã cài runtime llama.cpp." : "Chưa cài runtime llama.cpp.")
            .font(.footnote).foregroundStyle(.secondary)
        if let activeID = status.runningModel {
            LabeledContent("Đang nạp", value: status.models.first { $0.id == activeID }?.title ?? activeID)
        }
        ForEach(status.models) { model in
            VStack(alignment: .leading, spacing: Theme.Spacing.xs) {
                HStack {
                    Text(model.title).font(.subheadline.bold())
                    Spacer()
                    if model.installed {
                        Button("Xoá…", role: .destructive) { removing = model }
                            .disabled(polling || settings.localLlmModel == model.id)
                            .help(settings.localLlmModel == model.id ? "Chọn model khác hoặc Tự chọn trước khi xoá" : "Xoá model khỏi máy")
                    } else {
                        Button("Tải…") { downloading = model }.disabled(polling)
                    }
                }
                Text("\(model.license) · \(size(model.sizeBytes)) · RAM ước tính \(size(model.estimatedRamBytes))")
                    .font(.footnote).foregroundStyle(.secondary)
                if status.pullingModel == model.id || (operation == model.id && !model.installed) {
                    if let progress = status.pullProgress, status.pullingModel == model.id,
                       progress.total > 0, (0...progress.total).contains(progress.done) {
                        ProgressView(value: Double(progress.done), total: Double(progress.total)) {
                            Text("Đang tải: \(size(progress.done)) / \(size(progress.total))")
                        }
                    } else {
                        ProgressView("Đang tải hoặc xác minh…").controlSize(.small)
                    }
                } else if operation == model.id {
                    ProgressView("Đang xoá…").controlSize(.small)
                }
            }
        }
    }

    private func size(_ bytes: Int64) -> String { ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file) }

    private func binding(for model: Binding<LocalLlmModel?>) -> Binding<Bool> {
        Binding(get: { model.wrappedValue != nil }, set: { if !$0 { model.wrappedValue = nil } })
    }

    @discardableResult private func refresh(reportError: Bool = true) async -> Bool {
        do {
            let state = try await controller.requestLocalLlmStatus { port, token in EngineAPI.localLlmRequest(port: port, token: token) }
            guard !Task.isCancelled else { return false }
            status = state
            controller.setLocalLlmStatus(state)
            if reportError { error = nil }
            return true
        } catch {
            if reportError && !Task.isCancelled { show(error) }
            return false
        }
    }

    private func changeModel(_ id: String, remove: Bool) async {
        guard !polling else { return }
        operation = id; error = nil
        defer { operation = nil }
        do {
            let state = try await controller.requestLocalLlmStatus { port, token in
                remove ? EngineAPI.localLlmRemoveRequest(port: port, token: token, id: id)
                    : EngineAPI.localLlmPullRequest(port: port, token: token, id: id)
            }
            status = state
            controller.setLocalLlmStatus(state)
        } catch {
            show(error)
            await refresh(reportError: false)
        }
    }

    private func show(_ error: any Error) {
        self.error = (error as? ClientError).map(ErrorText.message) ?? error.localizedDescription
    }
}

struct SettingsHookSection: View {
    let settings: AppSettings
    let save: @MainActor (SettingsPatch) async -> Bool
    @State private var confirm = false
    @State private var saving = false

    var body: some View {
        Section("Script hook (nâng cao)") {
            Toggle("Chạy script sau khi nhận dạng", isOn: Binding(get: { settings.hookEnabled }, set: { enabled in
                if enabled { confirm = true } else { apply(false) }
            }))
            .disabled(saving)
            Label("Chạy tệp thực thi hooks/transcription trong thư mục dữ liệu. Script nhận chữ qua stdin và chạy với quyền của bạn; có thể đọc, sửa, xoá tệp hoặc gửi dữ liệu qua mạng. Chỉ bật nếu bạn tin cậy mã trong tệp đó.", systemImage: "exclamationmark.triangle")
                .font(.footnote).foregroundStyle(Theme.warningText)
        }
        .confirmationDialog("Cho phép thực thi script hook?", isPresented: $confirm, titleVisibility: .visible) {
            Button("Bật chạy script", role: .destructive) { apply(true) }
        } message: {
            Text("Script chạy mỗi lần nhận dạng, kể cả nhận dạng lại từ Lịch sử. Bạn chịu trách nhiệm với mã trong hooks/transcription.")
        }
    }

    private func apply(_ value: Bool) {
        saving = true
        Task { _ = await save(.init(hookEnabled: value)); saving = false }
    }
}
