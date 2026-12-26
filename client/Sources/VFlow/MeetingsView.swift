import SwiftUI
import VFlowCore

@MainActor
struct MeetingsView: View {
    let app: AppController
    @State private var editing = false
    @State private var pendingChange: PendingChange?
    @State private var confirmDownload = false
    private var controller: MeetingController { app.meeting }

    private struct PendingChange {
        enum Action { case deleteAudio, deleteMeeting, reprocess }
        let action: Action
        let id: String
        let title: String

        var question: String {
            switch action {
            case .deleteAudio: "Xoá riêng âm thanh?"
            case .deleteMeeting: "Xoá cuộc họp?"
            case .reprocess: "Chép lại cuộc họp?"
            }
        }

        var warning: String {
            switch action {
            case .deleteAudio: "Xoá vĩnh viễn âm thanh của “\(title)”. Bản chép lời và tóm tắt được giữ lại."
            case .deleteMeeting: "Xoá vĩnh viễn “\(title)” cùng âm thanh, bản chép lời và tóm tắt."
            case .reprocess: "Bản chép lời, tên người nói và tóm tắt hiện có của “\(title)” sẽ bị thay thế."
            }
        }
    }

    var body: some View {
        @Bindable var controller = controller
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Cuộc họp").font(.title2.bold())
                Spacer()
                Button("Làm mới", systemImage: "arrow.clockwise") { controller.reload() }
                if controller.isActive {
                    Button("Dừng ghi", systemImage: "stop.circle") { controller.stop() }
                        .buttonStyle(.borderedProminent).tint(.red)
                } else {
                    Button("Bắt đầu ghi", systemImage: "record.circle") { controller.requestStart() }
                        .buttonStyle(.borderedProminent).disabled(controller.isClosing)
                }
            }
            Text(MeetingController.recordingNotice).font(.callout).foregroundStyle(.secondary)
            if controller.isActive || controller.isClosing {
                Label(controller.isClosing ? "Đang đóng tệp ghi âm…" : "Đang ghi cuộc họp", systemImage: "record.circle.fill")
                    .foregroundStyle(.red)
            }
            ForEach(controller.warnings, id: \.self) { warning in
                Label(warning, systemImage: "exclamationmark.triangle").font(.callout).foregroundStyle(.orange)
            }
            if let error = controller.error { Text(error).font(.callout).foregroundStyle(.red) }
            if controller.records.isEmpty {
                ContentUnavailableView("Chưa có cuộc họp", systemImage: "person.2", description: Text("Bấm Bắt đầu ghi để tạo bản ghi đầu tiên."))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                HSplitView {
                    List(controller.records, selection: $controller.selection) { record in
                        VStack(alignment: .leading, spacing: 4) {
                            Text(record.displayTitle).lineLimit(1).help(record.displayTitle)
                            Text(record.status.title).font(.caption).foregroundStyle(.secondary)
                            if record.status == .processing { ProgressView(value: record.progress) }
                        }
                        .tag(record.id)
                    }
                    .frame(minWidth: 155, idealWidth: 210)
                    if let detail = controller.detail {
                        transcript(detail).frame(minWidth: 290, maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    } else if controller.selection == nil {
                        ContentUnavailableView("Chọn một cuộc họp", systemImage: "text.alignleft")
                    } else if controller.error == nil {
                        ProgressView("Đang tải cuộc họp…").frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                }
            }
        }
        .padding(16)
        .onAppear { controller.reload() }
        .onDisappear { controller.stopPlayback() }
        .sheet(isPresented: $editing) {
            if let detail = controller.detail {
                MeetingEditor(detail: detail) { controller.rename(title: $0, speakers: $1) }
            }
        }
        .alert(item: $controller.summaryConsent) { consent in
            Alert(title: Text("Tóm tắt cuộc họp?"), message: Text(consent.message),
                  primaryButton: .default(Text("Tóm tắt")) { controller.summarize(consent) }, secondaryButton: .cancel(Text("Huỷ")))
        }
        .confirmationDialog(pendingChange?.question ?? "", isPresented: Binding(get: { pendingChange != nil }, set: {
            if !$0 { pendingChange = nil }
        }), titleVisibility: .visible, presenting: pendingChange) { change in
            switch change.action {
            case .deleteAudio: Button("Xoá âm thanh", role: .destructive) { controller.delete(change.id, audioOnly: true) }
            case .deleteMeeting: Button("Xoá cuộc họp", role: .destructive) { controller.delete(change.id, audioOnly: false) }
            case .reprocess: Button("Chép lại", role: .destructive) { controller.processSelected(change.id) }
            }
            Button("Huỷ", role: .cancel) {}
        } message: { change in Text(change.warning) }
    }

    private func transcript(_ detail: MeetingDetail) -> some View {
        let record = detail.record
        let processing = record.status == .processing
        let cues = detail.exportedCues()
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text(record.displayTitle).font(.headline).lineLimit(1).help(record.displayTitle)
                    if let duration = record.durationMs {
                        Text(TranscriptFormat.timestamp(duration)).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    }
                }
                Spacer()
                if controller.busy { ProgressView().controlSize(.small) }
                Menu("Thao tác") {
                    Button("Đổi tên cuộc họp hoặc người nói…") { editing = true }.disabled(processing)
                    if record.hasAudio, !processing {
                        if record.status == .done {
                            Button("Chép lại…") { pendingChange = PendingChange(action: .reprocess, id: record.id, title: record.displayTitle) }
                        } else {
                            Button("Chép lời") { controller.processSelected() }
                        }
                    }
                    if record.status == .done, !cues.isEmpty {
                        Button(detail.summary == nil ? "Tóm tắt…" : "Tóm tắt lại…") { controller.requestSummary() }
                    }
                    if !cues.isEmpty {
                        Button("Xuất Markdown…") { export(.md, detail: detail, cues: cues) }
                        Button("Xuất SRT…") { export(.srt, detail: detail, cues: cues) }
                    }
                    if record.hasAudio {
                        Button("Xoá riêng âm thanh…", role: .destructive) {
                            pendingChange = PendingChange(action: .deleteAudio, id: record.id, title: record.displayTitle)
                        }
                        .disabled(processing)
                    }
                    Button("Xoá cuộc họp…", role: .destructive) {
                        pendingChange = PendingChange(action: .deleteMeeting, id: record.id, title: record.displayTitle)
                    }
                    .disabled(processing)
                }
                .fixedSize().disabled(controller.busy)
            }
            if processing { ProgressView("Đang chép lời…", value: record.progress) }
            if let error = record.error { Text(error.message).foregroundStyle(.red) }
            if detail.diarization == .missingModel {
                Text("Chưa có model tách người nói; tiếng máy đang được gộp chung.").foregroundStyle(.secondary)
                if record.hasAudio, !processing {
                    Button("Tải model tách người nói…") { confirmDownload = true }
                        .disabled(controller.busy)
                        .confirmationDialog("Tải model tách người nói?", isPresented: $confirmDownload, titleVisibility: .visible) {
                            Button("Tải và chép lại") { controller.pullDiarization(for: record.id) }
                            Button("Huỷ", role: .cancel) {}
                        } message: {
                            Text("Tệp model được tải về máy. Chép lại sẽ thay thế bản chép lời, tên người nói và tóm tắt hiện có. Tải model không gửi bản ghi đi.")
                        }
                }
            } else if detail.diarization == .failed {
                Text("Không tách được người nói trong tiếng máy; lời chép vẫn xem được.").foregroundStyle(.orange)
            }
            if record.status == .recorded {
                Button("Chép lời cuộc họp") { controller.processSelected() }.disabled(controller.busy || !record.hasAudio)
            } else if record.status == .done, cues.isEmpty {
                Text("Không nhận ra lời nói trong bản ghi.").foregroundStyle(.secondary)
            }
            List {
                if let summary = detail.summary {
                    Section("Tóm tắt") {
                        Text(summary.overview).textSelection(.enabled)
                        if !summary.decisions.isEmpty { summaryList("Quyết định", entries: summary.decisions) }
                        if !summary.actions.isEmpty { summaryList("Việc cần làm", entries: summary.actions) }
                    }
                }
                if !cues.isEmpty {
                    Section("Bản chép lời") {
                        ForEach(cues.indices, id: \.self) { index in
                            cueRow(cues[index], detail: detail, at: index)
                        }
                    }
                }
            }
        }
        .padding(.leading, 8)
    }

    private func cueRow(_ cue: TranscriptCue, detail: MeetingDetail, at index: Int) -> some View {
        HStack(alignment: .top) {
            if detail.record.hasAudio {
                Button {
                    controller.play(detail.segments[index], line: index)
                } label: { Image(systemName: controller.playingLine == index ? "stop.circle" : "play.circle") }
                    .buttonStyle(.borderless)
                    .help(controller.playingLine == index ? "Dừng phát" : "Phát từ dòng này")
                    .accessibilityLabel(controller.playingLine == index ? "Dừng phát" : "Phát từ dòng này")
                    .disabled(controller.isActive || controller.isClosing)
            }
            VStack(alignment: .leading, spacing: 5) {
                HStack {
                    if let speaker = cue.speaker { Text(speaker).bold() }
                    Text(TranscriptFormat.timestamp(cue.startMs)).monospacedDigit()
                }
                .font(.caption).foregroundStyle(.secondary)
                Text(cue.text).textSelection(.enabled)
            }
        }
    }

    private func summaryList(_ title: String, entries: [String]) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).bold()
            ForEach(entries.indices, id: \.self) { index in Text("• \(entries[index])").textSelection(.enabled) }
        }
    }

    private func export(_ format: TranscriptFormat, detail: MeetingDetail, cues: [TranscriptCue]) {
        let title = detail.record.displayTitle
        var content = format.render(cues, title: title)
        if format == .md, let summary = detail.summary {
            content += "\n## Tóm tắt\n\n\(summary.overview)\n"
            if !summary.decisions.isEmpty { content += "\n### Quyết định\n\n" + summary.decisions.map { "- \($0)\n" }.joined() }
            if !summary.actions.isEmpty { content += "\n### Việc cần làm\n\n" + summary.actions.map { "- \($0)\n" }.joined() }
        }
        let name = title.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
        FileTranscribeExport.save(format, name: name, content: content) { controller.showError($0) }
    }
}

@MainActor
private struct MeetingEditor: View {
    @Environment(\.dismiss) private var dismiss
    @State private var title: String
    @State private var speakers: [MeetingSpeaker]
    let save: (String, [MeetingSpeaker]) -> Void

    init(detail: MeetingDetail, save: @escaping (String, [MeetingSpeaker]) -> Void) {
        _title = State(initialValue: detail.record.title ?? "")
        _speakers = State(initialValue: detail.speakers)
        self.save = save
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Đổi tên cuộc họp và người nói").font(.headline)
            TextField("Tên cuộc họp", text: $title)
            if !speakers.isEmpty {
                ScrollView {
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach($speakers) { $speaker in TextField("Tên người nói", text: $speaker.name) }
                    }
                }.frame(maxHeight: 200)
            }
            HStack {
                Spacer()
                Button("Huỷ") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Lưu") {
                    save(title.trimmingCharacters(in: .whitespacesAndNewlines), speakers.map { speaker in
                        var trimmed = speaker
                        trimmed.name = speaker.name.trimmingCharacters(in: .whitespacesAndNewlines)
                        return trimmed
                    })
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(speakers.contains { $0.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty })
            }
        }
        .padding(24).frame(width: 390)
    }
}
