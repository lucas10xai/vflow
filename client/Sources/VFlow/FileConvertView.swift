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

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.lg) {
            PageHeader(title: "Đổi tệp", subtitle: "Đổi định dạng, nén, tách, ghép ngay trên máy; tệp gốc luôn được giữ nguyên")
            wheelCard
            dropCard
            if !jobs.jobs.isEmpty { recentCard }
        }
        .task {
            await jobs.detectCapabilities()
            capabilities = jobs.capabilities
        }
        .fileImporter(isPresented: $choosing, allowedContentTypes: [.item], allowsMultipleSelection: true) { result in
            if case .success(let urls) = result { files = urls }
        }
    }

    private var wheelCard: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.md) {
            HStack(spacing: Theme.Spacing.lg) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Kéo tệp rồi chạm ⇧").font(.headline)
                    Text("Đang kéo tệp ở bất cứ đâu, chạm ⇧ để hiện vòng chọn quanh con trỏ rồi thả vào định dạng muốn đổi. Tệp mới nằm cạnh tệp gốc.")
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
                choices("Đổi sang", WheelChoice.choices(.convert, for: files, capabilities: capabilities))
                choices("Công cụ", WheelChoice.choices(.tools, for: files, capabilities: capabilities))
            } else if !capabilities.hasFFmpeg {
                Text("Muốn thêm MP3, WebP, WebM, MKV, Opus: cài ffmpeg (\"brew install ffmpeg\") rồi mở lại vflow.")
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

    private func choices(_ title: String, _ items: [WheelChoice]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            if items.isEmpty {
                Text("Chưa đổi được loại tệp này.").font(.footnote).foregroundStyle(.secondary)
            } else {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 120), spacing: Theme.Spacing.sm)], alignment: .leading, spacing: Theme.Spacing.sm) {
                    ForEach(items) { item in
                        Button {
                            if case .operation(let operation) = item.effect { jobs.run(operation, on: files) }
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
}
