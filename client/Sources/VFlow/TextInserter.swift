import AppKit
import ApplicationServices
import Carbon
import VFlowCore

/// NSPasteboard thật, giữ mọi kiểu dữ liệu của mọi mục.
final class SystemPasteboard: PasteboardStore {
    private let pb = NSPasteboard.general

    var changeCount: Int { pb.changeCount }

    func snapshot() -> PasteboardSnapshot {
        PasteboardSnapshot(items: (pb.pasteboardItems ?? []).map { item in
            PasteboardItemSnapshot(item.types.compactMap { t in item.data(forType: t).map { (t.rawValue, $0) } })
        })
    }

    func writeText(_ text: String, markerTypes: [String]) -> Int {
        pb.clearContents()
        let item = NSPasteboardItem()
        item.setString(text, forType: .string)
        for m in markerTypes { item.setData(Data(), forType: NSPasteboard.PasteboardType(m)) }
        pb.writeObjects([item])
        return pb.changeCount
    }

    func restore(_ snapshot: PasteboardSnapshot) {
        pb.clearContents()
        guard !snapshot.items.isEmpty else { return }
        let items = snapshot.items.map { s -> NSPasteboardItem in
            let item = NSPasteboardItem()
            for r in s.representations { item.setData(r.data, forType: NSPasteboard.PasteboardType(r.type)) }
            return item
        }
        pb.writeObjects(items)
    }
}

enum PostedKeystroke {
    /// Tap nội bộ phải bỏ qua phím do chính vflow gửi (vd. voice command gọi cùng một phím nóng).
    static let marker: Int64 = 0x7646_6C6F_775F_4B65

    static var secureInput: Bool { IsSecureEventInputEnabled() }

    static func send(_ chord: HotkeyChord) -> Bool {
        guard CGPreflightPostEventAccess(), let source = CGEventSource(stateID: .privateState) else { return false }
        var flags = CGEventFlags()
        if chord.command { flags.insert(.maskCommand) }
        if chord.option { flags.insert(.maskAlternate) }
        if chord.control { flags.insert(.maskControl) }
        if chord.shift { flags.insert(.maskShift) }
        return post(source, code: CGKeyCode(chord.keyCode), flags: flags)
    }

    static func type(_ text: String) -> Bool {
        guard !secureInput, CGPreflightPostEventAccess(),
              let source = CGEventSource(stateID: .privateState) else { return false }
        for unit in DirectTypingUnit.split(text) {
            switch unit {
            case .lineBreak:
                guard post(source, code: 36) else { return false }
            case .grapheme(let character):
                // Gửi Unicode có sẵn; KHÔNG gõ chuỗi Telex/VNI hoặc đổi bộ gõ của người dùng.
                // Một số IME/app vẫn diễn giải lại mã phím ảo: những app đó nên dùng chế độ Dán.
                guard post(source, code: 0, text: String(character)) else { return false }
            }
        }
        return true
    }

    private static func post(_ source: CGEventSource, code: CGKeyCode, flags: CGEventFlags = [], text: String? = nil) -> Bool {
        guard let down = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: true),
              let up = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: false) else { return false }
        down.flags = flags
        up.flags = flags
        down.setIntegerValueField(.eventSourceUserData, value: marker)
        up.setIntegerValueField(.eventSourceUserData, value: marker)
        if let text {
            let units = Array(text.utf16)
            units.withUnsafeBufferPointer { buffer in
                down.keyboardSetUnicodeString(stringLength: buffer.count, unicodeString: buffer.baseAddress)
                up.keyboardSetUnicodeString(stringLength: buffer.count, unicodeString: buffer.baseAddress)
            }
        }
        down.post(tap: .cghidEventTap)
        up.post(tap: .cghidEventTap)
        return true
    }
}

enum PasteKeystroke {
    static func allowed() -> Bool { CGPreflightPostEventAccess() }
    static func send() -> Bool { PostedKeystroke.send(HotkeyChord(command: true, keyCode: 9)) }
}

enum CopyKeystroke {
    static func send() -> Bool { PostedKeystroke.send(HotkeyChord(command: true, keyCode: 8)) }
}

enum BackspaceKeystroke {
    /// Gửi theo đợt để ứng dụng đích kịp xử lý, rồi chờ một nhịp trước khi chèn phần mới.
    static func send(count: Int) async -> Bool {
        for index in 0..<count {
            guard PostedKeystroke.send(HotkeyChord(keyCode: 51)) else { return false }
            if index % 40 == 39 { try? await Task.sleep(for: .milliseconds(12)) }
        }
        try? await Task.sleep(for: .milliseconds(40))
        return true
    }
}

enum ReturnKeystroke {
    static func send() -> Bool { PostedKeystroke.send(HotkeyChord(keyCode: 36)) }
}

/// Đưa app đích (app đang focus lúc bắt đầu ghi) trở lại phía trước TRƯỚC khi dán, CHỈ khi vflow (hoặc
/// không app nào) đang ở trước — xem `PasteTargetPolicy`. Không bao giờ kích hoạt cửa sổ của vflow.
enum PasteTargetActivator {
    @MainActor
    static func reactivateIfNeeded(target: String?) async {
        let frontmost = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
        guard let id = PasteTargetPolicy.bundleIdToReactivate(target: target, frontmost: frontmost,
                                                              ownBundleId: Bundle.main.bundleIdentifier),
              let app = NSRunningApplication.runningApplications(withBundleIdentifier: id).first else { return }
        NSApp.yieldActivation(to: app)
        app.activate()
        try? await Task.sleep(for: .milliseconds(120)) // để app đích nhận lại focus trước khi gửi ⌘V
    }
}

/// Đọc `kAXSelectedTextAttribute` của phần tử đang focus ở ứng dụng khác (Command Mode, bước a).
/// `nil` ⇒ không có AX hoặc không có đoạn chọn — gọi `CopyKeystroke` để thử tiếp (xem `SelectionCapture`).
enum AXSelection {
    static func selectedText() -> String? {
        guard let element = AXRead.focusedElement() else { return nil }
        return AXRead.attribute(element, kAXSelectedTextAttribute) as? String
    }
}
