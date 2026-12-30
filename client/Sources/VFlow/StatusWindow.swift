import AppKit
import SwiftUI
import VFlowCore

/// Mô hình quan sát được cho SwiftUI, bọc `StatusModel` (mô hình thuần, dùng chung với menu).
@MainActor
final class StatusWindowViewModel: ObservableObject {
    @Published var model: StatusModel
    @Published var selectedTab: MainTab {
        didSet {
            settingsSubpage = nil // chọn lại Cài đặt khi đang ở trang con thì về trang Cài đặt
            attachModule()
        }
    }
    /// Nhóm đang xem trong mục Cài đặt; giữ lại khi sang mục khác rồi quay về.
    @Published var settingsPane: SettingsCategory = .general
    /// Bài đang đọc trong mục Hướng dẫn; `nil` là danh sách bài.
    @Published var guideTopic: String?
    /// Trang con đang thay chỗ nội dung mục Cài đặt.
    @Published var settingsSubpage: SettingsSubpage?
    /// Cửa sổ chính đang mở (kể cả thu nhỏ); đóng thì `nil` để gỡ nội dung module khỏi bộ nhớ.
    @Published var openWindow: NSWindow? { didSet { attachModule() } }
    unowned let controller: AppController
    /// CHỈ cho `--snapshot` (U3) — xem `DictionaryView.init(debugOpenEditor:)`.
    @Published var debugOpenDictionaryEditor: (term: String, spokenText: String)?

    /// Thống kê mới nhất cho viên "Hôm nay" — `nil` = chưa có/không tải được/engine chưa sẵn sàng (viên ẩn).
    @Published var todayStats: StatsSummary?

    init(controller: AppController, selectedTab: MainTab) {
        self.controller = controller
        self.model = controller.statusModel
        self.selectedTab = selectedTab
    }

    /// Module cuộc họp cần chỗ rộng hơn các mục có sẵn.
    var minSize: NSSize { controller.meetingModule == nil ? NSSize(width: 800, height: 560) : NSSize(width: 920, height: 600) }

    /// Mở Hướng dẫn đúng bài của mục đang xem; đang ở Hướng dẫn thì về danh sách bài.
    func openContextGuide() {
        if selectedTab == .meetings, let module = controller.meetingModule {
            guideTopic = GuideContent.modulePrefix + module.selectedItem
        } else {
            guideTopic = GuideContent.topicID(for: selectedTab)
        }
        selectedTab = .guide
    }

    func open(_ destination: GuideDestination) {
        switch destination {
        case .tab(let tab): selectedTab = tab
        case .settings(let pane):
            settingsPane = pane
            selectedTab = .settings
        case .calibration: controller.openCalibration()
        case .moduleItem(let id):
            controller.meetingModule?.selectedItem = id
            selectedTab = .meetings
        }
    }

    private func attachModule() {
        controller.meetingModule?.attach(to: selectedTab == .meetings ? openWindow : nil)
    }

    /// Lấy `GET /v1/stats` qua `AppController.fetchStats` (cùng đường với tab Thống kê). Lỗi/chưa sẵn
    /// sàng ⇒ `nil` (ẩn viên) — "không biết" không bao giờ biến thành "0 từ".
    func refreshToday() async {
        guard model.engineReady else { todayStats = nil; return }
        switch await controller.fetchStats() {
        case .success(let s): todayStats = s
        case .failure: todayStats = nil
        }
    }
}

/// Cửa sổ chính "vflow" — chỗ đứng chính của app (Dock, ⌘-Tab), KHÔNG phụ thuộc biểu tượng thanh
/// menu (biểu tượng có thể bị thanh menu chật/notch che, và có công tắc tự ẩn/hiện). Mở khi khởi
/// động (tuỳ công tắc), khi bấm biểu tượng Dock/`open VFlow.app` lại, hoặc từ menu ứng dụng/menu
/// thanh trạng thái. Đóng cửa sổ (nút đỏ) KHÔNG thoát app — ghi âm bằng phím nóng vẫn hoạt động.
@MainActor
final class StatusWindowController: NSObject, NSWindowDelegate {
    private unowned let controller: AppController
    private let viewModel: StatusWindowViewModel
    /// `internal` (không `private`) để test hồi quy bố cục & công cụ `--snapshot` (U3) truy cập
    /// được cửa sổ THẬT — KHÔNG được gọi `makeKeyAndOrderFront`/`orderFront`/`NSApp.activate()` trên
    /// giá trị này từ nơi khác (xem `OffscreenRender`).
    let window: NSWindow
    /// Chỉ dựng ở lần hiện đầu tiên. Đóng cửa sổ thì giữ lại: đã đo, tháo ra chỉ trả lại vài MB mà mất chữ đang gõ dở.
    private let hosting: NSHostingView<MainWindowView?>
    private(set) var isOnScreen = false
    private var permissionTimer: Timer?
    private var framePersistence: WindowFramePersistence?

    /// `mounted` `false`: chưa dựng giao diện cho tới lần hiện đầu tiên.
    init(controller: AppController, initialTab: MainTab = .overview, mounted: Bool = true) {
        self.controller = controller
        AppearanceStore.shared.applyAtLaunch()
        self.viewModel = StatusWindowViewModel(controller: controller, selectedTab: initialTab)
        hosting = NSHostingView(rootView: mounted ? MainWindowView(viewModel: viewModel) : nil)
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 960, height: 680),
                         styleMask: [.titled, .closable, .miniaturizable, .resizable],
                         backing: .buffered, defer: false)
        w.title = "vflow"
        w.minSize = viewModel.minSize
        if mounted { w.contentView = hosting }
        w.isReleasedWhenClosed = false
        self.window = w
        super.init()
        w.delegate = self
        framePersistence = WindowFramePersistence(window: w, name: "org.aios.vflow.mainWindow")
    }

    /// Luôn cùng dữ liệu với menu (xem `AppController.refreshUI`).
    func update(_ model: StatusModel) { viewModel.model = model }

    /// Chọn mục thanh bên KHÔNG hiện cửa sổ — dùng cho test hồi quy bố cục & `--snapshot` (U3), nơi
    /// `show(tab:)` không phù hợp vì nó `startPermissionPolling()`.
    func selectTabForTesting(_ tab: MainTab) { viewModel.selectedTab = tab }

    /// `--render-offscreen tudien:them-loi`: mở sẵn sheet Thêm mục từ điển với lỗi hợp lệ (có thuật
    /// ngữ, CHƯA có cách nói) — xem `DictionaryView.init(debugOpenEditor:)`. GIỚI HẠN ĐÃ BIẾT: `.sheet`
    /// của SwiftUI là một `NSWindow` CON riêng (`window.attachedSheet`), và `NSWindow.beginSheet` chỉ
    /// gắn được khi cửa sổ cha `isVisible` — đã thử `orderBack` (bật `isVisible` không đưa lên
    /// trước) để ép gắn sheet, nhưng đo được AppKit tự dịch cửa sổ cha VÀO LẠI vùng màn hình thật khi
    /// đó (`CGWindowListCopyWindowInfo` báo on-screen) — KHÔNG AN TOÀN, nên bỏ kỹ thuật đó. Ảnh chụp
    /// ở đây vì vậy là CỬA SỔ CHÍNH (có lỗi hợp lệ đã bật ở `DictionaryView`, nhưng sheet không hiện
    /// trong ảnh) — nói thẳng giới hạn này trong báo cáo, không giả vờ đã chụp được sheet.
    func captureDictionaryAddInvalidOffscreen(to path: String) {
        viewModel.selectedTab = .dictionary
        viewModel.debugOpenDictionaryEditor = (term: "deploy", spokenText: "")
        OffscreenRender.captureRealWindow(window, colorScheme: OffscreenRender.colorScheme, to: path)
    }

    func show(tab: MainTab? = nil, settingsPane: SettingsCategory? = nil) {
        if let settingsPane { viewModel.settingsPane = settingsPane }
        if let tab { viewModel.selectedTab = tab }
        present()
    }

    /// `topic` `nil`: danh sách bài.
    func showGuide(topic: String?) {
        viewModel.guideTopic = topic
        show(tab: .guide)
    }

    func show(_ subpage: SettingsSubpage) {
        viewModel.selectedTab = .settings
        viewModel.settingsSubpage = subpage
        present()
    }

    private func present() {
        guard !OffscreenRender.enabled else { return }
        mount()
        viewModel.openWindow = window
        window.makeKeyAndOrderFront(nil)
        visibilityChanged()
    }

    /// `--render-offscreen`: chụp cửa sổ chính THẬT (`window`/`MainWindowView`, đúng
    /// `NavigationSplitView`/`List`/`ScrollView` sản phẩm — KHÔNG phải bản giả) bằng
    /// `OffscreenRender.captureRealWindow` (xem đó để biết lý do `cacheDisplay` đúng ở đây, khác kết
    /// luận cũ của `ImageRenderer`). Với Từ điển/Snippets: dữ liệu đến từ ENGINE THẬT qua
    /// `.task(id: model.engineReady)` bên trong `DictionaryView`/`SnippetsView` — script `--snapshot`
    /// phải tự chạy engine thật trỏ vào `VFLOW_HOME` cô lập có hạt giống dữ liệu TRƯỚC khi gọi cờ
    /// này (xem `client/scripts/snapshot.sh`); nếu engine chưa sẵn sàng, ảnh THÀNH THẬT hiện "Đang
    /// chờ engine khởi động…" (đúng trạng thái, không phải lỗi).
    func captureOffscreen(tab: MainTab, to path: String) async {
        if let size = OffscreenRender.windowSize { window.setContentSize(size) }
        if viewModel.selectedTab != tab { viewModel.selectedTab = tab }
        if let item = OffscreenRender.moduleItem, let module = controller.meetingModule {
            module.selectedItem = item
            viewModel.openWindow = window
            try? await Task.sleep(for: .seconds(4))
        }
        // Lịch sử/Từ điển/Snippets/Cài đặt tải dữ liệu qua `.onAppear`/`.task(id:)` SAU khi mục được chọn —
        // chưa kịp chạy nếu chụp NGAY (khác Tổng quan, đồng bộ). Đợi một nhịp cho kịp (đọc file cục
        // bộ/gọi engine thật qua loopback) rồi mới chụp — KHÔNG đụng `--render-wait-ms` (đợi TRƯỚC
        // khi mở cửa sổ, phục vụ việc khác).
        if tab == .stats || tab == .history || tab == .dictionary || tab == .snippets || tab == .settings {
            try? await Task.sleep(for: .milliseconds(500))
        } else if tab == .system { // CPU và mạng cần ít nhất hai lần đo
            try? await Task.sleep(for: .seconds(SystemMonitor.interval * 3))
        }
        OffscreenRender.captureRealWindow(window, colorScheme: OffscreenRender.colorScheme, to: path)
    }

    /// ID cửa sổ thật trên màn hình, dùng để `screencapture -l <id>` từng tab riêng (không chụp
    /// toàn màn hình vì có dữ liệu cá nhân khác trên máy).
    var windowNumber: Int { window.windowNumber }

    private func mount() {
        guard window.contentView !== hosting else { return }
        hosting.rootView = MainWindowView(viewModel: viewModel)
        window.contentView = hosting
    }

    func windowWillClose(_ notification: Notification) {
        viewModel.openWindow = nil
    }

    func windowDidChangeOcclusionState(_ notification: Notification) { visibilityChanged() }

    private func visibilityChanged() {
        let visible = window.isVisible && window.occlusionState.contains(.visible)
        guard visible != isOnScreen else { return }
        isOnScreen = visible
        permissionTimer?.invalidate()
        permissionTimer = nil
        if visible {
            controller.refreshUIIfChanged()
            schedulePermissionCheck()
        }
        controller.mainWindowVisibilityChanged()
    }

    /// Chỉ khi có người nhìn thấy cửa sổ: kiểm lại quyền thật. Đang thiếu quyền thì hỏi dày, vì người dùng có thể vừa bật
    /// trong Cài đặt hệ thống và đang chờ dấu tích.
    private func schedulePermissionCheck() {
        let interval: TimeInterval = controller.statusModel.missingPermissions.isEmpty ? 10 : 2
        let timer = Timer(timeInterval: interval, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.isOnScreen else { return }
                self.controller.refreshUIIfChanged()
                self.schedulePermissionCheck()
            }
        }
        timer.tolerance = interval / 5
        RunLoop.main.add(timer, forMode: .common)
        permissionTimer = timer
    }
}

/// Cửa sổ chính: thanh bên có logo+tên ở đầu, các mục xếp theo nhóm (`MainTab.Group`), Cài đặt cố định ở
/// chân + nội dung bên phải, thanh công cụ thống nhất, phím tắt ⌘1…⌘9, ⌘0 chuyển mục, ⌘, mở Cài đặt.
struct MainWindowView: View {
    @ObservedObject var viewModel: StatusWindowViewModel
    @State private var columnVisibility: NavigationSplitViewVisibility = .all
    private var model: StatusModel { viewModel.model }
    @ObservedObject private var appearance = AppearanceStore.shared
    private var controller: AppController { viewModel.controller }

    var body: some View {
        NavigationSplitView(columnVisibility: $columnVisibility) {
            // `GeometryReader` + `.frame(width:height:)` tường minh: KHÔNG để `NavigationSplitView`
            // tự suy chiều cao cột (xem phần "Nguyên nhân gốc" ở `detail` bên dưới — thanh bên dùng
            // chung cơ chế cột của `NavigationSplitView` nên cùng rủi ro).
            GeometryReader { proxy in
                sidebar
                    .frame(width: proxy.size.width, height: proxy.size.height)
            }
            .navigationSplitViewColumnWidth(min: 190, ideal: 210, max: 260)
        } detail: {
            // NGUYÊN NHÂN GỐC (U3): khi cửa sổ được đặt khung (`setFrame`/`setFrameUsingName` —
            // xem `WindowFramePersistence`) TRƯỚC KHI từng hiện lên màn hình, `NavigationSplitView`
            // không luôn truyền đúng chiều cao cột THẬT của cửa sổ xuống cho `ScrollView` bên trong;
            // `NSScrollView` (lớp AppKit đứng sau `ScrollView`) khi đó tự đo ra MỘT chiều cao "lý
            // tưởng" cố định không đổi theo kích thước cửa sổ thật — nội dung bị cắt ở ĐẦU (phần
            // thừa phía trên bị đẩy ra ngoài vùng nhìn thấy) và còn khoảng trống thừa ở CUỐI. Đã đo
          // bằng cách tái hiện cửa sổ thật ngoài màn hình (xem `VFlowTests/LayoutRegressionTests.swift`)
            // và kiểm trực tiếp `NSScrollView.frame`: SAI (không đổi dù cửa sổ cao 680 hay 1048pt)
            // trước khi sửa, ĐÚNG sau khi sửa. `layoutSubtreeIfNeeded`/`window.layoutIfNeeded`/
            // `displayIfNeeded` KHÔNG tự sửa được — phải ép kích thước tường minh bằng
            // `GeometryReader` thay vì để `NavigationSplitView` tự suy.
            GeometryReader { proxy in
                VStack(spacing: 0) {
                    CloseHintBanner()
                    if viewModel.selectedTab == .meetings, let module = controller.meetingModule {
                        if viewModel.openWindow != nil {
                            module.makeView().frame(maxWidth: .infinity, maxHeight: .infinity)
                        }
                    } else if viewModel.selectedTab.scrollsItself {
                        tabContent
                            .padding([.horizontal, .top], Theme.Spacing.xl)
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    } else {
                        ScrollView {
                            tabContent
                                .padding(Theme.Spacing.xl)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .defaultScrollAnchor(.top)
                    }
                }
                .frame(width: proxy.size.width, height: proxy.size.height)
                // Tô tường minh nền cửa sổ: nội dung đặt thẳng lên nền cửa sổ (tiêu đề, chữ chào, thẻ tô màu
                // trong suốt) chỉ đọc được nếu nền thật sự được vẽ. Cửa sổ thật vẽ nền này sẵn; ảnh chụp
                // ngoài màn hình (`cacheDisplay` chỉ chụp contentView) thì không — nên chữ trắng ở giao
                // diện Tối biến mất trên nền trắng. Cùng màu với nền cửa sổ nên không đổi gì ở app thật.
                .background(Color(nsColor: .windowBackgroundColor))
            }
        }
        .frame(minWidth: viewModel.minSize.width, minHeight: viewModel.minSize.height)
        .toolbar {
            // `.primaryAction` xếp từ mép trái khi thanh công cụ không có mục giữa; mục rỗng này đẩy cả cụm sang phải.
            if #available(macOS 26, *) {
                ToolbarItem(placement: .principal) { Color.clear.frame(width: 1, height: 1).accessibilityHidden(true) }
                    .sharedBackgroundVisibility(.hidden)
            } else {
                ToolbarItem(placement: .principal) { Color.clear.frame(width: 1, height: 1).accessibilityHidden(true) }
            }
            ToolbarItemGroup(placement: .primaryAction) {
                // Viên "Hôm nay": chỉ hiện khi có số thật > 0 (xem `VFlowCore.TodayPill`).
                if let text = TodayPill.text(from: viewModel.todayStats) {
                    TodayPillButton(text: text) { viewModel.selectedTab = .stats }
                }
                AppearanceMenu(store: appearance)
                Button { viewModel.openContextGuide() } label: { Image(systemName: "questionmark.circle") }
                    .help("Hướng dẫn cho mục đang xem (⌘/)")
                    .accessibilityLabel("Hướng dẫn cho mục đang xem")
                Button { viewModel.selectedTab = .settings } label: { Image(systemName: "gearshape") }
                    .help("Cài đặt (⌘,)")
                    .accessibilityLabel("Cài đặt")
            }
        }
        .background(keyboardShortcuts)
        .defaultAppStorage(controller.appStorageDefaults)
        // Cùng một nguồn sự kiện với tab Thống kê (`StatsView`): mở cửa sổ/engine sẵn sàng, cửa sổ lấy lại
        // focus, và sau mỗi lần đọc chính tả xong — không poll liên tục.
        .task(id: model.engineReady) { await viewModel.refreshToday() }
        .onReceive(NotificationCenter.default.publisher(for: .vflowStatsMayHaveChanged)) { _ in
            Task { await viewModel.refreshToday() }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            Task { await viewModel.refreshToday() }
        }
    }

    private var sidebar: some View {
        SidebarContent(selectedTab: viewModel.selectedTab, missingPermissionsCount: model.missingPermissions.count,
                       module: controller.meetingModule,
                       onSelect: {
                           if $0 == .guide { viewModel.guideTopic = nil }
                           viewModel.selectedTab = $0
                       })
    }

    /// ⌘1…⌘9, ⌘0, ⌘R và ⌘, chuyển mục (nút ẩn — `MainTab.shortcutKey`); ⌘/ mở bài của mục đang xem.
    private var keyboardShortcuts: some View {
        ForEach(MainTab.allCases) { tab in
            Button("") { if tab == .guide { viewModel.openContextGuide() } else { viewModel.selectedTab = tab } }
                .keyboardShortcut(KeyEquivalent(tab.shortcutKey), modifiers: .command)
                .buttonStyle(.plain)
                .frame(width: 0, height: 0)
                .accessibilityHidden(true)
        }
    }

    @ViewBuilder private var tabContent: some View {
        switch viewModel.selectedTab {
        case .overview: OverviewView(model: model, controller: controller, onOpenStats: { viewModel.selectedTab = .stats })
        case .stats: StatsView(model: model, controller: controller)
        case .history: HistoryView(controller: controller)
        case .screenshot: ScreenshotView(model: model, controller: controller)
        case .record: StudioView(app: controller, studio: controller.studio, library: controller.studio.library)
        case .dictionary: DictionaryView(model: model, controller: controller, debugOpenEditor: viewModel.debugOpenDictionaryEditor)
        case .snippets: SnippetsView(model: model, controller: controller)
        case .files: FileTranscribeView(app: controller)
        case .convert: FileConvertView(controller: controller, jobs: controller.fileJobs)
        case .meetings: MeetingsView(app: controller)
        case .system: SystemMonitorView(monitor: controller.systemMonitor, active: viewModel.openWindow != nil || OffscreenRender.enabled)
        case .guide: GuideView(topics: GuideContent.topics(for: controller), selection: $viewModel.guideTopic) { viewModel.open($0) }
        case .settings:
            SettingsPage(model: model, controller: controller, pane: $viewModel.settingsPane, subpage: $viewModel.settingsSubpage)
        }
    }
}

/// Nội dung thanh bên (logo+tên, 2 nhóm mục) — tách khỏi `MainWindowView` để đọc/kiểm tách bạch.
private struct SidebarContent: View {
    let selectedTab: MainTab
    let missingPermissionsCount: Int
    let module: (any MeetingModule)?
    let onSelect: (MainTab) -> Void
    @AppStorage("sidebarCollapsedGroups") private var collapsedRaw = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            header
            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(MainTab.Group.allCases) { group in
                        section(group.rawValue, badge: MainTab.allCases.lazy.filter { $0.group == group }.compactMap(badge).first) {
                            ForEach(MainTab.allCases.filter { $0.group == group && ($0 != .meetings || module == nil) }) { tab in
                                SidebarRow(title: tab.title, symbol: tab.symbol, selected: tab == selectedTab, badge: badge(tab)) { onSelect(tab) }
                            }
                        }
                    }
                    if let module { moduleGroup(module) }
                }
            }
            .scrollBounceBehavior(.basedOnSize)
            Divider().padding(.horizontal, Theme.Spacing.sm)
            SidebarRow(title: MainTab.guide.title, symbol: MainTab.guide.symbol, selected: selectedTab == .guide,
                       badge: nil, shortcut: "⌘/") { onSelect(.guide) }
                .padding(.top, 2)
            SidebarRow(title: MainTab.settings.title, symbol: MainTab.settings.symbol, selected: selectedTab == .settings,
                       badge: nil, shortcut: "⌘,") { onSelect(.settings) }
        }
        .padding(.vertical, Theme.Spacing.sm)
        .frame(maxHeight: .infinity, alignment: .top)
        .accessibilityElement(children: .contain)
    }

    /// Nhóm mục gập được; nhóm đang gập mà bên trong có việc chờ thì tiêu đề mang huy hiệu thay.
    @ViewBuilder private func section(_ title: String, badge: String?, @ViewBuilder rows: () -> some View) -> some View {
        let isCollapsed = collapsed.contains(title)
        Button {
            var next = collapsed
            if !next.insert(title).inserted { next.remove(title) }
            collapsedRaw = next.sorted().joined(separator: "\n")
        } label: {
            HStack(spacing: Theme.Spacing.xs) {
                Text(title).font(.system(size: 11, weight: .semibold))
                Image(systemName: "chevron.down").font(.system(size: 8, weight: .bold))
                    .rotationEffect(.degrees(isCollapsed ? -90 : 0)).foregroundStyle(.tertiary)
                Spacer()
                if isCollapsed, let badge { SidebarBadge(text: badge) }
            }
            .foregroundStyle(.secondary)
            .padding(.horizontal, Theme.Spacing.md)
            .padding(.top, Theme.Spacing.md)
            .padding(.bottom, 2)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Nhóm \(title)")
        .accessibilityValue(isCollapsed ? "đang gập" : "đang mở")
        if !isCollapsed { rows() }
    }

    private var collapsed: Set<String> { Set(collapsedRaw.split(separator: "\n").map(String.init)) }

    @ViewBuilder private func moduleGroup(_ module: any MeetingModule) -> some View {
        let items = module.items
        let groups = items.reduce(into: [String]()) { if !$0.contains($1.group) { $0.append($1.group) } }
        ForEach(groups, id: \.self) { group in
            let rows = items.filter { $0.group == group }
            section(group, badge: rows.lazy.compactMap(\.badge).first) {
                if group == groups.first { RecordButton(isRecording: module.isRecording) { module.toggle() } }
                ForEach(rows, id: \.id) { item in
                    SidebarRow(title: item.title, symbol: item.symbol,
                               selected: selectedTab == .meetings && item.id == module.selectedItem, badge: item.badge) {
                        module.selectedItem = item.id
                        onSelect(.meetings)
                    }
                }
            }
        }
    }

    private var header: some View {
        HStack(spacing: Theme.Spacing.sm) {
            if let mark = BrandIcon.headerMark(pointSize: 22) {
                Image(nsImage: mark).resizable().frame(width: 22, height: 22).accessibilityHidden(true)
            }
            Text("vflow").font(.system(size: 15, weight: .semibold))
        }
        .padding(.horizontal, Theme.Spacing.md)
        .padding(.vertical, Theme.Spacing.xs)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("vflow")
    }

    /// Huy hiệu nhỏ ở Tổng quan khi có việc cần chú ý (quyền thiếu) — chấm màu nhấn, không chặn điều hướng.
    private func badge(_ tab: MainTab) -> String? {
        tab == .overview && missingPermissionsCount > 0 ? "\(missingPermissionsCount)" : nil
    }
}

private struct SidebarBadge: View {
    let text: String
    var body: some View {
        Text(text)
            .font(.system(size: 10, weight: .bold))
            .padding(.horizontal, 6).padding(.vertical, 1)
            .background(Theme.accent, in: Capsule())
            .foregroundStyle(Theme.textOnAccent)
    }
}

/// Nút ghi cuộc họp, nổi hơn các mục điều hướng vì nó làm việc chứ không mở trang.
private struct RecordButton: View {
    let isRecording: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: isRecording ? "stop.circle.fill" : "record.circle").foregroundStyle(.red)
                Text(isRecording ? "Đang ghi — dừng…" : "Bắt đầu họp…")
            }
                .font(.body.weight(.medium))
                .frame(maxWidth: .infinity)
                .padding(.vertical, 6)
                .background(isRecording ? Color.red.opacity(0.14) : Color.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.horizontal, Theme.Spacing.sm)
        .padding(.vertical, 2)
    }
}

/// Mục thanh bên tự vẽ (KHÔNG dùng `List(selection:)`): macOS luôn tô mục `List` đang chọn bằng
/// màu nhấn HỆ THỐNG (xanh/đa sắc theo System Settings, bỏ qua `.tint`) khi `listStyle(.sidebar)` —
/// không có API công khai để đổi màu đó, nên tự vẽ nền xám trung tính như Finder ở đây.
private struct SidebarRow: View {
    let title: String
    let symbol: String
    let selected: Bool
    /// Số việc, hoặc "!".
    let badge: String?
    var shortcut: String?
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: Theme.Spacing.sm) {
                Image(systemName: symbol).frame(width: 18).font(.body)
                    .foregroundStyle(selected ? Theme.accentText : Color.primary)
                    .accessibilityHidden(true)
                Text(title).font(.body).lineLimit(1)
                Spacer()
                if let badge { SidebarBadge(text: badge) }
                if let shortcut { Text(shortcut).font(.caption).foregroundStyle(.tertiary) }
            }
            .padding(.horizontal, Theme.Spacing.sm)
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(selected ? Theme.selection : Color.clear, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            // Chữ giữ màu chính, chỉ biểu tượng mang màu nhấn.
            .foregroundStyle(Color.primary)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.horizontal, Theme.Spacing.sm)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityLabel(accessibilityTitle)
        .accessibilityHint(shortcut ?? "")
    }

    private var accessibilityTitle: String {
        guard let badge else { return title }
        return badge == "!" ? "\(title), cần chú ý" : "\(title), \(badge) việc cần chú ý"
    }
}

/// Nhắc "đóng cửa sổ không thoát vflow" MỘT LẦN (thay dòng chân trang cố định của U1) — đóng được,
/// nhớ bằng UserDefaults (qua `.defaultAppStorage`, cô lập theo VFLOW_HOME — xem `VFlowDefaults`).
private struct CloseHintBanner: View {
    @AppStorage("hasSeenCloseHint") private var hasSeenCloseHint = false

    var body: some View {
        if !hasSeenCloseHint {
            HStack(alignment: .top, spacing: Theme.Spacing.sm) {
                Image(systemName: "info.circle").foregroundStyle(.secondary)
                Text("Đóng cửa sổ không thoát vflow — mở lại ở Dock, ⌘-Tab, hoặc menu thanh trạng thái. Thoát hẳn bằng ⌘Q.")
                    .font(.footnote)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer()
                Button { hasSeenCloseHint = true } label: { Image(systemName: "xmark") }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Đã hiểu, không hiện lại")
            }
            .padding(Theme.Spacing.sm)
            .background(Theme.surface, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .padding(.horizontal, Theme.Spacing.xl)
            .padding(.top, Theme.Spacing.md)
            .accessibilityElement(children: .combine)
        }
    }
}
