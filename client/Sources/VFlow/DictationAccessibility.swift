import AppKit
import ApplicationServices
import VFlowCore

enum AXRead {
    static func attribute(_ element: AXUIElement, _ name: String) -> AnyObject? {
        var value: AnyObject?
        guard AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success else { return nil }
        return value
    }

    static func element(_ value: AnyObject?) -> AXUIElement? {
        guard let value, CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return (value as! AXUIElement)
    }

    static func focusedElement() -> AXUIElement? {
        guard AXIsProcessTrusted(), !PostedKeystroke.secureInput else { return nil }
        let system = AXUIElementCreateSystemWide()
        _ = AXUIElementSetMessagingTimeout(system, 0.1)
        guard let focused = element(attribute(system, kAXFocusedUIElementAttribute)) else { return nil }
        _ = AXUIElementSetMessagingTimeout(focused, 0.1)
        return focused
    }

    static func pid(_ element: AXUIElement) -> pid_t? {
        var pid: pid_t = 0
        return AXUIElementGetPid(element, &pid) == .success ? pid : nil
    }
}

/// Chữ ngay trước và sau con trỏ của ô đang gõ. `nil` ⇒ không đọc được hoặc là ô mật khẩu.
enum AXCursor {
    static func read() -> CursorContext? {
        guard let element = AXRead.focusedElement(),
              (AXRead.attribute(element, kAXSubroleAttribute) as? String) != kAXSecureTextFieldSubrole,
              let value = AXRead.attribute(element, kAXSelectedTextRangeAttribute),
              CFGetTypeID(value) == AXValueGetTypeID() else { return nil }
        var selection = CFRange()
        guard AXValueGetValue(value as! AXValue, .cfRange, &selection), selection.location >= 0, selection.length >= 0,
              let count = AXRead.attribute(element, kAXNumberOfCharactersAttribute) as? Int else { return nil }
        let start = min(selection.location, count)
        let end = min(selection.location + selection.length, count)
        let from = max(0, start - 1000)
        return CursorContext(before: string(element, from, start - from), after: string(element, end, min(300, count - end)))
    }

    private static func string(_ element: AXUIElement, _ location: Int, _ length: Int) -> String? {
        guard length > 0 else { return "" }
        var range = CFRange(location: location, length: length)
        guard let parameter = AXValueCreate(.cfRange, &range) else { return nil }
        var result: AnyObject?
        guard AXUIElementCopyParameterizedAttributeValue(element, kAXStringForRangeParameterizedAttribute as CFString, parameter, &result) == .success else { return nil }
        return result as? String
    }
}

enum BrowserSite {
    static func supports(_ bundleID: String?) -> Bool {
        guard let id = bundleID?.lowercased() else { return false }
        return id.hasPrefix("com.apple.safari") || id.hasPrefix("com.google.chrome")
            || id.hasPrefix("org.mozilla.firefox") || id.hasPrefix("com.microsoft.edgemac")
            || id.hasPrefix("com.brave.browser") || ["company.thebrowser.browser", "com.vivaldi.vivaldi", "com.operasoftware.opera", "org.chromium.chromium"].contains(id)
    }

    /// Chỉ lấy host từ cửa sổ trình duyệt đang focus; không dùng AppleEvents hoặc đọc nội dung trang.
    static func host(pid: pid_t) -> String? {
        guard AXIsProcessTrusted(), !PostedKeystroke.secureInput else { return nil }
        let app = AXUIElementCreateApplication(pid)
        _ = AXUIElementSetMessagingTimeout(app, 0.06)
        guard let window = AXRead.element(AXRead.attribute(app, kAXFocusedWindowAttribute)) else { return nil }
        func hostValue(_ value: AnyObject?) -> String? {
            let url = (value as? URL) ?? (value as? String).flatMap(URL.init(string:))
            guard let url, let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
                  let host = url.host?.lowercased(), !host.isEmpty else { return nil }
            return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
        }
        if let host = hostValue(AXRead.attribute(window, kAXDocumentAttribute)) { return host }
        let focused = AXRead.element(AXRead.attribute(app, kAXFocusedUIElementAttribute))
        let start = ProcessInfo.processInfo.systemUptime
        let addressIdentifiers: Set<String> = ["urlbar-input", "omnibox", "address-bar", "address and search bar", "address and search", "address field"]
        var frontier = [window]
        var visited = 0
        while let element = frontier.popLast(), visited < 48, ProcessInfo.processInfo.systemUptime - start < 0.2 {
            visited += 1
            let role = AXRead.attribute(element, kAXRoleAttribute) as? String
            if role == "AXWebArea" {
                if let host = hostValue(AXRead.attribute(element, kAXURLAttribute)) { return host }
                continue // Không duyệt cây nội dung trang.
            }
            if role == kAXTextFieldRole, focused.map({ !CFEqual($0, element) }) ?? true {
                let matched = [kAXIdentifierAttribute, kAXDescriptionAttribute, kAXTitleAttribute].contains { attribute in
                    guard let name = AXRead.attribute(element, attribute) as? String else { return false }
                    return addressIdentifiers.contains(name.lowercased())
                }
                if matched, let host = hostValue(AXRead.attribute(element, kAXValueAttribute)) { return host }
            }
            if let children = AXRead.attribute(element, kAXChildrenAttribute) as? [AXUIElement] {
                frontier.append(contentsOf: children.prefix(24).reversed())
            }
        }
        return nil
    }
}

@MainActor
final class InPlaceCorrectionObserver {
    struct Anchor {
        let element: AXUIElement
        let scope: PastedTextScope
    }
    private var observation: Task<Void, Never>?
    private var focusObserver: AXObserver?
    private var activationObserver: NSObjectProtocol?
    private var generation = 0

    func stop() {
        generation += 1
        observation?.cancel()
        observation = nil
        if let focusObserver {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(focusObserver), .commonModes)
            self.focusObserver = nil
        }
        if let activationObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(activationObserver)
            self.activationObserver = nil
        }
    }

    private func readableField() -> AXUIElement? {
        guard !PostedKeystroke.secureInput, let element = AXRead.focusedElement(),
              AXRead.pid(element) == NSWorkspace.shared.frontmostApplication?.processIdentifier,
              let role = AXRead.attribute(element, kAXRoleAttribute) as? String,
              [kAXTextFieldRole, kAXTextAreaRole, kAXComboBoxRole].contains(role),
              (AXRead.attribute(element, kAXSubroleAttribute) as? String) != kAXSecureTextFieldSubrole else { return nil }
        return element
    }

    func anchor(for text: String) -> Anchor? {
        guard let element = readableField(),
              let range = AXRead.attribute(element, kAXSelectedTextRangeAttribute),
              CFGetTypeID(range) == AXValueGetTypeID() else { return nil }
        var selection = CFRange()
        guard AXValueGetValue(range as! AXValue, .cfRange, &selection), selection.location >= 0, selection.length >= 0,
              !PostedKeystroke.secureInput, let value = AXRead.attribute(element, kAXValueAttribute) as? String,
              let scope = PastedTextScope(field: value, selectedUTF16: NSRange(location: selection.location, length: selection.length), inserted: text) else { return nil }
        return Anchor(element: element, scope: scope)
    }

    private func fragment(for anchor: Anchor) -> Substring? {
        guard let focused = readableField(), CFEqual(focused, anchor.element), !PostedKeystroke.secureInput,
              let text = AXRead.attribute(focused, kAXValueAttribute) as? String, text.utf16.count <= 16_384 else { return nil }
        return anchor.scope.pastedPortion(in: text)
    }

    func monitor(_ anchor: Anchor, isEnabled: @escaping @MainActor () -> Bool,
                 send: @escaping @MainActor (_ before: String, _ after: String) async -> Void) {
        stop()
        guard isEnabled(), let pid = AXRead.pid(anchor.element) else { return }
        var observer: AXObserver?
        guard AXObserverCreate(pid, inPlaceFocusChanged, &observer) == .success, let observer else { return }
        let app = AXUIElementCreateApplication(pid)
        _ = AXUIElementSetMessagingTimeout(app, 0.1)
        guard AXObserverAddNotification(observer, app, kAXFocusedUIElementChangedNotification as CFString,
                                         Unmanaged.passUnretained(self).toOpaque()) == .success else { return }
        focusObserver = observer
        CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
        activationObserver = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didActivateApplicationNotification,
                                                                               object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.stop() }
        }
        let currentGeneration = generation
        observation = Task { [weak self] in
            defer { if self?.generation == currentGeneration { self?.stop() } }
            // Chờ ứng dụng đích xử lý ⌘V; không có bản gốc khớp chính xác thì không đoán nội dung.
            try? await Task.sleep(for: .milliseconds(350))
            guard !Task.isCancelled, isEnabled(), self?.fragment(for: anchor) == anchor.scope.inserted[...] else { return }
            var candidate: String?
            var stableTicks = 0
            for _ in 0..<74 {
                try? await Task.sleep(for: .milliseconds(400))
                guard !Task.isCancelled, isEnabled(), let fragment = self?.fragment(for: anchor) else { return }
                let original = anchor.scope.inserted
                // Không học từ việc gõ tiếp sau câu, xoá cả câu, hoặc đơn thuần thay đổi khoảng trắng bên ngoài.
                let valid = fragment != original[...] && !fragment.hasPrefix(original)
                    && !fragment.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                guard valid else { candidate = nil; stableTicks = 0; continue }
                if fragment == candidate?[...] {
                    stableTicks += 1
                    if stableTicks >= 3 { await send(original, String(fragment)); return }
                } else {
                    candidate = String(fragment)
                    stableTicks = 0
                }
            }
        }
    }
}

private func inPlaceFocusChanged(_ observer: AXObserver, _ element: AXUIElement, _ notification: CFString,
                                 _ context: UnsafeMutableRawPointer?) {
    guard let context else { return }
    let learner = Unmanaged<InPlaceCorrectionObserver>.fromOpaque(context).takeUnretainedValue()
    MainActor.assumeIsolated { learner.stop() }
}
