import Foundation

public struct TalkDrawMark: Equatable, Sendable {
    public let number: Int
    public let timeMs: Int

    public init(number: Int, timeMs: Int) {
        self.number = number
        self.timeMs = timeMs
    }

    public var label: String { (1...20).contains(number) ? String(UnicodeScalar(0x245F + number)!) : "(\(number))" }
}

public struct TalkDrawSpeech: Equatable, Sendable {
    public let text: String
    public let time: ClosedRange<Int>?

    public init(text: String, time: ClosedRange<Int>? = nil) {
        self.text = text
        self.time = time
    }
}

public enum TalkDrawPrompt {
    public struct Match: Equatable, Sendable {
        public let text: String
        public let marks: [TalkDrawMark]
        public let usedOrder: Bool
    }

    /// Một đoạn nói có thể trỏ tới nhiều nét. Nếu không có nét nằm trong đoạn, chỉ gắn nét gần nhất
    /// khi cách không quá một giây; tiếng nói cách xa mọi nét được giữ riêng, không gán bừa.
    public static func match(marks: [TalkDrawMark], speech: [TalkDrawSpeech]) -> [Match] {
        var rows: [Match] = []
        var matched: Set<Int> = []
        for part in speech {
            guard let time = part.time else {
                rows.append(contentsOf: sentences(part.text).map { Match(text: $0, marks: [], usedOrder: true) })
                continue
            }
            let text = part.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { continue }
            var nearby = marks.filter { time.contains($0.timeMs) }
            if nearby.isEmpty {
                func distance(_ mark: TalkDrawMark) -> Double {
                    if mark.timeMs < time.lowerBound { return Double(time.lowerBound) - Double(mark.timeMs) }
                    return Double(mark.timeMs) - Double(time.upperBound)
                }
                if let nearest = marks.min(by: { distance($0) < distance($1) }), distance(nearest) <= 1000 {
                    nearby = [nearest]
                }
            }
            matched.formUnion(nearby.map(\.number))
            rows.append(Match(text: text, marks: nearby, usedOrder: false))
        }
        var remaining = marks.lazy.filter { !matched.contains($0.number) }.makeIterator()
        for i in rows.indices where rows[i].usedOrder {
            if let next = remaining.next() { rows[i] = Match(text: rows[i].text, marks: [next], usedOrder: true) }
        }
        return rows
    }

    public static func build(marks: [TalkDrawMark], speech: [TalkDrawSpeech]) -> String {
        let rows = match(marks: marks, speech: speech)
        var lines = ["Các số trong ảnh đính kèm đánh dấu những vị trí tôi đang nói tới."]
        if rows.contains(where: { !$0.usedOrder && !$0.marks.isEmpty }) {
            lines.append("Liên kết theo mốc từng đoạn nói, không phải mốc từng từ.")
        }
        if rows.contains(where: { $0.usedOrder && !$0.marks.isEmpty }) {
            lines.append("Các mục ghi ‘theo thứ tự’ chỉ ghép theo thứ tự câu, không có mốc thời gian.")
        }
        lines.append("")
        var mentioned: Set<Int> = []
        for row in rows {
            mentioned.formUnion(row.marks.map(\.number))
            let label = row.marks.map(\.label).joined(separator: " ")
            if label.isEmpty { lines.append("Không gắn số: \(row.text)") }
            else { lines.append("\(label)\(row.usedOrder ? " (theo thứ tự)" : ""): \(row.text)") }
        }
        for mark in marks where !mentioned.contains(mark.number) { lines.append("\(mark.label): chưa có lời đi kèm.") }
        return lines.joined(separator: "\n")
    }

    private static func sentences(_ text: String) -> [String] {
        // Tôn trọng số thập phân và dấu câu lặp: chỉ cắt ở khoảng trắng sau dấu kết câu.
        var result: [String] = []
        var start = text.startIndex
        var previous: Character?
        for i in text.indices {
            let c = text[i]
            if c.isNewline || (c.isWhitespace && previous.map({ ".!?…".contains($0) }) == true) {
                let sentence = text[start..<i].trimmingCharacters(in: .whitespacesAndNewlines)
                if !sentence.isEmpty { result.append(sentence) }
                start = text.index(after: i)
            }
            previous = c
        }
        let rest = text[start...].trimmingCharacters(in: .whitespacesAndNewlines)
        if !rest.isEmpty { result.append(rest) }
        return result
    }
}
