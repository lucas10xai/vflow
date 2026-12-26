import Foundation

public enum MeetingStatus: String, Decodable, Sendable {
    case recorded, processing, done, failed

    public var title: String {
        switch self {
        case .recorded: "Chưa chép lời"
        case .processing: "Đang chép lời"
        case .done: "Đã chép lời"
        case .failed: "Chép lời thất bại"
        }
    }
}

public struct MeetingServerError: Decodable, Equatable, Sendable {
    public let code: String
    public let message: String
}

public struct MeetingRecord: Decodable, Identifiable, Equatable, Sendable {
    public let id: String
    public let title: String?
    public let createdAt: String
    public let durationMs: Int?
    public let status: MeetingStatus
    public let progress: Double
    public let hasAudio: Bool
    public let hasSummary: Bool
    public let error: MeetingServerError?

    private enum CodingKeys: String, CodingKey {
        case id, title, status, progress, error
        case createdAt = "created_at", durationMs = "duration_ms", hasAudio = "has_audio", hasSummary = "has_summary"
    }

    public var date: Date? {
        (try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(createdAt))
            ?? (try? Date.ISO8601FormatStyle().parse(createdAt))
    }

    public var displayTitle: String {
        if let title, !title.isEmpty { return title }
        return date.map { "Cuộc họp · \($0.formatted(date: .abbreviated, time: .shortened))" } ?? "Cuộc họp · \(id)"
    }
}

public struct MeetingCollection: Decodable, Sendable {
    public let meetings: [MeetingRecord]
}

public struct MeetingSpeaker: Decodable, Identifiable, Equatable, Sendable {
    public let id: String
    public var name: String
}

public struct MeetingSummary: Decodable, Equatable, Sendable {
    public let overview: String
    public let decisions: [String]
    public let actions: [String]
}

public struct MeetingDetail: Decodable, Sendable {
    public let record: MeetingRecord
    public let segments: [TranscriptCue]
    public let speakers: [MeetingSpeaker]
    public let summary: MeetingSummary?
    public let diarization: Diarization?

    public enum Diarization: String, Decodable, Sendable {
        case ok, missingModel = "missing_model", failed
    }

    private enum CodingKeys: String, CodingKey { case segments, speakers, summary, diarization }

    public init(from decoder: Decoder) throws {
        record = try MeetingRecord(from: decoder)
        let extra = try decoder.container(keyedBy: CodingKeys.self)
        segments = try extra.decode([TranscriptCue].self, forKey: .segments)
        speakers = try extra.decode([MeetingSpeaker].self, forKey: .speakers)
        summary = try extra.decodeIfPresent(MeetingSummary.self, forKey: .summary)
        diarization = try extra.decodeIfPresent(Diarization.self, forKey: .diarization)
    }

    public func exportedCues() -> [TranscriptCue] {
        let names = speakers.reduce(into: [String: String]()) { $0[$1.id] = $1.name }
        return segments.map { cue in
            var named = cue
            named.speaker = cue.speaker.flatMap { names[$0] ?? $0 }
            return named
        }
    }
}

public enum MeetingResponse {
    public static func checked(status: Int, data: Data, expected: Int) throws {
        guard status == expected else { throw EngineAPI.errorFrom(status: status, data: data) }
    }

    public static func decode<T: Decodable>(_ type: T.Type, status: Int, data: Data, expected: Int = 200) throws -> T {
        try checked(status: status, data: data, expected: expected)
        do { return try JSONDecoder().decode(type, from: data) }
        catch { throw ClientError.badResponse(status: status, detail: "Dữ liệu cuộc họp không đúng định dạng.") }
    }

    public static func validID(_ id: String) -> Bool {
        (1...64).contains(id.utf8.count) && id.utf8.allSatisfy {
            (65...90).contains($0) || (97...122).contains($0) || (48...57).contains($0) || $0 == 45 || $0 == 95
        }
    }
}
