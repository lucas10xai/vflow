@preconcurrency import AVFoundation
import SwiftUI
import UniformTypeIdentifiers
import VFlowCore

/// Mục "Quay màn hình": thư viện bản quay, hoặc trình dựng khi có dự án đang mở.
struct StudioView: View {
    let app: AppController
    @ObservedObject var studio: StudioController
    @ObservedObject var library: StudioLibrary
    @State private var importing = false

    var body: some View {
        if let editor = studio.editor {
            StudioEditorView(editor: editor) { studio.close() }.id(editor.folder)
        } else {
            ScrollView {
                VStack(alignment: .leading, spacing: Theme.Spacing.lg) {
                    PageHeader(title: "Quay màn hình", subtitle: "Quay rồi dựng ngay trên máy: tự zoom theo cú bấm, nền đẹp, webcam, phụ đề") {
                        Button("Mở video…") { importing = true }
                        Button("Quay màn hình…", systemImage: "record.circle") { app.toggleScreenRecord() }.buttonStyle(.borderedProminent)
                    }
                    if let problem = studio.problem { Text(problem).foregroundStyle(Theme.warningText) }
                    if studio.loading { ProgressView("Đang mở…") }
                    if library.entries.isEmpty {
                        ContentUnavailableView("Chưa có bản quay nào", systemImage: "record.circle",
                                               description: Text("Bấm Quay màn hình, chọn \"Quay rồi dựng\". Dừng quay là trình dựng mở ra."))
                            .frame(maxWidth: .infinity, minHeight: 260)
                    } else {
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 210), spacing: Theme.Spacing.lg)], spacing: Theme.Spacing.lg) {
                            ForEach(library.entries) { entry in StudioEntryCard(entry: entry, open: { studio.open(entry.folder) }, trash: { library.trash(entry) }) }
                        }
                    }
                }
                .padding(.bottom, Theme.Spacing.xl)
            }
            .task { library.refresh() }
            .fileImporter(isPresented: $importing, allowedContentTypes: [.movie, .video]) { result in
                if case .success(let url) = result { studio.importMovie(url) }
            }
        }
    }
}

private struct StudioEntryCard: View {
    let entry: StudioLibrary.Entry
    let open: () -> Void
    let trash: () -> Void
    @State private var thumbnail: CGImage?

    var body: some View {
        Button(action: open) {
            VStack(alignment: .leading, spacing: 6) {
                ZStack {
                    Color.black.opacity(0.25)
                    if let thumbnail { Image(decorative: thumbnail, scale: 1).resizable().aspectRatio(contentMode: .fit) }
                }
                .aspectRatio(16.0 / 9, contentMode: .fit)
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                Text(entry.folder.name).font(.callout.weight(.medium)).lineLimit(1).truncationMode(.middle)
                Text(entry.date.formatted(date: .abbreviated, time: .shortened)).font(.caption).foregroundStyle(.secondary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button("Dựng", action: open)
            Button("Hiện trong Finder") { NSWorkspace.shared.activateFileViewerSelecting([entry.folder.url]) }
            Divider()
            Button("Chuyển vào Thùng rác", role: .destructive, action: trash)
        }
        .task {
            let generator = AVAssetImageGenerator(asset: AVURLAsset(url: entry.folder.screen))
            generator.maximumSize = CGSize(width: 480, height: 480)
            thumbnail = try? await generator.image(at: CMTime(value: 1, timescale: 1)).image
        }
    }
}

// MARK: - Trình dựng

private struct StudioEditorView: View {
    @ObservedObject var editor: StudioEditor
    let close: () -> Void
    @FocusState private var focused: Bool

    var body: some View {
        VStack(spacing: Theme.Spacing.md) {
            header
            HStack(alignment: .top, spacing: Theme.Spacing.lg) {
                VStack(spacing: Theme.Spacing.sm) {
                    StudioPlayerView(player: editor.player).background(Color.black.opacity(0.15)).clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    transport
                }
                ScrollView { StudioInspector(editor: editor).padding(.trailing, 2) }.frame(width: 268)
            }
            StudioTimelineView(editor: editor, focus: { focused = true })
        }
        .padding(.bottom, Theme.Spacing.lg)
        .focusable()
        .focusEffectDisabled()
        .focused($focused)
        .onAppear { focused = true }
        // Bắt phím ở đây thay vì phím tắt của nút: phím tắt không có ⌘ sẽ nuốt mất chữ đang gõ trong các ô nhập.
        .onKeyPress(.space) { editor.togglePlay(); return .handled }
        .onKeyPress(keys: ["s", "S"]) { _ in editor.split(); return .handled }
        .onKeyPress(keys: [.delete, .deleteForward]) { _ in editor.deleteSelection(); return .handled }
        .onKeyPress(.leftArrow) { editor.seek(editor.playhead - 1.0 / 30); return .handled }
        .onKeyPress(.rightArrow) { editor.seek(editor.playhead + 1.0 / 30); return .handled }
    }

    private var header: some View {
        HStack(spacing: Theme.Spacing.sm) {
            Button("Thư viện", systemImage: "chevron.left", action: close)
            TextField("Tên", text: Binding(get: { editor.project.name }, set: { name in editor.change("tên") { $0.name = name } }))
                .textFieldStyle(.plain).font(.headline).frame(maxWidth: 260)
            if let busy = editor.busy {
                ProgressView(value: busy.progress).frame(width: 110)
                Text("\(busy.title) \(Int(busy.progress * 100))%").font(.caption).monospacedDigit().foregroundStyle(.secondary)
                Button("Huỷ") { editor.cancelWork() }.controlSize(.small)
            } else if let notice = editor.notice {
                Text(notice.text).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                if let file = notice.file { Button("Xem") { NSWorkspace.shared.activateFileViewerSelecting([file]) }.controlSize(.small) }
            }
            Spacer(minLength: 0)
            Button("Hoàn tác", systemImage: "arrow.uturn.backward") { editor.undo() }.labelStyle(.iconOnly).disabled(!editor.canUndo).keyboardShortcut("z")
            Button("Làm lại", systemImage: "arrow.uturn.forward") { editor.redo() }.labelStyle(.iconOnly).disabled(!editor.canRedo).keyboardShortcut("z", modifiers: [.command, .shift])
            StudioExportButton(editor: editor)
        }
    }

    private var transport: some View {
        HStack(spacing: Theme.Spacing.md) {
            Button(editor.playing ? "Dừng" : "Phát", systemImage: editor.playing ? "pause.fill" : "play.fill") { editor.togglePlay() }
                .labelStyle(.iconOnly).help("Phát hoặc dừng (phím cách)")
            Text("\(StudioClock.text(editor.playhead)) / \(StudioClock.text(editor.timeline.duration))").font(.callout).monospacedDigit()
            Spacer()
            Button("Cắt đôi", systemImage: "scissors") { editor.split() }.help("Cắt đoạn phim ở đầu phát (S)")
            Button("Xoá", systemImage: "trash") { editor.deleteSelection() }.disabled(editor.selection == nil).help("Xoá đoạn đang chọn (⌫)")
            if editor.input != nil { Button("Tự zoom", systemImage: "wand.and.stars") { editor.automaticZooms() }.help("Đặt lại các đoạn zoom theo cú bấm chuột") }
        }
        .controlSize(.small)
    }
}

private enum StudioClock {
    static func text(_ seconds: Double) -> String {
        let tenths = Int((seconds * 10).rounded(.down))
        return String(format: "%d:%02d,%d", tenths / 600, tenths / 10 % 60, tenths % 10)
    }
}

private struct StudioExportButton: View {
    let editor: StudioEditor
    @State private var open = false
    @AppStorage("studioExportEdge") private var edge = 1080
    @AppStorage("studioExportFPS") private var fps = 60

    var body: some View {
        Button("Xuất…") { open = true }.buttonStyle(.borderedProminent).disabled(editor.busy != nil)
            .popover(isPresented: $open, arrowEdge: .bottom) {
                VStack(alignment: .leading, spacing: Theme.Spacing.md) {
                    Picker("Cỡ", selection: $edge) {
                        Text("720p").tag(720)
                        Text("1080p").tag(1080)
                        Text("4K").tag(2160)
                    }
                    Picker("Khung hình", selection: $fps) { ForEach([30, 60], id: \.self) { Text("\($0) hình/giây").tag($0) } }
                    let size = editor.project.canvasSize(shortEdge: edge)
                    Text(verbatim: "MP4 \(Int(size.width)) × \(Int(size.height)). GIF luôn nhỏ hơn và dài tối đa 60 giây.").font(.caption).foregroundStyle(.secondary)
                    HStack {
                        Button("Xuất GIF") { run(.gif) }.disabled(editor.timeline.duration > 60)
                        Spacer()
                        Button("Xuất MP4") { run(.mp4) }.buttonStyle(.borderedProminent)
                    }
                }
                .pickerStyle(.segmented).padding().frame(width: 320)
            }
    }

    private func run(_ format: StudioExport.Format) {
        open = false
        editor.export(StudioExport.Options(format: format, shortEdge: edge, fps: fps))
    }
}

private struct StudioPlayerView: NSViewRepresentable {
    let player: AVPlayer

    final class Host: NSView {
        let playerLayer = AVPlayerLayer()
        init(player: AVPlayer) {
            super.init(frame: .zero)
            wantsLayer = true
            playerLayer.player = player
            playerLayer.videoGravity = .resizeAspect
            layer?.addSublayer(playerLayer)
        }
        required init?(coder: NSCoder) { fatalError("không dùng") }
        override func layout() {
            super.layout()
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            playerLayer.frame = bounds
            CATransaction.commit()
        }
    }

    func makeNSView(context: Context) -> Host { Host(player: player) }
    func updateNSView(_ view: Host, context: Context) {}
    static func dismantleNSView(_ view: Host, coordinator: ()) { view.playerLayer.player = nil }
}

// MARK: - Dòng thời gian

private struct StudioTimelineView: View {
    @ObservedObject var editor: StudioEditor
    let focus: () -> Void
    @State private var magnification = 1.0
    @State private var dragging: (start: Double, end: Double)?

    private let label: CGFloat = 92, rowHeight: CGFloat = 26
    private var tracks: [StudioEditor.Track] { StudioEditor.Track.allCases.filter { $0 != .scene || editor.project.hasCamera } }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .top, spacing: 0) {
                VStack(alignment: .leading, spacing: 4) {
                    Color.clear.frame(height: 16)
                    Text("Phim").font(.caption.weight(.medium)).frame(height: rowHeight + 6)
                    ForEach(tracks, id: \.self) { track in
                        HStack(spacing: 4) {
                            Text(track.title).font(.caption.weight(.medium))
                            Button("Thêm \(track.title.lowercased())", systemImage: "plus") { editor.add(track); focus() }.labelStyle(.iconOnly).buttonStyle(.borderless).controlSize(.small)
                                .help("Thêm ở đầu phát")
                        }
                        .frame(height: height(track))
                    }
                }
                .frame(width: label, alignment: .leading)
                GeometryReader { proxy in
                    let scale = max(1, (proxy.size.width - 8) * magnification / max(0.1, editor.timeline.duration))
                    ScrollView(.horizontal, showsIndicators: magnification > 1) {
                        rows(scale).frame(width: scale * editor.timeline.duration + 8, alignment: .leading).coordinateSpace(name: "dong")
                    }
                }
                .frame(height: 16 + 4 + rowHeight + 6 + tracks.reduce(0) { $0 + height($1) + 4 })
            }
            HStack {
                Text("Bấm hoặc kéo trên thước để dời đầu phát; kéo hai mép một đoạn để chỉnh.").font(.caption).foregroundStyle(.secondary)
                Spacer()
                Image(systemName: "minus.magnifyingglass").font(.caption).foregroundStyle(.secondary)
                Slider(value: $magnification, in: 1...12).frame(width: 120).controlSize(.mini).accessibilityLabel("Phóng dòng thời gian")
                Image(systemName: "plus.magnifyingglass").font(.caption).foregroundStyle(.secondary)
            }
        }
        .cardBackground()
    }

    /// Vùng che và chữ có thể chồng giờ nhau: xếp thành nhiều làn để đoạn nào cũng bấm trúng được.
    private func lanes(_ track: StudioEditor.Track) -> [UUID: Int] {
        var ends: [Double] = [], result: [UUID: Int] = [:]
        for span in editor.spans(track).sorted(by: { $0.start < $1.start }) {
            let lane = ends.firstIndex { $0 <= span.start + 0.001 } ?? ends.count
            if lane == ends.count { ends.append(span.end) } else { ends[lane] = span.end }
            result[span.id] = lane
        }
        return result
    }

    private func height(_ track: StudioEditor.Track) -> CGFloat { CGFloat((lanes(track).values.max() ?? 0) + 1) * rowHeight }

    private func rows(_ scale: CGFloat) -> some View {
        ZStack(alignment: .topLeading) {
            VStack(alignment: .leading, spacing: 4) {
                ruler(scale)
                ZStack(alignment: .leading) {
                    ForEach(Array(editor.project.clips.enumerated()), id: \.element.id) { index, clip in
                        let selected = editor.selection == .clip(clip.id)
                        block(clip.speed == 1 ? StudioClock.text(clip.duration) : "\(clip.speed.formatted())× · \(StudioClock.text(clip.duration))",
                              width: clip.duration * scale - 2, height: rowHeight + 6, color: .accentColor, selected: selected)
                            .overlay(alignment: .leading) { if selected { handle { clipEdge(clip, leading: true, $0, scale) } } }
                            .overlay(alignment: .trailing) { if selected { handle { clipEdge(clip, leading: false, $0, scale) } } }
                            .onTapGesture { editor.selection = .clip(clip.id); focus() }
                            .offset(x: editor.timeline.start(of: min(index, editor.timeline.clips.count - 1)) * scale)
                    }
                }
                .frame(height: rowHeight + 6, alignment: .leading)
                ForEach(tracks, id: \.self) { track in row(track, scale) }
            }
            Rectangle().fill(Color.red).frame(width: 1.5).offset(x: editor.playhead * scale).allowsHitTesting(false)
        }
    }

    private func ruler(_ scale: CGFloat) -> some View {
        let step = [0.5, 1, 2, 5, 10, 15, 30, 60, 120, 300, 600].first { $0 * scale >= 56 } ?? 900
        return Canvas { context, size in
            for time in stride(from: 0, through: editor.timeline.duration, by: step) {
                let x = time * scale
                context.fill(Path(CGRect(x: x, y: 10, width: 1, height: 6)), with: .color(.secondary))
                context.draw(Text(StudioClock.text(time)).font(.system(size: 9)).foregroundStyle(.secondary), at: CGPoint(x: x + 3, y: 5), anchor: .leading)
            }
        }
        .frame(height: 16)
        .contentShape(Rectangle())
        .gesture(DragGesture(minimumDistance: 0).onChanged { editor.seek($0.location.x / scale); focus() })
    }

    private func row(_ track: StudioEditor.Track, _ scale: CGFloat) -> some View {
        let lanes = lanes(track)
        return ZStack(alignment: .topLeading) {
            RoundedRectangle(cornerRadius: 5).fill(Color.primary.opacity(0.04))
            ForEach(editor.spans(track)) { span in
                let selected = editor.selection == .item(track, span.id), ranges = editor.timeline.ranges(from: span.start, to: span.end)
                ForEach(Array(ranges.enumerated()), id: \.offset) { index, range in
                    block(span.title, width: (range.upperBound - range.lowerBound) * scale - 2, height: rowHeight - 2, color: color(track), selected: selected)
                        .gesture(DragGesture(minimumDistance: 2, coordinateSpace: .named("dong"))
                            .onChanged { value in move(track, span, value.translation.width / scale, .both) }.onEnded { _ in dragging = nil })
                        .overlay(alignment: .leading) { if selected, index == 0 { handle { move(track, span, $0, .start, scale) } } }
                        .overlay(alignment: .trailing) { if selected, index == ranges.count - 1 { handle { move(track, span, $0, .end, scale) } } }
                        .onTapGesture { editor.selection = .item(track, span.id); focus() }
                        .offset(x: range.lowerBound * scale, y: CGFloat(lanes[span.id] ?? 0) * rowHeight + 1)
                }
            }
        }
        .frame(height: height(track), alignment: .topLeading)
    }

    private func color(_ track: StudioEditor.Track) -> Color {
        switch track {
        case .zoom: .purple
        case .scene: .teal
        case .mask: .gray
        case .text: .green
        }
    }

    private func block(_ title: String, width: CGFloat, height: CGFloat, color: Color, selected: Bool) -> some View {
        RoundedRectangle(cornerRadius: 5, style: .continuous).fill(color.opacity(selected ? 0.75 : 0.45))
            .overlay { Text(title).font(.system(size: 10, weight: .medium)).lineLimit(1).padding(.horizontal, 8) }
            .overlay { RoundedRectangle(cornerRadius: 5, style: .continuous).strokeBorder(selected ? Color.primary : .clear, lineWidth: 1.5) }
            .frame(width: max(4, width), height: height)
            .contentShape(Rectangle())
    }

    private func handle(_ drag: @escaping (CGFloat) -> Void) -> some View {
        Capsule().fill(Color.primary).frame(width: 4, height: 14).padding(.horizontal, 2).frame(width: 12).contentShape(Rectangle())
            .highPriorityGesture(DragGesture(minimumDistance: 1, coordinateSpace: .named("dong")).onChanged { drag($0.translation.width) }.onEnded { _ in dragging = nil })
            .onHover { inside in if inside { NSCursor.resizeLeftRight.push() } else { NSCursor.pop() } }
    }

    // MARK: Kéo

    private enum Edge { case start, end, both }

    private func move(_ track: StudioEditor.Track, _ span: StudioEditor.Span, _ pixels: CGFloat, _ edge: Edge, _ scale: CGFloat) { move(track, span, pixels / scale, edge) }

    /// `delta` là giây của bản dựng; đổi về giờ gốc qua đoạn phim nằm dưới con trỏ để chỗ tua nhanh vẫn kéo đúng tay.
    private func move(_ track: StudioEditor.Track, _ span: StudioEditor.Span, _ delta: Double, _ edge: Edge) {
        let ranges = editor.timeline.ranges(from: span.start, to: span.end)
        if dragging == nil { dragging = (ranges.first?.lowerBound ?? 0, ranges.last?.upperBound ?? 0) }
        editor.selection = .item(track, span.id)
        guard let origin = dragging else { return }
        func source(_ time: Double) -> Double { editor.timeline.locate(min(max(0, time), editor.timeline.duration))?.source ?? 0 }
        switch edge {
        case .start: editor.setSpan(track, span.id, start: min(source(origin.start + delta), span.end - 0.2), end: span.end)
        case .end: editor.setSpan(track, span.id, start: span.start, end: max(source(origin.end + delta), span.start + 0.2))
        case .both:
            let length = span.end - span.start, start = min(max(0, source(origin.start + delta)), editor.project.duration - length)
            editor.setSpan(track, span.id, start: start, end: start + length)
        }
    }

    private func clipEdge(_ clip: StudioClip, leading: Bool, _ pixels: CGFloat, _ scale: CGFloat) {
        if dragging == nil { dragging = (clip.start, clip.end) }
        guard let origin = dragging else { return }
        let delta = pixels / scale * clip.speed
        editor.change("mép-\(clip.id)") { project in
            guard let index = project.clips.firstIndex(where: { $0.id == clip.id }) else { return }
            if leading { project.clips[index].start = min(max(0, origin.start + delta), origin.end - StudioProject.shortestClip) }
            else { project.clips[index].end = max(min(project.duration, origin.end + delta), origin.start + StudioProject.shortestClip) }
        }
    }
}

// MARK: - Bảng chỉnh

private struct StudioInspector: View {
    @ObservedObject var editor: StudioEditor
    @State private var page = Page.canvas

    private enum Page: String, CaseIterable { case canvas, cursor, camera, captions, sound
        var symbol: String {
            switch self {
            case .canvas: "photo.artframe"
            case .cursor: "cursorarrow"
            case .camera: "web.camera"
            case .captions: "captions.bubble"
            case .sound: "speaker.wave.2"
            }
        }
        var title: String {
            switch self {
            case .canvas: "Khung và nền"
            case .cursor: "Con trỏ và phím"
            case .camera: "Webcam"
            case .captions: "Phụ đề"
            case .sound: "Âm thanh"
            }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.md) {
            if let selection = editor.selection {
                HStack {
                    Text(title(selection)).font(.headline)
                    Spacer()
                    Button("Xong") { editor.selection = nil }.controlSize(.small)
                }
                selected(selection)
            } else {
                HStack(spacing: 4) {
                    ForEach(Page.allCases.filter { $0 != .camera || editor.project.hasCamera }, id: \.self) { item in
                        Button { page = item } label: { Image(systemName: item.symbol).frame(maxWidth: .infinity, minHeight: 24) }
                            .buttonStyle(.plain).background(page == item ? Theme.selection : .clear, in: RoundedRectangle(cornerRadius: 6))
                            .help(item.title).accessibilityLabel(item.title)
                    }
                }
                Text(page.title).font(.headline)
                switch page {
                case .canvas: canvas
                case .cursor: cursor
                case .camera: camera
                case .captions: StudioCaptions(editor: editor)
                case .sound: sound
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: Nối vào dự án

    private func bind<T: Equatable>(_ path: WritableKeyPath<StudioProject, T>) -> Binding<T> {
        Binding(get: { editor.project[keyPath: path] }, set: { value in editor.change("\(path)") { $0[keyPath: path] = value } })
    }

    private func slider(_ title: String, _ value: Binding<Double>, _ range: ClosedRange<Double>, percent: Bool = true) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(title).font(.callout)
                Spacer()
                Text(percent ? "\(Int((value.wrappedValue * 100).rounded()))%" : String(format: "%.1f×", value.wrappedValue)).font(.caption).monospacedDigit().foregroundStyle(.secondary)
            }
            Slider(value: value, in: range).controlSize(.small).accessibilityLabel(title)
        }
    }

    private var canvas: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.md) {
            Picker("Tỉ lệ", selection: bind(\.style.aspect)) { ForEach(StudioStyle.Aspect.allCases, id: \.self) { Text($0.title).tag($0) } }
            VStack(alignment: .leading, spacing: 6) {
                Text("Nền").font(.callout)
                HStack(spacing: 6) {
                    ForEach(ScreenshotBackdrop.Fill.allCases, id: \.self) { fill in
                        swatch(.preset(fill), fill.title) { StudioFillSwatch(fill: fill) }
                    }
                }
                HStack {
                    ColorPicker("Màu", selection: Binding(get: { color }, set: { value in editor.change("màu") { $0.style.background = .color(Self.hex(value)) } }), supportsOpacity: false)
                    Spacer()
                    Button("Ảnh…") { editor.chooseBackground() }
                }
                .font(.callout)
            }
            slider("Lề", bind(\.style.padding), 0...0.25)
            slider("Bo góc", bind(\.style.corner), 0...0.1)
            slider("Bóng", bind(\.style.shadow), 0...1)
            Divider()
            Button("Dùng kiểu này cho bản quay mới") { editor.keepStyleForNewRecordings() }
                .help("Áp dụng nền, con trỏ, webcam và phụ đề đang chỉnh cho các bản quay sau")
        }
    }

    private func swatch(_ background: StudioStyle.Background, _ title: String, @ViewBuilder _ content: () -> some View) -> some View {
        Button { editor.change("nền") { $0.style.background = background } } label: {
            content().frame(width: 38, height: 26).clipShape(RoundedRectangle(cornerRadius: 5))
                .overlay { RoundedRectangle(cornerRadius: 5).strokeBorder(editor.project.style.background == background ? Theme.accent : Color.primary.opacity(0.15), lineWidth: editor.project.style.background == background ? 2 : 1) }
        }
        .buttonStyle(.plain).help(title).accessibilityLabel(title)
    }

    private var color: Color {
        if case .color(let hex) = editor.project.style.background { return Color(nsColor: NSColor(srgbHex: hex)) }
        return .black
    }

    private static func hex(_ color: Color) -> String {
        let value = NSColor(color).usingColorSpace(.sRGB) ?? .black
        return String(format: "%02X%02X%02X", Int((value.redComponent * 255).rounded()), Int((value.greenComponent * 255).rounded()), Int((value.blueComponent * 255).rounded()))
    }

    @ViewBuilder private var cursor: some View {
        if editor.input == nil {
            Text("Video này không có dữ liệu con trỏ. Chỉ bản quay bằng vflow mới có.").font(.callout).foregroundStyle(.secondary)
        } else {
            VStack(alignment: .leading, spacing: Theme.Spacing.md) {
                Toggle("Hiện con trỏ", isOn: bind(\.style.showsCursor))
                slider("Cỡ", bind(\.style.cursorSize), 1...4, percent: false)
                Picker("Chuyển động", selection: bind(\.style.smoothing)) { ForEach(StudioStyle.Smoothing.allCases, id: \.self) { Text($0.title).tag($0) } }
                Toggle("Ẩn khi đứng yên", isOn: bind(\.style.hidesIdleCursor))
                Toggle("Vòng sáng khi bấm", isOn: bind(\.style.showsClicks))
                Toggle("Hiện phím tắt đã bấm", isOn: bind(\.style.showsKeys)).disabled(editor.input?.keys.isEmpty != false)
            }
        }
    }

    private var camera: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.md) {
            Toggle("Hiện webcam", isOn: bind(\.style.showsCamera))
            Picker("Dáng", selection: bind(\.style.cameraShape)) { ForEach(StudioStyle.CameraShape.allCases, id: \.self) { Text($0.title).tag($0) } }.pickerStyle(.segmented)
            slider("Cỡ", bind(\.style.cameraSize), 0.12...0.6)
            VStack(alignment: .leading, spacing: 4) {
                Text("Vị trí").font(.callout)
                let size = editor.project.canvasSize(shortEdge: 90)
                StudioPointPad(point: bind(\.style.cameraCenter), size: size.width > 240 ? CGSize(width: 240, height: 240 * size.height / size.width) : size)
            }
            Toggle("Lật gương", isOn: bind(\.style.mirrorsCamera))
            Toggle("Làm mờ nền phía sau", isOn: bind(\.style.blursCameraBackground))
            Toggle("Thu nhỏ khi zoom", isOn: bind(\.style.shrinksCameraOnZoom))
        }
    }

    private var sound: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.md) {
            if editor.project.hasMicrophone { slider("Micro", bind(\.microphoneVolume), 0...1) }
            if editor.project.hasSystemAudio { slider("Tiếng máy", bind(\.systemVolume), 0...1) }
            if !editor.project.hasMicrophone, !editor.project.hasSystemAudio { Text("Bản quay này không có tiếng.").font(.callout).foregroundStyle(.secondary) }
            Divider()
            if let music = editor.project.music {
                Text(music).font(.callout).lineLimit(1).truncationMode(.middle)
                slider("Nhạc nền", bind(\.musicVolume), 0...1)
                Button("Bỏ nhạc") { editor.change("nhạc") { $0.music = nil } }
            } else {
                Button("Thêm nhạc nền…") { editor.chooseMusic() }
                Text("Nhạc ngắn hơn phim thì tự lặp, và nhỏ dần ở cuối.").font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    // MARK: Đoạn đang chọn

    private func title(_ selection: StudioEditor.Selection) -> String {
        switch selection {
        case .clip: "Đoạn phim"
        case .item(let track, _): track.title
        }
    }

    @ViewBuilder private func selected(_ selection: StudioEditor.Selection) -> some View {
        switch selection {
        case .clip(let id):
            if let index = editor.project.clips.firstIndex(where: { $0.id == id }) {
                VStack(alignment: .leading, spacing: Theme.Spacing.md) {
                    Picker("Tốc độ", selection: bind(\.clips[index].speed)) { ForEach(StudioClip.speeds, id: \.self) { Text("\($0.formatted())×").tag($0) } }
                    HStack {
                        Button("Lên trước") { swap(index, index - 1) }.disabled(index == 0)
                        Button("Ra sau") { swap(index, index + 1) }.disabled(index == editor.project.clips.count - 1)
                    }
                    Button("Xoá đoạn này", role: .destructive) { editor.deleteSelection() }.disabled(editor.project.clips.count == 1)
                }
            }
        case .item(.zoom, let id):
            if let index = editor.project.zooms.firstIndex(where: { $0.id == id }) {
                let zoom = editor.project.zooms[index]
                VStack(alignment: .leading, spacing: Theme.Spacing.md) {
                    slider("Phóng", bind(\.zooms[index].amount), StudioZoom.amounts, percent: false)
                    Picker("Điểm nhìn", selection: Binding(get: { zoom.focus == nil }, set: { auto in editor.change("điểm nhìn") { $0.zooms[index].focus = auto ? nil : StudioPoint(x: 0.5, y: 0.5) } })) {
                        if editor.input != nil { Text("Theo con trỏ").tag(true) }
                        Text("Cố định").tag(false)
                    }
                    if let focus = zoom.focus {
                        StudioFramePicker(editor: editor, time: (zoom.start + zoom.end) / 2) { size in
                            Circle().strokeBorder(.white, lineWidth: 2).background(Circle().fill(Theme.accent)).frame(width: 22, height: 22)
                                .position(x: focus.x * size.width, y: focus.y * size.height)
                        } drag: { point, _, _ in editor.change("điểm-\(id)") { $0.zooms[index].focus = point } }
                        Text("Bấm vào chỗ muốn phóng tới.").font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
        case .item(.scene, let id):
            if let index = editor.project.scenes.firstIndex(where: { $0.id == id }) {
                Picker("Bố cục", selection: bind(\.scenes[index].layout)) { ForEach(StudioScene.Layout.allCases, id: \.self) { Text($0.title).tag($0) } }.pickerStyle(.radioGroup)
            }
        case .item(.mask, let id):
            if let index = editor.project.masks.firstIndex(where: { $0.id == id }) {
                let mask = editor.project.masks[index]
                VStack(alignment: .leading, spacing: Theme.Spacing.md) {
                    Picker("Kiểu", selection: bind(\.masks[index].style)) { ForEach(StudioMask.Style.allCases, id: \.self) { Text($0.title).tag($0) } }.pickerStyle(.segmented)
                    StudioFramePicker(editor: editor, time: (mask.start + mask.end) / 2) { size in
                        Rectangle().strokeBorder(Theme.accent, lineWidth: 2).background(Theme.accent.opacity(0.25)).frame(width: mask.size.x * size.width, height: mask.size.y * size.height)
                            .position(x: (mask.origin.x + mask.size.x / 2) * size.width, y: (mask.origin.y + mask.size.y / 2) * size.height)
                    } drag: { point, from, _ in
                        editor.change("vùng-\(id)") {
                            $0.masks[index].origin = StudioPoint(x: min(point.x, from.x), y: min(point.y, from.y))
                            $0.masks[index].size = StudioPoint(x: max(0.01, abs(point.x - from.x)), y: max(0.01, abs(point.y - from.y)))
                        }
                    }
                    Text("Kéo trên hình để vẽ lại vùng. Vùng đứng yên, không tự bám theo nội dung khi trang cuộn.").font(.caption).foregroundStyle(.secondary)
                }
            }
        case .item(.text, let id):
            if let index = editor.project.texts.firstIndex(where: { $0.id == id }) {
                VStack(alignment: .leading, spacing: Theme.Spacing.md) {
                    TextField("Nội dung", text: bind(\.texts[index].text), axis: .vertical).lineLimit(1...4)
                    slider("Cỡ chữ", bind(\.texts[index].size), 0.02...0.2)
                    Text("Vị trí").font(.callout)
                    let size = editor.project.canvasSize(shortEdge: 90)
                    StudioPointPad(point: bind(\.texts[index].center), size: size.width > 240 ? CGSize(width: 240, height: 240 * size.height / size.width) : size)
                }
            }
        }
    }

    private func swap(_ a: Int, _ b: Int) { editor.change("đổi chỗ") { $0.clips.swapAt(a, b) } }
}

private struct StudioFillSwatch: NSViewRepresentable {
    let fill: ScreenshotBackdrop.Fill
    func makeNSView(context: Context) -> NSImageView {
        let size = CGSize(width: 76, height: 52), view = NSImageView()
        view.imageScaling = .scaleAxesIndependently
        view.setContentHuggingPriority(.init(1), for: .horizontal)
        if let canvas = ImageFile.canvas(size) {
            ScreenshotRenderer.drawBackground(fill, size: size, space: CGColorSpace(name: CGColorSpace.sRGB)!, ctx: canvas)
            view.image = canvas.makeImage().map { NSImage(cgImage: $0, size: size) }
        }
        return view
    }
    func updateNSView(_ view: NSImageView, context: Context) {}
}

/// Ô nhỏ thay cho khung hình: kéo chấm để đặt vị trí.
private struct StudioPointPad: View {
    @Binding var point: StudioPoint
    let size: CGSize

    var body: some View {
        RoundedRectangle(cornerRadius: 5).fill(Color.primary.opacity(0.08)).frame(width: size.width, height: size.height)
            .overlay { Circle().fill(Theme.accent).frame(width: 14, height: 14).position(x: point.x * size.width, y: point.y * size.height) }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { value in
                point = StudioPoint(x: min(max(0, value.location.x / size.width), 1), y: min(max(0, value.location.y / size.height), 1))
            })
            .accessibilityLabel("Vị trí")
    }
}

/// Khung gốc của màn hình ở một mốc, để chỉ chỗ zoom hoặc vẽ vùng che.
private struct StudioFramePicker<Mark: View>: View {
    let editor: StudioEditor
    let time: Double
    @ViewBuilder let mark: (CGSize) -> Mark
    /// Vị trí hiện tại, vị trí lúc nhấn, và đã thả chưa.
    let drag: (StudioPoint, StudioPoint, Bool) -> Void
    @State private var image: CGImage?

    var body: some View {
        let width: CGFloat = 262, size = CGSize(width: width, height: width * CGFloat(editor.project.height) / CGFloat(max(1, editor.project.width)))
        ZStack {
            Color.black.opacity(0.3)
            if let image { Image(decorative: image, scale: 1).resizable() }
            mark(size)
        }
        .frame(width: size.width, height: size.height)
        .clipShape(RoundedRectangle(cornerRadius: 5))
        .contentShape(Rectangle())
        .gesture(DragGesture(minimumDistance: 0).onChanged { send($0, size, false) }.onEnded { send($0, size, true) })
        .task(id: (time * 2).rounded()) { image = await editor.screenFrame(at: time) }
    }

    private func send(_ value: DragGesture.Value, _ size: CGSize, _ ended: Bool) {
        func point(_ location: CGPoint) -> StudioPoint { StudioPoint(x: min(max(0, location.x / size.width), 1), y: min(max(0, location.y / size.height), 1)) }
        drag(point(value.location), point(value.startLocation), ended)
    }
}

private struct StudioCaptions: View {
    @ObservedObject var editor: StudioEditor

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.md) {
            if editor.project.cues.isEmpty {
                Text("Chép lời bằng model nhận dạng trong máy rồi hiện lên hình.").font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Button("Tạo phụ đề") { editor.makeCaptions() }.disabled(editor.busy != nil || !(editor.project.hasMicrophone || editor.project.hasSystemAudio))
            } else {
                Toggle("Hiện phụ đề", isOn: style(\.showsCaptions))
                Toggle("Đặt ở trên", isOn: style(\.captionsOnTop))
                HStack {
                    Text("Cỡ").font(.callout)
                    Slider(value: style(\.captionScale), in: 0.6...1.8).controlSize(.small)
                }
                HStack {
                    Button("Chép lại") { editor.makeCaptions() }
                    if editor.canTranslate {
                        Menu("Dịch") {
                            ForEach([TranslationTarget.english, .chinese, .japanese, .korean], id: \.self) { language in Button(language.title) { editor.translateCaptions(to: language) } }
                        }
                        .fixedSize()
                    }
                }
                .disabled(editor.busy != nil)
                Text("Sửa chữ ngay tại đây. Bấm hình cây kéo để bỏ luôn đoạn phim của câu đó.").font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                LazyVStack(alignment: .leading, spacing: 6) {
                    ForEach(Array(editor.project.cues.enumerated()), id: \.offset) { index, cue in
                        let kept = !editor.timeline.ranges(from: Double(cue.startMs) / 1000, to: Double(cue.endMs) / 1000).isEmpty
                        HStack(alignment: .top, spacing: 4) {
                            TextField("Lời", text: Binding(get: { editor.project.cues.indices.contains(index) ? editor.project.cues[index].text : "" },
                                                           set: { text in editor.change("câu-\(index)") { if $0.cues.indices.contains(index) { $0.cues[index].text = text } } }), axis: .vertical)
                                .font(.callout).lineLimit(1...5).strikethrough(!kept).foregroundStyle(kept ? Color.primary : Color.secondary)
                            Button("Tới câu này", systemImage: "play") { if let start = editor.timeline.ranges(from: Double(cue.startMs) / 1000, to: Double(cue.endMs) / 1000).first?.lowerBound { editor.seek(start) } }
                                .disabled(!kept)
                            Button("Bỏ đoạn phim của câu này", systemImage: "scissors") { editor.cutFootage(of: cue) }.disabled(!kept)
                        }
                        .labelStyle(.iconOnly).buttonStyle(.borderless).controlSize(.small)
                    }
                }
            }
        }
    }

    private func style<T: Equatable>(_ path: WritableKeyPath<StudioStyle, T>) -> Binding<T> {
        Binding(get: { editor.project.style[keyPath: path] }, set: { value in editor.change("\(path)") { $0.style[keyPath: path] = value } })
    }
}
