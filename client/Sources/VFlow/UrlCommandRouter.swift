import Foundation
import VFlowCore

@MainActor
final class UrlCommandRouter {
    private unowned let app: AppController

    init(app: AppController) { self.app = app }

    func handle(_ url: URL) {
        guard let command = UrlCommand(url: url) else { return }
        run(command)
    }

    func run(_ command: UrlCommand) {
        switch command {
        case .start: app.startDictation()
        case .stop: app.stopDictation()
        case .toggle: app.toggleDictation()
        case .cancel: app.cancelDictation()
        case .screenshot: app.startScreenshot()
        case .draw: app.toggleTalkDraw()
        case .record: app.toggleScreenRecord()
        case .meeting: app.toggleMeeting()
        case .read: app.toggleReadAloud()
        case .note: app.toggleQuickNote()
        }
    }
}
