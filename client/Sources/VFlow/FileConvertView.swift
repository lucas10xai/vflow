import AVKit
import SwiftUI
import UniformTypeIdentifiers
import VFlowCore

/// Mục "Đổi tệp" trong cửa sổ chính: bật vòng chọn khi kéo tệp, hoặc thả tệp vào đây rồi bấm.
struct FileConvertView: View {
    let controller: AppController
    @ObservedObject var jobs: FileJobs
    @AppStorage(AppController.fileWheelKey) private var wheelEnabled = false
    @State private var files: [URL] = []
    @State private var capabilities = ConversionCapabilities()
    @State private var choosing = false
    @State private var targeted = false
    @State private var draft: FileRecipe?

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.lg) {
            PageHeader(title: "Đổi tệp", subtitle: "Đổi định dạng, nén, tách, ghép ngay trên máy; tệp gốc luôn được giữ nguyên")
            if let url = jobs.trimming { trimCard(url) }
            wheelCard
            dropCard
            if !jobs.jobs.isEmpty { recentCard }
            recipeCard
        }
        .task {
            await jobs.detectCapabilities()
            capabilities = jobs.capabilities
        }
        .fileImporter(isPresented: $choosing, allowedContentTypes: [.item], allowsMultipleSelection: true) { result in
            if case .success(let urls) = result { files = urls }
        }
    }

    private func trimCard(_ url: URL) -> some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.md) {
            HStack {
                Text("Cắt đoạn").font(.headline)
                Text(url.lastPathComponent).font(.callout).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            }
            TrimEditor(url: url) { range in
                jobs.trimming = nil
                if let range { jobs.run(FileRecipe(.trim(start: range.lowerBound, end: range.upperBound)), on: [url]) }
            }
            .frame(height: FileKind.of(url) == .audio ? 120 : 340)
            .id(url)
        }
        .cardBackground()
    }

    private var wheelCard: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.md) {
            HStack(spacing: Theme.Spacing.lg) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Kéo tệp rồi chạm ⇧").font(.headline)
                    Text("Đang kéo tệp, hoặc ảnh từ trình duyệt, chạm ⇧ để hiện vòng chọn quanh con trỏ rồi thả vào định dạng muốn đổi. Tệp mới nằm cạnh tệp gốc; ảnh kéo từ ứng dụng khác thì ra Downloads.")
                        .font(.footnote).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                Spacer()
                Toggle("Vòng chọn khi kéo tệp", isOn: Binding(get: { wheelEnabled }, set: { wheelEnabled = $0; controller.fileWheel.enabled = $0 }))
                    .labelsHidden().toggleStyle(.switch)
            }
            if wheelEnabled {
                HStack(spacing: Theme.Spacing.lg) {
                    ForEach(WheelMode.allCases, id: \.self) { mode in
                        HStack(spacing: Theme.Spacing.xs) {
                            Keycap(symbol: mode.keySymbol)
                            Text(mode.title).font(.callout)
                        }
                    }
                }
            }
        }
        .cardBackground()
    }

    private var dropCard: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.md) {
            HStack(spacing: Theme.Spacing.md) {
                Image(systemName: "arrow.triangle.2.circlepath").font(.title2).foregroundStyle(.secondary).accessibilityHidden(true)
                Text(files.isEmpty ? "Thả tệp vào đây, hoặc" : files.count == 1 ? files[0].lastPathComponent : "\(files.count) tệp")
                    .font(.callout).lineLimit(1).truncationMode(.middle)
                Button("Chọn tệp…") { choosing = true }
                Spacer()
                if !files.isEmpty { Button("Bỏ chọn") { files = [] } }
            }
            if !files.isEmpty {
                let recipes = WheelChoice.recipes(for: files, capabilities: capabilities, preferences: jobs.preferences)
                if !recipes.isEmpty { choices("Công thức", recipes) }
                choices("Đổi sang", WheelChoice.choices(.convert, for: files, capabilities: capabilities, preferences: jobs.preferences).filter { item in !recipes.contains { $0.id == item.id } })
                let tools = FileTool.available(for: files, capabilities: capabilities)
                choices("Công cụ", WheelChoice.choices(.tools, for: files, capabilities: capabilities, preferences: jobs.preferences))
                if tools.contains(.subtitleEnglish) {
                    Text("Phụ đề Anh, Trung gửi lời thoại qua bộ dịch đang chọn ở Cài đặt; các việc khác chạy hết trên máy.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            } else if !capabilities.hasFFmpeg || !capabilities.writesWebP {
                Text("Muốn thêm \(missing): chạy \"brew install \(package)\" rồi mở lại vflow.")
                    .font(.footnote).foregroundStyle(.secondary).textSelection(.enabled)
            }
        }
        .cardBackground()
        .overlay {
            RoundedRectangle(cornerRadius: Theme.cardCornerRadius, style: .continuous)
                .strokeBorder(Theme.accent, lineWidth: targeted ? 2 : 0)
        }
        .dropDestination(for: URL.self) { urls, _ in
            files = urls.filter(\.isFileURL)
            return !files.isEmpty
        } isTargeted: { targeted = $0 }
    }

    private var missing: String {
        [capabilities.writesWebP ? nil : "WebP", capabilities.hasFFmpeg ? nil : "MP3, WebM, MKV, Opus"].compactMap { $0 }.joined(separator: ", ")
    }

    private var package: String {
        [capabilities.writesWebP ? nil : "webp", capabilities.hasFFmpeg ? nil : "ffmpeg"].compactMap { $0 }.joined(separator: " ")
    }

    private func choices(_ title: String, _ items: [WheelChoice]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            if items.isEmpty {
                Text("Chưa đổi được loại tệp này.").font(.footnote).foregroundStyle(.secondary)
            } else {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 130), spacing: Theme.Spacing.sm)], alignment: .leading, spacing: Theme.Spacing.sm) {
                    ForEach(items) { item in
                        Button {
                            switch item.effect {
                            case .run(let recipe): jobs.run(recipe, on: files)
                            case .open(let tool): jobs.open(tool, files[0])
                            case .action: break // chỉ có trong vòng chọn
                            }
                        } label: {
                            HStack(spacing: 5) {
                                if let symbol = item.symbol { Image(systemName: symbol) }
                                Text(item.title).lineLimit(1)
                            }
                            .frame(maxWidth: .infinity)
                        }
                    }
                }
            }
        }
    }

    private var recentCard: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.md) {
            Text("Gần đây").font(.headline)
            ForEach(jobs.jobs) { FileJobRow(job: $0, jobs: jobs) }
        }
        .cardBackground()
    }

    // MARK: Công thức

    private var recipeCard: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.md) {
            HStack(spacing: Theme.Spacing.md) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Công thức").font(.headline)
                    Text("Gộp nhiều bước vào một ô. \(FileConvertPreferences.wheelRecipes) công thức đầu hợp với tệp đang kéo đứng đầu vòng chọn.")
                        .font(.footnote).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                Spacer()
                if draft == nil { Button("Thêm…") { draft = FileRecipe(name: "", steps: []) } }
            }
            ForEach(jobs.preferences.recipes) { recipe in
                HStack(spacing: Theme.Spacing.md) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(recipe.name).font(.callout.weight(.medium))
                        Text(recipe.steps.map(\.title).joined(separator: " → ")).font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    if recipe.id != jobs.preferences.recipes.first?.id { Button("Lên đầu") { promote(recipe) } }
                    Button("Sửa") { draft = recipe }
                    Button("Xoá", role: .destructive) { jobs.preferences.recipes.removeAll { $0.id == recipe.id } }
                }
                .controlSize(.small)
            }
            if draft != nil { editor }
            Divider()
            HStack(spacing: Theme.Spacing.xl) {
                number("Ô \"Cạnh … px\" thu ảnh còn", value: $jobs.preferences.edge, range: FileOperation.edges, unit: "px")
                number("Ô \"Dưới … MB\" nén còn", value: $jobs.preferences.megabytes, range: FileOperation.megabytes, unit: "MB")
            }
        }
        .cardBackground()
    }

    private func number(_ title: String, value: Binding<Int>, range: ClosedRange<Int>, unit: String) -> some View {
        HStack(spacing: Theme.Spacing.xs) {
            Text(title).font(.callout)
            TextField(title, value: Binding(get: { value.wrappedValue }, set: { value.wrappedValue = min(max($0, range.lowerBound), range.upperBound) }),
                      format: .number.grouping(.never)).labelsHidden().frame(width: 58).multilineTextAlignment(.trailing)
            Text(unit).font(.callout).foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private var editor: some View {
        let recipe = Binding(get: { draft ?? FileRecipe(name: "", steps: []) }, set: { draft = $0 })
        let next = FileOperation.chainable(after: recipe.wrappedValue.steps, capabilities: capabilities, preferences: jobs.preferences)
        VStack(alignment: .leading, spacing: Theme.Spacing.sm) {
            TextField("Tên, ví dụ: Ảnh blog", text: recipe.name)
            ForEach(Array(recipe.wrappedValue.steps.enumerated()), id: \.element) { index, step in
                HStack {
                    Text("\(index + 1). \(step.title)").font(.callout)
                    Spacer()
                    // Bỏ một bước thì các bước sau có thể không còn nối được, nên bỏ luôn từ đó.
                    Button("Bỏ từ bước này") { draft?.steps.removeSubrange(index...) }.controlSize(.small)
                }
            }
            HStack {
                Menu(recipe.wrappedValue.steps.isEmpty ? "Chọn bước đầu" : "Thêm bước") {
                    ForEach(next, id: \.self) { step in Button(step.title) { draft?.steps.append(step) } }
                }
                .fixedSize().disabled(next.isEmpty)
                Spacer()
                Button("Huỷ") { draft = nil }
                Button("Lưu") { save() }.buttonStyle(.borderedProminent)
                    .disabled(recipe.wrappedValue.steps.isEmpty || recipe.wrappedValue.name.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(Theme.Spacing.md)
        .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    private func save() {
        guard var recipe = draft else { return }
        recipe.name = recipe.name.trimmingCharacters(in: .whitespaces)
        if let index = jobs.preferences.recipes.firstIndex(where: { $0.id == recipe.id }) { jobs.preferences.recipes[index] = recipe }
        else { jobs.preferences.recipes.append(recipe) }
        draft = nil
    }

    private func promote(_ recipe: FileRecipe) {
        jobs.preferences.recipes = [recipe] + jobs.preferences.recipes.filter { $0.id != recipe.id }
    }
}

/// Khung cắt có sẵn của macOS (như QuickTime Player). `finish(nil)`: người dùng bấm Huỷ.
private struct TrimEditor: NSViewRepresentable {
    let url: URL
    let finish: @MainActor (ClosedRange<Double>?) -> Void

    func makeNSView(context: Context) -> AVPlayerView {
        let view = AVPlayerView()
        view.controlsStyle = .inline
        view.player = AVPlayer(url: url)
        context.coordinator.task = Task { [weak view] in
            // Khung cắt chỉ mở được khi tệp đã nạp và khung nhìn đã nằm trong cửa sổ.
            for _ in 0..<100 where view?.canBeginTrimming != true || view?.window == nil {
                do { try await Task.sleep(for: .milliseconds(100)) } catch { return }
            }
            guard let view, view.canBeginTrimming, let item = view.player?.currentItem else { return }
            let accepted = await view.beginTrimming() == .okButton
            guard !Task.isCancelled else { return }
            let start = item.reversePlaybackEndTime, end = item.forwardPlaybackEndTime
            let range = (start.isNumeric ? start.seconds : 0, end.isNumeric ? end.seconds : item.duration.seconds)
            finish(accepted && range.0 < range.1 ? range.0...range.1 : nil)
        }
        return view
    }

    func updateNSView(_ view: AVPlayerView, context: Context) {}

    static func dismantleNSView(_ view: AVPlayerView, coordinator: Coordinator) {
        coordinator.task?.cancel()
        view.player?.pause()
        view.player = nil
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    final class Coordinator { var task: Task<Void, Never>? }
}
