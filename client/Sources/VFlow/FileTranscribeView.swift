import AppKit
import Observation
import SwiftUI
import UniformTypeIdentifiers
import VFlowCore

@MainActor
@Observable
final class FileTranscribeQueue {
    enum Phase: Equatable {
        case queued, running, done, cancelled, failed(String)

        var label: String {
            switch self {
            case .queued: "Đang chờ"
            case .running: "Đang chép"
            case .done: "Đã chép"
            case .cancelled: "Đã huỷ"
            case .failed: "Lỗi"
            }
        }
    }

    struct Item: Identifiable {
        let id = UUID()
        let url: URL
        var phase = Phase.queued
        var progress: Double?
        var cues: [TranscriptCue] = []
        var name: String { url.lastPathComponent }
    }

    private unowned let app: AppController
    private(set) var items: [Item] = []
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var active: UUID?

    init(app: AppController) { self.app = app }

    @discardableResult
    func enqueue(_ urls: [URL]) -> UUID? {
        let added = urls.filter(\.isFileURL).map { Item(url: $0) }
        items.append(contentsOf: added)
        advance()
        return added.first?.id
    }

    func cancel(_ id: UUID) {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        if active == id { task?.cancel() }
        if items[index].phase == .queued { items[index].phase = .cancelled }
    }

    func retry(_ id: UUID) {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        switch items[index].phase {
        case .failed, .cancelled:
            items[index].phase = .queued
            items[index].cues.removeAll()
            items[index].progress = nil
            advance()
        default: break
        }
    }

    func remove(_ id: UUID) {
        cancel(id)
        items.removeAll { $0.id == id }
    }

    func edit(_ id: UUID, cue: Int, text: String) {
        guard let index = items.firstIndex(where: { $0.id == id }), items[index].phase != .running,
              items[index].cues.indices.contains(cue) else { return }
        items[index].cues[cue].text = text
    }

    private func advance() {
        guard task == nil, let index = items.firstIndex(where: { $0.phase == .queued }) else { return }
        let item = items[index]
        items[index].phase = .running
        active = item.id
        task = Task { [weak self] in
            guard let self else { return }
            let phase: Phase
            do {
                let port = try app.resolvedPort().get()
                let token = try app.readToken().get()
                let session = app.session
                let model = app.selectedModelID
                let lang = app.cachedSettings.sttLanguage
                try await FileTranscribeDecoder.stream(url: item.url) { [weak self] chunk, duration in
                    try Task.checkCancellation()
                    let request = EngineAPI.segmentsRequest(port: port, token: token, audio: chunk.pcm,
                                                            offsetMs: chunk.offsetMs, model: model, lang: lang)
                    let (data, response) = try await session.data(for: request)
                    let parsed = try EngineAPI.parseSegments(status: (response as? HTTPURLResponse)?.statusCode ?? 0, data: data).get()
                    try Task.checkCancellation()
                    let cues = parsed.segments.map { TranscriptCue(startMs: $0.startMs, endMs: $0.endMs, text: $0.text) }
                    await self?.receive(cues, chunk: chunk, duration: duration, id: item.id)
                }
                try Task.checkCancellation()
                phase = .done
            } catch {
                phase = Task.isCancelled ? .cancelled : .failed(FileTranscribeExport.errorText(error))
            }
            if let index = items.firstIndex(where: { $0.id == item.id }) {
                items[index].phase = phase
                if phase == .done { items[index].progress = 1 }
            }
            active = nil
            task = nil
            advance()
        }
    }

    private func receive(_ cues: [TranscriptCue], chunk: FileTranscribeChunk, duration: Int?, id: UUID) {
        guard active == id, let index = items.firstIndex(where: { $0.id == id }) else { return }
        FileTranscribeStitch.append(cues, to: &items[index].cues, chunk: chunk)
        if let duration, duration > 0 { items[index].progress = min(0.99, Double(chunk.endMs) / Double(duration)) }
    }
}

@MainActor
enum FileTranscribeExport {
    static func errorText(_ error: Error) -> String {
        if let client = error as? ClientError { return ErrorText.message(client) }
        return error.localizedDescription
    }

    static func save(_ format: TranscriptFormat, name: String, content: String, failure: @escaping @MainActor (String) -> Void) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = name + "." + format.rawValue
        if let type = UTType(filenameExtension: format.rawValue) { panel.allowedContentTypes = [type] }
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            do { try Data(content.utf8).write(to: url, options: .atomic) }
            catch { failure("Không xuất được \(url.lastPathComponent): \(error.localizedDescription)") }
        }
    }
}

@MainActor
struct FileTranscribeView: View {
    let app: AppController
    @State private var selection: UUID?
    @State private var importing = false
    @State private var dropTarget = false
    @State private var error: String?
    private var queue: FileTranscribeQueue { app.fileTranscriptions }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Tệp âm thanh").font(.title2.bold())
                Spacer()
                Button("Chọn tệp…", systemImage: "plus") { importing = true }
            }
            Text("Kéo tệp âm thanh hoặc video vào đây. Tệp được đọc theo từng khúc và không bị sửa đổi.")
                .foregroundStyle(.secondary)
            if let error { Text(error).foregroundStyle(.red) }
            if queue.items.isEmpty {
                ContentUnavailableView("Chưa có tệp", systemImage: "waveform", description: Text("Thêm tệp để bắt đầu chép lời."))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                HSplitView {
                    List(selection: $selection) {
                        ForEach(queue.items) { item in
                            VStack(alignment: .leading, spacing: 4) {
                                Text(item.name).lineLimit(1).help(item.name)
                                Text(item.phase.label).font(.caption).foregroundStyle(.secondary)
                                if item.phase == .running { ProgressView(value: item.progress) }
                            }
                            .tag(item.id)
                            .contextMenu {
                                Button("Bỏ khỏi hàng đợi") {
                                    queue.remove(item.id)
                                    if selection == item.id { selection = nil }
                                }
                            }
                        }
                    }
                    .frame(minWidth: 155, idealWidth: 210)
                    if let item = queue.items.first(where: { $0.id == selection }) {
                        detail(item).frame(minWidth: 280, maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    } else {
                        ContentUnavailableView("Chọn một tệp", systemImage: "doc.text")
                    }
                }
            }
        }
        .padding(16)
        .background(dropTarget ? Color.accentColor.opacity(0.10) : .clear)
        .dropDestination(for: URL.self) { urls, _ in add(urls) } isTargeted: { dropTarget = $0 }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.audio, .movie, .video], allowsMultipleSelection: true) { result in
            switch result {
            case .success(let urls): _ = add(urls)
            case .failure(let failure): error = "Không chọn được tệp: \(failure.localizedDescription)"
            }
        }
    }

    private func add(_ urls: [URL]) -> Bool {
        guard let id = queue.enqueue(urls) else { return false }
        error = nil
        selection = id
        return true
    }

    private func detail(_ item: FileTranscribeQueue.Item) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(item.name).font(.headline).lineLimit(1).help(item.name)
                Spacer()
                switch item.phase {
                case .queued, .running: Button("Huỷ") { queue.cancel(item.id) }
                case .failed, .cancelled: Button("Thử lại") { queue.retry(item.id) }
                case .done: EmptyView()
                }
                if item.phase != .running, !item.cues.isEmpty {
                    Menu("Xuất") {
                        ForEach(TranscriptFormat.allCases, id: \.self) { format in
                            Button(format.title) {
                                let name = item.url.deletingPathExtension().lastPathComponent
                                FileTranscribeExport.save(format, name: name, content: format.render(item.cues, title: name)) { error = $0 }
                            }
                        }
                    }
                }
            }
            if case .failed(let reason) = item.phase { Text("\(item.name): \(reason)").foregroundStyle(.red) }
            if item.phase == .done, item.cues.isEmpty { Text("Không nhận ra lời nói trong tệp.").foregroundStyle(.secondary) }
            List(item.cues.indices, id: \.self) { index in
                let cue = item.cues[index]
                VStack(alignment: .leading, spacing: 4) {
                    Text(TranscriptFormat.timestamp(cue.startMs)).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    if item.phase == .running {
                        Text(cue.text).textSelection(.enabled)
                    } else {
                        TextField("Lời chép", text: Binding(get: { queue.items.first(where: { $0.id == item.id })?.cues[safe: index]?.text ?? "" },
                                                          set: { queue.edit(item.id, cue: index, text: $0) }), axis: .vertical)
                    }
                }
            }
        }
        .padding(.leading, 8)
    }
}

private extension Array {
    subscript(safe index: Index) -> Element? { indices.contains(index) ? self[index] : nil }
}
