import Foundation
import Testing
@testable import VFlowCore

@Suite struct QuickTranslationAndUndoTests {
    @Test func leftShiftStartsTranslationBeforeHoldThreshold() {
        var m = HotkeyStateMachine()
        _ = m.handle(.leftOptionDown(othersHeld: false), at: 0)
        #expect(m.handle(.leftShiftDown, at: 0.1) == .startRecording)
        #expect(m.quickTranslation == .preferred)
        #expect(m.handle(.otherModifierUp, at: 0.15) == .none)
        #expect(m.handle(.leftOptionUp, at: 1) == .stopAndSend(.released))
        m.finished(optionHeld: false)
        _ = m.handle(.leftOptionDown(othersHeld: false), at: 2)
        #expect(m.tick(at: 2.25, optionHeld: true) == .startRecording)
        #expect(m.quickTranslation == nil)
    }

    @Test func translationUsesTheOriginalKeyDownDeadline() {
        var within = HotkeyStateMachine()
        _ = within.handle(.leftOptionDown(othersHeld: false), at: 0)
        #expect(within.tick(at: 0.25, optionHeld: true) == .startRecording)
        var late = within
        #expect(within.handle(.leftShiftDown, at: 0.4) == .showQuickTranslation)
        #expect(within.quickTranslation == .preferred)
        #expect(late.handle(.leftShiftDown, at: 0.401) == .cancel(.otherInput))
        #expect(late.quickTranslation == nil)
    }

    @Test func disabledGestureAndOtherShiftDoNotStartTranslation() {
        var m = HotkeyStateMachine()
        m.quickTranslateEnabled = false
        _ = m.handle(.leftOptionDown(othersHeld: false), at: 0)
        #expect(m.handle(.leftShiftDown, at: 0.1) == .none)
        #expect(m.tick(at: 0.3, optionHeld: true) == .none)
        #expect(m.quickTranslation == nil)
        let mask = KeyClassifier.maskShift
        #expect(KeyClassifier.classify(kind: .flagsChanged, keyCode: 56, flags: mask | KeyClassifier.deviceLeftShift,
                                       quickTranslateEnabled: true) == .leftShiftDown)
        #expect(KeyClassifier.classify(kind: .flagsChanged, keyCode: 60, flags: mask | KeyClassifier.deviceRightShift,
                                       quickTranslateEnabled: true) == .otherModifierDown)
    }

    @Test func undoWaitsForASingleTapWithoutBreakingDoubleTapOrHold() {
        var firstTap = HotkeyStateMachine()
        firstTap.offersCancelUndo = true
        _ = firstTap.handle(.leftOptionDown(othersHeld: false), at: 0)
        #expect(firstTap.handle(.leftOptionUp, at: 0.05) == .none)
        #expect(firstTap.tick(at: 0.35, optionHeld: false) == .none)
        var single = firstTap
        #expect(single.tick(at: 0.41, optionHeld: false) == .undoCancellation)
        #expect(!single.needsTicks)
        #expect(single.tick(at: 0.5, optionHeld: false) == .none)

        var double = firstTap
        _ = double.handle(.leftOptionDown(othersHeld: false), at: 0.2)
        #expect(double.handle(.leftOptionUp, at: 0.22) == .startRecording)
        #expect(double.isLocked)
        #expect(double.tick(at: 0.5, optionHeld: false) == .none)

        var hold = firstTap
        _ = hold.handle(.leftOptionDown(othersHeld: false), at: 0.3)
        #expect(hold.tick(at: 0.41, optionHeld: true) == .none)
        #expect(hold.tick(at: 0.55, optionHeld: true) == .startRecording)
        #expect(!hold.isLocked)
    }

    @Test func escapeDoesNotSendAndAKeyComboDoesNotConsumeUndo() {
        var m = HotkeyStateMachine()
        _ = m.handle(.leftOptionDown(othersHeld: false), at: 0)
        _ = m.tick(at: 0.25, optionHeld: true)
        #expect(m.handle(.escape, at: 1) == .cancel(.escape))
        m.offersCancelUndo = true
        #expect(m.handle(.leftOptionUp, at: 1.1) == .none)
        _ = m.handle(.leftOptionDown(othersHeld: false), at: 1.2)
        _ = m.handle(.otherModifierDown, at: 1.25)  // ⌥⌘V
        m.prepareForStandaloneChord()
        let accepted = m.beginExternalJob(at: 1.3)
        #expect(accepted)
        #expect(m.handle(.leftOptionUp, at: 1.35) == .none)
        m.finished(optionHeld: false)
        #expect(m.tick(at: 2, optionHeld: false) == .none)
    }
}

@Suite struct CancelledRecordingBufferTests {
    @Test func takeWorksExactlyOnceAndPreservesTheOriginalContext() throws {
        var buffer = CancelledRecordingBuffer<String>()
        let pcm = Data([1, 0, 2, 0])
        buffer.store(pcm: pcm, context: "custom:ticket", reason: .escape, at: 10)
        let entry = buffer.take(at: 17.999)
        let recorded = try #require(entry)
        #expect(recorded.pcm == pcm)
        #expect(recorded.context == "custom:ticket")
        #expect(buffer.take(at: 17.999) == nil)
    }

    @Test(arguments: [CancelReason.escape, .otherInput])
    func bufferExpiresAtEightSeconds(_ reason: CancelReason) {
        var buffer = CancelledRecordingBuffer<String>()
        buffer.store(pcm: Data([1, 0]), context: "normal", reason: reason, at: 10)
        #expect(buffer.isAvailable(at: 17.999))
        #expect(!buffer.isAvailable(at: 18))
        #expect(buffer.take(at: 18) == nil)
        #expect(!buffer.isAvailable(at: 17))
    }

    @Test func resetAndFailedMicDoNotLeaveAudioToUndo() {
        var buffer = CancelledRecordingBuffer<String>()
        buffer.store(pcm: Data([5, 0]), context: "translate", reason: .reset, at: 10)
        #expect(!buffer.isAvailable(at: 10))
        buffer.store(pcm: Data(), context: "normal", reason: .escape, at: 20)
        #expect(!buffer.isAvailable(at: 20))
    }
}

@Suite struct DictationTextInputTests {
    @Test func directTypingKeepsVietnameseGraphemesAndCRLF() {
        let letter: Character = "a\u{0306}\u{0301}"
        let emoji: Character = "👩🏽‍💻"
        #expect(Array(DirectTypingUnit.split("\(letter)\(emoji)\r\nệ\n")) == [
            .grapheme(letter), .grapheme(emoji), .lineBreak, .grapheme("ệ"), .lineBreak,
        ])
        #expect(Array(DirectTypingUnit.split("")).isEmpty)
    }

    @Test func automaticTypingUsesTheReceivingAppOnly() {
        let preferred = ["app.type"]
        #expect(TypingMode.auto.usesDirectTyping(frontmost: "app.type", directApps: preferred))
        #expect(!TypingMode.auto.usesDirectTyping(frontmost: "app.other", directApps: preferred))
        #expect(!TypingMode.auto.usesDirectTyping(frontmost: nil, directApps: preferred))
        #expect(!TypingMode.paste.usesDirectTyping(frontmost: "app.type", directApps: preferred))
        #expect(TypingMode.type.usesDirectTyping(frontmost: "app.other", directApps: preferred))
    }

    @Test func voiceShortcutUsesAnsiCodesAndExactModifiers() {
        #expect(VoiceKeyCombo.resolve("shift+cmd+k") == HotkeyChord(command: true, shift: true, keyCode: 40))
        #expect(VoiceKeyCombo.resolve("ctrl+alt+f20") == HotkeyChord(option: true, control: true, keyCode: 90))
        #expect(VoiceKeyCombo.resolve("delete")?.keyCode == 117)
        #expect(VoiceKeyCombo.resolve("backspace")?.keyCode == 51)
        #expect(VoiceKeyCombo.resolve("cmd+0")?.keyCode == 29)
    }

    @Test(arguments: ["", "k", "f5", "cmd+cmd+a", "cmd++a", "+left", "cmd+f21", "cmd+f01", "meta+v", "alt+đ", "Cmd+a", "cmd+ a", "shift+ctrl+"])
    func rejectsUnsupportedCombos(_ combo: String) {
        #expect(VoiceKeyCombo.resolve(combo) == nil)
    }

    @Test func learnsOnlyTheReplacementInThePastedRange() throws {
        let field = "👩🏽‍💻 trước {x} sau"
        let range = (field as NSString).range(of: "{x}")
        let scope = try #require(PastedTextScope(field: field, selectedUTF16: range, inserted: "đi plôi"))
        #expect(scope.pastedPortion(in: "👩🏽‍💻 trước đi plôi sau") == "đi plôi")
        #expect(scope.pastedPortion(in: "👩🏽‍💻 trước deploy sau") == "deploy")
        #expect(scope.pastedPortion(in: "👩🏽‍💻 trước deploy after") == nil)
        #expect(PastedTextScope(field: field, selectedUTF16: NSRange(location: 1, length: 0), inserted: "x") == nil)
    }
}

@Suite struct RecordingOutputPolicyTests {
    @Test func unknownOrSilentOutputIsNotChanged() {
        #expect(RecordingOutputPolicy.reducedVolume(nil) == nil)
        #expect(RecordingOutputPolicy.reducedVolume(0) == nil)
        #expect(RecordingOutputPolicy.reducedVolume(.nan) == nil)
    }

    @Test func restoresOnlyOwnVolumeNotAUsersLaterChange() throws {
        let original: Float = 0.75
        let applied = try #require(RecordingOutputPolicy.reducedVolume(original))
        #expect(applied > 0 && applied < original)
        #expect(RecordingOutputPolicy.restoreVolume(original: original, applied: applied, current: applied) == original)
        #expect(RecordingOutputPolicy.restoreVolume(original: original, applied: applied, current: 0.8) == nil)
        #expect(RecordingOutputPolicy.restoreVolume(original: original, applied: applied, current: nil) == nil)
    }
}
