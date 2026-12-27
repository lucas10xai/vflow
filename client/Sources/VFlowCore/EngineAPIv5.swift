import Foundation

public struct AudioSegment: Codable, Equatable, Sendable {
    public let startMs: Int
    public let endMs: Int
    public let text: String
}

public struct AudioSegments: Codable, Equatable, Sendable {
    public let segments: [AudioSegment]
    public let audioMs: Int
}

public struct ModelWarmResult: Codable, Equatable, Sendable {
    public let ok: Bool
    public let loadMs: Int
}

public struct LocalLlmModel: Codable, Equatable, Sendable, Identifiable {
    public let id: String
    public let title: String
    public let license: String
    public let sizeBytes: Int64
    public let estimatedRamBytes: Int64
    public let installed: Bool
}

public struct LocalLlmStatus: Codable, Equatable, Sendable {
    public struct Progress: Codable, Equatable, Sendable {
        public let done: Int64
        public let total: Int64
    }

    public let models: [LocalLlmModel]
    public let runtimeInstalled: Bool
    public let runningModel: String?
    public let pullingModel: String?
    public let pullProgress: Progress?
}

public extension EngineAPI {
    static func modelWarmRequest(port: Int, token: String, model: String? = nil) -> URLRequest {
        routeRequest(port: port, token: token, path: ["models", "warm"], method: "POST", query: [("model", model)], timeout: 150)
    }

    static func parseModelWarm(status: Int, data: Data) -> Result<ModelWarmResult, ClientError> {
        decodeRoute(status: status, data: data).flatMap { (value: ModelWarmResult) in
            guard value.ok else { return .failure(.badResponse(status: status, detail: "engine không xác nhận đã nạp model")) }
            return .success(value)
        }
    }

    static func audioRetranscribeRequest(port: Int, token: String, id: String, model: String, mode: String? = nil,
                                         lang: SpeechLanguage? = nil) -> URLRequest {
        routeRequest(port: port, token: token, path: ["audio", id, "transcribe"], method: "POST",
                     query: [("model", model), ("mode", mode), ("lang", lang?.rawValue)], timeout: 150)
    }

    static func segmentsRequest(port: Int, token: String, audio: Data, offsetMs: Int = 0, model: String? = nil,
                                lang: SpeechLanguage? = nil, contentType: String = "audio/L16; rate=16000; channels=1") -> URLRequest {
        var request = routeRequest(port: port, token: token, path: ["segments"], method: "POST",
                                   query: [("offset_ms", String(offsetMs)), ("model", model), ("lang", lang?.rawValue)], timeout: 300)
        request.setValue(contentType, forHTTPHeaderField: "Content-Type")
        request.httpBody = audio
        return request
    }

    static func parseSegments(status: Int, data: Data) -> Result<AudioSegments, ClientError> {
        decodeRoute(status: status, data: data)
    }

    static func meetingsRequest(port: Int, token: String) -> URLRequest {
        routeRequest(port: port, token: token, path: ["meetings"])
    }

    static func meetingRequest(port: Int, token: String, id: String) -> URLRequest {
        routeRequest(port: port, token: token, path: ["meetings", id])
    }

    static func meetingProcessRequest(port: Int, token: String, id: String, model: String? = nil,
                                      lang: SpeechLanguage? = nil) -> URLRequest {
        routeRequest(port: port, token: token, path: ["meetings", id, "process"], method: "POST",
                     query: [("model", model), ("lang", lang?.rawValue)])
    }

    static func meetingUpdateRequest(port: Int, token: String, id: String, title: String? = nil,
                                     speakers: [[String: String]]? = nil) -> URLRequest {
        var body: [String: Any] = [:]
        if let title { body["title"] = title }
        if let speakers { body["speakers"] = speakers }
        return routeRequest(port: port, token: token, path: ["meetings", id], method: "PUT", body: body)
    }

    static func meetingDeleteRequest(port: Int, token: String, id: String) -> URLRequest {
        routeRequest(port: port, token: token, path: ["meetings", id], method: "DELETE")
    }

    static func meetingDeleteAudioRequest(port: Int, token: String, id: String) -> URLRequest {
        routeRequest(port: port, token: token, path: ["meetings", id, "audio"], method: "DELETE")
    }

    static func meetingSummaryRequest(port: Int, token: String, id: String) -> URLRequest {
        routeRequest(port: port, token: token, path: ["meetings", id, "summary"], method: "POST", timeout: 300)
    }

    static func meetingDiarizationRequest(port: Int, token: String) -> URLRequest {
        routeRequest(port: port, token: token, path: ["meetings", "diarization"])
    }

    static func meetingDiarizationPullRequest(port: Int, token: String) -> URLRequest {
        routeRequest(port: port, token: token, path: ["meetings", "diarization", "pull"], method: "POST", timeout: 1800)
    }

    static func localLlmRequest(port: Int, token: String) -> URLRequest {
        routeRequest(port: port, token: token, path: ["llm", "local"])
    }

    static func localLlmPullRequest(port: Int, token: String, id: String) -> URLRequest {
        routeRequest(port: port, token: token, path: ["llm", "local", "pull"], method: "POST", body: ["id": id], timeout: 7200)
    }

    static func localLlmRemoveRequest(port: Int, token: String, id: String) -> URLRequest {
        routeRequest(port: port, token: token, path: ["llm", "local", id], method: "DELETE")
    }

    static func parseLocalLlm(status: Int, data: Data) -> Result<LocalLlmStatus, ClientError> {
        decodeRoute(status: status, data: data)
    }

    internal static func routeRequest(port: Int, token: String, path: [String], method: String = "GET",
                                     query: [(String, String?)] = [], body: [String: Any]? = nil,
                                     timeout: TimeInterval = 10) -> URLRequest {
        var url = baseURL(port: port).appending(component: "v1")
        for part in path { url.append(component: part) }
        if query.contains(where: { $0.1 != nil }) {
            var components = URLComponents(url: url, resolvingAgainstBaseURL: false)!
            components.queryItems = query.compactMap { key, value in value.map { URLQueryItem(name: key, value: $0) } }
            url = components.url!
        }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalAndRemoteCacheData, timeoutInterval: timeout)
        request.httpMethod = method
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        if let body {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try? JSONSerialization.data(withJSONObject: body)
        }
        return request
    }

    internal static func decodeRoute<T: Decodable>(status: Int, data: Data) -> Result<T, ClientError> {
        guard status == 200 else { return .failure(errorFrom(status: status, data: data)) }
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        guard let value = try? decoder.decode(T.self, from: data) else {
            return .failure(.badResponse(status: status, detail: "phản hồi không đúng định dạng"))
        }
        return .success(value)
    }
}
