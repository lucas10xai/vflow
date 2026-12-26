import Foundation

/// Thứ tự SemVer 2.0: bỏ metadata bản dựng, và so định danh số không phụ thuộc giới hạn Int.
public struct UpdateVersion: Comparable, Sendable {
    private let core: [Substring]
    private let prerelease: [Substring]

    public init?(_ version: String) {
        let raw = version.hasPrefix("v") ? version.dropFirst() : version[...]
        let buildAndRest = raw.split(separator: "+", maxSplits: 1, omittingEmptySubsequences: false)
        guard let main = buildAndRest.first else { return nil }
        if buildAndRest.count == 2 {
            guard Self.identifiers(buildAndRest[1], numericLeadingZeroAllowed: true) != nil else { return nil }
        }
        let preAndCore = main.split(separator: "-", maxSplits: 1, omittingEmptySubsequences: false)
        guard let number = preAndCore.first else { return nil }
        let core = number.split(separator: ".", omittingEmptySubsequences: false)
        guard core.count == 3, core.allSatisfy({ Self.isNumeric($0) && ($0.count == 1 || $0.first != "0") }) else { return nil }
        if preAndCore.count == 2 {
            guard let pre = Self.identifiers(preAndCore[1], numericLeadingZeroAllowed: false) else { return nil }
            prerelease = pre
        } else {
            prerelease = []
        }
        self.core = core
    }

    public static func < (lhs: Self, rhs: Self) -> Bool {
        for (a, b) in zip(lhs.core, rhs.core) where a != b { return numberLess(a, b) }
        if lhs.prerelease.isEmpty { return false }
        if rhs.prerelease.isEmpty { return true }
        for (a, b) in zip(lhs.prerelease, rhs.prerelease) where a != b {
            let ai = isNumeric(a), bi = isNumeric(b)
            if ai && bi { return numberLess(a, b) }
            if ai != bi { return ai }
            return a.utf8.lexicographicallyPrecedes(b.utf8)
        }
        return lhs.prerelease.count < rhs.prerelease.count
    }

    private static func isNumeric(_ text: Substring) -> Bool {
        !text.isEmpty && text.utf8.allSatisfy { (48...57).contains($0) }
    }

    private static func numberLess(_ a: Substring, _ b: Substring) -> Bool {
        a.utf8.count == b.utf8.count ? a.utf8.lexicographicallyPrecedes(b.utf8) : a.utf8.count < b.utf8.count
    }

    private static func identifiers(_ data: Substring, numericLeadingZeroAllowed: Bool) -> [Substring]? {
        let values = data.split(separator: ".", omittingEmptySubsequences: false)
        guard !values.isEmpty, values.allSatisfy({ value in
            !value.isEmpty && (numericLeadingZeroAllowed || value.count < 2 || value.first != "0" || !isNumeric(value))
                && value.utf8.allSatisfy { (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 45 }
        }) else { return nil }
        return values
    }
}

public enum UpdateChecksum {
    /// Định dạng `shasum -a 256`: đúng một dòng, mã 64 hex và tên gói đi kèm.
    public static func parse(_ data: Data, filename: String) -> String? {
        guard let string = String(data: data, encoding: .utf8) else { return nil }
        let lines = string.split(whereSeparator: \.isNewline)
        guard lines.count == 1 else { return nil }
        let fields = lines[0].split(whereSeparator: \.isWhitespace)
        guard fields.count == 2, fields[1] == filename || fields[1] == "*\(filename)", fields[0].utf8.count == 64,
              fields[0].utf8.allSatisfy({ (48...57).contains($0) || (65...70).contains($0) || (97...102).contains($0) }) else { return nil }
        return fields[0].lowercased()
    }
}
