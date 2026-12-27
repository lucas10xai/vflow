import AppIntents
import Foundation
import VFlowCore

@MainActor
enum AppShortcutRouter {
    static weak var controller: AppController?

    static func run(_ command: UrlCommand) throws {
        guard let controller else { throw ShortcutError.appNotReady }
        controller.urlCommandRouter.run(command)
    }

    private enum ShortcutError: Error, CustomLocalizedStringResourceConvertible {
        case appNotReady
        var localizedStringResource: LocalizedStringResource { "vflow chưa khởi động xong. Hãy thử lại." }
    }
}

struct StartDictationIntent: AppIntent {
    static let title: LocalizedStringResource = "Bắt đầu đọc chính tả"
    static let openAppWhenRun = true
    @MainActor func perform() async throws -> some IntentResult { try AppShortcutRouter.run(.start); return .result() }
}

struct StopDictationIntent: AppIntent {
    static let title: LocalizedStringResource = "Dừng đọc chính tả"
    static let openAppWhenRun = true
    @MainActor func perform() async throws -> some IntentResult { try AppShortcutRouter.run(.stop); return .result() }
}

struct ToggleDictationIntent: AppIntent {
    static let title: LocalizedStringResource = "Bật hoặc dừng đọc chính tả"
    static let openAppWhenRun = true
    @MainActor func perform() async throws -> some IntentResult { try AppShortcutRouter.run(.toggle); return .result() }
}

struct CancelDictationIntent: AppIntent {
    static let title: LocalizedStringResource = "Huỷ lượt đọc chính tả"
    static let openAppWhenRun = true
    @MainActor func perform() async throws -> some IntentResult { try AppShortcutRouter.run(.cancel); return .result() }
}

struct ScreenshotIntent: AppIntent {
    static let title: LocalizedStringResource = "Chụp màn hình"
    static let openAppWhenRun = true
    @MainActor func perform() async throws -> some IntentResult { try AppShortcutRouter.run(.screenshot); return .result() }
}

struct TalkDrawIntent: AppIntent {
    static let title: LocalizedStringResource = "Vẽ và nói"
    static let openAppWhenRun = true
    @MainActor func perform() async throws -> some IntentResult { try AppShortcutRouter.run(.draw); return .result() }
}

struct ScreenRecordIntent: AppIntent {
    static let title: LocalizedStringResource = "Quay màn hình"
    static let openAppWhenRun = true
    @MainActor func perform() async throws -> some IntentResult { try AppShortcutRouter.run(.record); return .result() }
}

struct MeetingIntent: AppIntent {
    static let title: LocalizedStringResource = "Ghi cuộc họp"
    static let openAppWhenRun = true
    @MainActor func perform() async throws -> some IntentResult { try AppShortcutRouter.run(.meeting); return .result() }
}

struct QuickNoteIntent: AppIntent {
    static let title: LocalizedStringResource = "Ghi nhanh vào Obsidian"
    static let openAppWhenRun = true
    @MainActor func perform() async throws -> some IntentResult { try AppShortcutRouter.run(.note); return .result() }
}

struct ReadAloudIntent: AppIntent {
    static let title: LocalizedStringResource = "Đọc to"
    static let openAppWhenRun = true
    @MainActor func perform() async throws -> some IntentResult { try AppShortcutRouter.run(.read); return .result() }
}

struct VFlowShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: StartDictationIntent(), phrases: ["Bắt đầu đọc chính tả với \(.applicationName)"], shortTitle: "Bắt đầu nói", systemImageName: "mic")
        AppShortcut(intent: StopDictationIntent(), phrases: ["Dừng đọc chính tả với \(.applicationName)"], shortTitle: "Dừng nói", systemImageName: "stop")
        AppShortcut(intent: ToggleDictationIntent(), phrases: ["Bật tắt đọc chính tả với \(.applicationName)"], shortTitle: "Bật/tắt đọc chính tả", systemImageName: "waveform")
        AppShortcut(intent: CancelDictationIntent(), phrases: ["Huỷ đọc chính tả với \(.applicationName)"], shortTitle: "Huỷ lượt nói", systemImageName: "xmark")
        AppShortcut(intent: ScreenshotIntent(), phrases: ["Chụp màn hình với \(.applicationName)"], shortTitle: "Chụp màn hình", systemImageName: "camera.viewfinder")
        AppShortcut(intent: TalkDrawIntent(), phrases: ["Vẽ và nói với \(.applicationName)"], shortTitle: "Vẽ và nói", systemImageName: "pencil.line")
        AppShortcut(intent: ScreenRecordIntent(), phrases: ["Quay màn hình với \(.applicationName)"], shortTitle: "Quay màn hình", systemImageName: "record.circle")
        AppShortcut(intent: MeetingIntent(), phrases: ["Ghi cuộc họp với \(.applicationName)"], shortTitle: "Ghi cuộc họp", systemImageName: "person.2")
        AppShortcut(intent: ReadAloudIntent(), phrases: ["Đọc to với \(.applicationName)"], shortTitle: "Đọc to", systemImageName: "speaker.wave.2")
    }
}
