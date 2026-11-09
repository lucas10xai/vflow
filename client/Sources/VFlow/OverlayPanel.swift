import Combine
import AppKit
import SwiftUI
import VFlowCore

@MainActor
final class OverlayModel: ObservableObject {
    @Published var state: OverlayState = .transcribing
    @Published var level: Float = 0
    /// "Xem chữ chạy trực tiếp" (`POST /v1/partial`) — chữ mờ TẠM, KHÔNG BAO GIỜ chèn vào ô đích;
    /// `nil` khi tắt/không áp dụng (xem `AppController`, `VFlowCore.LivePreviewCoordinator`).
    @Published var livePreviewText: String?
    /// Cỡ HUD (Cài đặt › Chung › Thanh ghi âm) — `OverlayController.show` đọc lại mỗi lần hiện, nên đổi
    /// cài đặt có hiệu lực ở lần ghi kế tiếp, không cần khởi động lại.
    @Published var size: OverlaySize = OverlayPreferences.defaultSize
    /// Vị trí/kiểu HUD — `.island` vẽ bằng `IslandView`, hai vị trí cũ vẽ bằng `OverlayView`.
    @Published var position: OverlayPosition = OverlayPreferences.defaultPosition
    /// Notch của màn hình đang hiện HUD (`nil` = máy không notch). Chỉ dùng cho `.island`.
    @Published var notch: IslandLayout.Notch?
    /// `.island`: đã "mở" (hình phình ra từ notch) hay đang thu về notch. Đổi giá trị này TRONG
    /// `withAnimation`/ngữ cảnh hoạt ảnh thì SwiftUI nội suy kích thước; panel không đổi cỡ.
    @Published var presented = false

    var showsLivePreview: Bool {
        guard size.livePreviewLineCount > 0, let t = livePreviewText, !t.isEmpty else { return false }
        switch state {
        case .listening, .listeningLocked: return true
        default: return false
        }
    }

    // MARK: Dynamic Island

    var islandLabel: String? { OverlayText.islandBody(state) }
    var islandPreview: String? { showsLivePreview ? livePreviewText.map { LivePreviewDisplay.capToTail($0) } : nil }

    /// Kích thước đã đo của thân (nhãn + chữ chạy trực tiếp); `nil` = chỉ có hàng notch.
    var islandBodyMeasure: IslandMeasure.Result? {
        IslandMeasure.body(label: islandLabel, preview: islandPreview, size: size)
    }

    var islandMetrics: IslandLayout.Metrics {
        IslandLayout.metrics(notch: notch,
                             body: islandBodyMeasure.map { .init(width: $0.width, height: $0.height) },
                             maxWidth: size.maxContainerWidth)
    }

    /// Khung panel cố định chứa hình ở cỡ lớn nhất (+ lề bóng) — xem `IslandLayout.canvasSize`.
    var islandCanvas: CGSize {
        let c = IslandLayout.canvasSize(rowHeight: notch?.height ?? IslandLayout.fallbackRowHeight,
                                        maxWidth: size.maxContainerWidth,
                                        previewLines: size.livePreviewLineCount)
        return CGSize(width: c.width, height: c.height)
    }
}

/// Đo chữ THẬT (AppKit) của thân Dynamic Island — đo đồng bộ để hình luôn có kích thước xác định (hoạt ảnh
/// cần số cụ thể ở cả hai đầu), không phụ thuộc nhịp layout của SwiftUI.
@MainActor
enum IslandMeasure {
    static let labelFont = NSFont.systemFont(ofSize: 13, weight: .medium)
    static let previewFont = NSFont.systemFont(ofSize: 12)

    struct Result: Equatable {
        var width: Double
        var height: Double
        var labelSize: CGSize
        var previewSize: CGSize
    }

    /// Chữ rộng vừa một dòng, tối đa `maxWidth`; cao tối đa `maxLines` dòng. Chiều rộng LÀ chiều rộng xác
    /// định mà view phải dùng (`.frame(width:)`) — nếu để `maxWidth` SwiftUI đo chữ thành một dòng.
    static func text(_ s: String, font: NSFont, maxWidth: Double, maxLines: Int) -> CGSize {
        let natural = ceil((s as NSString).size(withAttributes: [.font: font]).width) + 2
        let width = min(natural, maxWidth)
        let rect = (s as NSString).boundingRect(
            with: NSSize(width: width, height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading], attributes: [.font: font])
        let lineHeight = ceil(NSLayoutManager().defaultLineHeight(for: font))
        return CGSize(width: width, height: min(ceil(rect.height), lineHeight * Double(maxLines)))
    }

    static func body(label: String?, preview: String?, size: OverlaySize) -> Result? {
        guard label != nil || preview != nil else { return nil }
        let available = size.maxContainerWidth - 2 * IslandLayout.bodyHorizontalPadding - 2 * IslandLayout.flare
        let l = label.map { text($0, font: labelFont, maxWidth: available, maxLines: 2) } ?? .zero
        let p = preview.map {
            text($0, font: previewFont, maxWidth: min(size.maxPreviewWidth, available), maxLines: size.livePreviewLineCount)
        } ?? .zero
        let gap = (label != nil && preview != nil) ? IslandLayout.bodySpacing : 0
        return Result(width: max(l.width, p.width), height: l.height + gap + p.height, labelSize: l, previewSize: p)
    }
}

/// Hình notch: đỉnh phẳng, hai góc trên LOE ra ngoài `topRadius` (hoà vào thanh menu như notch thật), hai
/// góc dưới bo tròn `bottomRadius`. Cả hai bán kính đều hoạt ảnh được.
struct NotchShape: Shape {
    var topRadius: CGFloat
    var bottomRadius: CGFloat

    var animatableData: AnimatablePair<CGFloat, CGFloat> {
        get { .init(topRadius, bottomRadius) }
        set { topRadius = newValue.first; bottomRadius = newValue.second }
    }

    func path(in rect: CGRect) -> Path {
        let w = rect.width, h = rect.height
        let t = max(0, min(topRadius, w / 2, h))
        let b = max(0, min(bottomRadius, (w - 2 * t) / 2, h - t))
        var p = Path()
        p.move(to: CGPoint(x: rect.minX, y: rect.minY))
        p.addQuadCurve(to: CGPoint(x: rect.minX + t, y: rect.minY + t), control: CGPoint(x: rect.minX + t, y: rect.minY))
        p.addLine(to: CGPoint(x: rect.minX + t, y: rect.maxY - b))
        p.addQuadCurve(to: CGPoint(x: rect.minX + t + b, y: rect.maxY), control: CGPoint(x: rect.minX + t, y: rect.maxY))
        p.addLine(to: CGPoint(x: rect.maxX - t - b, y: rect.maxY))
        p.addQuadCurve(to: CGPoint(x: rect.maxX - t, y: rect.maxY - b), control: CGPoint(x: rect.maxX - t, y: rect.maxY))
        p.addLine(to: CGPoint(x: rect.maxX - t, y: rect.minY + t))
        p.addQuadCurve(to: CGPoint(x: rect.maxX, y: rect.minY), control: CGPoint(x: rect.maxX - t, y: rect.minY))
        p.closeSubpath()
        return p
    }
}

struct OverlayRootView: View {
    @ObservedObject var model: OverlayModel

    var body: some View {
        if model.position == .island {
            IslandView(model: model)
        } else {
            OverlayView(model: model)
        }
    }
}

/// HUD "Dynamic Island": hình đen liền với notch, phình ra từ notch khi bắt đầu ghi và thu lại khi xong.
/// Hàng notch = biểu tượng trạng thái (cánh trái) + sóng âm (cánh phải); thân bên dưới chỉ có khi cần chữ.
struct IslandView: View {
    @ObservedObject var model: OverlayModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private static let wing = CGFloat(IslandLayout.wingWidth)

    var body: some View {
        let m = model.islandMetrics
        let p = OverlayText.present(model.state)
        let open = model.presented
        let canvas = model.islandCanvas
        let shape = NotchShape(topRadius: open ? IslandLayout.flare : 0,
                               bottomRadius: open ? m.bottomRadius : IslandLayout.compactBottomRadius)
        ZStack(alignment: .top) {
            shape.fill(Color.black)
            content(m, p)
                .frame(width: m.width, height: m.height, alignment: .top)
                .opacity(open ? 1 : 0)
                .animation(.easeOut(duration: open ? 0.22 : 0.1).delay(open && !reduceMotion ? 0.1 : 0), value: open)
        }
        .frame(width: open ? m.width : m.collapsedWidth, height: open ? m.height : m.collapsedHeight, alignment: .top)
        .clipShape(shape)
        .shadow(color: .black.opacity(open ? 0.28 : 0), radius: 14, y: 6)
        .frame(width: canvas.width, height: canvas.height, alignment: .top)
        .environment(\.colorScheme, .dark) // hình luôn đen như notch phần cứng, bất kể Sáng/Tối của hệ thống
        .animation(reduceMotion ? nil : .spring(response: 0.42, dampingFraction: 0.74), value: open)
        .animation(reduceMotion ? nil : .spring(response: 0.34, dampingFraction: 0.86), value: m)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(p.accessibilityLabel)
    }

    private func content(_ m: IslandLayout.Metrics, _ p: OverlayPresentation) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                leading(p).frame(width: Self.wing, height: m.rowHeight)
                Color.clear.frame(width: m.gap, height: m.rowHeight)
                trailing(p).frame(width: Self.wing, height: m.rowHeight)
            }
            if let b = model.islandBodyMeasure {
                bodyView(b)
                    .padding(.top, IslandLayout.bodyTopPadding)
                    .padding(.bottom, IslandLayout.bodyBottomPadding)
            }
        }
    }

    @ViewBuilder private func leading(_ p: OverlayPresentation) -> some View {
        if p.showsSpinner {
            ProgressView().controlSize(.small)
        } else {
            Image(systemName: p.symbol)
                .font(.system(size: 13, weight: .medium))
                .symbolRenderingMode(.hierarchical)
                .foregroundStyle(tint(p))
        }
    }

    /// Luôn chiếm đủ bề rộng cánh (kể cả khi không có sóng âm) để hai cánh đối xứng quanh notch ở mọi trạng thái.
    private func trailing(_ p: OverlayPresentation) -> some View {
        ZStack {
            if p.showsLevel {
                LevelMeter(level: model.level, animated: !reduceMotion, tint: .white, barWidth: 2.5, spacing: 2.5, maxHeight: 14)
            }
        }
    }

    /// Trắng đơn sắc như Dynamic Island của Apple; chỉ lỗi giữ đỏ (ngữ nghĩa, không trang trí).
    private func tint(_ p: OverlayPresentation) -> Color { p.isError ? .red : .white }

    private func bodyView(_ b: IslandMeasure.Result) -> some View {
        VStack(spacing: IslandLayout.bodySpacing) {
            if let label = model.islandLabel {
                Text(label)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(.white)
                    .multilineTextAlignment(.center)
                    .lineLimit(2)
                    .frame(width: b.labelSize.width, height: b.labelSize.height)
            }
            if let preview = model.islandPreview {
                Text(preview)
                    .font(.system(size: 12))
                    .foregroundStyle(.white.opacity(0.55))
                    .multilineTextAlignment(.leading)
                    .lineLimit(model.size.livePreviewLineCount)
                    .truncationMode(.head)
                    .frame(width: b.previewSize.width, height: b.previewSize.height, alignment: .topLeading)
                    .accessibilityHidden(true) // chữ tạm — VoiceOver không cần đọc liên tục khi đang gõ
            }
        }
    }
}

struct OverlayView: View {
    @ObservedObject var model: OverlayModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// "Lớn" (4 dòng chữ) dùng khối bo góc thay vì viên thuốc tròn đầu — Capsule cắt chữ ở hai đầu khi cao.
    private var backgroundShape: RoundedRectangle {
        // Bán kính lớn hơn nửa chiều cao bị kẹp về nửa chiều cao ⇒ viên thuốc (như Capsule) với cỡ ≤ "Vừa".
        RoundedRectangle(cornerRadius: model.size == .large ? 22 : 1000, style: .continuous)
    }

    /// Độ rộng khung chữ trực tiếp: vừa bằng chữ một dòng, tối đa `maxPreviewWidth` của cỡ. Phải là
    /// CHIỀU RỘNG XÁC ĐỊNH — với `.frame(maxWidth:)` thì `NSHostingView.fittingSize` (đề xuất bề rộng
    /// "không giới hạn") đo chữ thành MỘT dòng, panel quá thấp và các dòng sau bị cắt.
    private func previewWidth(for text: String) -> CGFloat {
        let natural = (text as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 12)]).width
        return min(ceil(natural) + 2, model.size.maxPreviewWidth)
    }

    var body: some View {
        let p = OverlayText.present(model.state)
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 8) {
                if let mark = BrandIcon.headerMark(pointSize: 16) {
                    Image(nsImage: mark).resizable().frame(width: 16, height: 16).accessibilityHidden(true)
                }
                if p.showsSpinner {
                    ProgressView().controlSize(.small)
                } else {
                    Image(systemName: p.symbol)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(p.isError ? Color.red : (p.showsLevel ? Color.orange : Color.primary))
                }
                Text(p.text)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(.primary)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                if p.showsLevel {
                    LevelMeter(level: model.level, animated: !reduceMotion)
                }
            }
            if model.showsLivePreview, let text = model.livePreviewText {
                let shown = LivePreviewDisplay.capToTail(text)
                Text(shown)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .lineLimit(model.size.livePreviewLineCount)
                    .truncationMode(.head)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(width: previewWidth(for: shown), alignment: .leading)
                    .accessibilityHidden(true) // chữ tạm — VoiceOver không cần đọc liên tục khi đang gõ
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .frame(maxWidth: model.size.maxContainerWidth)
        .background(backgroundShape.fill(.regularMaterial))
        .overlay(backgroundShape.strokeBorder(Color.primary.opacity(0.12), lineWidth: 1))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(p.accessibilityLabel)
        .fixedSize()
        .animation(.spring(response: 0.3, dampingFraction: 0.8), value: model.state)
        .animation(.easeOut(duration: 0.15), value: model.livePreviewText)
    }
}

/// Thanh sóng âm 6 vạch (xem `VFlowCore.WaveformMeter`) — vạch giữa cao nhất, lệch dần hai bên;
/// mượt theo mức âm khi hoạt ảnh được phép, TĨNH (không hoạt ảnh nhưng vẫn đổi theo mức) khi Reduce
/// Motion bật.
struct LevelMeter: View {
    let level: Float
    let animated: Bool
    var tint: Color = .orange
    var barWidth: CGFloat = 3
    var spacing: CGFloat = 2
    var maxHeight: CGFloat = 16

    var body: some View {
        HStack(alignment: .center, spacing: spacing) {
            ForEach(0..<WaveformMeter.defaultBarCount, id: \.self) { i in
                let heightRatio = WaveformMeter.barHeight(level: level, barIndex: i, barCount: WaveformMeter.defaultBarCount)
                Capsule()
                    .fill(tint)
                    .frame(width: barWidth, height: max(barWidth, maxHeight * heightRatio))
            }
        }
        .frame(height: maxHeight)
        .animation(animated ? .easeOut(duration: 0.08) : nil, value: level)
        .accessibilityHidden(true)
    }
}

/// Panel không viền, không lấy focus, nổi trên mọi Space, giữa đáy màn hình phía trên Dock (hoặc dính
/// mép trên cho Dynamic Island).
final class OverlayWindow: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
    /// Dynamic Island phải chạm đỉnh màn hình, đè lên dải thanh menu — AppKit mặc định đẩy panel xuống dưới
    /// thanh menu; trả nguyên khung để giữ đúng vị trí đã tính (`OverlayLayout.frame`).
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}

@MainActor
final class OverlayController {
    private let model = OverlayModel()
    private let panel: OverlayWindow
    private let hosting: NSHostingView<OverlayRootView>
    private let defaults: UserDefaults
    private var hideTimer: Timer?
    /// Island đã thu về notch, chờ hoạt ảnh xong mới `orderOut` — huỷ nếu có `show` mới chen vào.
    private var orderOutWork: DispatchWorkItem?
    private var previewObserver: AnyCancellable?
    /// Màn hình đã chọn ở lần `show` gần nhất (màn hình đang có con trỏ) — đổi cỡ khi chữ trực tiếp
    /// dài ra phải đặt lại khung trên CÙNG màn hình, không nhảy sang màn hình khác.
    private var placementScreen: NSScreen?
    /// Chế độ chụp ảnh: không tự ẩn.
    var sticky = false

    /// Thời gian chờ hoạt ảnh thu về notch trước khi gỡ panel khỏi màn hình.
    private static let islandCollapseSeconds = 0.45

    /// `defaults`: lớp UserDefaults của app (cô lập theo `VFLOW_HOME`) — nơi lưu Vị trí/Cỡ HUD.
    init(defaults: UserDefaults = VFlowDefaults.resolve()) {
        self.defaults = defaults
        hosting = NSHostingView(rootView: OverlayRootView(model: model))
        panel = OverlayWindow(contentRect: NSRect(x: 0, y: 0, width: 200, height: 40),
                              styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        panel.isFloatingPanel = true
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.contentView = hosting
        // Chữ trực tiếp dài ra/ngắn lại làm viên HUD đổi chiều cao — đặt lại khung (neo theo mép đáy
        // hoặc mép trên tuỳ Vị trí). `dropFirst` bỏ giá trị khởi tạo; `async` đợi SwiftUI cập nhật cây
        // view xong rồi mới đo `fittingSize`.
        previewObserver = model.$livePreviewText.dropFirst().sink { [weak self] _ in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.replaceIfVisible() } }
        }
    }

    /// Khung hiện tại của panel — chỉ để test/kiểm tra (panel chưa chắc đã lên màn hình).
    var panelFrameForTesting: NSRect { panel.frame }
    var placementScreenForTesting: NSScreen? { placementScreen }

    /// `thenRestore`: sau khi `state` tự ẩn (vd. cảnh báo "còn ~20s" trong lúc vẫn đang ghi), hiện
    /// lại trạng thái này thay vì ẩn hẳn thanh — tránh thanh "Đang nghe" biến mất giữa chừng.
    func show(_ state: OverlayState, thenRestore: OverlayState? = nil) {
        // Đọc lại cài đặt mỗi lần hiện: đổi Vị trí/Cỡ ở Cài đặt có hiệu lực ngay lần ghi kế tiếp.
        model.size = OverlayPreferences.size(from: defaults)
        model.position = OverlayPreferences.position(from: defaults)
        model.state = state
        let p = OverlayText.present(state)
        placementScreen = NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) }) ?? NSScreen.main
        model.notch = placementScreen.flatMap { Self.notch(on: $0) }
        panel.hasShadow = model.position != .island // island tự vẽ bóng trong SwiftUI
        place()
        // `fittingSize` ngay sau khi đổi state/cỡ có thể còn là của cây view cũ (SwiftUI cập nhật trễ một
        // nhịp) — đo lại sau khi run loop xử lý xong để khung luôn khớp nội dung.
        DispatchQueue.main.async { MainActor.assumeIsolated { [weak self] in self?.replaceIfVisible() } }
        panel.setAccessibilityLabel(p.accessibilityLabel)
        orderOutWork?.cancel()
        orderOutWork = nil
        if !OffscreenRender.enabled {
            panel.orderFrontRegardless()
            announce(state, label: p.accessibilityLabel)
        }
        expand()
        hideTimer?.invalidate()
        hideTimer = nil
        if let after = p.autoHide, !sticky {
            hideTimer = Timer.scheduledTimer(withTimeInterval: after, repeats: false) { [weak self] _ in
                MainActor.assumeIsolated {
                    if let thenRestore { self?.show(thenRestore) } else { self?.hide() }
                }
            }
        }
    }

    /// Island: panel vừa lên màn hình ở trạng thái THU (đúng bằng notch) rồi mở ở nhịp run loop kế — để
    /// SwiftUI kịp vẽ khung thu làm điểm xuất phát, hoạt ảnh phình ra mới chạy. Chụp ảnh/vị trí cũ: mở ngay,
    /// không hoạt ảnh.
    private func expand() {
        guard !model.presented else { return }
        if OffscreenRender.enabled || model.position != .island {
            var t = Transaction(animation: nil)
            t.disablesAnimations = true
            withTransaction(t) { model.presented = true }
            return
        }
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated { self?.model.presented = true }
        }
    }

    /// Đo nội dung rồi đặt khung panel theo Vị trí đã lưu (`OverlayLayout.frame`, hàm thuần có test).
    private func place() {
        guard let screen = placementScreen ?? NSScreen.main else { return }
        panel.setFrame(Self.frame(content: contentSize(), on: screen, position: model.position), display: true)
    }

    /// Island: khung CỐ ĐỊNH (hình tự phình/thu bên trong); vị trí cũ: đo theo nội dung.
    private func contentSize() -> CGSize {
        if model.position == .island { return model.islandCanvas }
        hosting.layoutSubtreeIfNeeded()
        return hosting.fittingSize
    }

    private func replaceIfVisible() {
        guard panel.isVisible else { return }
        place()
    }

    /// Cầu nối AppKit → `OverlayLayout`: đổi `NSScreen`/kích thước nội dung sang `OverlayLayout.Rect` rồi
    /// đổi ngược. Dải hai bên notch chỉ lấy CHIỀU RỘNG (xem `OverlayLayout.auxiliaryAreas`) nên đúng cả
    /// màn hình phụ có gốc toạ độ khác 0.
    static func frame(content: CGSize, on screen: NSScreen, position: OverlayPosition) -> NSRect {
        let sf = screen.frame, vf = screen.visibleFrame
        let screenRect = OverlayLayout.Rect(minX: sf.minX, minY: sf.minY, width: sf.width, height: sf.height)
        let aux = OverlayLayout.auxiliaryAreas(screenFrame: screenRect,
                                               leftWidth: screen.auxiliaryTopLeftArea.map { Double($0.width) },
                                               rightWidth: screen.auxiliaryTopRightArea.map { Double($0.width) },
                                               height: screen.safeAreaInsets.top)
        let r = OverlayLayout.frame(
            contentSize: .init(minX: 0, minY: 0, width: content.width, height: content.height),
            screenFrame: screenRect,
            visibleFrame: .init(minX: vf.minX, minY: vf.minY, width: vf.width, height: vf.height),
            auxiliaryLeft: aux?.left, auxiliaryRight: aux?.right,
            position: position, topInset: screen.safeAreaInsets.top)
        return NSRect(x: r.minX, y: r.minY, width: r.width, height: r.height)
    }

    /// Notch thật của màn hình (`nil` nếu máy không notch) — cùng nguồn số đo với `frame(content:on:position:)`.
    static func notch(on screen: NSScreen) -> IslandLayout.Notch? {
        let sf = screen.frame
        return IslandLayout.notch(screenFrame: .init(minX: sf.minX, minY: sf.minY, width: sf.width, height: sf.height),
                                  leftWidth: screen.auxiliaryTopLeftArea.map { Double($0.width) },
                                  rightWidth: screen.auxiliaryTopRightArea.map { Double($0.width) },
                                  safeTop: Double(screen.safeAreaInsets.top))
    }

    func setLevel(_ level: Float) { model.level = level }

    /// "Xem chữ chạy trực tiếp" — xem `OverlayModel.livePreviewText`.
    func setLivePreviewText(_ text: String?) { model.livePreviewText = text }

    /// `--render-offscreen`: chụp nội dung HUD mà KHÔNG BAO GIỜ hiện lên màn hình. Island chụp kèm nền giả
    /// (dải thanh menu + nền màn hình) để thấy hình đen nổi trên gì — nền này CHỈ có trong ảnh chụp.
    func captureOffscreen(to path: String) {
        let size = contentSize()
        if model.position == .island {
            let menuBar = model.islandMetrics.rowHeight
            let backdrop = ZStack(alignment: .top) {
                LinearGradient(colors: [Color(red: 0.45, green: 0.55, blue: 0.75), Color(red: 0.75, green: 0.6, blue: 0.7)],
                               startPoint: .topLeading, endPoint: .bottomTrailing)
                Rectangle().fill(Color.white.opacity(0.35)).frame(height: menuBar)
            }
            OffscreenRender.capture(OverlayRootView(model: model).background(backdrop), size: size,
                                    colorScheme: OffscreenRender.colorScheme, to: path)
        } else {
            OffscreenRender.capture(OverlayRootView(model: model), size: size,
                                    colorScheme: OffscreenRender.colorScheme, to: path)
        }
    }

    func hide() {
        hideTimer?.invalidate()
        hideTimer = nil
        orderOutWork?.cancel()
        orderOutWork = nil
        guard model.position == .island, panel.isVisible, !OffscreenRender.enabled else {
            model.presented = false
            panel.orderOut(nil)
            return
        }
        // Island: thu về notch rồi mới gỡ panel khỏi màn hình.
        model.presented = false
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated { self?.panel.orderOut(nil) }
        }
        orderOutWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.islandCollapseSeconds, execute: work)
    }

    private func announce(_ state: OverlayState, label: String) {
        if case .listening = state { return } // không cắt lời người dùng khi đang nói
        NSAccessibility.post(element: panel, notification: .announcementRequested,
                             userInfo: [.announcement: label, .priority: NSAccessibilityPriorityLevel.high.rawValue])
    }
}
