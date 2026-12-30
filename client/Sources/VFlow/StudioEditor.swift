import AppKit
@preconcurrency import AVFoundation
import UniformTypeIdentifiers
import VFlowCore

/// Thư viện bản quay và trình dựng đang mở, dùng chung cho mục "Quay màn hình" và lượt quay vừa dừng.
@MainActor
final class StudioController: ObservableObject {
    let library = StudioLibrary()
    @Published private(set) var editor: StudioEditor?
    @Published private(set) var loading = false
    @Published var problem: String?
    private unowned let app: AppController

    init(app: AppController) { self.app = app }

    func open(_ folder: StudioFolder) {
        guard editor?.folder != folder else { return }
        close()
        problem = nil
        loading = true
        Task {
            defer { loading = false }
            do { editor = StudioEditor(app: app, folder: folder, project: try await folder.load(style: library.defaultStyle), library: library) }
            catch { problem = error.localizedDescription }
        }
    }

    func importMovie(_ url: URL) {
        problem = nil
        loading = true
        Task {
            do {
                let folder = try await library.importMovie(url)
                loading = false
                open(folder)
            } catch {
                loading = false
                problem = error.localizedDescription
            }
        }
    }

    func close() {
        editor?.stop()
        editor = nil
        library.refresh()
    }
}

/// Dự án đang dựng: giữ bản chỉnh sửa, hoàn tác, bản xem trước và lượt xuất.
@MainActor
final class StudioEditor: ObservableObject {
    enum Track: CaseIterable { case zoom, scene, mask, text
        var title: String {
            switch self {
            case .zoom: "Zoom"
            case .scene: "Bố cục"
            case .mask: "Vùng che"
            case .text: "Chữ"
            }
        }
    }
    enum Selection: Equatable { case clip(UUID), item(Track, UUID) }
    struct Span: Identifiable, Equatable { let id: UUID, start: Double, end: Double, title: String }

    let folder: StudioFolder
    let input: StudioInput?
    let player = AVPlayer()
    private let app: AppController
    private let library: StudioLibrary
    @Published private(set) var project: StudioProject
    @Published private(set) var timeline: StudioTimeline
    @Published var selection: Selection?
    /// Giờ của bản dựng.
    @Published private(set) var playhead = 0.0
    @Published private(set) var playing = false
    /// Việc dài đang chạy: tên và phần đã xong.
    @Published private(set) var busy: (title: String, progress: Double)?
    @Published var notice: (text: String, file: URL?)?

    private var undoStack: [StudioProject] = [], redoStack: [StudioProject] = []
    private var lastChange: (key: String, at: Date)?
    private var assembly: StudioAssembly?
    private var look: StudioLook?
    private var building: Task<Void, Never>?
    private var saving: Task<Void, Never>?
    private var work: Task<Void, Never>?
    private var observer: Any?
    private var endObserver: NSObjectProtocol?

    init(app: AppController, folder: StudioFolder, project: StudioProject, library: StudioLibrary) {
        self.app = app
        self.folder = folder
        self.project = project
        self.library = library
        timeline = project.timeline
        input = folder.loadInput()
        player.actionAtItemEnd = .pause
        observer = player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 30), queue: .main) { [weak self] time in
            MainActor.assumeIsolated {
                guard let self, self.playing else { return }
                self.playhead = min(time.seconds, self.timeline.duration)
                if self.player.timeControlStatus == .paused { self.playing = false }
            }
        }
        rebuild()
    }

    func stop() {
        saving?.cancel()
        work?.cancel()
        building?.cancel()
        player.pause()
        if let observer { player.removeTimeObserver(observer) }
        observer = nil
        player.replaceCurrentItem(with: nil)
        save()
    }

    // MARK: Sửa

    var canUndo: Bool { !undoStack.isEmpty }
    var canRedo: Bool { !redoStack.isEmpty }
    /// Mốc của bản quay gốc ở đầu phát.
    var sourceTime: Double { timeline.locate(playhead)?.source ?? 0 }

    /// `key`: các lần sửa liền nhau cùng khoá (đang kéo một thanh trượt) gộp thành một bước hoàn tác.
    func change(_ key: String, _ edit: (inout StudioProject) -> Void) {
        var next = project
        edit(&next)
        guard next != project else { return }
        if lastChange?.key != key || Date().timeIntervalSince(lastChange?.at ?? .distantPast) > 1 {
            undoStack.append(project)
            if undoStack.count > 100 { undoStack.removeFirst() }
        }
        lastChange = (key, Date())
        redoStack = []
        apply(next)
    }

    func undo() {
        guard let previous = undoStack.popLast() else { return }
        redoStack.append(project)
        lastChange = nil
        apply(previous)
    }

    func redo() {
        guard let next = redoStack.popLast() else { return }
        undoStack.append(project)
        lastChange = nil
        apply(next)
    }

    private func apply(_ next: StudioProject) {
        let old = project
        project = next
        if old.clips != next.clips { timeline = next.timeline }
        playhead = min(playhead, timeline.duration)
        if let selection, !exists(selection) { self.selection = nil }
        if old.clips != next.clips || old.music != next.music { rebuild() } else { refresh() }
        saving?.cancel()
        saving = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(600))
            if !Task.isCancelled { self?.save() }
        }
    }

    private func save() {
        do { try folder.save(project) } catch { notice = ("Chưa lưu được dự án: \(error.localizedDescription)", nil) }
    }

    private func exists(_ selection: Selection) -> Bool {
        switch selection {
        case .clip(let id): project.clips.contains { $0.id == id }
        case .item(let track, let id): spans(track).contains { $0.id == id }
        }
    }

    // MARK: Các đoạn trên dòng thời gian

    func spans(_ track: Track) -> [Span] {
        switch track {
        case .zoom: project.zooms.map { Span(id: $0.id, start: $0.start, end: $0.end, title: String(format: "%.1f×", $0.amount)) }
        case .scene: project.scenes.map { Span(id: $0.id, start: $0.start, end: $0.end, title: $0.layout.title) }
        case .mask: project.masks.map { Span(id: $0.id, start: $0.start, end: $0.end, title: $0.style.title) }
        case .text: project.texts.map { Span(id: $0.id, start: $0.start, end: $0.end, title: $0.text) }
        }
    }

    /// Hai zoom, hoặc hai bố cục, không được chồng nhau: kẹp vào khoảng trống giữa hai hàng xóm.
    func setSpan(_ track: Track, _ id: UUID, start: Double, end: Double) {
        var low = 0.0, high = project.duration
        if track == .zoom || track == .scene, let current = spans(track).first(where: { $0.id == id }) {
            for other in spans(track) where other.id != id {
                if other.end <= current.start + 0.001 { low = max(low, other.end) }
                if other.start >= current.end - 0.001 { high = min(high, other.start) }
            }
        }
        let start = min(max(start, low), high - 0.2), end = max(min(end, high), start + 0.2)
        func update<T: StudioSegment>(_ items: inout [T]) {
            guard let index = items.firstIndex(where: { $0.id == id }) else { return }
            (items[index].start, items[index].end) = (start, end)
        }
        change("span-\(id)") { project in
            switch track {
            case .zoom: update(&project.zooms)
            case .scene: update(&project.scenes)
            case .mask: update(&project.masks)
            case .text: update(&project.texts)
            }
        }
    }

    func add(_ track: Track) {
        let start = sourceTime
        var end = min(project.duration, start + 3)
        if track == .zoom || track == .scene {
            guard !spans(track).contains(where: { $0.start <= start && start < $0.end }) else { return notice = ("Chỗ này đã có một đoạn \(track.title.lowercased()).", nil) }
            end = spans(track).map(\.start).filter { $0 > start }.min().map { min(end, $0) } ?? end
        }
        guard end - start >= 0.2 else { return notice = ("Không đủ chỗ ở đây. Dời đầu phát lại phía trước.", nil) }
        let id: UUID
        switch track {
        case .zoom: let item = StudioZoom(start: start, end: end, focus: input == nil ? StudioPoint(x: 0.5, y: 0.5) : nil); id = item.id; change("thêm") { $0.zooms.append(item) }
        case .scene: let item = StudioScene(start: start, end: end); id = item.id; change("thêm") { $0.scenes.append(item) }
        case .mask: let item = StudioMask(start: start, end: end); id = item.id; change("thêm") { $0.masks.append(item) }
        case .text: let item = StudioText(start: start, end: end); id = item.id; change("thêm") { $0.texts.append(item) }
        }
        lastChange = nil
        selection = .item(track, id)
        // Chữ và zoom hiện dần: nhích đầu phát vào trong để thấy ngay thứ vừa thêm.
        if track == .text || track == .zoom { seek(playhead + 0.4) }
    }

    func split() {
        change("cắt") { $0.split(at: playhead) }
        lastChange = nil
    }

    func deleteSelection() {
        guard let selection else { return }
        change("xoá") { project in
            switch selection {
            case .clip(let id): project.removeClip(id)
            case .item(.zoom, let id): project.zooms.removeAll { $0.id == id }
            case .item(.scene, let id): project.scenes.removeAll { $0.id == id }
            case .item(.mask, let id): project.masks.removeAll { $0.id == id }
            case .item(.text, let id): project.texts.removeAll { $0.id == id }
            }
        }
        lastChange = nil
    }

    func automaticZooms() {
        guard let input else { return }
        let zooms = StudioZoom.automatic(clicks: input.clicks.map(\.time), duration: project.duration)
        guard !zooms.isEmpty else { return notice = ("Bản quay này không có cú bấm chuột nào để zoom theo.", nil) }
        change("tự zoom") { $0.zooms = zooms }
    }

    // MARK: Phát

    func togglePlay() {
        if playing {
            player.pause()
            playing = false
        } else {
            if playhead >= timeline.duration - 0.05 { seek(0) }
            playing = true
            player.play()
        }
    }

    func seek(_ time: Double) {
        playhead = min(max(0, time), timeline.duration)
        player.seek(to: CMTime(seconds: min(playhead, max(0, timeline.duration - 0.02)), preferredTimescale: 60000), toleranceBefore: .zero, toleranceAfter: .zero)
    }

    /// Xem trước ở 720p cho nhẹ; tỉ lệ mọi thứ y như bản xuất.
    private func makeLook() -> StudioLook {
        let look = StudioLook(project: project, folder: folder, input: input, canvas: project.canvasSize(shortEdge: 720), previous: look)
        self.look = look
        return look
    }

    private func rebuild() {
        building?.cancel()
        let project = project, folder = folder
        building = Task { [weak self] in
            do {
                let assembly = try await StudioAssembly(project: project, folder: folder)
                guard !Task.isCancelled, let self else { return }
                self.assembly = assembly
                let item = AVPlayerItem(asset: assembly.composition)
                item.audioTimePitchAlgorithm = .spectral
                item.videoComposition = assembly.video(self.makeLook(), fps: 60)
                item.audioMix = assembly.audio(self.project)
                self.player.pause()
                self.playing = false
                self.player.replaceCurrentItem(with: item)
                self.seek(self.playhead)
            } catch {
                if !Task.isCancelled { self?.notice = (error.localizedDescription, nil) }
            }
        }
    }

    private func refresh() {
        guard let assembly, let item = player.currentItem else { return }
        item.videoComposition = assembly.video(makeLook(), fps: 60)
        item.audioMix = assembly.audio(project)
    }

    /// Khung gốc của màn hình (chưa zoom, chưa nền) để chọn điểm nhìn và vùng che.
    func screenFrame(at source: Double) async -> CGImage? {
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: folder.screen))
        generator.maximumSize = CGSize(width: 640, height: 640)
        generator.requestedTimeToleranceBefore = CMTime(value: 1, timescale: 2)
        return try? await generator.image(at: CMTime(seconds: source, preferredTimescale: 600)).image
    }

    // MARK: Phụ đề

    func makeCaptions() {
        run("Đang chép lời") { [folder, app] progress in
            let cues = try await app.fileJobs.transcribe(folder.screen, progress)
            guard !cues.isEmpty else { throw ConvertFailure("Không nghe thấy lời nói nào.") }
            // Model trả cả đoạn dài; chia ngắn để sửa và cắt được từng câu.
            self.change("phụ đề") { $0.cues = SubtitleText.split(cues, maxCharacters: 60) }
        }
    }

    func translateCaptions(to language: TranslationTarget) {
        let cues = project.cues
        run("Đang dịch") { [app] _ in
            let translated = try await app.fileJobs.translate(cues, to: language)
            self.change("dịch") { $0.cues = translated }
        }
    }

    var canTranslate: Bool { app.canTranslate }

    /// Bỏ khỏi phim đúng phần đang nói câu này.
    func cutFootage(of cue: TranscriptCue) {
        change("cắt câu") { $0.cut(from: Double(cue.startMs) / 1000, to: Double(cue.endMs) / 1000) }
        lastChange = nil
    }

    // MARK: Nền, nhạc, kiểu

    func chooseBackground() {
        choose([.image], "Chọn ảnh nền") { url in
            let files = FileManager.default
            try files.createDirectory(at: StudioFolder.backgrounds, withIntermediateDirectories: true)
            let copy = OutputName.available(in: StudioFolder.backgrounds, base: url.deletingPathExtension().lastPathComponent, ext: url.pathExtension) { files.fileExists(atPath: $0.path) }
            try files.copyItem(at: url, to: copy)
            self.change("nền") { $0.style.background = .image(copy.lastPathComponent) }
        }
    }

    func chooseMusic() {
        choose([.audio], "Chọn nhạc nền") { [folder] url in
            let files = FileManager.default
            let copy = OutputName.available(in: folder.url, base: url.deletingPathExtension().lastPathComponent, ext: url.pathExtension) { files.fileExists(atPath: $0.path) }
            try files.copyItem(at: url, to: copy)
            self.change("nhạc") { $0.music = copy.lastPathComponent }
        }
    }

    private func choose(_ types: [UTType], _ message: String, then use: @escaping @MainActor (URL) throws -> Void) {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = types
        panel.message = message
        panel.begin { [weak self] response in
            MainActor.assumeIsolated {
                guard response == .OK, let url = panel.url else { return }
                do { try use(url) } catch { self?.notice = (error.localizedDescription, nil) }
            }
        }
    }

    func keepStyleForNewRecordings() {
        library.defaultStyle = project.style
        notice = ("Bản quay mới sẽ dùng kiểu này.", nil)
    }

    // MARK: Xuất

    func export(_ options: StudioExport.Options) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = project.name
        panel.allowedContentTypes = [options.format == .gif ? .gif : .mpeg4Movie]
        panel.directoryURL = StudioFolder.root
        panel.canCreateDirectories = true
        panel.begin { [weak self] response in
            MainActor.assumeIsolated {
                guard let self, response == .OK, let url = panel.url else { return }
                if self.playing { self.togglePlay() }
                let project = self.project, folder = self.folder
                self.run("Đang xuất") { progress in
                    try await StudioExport.run(project: project, folder: folder, options: options, to: url, progress: progress)
                    self.notice = ("Đã xuất \(url.lastPathComponent).", url)
                }
            }
        }
    }

    func cancelWork() { work?.cancel() }

    private func run(_ title: String, _ body: @escaping @MainActor (@escaping FileConverter.Progress) async throws -> Void) {
        guard busy == nil else { return }
        busy = (title, 0)
        notice = nil
        work = Task { [weak self] in
            do {
                try await body { value in
                    Task { @MainActor in
                        guard let self, let busy = self.busy, value - busy.progress >= 0.01 else { return }
                        self.busy = (busy.title, min(1, value))
                    }
                }
            } catch {
                if !Task.isCancelled { self?.notice = (FileTranscribeExport.errorText(error), nil) }
            }
            self?.busy = nil
        }
    }
}
