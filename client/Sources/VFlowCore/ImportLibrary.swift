import Foundation

public enum LibraryImportSource: String, CaseIterable, Sendable {
    case generic, wisprFlow, superwhisper

    public var title: String {
        switch self {
        case .generic: "CSV / JSON chung"
        case .wisprFlow: "Wispr Flow"
        case .superwhisper: "Superwhisper"
        }
    }
}

public struct LibraryImport: Equatable, Sendable {
    public var dictionary: [DictionaryEntry] = []
    public var snippets: [SnippetEntry] = []
    public var skippedInvalid = 0
    public var skippedDuplicates = 0

    public var isEmpty: Bool { dictionary.isEmpty && snippets.isEmpty }
    public static let fileLimit = 3_000_000

    public enum ParseError: LocalizedError {
        case tooLarge, wrongFormat
        public var errorDescription: String? {
            switch self {
            case .tooLarge: "Tệp nhập lớn hơn 3 MB. Hãy chia thành tệp nhỏ hơn."
            case .wrongFormat: "Tệp không đúng định dạng đã chọn. Hãy kiểm tra hướng dẫn và tiêu đề cột."
            }
        }
    }

    public static func parse(_ data: Data, fileExtension: String, source: LibraryImportSource) throws -> Self {
        guard data.count <= fileLimit else { throw ParseError.tooLarge }
        guard var text = String(data: data, encoding: .utf8) else { throw ParseError.wrongFormat }
        if text.hasPrefix("\u{feff}") { text.removeFirst() }
        switch fileExtension.lowercased() {
        case "csv": return try parseCSV(text, source: source)
        case "json": return try parseJSON(Data(text.utf8), source: source)
        default: throw ParseError.wrongFormat
        }
    }

    /// Chỉ trả mục mới; giữ mục hiện có kể cả khi nội dung người dùng nhập khác đi.
    public func additions(dictionary currentDictionary: [DictionaryEntry], snippets currentSnippets: [SnippetEntry]) -> Self {
        var result = Self()
        result.skippedInvalid = skippedInvalid
        let existingTerms = Set(currentDictionary.map { Self.key($0.term) })
        var knownSpoken = Set(currentDictionary.flatMap { $0.spoken.map(Self.key) })
        var newTerms: [String: Int] = [:]
        var knownTriggers = Set(currentSnippets.map { VietnameseMatch.normalizeMatch($0.trigger) })
        result.skippedDuplicates = skippedDuplicates
        for var entry in dictionary {
            let term = Self.key(entry.term)
            guard !existingTerms.contains(term) else { result.skippedDuplicates += 1; continue }
            var rowKeys = Set<String>()
            let variants = entry.spoken.filter {
                let key = Self.key($0)
                return !knownSpoken.contains(key) && rowKeys.insert(key).inserted
            }
            guard !variants.isEmpty else { result.skippedDuplicates += 1; continue }
            if let index = newTerms[term] {
                guard result.dictionary[index].spoken.count + variants.count <= DictionaryValidation.maxSpoken else {
                    result.skippedInvalid += 1; continue
                }
                result.dictionary[index].spoken.append(contentsOf: variants)
                if entry.kind == "replace" { result.dictionary[index].kind = entry.kind }
            } else if currentDictionary.count + result.dictionary.count < DictionaryValidation.maxEntries {
                entry.spoken = variants
                newTerms[term] = result.dictionary.count
                result.dictionary.append(entry)
            } else {
                result.skippedInvalid += 1
                continue
            }
            knownSpoken.formUnion(rowKeys)
        }
        for entry in snippets {
            let trigger = VietnameseMatch.normalizeMatch(entry.trigger)
            guard knownTriggers.insert(trigger).inserted else { result.skippedDuplicates += 1; continue }
            guard currentSnippets.count + result.snippets.count < SnippetValidation.maxEntries else {
                result.skippedInvalid += 1; continue
            }
            result.snippets.append(entry)
        }
        return result
    }

    public func mergePackage() throws -> Data {
        var package: [String: Any] = ["format": "vflow-export", "version": 1]
        if !dictionary.isEmpty { package["dictionary"] = dictionary.map(EngineAPI.encodeEntry) }
        if !snippets.isEmpty { package["snippets"] = snippets.map(EngineAPI.encodeSnippet) }
        return try JSONSerialization.data(withJSONObject: package)
    }

    private static func key(_ value: String) -> String { trimKey(value).lowercased().precomposedStringWithCanonicalMapping }

    private static func trimKey(_ value: String) -> String {
        value.trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: "\u{200b}\u{200c}\u{200d}\u{2060}\u{feff}")))
    }

    private mutating func addTerm(_ term: String, spoken: [String]? = nil) {
        let term = Self.trimKey(term)
        let entry = DictionaryEntry(term: term, spoken: spoken?.map(Self.trimKey) ?? [term], kind: spoken == nil ? "term" : "replace")
        guard term.utf16.count <= DictionaryValidation.maxLen, entry.spoken.allSatisfy({ $0.utf16.count <= DictionaryValidation.maxLen }),
              case .success = DictionaryValidation.validate([entry]) else { skippedInvalid += 1; return }
        dictionary.append(entry)
    }

    private mutating func addSnippet(_ trigger: String, _ value: String) {
        let entry = SnippetEntry(trigger: Self.trimKey(trigger), text: value.trimmingCharacters(in: .whitespacesAndNewlines))
        guard entry.trigger.utf16.count <= SnippetValidation.maxTrigger, entry.text.utf16.count <= SnippetValidation.maxText,
              case .success = SnippetValidation.validate([entry]) else { skippedInvalid += 1; return }
        snippets.append(entry)
    }

    private static func parseJSON(_ data: Data, source: LibraryImportSource) throws -> Self {
        guard let root = try? JSONSerialization.jsonObject(with: data) else { throw ParseError.wrongFormat }
        var output = Self()
        if source == .wisprFlow {
            guard let rows = root as? [Any] else { throw ParseError.wrongFormat }
            for row in rows {
                guard let fields = row as? [String: Any], let name = fields["name"] as? String, let text = fields["text"] as? String,
                      trimKey(name).utf16.count <= 60, text.trimmingCharacters(in: .whitespacesAndNewlines).utf16.count <= 4000
                else { output.skippedInvalid += 1; continue }
                output.addSnippet(name, text)
            }
        } else if source == .superwhisper {
            guard let fields = root as? [String: Any], fields["vocabulary"] is [Any] || fields["replacements"] is [Any] else {
                throw ParseError.wrongFormat
            }
            for row in fields["vocabulary"] as? [Any] ?? [] {
                guard let word = row as? String else { output.skippedInvalid += 1; continue }
                output.addTerm(word)
            }
            for row in fields["replacements"] as? [Any] ?? [] {
                guard let item = row as? [String: Any], let from = item["original"] as? String, let to = item["with"] as? String
                else { output.skippedInvalid += 1; continue }
                output.addTerm(to, spoken: [from])
            }
        } else if let fields = root as? [String: Any], fields["dictionary"] is [Any] || fields["snippets"] is [Any] {
            for row in fields["dictionary"] as? [Any] ?? [] { output.addGeneric(row, dictionary: true) }
            for row in fields["snippets"] as? [Any] ?? [] { output.addGeneric(row, dictionary: false) }
        } else if let rows = root as? [Any] {
            for row in rows {
                output.addGeneric(row, dictionary: (row as? [String: Any])?["trigger"] == nil)
            }
        } else {
            throw ParseError.wrongFormat
        }
        return output
    }

    private mutating func addGeneric(_ row: Any, dictionary: Bool) {
        if dictionary, let word = row as? String { addTerm(word); return }
        guard let fields = row as? [String: Any] else { skippedInvalid += 1; return }
        if dictionary, let term = fields["term"] as? String {
            if let spoken = fields["spoken"] {
                guard let variants = spoken as? [String] else { skippedInvalid += 1; return }
                addTerm(term, spoken: variants)
            } else { addTerm(term) }
        } else if !dictionary, let trigger = fields["trigger"] as? String, let text = fields["text"] as? String {
            addSnippet(trigger, text)
        } else {
            skippedInvalid += 1
        }
    }

    private static func parseCSV(_ text: String, source: LibraryImportSource) throws -> Self {
        var parsed = csvRows(text)
        var result = Self()
        result.skippedInvalid = parsed.invalid
        enum Shape { case terms, replacements, snippets, superwhisper, wisprFlow }
        let shape: Shape
        let header = parsed.rows.first?.map { trimKey($0).lowercased() }
        switch source {
        case .wisprFlow: shape = .wisprFlow
        case .superwhisper:
            guard header == ["word", "replacement", "pronunciation"] else { throw ParseError.wrongFormat }
            shape = .superwhisper; parsed.rows.removeFirst()
        case .generic:
            switch header {
            case ["trigger", "text"]: shape = .snippets; parsed.rows.removeFirst()
            case ["spoken", "term"], ["misspelling", "correction"]: shape = .replacements; parsed.rows.removeFirst()
            case ["term"], ["word"]: shape = .terms; parsed.rows.removeFirst()
            default: shape = .wisprFlow
            }
        }
        for row in parsed.rows {
            switch shape {
            case .terms where row.count == 1: result.addTerm(row[0])
            case .replacements where row.count == 2: result.addTerm(row[1], spoken: [row[0]])
            case .snippets where row.count == 2: result.addSnippet(row[0], row[1])
            case .superwhisper where row.count == 3:
                if !trimKey(row[1]).isEmpty { result.addTerm(row[1], spoken: [row[0]]) }
                else if !trimKey(row[2]).isEmpty { result.addTerm(row[0], spoken: row[2].components(separatedBy: ",")) }
                else { result.addTerm(row[0]) }
            case .wisprFlow:
                let fields = row.filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
                let firstFieldFits = source != .wisprFlow || fields.first.map { trimKey($0).utf16.count <= 60 } == true
                if firstFieldFits, fields.count == 1 { result.addTerm(fields[0]) }
                else if firstFieldFits, fields.count == 2 { result.addTerm(fields[1], spoken: [fields[0]]) }
                else { result.skippedInvalid += 1 }
            default: result.skippedInvalid += 1
            }
        }
        return result
    }

    /// CSV có trích dẫn, dấu phẩy, dấu nháy kép và xuống dòng trong ô. Không bỏ qua bản ghi hỏng im lặng.
    private static func csvRows(_ text: String) -> (rows: [[String]], invalid: Int) {
        enum State { case start, bare, quoted, endQuote, invalid }
        var state = State.start
        var field = "", row: [String] = [], rows: [[String]] = []
        var invalid = 0
        func commitField() { row.append(field); field = ""; state = .start }
        func commitRow() {
            if state == .invalid || state == .quoted { invalid += 1 }
            else if !row.isEmpty || !field.trimmingCharacters(in: .whitespaces).isEmpty {
                row.append(field); rows.append(row)
            }
            row = []; field = ""; state = .start
        }
        for char in text {
            if char == "\n" || char == "\r\n" || char == "\r" {
                if state == .quoted { field.append(char) } else { commitRow() }
                continue
            }
            switch state {
            case .start:
                if char == "\"" { state = .quoted }
                else if char == "," { commitField() }
                else { field.append(char); state = .bare }
            case .bare:
                if char == "," { commitField() } else { field.append(char) }
            case .quoted:
                if char == "\"" { state = .endQuote } else { field.append(char) }
            case .endQuote:
                if char == "\"" { field.append(char); state = .quoted }
                else if char == "," { commitField() }
                else { state = .invalid }
            case .invalid: break
            }
        }
        commitRow()
        return (rows, invalid)
    }
}
