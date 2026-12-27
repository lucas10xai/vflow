import AppKit
import AVFoundation
import Observation
import SwiftUI
import VFlowCore

@MainActor
@Observable
final class MeetingController {
    struct SummaryConsent: Identifiable {
        let id: String
        let remote: Bool

        var message: String {
            remote
                ? "Bản chép lời và nhãn người nói sẽ được gửi đến máy chủ LLM đang cấu hình để tạo bản tóm tắt."
                : "LLM cục bộ sẽ tạo bản tóm tắt trên máy này. Bản chép lời không được gửi ra ngoài."
        }
    }

    static let recordingNotice = "Hãy báo cho người tham gia trước khi ghi. Tính năng này lưu riêng âm thanh micro và tiếng máy vào ổ đĩa, kể cả khi đã tắt lưu âm thanh đọc chính tả. Bạn có thể xoá bản ghi âm sau khi chép lời."

    private unowned let app: AppController
    private(set) var isActive = false
    private(set) var isClosing = false
    private(set) var warnings: [String] = []
    private(set) var error: String?
    private(set) var records: [MeetingRecord] = []
    private(set) var detail: MeetingDetail?
    private(set) var busy = false
    private(set) var playingLine: Int?
    var selection: String? {
        didSet {
            if oldValue != selection {
                detail = nil
                stopPlayback()
                guard let id = selection else { return }
                Task { [weak self] in await self?.fetchDetail(id) }
            }
        }
    }
    var summaryConsent: SummaryConsent?

    @ObservationIgnored private var capture: MeetingCapture?
    @ObservationIgnored private var indicator: NSPanel?
    @ObservationIgnored private var polling: Task<Void, Never>?
    @ObservationIgnored private var finishing: Task<Void, Never>?
    @ObservationIgnored private var playback: AVAudioPlayer?
    @ObservationIgnored private var playbackTask: Task<Void, Never>?
    @ObservationIgnored private var refreshing = false
    @ObservationIgnored private var shutdown = false

    init(app: AppController) { self.app = app }

    /// URL/phím tắt chỉ đưa người dùng tới thao tác xác nhận; không tự bật nguồn ghi.
    func toggle() {
        if isActive { stop(); return }
        guard !isClosing else { return }
        let dialog = NSAlert()
        dialog.messageText = "Bắt đầu ghi cuộc họp?"
        dialog.informativeText = Self.recordingNotice
        dialog.addButton(withTitle: "Huỷ")
        dialog.addButton(withTitle: "Bắt đầu ghi")
        if dialog.runModal() == .alertSecondButtonReturn { begin() }
    }

    func requestStart() {
        guard !isActive, !isClosing else { return }
        if app.defaults.bool(forKey: "meetingRecordingNoticeAccepted") { begin() }
        else { toggle() }
    }

    private func begin() {
        guard !isActive, !isClosing, !shutdown else { return }
        guard app.phase == .idle else { showError("Hãy dừng đọc chính tả trước khi bắt đầu ghi cuộc họp."); return }
        guard !app.screenRecord.reservesMicrophone else {
            showError("Hãy dừng quay màn hình dùng micro trước khi bắt đầu ghi cuộc họp.")
            return
        }
        error = nil
        warnings.removeAll()
        stopPlayback()
        app.readAloud.stop()
        let id = UUID().uuidString.lowercased()
        do {
            let recorder = try MeetingCapture(id: id, home: app.vflowHome) { [weak self] warning in
                Task { @MainActor in
                    guard let self, self.capture?.id == id else { return }
                    self.addWarning(warning)
                }
            }
            capture = recorder
            isActive = true
            showIndicator()
            app.defaults.set(true, forKey: "meetingRecordingNoticeAccepted")
            recorder.start()
        } catch { showError("Không bắt đầu được bản ghi: \(error.localizedDescription)") }
    }

    func stop() {
        guard let recorder = capture, isActive else { return }
        let task = beginFinishing(recorder)
        Task { [weak self] in
            guard let self else { return }
            await task.value
            finishState(recorder)
            guard !shutdown else { return }
            if !recorder.hasMic { addWarning("Micro: không có âm thanh đã ghi.") }
            if !recorder.hasSystem { addWarning("Tiếng máy: không có âm thanh đã ghi.") }
            guard recorder.hasMic || recorder.hasSystem else {
                showError("Không có âm thanh để chép lời.")
                return
            }
            await process(recorder.id)
        }
    }

    /// Không bắt đầu xử lý engine khi app đang thoát; WAV đã đóng xuất hiện dưới dạng Chưa chép lời.
    func finishForShutdown() async {
        shutdown = true
        polling?.cancel()
        polling = nil
        stopPlayback()
        guard let recorder = capture else { return }
        _ = beginFinishing(recorder)
        await recorder.closeForShutdown()
        finishState(recorder)
    }

    func reload() {
        error = nil
        Task { [weak self] in await self?.refresh() }
    }

    func processSelected(_ confirmedID: String? = nil) {
        guard let id = selection, confirmedID == nil || confirmedID == id else { return }
        run { [self] in await process(id) }
    }

    func rename(title: String, speakers: [MeetingSpeaker]) {
        guard let id = selection else { return }
        run { [self] in
            let data = speakers.map { ["id": $0.id, "name": $0.name] }
            let (payload, status) = try await send { EngineAPI.meetingUpdateRequest(port: $0, token: $1, id: id, title: title, speakers: data) }
            let response = try MeetingResponse.decode(MeetingDetail.self, status: status, data: payload)
            update(response)
            await refresh()
        }
    }

    func requestSummary() {
        guard let id = selection else { return }
        run { [self] in
            let remote = try await summaryIsRemote()
            if selection == id { summaryConsent = SummaryConsent(id: id, remote: remote) }
        }
    }

    func summarize(_ consent: SummaryConsent) {
        guard selection == consent.id else { return }
        run { [self] in
            let remote = try await summaryIsRemote()
            guard remote == consent.remote else {
                summaryConsent = SummaryConsent(id: consent.id, remote: remote)
                return
            }
            let (payload, status) = try await send { EngineAPI.meetingSummaryRequest(port: $0, token: $1, id: consent.id) }
            let response = try MeetingResponse.decode(MeetingDetail.self, status: status, data: payload)
            update(response)
            await refresh()
        }
    }

    func delete(_ id: String, audioOnly: Bool) {
        guard selection == id else { return }
        stopPlayback()
        run { [self] in
            let (payload, status) = try await send { port, token in
                audioOnly ? EngineAPI.meetingDeleteAudioRequest(port: port, token: token, id: id)
                    : EngineAPI.meetingDeleteRequest(port: port, token: token, id: id)
            }
            try MeetingResponse.checked(status: status, data: payload, expected: 200)
            if !audioOnly, selection == id { selection = nil }
            await refresh()
        }
    }

    func pullDiarization(for id: String) {
        guard selection == id else { return }
        run { [self] in
            let (payload, status) = try await send { EngineAPI.meetingDiarizationPullRequest(port: $0, token: $1) }
            try MeetingResponse.checked(status: status, data: payload, expected: 200)
            await process(id)
        }
    }

    func play(_ cue: TranscriptCue, line: Int) {
        if playingLine == line { stopPlayback(); return }
        stopPlayback()
        guard let id = selection, MeetingResponse.validID(id), !isActive, !isClosing else { return }
        let name = cue.speaker == "mic" ? "mic.wav" : "system.wav"
        let file = URL(fileURLWithPath: app.vflowHome, isDirectory: true).appendingPathComponent("meetings", isDirectory: true)
            .appendingPathComponent(id, isDirectory: true).appendingPathComponent(name)
        do {
            let player = try AVAudioPlayer(contentsOf: file)
            let start = Double(cue.startMs) / 1000
            guard start >= 0, start < player.duration else { showError("Không có âm thanh ở mốc của dòng này."); return }
            player.currentTime = start
            guard player.play() else { showError("Không thể phát lại \(name)."); return }
            playback = player
            playingLine = line
            let remaining = player.duration - start
            playbackTask = Task { [weak self] in
                try? await Task.sleep(for: .seconds(remaining))
                if !Task.isCancelled { self?.stopPlayback() }
            }
        } catch { showError("Không phát lại được \(name): \(error.localizedDescription)") }
    }

    func stopPlayback() {
        playbackTask?.cancel()
        playbackTask = nil
        playback?.stop()
        playback = nil
        playingLine = nil
    }

    func showError(_ message: String) { error = message }

    private func summaryIsRemote() async throws -> Bool {
        let (payload, status) = try await send { EngineAPI.settingsGetRequest(port: $0, token: $1) }
        let settings = try EngineAPI.parseSettings(status: status, data: payload).get()
        if settings.llmProvider == .remote, !settings.cloudLlm {
            throw ClientError.engine(status: 403, code: "cloud_disabled",
                                     message: "LLM từ xa đang tắt. Hãy bật LLM từ xa hoặc chọn LLM cục bộ trước khi tóm tắt.")
        }
        return settings.llmProvider == .remote
    }

    private func run(_ operation: @escaping @MainActor () async throws -> Void) {
        guard !busy else { return }
        busy = true
        error = nil
        Task {
            defer { busy = false }
            do { try await operation() }
            catch { showError(FileTranscribeExport.errorText(error)) }
        }
    }

    private func process(_ id: String) async {
        do {
            let (data, status) = try await send {
                EngineAPI.meetingProcessRequest(port: $0, token: $1, id: id, model: app.selectedModelID,
                                                lang: app.cachedSettings.sttLanguage)
            }
            let response = try MeetingResponse.decode(MeetingDetail.self, status: status, data: data, expected: 202)
            selection = id
            update(response)
            startPolling()
            await refresh()
        } catch {
            showError(FileTranscribeExport.errorText(error))
            await refresh()
        }
    }

    private func update(_ response: MeetingDetail) {
        let record = response.record
        if let index = records.firstIndex(where: { $0.id == record.id }) { records[index] = record }
        else { records.insert(record, at: 0) }
        if selection == record.id { detail = response }
    }

    private func send(_ make: (Int, String) -> URLRequest) async throws -> (Data, Int) {
        let port = try app.resolvedPort().get()
        let token = try app.readToken().get()
        let (data, response) = try await app.session.data(for: make(port, token))
        return (data, (response as? HTTPURLResponse)?.statusCode ?? 0)
    }

    private func refresh() async {
        guard !refreshing, !shutdown else { return }
        refreshing = true
        defer { refreshing = false }
        do {
            let (data, status) = try await send { EngineAPI.meetingsRequest(port: $0, token: $1) }
            let list = try MeetingResponse.decode(MeetingCollection.self, status: status, data: data)
            records = list.meetings.filter { $0.id != capture?.id && MeetingResponse.validID($0.id) }
            if let selection {
                if records.contains(where: { $0.id == selection }) { await fetchDetail(selection) }
                else { self.selection = nil }
            }
            if records.contains(where: { $0.status == .processing }) { startPolling() }
        } catch {
            guard !Task.isCancelled else { return }
            showError(FileTranscribeExport.errorText(error))
        }
    }

    private func fetchDetail(_ id: String) async {
        guard !shutdown, MeetingResponse.validID(id), capture?.id != id else { return }
        do {
            let (payload, status) = try await send { EngineAPI.meetingRequest(port: $0, token: $1, id: id) }
            let response = try MeetingResponse.decode(MeetingDetail.self, status: status, data: payload)
            if selection == id { detail = response }
        } catch {
            if selection == id, !Task.isCancelled { showError(FileTranscribeExport.errorText(error)) }
        }
    }

    private func startPolling() {
        guard polling == nil, !shutdown else { return }
        polling = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard let self, !Task.isCancelled else { break }
                await self.refresh()
                if !self.records.contains(where: { $0.status == .processing }) { break }
            }
            self?.polling = nil
        }
    }

    private func beginFinishing(_ recorder: MeetingCapture) -> Task<Void, Never> {
        if let finishing { return finishing }
        isClosing = true
        isActive = false
        let task = Task { await recorder.close() }
        finishing = task
        return task
    }

    private func finishState(_ recorder: MeetingCapture) {
        guard capture === recorder else { return }
        capture = nil
        finishing = nil
        isClosing = false
        indicator?.orderOut(nil)
        indicator = nil
    }

    private func addWarning(_ warning: String) {
        if !warnings.contains(warning) { warnings.append(warning) }
    }

    private func showIndicator() {
        let panel = MeetingIndicatorPanel(contentRect: NSRect(x: 0, y: 0, width: 300, height: 50),
                                          styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.becomesKeyOnlyIfNeeded = true
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        panel.isFloatingPanel = true
        panel.hidesOnDeactivate = false
        panel.hasShadow = true
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.contentView = NSHostingView(rootView: MeetingIndicator(controller: self))
        if let bounds = NSScreen.main?.visibleFrame {
            panel.setFrameOrigin(NSPoint(x: bounds.maxX - 320, y: bounds.maxY - 65))
        }
        indicator = panel
        panel.orderFrontRegardless()
    }
}

private final class MeetingIndicatorPanel: NSPanel {
    override var canBecomeKey: Bool { true }
}

@MainActor
private struct MeetingIndicator: View {
    unowned let controller: MeetingController

    var body: some View {
        HStack {
            Label(controller.isClosing ? "Đang kết thúc ghi" : "Đang ghi cuộc họp", systemImage: "record.circle.fill")
                .foregroundStyle(.red)
            if !controller.warnings.isEmpty {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Theme.warningText)
                    .help(controller.warnings.joined(separator: "\n"))
                    .accessibilityLabel(controller.warnings.joined(separator: ". "))
            }
            Spacer()
            Button("Dừng ghi") { controller.stop() }.disabled(controller.isClosing)
        }
        .font(.callout.bold())
        .padding(10)
        .frame(width: 300, height: 50)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
    }
}
