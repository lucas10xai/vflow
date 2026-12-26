import AppKit
import CryptoKit
import SwiftUI
import UniformTypeIdentifiers
import VFlowCore

@MainActor
final class UpdateChecker: ObservableObject {
    struct Release: Decodable, Sendable {
        struct Asset: Decodable, Sendable {
            let name: String
            let size: Int64
            let browserDownloadUrl: URL
        }

        let tagName: String
        let body: String?
        let htmlUrl: URL
        let assets: [Asset]

        var downloads: (zip: Asset, checksum: Asset)? {
            let prefix = "/lucas10xai/vflow/releases/download/"
            guard let zip = assets.first(where: {
                $0.name.hasPrefix("vflow-") && $0.name.hasSuffix("-macos-arm64.zip") && Self.isProjectURL($0.browserDownloadUrl, pathPrefix: prefix)
            }), let checksum = assets.first(where: {
                $0.name == zip.name + ".sha256" && (65...4096).contains($0.size) && Self.isProjectURL($0.browserDownloadUrl, pathPrefix: prefix)
            }) else { return nil }
            return (zip, checksum)
        }

        static func isProjectURL(_ url: URL, pathPrefix: String) -> Bool {
            url.scheme == "https" && url.host == "github.com" && url.path.hasPrefix(pathPrefix)
                && url.user == nil && url.password == nil && url.port == nil
        }
    }

    private enum UpdateError: LocalizedError {
        case http(Int), invalidRelease, invalidChecksum, downloadMismatch, fileExists
        var errorDescription: String? {
            switch self {
            case .http(let status): "GitHub trả HTTP \(status)."
            case .invalidRelease: "Không đọc được thông tin phiên bản từ GitHub."
            case .invalidChecksum: "Tệp .sha256 không chứa mã hợp lệ cho đúng gói ZIP."
            case .downloadMismatch: "Gói ZIP không khớp SHA-256 hoặc dung lượng đã công bố. Chưa lưu gói tải về."
            case .fileExists: "Một tệp trùng tên đã xuất hiện. Hãy chọn vị trí lưu khác."
            }
        }
    }

    private static let api = URL(string: "https://api.github.com/repos/lucas10xai/vflow/releases/latest")!
    private static let lastCheckKey = "updateCheckLastAttempt"
    private unowned let app: AppController
    private lazy var session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 30
        config.timeoutIntervalForResource = 1800
        return URLSession(configuration: config)
    }()

    @Published private(set) var available: Release?
    @Published private(set) var status: String?
    @Published private(set) var error: String?
    @Published private(set) var checking = false
    @Published private(set) var downloading = false
    private var downloadTask: Task<Void, Never>?

    init(app: AppController) { self.app = app }

    func checkIfDue() {
        guard app.defaults.bool(forKey: "autoUpdateCheck") else { return }
        if let last = app.defaults.object(forKey: Self.lastCheckKey) as? Date, Date().timeIntervalSince(last) < 24 * 60 * 60 { return }
        checkNow()
    }

    func checkNow() {
        guard !checking, !downloading else { return }
        checking = true; status = nil; error = nil
        app.defaults.set(Date(), forKey: Self.lastCheckKey)
        Task { await lookup() }
    }

    private func lookup() async {
        defer { checking = false }
        do {
            var request = URLRequest(url: Self.api)
            request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
            let (data, response) = try await session.data(for: request)
            let http = try Self.okResponse(response)
            if http.statusCode == 404 {
                available = nil
                status = "Chưa tìm thấy bản phát hành ổn định trên GitHub."
                return
            }
            guard http.statusCode == 200 else { throw UpdateError.http(http.statusCode) }
            let decoder = JSONDecoder()
            decoder.keyDecodingStrategy = .convertFromSnakeCase
            guard let release = try? decoder.decode(Release.self, from: data),
                  Release.isProjectURL(release.htmlUrl, pathPrefix: "/lucas10xai/vflow/releases/tag/"),
                  let latest = UpdateVersion(release.tagName), let current = UpdateVersion(AppVersion.current)
            else { throw UpdateError.invalidRelease }
            available = latest > current ? release : nil
            if available == nil { status = "Bạn đang dùng phiên bản mới nhất hoặc mới hơn bản ổn định." }
        } catch {
            self.error = "Không kiểm tra được bản cập nhật: \(error.localizedDescription)"
        }
    }

    func download() {
        guard !downloading, !checking, let downloads = available?.downloads else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.zip]
        panel.nameFieldStringValue = downloads.zip.name
        guard panel.runModal() == .OK, let destination = panel.url else { return }
        let replaceConfirmed = FileManager.default.fileExists(atPath: destination.path)
        downloading = true; error = nil; status = nil
        downloadTask = Task {
            defer { downloading = false; downloadTask = nil }
            do {
                let (checksum, checksumResponse) = try await session.data(from: downloads.checksum.browserDownloadUrl)
                try Self.checkAssetResponse(checksumResponse)
                guard checksum.count <= 4096, let expected = UpdateChecksum.parse(checksum, filename: downloads.zip.name) else {
                    throw UpdateError.invalidChecksum
                }
                let (temp, response) = try await session.download(from: downloads.zip.browserDownloadUrl)
                defer { try? FileManager.default.removeItem(at: temp) }
                try Self.checkAssetResponse(response)
                let verification = Task.detached(priority: .utility) {
                    try Self.verifyZip(temp, size: downloads.zip.size, expected: expected)
                }
                try await withTaskCancellationHandler { try await verification.value } onCancel: { verification.cancel() }
                try Task.checkCancellation()
                if replaceConfirmed {
                    _ = try FileManager.default.replaceItemAt(destination, withItemAt: temp)
                } else {
                    guard !FileManager.default.fileExists(atPath: destination.path) else { throw UpdateError.fileExists }
                    try FileManager.default.moveItem(at: temp, to: destination)
                }
                status = "Đã lưu ZIP và kiểm tra SHA-256. Chưa cài đặt hay thay thế ứng dụng."
            } catch {
                if Task.isCancelled { status = "Đã huỷ tải." }
                else { self.error = "Không tải được bản cập nhật: \(error.localizedDescription)" }
            }
        }
    }

    func cancelDownload() { downloadTask?.cancel() }

    private nonisolated static func verifyZip(_ url: URL, size: Int64, expected: String) throws {
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        var digest = SHA256()
        var bytes: Int64 = 0
        while let data = try file.read(upToCount: 1_048_576), !data.isEmpty {
            try Task.checkCancellation()
            bytes += Int64(data.count)
            guard bytes <= size else { throw UpdateError.downloadMismatch }
            digest.update(data: data)
        }
        guard bytes == size, digest.finalize().map({ String(format: "%02x", $0) }).joined() == expected else {
            throw UpdateError.downloadMismatch
        }
    }

    private static func okResponse(_ response: URLResponse) throws -> HTTPURLResponse {
        guard let http = response as? HTTPURLResponse else { throw UpdateError.http(0) }
        return http
    }

    private static func checkAssetResponse(_ response: URLResponse) throws {
        let http = try okResponse(response)
        guard http.statusCode == 200 else { throw UpdateError.http(http.statusCode) }
        guard let url = http.url, url.scheme == "https", let host = url.host,
              ["github.com", "release-assets.githubusercontent.com", "objects.githubusercontent.com"].contains(host)
        else { throw UpdateError.invalidRelease }
    }
}

struct UpdateSettingsSection: View {
    @ObservedObject var checker: UpdateChecker
    @AppStorage("autoUpdateCheck") private var autoCheck = false
    @State private var showNotes = false

    var body: some View {
        Section("Cập nhật vflow") {
            Toggle("Tự kiểm tra cập nhật", isOn: $autoCheck)
                .onChange(of: autoCheck) { _, enabled in if enabled { checker.checkIfDue() } }
            Text("Khi bật, vflow hỏi GitHub Releases tối đa mỗi ngày một lần khi mở ứng dụng. Tắt mặc định.")
                .font(.footnote).foregroundStyle(.secondary)
            Button("Kiểm tra ngay") { checker.checkNow() }.disabled(checker.checking || checker.downloading)
            if checker.checking { ProgressView("Đang kiểm tra…").controlSize(.small) }
            if let release = checker.available {
                LabeledContent("Bản mới", value: release.tagName)
                Button("Đọc ghi chú phát hành…") { showNotes = true }
                Link("Mở trang tải trên GitHub", destination: release.htmlUrl)
                if release.downloads != nil {
                    Button("Tải ZIP và xác minh SHA-256…") { checker.download() }.disabled(checker.downloading || checker.checking)
                } else {
                    Text("Bản này chưa có gói macOS arm64 kèm tệp .sha256 phù hợp.").font(.footnote).foregroundStyle(.secondary)
                }
                Text("Không tự thay app. SHA-256 chỉ kiểm tra tính toàn vẹn của tệp. Bản chưa ký công chứng có thể cần cấp lại quyền Trợ năng và Theo dõi đầu vào khi cài thủ công.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            if checker.downloading {
                ProgressView("Đang tải hoặc xác minh…").controlSize(.small)
                Button("Huỷ tải") { checker.cancelDownload() }
            }
            if let status = checker.status { Text(status).font(.footnote).foregroundStyle(.secondary) }
            if let error = checker.error { Text(error).font(.footnote).foregroundStyle(Color.red) }
        }
        .sheet(isPresented: $showNotes) {
            VStack(alignment: .leading, spacing: Theme.Spacing.md) {
                Text("Ghi chú phát hành \(checker.available?.tagName ?? "")").font(.headline)
                ScrollView {
                    Text(verbatim: checker.available?.body ?? "Không có ghi chú phát hành.")
                        .frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled)
                }
                Button("Đóng") { showNotes = false }.keyboardShortcut(.cancelAction)
            }
            .padding(Theme.Spacing.lg).frame(width: 560, height: 400)
        }
    }
}
