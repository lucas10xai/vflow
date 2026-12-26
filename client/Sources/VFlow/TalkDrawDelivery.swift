import AppKit
import VFlowCore

enum TalkDrawRecognition {
    private struct Untimed: Decodable {
        struct Part: Decodable {
            let text: String
            let startMs: Int?
            let endMs: Int?

            enum CodingKeys: String, CodingKey {
                case text, startMs = "start_ms", endMs = "end_ms"
            }
        }
        let segments: [Part]?
        let text: String?
    }

    static func recognize(session: URLSession, port: Int, token: String, pcm: Data, offsetMs: Int,
                          model: String?) async throws -> [TalkDrawSpeech] {
        let request = EngineAPI.segmentsRequest(port: port, token: token, audio: pcm, offsetMs: offsetMs, model: model)
        let (data, response) = try await session.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        switch EngineAPI.parseSegments(status: status, data: data) {
        case .success(let result):
            return result.segments.map {
                let time = $0.startMs >= offsetMs && $0.endMs > $0.startMs ? $0.startMs...$0.endMs : nil
                return TalkDrawSpeech(text: $0.text, time: time)
            }
        case .failure(let error):
            // Khi nhận được lời nhưng thiếu mốc, giữ nội dung và đánh dấu ghép theo thứ tự.
            // Lỗi HTTP không phải là bản nhận dạng không mốc.
            if status == 200, let result = try? JSONDecoder().decode(Untimed.self, from: data) {
                if let segments = result.segments {
                    return segments.map { part in
                        if let start = part.startMs, let end = part.endMs, start >= offsetMs && end > start {
                            return TalkDrawSpeech(text: part.text, time: start...end)
                        }
                        return TalkDrawSpeech(text: part.text)
                    }
                }
                if let text = result.text { return [TalkDrawSpeech(text: text)] }
            }
            throw ScreenRecordIssue.message(ErrorText.message(error))
        }
    }
}

@MainActor
enum TalkDrawPaste {
    enum Result {
        case sent
        case failed(String)
    }

    static func send(text: String, png: Data, pid: pid_t) async -> Result {
        for _ in 0..<12 {
            if NSWorkspace.shared.frontmostApplication?.processIdentifier == pid { break }
            do { try await Task.sleep(for: .milliseconds(50)) } catch { return .failed("Đã hủy dán.") }
        }
        guard isTarget(pid) else { return .failed("Không đưa được ứng dụng trước đó lên trước; chưa dán gì.") }
        let pb = NSPasteboard.general
        let store = SystemPasteboard()
        let old = store.snapshot()
        var ownCount: Int?
        defer { if pb.changeCount == ownCount { store.restore(old) } }
        if !text.isEmpty {
            ownCount = store.writeText(text, markerTypes: [])
            guard postPaste(to: pid) else { return .failed("Không gửi được lệnh dán chữ.") }
            do { try await Task.sleep(for: .milliseconds(300)) } catch { return .failed("Đã gửi lệnh dán chữ; chưa gửi ảnh.") }
            guard isTarget(pid), pb.changeCount == ownCount else {
                return .failed("Đã gửi lệnh dán chữ; chưa gửi ảnh vì ứng dụng hoặc bảng nhớ tạm đã đổi.")
            }
        }
        let item = NSPasteboardItem()
        guard item.setData(png, forType: .png) else { return .failed("Không tạo được ảnh để dán.") }
        pb.clearContents()
        let written = pb.writeObjects([item])
        ownCount = pb.changeCount
        guard written, postPaste(to: pid) else { return .failed("Không gửi được lệnh dán ảnh. Lệnh dán chữ có thể đã được gửi.") }
        try? await Task.sleep(for: .milliseconds(300))
        return .sent
    }

    private static func isTarget(_ pid: pid_t) -> Bool {
        !Task.isCancelled && NSWorkspace.shared.frontmostApplication?.processIdentifier == pid
    }

    private static func postPaste(to pid: pid_t) -> Bool {
        guard isTarget(pid), PasteKeystroke.allowed(),
              let down = CGEvent(keyboardEventSource: nil, virtualKey: 9, keyDown: true),
              let up = CGEvent(keyboardEventSource: nil, virtualKey: 9, keyDown: false) else { return false }
        down.flags = .maskCommand
        up.flags = .maskCommand
        down.postToPid(pid)
        up.postToPid(pid)
        return true
    }
}
