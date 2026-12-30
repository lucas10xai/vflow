import AppKit
import SwiftUI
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
    enum Effect: Equatable { case operation(FileOperation), action(FileAction) }

    let effect: Effect
    let title: String
    let symbol: String?
    var id: String { title }

    static func choices(_ mode: WheelMode, for urls: [URL], capabilities: ConversionCapabilities) -> [WheelChoice] {
        switch mode {
        case .convert: ConvertTarget.available(for: urls, capabilities: capabilities).map { .init(effect: .operation(.convert($0)), title: $0.title, symbol: nil) }
        case .tools: FileTool.available(for: urls, capabilities: capabilities).map { .init(effect: .operation(.tool($0)), title: $0.title, symbol: $0.symbol) }
        case .actions: FileAction.allCases.map { .init(effect: .action($0), title: $0.title, symbol: $0.symbol) }
        }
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
            guard pasteboard.changeCount != pasteboardAtMouseDown, pasteboard.types?.contains(.fileURL) == true else { return }
            open()
        }
    }

    private func open() {
        let model = WheelModel(capabilities: jobs.capabilities)
        let panel = WheelPanel(model: model) { [weak self] choice, urls in
            guard let self else { return }
            close()
            switch choice.effect {
            case .operation(let operation): jobs.run(operation, on: urls)
            case .action(let action): actions.perform(action, on: urls)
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

    private func close() {
        release?.invalidate()
        release = nil
        panel?.orderOut(nil)
        panel = nil
    }
}

@MainActor
final class WheelModel: ObservableObject {
    let capabilities: ConversionCapabilities
    @Published var mode = WheelMode.convert { didSet { refresh() } }
    @Published var urls: [URL] = [] { didSet { refresh() } }
    @Published private(set) var choices: [WheelChoice] = []
    @Published var selected: Int?

    init(capabilities: ConversionCapabilities) { self.capabilities = capabilities }

    private func refresh() {
        selected = nil
        choices = urls.isEmpty ? [] : WheelChoice.choices(mode, for: urls, capabilities: capabilities)
    }
}

private final class WheelPanel: NSPanel {
    static let side = CGFloat(WheelGeometry.outerRadius * 2 + 24)
    let model: WheelModel

    init(model: WheelModel, onDrop: @escaping (WheelChoice, [URL]) -> Void) {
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
    private let onDrop: (WheelChoice, [URL]) -> Void

    init(model: WheelModel, onDrop: @escaping (WheelChoice, [URL]) -> Void) {
        self.model = model
        self.onDrop = onDrop
        super.init(frame: NSRect(x: 0, y: 0, width: WheelPanel.side, height: WheelPanel.side))
        let hosting = NSHostingView(rootView: WheelView(model: model))
        hosting.frame = bounds
        addSubview(hosting)
        registerForDraggedTypes([.fileURL])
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
        model.urls = sender.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        return track(sender)
    }

    override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation { track(sender) }
    override func draggingExited(_ sender: (any NSDraggingInfo)?) { model.selected = nil }
    override func prepareForDragOperation(_ sender: any NSDraggingInfo) -> Bool { model.selected != nil }

    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        guard let index = model.selected, model.choices.indices.contains(index) else { return false }
        let choice = model.choices[index], urls = model.urls
        // Trả lời Finder trước rồi mới làm, để lượt kéo khép lại ngay.
        DispatchQueue.main.async { [onDrop] in onDrop(choice, urls) }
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
