import AppKit
import SwiftUI
import UniformTypeIdentifiers
import VFlowCore

enum WheelMode: CaseIterable {
    case convert, tools, actions

    var title: String {
        switch self {
        case .convert: "Đổi sang"
        case .tools: "Công cụ"
        case .actions: "Thao tác"
        }
    }

    var keySymbol: String {
        switch self {
        case .convert: "⇧"
        case .tools: "⌘"
        case .actions: "⌃"
        }
    }

    /// Phím vừa được bấm thêm so với lần trước.
    init?(pressed: NSEvent.ModifierFlags) {
        if pressed.contains(.shift) { self = .convert }
        else if pressed.contains(.command) { self = .tools }
        else if pressed.contains(.control) { self = .actions }
        else { return nil }
    }
}

struct WheelChoice: Identifiable, Equatable {
    enum Effect: Equatable {
        case run(FileRecipe), action(FileAction)
        /// Mở màn hình cho người dùng làm tiếp.
        case open(FileTool)
    }

    let effect: Effect
    let title: String
    let symbol: String?
    /// Công thức do người dùng đặt tên nên có thể trùng tên với ô có sẵn; chúng dùng mã riêng.
    let id: String

    private init(effect: Effect, title: String, symbol: String?, id: String? = nil) {
        self.effect = effect
        self.title = title
        self.symbol = symbol
        self.id = id ?? title
    }

    static func choices(_ mode: WheelMode, for urls: [URL], capabilities: ConversionCapabilities, preferences: FileConvertPreferences) -> [WheelChoice] {
        switch mode {
        case .convert:
            recipes(for: urls, capabilities: capabilities, preferences: preferences).prefix(FileConvertPreferences.wheelRecipes)
                + ConvertTarget.available(for: urls, capabilities: capabilities).map { .init(effect: .run(FileRecipe(.convert($0))), title: $0.title, symbol: nil) }
        case .tools:
            FileTool.available(for: urls, capabilities: capabilities).map { tool in
                guard let operation = tool.operation(preferences) else { return .init(effect: .open(tool), title: tool.title, symbol: tool.symbol) }
                return .init(effect: .run(FileRecipe(operation)), title: operation.title, symbol: tool.symbol)
            }
        case .actions: FileAction.allCases.map { .init(effect: .action($0), title: $0.title, symbol: $0.symbol) }
        }
    }

    static func recipes(for urls: [URL], capabilities: ConversionCapabilities, preferences: FileConvertPreferences) -> [WheelChoice] {
        preferences.recipes.filter { $0.accepts(urls, capabilities: capabilities) }.map { .init(effect: .run($0), title: $0.name, symbol: "wand.and.stars", id: $0.id.uuidString) }
    }
}

/// Vòng chọn hiện quanh con trỏ khi đang kéo tệp mà chạm ⇧. Chỉ ⇧ mở vòng: ⌘ và ⌃ lúc kéo đã có nghĩa riêng trong Finder
/// (chuyển, tạo bí danh), nên chúng chỉ đổi vòng khi vòng đã mở.
@MainActor
final class FileWheel {
    private let jobs: FileJobs
    /// Khi chính vflow là nguồn kéo (khay để tạm), macOS không gửi sự kiện phím cho app, nên phải tự hỏi trạng thái phím.
    private lazy var actions = FileActions { [weak self] in self?.flagsChanged(NSEvent.modifierFlags) }
    private var monitors: [Any] = []
    private var flags: NSEvent.ModifierFlags = []
    /// Bảng kéo thả lúc nhấn chuột: khác đi nghĩa là một lượt kéo mới đã bắt đầu.
    private var pasteboardAtMouseDown = NSPasteboard(name: .drag).changeCount
    private var panel: WheelPanel?
    private var release: Timer?

    init(jobs: FileJobs) { self.jobs = jobs }

    var enabled = false {
        didSet {
            guard enabled != oldValue else { return }
            if enabled { start() } else { stop() }
        }
    }

    private func start() {
        Task { await jobs.detectCapabilities() }
        let handle: @MainActor (NSEvent) -> Void = { [weak self] event in
            if event.type == .leftMouseDown { self?.pasteboardAtMouseDown = NSPasteboard(name: .drag).changeCount }
            else { self?.flagsChanged(event.modifierFlags) }
        }
        let mask: NSEvent.EventTypeMask = [.leftMouseDown, .flagsChanged]
        monitors = [
            NSEvent.addGlobalMonitorForEvents(matching: mask) { event in MainActor.assumeIsolated { handle(event) } },
            NSEvent.addLocalMonitorForEvents(matching: mask) { event in
                MainActor.assumeIsolated { handle(event) }
                return event
            },
        ].compactMap { $0 }
    }

    private func stop() {
        monitors.forEach(NSEvent.removeMonitor)
        monitors = []
        close()
    }

    private func flagsChanged(_ now: NSEvent.ModifierFlags) {
        let pressed = now.subtracting(flags)
        flags = now
        guard NSEvent.pressedMouseButtons & 1 == 1, let mode = WheelMode(pressed: pressed) else { return }
        if let panel {
            panel.model.mode = mode
        } else if mode == .convert {
            let pasteboard = NSPasteboard(name: .drag)
            guard pasteboard.changeCount != pasteboardAtMouseDown, DraggedImport.canRead(pasteboard) else { return }
            open()
        }
    }

    private func open() {
        let model = WheelModel(capabilities: jobs.capabilities, preferences: jobs.preferences)
        let panel = WheelPanel(model: model) { [weak self] choice, urls, pending in
            guard let self else { return }
            close()
            guard let pending else { return perform(choice, urls, imported: nil) }
            Task {
                do {
                    let files = try await pending.files()
                    // Việc không tạo tệp mới cần một tệp ở lại: chuyển ra Downloads trước.
                    if case .run = choice.effect { self.perform(choice, files, imported: pending.folder) }
                    else { self.perform(choice, try pending.keep(files), imported: nil) }
                } catch {
                    pending.discard()
                    self.jobs.report(FileRecipe(name: choice.title, steps: []), urls, problem: error.localizedDescription)
                }
            }
        }
        self.panel = panel
        panel.show(at: NSEvent.mouseLocation)
        // Thả ngoài vòng thì vòng không được báo gì, nên tự canh lúc nút chuột nhả ra.
        let release = Timer(timeInterval: 0.08, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { if NSEvent.pressedMouseButtons & 1 == 0 { self?.close() } }
        }
        RunLoop.main.add(release, forMode: .common)
        self.release = release
    }

    private func perform(_ choice: WheelChoice, _ urls: [URL], imported: URL?) {
        switch choice.effect {
        case .run(let recipe): jobs.run(recipe, on: urls, imported: imported)
        case .action(let action): actions.perform(action, on: urls)
        case .open(let tool): if let url = urls.first { jobs.open(tool, url) }
        }
    }

    private func close() {
        release?.invalidate()
        release = nil
        panel?.orderOut(nil)
        panel = nil
    }
}

/// Ảnh hay tệp kéo từ trình duyệt, Photos, ứng dụng chat: chưa có tệp trên đĩa, phải xin nguồn kéo ghi ra.
@MainActor
final class DraggedImport {
    private static let images: [(NSPasteboard.PasteboardType, String)] = [(.png, "png"), (.init("public.jpeg"), "jpg"), (.tiff, "tiff")]
    static let types: [NSPasteboard.PasteboardType] = [.fileURL] + NSFilePromiseReceiver.readableDraggedTypes.map { .init($0) } + images.map(\.0)

    static func canRead(_ pasteboard: NSPasteboard) -> Bool { pasteboard.availableType(from: types) != nil }

    static func localFiles(_ pasteboard: NSPasteboard) -> [URL] {
        pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
    }

    /// Tên giữ chỗ có đúng phần mở rộng, đủ để vòng biết mời những gì trước khi tệp thật về tới.
    static func placeholders(_ pasteboard: NSPasteboard) -> [URL] {
        let promised = receivers(pasteboard).flatMap(\.fileTypes).map { UTType($0)?.preferredFilenameExtension ?? UTType(filenameExtension: $0)?.preferredFilenameExtension ?? "" }
        let extensions = promised.isEmpty ? images.first { pasteboard.availableType(from: [$0.0]) != nil }.map { [$0.1] } ?? [] : promised
        return extensions.map { URL(fileURLWithPath: "/ảnh kéo vào").appendingPathExtension($0) }
    }

    private static func receivers(_ pasteboard: NSPasteboard) -> [NSFilePromiseReceiver] {
        pasteboard.readObjects(forClasses: [NSFilePromiseReceiver.self]) as? [NSFilePromiseReceiver] ?? []
    }

    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("vflow-keo-\(UUID().uuidString)", isDirectory: true)
    private let promised: AsyncStream<Result<URL, any Error>>
    private let expected: Int
    private var image: (data: Data, ext: String)?

    /// Phải gọi ngay trong lúc thả: sau đó bảng kéo thả không còn đọc được nữa.
    init(_ pasteboard: NSPasteboard) {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let (stream, arrival) = AsyncStream<Result<URL, any Error>>.makeStream()
        promised = stream
        var count = 0
        for receiver in Self.receivers(pasteboard) {
            receiver.receivePromisedFiles(atDestination: folder, options: [:], operationQueue: OperationQueue()) { @Sendable url, error in
                arrival.yield(error.map { .failure($0) } ?? .success(url))
            }
            count += max(1, receiver.fileNames.count)
        }
        expected = count
        for (type, ext) in Self.images {
            if let data = pasteboard.data(forType: type) { image = (data, ext); break }
        }
        Task { // nguồn kéo im lặng thì không chờ mãi
            try? await Task.sleep(for: .seconds(60))
            arrival.finish()
        }
    }

    func files() async throws -> [URL] {
        var files: [URL] = [], failure: (any Error)?, count = 0
        if expected > 0 {
            for await result in promised {
                switch result {
                case .success(let url): files.append(url)
                case .failure(let error): failure = error
                }
                count += 1
                if count == expected { break }
            }
        }
        if !files.isEmpty { return files }
        guard let image else { throw failure ?? ConvertFailure("Nguồn kéo không gửi tệp nào.") }
        let time = Date.now.formatted(.verbatim("\(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased)).\(minute: .twoDigits).\(second: .twoDigits)", timeZone: .current, calendar: .current))
        let url = folder.appendingPathComponent("Ảnh kéo vào \(time).\(image.ext)")
        try image.data.write(to: url)
        return [url]
    }

    func keep(_ files: [URL]) throws -> [URL] {
        defer { discard() }
        let downloads = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask)[0]
        return try files.map { file in
            let target = OutputName.available(in: downloads, base: file.deletingPathExtension().lastPathComponent, ext: file.pathExtension) { FileManager.default.fileExists(atPath: $0.path) }
            try FileManager.default.moveItem(at: file, to: target)
            return target
        }
    }

    func discard() { try? FileManager.default.removeItem(at: folder) }
}

@MainActor
final class WheelModel: ObservableObject {
    let capabilities: ConversionCapabilities
    let preferences: FileConvertPreferences
    @Published var mode = WheelMode.convert { didSet { refresh() } }
    @Published var urls: [URL] = [] { didSet { refresh() } }
    @Published private(set) var choices: [WheelChoice] = []
    @Published var selected: Int?

    init(capabilities: ConversionCapabilities, preferences: FileConvertPreferences) {
        self.capabilities = capabilities
        self.preferences = preferences
    }

    private func refresh() {
        selected = nil
        choices = urls.isEmpty ? [] : WheelChoice.choices(mode, for: urls, capabilities: capabilities, preferences: preferences)
    }
}

private final class WheelPanel: NSPanel {
    static let side = CGFloat(WheelGeometry.outerRadius * 2 + 24)
    let model: WheelModel

    init(model: WheelModel, onDrop: @escaping (WheelChoice, [URL], DraggedImport?) -> Void) {
        self.model = model
        super.init(contentRect: NSRect(x: 0, y: 0, width: Self.side, height: Self.side), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        level = .popUpMenu
        isOpaque = false
        backgroundColor = .clear
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        animationBehavior = .none
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        contentView = WheelDropView(model: model, onDrop: onDrop)
    }

    /// Tâm vòng ở con trỏ, đẩy vào trong nếu sát mép màn hình.
    func show(at point: NSPoint) {
        let bounds = NSScreen.screens.first { $0.frame.contains(point) }?.visibleFrame ?? NSRect(origin: point, size: .zero)
        let half = Self.side / 2
        setFrameOrigin(NSPoint(x: min(max(point.x - half, bounds.minX), bounds.maxX - Self.side),
                               y: min(max(point.y - half, bounds.minY), bounds.maxY - Self.side)))
        orderFrontRegardless()
    }
}

/// Nhận tệp đang kéo và biết con trỏ ở ô nào; phần vẽ là SwiftUI nằm dưới.
private final class WheelDropView: NSView {
    private let model: WheelModel
    private let onDrop: (WheelChoice, [URL], DraggedImport?) -> Void

    init(model: WheelModel, onDrop: @escaping (WheelChoice, [URL], DraggedImport?) -> Void) {
        self.model = model
        self.onDrop = onDrop
        super.init(frame: NSRect(x: 0, y: 0, width: WheelPanel.side, height: WheelPanel.side))
        let hosting = NSHostingView(rootView: WheelView(model: model))
        hosting.frame = bounds
        addSubview(hosting)
        registerForDraggedTypes(DraggedImport.types)
    }

    required init?(coder: NSCoder) { fatalError("không dùng") }

    private func track(_ info: any NSDraggingInfo) -> NSDragOperation {
        let point = convert(info.draggingLocation, from: nil)
        let index = WheelGeometry(count: model.choices.count).index(dx: point.x - bounds.midX, dy: point.y - bounds.midY)
        if index != model.selected {
            model.selected = index
            if index != nil { NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now) }
        }
        guard index != nil else { return [] }
        // ⌘/⌃ đang giữ làm nguồn kéo chỉ cho phép chuyển hoặc tạo bí danh; vòng chỉ đọc tệp nên nhận kiểu nào cũng được.
        let allowed = info.draggingSourceOperationMask
        return allowed.contains(.copy) ? .copy : allowed.contains(.generic) ? .generic : allowed.intersection(.link)
    }

    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
        let local = DraggedImport.localFiles(sender.draggingPasteboard)
        model.urls = local.isEmpty ? DraggedImport.placeholders(sender.draggingPasteboard) : local
        return track(sender)
    }

    override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation { track(sender) }
    override func draggingExited(_ sender: (any NSDraggingInfo)?) { model.selected = nil }
    override func prepareForDragOperation(_ sender: any NSDraggingInfo) -> Bool { model.selected != nil }

    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        guard let index = model.selected, model.choices.indices.contains(index) else { return false }
        let choice = model.choices[index], urls = model.urls
        let pending = DraggedImport.localFiles(sender.draggingPasteboard).isEmpty ? DraggedImport(sender.draggingPasteboard) : nil
        // Trả lời Finder trước rồi mới làm, để lượt kéo khép lại ngay.
        DispatchQueue.main.async { [onDrop] in onDrop(choice, urls, pending) }
        return true
    }
}

struct WheelView: View {
    @ObservedObject var model: WheelModel

    var body: some View {
        let geometry = WheelGeometry(count: model.choices.count)
        ZStack {
            Circle().fill(.regularMaterial)
                .overlay(Circle().strokeBorder(Color(nsColor: .separatorColor), lineWidth: 1))
                .frame(width: WheelGeometry.outerRadius * 2, height: WheelGeometry.outerRadius * 2)
                .shadow(color: .black.opacity(0.25), radius: 8, y: 2)
            ForEach(Array(model.choices.enumerated()), id: \.element.id) { index, choice in
                let angle = geometry.angle(of: index), selected = index == model.selected
                WheelSlice(center: angle, width: 2 * .pi / Double(max(1, model.choices.count)))
                    .fill(selected ? Theme.accent : Color.primary.opacity(0.06))
                VStack(spacing: 3) {
                    if let symbol = choice.symbol { Image(systemName: symbol).font(.system(size: 15)) }
                    Text(choice.title)
                        .font(.system(size: choice.symbol == nil ? 13 : 10, weight: .semibold))
                        .multilineTextAlignment(.center).lineLimit(2).minimumScaleFactor(0.8)
                }
                .foregroundStyle(selected ? Theme.textOnAccent : Color.primary)
                .frame(width: 62)
                .offset(x: sin(angle) * 102, y: -cos(angle) * 102)
            }
            center
        }
        .frame(width: WheelPanel.side, height: WheelPanel.side)
    }

    private var center: some View {
        VStack(spacing: 3) {
            Text(model.choices.isEmpty && !model.urls.isEmpty ? "Không đổi được" : model.mode.title)
                .font(.system(size: 11, weight: .semibold)).multilineTextAlignment(.center)
            Text(model.urls.count > 1 ? "\(model.urls.count) tệp" : model.urls.first?.pathExtension.uppercased() ?? "").font(.system(size: 10)).foregroundStyle(.secondary)
            HStack(spacing: 5) {
                ForEach(WheelMode.allCases, id: \.self) { mode in
                    Text(mode.keySymbol).font(.system(size: 11, weight: mode == model.mode ? .bold : .regular))
                        .foregroundStyle(mode == model.mode ? Theme.accentText : Color.secondary)
                }
            }
        }
        .frame(width: 80)
    }
}

/// Một múi của vòng, chừa khe nhỏ giữa các múi.
private struct WheelSlice: Shape {
    let center: Double
    let width: Double

    func path(in rect: CGRect) -> Path {
        let middle = CGPoint(x: rect.midX, y: rect.midY)
        let inner = WheelGeometry.innerRadius, outer = WheelGeometry.outerRadius - 6
        let gap = width >= 2 * .pi ? 0 : 2.0
        func angle(_ side: Double, radius: Double) -> Angle { .radians(center - .pi / 2 + side * (width / 2 - gap / radius)) }
        var path = Path()
        path.addArc(center: middle, radius: outer, startAngle: angle(-1, radius: outer), endAngle: angle(1, radius: outer), clockwise: false)
        path.addArc(center: middle, radius: inner, startAngle: angle(1, radius: inner), endAngle: angle(-1, radius: inner), clockwise: true)
        path.closeSubpath()
        return path
    }
}
