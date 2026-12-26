import AppKit
import SwiftUI
import UniformTypeIdentifiers
import VFlowCore

struct ImportLibrarySection: View {
    let controller: AppController
    @State private var showSheet = false

    var body: some View {
        Section("Chuyển từ ứng dụng khác") {
            Button("Nhập từ điển hoặc snippets…") { showSheet = true }
            Text("Từ Wispr Flow, Superwhisper hoặc CSV/JSON. Xem trước và chỉ thêm mục mới; không nhập cài đặt, lịch sử hay âm thanh.")
                .font(.footnote).foregroundStyle(.secondary)
        }
        .sheet(isPresented: $showSheet) { ImportLibrarySheet(controller: controller) }
    }
}

private struct ImportLibrarySheet: View {
    let controller: AppController
    @Environment(\.dismiss) private var dismiss
    @State private var source: LibraryImportSource = .generic
    @State private var file: String?
    @State private var parsed: LibraryImport?
    @State private var preview: LibraryImport?
    @State private var busy = false
    @State private var error: String?
    @State private var notice: String?

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.md) {
            Text("Nhập từ điển và snippets").font(.headline)
            Picker("Nguồn tệp", selection: $source) {
                ForEach(LibraryImportSource.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            .onChange(of: source) { _, _ in reset() }
            .disabled(busy)
            guidance.font(.footnote).foregroundStyle(.secondary)
            HStack {
                Button("Chọn tệp CSV hoặc JSON…") { choose() }.disabled(busy)
                if let file { Text(file).lineLimit(1) }
            }
            if let preview {
                Text("Sẽ thêm \(preview.dictionary.count) mục từ điển và \(preview.snippets.count) snippets. Bỏ \(preview.skippedDuplicates) mục trùng và \(preview.skippedInvalid) mục không hợp lệ/vượt giới hạn.")
                    .font(.callout)
                List {
                    if !preview.dictionary.isEmpty {
                        Section("Từ điển") {
                            ForEach(preview.dictionary, id: \.term) { entry in
                                LabeledContent(entry.term, value: entry.spoken.joined(separator: ", "))
                            }
                        }
                    }
                    if !preview.snippets.isEmpty {
                        Section("Snippets") {
                            ForEach(preview.snippets, id: \.trigger) { entry in
                                LabeledContent(entry.trigger) { Text(entry.text).lineLimit(3) }
                            }
                        }
                    }
                }
                .frame(minHeight: 180)
            }
            if let error { Text(error).foregroundStyle(Color.red).font(.footnote) }
            if let notice { Text(notice).foregroundStyle(.secondary).font(.footnote) }
            HStack {
                Button("Đóng", role: .cancel) { dismiss() }.disabled(busy)
                Spacer()
                if busy { ProgressView().controlSize(.small) }
                if let preview, !preview.isEmpty {
                    Button("Chỉ thêm mục mới") { Task { await save() } }
                        .buttonStyle(.borderedProminent).disabled(busy)
                }
            }
        }
        .padding(Theme.Spacing.lg)
        .frame(width: 580)
        .interactiveDismissDisabled(busy)
    }

    @ViewBuilder private var guidance: some View {
        switch source {
        case .wisprFlow:
            Text("Theo định dạng nhập công khai của Wispr Flow: CSV không tiêu đề (một cột từ, hoặc cách đọc,từ thay thế); JSON snippets là danh sách {name,text}. Không đọc dữ liệu ứng dụng trực tiếp.")
        case .superwhisper:
            Text("CSV với tiêu đề word,replacement,pronunciation; hoặc chọn settings.json có vocabulary và replacements. Chỉ nhập hai nhóm đó. Định dạng khác hãy chuyển sang CSV/JSON chung.")
        case .generic:
            Text("CSV: dùng tiêu đề “term”, “spoken,term” hoặc “trigger,text”; cũng nhận danh sách từ một cột không tiêu đề. JSON: {dictionary:[{term,spoken}], snippets:[{trigger,text}]}; spoken là danh sách cách đọc.")
        }
    }

    private func reset() { file = nil; parsed = nil; preview = nil; error = nil; notice = nil }

    private func choose() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.commaSeparatedText, .json]
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        reset()
        file = url.lastPathComponent
        let selectedSource = source
        busy = true
        Task {
            defer { busy = false }
            do {
                let raw = try await Task.detached(priority: .userInitiated) {
                    let access = url.startAccessingSecurityScopedResource()
                    defer { if access { url.stopAccessingSecurityScopedResource() } }
                    let input = try FileHandle(forReadingFrom: url)
                    defer { try? input.close() }
                    let contents = try input.read(upToCount: LibraryImport.fileLimit + 1) ?? Data()
                    return try LibraryImport.parse(contents, fileExtension: url.pathExtension, source: selectedSource)
                }.value
                parsed = raw
                preview = try await additions(raw)
            } catch { show(error) }
        }
    }

    private func additions(_ raw: LibraryImport) async throws -> LibraryImport {
        async let dictionary = controller.fetchDictionary()
        async let snippets = controller.fetchSnippets()
        return try await raw.additions(dictionary: dictionary.get(), snippets: snippets.get())
    }

    private func save() async {
        guard let parsed, let preview, !preview.isEmpty, !busy else { return }
        busy = true; error = nil; notice = nil
        defer { busy = false }
        do {
            let latest = try await additions(parsed)
            guard latest == preview else {
                self.preview = latest
                notice = "Thư viện vừa thay đổi. Hãy xem lại danh sách trước khi nhập."
                return
            }
            let data = try latest.mergePackage()
            let applied = try await controller.sendImport(mode: .merge, data: data).get()
            notice = "Đã thêm \(applied.dictionary) mục từ điển và \(applied.snippets) snippets. Không ghi đè mục hiện có."
            self.preview = nil
            self.parsed = nil
        } catch { show(error) }
    }

    private func show(_ error: any Error) {
        self.error = (error as? ClientError).map(ErrorText.message) ?? error.localizedDescription
    }
}
