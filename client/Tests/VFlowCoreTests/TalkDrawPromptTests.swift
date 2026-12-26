import Testing
import VFlowCore

@Suite struct TalkDrawPromptTests {
    @Test func timedSegmentsReferToMarksByTimeNotArrayPosition() {
        let first = TalkDrawMark(number: 1, timeMs: 700)
        let second = TalkDrawMark(number: 2, timeMs: 4600)
        let third = TalkDrawMark(number: 3, timeMs: 5200)
        let rows = TalkDrawPrompt.match(marks: [first, second, third], speech: [
            TalkDrawSpeech(text: "Sửa hai chỗ này.", time: 4500...5400),
            TalkDrawSpeech(text: "Đổi màu chỗ ban đầu.", time: 300...650),
            TalkDrawSpeech(text: "Câu ở xa mọi nét.", time: 9000...9500),
        ])
        #expect(rows.map(\.marks) == [[second, third], [first], []])
        #expect(rows.allSatisfy { !$0.usedOrder })
    }

    @Test func fallbackUsesOnlyUnmatchedMarksAndLabelsTheGuess() {
        let marks = [TalkDrawMark(number: 1, timeMs: 0), TalkDrawMark(number: 2, timeMs: 5000), TalkDrawMark(number: 3, timeMs: 6000)]
        let prompt = TalkDrawPrompt.build(marks: marks, speech: [
            TalkDrawSpeech(text: "Tăng lên 2.5 điểm. Xóa mục sau! Giữ nguyên tiêu đề."),
            TalkDrawSpeech(text: "Tô lại phần này.", time: 4950...5050),
        ])
        #expect(prompt.contains("① (theo thứ tự): Tăng lên 2.5 điểm."))
        #expect(prompt.contains("③ (theo thứ tự): Xóa mục sau!"))
        #expect(prompt.contains("Không gắn số: Giữ nguyên tiêu đề."))
        #expect(prompt.contains("②: Tô lại phần này."))
        #expect(!prompt.contains("② (theo thứ tự)"))
        #expect(prompt.contains("không có mốc thời gian"))
    }

    @Test func promptDoesNotInventSpeechForNumberedDrawings() {
        let prompt = TalkDrawPrompt.build(marks: [.init(number: 20, timeMs: 100), .init(number: 21, timeMs: 200)], speech: [])
        #expect(prompt.contains("⑳: chưa có lời đi kèm."))
        #expect(prompt.contains("(21): chưa có lời đi kèm."))
        #expect(!prompt.contains("Liên kết theo mốc"))
    }
}
