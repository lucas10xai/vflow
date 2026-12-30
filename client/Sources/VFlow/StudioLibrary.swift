import AppKit
@preconcurrency import AVFoundation
import VFlowCore

/// Một dự án là một thư mục: bản quay gốc không bao giờ bị sửa, mọi chỉnh sửa nằm ở `du-an.json`.
struct StudioFolder: Hashable, Sendable {
    static let fileExtension = "vflowquay"
    static let root = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Movies/vflow", isDirectory: true)
    static let backgrounds = root.appendingPathComponent("Nền", isDirectory: true)

    let url: URL
    /// Chuẩn hoá để cùng một thư mục luôn bằng nhau, có hay không có dấu gạch cuối.
    init(url: URL) { self.url = URL(fileURLWithPath: url.path, isDirectory: true) }

    var screen: URL { url.appendingPathComponent("man-hinh.mp4") }
    var camera: URL { url.appendingPathComponent("webcam.mp4") }
    var input: URL { url.appendingPathComponent("thao-tac.json") }
    var project: URL { url.appendingPathComponent("du-an.json") }
    /// Ghi lúc bắt đầu quay, để lượt quay bị ngắt giữa chừng vẫn mở được.
    var recording: URL { url.appendingPathComponent("quay.json") }
    func cursor(_ index: Int) -> URL { url.appendingPathComponent("con-tro-\(index).png") }
    var name: String { url.deletingPathExtension().lastPathComponent }

    struct Recording: Codable { var microphone: Bool, systemAudio: Bool }

    static func create(named name: String) throws -> StudioFolder {
        let files = FileManager.default
        try files.createDirectory(at: root, withIntermediateDirectories: true)
        let url = OutputName.available(in: root, base: name, ext: fileExtension) { files.fileExists(atPath: $0.path) }
        try files.createDirectory(at: url, withIntermediateDirectories: false)
        return StudioFolder(url: url)
    }

    static func dateName(_ prefix: String) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH.mm.ss"
        return "\(prefix) \(formatter.string(from: Date()))"
    }

    // MARK: Đọc, ghi

    func loadInput() -> StudioInput? { (try? Data(contentsOf: input)).flatMap { try? JSONDecoder().decode(StudioInput.self, from: $0) } }

    func save(_ project: StudioProject) throws { try JSONEncoder().encode(project).write(to: self.project, options: .atomic) }

    /// Mở dự án; bản quay chưa dựng lần nào thì tạo dự án mới với các đoạn zoom theo cú bấm.
    func load(style: StudioStyle) async throws -> StudioProject {
        if let data = try? Data(contentsOf: project) {
            do { return try JSONDecoder().decode(StudioProject.self, from: data) }
            catch { throw ConvertFailure("Không đọc được dự án này. Có thể nó được tạo bởi bản vflow mới hơn.") }
        }
        let asset = AVURLAsset(url: screen)
        guard let track = try await asset.loadTracks(withMediaType: .video).first else { throw ConvertFailure("Không có bản quay màn hình trong dự án.") }
        let (size, transform) = try await track.load(.naturalSize, .preferredTransform)
        let duration = try await asset.load(.duration).seconds, sounds = try await asset.loadTracks(withMediaType: .audio).count
        guard duration > 0 else { throw ConvertFailure("Bản quay trống.") }
        let shown = CGRect(origin: .zero, size: size).applying(transform)
        let recorded = (try? Data(contentsOf: recording)).flatMap { try? JSONDecoder().decode(Recording.self, from: $0) }
        let created = (try? url.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? Date()
        var project = StudioProject(name: name, createdAt: created, width: Int(abs(shown.width)), height: Int(abs(shown.height)), duration: duration,
                                    hasCamera: FileManager.default.fileExists(atPath: camera.path),
                                    hasMicrophone: recorded?.microphone == true && sounds > 0,
                                    hasSystemAudio: sounds > (recorded?.microphone == true ? 1 : 0), style: style)
        if let input = loadInput() { project.zooms = StudioZoom.automatic(clicks: input.clicks.map(\.time), duration: duration) }
        try save(project)
        return project
    }
}

@MainActor
final class StudioLibrary: ObservableObject {
    struct Entry: Identifiable, Equatable {
        let folder: StudioFolder
        let date: Date
        var id: URL { folder.url }
    }

    private static let styleKey = "studioStyle"
    @Published private(set) var entries: [Entry] = []

    func refresh() {
        let found = (try? FileManager.default.contentsOfDirectory(at: StudioFolder.root, includingPropertiesForKeys: [.creationDateKey])) ?? []
        entries = found.filter { $0.pathExtension == StudioFolder.fileExtension }.map(StudioFolder.init)
            .filter { FileManager.default.fileExists(atPath: $0.screen.path) }
            .map { Entry(folder: $0, date: (try? $0.url.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? .distantPast) }
            .sorted { $0.date > $1.date }
    }

    /// Kiểu dùng cho bản quay mới.
    var defaultStyle: StudioStyle {
        get { UserDefaults.standard.data(forKey: Self.styleKey).flatMap { try? JSONDecoder().decode(StudioStyle.self, from: $0) } ?? .init() }
        set { if let data = try? JSONEncoder().encode(newValue) { UserDefaults.standard.set(data, forKey: Self.styleKey) } }
    }

    /// Dựng một video có sẵn. Chép vào dự án (cùng ổ đĩa thì macOS không tốn thêm chỗ) để tệp gốc dời đi vẫn mở được.
    func importMovie(_ url: URL) async throws -> StudioFolder {
        let folder = try StudioFolder.create(named: url.deletingPathExtension().lastPathComponent)
        do {
            if ["mp4", "m4v"].contains(url.pathExtension.lowercased()) {
                try await Blocking.run { try FileManager.default.copyItem(at: url, to: folder.screen) }
            } else {
                try await MediaExport.rewrap(url, to: folder.screen) { _ in }
            }
            _ = try await folder.load(style: defaultStyle)
        } catch {
            try? FileManager.default.removeItem(at: folder.url)
            throw error
        }
        refresh()
        return folder
    }

    func trash(_ entry: Entry) {
        NSWorkspace.shared.recycle([entry.folder.url]) { [weak self] _, _ in Task { @MainActor in self?.refresh() } }
    }
}

/// Ghi đường đi con trỏ, hình con trỏ, cú bấm và phím tắt trong lúc quay. Không ghi chữ gõ thường (xem `StudioInput.keyLabel`).
@MainActor
final class StudioInputRecorder {
    /// Vùng đang quay theo toạ độ màn hình gốc trên-trái; đổi theo khi cửa sổ được quay bị dời.
    private let area: () -> CGRect?
    /// Đổi giờ hệ thống sang giờ của bản quay; `nil` khi đang tạm dừng.
    private let mediaTime: (Double) -> Double?
    private let folder: StudioFolder
    private var input: StudioInput
    private var frame: CGRect
    private var monitors: [Any] = []
    private var timer: Timer?
    private var tick = 0
    private var cursorIDs: [Data: Int] = [:]

    init?(folder: StudioFolder, keys: Bool, area: @escaping () -> CGRect?, mediaTime: @escaping (Double) -> Double?) {
        guard let frame = area(), frame.width > 0, frame.height > 0 else { return nil }
        self.folder = folder
        self.area = area
        self.mediaTime = mediaTime
        self.frame = frame
        input = StudioInput(pointWidth: frame.width)
        let mask: NSEvent.EventTypeMask = keys ? [.leftMouseDown, .rightMouseDown, .keyDown] : [.leftMouseDown, .rightMouseDown]
        // Chỉ nghe ngoài vflow: bấm nút của bảng điều khiển quay không phải nội dung cần dựng.
        if let monitor = NSEvent.addGlobalMonitorForEvents(matching: mask, handler: { [weak self] event in
            MainActor.assumeIsolated { self?.receive(event) }
        }) { monitors.append(monitor) }
        let timer = Timer(timeInterval: 1 / 60, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.sample() } }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    private func sample() {
        tick += 1
        if tick % 15 == 0, let frame = area(), frame.width > 0, frame.height > 0 { self.frame = frame }
        guard let time = mediaTime(ProcessInfo.processInfo.systemUptime), let point = position() else { return }
        if input.moves.last.map({ $0.x != point.x || $0.y != point.y }) ?? true { input.moves.append(.init(time: time, x: point.x, y: point.y)) }
        if tick % 6 == 0 { sampleCursor(at: time) }
        if tick % 1200 == 0 { save() } // app chết giữa chừng thì chỉ mất tối đa 20 giây thao tác
    }

    private func position() -> StudioPoint? {
        guard let location = CGEvent(source: nil)?.location else { return nil }
        return StudioPoint(x: (location.x - frame.minX) / frame.width, y: (location.y - frame.minY) / frame.height)
    }

    private func receive(_ event: NSEvent) {
        guard let time = mediaTime(event.timestamp) else { return }
        if event.type == .keyDown {
            guard !event.isARepeat, let label = StudioInput.keyLabel(characters: event.charactersIgnoringModifiers, keyCode: event.keyCode,
                                                                     command: event.modifierFlags.contains(.command), control: event.modifierFlags.contains(.control),
                                                                     option: event.modifierFlags.contains(.option), shift: event.modifierFlags.contains(.shift)) else { return }
            input.keys.append(.init(time: time, label: label))
        } else if let point = position(), (0...1).contains(point.x), (0...1).contains(point.y) {
            input.clicks.append(.init(time: time, x: point.x, y: point.y))
        }
    }

    private func sampleCursor(at time: Double) {
        guard let cursor = NSCursor.currentSystem, let data = cursor.image.tiffRepresentation else { return }
        let index: Int
        if let known = cursorIDs[data] { index = known }
        else {
            var frame = CGRect(origin: .zero, size: CGSize(width: cursor.image.size.width * 4, height: cursor.image.size.height * 4))
            guard let image = cursor.image.cgImage(forProposedRect: &frame, context: nil, hints: nil), let png = ScreenshotRenderer.pngData(image) else { return }
            index = input.cursors.count
            guard (try? png.write(to: folder.cursor(index))) != nil else { return }
            cursorIDs[data] = index
            input.cursors.append(.init(width: cursor.image.size.width, height: cursor.image.size.height, hotX: cursor.hotSpot.x, hotY: cursor.hotSpot.y))
        }
        if input.shapes.last?.cursor != index { input.shapes.append(.init(time: time, cursor: index)) }
    }

    private func save() {
        guard let data = try? JSONEncoder().encode(input) else { return }
        try? data.write(to: folder.input, options: .atomic)
    }

    func finish() {
        timer?.invalidate()
        timer = nil
        monitors.forEach(NSEvent.removeMonitor)
        monitors = []
        save()
    }
}
