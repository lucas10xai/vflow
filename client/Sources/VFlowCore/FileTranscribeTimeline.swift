import Foundation

public struct TranscriptCue: Codable, Equatable, Sendable {
    public var startMs: Int
    public var endMs: Int
    public var text: String
    public var speaker: String?

    public init(startMs: Int, endMs: Int, text: String, speaker: String? = nil) {
        self.startMs = startMs
        self.endMs = endMs
        self.text = text
        self.speaker = speaker
    }

    private enum CodingKeys: String, CodingKey {
        case startMs = "start_ms", endMs = "end_ms", text, speaker
    }
}

public enum TranscriptFormat: String, CaseIterable, Sendable {
    case txt, srt, vtt, md

    public var title: String {
        switch self {
        case .txt: "TXT"
        case .srt: "SRT"
        case .vtt: "VTT"
        case .md: "Markdown"
        }
    }

    public func render(_ cues: [TranscriptCue], title: String? = nil) -> String {
        let lines = cues.compactMap { cue -> (TranscriptCue, String)? in
            let text = cue.text.split(whereSeparator: \.isNewline)
                .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }.joined(separator: "\n")
            guard !text.isEmpty else { return nil }
            let speaker = cue.speaker?.split(whereSeparator: \.isNewline).joined(separator: " ")
            return (cue, speaker.map { "\($0): \(text)" } ?? text)
        }
        switch self {
        case .txt:
            return lines.isEmpty ? "" : lines.map(\.1).joined(separator: "\n") + "\n"
        case .md:
            let heading = title.map { "# \(Self.escapeMarkdown($0.split(whereSeparator: \.isNewline).joined(separator: " ")))\n\n" } ?? ""
            let body = lines.map { "- **\(Self.timestamp($0.0.startMs))** \(Self.escapeMarkdown($0.1.replacingOccurrences(of: "\n", with: " ")))" }
            return heading + (body.isEmpty ? "" : body.joined(separator: "\n") + "\n")
        case .srt, .vtt:
            let separator: Character = self == .srt ? "," : "."
            let body = lines.enumerated().map { index, line in
                let start = max(0, min(Int.max - 1, line.0.startMs))
                let end = max(start + 1, line.0.endMs)
                let times = "\(Self.timestamp(start, separator: separator)) --> \(Self.timestamp(end, separator: separator))"
                let text = line.1.replacingOccurrences(of: "&", with: "&amp;")
                    .replacingOccurrences(of: "<", with: "&lt;")
                    .replacingOccurrences(of: ">", with: "&gt;")
                return (self == .srt ? "\(index + 1)\n" : "") + times + "\n" + text + "\n\n"
            }.joined()
            return (self == .vtt ? "WEBVTT\n\n" : "") + body
        }
    }

    public static func timestamp(_ milliseconds: Int, separator: Character = ".") -> String {
        let value = max(0, milliseconds)
        let seconds = value / 1000
        return String(format: "%02lld:%02lld:%02lld%@%03lld", Int64(seconds / 3600), Int64(seconds / 60 % 60),
                      Int64(seconds % 60), String(separator), Int64(value % 1000))
    }

    private static func escapeMarkdown(_ text: String) -> String {
        var result = ""
        for character in text {
            if "\\`*_{}[]<>|~".contains(character) { result.append("\\") }
            result.append(character)
        }
        return result
    }
}

public struct FileTranscribeChunk: Sendable {
    public let pcm: Data
    public let offsetMs: Int
    public let overlapMs: Int
    public var endMs: Int { offsetMs + pcm.count / FileTranscribeChunker.bytesPerMs }
}

/// Luôn cắt tại biên ms. Tìm im lặng thật trước giới hạn; nếu đang nói, lấy lại vùng biên
/// ở khúc sau, không bỏ mẫu. Bộ nhớ chỉ giữ một khúc và vài giây dự phòng của decoder.
public struct FileTranscribeChunker: Sendable {
    public static let bytesPerMs = 32
    private let limitMs: Int
    private let overlapMs: Int
    private var buffered = Data()
    private var offsetMs = 0
    private var leadingOverlapMs = 0

    public init(limitMs: Int = 300_000, overlapMs: Int = 2_000) {
        precondition((2...300_000).contains(limitMs) && (1..<limitMs).contains(overlapMs))
        self.limitMs = limitMs
        self.overlapMs = overlapMs
    }

    public var bytesNeeded: Int { limitMs * Self.bytesPerMs - buffered.count }

    public mutating func append(_ bytes: Data) {
        precondition(bytes.count <= bytesNeeded && bytes.count.isMultiple(of: 2))
        buffered.append(bytes)
    }

    public mutating func next(final: Bool = false) -> FileTranscribeChunk? {
        let unit = Self.bytesPerMs
        if final {
            guard buffered.count > leadingOverlapMs * unit else { return nil }
            defer { buffered = Data() }
            return FileTranscribeChunk(pcm: buffered, offsetMs: offsetMs, overlapMs: leadingOverlapMs)
        }
        guard bytesNeeded == 0 else { return nil }
        let silence = quietBoundary()
        let end = silence ?? limitMs
        let overlap = silence == nil ? overlapMs : 0
        let advance = end - overlap
        let chunk = FileTranscribeChunk(pcm: buffered.prefix(end * unit), offsetMs: offsetMs, overlapMs: leadingOverlapMs)
        buffered = Data(buffered.dropFirst(advance * unit))
        offsetMs += advance
        leadingOverlapMs = overlap
        return chunk
    }

    private func quietBoundary() -> Int? {
        let quietMs = 250
        let earliest = max(limitMs / 2, limitMs - 5_000)
        guard limitMs - earliest >= quietMs else { return nil }
        return buffered.withUnsafeBytes { raw in
            let samples = raw.bindMemory(to: Int16.self)
            var quiet = 0
            // Lấy vùng yên muộn nhất, chừa 125 ms yên ở mỗi đầu.
            for ms in stride(from: limitMs - 1, through: earliest, by: -1) {
                let base = ms * 16
                let silent = samples[base..<(base + 16)].allSatisfy { abs(Int(Int16(littleEndian: $0))) <= 128 }
                quiet = silent ? quiet + 1 : 0
                if quiet == quietMs { return ms + quietMs / 2 }
            }
            return nil
        }
    }
}

public enum FileTranscribeStitch {
    /// Chỉ bỏ tiền tố đã nhận dạng trùng trong chính vùng âm thanh lặp. Không cắt chữ theo
    /// tỉ lệ thời gian (mốc là của cả câu, không phải từng chữ), không bỏ câu không khớp.
    public static func append(_ incoming: [TranscriptCue], to result: inout [TranscriptCue], chunk: FileTranscribeChunk) {
        let useful = incoming.filter { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        guard chunk.overlapMs > 0, !result.isEmpty, !useful.isEmpty else {
            result.append(contentsOf: useful)
            return
        }
        let boundary = chunk.offsetMs + chunk.overlapMs
        let previous = result.reversed().prefix { $0.endMs > chunk.offsetMs }
        let latestOverlap = min(boundary, result.last?.endMs ?? boundary)
        let next = useful.prefix { $0.startMs < latestOverlap }
        let oldWords = previous.reversed().flatMap { words($0.text).map(\.key) }
        let newWords = next.flatMap { words($0.text).map(\.key) }
        var duplicate = min(oldWords.count, newWords.count)
        while duplicate > 0 && !oldWords.suffix(duplicate).elementsEqual(newWords.prefix(duplicate)) {
            duplicate -= 1
        }
        for var cue in useful {
            if duplicate > 0 {
                let tokens = words(cue.text)
                if tokens.count <= duplicate {
                    duplicate -= tokens.count
                    continue
                }
                cue.text = String(cue.text[tokens[duplicate].start...])
                cue.startMs = min(cue.endMs, max(cue.startMs, boundary))
                duplicate = 0
            }
            result.append(cue)
        }
    }

    private static func words(_ text: String) -> [(key: String, start: String.Index)] {
        text.split(whereSeparator: \.isWhitespace).compactMap { token in
            let key = token.lowercased().trimmingCharacters(in: .punctuationCharacters)
            return key.isEmpty ? nil : (key, token.startIndex)
        }
    }
}
