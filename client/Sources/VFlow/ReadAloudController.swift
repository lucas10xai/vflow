import AppKit
import AVFoundation
import VFlowCore

@MainActor
final class ReadAloudController: NSObject, AVSpeechSynthesizerDelegate {
    private unowned let app: AppController
    private let synthesizer = AVSpeechSynthesizer()
    private let pasteboard = SystemPasteboard()
    private var request: UUID?
    private var captureInProgress = false
    private var utteranceID: ObjectIdentifier?

    var isActive: Bool { request != nil || utteranceID != nil }

    init(app: AppController) {
        self.app = app
        super.init()
        synthesizer.delegate = self
    }

    func toggle() {
        if isActive { stop(); return }
        guard !captureInProgress, canSpeak else { return }
        let id = UUID()
        request = id
        captureInProgress = true
        Task { [weak self] in
            guard let self else { return }
            // Không huỷ fallback ⌘C giữa chừng: SelectionCapture phải phục hồi clipboard trước.
            let selection = await SelectionCapture.capture(
                ax: { AXSelection.selectedText() }, pasteboard: pasteboard,
                sendCopy: { CopyKeystroke.send() }, now: { ProcessInfo.processInfo.systemUptime },
                sleep: { try? await Task.sleep(for: $0) })
            captureInProgress = false
            guard request == id else { return }
            request = nil
            guard canSpeak else { return }
            guard let text = selection?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else {
                app.setError("Chưa có đoạn văn bản đang chọn để đọc.", showOverlay: true)
                return
            }
            speak(text)
        }
    }

    func stop() {
        request = nil
        utteranceID = nil
        if synthesizer.isSpeaking { synthesizer.stopSpeaking(at: .immediate) }
    }

    private var canSpeak: Bool {
        app.phase == .idle && !app.meeting.isActive && !app.meeting.isClosing && !app.screenRecord.reservesMicrophone
    }

    private func speak(_ text: String) {
        let language = ReadAloudVoice.language(for: text, preferred: Locale.preferredLanguages.first ?? "vi-VN")
        let installed = AVSpeechSynthesisVoice.speechVoices()
        let candidate = ReadAloudVoice.best(language: language, candidates: installed.map {
            .init(id: $0.identifier, language: $0.language, quality: $0.quality.rawValue)
        })
        guard let candidate, let voice = installed.first(where: { $0.identifier == candidate.id }) else {
            let path = "Cài đặt hệ thống → Trợ năng → Nội dung được đọc → Giọng nói hệ thống → Quản lý giọng nói"
            let message = ReadAloudVoice.base(of: language) == "vi"
                ? "Chưa có giọng tiếng Việt. Tải giọng tiếng Việt tại \(path)."
                : "Chưa có giọng cho ngôn ngữ \(language). Tải giọng tại \(path)."
            app.setError(message, showOverlay: true)
            return
        }
        let utterance = AVSpeechUtterance(string: text)
        utterance.voice = voice
        utteranceID = ObjectIdentifier(utterance)
        synthesizer.speak(utterance)
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        finished(ObjectIdentifier(utterance))
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        finished(ObjectIdentifier(utterance))
    }

    nonisolated private func finished(_ id: ObjectIdentifier) {
        Task { @MainActor [weak self] in
            if self?.utteranceID == id { self?.utteranceID = nil }
        }
    }
}
