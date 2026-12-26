import Foundation

/// Giữ mẫu vừa huỷ trong RAM; đọc một lần, không gia hạn bằng lần đọc hoặc chạm phím.
public struct CancelledRecordingBuffer<Context: Sendable>: Sendable {
    public static var lifetime: TimeInterval { 8 }
    private var recording: (pcm: Data, context: Context, at: TimeInterval)?

    public init() {}

    public mutating func store(pcm: Data, context: Context, reason: CancelReason, at now: TimeInterval) {
        recording = !pcm.isEmpty && reason != .reset ? (pcm, context, now) : nil
    }

    public func isAvailable(at now: TimeInterval) -> Bool {
        guard let recording else { return false }
        let age = now - recording.at
        return age >= 0 && age < Self.lifetime
    }

    public mutating func take(at now: TimeInterval) -> (pcm: Data, context: Context)? {
        defer { clear() }
        guard isAvailable(at: now), let recording else { return nil }
        return (recording.pcm, recording.context)
    }

    public mutating func clear() { recording = nil }
}

public enum TypingMode: String, Sendable {
    case paste, type, auto

    public func usesDirectTyping(frontmost: String?, directApps: @autoclosure () -> [String]) -> Bool {
        switch self {
        case .paste: false
        case .type: true
        case .auto: frontmost.map { directApps().contains($0) } ?? false
        }
    }
}

/// Không tách chữ ghép dấu, cờ hay emoji có ZWJ; xuống dòng luôn là một Return thật, kể cả CRLF.
public enum DirectTypingUnit: Equatable, Sendable {
    case grapheme(Character)
    case lineBreak

    public static func split(_ text: String) -> some Sequence<DirectTypingUnit> {
        text.lazy.map { character in character.isNewline ? .lineBreak : .grapheme(character) }
    }
}

/// Cùng bảng mã phím ANSI và luật kiểm combo của engine; không chuyển chuỗi thành lệnh shell.
public enum VoiceKeyCombo {
    private static let letters: [String: Int64] = [
        "a": 0, "b": 11, "c": 8, "d": 2, "e": 14, "f": 3, "g": 5, "h": 4,
        "i": 34, "j": 38, "k": 40, "l": 37, "m": 46, "n": 45, "o": 31, "p": 35,
        "q": 12, "r": 15, "s": 1, "t": 17, "u": 32, "v": 9, "w": 13, "x": 7, "y": 16, "z": 6,
    ]
    private static let digits: [Int64] = [29, 18, 19, 20, 21, 23, 22, 26, 28, 25]
    private static let functionKeys: [Int64] = [122, 120, 99, 118, 96, 97, 98, 100, 101, 109, 103, 111, 105, 107, 113, 106, 64, 79, 80, 90]
    private static let navigation: [String: Int64] = [
        "enter": 36, "tab": 48, "space": 49, "escape": 53, "backspace": 51, "delete": 117,
        "home": 115, "end": 119, "pageup": 116, "pagedown": 121, "left": 123, "right": 124, "up": 126, "down": 125,
    ]

    public static func resolve(_ combo: String) -> HotkeyChord? {
        guard combo.utf8.count <= 30 else { return nil }
        let parts = combo.split(separator: "+", omittingEmptySubsequences: false)
        guard let keyPart = parts.last, parts.count <= 5 else { return nil }
        let key = String(keyPart)
        let mods = parts.dropLast()
        let seen = Set(mods)
        guard seen.count == mods.count, seen.isSubset(of: ["cmd", "ctrl", "alt", "shift"]) else { return nil }
        let code: Int64
        if let nav = navigation[key] {
            code = nav
        } else if mods.isEmpty {
            return nil
        } else if let letter = letters[key] {
            code = letter
        } else if key.utf8.count == 1, let value = Int(key), digits.indices.contains(value) {
            code = digits[value]
        } else if key.hasPrefix("f"), let value = Int(key.dropFirst()), (1...20).contains(value), key == "f\(value)" {
            code = functionKeys[value - 1]
        } else {
            return nil
        }
        return HotkeyChord(command: seen.contains("cmd"), option: seen.contains("alt"),
                           control: seen.contains("ctrl"), shift: seen.contains("shift"), keyCode: code)
    }
}

/// Chỉ khôi phục mức âm còn thuộc về lượt đọc; không ghi đè mức người dùng vừa đổi bên ngoài vflow.
public enum RecordingOutputPolicy {
    public static func reducedVolume(_ original: Float?) -> Float? {
        guard let original, original.isFinite, original > 0, original <= 1 else { return nil }
        return original * 0.2
    }

    public static func restoreVolume(original: Float, applied: Float, current: Float?) -> Float? {
        guard let current, abs(current - applied) <= 0.0001 else { return nil }
        return original
    }
}

/// Khoanh đúng phần vừa dán; ngữ cảnh xung quanh chỉ dùng để đối chiếu, không gửi tới engine.
public struct PastedTextScope: Sendable {
    public let inserted: String
    private let prefix: String
    private let suffix: String

    public init?(field: String, selectedUTF16: NSRange, inserted: String) {
        let length = field.utf16.count
        guard !inserted.isEmpty, length <= 16_384, selectedUTF16.location >= 0, selectedUTF16.length >= 0,
              selectedUTF16.location <= length, selectedUTF16.length <= length - selectedUTF16.location,
              let range = Range(selectedUTF16, in: field),
              range.lowerBound == field.endIndex || field.indices.contains(range.lowerBound),
              range.upperBound == field.endIndex || field.indices.contains(range.upperBound),
              NSRange(range, in: field) == selectedUTF16 else { return nil }
        self.inserted = inserted
        prefix = String(field[..<range.lowerBound])
        suffix = String(field[range.upperBound...])
    }

    public func pastedPortion(in field: String) -> Substring? {
        guard field.hasPrefix(prefix), field.hasSuffix(suffix),
              field.count >= prefix.count + suffix.count else { return nil }
        return field.dropFirst(prefix.count).dropLast(suffix.count)
    }
}
