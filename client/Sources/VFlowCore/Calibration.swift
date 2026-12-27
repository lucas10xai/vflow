import Foundation

public struct CalibrationStatus: Decodable, Equatable, Sendable {
    public struct Sentence: Decodable, Equatable, Sendable, Identifiable {
        public let id: String
        public let text: String
        public let kind: String
        public let recorded: Bool
    }

    public struct Model: Decodable, Equatable, Sendable, Identifiable {
        public let id: String
        public let installed: Bool
    }

    public struct Run: Decodable, Equatable, Sendable {
        public enum State: String, Decodable, Equatable, Sendable {
            case idle, running, done, failed, cancelled
        }

        public let state: State
        public let model: String?
        public let done: Int
        public let total: Int
        public let error: String?
    }

    public static let minimumClips = 10
    public static let maximumClipSeconds = 20

    public let sentences: [Sentence]
    public let bytes: Int64
    public let models: [Model]
    public let run: Run
    public let result: CalibrationResult?

    public var recordedCount: Int { sentences.lazy.filter(\.recorded).count }

    /// Tìm câu chưa đọc phía sau, vòng về đầu nếu trước đó đã bỏ qua câu nào.
    /// Không trả lại chính câu vừa bỏ qua.
    public func nextUnread(after id: String? = nil) -> Sentence? {
        guard let id, let index = sentences.firstIndex(where: { $0.id == id }) else {
            return sentences.first(where: { !$0.recorded })
        }
        return sentences[(index + 1)...].first(where: { !$0.recorded })
            ?? sentences[..<index].first(where: { !$0.recorded })
    }
}

public struct CalibrationResult: Decodable, Equatable, Sendable {
    public struct Model: Decodable, Equatable, Sendable, Identifiable {
        public let id: String
        public let wer: Double?
        public let werNoTone: Double?
        public let termsHit: Int?
        public let termsExpected: Int?
        public let sttMsMedian: Double?
        public let rtf: Double?
        public let error: String?
    }

    public struct Suggestion: Decodable, Equatable, Sendable, Identifiable {
        public let term: String
        public let spoken: [String]
        public let count: Int
        public let risky: Bool
        public var id: String { term }
    }

    public let at: String
    public let clips: Int
    public let recommended: String?
    public let reason: String
    public let models: [Model]
    public let suggestions: [Suggestion]

    public var defaultSelectedTerms: Set<String> {
        Set(suggestions.lazy.filter { !$0.risky }.map(\.term))
    }
}

public struct CalibrationClipReceipt: Decodable, Equatable, Sendable {
    public let ok: Bool
    public let id: String
    public let audioMs: Int
    public let tooQuiet: Bool
}

public struct CalibrationApplyReceipt: Decodable, Equatable, Sendable {
    public let added: Int
}

public extension EngineAPI {
    static func calibrationStatusRequest(port: Int, token: String) -> URLRequest {
        calibrationRequest(port: port, token: token, method: "GET")
    }

    static func calibrationUploadRequest(port: Int, token: String, id: String, pcm: Data) -> URLRequest {
        var request = calibrationRequest(port: port, token: token, method: "PUT", path: ["clips", id])
        request.setValue("audio/L16; rate=16000; channels=1", forHTTPHeaderField: "Content-Type")
        request.httpBody = pcm
        return request
    }

    static func calibrationClipRequest(port: Int, token: String, id: String) -> URLRequest {
        calibrationRequest(port: port, token: token, method: "GET", path: ["clips", id])
    }

    static func calibrationDeleteClipRequest(port: Int, token: String, id: String) -> URLRequest {
        calibrationRequest(port: port, token: token, method: "DELETE", path: ["clips", id])
    }

    static func calibrationRunRequest(port: Int, token: String, models: [String]? = nil) -> URLRequest {
        calibrationRequest(port: port, token: token, method: "POST", path: ["run"],
                           json: models.map { ["models": $0] } ?? [:])
    }

    static func calibrationCancelRequest(port: Int, token: String) -> URLRequest {
        calibrationRequest(port: port, token: token, method: "POST", path: ["cancel"], timeout: 150)
    }

    static func calibrationApplyRequest(port: Int, token: String, suggestions: [CalibrationResult.Suggestion]) -> URLRequest {
        calibrationRequest(port: port, token: token, method: "POST", path: ["apply"],
                           json: ["suggestions": suggestions.map { ["term": $0.term, "spoken": $0.spoken] }])
    }

    static func calibrationClearRequest(port: Int, token: String) -> URLRequest {
        calibrationRequest(port: port, token: token, method: "DELETE")
    }

    static func parseCalibrationStatus(status: Int, data: Data) -> Result<CalibrationStatus, ClientError> {
        decodeCalibration(status: status, data: data)
    }

    static func parseCalibrationUpload(status: Int, data: Data) -> Result<CalibrationClipReceipt, ClientError> {
        decodeCalibration(status: status, data: data).flatMap { (receipt: CalibrationClipReceipt) in
            guard receipt.ok else {
                return .failure(.badResponse(status: status, detail: "chưa xác nhận lưu bản ghi"))
            }
            return .success(receipt)
        }
    }

    static func parseCalibrationApply(status: Int, data: Data) -> Result<CalibrationApplyReceipt, ClientError> {
        decodeCalibration(status: status, data: data)
    }

    static func parseCalibrationClip(status: Int, data: Data) -> Result<Data, ClientError> {
        guard status == 200 else { return .failure(errorFrom(status: status, data: data)) }
        return .success(data)
    }

    static func parseCalibrationCompletion(status: Int, data: Data) -> Result<Void, ClientError> {
        decodeCalibration(status: status, data: data).flatMap { (receipt: CalibrationCompletion) in
            guard receipt.ok else {
                return .failure(.badResponse(status: status, detail: "chưa xác nhận hoàn tất thao tác"))
            }
            return .success(())
        }
    }

    private struct CalibrationCompletion: Decodable {
        let ok: Bool
    }

    private static func calibrationRequest(port: Int, token: String, method: String,
                                           path: [String] = [], json: [String: Any]? = nil,
                                           timeout: TimeInterval = 10) -> URLRequest {
        var url = baseURL(port: port).appending(component: "v1").appending(component: "calibration")
        for component in path { url.append(component: component) }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalAndRemoteCacheData, timeoutInterval: timeout)
        request.httpMethod = method
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        if let json {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try? JSONSerialization.data(withJSONObject: json)
        }
        return request
    }

    private static func decodeCalibration<T: Decodable>(status: Int, data: Data) -> Result<T, ClientError> {
        guard status == 200 || status == 202 else { return .failure(errorFrom(status: status, data: data)) }
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        guard let value = try? decoder.decode(T.self, from: data) else {
            return .failure(.badResponse(status: status, detail: "phản hồi hiệu chỉnh không đúng định dạng"))
        }
        return .success(value)
    }
}
