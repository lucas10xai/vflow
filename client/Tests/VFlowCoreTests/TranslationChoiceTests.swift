import Testing
@testable import VFlowCore

@Suite struct TranslationChoiceTests {
    private func holding(_ key: KeyInput, at time: Double = 0.1) -> HotkeyStateMachine {
        var m = HotkeyStateMachine()
        _ = m.handle(.leftOptionDown(othersHeld: false), at: 0)
        #expect(m.handle(key, at: time) == .startRecording)
        return m
    }

    @Test func shiftAndControlPickDifferentLanguagesAndCorrectEachOther() {
        var m = holding(.translateControlDown)
        #expect(m.quickTranslation == .chinese)
        _ = m.handle(.otherModifierUp, at: 0.2)
        #expect(m.handle(.translateControlDown, at: 2) == .none, "chạm lại đúng phím đó không đổi gì, không huỷ câu")
        #expect(m.handle(.leftShiftDown, at: 3) == .showQuickTranslation, "chạm nhầm thì chạm phím kia để đổi, kể cả muộn")
        #expect(m.quickTranslation == .preferred)
        #expect(m.handle(.leftOptionUp, at: 4) == .stopAndSend(.released))
        #expect(m.quickTranslation == .preferred, "chế độ gửi được đọc sau khi nhả phím")
        m.finished(optionHeld: false)
        _ = m.handle(.leftOptionDown(othersHeld: false), at: 5)
        #expect(m.quickTranslation == nil)
    }

    @Test func controlAfterRecordingStartsTranslatesOnlyInsideTheWindow() {
        var m = HotkeyStateMachine()
        _ = m.handle(.leftOptionDown(othersHeld: false), at: 0)
        #expect(m.tick(at: 0.25, optionHeld: true) == .startRecording)
        var late = m, off = m
        #expect(m.handle(.translateControlDown, at: 0.35) == .showQuickTranslation)
        #expect(late.handle(.translateControlDown, at: 1) == .cancel(.otherInput))
        off.quickTranslateEnabled = false
        #expect(off.handle(.translateControlDown, at: 0.3) == .cancel(.otherInput))
    }

    @Test(arguments: [
        (nil, "en", nil, nil), (nil, "en", "zh", "zh"),
        (.preferred, "en", nil, "en"), (.chinese, "en", nil, "zh"),
        (.preferred, "ja", nil, "ja"), (.chinese, "ja", "ja", "zh"),
        // Đích mặc định là tiếng Trung: ⇧ phải ra tiếng Anh, nếu không hai phím giống hệt nhau.
        (.preferred, "zh", "zh", "en"), (.chinese, "zh", nil, "zh"),
    ] as [(QuickTranslation?, String, String?, String?)])
    func keysPickTheExpectedLanguage(quick: QuickTranslation?, preferred: String, active: String?, expected: String?) {
        #expect(TranslationTarget.selected(quick, preferred: preferred, active: active) == expected)
    }

    @Test func rulesNameTheirLanguageAndRejectABareTranslate() throws {
        let rule = try #require(AppRuleMode(rawValue: "translate:zh"))
        #expect(rule == .translateChinese && rule.sendsTextToCloud && rule.dictationMode == .translate)
        #expect(rule.title(customModes: []) == "Dịch sang tiếng Trung")
        #expect(AppRuleMode(rawValue: "translate:ja")?.title(customModes: []) == "Dịch sang tiếng Nhật")
        for bad in ["translate", "translate:", "translate:EN", "translate:en-US", "auto"] { #expect(AppRuleMode(rawValue: bad) == nil, "\(bad)") }
    }
}
