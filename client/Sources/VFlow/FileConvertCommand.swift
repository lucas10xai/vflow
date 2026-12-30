import Foundation
import VFlowCore

/// `VFlow --convert [--list] [--do <bước>]… -- <tệp…>`: đổi tệp không cần giao diện, in JSON ra stdout.
/// `vflow convert` và công cụ MCP `convert_files` gọi vào đây.
@MainActor
enum FileConvertCommand {
    static let flag = "--convert"

    private struct Row: Encodable {
        var sources: [String]
        var output: String?
        var error: String?
    }
    private struct Report: Encodable { var results: [Row] }
    private struct Offer: Encodable {
        struct Step: Encodable { var step: String, title: String }
        var steps: [Step]
        var recipes: [Step]
    }

    /// Mã thoát: 0 mọi tệp xong, 1 có tệp hỏng, 2 sai cú pháp.
    static func run(_ arguments: [String], app: AppController) async -> Int32 {
        var names: [String] = [], paths: [String] = [], list = false, rest = arguments[...]
        while let argument = rest.popFirst() {
            switch argument {
            case "--list": list = true
            case "--do":
                guard let name = rest.popFirst() else { return usage("--do cần một bước.") }
                names.append(name)
            case "--": paths += rest; rest = []
            default: return usage("Tham số lạ: \(argument)")
            }
        }
        let urls = paths.map { URL(fileURLWithPath: $0) }
        guard !urls.isEmpty else { return usage("Chưa có tệp nào.") }
        if let missing = urls.first(where: { !FileManager.default.fileExists(atPath: $0.path) }) { return usage("Không thấy tệp \(missing.path).") }
        await app.prepareForCommandLine()
        let jobs = app.fileJobs
        if list {
            let tools = FileTool.available(for: urls, capabilities: jobs.capabilities).compactMap { $0.operation(jobs.preferences) }
            let targets = ConvertTarget.available(for: urls, capabilities: jobs.capabilities).map(FileOperation.convert)
            return show(Offer(steps: (targets + tools).map { .init(step: $0.spec, title: $0.title) },
                              recipes: jobs.preferences.recipes.filter { $0.accepts(urls, capabilities: jobs.capabilities) }.map { .init(step: "recipe:\($0.name)", title: $0.name) }))
        }
        var steps: [FileOperation] = []
        for name in names {
            if name.hasPrefix("recipe:"), let recipe = jobs.preferences.recipes.first(where: { $0.name == name.dropFirst(7) }) { steps += recipe.steps }
            else if let step = FileOperation(spec: name) { steps.append(step) }
            else { return usage("Bước lạ: \(name). Dùng --list để xem các bước hợp với tệp.") }
        }
        guard !steps.isEmpty else { return usage("Chưa có bước nào.") }
        for batch in FileConverter.batches(steps, urls) where !FileRecipe(name: "", steps: steps).accepts(batch, capabilities: jobs.capabilities) {
            return usage("Không làm được các bước này với \(batch[0].lastPathComponent). Dùng --list để xem các bước hợp với tệp.")
        }
        let rows = await jobs.convert(steps, urls).map { sources, result in
            switch result {
            case .success(let url): Row(sources: sources.map(\.path), output: url.path)
            case .failure(let error): Row(sources: sources.map(\.path), error: FileTranscribeExport.errorText(error))
            }
        }
        let code = show(Report(results: rows))
        return rows.contains { $0.error != nil } ? 1 : code
    }

    private static func show(_ value: some Encodable) -> Int32 {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.withoutEscapingSlashes, .sortedKeys]
        guard let data = try? encoder.encode(value) else { return 1 }
        FileHandle.standardOutput.write(data + Data("\n".utf8))
        return 0
    }

    private static func usage(_ problem: String) -> Int32 {
        FileHandle.standardError.write(Data((problem + "\n").utf8))
        return 2
    }
}
