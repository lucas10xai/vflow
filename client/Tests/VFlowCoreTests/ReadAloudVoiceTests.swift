import Testing
@testable import VFlowCore

@Suite struct ReadAloudVoiceTests {
    @Test func prefersHigherQualityWithinDetectedLanguageOnly() {
        let candidates: [ReadAloudVoice.Candidate] = [
            .init(id: "english-premium", language: "en-US", quality: 3),
            .init(id: "vietnamese-default", language: "vi-VN", quality: 1),
            .init(id: "vietnamese-enhanced", language: "vi-VN", quality: 2),
            .init(id: "english-enhanced", language: "en-GB", quality: 2),
        ]
        let language = ReadAloudVoice.language(for: "Chào bạn", preferred: "en-US")
        #expect(language == "vi-VN")
        #expect(ReadAloudVoice.best(language: language, candidates: candidates)?.id == "vietnamese-enhanced")
        #expect(ReadAloudVoice.best(language: "vi-VN", candidates: [candidates[0]]) == nil)
        #expect(ReadAloudVoice.best(language: "en_GB", candidates: candidates)?.id == "english-premium")
    }

    @Test func languageChangesWhenSelectedTextChanges() {
        #expect(ReadAloudVoice.language(for: "This is a short English sentence about recording a meeting.", preferred: "vi-VN") == "en")
        #expect(ReadAloudVoice.language(for: "Tôi vừa ghi âm xong.", preferred: "en-GB") == "vi-VN")
    }
}
