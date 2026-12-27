import AVFoundation
import Combine
import Foundation
import VFlowCore

extension AppController {
    func fetchCalibration() async -> Result<CalibrationStatus, ClientError> {
        await calibrationRequest(EngineAPI.calibrationStatusRequest, parse: EngineAPI.parseCalibrationStatus)
    }

    func uploadCalibrationClip(id: String, pcm: Data) async -> Result<CalibrationClipReceipt, ClientError> {
        await calibrationRequest({ EngineAPI.calibrationUploadRequest(port: $0, token: $1, id: id, pcm: pcm) },
                                 parse: EngineAPI.parseCalibrationUpload)
    }

    func fetchCalibrationClip(id: String) async -> Result<Data, ClientError> {
        await calibrationRequest({ EngineAPI.calibrationClipRequest(port: $0, token: $1, id: id) },
                                 parse: EngineAPI.parseCalibrationClip)
    }

    func runCalibration() async -> Result<CalibrationStatus, ClientError> {
        await calibrationRequest({ EngineAPI.calibrationRunRequest(port: $0, token: $1) },
                                 parse: EngineAPI.parseCalibrationStatus)
    }

    func cancelCalibration() async -> Result<CalibrationStatus, ClientError> {
        await calibrationRequest(EngineAPI.calibrationCancelRequest, parse: EngineAPI.parseCalibrationStatus)
    }

    func applyCalibrationSuggestions(_ suggestions: [CalibrationResult.Suggestion]) async -> Result<CalibrationApplyReceipt, ClientError> {
        await calibrationRequest({ EngineAPI.calibrationApplyRequest(port: $0, token: $1, suggestions: suggestions) },
                                 parse: EngineAPI.parseCalibrationApply)
    }

    func clearCalibration() async -> Result<Void, ClientError> {
        await calibrationRequest(EngineAPI.calibrationClearRequest, parse: EngineAPI.parseCalibrationCompletion)
    }

    private func calibrationRequest<T>(_ makeRequest: (Int, String) -> URLRequest,
                                       parse: (Int, Data) -> Result<T, ClientError>) async -> Result<T, ClientError> {
        do {
            let port = try resolvedPort().get()
            let token = try readToken().get()
            let (data, response) = try await session.data(for: makeRequest(port, token))
            return parse((response as? HTTPURLResponse)?.statusCode ?? 0, data)
        } catch let error as ClientError {
            return .failure(error)
        } catch let error as URLError where error.code == .cannotConnectToHost {
            return .failure(.engineNotRunning)
        } catch {
            return .failure(.network(error.localizedDescription))
        }
    }
}

/// Phiên giữ vị trí trong bộ câu khi trang đóng; không giữ đoạn ghi chưa tải lên sau khi rời trang.
@MainActor
final class CalibrationSession: ObservableObject {
    enum Action {
        case load, run, cancel, clear
        case play(String), upload(String, Data), refreshUploaded(String, tooQuiet: Bool)
        case apply([CalibrationResult.Suggestion]), activate(String)
    }

    unowned let controller: AppController
    @Published private(set) var status: CalibrationStatus?
    @Published private(set) var sentenceID: String?
    @Published private(set) var isRecording = false
    @Published private(set) var requestingMic = false
    @Published private(set) var level: Float = 0
    @Published private(set) var busy = false
    @Published private(set) var issue: String?
    @Published private(set) var notice: String?
    @Published private(set) var reading = false
    @Published private(set) var selectedTerms: Set<String> = []
    @Published private(set) var appliedTerms: Set<String> = []
    @Published private(set) var activeModelID: String?

    private var visible = false
    private var retryAction: Action?
    private let recorder = AudioRecorder()
    private var micPermissionTask: Task<Void, Never>?
    private var recordTimeout: Task<Void, Never>?
    private var player: AVAudioPlayer?

    init(controller: AppController) { self.controller = controller }

    var canRetry: Bool { retryAction != nil }
    var readingLocked: Bool { busy || isRecording || requestingMic }
    var shouldPoll: Bool { visible && status?.run.state == .running && issue == nil && !busy }

    func open() {
        visible = true
        activeModelID = controller.selectedModelID
        request(.load)
    }

    func close() {
        visible = false
        stopRecording()
        stopPlayback()
        setIssue(nil)
        notice = nil
    }

    func selectSentence(_ id: String) {
        guard !readingLocked else { return }
        stopPlayback()
        sentenceID = id
        setIssue(nil)
        notice = nil
    }

    func setReading(_ value: Bool) {
        stopPlayback()
        setIssue(nil)
        notice = nil
        reading = value
    }

    func selectTerm(_ term: String, enabled: Bool) {
        if enabled { selectedTerms.insert(term) } else { selectedTerms.remove(term) }
    }

    func retry() {
        if let retryAction { request(retryAction) }
    }

    func request(_ action: Action) {
        guard visible, !readingLocked else { return }
        guard controller.engineState.isReady else {
            setIssue("Bộ nhận dạng chưa sẵn sàng. Chờ khởi động rồi thử lại.", retry: action)
            return
        }
        stopPlayback()
        setIssue(nil)
        notice = nil
        busy = true
        Task {
            defer { busy = false }
            await perform(action)
        }
    }

    func poll() async {
        while shouldPoll && !Task.isCancelled {
            do { try await Task.sleep(for: .milliseconds(700)) } catch { return }
            guard shouldPoll else { return }
            let update = await controller.fetchCalibration()
            guard shouldPoll, !Task.isCancelled else { return }
            switch update {
            case .success(let next): accept(next)
            case .failure(let error): setIssue(message(error), retry: .load)
            }
        }
    }

    private func perform(_ action: Action) async {
        var retry = action
        do throws(ClientError) {
            switch action {
            case .load:
                accept(try await controller.fetchCalibration().get())
            case .upload(let id, let pcm):
                let clip = try await controller.uploadCalibrationClip(id: id, pcm: pcm).get()
                retry = .refreshUploaded(id, tooQuiet: clip.tooQuiet)
                try await refreshUploaded(id, tooQuiet: clip.tooQuiet)
            case .refreshUploaded(let id, let tooQuiet):
                try await refreshUploaded(id, tooQuiet: tooQuiet)
            case .play(let id):
                let audio = try await controller.fetchCalibrationClip(id: id).get()
                guard visible else { return }
                guard let playback = try? AVAudioPlayer(data: audio), playback.play() else {
                    setIssue("Không phát được bản ghi này. Hãy thử nghe hoặc đọc lại.", retry: .play(id))
                    return
                }
                player = playback
            case .run:
                accept(try await controller.runCalibration().get())
                reading = false
            case .cancel:
                accept(try await controller.cancelCalibration().get())
            case .apply(let suggestions):
                let receipt = try await controller.applyCalibrationSuggestions(suggestions).get()
                let terms = suggestions.map(\.term)
                appliedTerms.formUnion(terms)
                selectedTerms.subtract(terms)
                if visible {
                    notice = receipt.added == 0 ? "Không có cách nói mới để thêm." : "Đã thêm \(receipt.added) cách nói vào từ điển."
                }
            case .clear:
                try await controller.clearCalibration().get()
                retry = .load
                status = nil
                sentenceID = nil
                selectedTerms = []
                appliedTerms = []
                reading = true
                accept(try await controller.fetchCalibration().get())
                if visible { notice = "Đã xoá bản ghi hiệu chỉnh và kết quả." }
            case .activate(let id):
                try await controller.activateModel(id).get()
                controller.selectedModelID = id
                activeModelID = id
                if visible { notice = "Đã đổi model đang dùng." }
            }
        } catch {
            if case .run = action, case .engine(_, "busy", _) = error { retry = .load }
            if visible { setIssue(message(error), retry: retry) }
        }
    }

    private func accept(_ next: CalibrationStatus) {
        if status?.result != next.result {
            selectedTerms = next.result?.defaultSelectedTerms ?? []
            appliedTerms = []
        }
        status = next
        if next.run.state == .running { reading = false }
        if !next.sentences.contains(where: { $0.id == sentenceID }) {
            sentenceID = (next.nextUnread() ?? next.sentences.first)?.id
        }
    }

    private func refreshUploaded(_ id: String, tooQuiet: Bool) async throws(ClientError) {
        let next = try await controller.fetchCalibration().get()
        accept(next)
        if tooQuiet {
            if visible { notice = "Giọng thu quá nhỏ. Hãy đọc to hơn hoặc gần micro hơn rồi đọc lại." }
        } else if let nextSentence = next.nextUnread(after: id) {
            sentenceID = nextSentence.id
        }
    }

    private func setIssue(_ text: String?, retry: Action? = nil) {
        retryAction = retry
        issue = text
    }

    private func message(_ error: ClientError) -> String {
        switch error {
        case .engineNotRunning, .tokenMissing, .engineGaveUp:
            return "Bộ nhận dạng chưa sẵn sàng. Chờ khởi động rồi thử lại."
        case .network:
            return "Mất kết nối với bộ nhận dạng. Hãy thử lại."
        case .engine(let status, let code, _) where code == "busy" || status == 429:
            return "Bộ nhận dạng đang bận. Chờ một lát rồi thử lại."
        case .engine(let status, let code, _) where code == "too_long" || status == 413:
            return "Mỗi câu chỉ ghi tối đa \(CalibrationStatus.maximumClipSeconds) giây. Hãy đọc lại."
        case .engine(400, "bad_request", let detail) where !detail.isEmpty:
            return detail
        default:
            return ErrorText.message(error)
        }
    }

    func toggleRecording() {
        if isRecording { finishRecording(); return }
        guard visible, !readingLocked, sentenceID != nil, canBeginRecording() else { return }
        stopPlayback()
        setIssue(nil)
        notice = nil
        switch AudioRecorder.permission() {
        case .authorized: beginRecording()
        case .notDetermined:
            requestingMic = true
            micPermissionTask = Task {
                let granted = await AudioRecorder.requestPermission()
                guard !Task.isCancelled else { return }
                micPermissionTask = nil
                requestingMic = false
                guard visible else { return }
                if granted {
                    if canBeginRecording() { beginRecording() }
                } else {
                    setIssue(TeachErrorText.message(.micDenied))
                }
            }
        default: setIssue(TeachErrorText.message(.micDenied))
        }
    }

    private func canBeginRecording() -> Bool {
        guard controller.engineState.isReady else {
            setIssue("Bộ nhận dạng chưa sẵn sàng. Chờ khởi động rồi thử lại.", retry: .load)
            return false
        }
        guard !controller.machine.isRecording, !controller.isRecordingMeeting else {
            setIssue("Micro đang dùng để đọc chính tả hoặc ghi cuộc họp. Dừng lượt ghi đó rồi thử lại.")
            return false
        }
        return true
    }

    private func beginRecording() {
        recorder.onLevel = { [weak self] in self?.level = $0 }
        recorder.onInterrupted = { [weak self] reason in
            self?.stopRecording()
            self?.setIssue("Micro bị ngắt (\(reason)). Hãy đọc lại.")
        }
        isRecording = true
        recorder.start(deviceUID: controller.micDeviceUID)
        recordTimeout = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(CalibrationStatus.maximumClipSeconds)) } catch { return }
            self?.finishRecording()
        }
    }

    private func finishRecording() {
        guard isRecording, let sentenceID else { return }
        resetRecordingState()
        var pcm = recorder.stop()
        guard !pcm.isEmpty else {
            setIssue("Không thu được âm thanh. Kiểm tra micro rồi đọc lại.")
            return
        }
        let maxBytes = CalibrationStatus.maximumClipSeconds * 16_000 * MemoryLayout<Int16>.size
        if pcm.count > maxBytes { pcm.removeLast(pcm.count - maxBytes) }
        request(.upload(sentenceID, pcm))
    }

    /// Nhường micro cho đọc chính tả/cuộc họp trước khi luồng đó bắt đầu.
    func interruptRecording() {
        guard isRecording || requestingMic else { return }
        stopRecording()
        setIssue("Đã dừng hiệu chỉnh để nhường micro. Câu vừa đọc chưa được lưu.")
    }

    private func stopRecording() {
        micPermissionTask?.cancel()
        micPermissionTask = nil
        requestingMic = false
        if isRecording {
            resetRecordingState()
            recorder.cancel()
        }
    }

    private func resetRecordingState() {
        recordTimeout?.cancel()
        recordTimeout = nil
        recorder.onLevel = nil
        recorder.onInterrupted = nil
        isRecording = false
        level = 0
    }

    private func stopPlayback() {
        player?.stop()
        player = nil
    }
}
