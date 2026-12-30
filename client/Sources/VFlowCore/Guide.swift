import Foundation

/// Một bài hướng dẫn. Chữ dùng markdown một dòng (`**đậm**`, `` `mã` ``).
public struct GuideTopic: Identifiable, Equatable, Sendable {
    public enum Body: Equatable, Sendable {
        /// Các bước làm theo thứ tự.
        case steps([String])
        /// Ý rời, không theo thứ tự.
        case points([String])
        /// Phím tắt hoặc câu nói ở cột trái, tác dụng ở cột phải.
        case pairs([Pair])
        /// Lưu ý cần đọc trước khi làm.
        case note(String)
        /// Lệnh để chép nguyên văn.
        case code(String)

        var lines: [String] {
            switch self {
            case .steps(let lines), .points(let lines): lines
            case .pairs(let pairs): pairs.map { "\($0.label): \($0.text)" }
            case .note(let text), .code(let text): [text]
            }
        }
    }

    public struct Pair: Equatable, Sendable {
        public let label: String
        public let text: String
        public init(_ label: String, _ text: String) {
            self.label = label
            self.text = text
        }
    }

    public struct Section: Equatable, Sendable {
        public let title: String?
        public let body: Body
        public init(_ title: String? = nil, _ body: Body) {
            self.title = title
            self.body = body
        }
    }

    public let id: String
    public let group: String
    public let title: String
    public let symbol: String
    public let summary: String
    public let sections: [Section]

    public init(id: String, group: String, title: String, symbol: String, summary: String, sections: [Section]) {
        self.id = id
        self.group = group
        self.title = title
        self.symbol = symbol
        self.summary = summary
        self.sections = sections
    }
}

public enum GuideSearch {
    public struct Hit: Equatable, Sendable {
        public let topic: GuideTopic
        /// Dòng khớp nhất trong bài, đã bỏ dấu markdown.
        public let excerpt: String
    }

    /// Mọi từ trong `query` phải có trong bài, không phân biệt dấu và hoa thường. Bài khớp ở tên đứng trước, rồi tới
    /// bài có một dòng chứa đủ các từ.
    public static func hits(_ query: String, in topics: [GuideTopic]) -> [Hit] {
        let words = fold(query).split(whereSeparator: \.isWhitespace).map(String.init)
        guard !words.isEmpty else { return [] }
        func count(_ text: String) -> Int {
            let folded = fold(text)
            return words.filter(folded.contains).count
        }
        let ranked: [(rank: Int, hit: Hit)] = topics.compactMap { topic in
            let lines = [topic.summary] + topic.sections.flatMap { [$0.title].compactMap { $0 } + $0.body.lines }
            guard count(([topic.title] + lines).joined(separator: "\n")) == words.count else { return nil }
            var best = (score: -1, line: topic.summary)
            for line in lines {
                let score = count(line)
                if score > best.score { best = (score, line) }
            }
            let rank = count(topic.title) == words.count ? 2 : best.score == words.count ? 1 : 0
            return (rank, Hit(topic: topic, excerpt: plain(best.line)))
        }
        return [2, 1, 0].flatMap { rank in ranked.filter { $0.rank == rank }.map(\.hit) }
    }

    static func plain(_ text: String) -> String {
        text.replacingOccurrences(of: "**", with: "").replacingOccurrences(of: "`", with: "")
    }

    private static func fold(_ text: String) -> String {
        plain(text).folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil).replacingOccurrences(of: "đ", with: "d")
    }
}
