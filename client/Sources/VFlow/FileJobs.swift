import AppKit
import SwiftUI
import VFlowCore

/// Hàng đợi đổi tệp, dùng chung cho vòng chọn và mục "Đổi tệp". Chạy lần lượt từng lượt.
@MainActor
final class FileJobs: ObservableObject {
    struct Job: Identifiable {
        enum Phase { case waiting, running, finished, cancelled }

        let id = UUID()
        let operation: FileOperation
        let sources: [URL]
        var phase = Phase.waiting
        var done = 0
        var results: [URL] = []
        var problems: [String] = []

        var subject: String { sources.count == 1 ? sources[0].lastPathComponent : "\(sources.count) tệp" }
        var isActive: Bool { phase == .waiting || phase == .running }
        var status: String {
            switch phase {
            case .waiting: return "Đang chờ"
            case .running: return sources.count > 1 ? "Đang làm \(min(done + 1, sources.count))/\(sources.count)" : "Đang làm…"
            case .cancelled: return "Đã huỷ"
            case .finished:
                guard let problem = problems.first else { return results.count == 1 ? results[0].lastPathComponent : "Xong \(results.count) tệp" }
                return results.isEmpty && problems.count == 1 ? problem : "Xong \(results.count), lỗi \(problems.count): \(problem)"
            }
        }
    }

    private static let kept = 20
    @Published private(set) var jobs: [Job] = [] // mới nhất đứng đầu
    private(set) var capabilities = ConversionCapabilities()
    private unowned let app: AppController
    private var tasks: [UUID: Task<Void, Never>] = [:]
    private var last: Task<Void, Never>?
    private lazy var toast = FileJobToast(jobs: self)

    init(app: AppController) { self.app = app }

    func detectCapabilities() async { capabilities = await FileConverter.detected.value }

    func run(_ operation: FileOperation, on urls: [URL]) {
        let job = Job(operation: operation, sources: urls)
        jobs.insert(job, at: 0)
        if jobs.count > Self.kept, let old = jobs.lastIndex(where: { !$0.isActive }) { jobs.remove(at: old) }
        let previous = last
        let task = Task { [weak self] in
            await previous?.value
            await self?.perform(job)
        }
        tasks[job.id] = task
        last = task
        if !OffscreenRender.enabled { toast.show(job.id) }
    }

    func cancel(_ id: UUID) {
        tasks[id]?.cancel()
        if let index = jobs.firstIndex(where: { $0.id == id }), jobs[index].phase == .waiting { jobs[index].phase = .cancelled }
    }

    func cancelAll() { tasks.values.forEach { $0.cancel() } }

    func reveal(_ job: Job) { NSWorkspace.shared.activateFileViewerSelecting(job.results) }

    private func perform(_ job: Job) async {
        defer { tasks[job.id] = nil }
        guard !Task.isCancelled else { return update(job.id) { $0.phase = .cancelled } }
        update(job.id) { $0.phase = .running }
        let converter = FileConverter(capabilities: capabilities) { [weak self] url in
            guard let self else { throw CancellationError() }
            return try await transcribe(url)
        }
        let batches = FileConverter.isBatch(job.operation, count: job.sources.count) ? [job.sources] : job.sources.map { [$0] }
        for batch in batches {
            do {
                let result = try await converter.perform(job.operation, on: batch)
                update(job.id) { $0.results.append(result) }
            } catch {
                if Task.isCancelled { return update(job.id) { $0.phase = .cancelled } }
                let reason = FileTranscribeExport.errorText(error)
                update(job.id) { $0.problems.append(batches.count > 1 ? "\(batch[0].lastPathComponent): \(reason)" : reason) }
            }
            update(job.id) { $0.done += 1 }
        }
        update(job.id) { $0.phase = .finished }
    }

    private func update(_ id: UUID, _ change: (inout Job) -> Void) {
        guard let index = jobs.firstIndex(where: { $0.id == id }) else { return }
        change(&jobs[index])
    }

    /// Đi chung hàng đợi với mục Tệp âm thanh để model không phải chép hai tệp cùng lúc.
    private func transcribe(_ url: URL) async throws -> [TranscriptCue] {
        let queue = app.fileTranscriptions
        guard let id = queue.enqueue([url]) else { throw ConvertFailure("Không mở được tệp.") }
        defer { queue.remove(id) }
        while true {
            try await Task.sleep(for: .milliseconds(300))
            guard let item = queue.items.first(where: { $0.id == id }) else { throw CancellationError() }
            switch item.phase {
            case .done: return item.cues
            case .failed(let reason): throw ConvertFailure(reason)
            case .cancelled: throw CancellationError()
            case .queued, .running: break
            }
        }
    }
}

/// Thẻ nhỏ ở góc dưới phải báo tiến độ của lượt mới nhất; xong thì tự ẩn, lỗi thì ở lại lâu hơn.
@MainActor
private final class FileJobToast {
    private final class Host: NSHostingView<FileJobToastView> {
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    }

    private unowned let jobs: FileJobs
    private var panel: NSPanel?
    private var hiding: Task<Void, Never>?

    init(jobs: FileJobs) { self.jobs = jobs }

    func show(_ id: UUID) {
        close()
        let host = Host(rootView: FileJobToastView(jobs: jobs, id: id, close: { [weak self] in self?.close() }))
        let area = (NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main)?.visibleFrame ?? .zero
        let size = host.fittingSize
        let panel = NSPanel(contentRect: NSRect(x: area.maxX - size.width - 18, y: area.minY + 18, width: size.width, height: size.height),
                            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.level = .statusBar
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        panel.contentView = host
        panel.orderFrontRegardless()
        self.panel = panel
        hiding = Task { [weak self, weak jobs] in
            while jobs?.jobs.first(where: { $0.id == id })?.isActive == true {
                do { try await Task.sleep(for: .milliseconds(300)) } catch { return }
            }
            let failed = jobs?.jobs.first { $0.id == id }?.problems.isEmpty == false
            do { try await Task.sleep(for: .seconds(failed ? 12 : 5)) } catch { return }
            self?.close()
        }
    }

    func close() {
        hiding?.cancel()
        panel?.orderOut(nil)
        panel?.contentView = nil
        panel = nil
    }
}

private struct FileJobToastView: View {
    @ObservedObject var jobs: FileJobs
    let id: UUID
    let close: () -> Void

    var body: some View {
        if let job = jobs.jobs.first(where: { $0.id == id }) {
            FileJobRow(job: job, jobs: jobs)
                .frame(width: 330)
                .padding(Theme.Spacing.md)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .onTapGesture(perform: close)
        }
    }
}

/// Một dòng trong danh sách lượt đổi, dùng cả ở thẻ báo tiến độ và trong cửa sổ chính.
struct FileJobRow: View {
    let job: FileJobs.Job
    let jobs: FileJobs

    var body: some View {
        HStack(spacing: Theme.Spacing.md) {
            Group {
                if job.isActive { ProgressView().controlSize(.small) }
                else { Image(systemName: symbol).foregroundStyle(job.problems.isEmpty ? Theme.accentText : Theme.warningText) }
            }
            .frame(width: 20)
            VStack(alignment: .leading, spacing: 2) {
                Text("\(job.operation.title): \(job.subject)").font(.callout.weight(.medium)).lineLimit(1).truncationMode(.middle)
                Text(job.status).font(.caption).foregroundStyle(.secondary).lineLimit(3).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: Theme.Spacing.sm)
            if job.isActive {
                Button("Huỷ") { jobs.cancel(job.id) }
            } else if !job.results.isEmpty {
                Button("Xem") { jobs.reveal(job) }.help("Hiện trong Finder")
            }
        }
        .controlSize(.small)
        .accessibilityElement(children: .contain)
    }

    private var symbol: String {
        job.phase == .cancelled ? "xmark.circle" : job.problems.isEmpty ? "checkmark.circle.fill" : "exclamationmark.triangle"
    }
}

/// Các thao tác không tạo tệp mới bằng cách đổi định dạng.
@MainActor
final class FileActions {
    private let shelf: FileShelf

    /// `onShelfDrag`: gọi liên tục khi đang kéo tệp ra khỏi khay.
    init(onShelfDrag: @escaping @MainActor () -> Void) { shelf = FileShelf(onDrag: onShelfDrag) }

    func perform(_ action: FileAction, on urls: [URL]) {
        switch action {
        case .airDrop:
            NSSharingService(named: .sendViaAirDrop)?.perform(withItems: urls)
        case .shelf:
            shelf.add(urls)
        case .copy:
            NSPasteboard.general.clearContents()
            NSPasteboard.general.writeObjects(urls as [NSURL])
        case .copyPath:
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(urls.map(\.path).joined(separator: "\n"), forType: .string)
        case .copyTo, .moveTo:
            relocate(urls, move: action == .moveTo)
        case .terminal:
            var isDirectory: ObjCBool = false
            guard let first = urls.first, let terminal = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Terminal") else { return }
            FileManager.default.fileExists(atPath: first.path, isDirectory: &isDirectory)
            NSWorkspace.shared.open([isDirectory.boolValue ? first : first.deletingLastPathComponent()], withApplicationAt: terminal, configuration: NSWorkspace.OpenConfiguration())
        }
    }

    private func relocate(_ urls: [URL], move: Bool) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.prompt = move ? "Chuyển tới đây" : "Chép tới đây"
        panel.message = urls.count == 1 ? urls[0].lastPathComponent : "\(urls.count) tệp"
        NSApp.activate()
        panel.begin { response in
            guard response == .OK, let folder = panel.url else { return }
            Task {
                do {
                    try await Blocking.run {
                        let files = FileManager.default
                        for url in urls {
                            let ext = url.pathExtension, base = ext.isEmpty ? url.lastPathComponent : url.deletingPathExtension().lastPathComponent
                            guard !move || url.deletingLastPathComponent().standardizedFileURL != folder.standardizedFileURL else { continue }
                            let target = OutputName.available(in: folder, base: base, ext: ext) { files.fileExists(atPath: $0.path) }
                            if move { try files.moveItem(at: url, to: target) } else { try files.copyItem(at: url, to: target) }
                        }
                    }
                } catch {
                    NSAlert(error: error).runModal()
                }
            }
        }
    }
}

/// Khay để tạm: giữ các tệp trong một thẻ nổi, lát nữa kéo cả chồng ra chỗ khác. Chỉ giữ đường dẫn, không chép tệp.
@MainActor
private final class FileShelf {
    private var panel: NSPanel?
    private var view: ShelfView?
    private let onDrag: @MainActor () -> Void

    init(onDrag: @escaping @MainActor () -> Void) { self.onDrag = onDrag }

    func add(_ urls: [URL]) {
        if let view { return view.files += urls.filter { !view.files.contains($0) } }
        let view = ShelfView(files: urls, onDrag: onDrag) { [weak self] in self?.close() }
        let mouse = NSEvent.mouseLocation
        let panel = NSPanel(contentRect: NSRect(x: mouse.x - 70, y: mouse.y - 60, width: 140, height: 120),
                            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.level = .floating
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        panel.contentView = view
        panel.orderFrontRegardless()
        self.panel = panel
        self.view = view
    }

    private func close() {
        panel?.orderOut(nil)
        panel = nil
        view = nil
    }
}

private final class ShelfView: NSVisualEffectView, NSDraggingSource {
    var files: [URL] { didSet { refresh() } }
    private let onDrag: @MainActor () -> Void
    private let onClose: () -> Void
    private let icon = NSImageView()
    private let label = NSTextField(labelWithString: "")
    private var dragging = false

    init(files: [URL], onDrag: @escaping @MainActor () -> Void, onClose: @escaping () -> Void) {
        self.files = files
        self.onDrag = onDrag
        self.onClose = onClose
        super.init(frame: NSRect(x: 0, y: 0, width: 140, height: 120))
        material = .hudWindow
        state = .active
        wantsLayer = true
        layer?.cornerRadius = Theme.cardCornerRadius
        layer?.masksToBounds = true
        icon.frame = NSRect(x: 38, y: 42, width: 64, height: 64)
        icon.imageScaling = .scaleProportionallyUpOrDown
        label.frame = NSRect(x: 8, y: 14, width: 124, height: 18)
        label.alignment = .center
        label.lineBreakMode = .byTruncatingMiddle
        label.font = .systemFont(ofSize: 11)
        let close = NSButton(image: NSImage(systemSymbolName: "xmark.circle.fill", accessibilityDescription: "Đóng khay") ?? NSImage(), target: self, action: #selector(closeShelf))
        close.isBordered = false
        close.frame = NSRect(x: 6, y: 96, width: 18, height: 18)
        [icon, label, close].forEach(addSubview)
        refresh()
    }

    required init?(coder: NSCoder) { fatalError("không dùng") }

    private func refresh() {
        icon.image = files.first.map { NSWorkspace.shared.icon(forFile: $0.path) }
        label.stringValue = files.count == 1 ? files[0].lastPathComponent : "\(files.count) tệp"
        toolTip = files.map(\.lastPathComponent).joined(separator: "\n")
    }

    @objc private func closeShelf() { onClose() }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { super.hitTest(point).map { $0 is NSButton ? $0 : self } }
    override func mouseDown(with event: NSEvent) {}

    override func mouseDragged(with event: NSEvent) {
        guard !dragging else { return }
        dragging = true
        let items = files.enumerated().map { index, url in
            let item = NSDraggingItem(pasteboardWriter: url as NSURL)
            let offset = CGFloat(min(index, 4)) * 4
            item.setDraggingFrame(icon.frame.offsetBy(dx: offset, dy: -offset), contents: NSWorkspace.shared.icon(forFile: url.path))
            return item
        }
        beginDraggingSession(with: items, event: event, source: self)
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation { [.copy, .move, .link, .generic] }

    func draggingSession(_ session: NSDraggingSession, movedTo screenPoint: NSPoint) { onDrag() }

    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        dragging = false
        if operation != [] { onClose() }
    }
}
