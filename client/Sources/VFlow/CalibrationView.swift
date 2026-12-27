import Foundation
import SwiftUI
import VFlowCore

@MainActor
struct CalibrationView: View {
    @ObservedObject private var session: CalibrationSession
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var confirmClear = false
    let onBack: () -> Void

    init(controller: AppController, onBack: @escaping () -> Void) {
        _session = ObservedObject(wrappedValue: controller.calibrationSession)
        self.onBack = onBack
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.md) {
            Button(action: onBack) { Label("Cài đặt", systemImage: "chevron.left") }
                .controlSize(.large)
                .keyboardShortcut("[", modifiers: .command)
                .help("Quay lại Cài đặt (⌘[)")
            PageHeader(title: "Hiệu chỉnh theo giọng", subtitle: "Đọc mẫu để tìm model hợp với giọng của bạn.")
            ScrollView {
                VStack(alignment: .leading, spacing: Theme.Spacing.md) {
                    if let issue = session.issue {
                        VStack(alignment: .leading, spacing: Theme.Spacing.sm) {
                            Label(issue, systemImage: "exclamationmark.circle")
                            if session.canRetry { Button("Thử lại") { session.retry() }.disabled(session.busy) }
                        }
                        .cardBackground()
                    }
                    if let notice = session.notice {
                        Text(notice).font(.callout).cardBackground()
                    }
                    if let status = session.status {
                        if status.run.state == .running {
                            scoring(status.run)
                        } else if let result = status.result, !session.reading,
                                  status.run.state == .idle || status.run.state == .done {
                            results(result, installed: status.models)
                            footer(status, showingResults: true)
                        } else {
                            reading(status)
                            footer(status, showingResults: false)
                        }
                    } else if session.busy || session.issue == nil {
                        ProgressView("Đang tải câu mẫu…").cardBackground()
                    }
                }
                .padding(.bottom, Theme.Spacing.xl)
            }
        }
        .frame(maxWidth: SettingsPage.columnWidth)
        .frame(maxWidth: .infinity)
        .tint(.blue)
        .onAppear { session.open() }
        .onDisappear { session.close() }
        .task(id: session.shouldPoll) { await session.poll() }
        .alert("Xoá bản ghi hiệu chỉnh?", isPresented: $confirmClear) {
            Button("Xoá", role: .destructive) { session.request(.clear) }
            Button("Huỷ", role: .cancel) {}
        } message: {
            Text("Sẽ xoá \(sizeText(session.status?.bytes ?? 0)) bản ghi trên máy và kết quả chấm. Các mục đã thêm vào từ điển vẫn được giữ.")
        }
    }

    private func reading(_ status: CalibrationStatus) -> some View {
        let count = status.recordedCount
        let total = status.sentences.count
        let index = status.sentences.firstIndex(where: { $0.id == session.sentenceID })
        let ready = count >= CalibrationStatus.minimumClips
        let installed = status.models.contains(where: \.installed)
        return VStack(alignment: .leading, spacing: Theme.Spacing.md) {
            Text("1. Đọc câu").font(.headline).accessibilityAddTraits(.isHeader)
            if let index {
                sentence(status, index: index)
                ProgressView(value: Double(count), total: Double(total)) {
                    Text("Đã ghi \(count)/\(total) câu")
                }
                .accessibilityLabel("Tiến độ đọc câu")
                .accessibilityValue("\(count) trên \(total) câu")
            } else {
                Text("Chưa có câu mẫu.").foregroundStyle(.secondary)
                Button("Thử lại") { session.request(.load) }.disabled(session.busy || session.canRetry)
            }
            if status.run.state == .failed {
                Text("Chấm không thành công. Các bản ghi vẫn còn trên máy.")
            } else if status.run.state == .cancelled {
                Text("Đã huỷ chấm. Bạn vẫn có thể đọc thêm hoặc chấm lại.")
            } else if status.run.state == .done && status.result == nil {
                Text("Chấm đã xong nhưng chưa tải được kết quả.")
                Button("Thử tải kết quả") { session.request(.load) }.disabled(session.readingLocked)
            }
            if !ready {
                Text("Cần ít nhất \(CalibrationStatus.minimumClips) câu để chấm. Nên đọc hết để so sánh tốt hơn.")
                    .font(.callout).foregroundStyle(.secondary)
            } else if count < total {
                Text("Có thể chấm ngay. Đọc hết trước khi chấm sẽ giúp so sánh tốt hơn.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            if !installed {
                Text("Chưa có model đã tải. Tải một model trong Cài đặt rồi quay lại.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            HStack {
                Button(status.run.state == .failed ? "Thử lại" : "Chấm model") { session.request(.run) }
                    .disabled(!ready || !installed || session.readingLocked)
                    .accessibilityLabel(status.run.state == .failed ? "Thử chấm lại" : "Chấm model")
                if status.result != nil && (status.run.state == .done || status.run.state == .idle) {
                    Button("Xem kết quả") { session.setReading(false) }.disabled(session.readingLocked)
                }
            }
        }
        .cardBackground()
    }

    private func sentence(_ status: CalibrationStatus, index: Int) -> some View {
        let sentence = status.sentences[index]
        let nextIndex = index + 1
        let nextID = sentence.recorded && nextIndex < status.sentences.count
            ? status.sentences[nextIndex].id : status.nextUnread(after: sentence.id)?.id
        let recordTitle = session.isRecording ? "Xong câu này" : (sentence.recorded ? "Đọc lại" : "Bắt đầu đọc")
        return VStack(alignment: .leading, spacing: Theme.Spacing.md) {
            Text("Câu \(index + 1)/\(status.sentences.count)")
                .font(.subheadline.monospacedDigit()).foregroundStyle(.secondary)
                .accessibilityLabel("Câu \(index + 1) trên \(status.sentences.count)")
            Text(sentence.text)
                .font(.system(size: 25, weight: .semibold))
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: Theme.Spacing.sm) {
                Button(recordTitle) { session.toggleRecording() }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.space, modifiers: [])
                    .help("Nhấn phím cách để bắt đầu hoặc kết thúc câu")
                    .disabled(session.busy || session.requestingMic)
                if session.isRecording {
                    LevelMeter(level: session.level, animated: !reduceMotion, tint: .blue)
                    Text("Đang thu · tối đa \(CalibrationStatus.maximumClipSeconds) giây")
                        .font(.caption).foregroundStyle(.secondary)
                } else if session.busy || session.requestingMic {
                    ProgressView().controlSize(.small).accessibilityLabel("Đang xử lý")
                }
            }
            HStack(spacing: Theme.Spacing.sm) {
                Button("Câu trước") {
                    session.selectSentence(status.sentences[index - 1].id)
                }
                .disabled(index == 0)
                Button("Nghe lại") { session.request(.play(sentence.id)) }
                    .disabled(!sentence.recorded)
                Button(sentence.recorded ? "Câu sau" : "Bỏ qua") {
                    if let nextID { session.selectSentence(nextID) }
                }
                .disabled(nextID == nil)
                .accessibilityLabel(sentence.recorded ? "Sang câu sau" : "Bỏ qua câu này")
            }
            .disabled(session.readingLocked)
        }
    }

    private func scoring(_ run: CalibrationStatus.Run) -> some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.md) {
            Text("2. Đang chấm").font(.headline).accessibilityAddTraits(.isHeader)
            if let id = run.model { Text("Đang chấm với \(modelName(id))") }
            if run.total > 0 {
                ProgressView(value: Double(run.done), total: Double(run.total)) {
                    Text("Đã chấm \(run.done)/\(run.total) lượt đọc")
                }
                .accessibilityLabel("Tiến độ chấm")
                .accessibilityValue("\(run.done) trên \(run.total) lượt đọc")
            } else {
                ProgressView("Đang chuẩn bị model…")
            }
            Button("Huỷ chấm") { session.request(.cancel) }.disabled(session.busy)
        }
        .cardBackground()
    }

    private func results(_ result: CalibrationResult, installed: [CalibrationStatus.Model]) -> some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.md) {
            VStack(alignment: .leading, spacing: Theme.Spacing.md) {
                Text("3. Kết quả").font(.headline).accessibilityAddTraits(.isHeader)
                if let id = result.recommended {
                    Text("Đề xuất: \(modelName(id))").font(.title3.weight(.semibold))
                } else {
                    Text("Chưa có model được đề xuất.")
                }
                if !result.reason.isEmpty {
                    Text(result.reason).font(.callout).foregroundStyle(.secondary)
                }
                Text("Đã so sánh trên \(result.clips) câu đã đọc.").font(.caption).foregroundStyle(.secondary)
                resultTable(result.models, installed: installed)
                if session.busy { ProgressView("Đang xử lý…").controlSize(.small) }
            }
            .cardBackground()
            suggestions(result.suggestions)
        }
    }

    private func resultTable(_ models: [CalibrationResult.Model], installed: [CalibrationStatus.Model]) -> some View {
        Grid(alignment: .leading, horizontalSpacing: Theme.Spacing.sm, verticalSpacing: Theme.Spacing.sm) {
            GridRow {
                Text("Model")
                Text("Độ đúng")
                Text("Thuật ngữ")
                Text("Mỗi câu")
                Color.clear.frame(width: 0, height: 0).accessibilityHidden(true)
            }
            .font(.caption.weight(.semibold))
            .accessibilityHidden(true)
            Divider().gridCellUnsizedAxes(.horizontal)
            ForEach(models) { model in
                let title = modelName(model.id)
                let percent = model.wer.map { (1 - $0).formatted(.percent.precision(.fractionLength(0))) } ?? "—"
                let terms = termCount(model)
                let duration = model.sttMsMedian.map { "\(($0 / 1000).formatted(.number.precision(.fractionLength(0...3)))) giây" } ?? "—"
                GridRow {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(title).font(.callout)
                        if let error = model.error {
                            Text(error).font(.caption2).foregroundStyle(.secondary)
                        }
                    }
                    .fixedSize(horizontal: false, vertical: true)
                    Text(percent).accessibilityLabel("Độ đúng: \(percent)")
                    Text(terms).accessibilityLabel("Thuật ngữ bắt được: \(terms)")
                    Text(duration).accessibilityLabel("Thời gian mỗi câu: \(duration)")
                    modelAction(model, title: title, installed: installed)
                }
                .font(.caption.monospacedDigit())
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private func modelAction(_ model: CalibrationResult.Model, title: String,
                                          installed: [CalibrationStatus.Model]) -> some View {
        if session.activeModelID == model.id {
            Text("Đang dùng").foregroundStyle(.secondary)
        } else if model.wer == nil {
            Text("—").accessibilityLabel("Không có kết quả để chọn model")
        } else if installed.contains(where: { $0.id == model.id && $0.installed }) {
            Button("Dùng model này") { session.request(.activate(model.id)) }
                .disabled(session.busy)
                .accessibilityLabel("Dùng model \(title)")
        } else {
            Text("Chưa tải").foregroundStyle(.secondary)
        }
    }

    private func suggestions(_ suggestions: [CalibrationResult.Suggestion]) -> some View {
        let remaining = suggestions.filter { !session.appliedTerms.contains($0.term) }
        let selected = remaining.filter { session.selectedTerms.contains($0.term) }
        return VStack(alignment: .leading, spacing: Theme.Spacing.sm) {
            Text("Gợi ý từ điển").font(.headline).accessibilityAddTraits(.isHeader)
            if remaining.isEmpty {
                Text("Không còn gợi ý nào để thêm.").font(.callout).foregroundStyle(.secondary)
            } else {
                ForEach(remaining) { suggestion in
                    Toggle(isOn: Binding(
                        get: { session.selectedTerms.contains(suggestion.term) },
                        set: { session.selectTerm(suggestion.term, enabled: $0) }
                    )) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(suggestion.term).font(.callout.weight(.semibold))
                            Text("Cách nghe: \(suggestion.spoken.joined(separator: ", "))")
                                .font(.caption).foregroundStyle(.secondary)
                            if suggestion.risky {
                                Text("Từ này hay gặp khi nói thường.")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                    .toggleStyle(.checkbox)
                    .disabled(session.busy)
                }
                Button("Thêm vào từ điển") { session.request(.apply(selected)) }
                    .disabled(selected.isEmpty || session.busy)
            }
        }
        .cardBackground()
    }

    private func footer(_ status: CalibrationStatus, showingResults: Bool) -> some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.sm) {
            HStack(spacing: Theme.Spacing.sm) {
                if showingResults {
                    Button("Đọc thêm") { session.setReading(true) }
                    Button("Chấm lại") { session.request(.run) }
                        .disabled(status.recordedCount < CalibrationStatus.minimumClips || !status.models.contains(where: \.installed))
                }
                if status.bytes > 0 || status.result != nil {
                    let size = sizeText(status.bytes)
                    Button("Xoá bản ghi…", role: .destructive) { confirmClear = true }
                    Text(size).font(.caption).foregroundStyle(.secondary)
                        .accessibilityLabel("Dung lượng bản ghi: \(size)")
                }
            }
            .disabled(session.readingLocked)
            Label("Bản ghi chỉ nằm trên máy này. Bạn có thể xoá bất cứ lúc nào.", systemImage: "lock")
                .font(.footnote).foregroundStyle(.secondary)
        }
    }

    private func modelName(_ id: String) -> String { ModelCatalog.entry(for: id)?.title ?? id }

    private func sizeText(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    private func termCount(_ model: CalibrationResult.Model) -> String {
        guard let hit = model.termsHit, let expected = model.termsExpected, expected > 0 else { return "—" }
        return "\(hit)/\(expected)"
    }
}
