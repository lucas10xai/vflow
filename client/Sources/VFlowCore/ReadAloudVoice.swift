import Foundation
import NaturalLanguage

public enum ReadAloudVoice {
    public struct Candidate: Equatable, Sendable {
        public let id: String
        public let language: String
        public let quality: Int

        public init(id: String, language: String, quality: Int) {
            self.id = id
            self.language = language
            self.quality = quality
        }
    }

    public static func language(for text: String, preferred: String) -> String {
        // Dấu đặc trưng giúp nhận cả lựa chọn tiếng Việt chỉ có một hai từ.
        let vietnamese = "ăđơưạảấầẩẫậắằẳẵặẹẻẽếềểễệỉĩịọỏốồổỗộớờởỡợụủứừửữựỳỵỷỹ"
        if text.precomposedStringWithCanonicalMapping.lowercased().contains(where: vietnamese.contains) { return "vi-VN" }
        let detected = NLLanguageRecognizer.dominantLanguage(for: text)?.rawValue
        if detected == "vi" { return "vi-VN" }
        guard let detected else { return preferred }
        return base(of: preferred) == base(of: detected) ? preferred : detected
    }

    public static func best(language: String, candidates: [Candidate]) -> Candidate? {
        let requested = canonical(language)
        return candidates.filter { base(of: $0.language) == base(of: requested) }.min { first, second in
            if first.quality != second.quality { return first.quality > second.quality }
            let firstExact = canonical(first.language) == requested
            let secondExact = canonical(second.language) == requested
            if firstExact != secondExact { return firstExact }
            return first.id < second.id
        }
    }

    public static func base(of language: String) -> String {
        String(canonical(language).prefix { $0 != "-" })
    }

    private static func canonical(_ language: String) -> String {
        language.replacingOccurrences(of: "_", with: "-").lowercased()
    }
}
