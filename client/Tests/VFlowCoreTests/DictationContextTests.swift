import Foundation
import Testing
@testable import VFlowCore

@Suite struct DictationContextTests {
    private func decoded(_ context: CursorContext) throws -> [String: String] {
        var value = try #require(context.headerValue).replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        value += String(repeating: "=", count: (4 - value.count % 4) % 4)
        let data = try #require(Data(base64Encoded: value))
        return try #require(try JSONSerialization.jsonObject(with: data) as? [String: String])
    }

    @Test func headerCarriesVietnameseTextUnchanged() throws {
        #expect(try decoded(CursorContext(before: "Chào chị Hạnh,\n", after: "", previous: "deploy đi")) ==
                ["before": "Chào chị Hạnh,\n", "after": "", "previous": "deploy đi"])
        #expect(CursorContext().headerValue == nil, "không có gì thì không gửi header")
    }

    /// Engine từ chối cả yêu cầu nếu vượt trần tính theo UTF-16, nên không được đếm theo ký tự.
    @Test func longTextKeepsTheSideNextToTheCursorWithinUTF16Limits() throws {
        let sent = try decoded(CursorContext(before: String(repeating: "😀", count: 900) + "cuối", after: "đầu" + String(repeating: "😀", count: 400)))
        #expect(sent["before"]!.utf16.count <= 1000 && sent["before"]!.hasSuffix("cuối"))
        #expect(sent["after"]!.utf16.count <= 300 && sent["after"]!.hasPrefix("đầu"))
    }

    @Test(arguments: [
        ("Gửi báo cáo thứ sáu.", "Gửi báo cáo thứ năm.", 4, "năm."),
        ("Xong rồi.", "Xong rồi.", 0, ""),
        ("Câu một. Câu hai.", "Câu một.", 9, ""),
        ("deploy đi", "", 9, ""),
        ("đường", "đường dài", 0, " dài"),
    ])
    func editTouchesOnlyWhatChanged(old: String, new: String, deletions: Int, insertion: String) {
        let plan = EditPlan(from: old, to: new)
        #expect(plan.deletions == deletions && plan.insertion == insertion)
        #expect(String(old.dropLast(plan.deletions)) + plan.insertion == new)
    }

    @Test func onlyASafeRecentInsertionInTheSameAppCanBeEdited() throws {
        let last = try #require(LastInsertion(text: "deploy lên staging", pid: 7, actions: [], at: 100))
        #expect(last.isEditable(pid: 7, at: 120))
        #expect(!last.isEditable(pid: 7, at: 131), "quá 30 giây")
        #expect(!last.isEditable(pid: 8, at: 101), "ứng dụng khác")
        #expect(!last.isEditable(pid: nil, at: 101))
        #expect(LastInsertion(text: "một\nhai", pid: 7, actions: [], at: 0) == nil, "nhiều dòng: terminal thu gọn thành thẻ")
        #expect(LastInsertion(text: "xong", pid: 7, actions: ["enter"], at: 0) == nil, "câu đã gửi đi")
        #expect(LastInsertion(text: String(repeating: "a", count: 601), pid: 7, actions: [], at: 0) == nil)
    }

    @Test func movedCursorBlocksDeletionButUnreadableFieldsDoNot() throws {
        let last = try #require(LastInsertion(text: "câu hai", pid: 1, actions: [], at: 0))
        #expect(!last.cursorMoved(before: "câu một câu hai", after: ""))
        #expect(last.cursorMoved(before: "câu một", after: " câu hai"))
        #expect(last.cursorMoved(before: "câu hai và thêm", after: ""))
        #expect(!last.cursorMoved(before: nil, after: nil))
        #expect(!last.cursorMoved(before: "", after: ""), "terminal phơi ô trống")
    }

    @Test func savedNoteReadsLocalDueTime() throws {
        let body = Data(#"{"path":"/v/2026-12-27.md","relative_path":"nk/2026-12-27.md","line":"- 14:05 x","reminder":{"title":"Gọi khách","due":"2026-12-28T15:05"}}"#.utf8)
        let note = try EngineAPI.parseNote(status: 200, data: body).get()
        #expect(note.relativePath == "nk/2026-12-27.md")
        #expect(note.reminder?.dueComponents == DateComponents(year: 2026, month: 12, day: 28, hour: 15, minute: 5))
        #expect(note.reminder?.dueText == "15:05 28/12")
        let plain = try EngineAPI.parseNote(status: 200, data: Data(#"{"path":"/a","relative_path":"a","line":"x","reminder":null}"#.utf8)).get()
        #expect(plain.reminder == nil)
    }
}
