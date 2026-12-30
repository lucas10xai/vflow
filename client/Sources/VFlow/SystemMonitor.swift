import AppKit
import SwiftUI
import VFlowCore

/// Theo dõi tài nguyên máy. Chỉ đọc số liệu khi dê đang ở thanh menu hoặc có người đang xem bảng.
@MainActor
final class SystemMonitor: ObservableObject {
    static let interval: TimeInterval = 2
    /// Không ai xem bảng, chỉ còn dê chạy: đo thưa gấp đôi, mỗi lần đo lấp hai điểm của đồ thị để trục thời gian vẫn đúng.
    private static let unwatchedPoints = 2
    private var pointsPerSample: Int { watchers > 0 ? 1 : Self.unwatchedPoints }
    /// Ổ đĩa và pin đổi chậm, đọc thưa hơn và ngoài luồng chính.
    private static let slowEvery = 15

    @Published private(set) var cpu: CPULoad?
    @Published private(set) var memory: MemoryUsage?
    @Published private(set) var network: NetworkRate?
    @Published private(set) var disk: DiskUsage?
    @Published private(set) var battery: BatteryStatus?
    /// Độ bận chung, quyết định tốc độ của dê.
    var load: Double { RunnerPace.load(cpu: cpu?.total ?? 0, memory: memory?.fraction ?? 0) }

    @Published private(set) var cpuHistory = MetricHistory()
    @Published private(set) var memoryHistory = MetricHistory()
    @Published private(set) var receivedHistory = MetricHistory()
    @Published private(set) var sentHistory = MetricHistory()

    @Published var runnerEnabled: Bool {
        didSet {
            defaults.set(runnerEnabled, forKey: SystemMonitorPreferences.runnerKey)
            updateRunner()
        }
    }
    @Published var runnerText: RunnerText {
        didSet {
            defaults.set(runnerText.rawValue, forKey: SystemMonitorPreferences.textKey)
            runner?.update()
        }
    }

    private let defaults: UserDefaults
    private var openApp: @MainActor () -> Void = {}
    private var runner: RunnerItem?
    private var timer: Timer?
    private var watchers = 0
    private var ticksUntilSlow = 0
    private var slowTask: Task<Void, Never>?
    private var lastTicks: CPUTicks?
    private var lastNetwork: (counters: NetworkCounters, at: TimeInterval)?
    private var displayAsleep = false

    init(defaults: UserDefaults) {
        self.defaults = defaults
        runnerEnabled = defaults.bool(forKey: SystemMonitorPreferences.runnerKey)
        runnerText = SystemMonitorPreferences.text(from: defaults)
    }

    func start(openApp: @escaping @MainActor () -> Void) {
        self.openApp = openApp
        let center = NSWorkspace.shared.notificationCenter
        for (name, asleep) in [(NSWorkspace.screensDidSleepNotification, true), (NSWorkspace.screensDidWakeNotification, false)] {
            center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.displayAsleep = asleep
                    self?.updateTimer()
                }
            }
        }
        center.addObserver(forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.runner?.update() }
        }
        updateRunner()
    }

    func stop() {
        displayAsleep = true
        updateTimer()
        slowTask?.cancel()
        runner = nil
    }

    /// Giữ việc đọc số liệu chạy tới khi tác vụ gọi nó bị huỷ (view biến mất).
    func watch() async {
        watchers += 1
        ticksUntilSlow = 0
        updateTimer()
        defer {
            watchers -= 1
            updateTimer()
        }
        while !Task.isCancelled { try? await Task.sleep(for: .seconds(3600)) }
    }

    private func updateRunner() {
        if runnerEnabled, !OffscreenRender.enabled {
            if runner == nil { runner = RunnerItem(monitor: self) { [weak self] in self?.openApp() } }
        } else {
            runner = nil
        }
        updateTimer()
    }

    private func updateTimer() {
        guard !displayAsleep, watchers > 0 || runner != nil else {
            timer?.invalidate()
            timer = nil
            // Lần sau đo lại từ đầu: đồ thị không được nối liền qua khoảng nghỉ.
            lastTicks = nil
            lastNetwork = nil
            cpuHistory = MetricHistory()
            memoryHistory = MetricHistory()
            receivedHistory = MetricHistory()
            sentHistory = MetricHistory()
            return
        }
        let interval = Self.interval * Double(pointsPerSample)
        guard timer?.timeInterval != interval else {
            if watchers > 0, ticksUntilSlow == 0 { readSlow() }
            return
        }
        self.timer?.invalidate()
        let timer = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.sample() }
        }
        timer.tolerance = interval / 4
        RunLoop.main.add(timer, forMode: .common) // vẫn chạy khi menu đang mở
        self.timer = timer
        sample()
    }

    private func sample() {
        let points = pointsPerSample
        if let ticks = SystemSampler.cpuTicks() {
            if let load = lastTicks.flatMap(ticks.load(since:)) {
                cpu = load
                cpuHistory.append(load.total, points: points)
            }
            lastTicks = ticks
        }
        if let usage = SystemSampler.memory() {
            memory = usage
            memoryHistory.append(usage.fraction, points: points)
        }
        if let counters = SystemSampler.network() {
            let now = ProcessInfo.processInfo.systemUptime
            if let rate = lastNetwork.flatMap({ counters.rate(since: $0.counters, seconds: now - $0.at) }) {
                network = rate
                receivedHistory.append(rate.received, points: points)
                sentHistory.append(rate.sent, points: points)
            }
            lastNetwork = (counters, now)
        }
        // Đọc sẵn một lần để bảng của dê biết máy có pin hay không trước khi tính chiều cao.
        if watchers > 0 || disk == nil { readSlow() }
        runner?.update()
    }

    private func readSlow() {
        guard ticksUntilSlow == 0 else { ticksUntilSlow -= 1; return }
        guard slowTask == nil else { return }
        ticksUntilSlow = Self.slowEvery
        slowTask = Task { [weak self] in
            let (disk, battery) = await Task.detached(priority: .utility) { (SystemSampler.disk(), SystemSampler.battery()) }.value
            guard let self else { return }
            slowTask = nil
            if disk != self.disk { self.disk = disk }
            if battery != self.battery { self.battery = battery }
        }
    }
}

/// Biểu tượng dê trên thanh menu, tách khỏi biểu tượng trạng thái của vflow. Bấm vào mở/đóng bảng số liệu.
@MainActor
private final class RunnerItem: NSObject, NSWindowDelegate {
    private static let autosaveName = "org.aios.vflow.runner"
    /// Khoảng cách tới mép phải (pt) ở lần bật đầu: ngay cạnh các biểu tượng hệ thống. Không đặt thì macOS xếp mục mới ở
    /// ngoài cùng bên trái, là chỗ bị gập hoặc bị notch che trước tiên. macOS 27 chỉ nghe giá trị này khi tên mục còn mới,
    /// sau đó tự nhớ chỗ theo tên: đổi số ở đây không dời được dê của người đã bật.
    private static let firstPosition = 640.0

    private let item: NSStatusItem
    private let runner = RunnerView(scale: 1)
    private unowned let monitor: SystemMonitor
    private let openApp: @MainActor () -> Void
    /// `nil` cho tới lần bấm đầu. Không dùng `lazy`: `deinit` chạm vào sẽ dựng bảng với `delegate` là chính đối tượng đang huỷ, và app sập.
    private var openedPanel: RunnerPanel?
    private var panel: RunnerPanel {
        if let openedPanel { return openedPanel }
        let panel = RunnerPanel(delegate: self)
        openedPanel = panel
        return panel
    }
    private var panelClosedAt: TimeInterval = 0
    private var shownText: String?
    private var shownLabel: String?

    init(monitor: SystemMonitor, openApp: @escaping @MainActor () -> Void) {
        self.monitor = monitor
        self.openApp = openApp
        let positionKey = "NSStatusItem Preferred Position \(Self.autosaveName)"
        if UserDefaults.standard.object(forKey: positionKey) == nil { UserDefaults.standard.set(Self.firstPosition, forKey: positionKey) }
        item = NSStatusBar.system.statusItem(withLength: Self.length(showingText: false, font: nil))
        super.init()
        item.autosaveName = Self.autosaveName
        guard let button = item.button else { return }
        // Ảnh rỗng giữ chỗ cho dê trong bố cục của nút; dê là lớp riêng để hệ thống tự chạy hoạt ảnh.
        button.image = NSImage(size: RunnerArt.size, flipped: false) { _ in true }
        button.imagePosition = .imageOnly
        button.font = .monospacedDigitSystemFont(ofSize: NSFont.systemFontSize(for: .small), weight: .medium)
        button.target = self
        button.action = #selector(toggle)
        button.sendAction(on: [.leftMouseDown, .rightMouseDown])
        button.addSubview(runner)
        update()
    }

    isolated deinit {
        openedPanel?.close()
        NSStatusBar.system.removeStatusItem(item)
    }

    func update() {
        guard let button = item.button else { return }
        let text: String? = switch monitor.runnerText {
        case .none: nil
        case .cpu: MetricFormat.percent(monitor.cpu?.total ?? 0)
        case .memory: MetricFormat.percent(monitor.memory?.fraction ?? 0)
        }
        if text != shownText {
            shownText = text
            button.title = text ?? ""
            button.imagePosition = text == nil ? .imageOnly : .imageLeading
            item.length = Self.length(showingText: text != nil, font: button.font)
        }
        if let cell = button.cell as? NSButtonCell {
            let slot = cell.imageRect(forBounds: button.bounds)
            let frame = NSRect(x: slot.midX - RunnerArt.size.width / 2, y: button.bounds.midY - RunnerArt.size.height / 2,
                               width: RunnerArt.size.width, height: RunnerArt.size.height)
            if runner.frame != frame { runner.frame = frame }
        }
        runner.setPace(load: monitor.load)
        let label = "CPU \(MetricFormat.percent(monitor.cpu?.total ?? 0)), bộ nhớ \(MetricFormat.percent(monitor.memory?.fraction ?? 0))"
        if label != shownLabel {
            shownLabel = label
            button.toolTip = label
            button.setAccessibilityLabel("Tài nguyên máy: \(label)")
        }
    }

    /// Bề rộng cố định theo "100%" để các biểu tượng bên cạnh không nhảy mỗi khi số đổi.
    private static func length(showingText: Bool, font: NSFont?) -> CGFloat {
        guard showingText, let font else { return RunnerArt.size.width + 8 }
        return RunnerArt.size.width + 14 + ceil(("100%" as NSString).size(withAttributes: [.font: font]).width)
    }

    @objc private func toggle() {
        if panel.isVisible { return panel.close() }
        // Bấm vào dê khi bảng đang mở: bảng mất tiêu điểm và tự đóng trước khi lệnh này tới, đừng mở lại.
        guard ProcessInfo.processInfo.systemUptime - panelClosedAt > 0.3, let anchor = item.button?.window?.frame else { return }
        let content = SystemMonitorPanel(monitor: monitor, openApp: { [weak self] in
            self?.panel.close()
            self?.openApp()
        }, openActivityMonitor: { [weak self] in
            self?.panel.close()
            ActivityMonitor.open()
        })
        panel.show(content, under: anchor)
        item.button?.highlight(true)
    }

    func windowDidResignKey(_ notification: Notification) { panel.close() }

    func windowWillClose(_ notification: Notification) {
        panelClosedAt = ProcessInfo.processInfo.systemUptime
        item.button?.highlight(false)
    }
}

/// Bảng số liệu của dê. Phải là `NSPanel` không kích hoạt app: vflow là app có biểu tượng Dock, mà macOS không cho
/// `NSMenu`/`NSPopover` của app loại đó hiện trên màn hình toàn màn hình của app khác.
///
/// Dùng lại một cửa sổ và tháo nội dung khi đóng: SwiftUI giữ `NSHostingView` của cửa sổ đã bỏ, nên tạo cửa sổ mới mỗi
/// lần mở sẽ để lại một bảng ẩn vẫn tiếp tục đo và vẽ.
private final class RunnerPanel: NSPanel {
    private let hosting = NSHostingView<SystemMonitorPanel?>(rootView: nil)
    private var clickMonitors: [Any] = []

    init(delegate: any NSWindowDelegate) {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        self.delegate = delegate
        let backdrop = NSVisualEffectView()
        backdrop.material = .menu
        backdrop.state = .active
        backdrop.wantsLayer = true
        backdrop.layer?.cornerRadius = Theme.cardCornerRadius
        backdrop.layer?.cornerCurve = .continuous
        backdrop.layer?.masksToBounds = true
        hosting.autoresizingMask = [.width, .height]
        backdrop.addSubview(hosting)
        contentView = backdrop
        title = "Tài nguyên máy"
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        level = .popUpMenu
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        animationBehavior = .none
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
    }

    override var canBecomeKey: Bool { true } // để nhận Esc
    override func cancelOperation(_ sender: Any?) { close() }

    override func close() {
        guard isVisible else { return }
        clickMonitors.forEach(NSEvent.removeMonitor)
        clickMonitors = []
        super.close()
        hosting.rootView = nil
    }

    func show(_ content: SystemMonitorPanel, under anchor: NSRect) {
        hosting.rootView = content
        setContentSize(hosting.fittingSize)
        hosting.frame = contentView?.bounds ?? .zero
        let bounds = NSScreen.screens.first { $0.frame.contains(NSPoint(x: anchor.midX, y: anchor.midY)) }?.frame ?? anchor
        let x = min(max(anchor.midX - frame.width / 2, bounds.minX + 8), bounds.maxX - frame.width - 8)
        setFrameOrigin(NSPoint(x: x, y: anchor.minY - frame.height - 4))
        makeKeyAndOrderFront(nil)

        // Bấm vào biểu tượng khác trên thanh menu không làm bảng mất tiêu điểm, nên phải tự theo dõi chuột. Bỏ qua cú bấm
        // vào chính con dê: nút của nó tự đóng bảng.
        let clicks: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown]
        let closeIfOutside: @MainActor () -> Void = { [weak self] in
            guard let self, !frame.contains(NSEvent.mouseLocation), !anchor.contains(NSEvent.mouseLocation) else { return }
            close()
        }
        clickMonitors = [
            NSEvent.addGlobalMonitorForEvents(matching: clicks) { _ in MainActor.assumeIsolated { closeIfOutside() } },
            NSEvent.addLocalMonitorForEvents(matching: clicks) { event in
                MainActor.assumeIsolated { closeIfOutside() }
                return event
            },
        ].compactMap { $0 }
    }
}

/// Dê chạy bằng Core Animation: vòng lặp do hệ thống tự phát, app chỉ đổi tốc độ khi có số liệu mới.
final class RunnerView: NSView {
    private static let animationKey = "run"
    private let runner = CALayer()
    private let drawScale: CGFloat

    /// `scale`: phóng to so với cỡ thanh menu.
    init(scale: CGFloat) {
        drawScale = scale
        super.init(frame: NSRect(x: 0, y: 0, width: RunnerArt.size.width * scale, height: RunnerArt.size.height * scale))
        wantsLayer = true
        runner.contentsGravity = .resizeAspect
        runner.speed = Float(RunnerPace.strides(load: 0))
        layer?.addSublayer(runner)
        setAccessibilityElement(false)
    }

    required init?(coder: NSCoder) { fatalError("không dùng") }

    override var intrinsicContentSize: NSSize { NSSize(width: RunnerArt.size.width * drawScale, height: RunnerArt.size.height * drawScale) }
    override func hitTest(_ point: NSPoint) -> NSView? { nil } // bấm vào dê là bấm vào nút

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        runner.frame = bounds
        CATransaction.commit()
    }

    override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); redraw() }
    override func viewDidChangeBackingProperties() { super.viewDidChangeBackingProperties(); redraw() }
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); redraw() }

    /// Vẽ lại các khung theo màu chữ và mật độ điểm ảnh hiện tại.
    private func redraw() {
        guard let window else { return runner.removeAnimation(forKey: Self.animationKey) }
        var color = NSColor.labelColor.cgColor
        effectiveAppearance.performAsCurrentDrawingAppearance { color = NSColor.labelColor.cgColor }
        let frames = RunnerArt.frames(color: color, scale: window.backingScaleFactor * drawScale)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        runner.contents = frames.first
        CATransaction.commit()
        let run = CAKeyframeAnimation(keyPath: "contents")
        run.values = frames
        run.calculationMode = .discrete
        run.duration = 1 // `speed` của lớp chính là số vòng mỗi giây
        run.repeatCount = .infinity
        run.isRemovedOnCompletion = false
        runner.add(run, forKey: Self.animationKey)
    }

    /// Đổi tốc độ mà không giật khung: neo lại mốc thời gian của lớp đúng chỗ đang chạy.
    func setPace(load: Double) {
        let still = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion || ProcessInfo.processInfo.isLowPowerModeEnabled
        let speed = still ? 0 : Float(RunnerPace.strides(load: load))
        guard abs(speed - runner.speed) > 0.05 || speed == 0 && runner.speed != 0 else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let now = CACurrentMediaTime()
        runner.timeOffset = runner.convertTime(now, from: nil)
        runner.beginTime = now
        runner.speed = speed
        CATransaction.commit()
    }
}
