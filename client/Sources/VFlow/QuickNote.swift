import EventKit
import Foundation
import VFlowCore

/// Ghi một câu vào nhật ký Obsidian qua engine, rồi tạo Lời nhắc nếu câu có hẹn giờ.
@MainActor
enum QuickNote {
    static func save(_ text: String, session: URLSession, port: Int, token: String) async -> OverlayState {
        let saved: SavedNote
        do {
            let (data, response) = try await session.data(for: EngineAPI.noteRequest(port: port, token: token, text: text))
            switch EngineAPI.parseNote(status: (response as? HTTPURLResponse)?.statusCode ?? 0, data: data) {
            case .success(let note): saved = note
            case .failure(let error): return .error(ErrorText.message(error))
            }
        } catch {
            return .error(ErrorText.message(.network(error.localizedDescription)))
        }
        let written = "Đã ghi vào \((saved.relativePath as NSString).lastPathComponent)"
        guard let reminder = saved.reminder, let due = reminder.dueComponents else { return .notice(written) }
        if let problem = await remind(reminder.title, due: due) { return .notice("\(written) · \(problem)") }
        return .notice("\(written) · nhắc lúc \(reminder.dueText)")
    }

    /// `nil` = đã tạo.
    private static func remind(_ title: String, due: DateComponents) async -> String? {
        let store = EKEventStore()
        guard (try? await store.requestFullAccessToReminders()) == true else { return "chưa có quyền Lời nhắc" }
        guard let list = store.defaultCalendarForNewReminders() else { return "chưa có danh sách Lời nhắc" }
        let item = EKReminder(eventStore: store)
        item.title = title
        item.calendar = list
        item.dueDateComponents = due
        if let date = Calendar.current.date(from: due) { item.addAlarm(EKAlarm(absoluteDate: date)) }
        do {
            try store.save(item, commit: true)
            return nil
        } catch {
            return "không tạo được Lời nhắc"
        }
    }
}
