import Foundation

/// Nhóm tệp theo phần mở rộng, quyết định vòng chọn hiện những gì.
public enum FileKind: String, Sendable, CaseIterable {
    case image, video, audio, pdf, document, subtitle, archive, other

    private static let extensions: [FileKind: Set<String>] = [
        .image: ["jpg", "jpeg", "png", "heic", "heif", "tif", "tiff", "gif", "bmp", "webp", "avif", "svg", "ico", "icns", "psd", "tga", "jp2",
                 "dng", "cr2", "cr3", "nef", "arw", "raf", "orf", "rw2"],
        .video: ["mp4", "mov", "m4v", "mkv", "webm", "avi", "wmv", "mpg", "mpeg", "flv", "3gp"],
        .audio: ["mp3", "m4a", "m4b", "wav", "aif", "aiff", "flac", "aac", "caf", "ogg", "oga", "opus", "wma"],
        .pdf: ["pdf"],
        .document: ["docx", "doc", "rtf", "rtfd", "odt", "html", "htm", "txt", "md", "markdown"],
        .subtitle: ["srt", "vtt"],
        .archive: ["zip", "tar", "gz", "tgz", "bz2", "xz", "7z", "rar"],
    ]

    public static func of(_ url: URL) -> FileKind {
        let ext = url.pathExtension.lowercased()
        return extensions.first { $0.value.contains(ext) }?.key ?? .other
    }

    /// Các định dạng âm thanh/video macOS không tự đọc được, cần ffmpeg.
    static let foreignMedia: Set<String> = ["mkv", "webm", "avi", "wmv", "flv", "ogg", "oga", "opus", "wma"]
    public static func needsFFmpeg(_ url: URL) -> Bool { foreignMedia.contains(url.pathExtension.lowercased()) }
}

/// Những gì máy này làm được thêm ngoài phần macOS có sẵn ở mọi máy.
public struct ConversionCapabilities: Equatable, Sendable {
    /// Bộ mã hoá của ffmpeg người dùng tự cài; rỗng khi không có ffmpeg.
    public var encoders: Set<String>
    public var writesAVIF: Bool
    public var writesWebP: Bool
    /// Có bộ dịch dùng được (đám mây đang bật, hoặc model trong máy đã tải).
    public var translates: Bool

    public init(encoders: Set<String> = [], writesAVIF: Bool = false, writesWebP: Bool = false, translates: Bool = false) {
        self.encoders = encoders
        self.writesAVIF = writesAVIF
        self.writesWebP = writesWebP
        self.translates = translates
    }

    public var hasFFmpeg: Bool { !encoders.isEmpty }

    /// Đọc bảng của `ffmpeg -encoders`: mỗi dòng là cờ sáu ký tự, tên, mô tả.
    public static func parseEncoders(_ output: String) -> Set<String> {
        Set(output.split(separator: "\n").compactMap { line in
            let columns = line.split(separator: " ", maxSplits: 2, omittingEmptySubsequences: true)
            guard columns.count >= 2, columns[0].count == 6, let kind = columns[0].first, "VAS".contains(kind), columns[1] != "=" else { return nil }
            return String(columns[1])
        })
    }
}

public enum ConvertTarget: String, Sendable, CaseIterable {
    case jpg, png, heic, webp, avif, tiff, gif, bmp, pdf
    case mp4, mov, webm, mkv
    case mp3, m4a, wav, flac, aiff, opus
    case docx, rtf, odt, html, txt, srt, vtt
    case zip, targz = "tar.gz"

    public var title: String { self == .html ? "HTML" : self == .targz ? "TAR.GZ" : rawValue.uppercased() }

    /// Các phần mở rộng khác của cùng định dạng.
    fileprivate var aliases: Set<String> {
        switch self {
        case .jpg: ["jpg", "jpeg"]
        case .heic: ["heic", "heif"]
        case .tiff: ["tif", "tiff"]
        case .aiff: ["aif", "aiff"]
        case .html: ["html", "htm"]
        case .targz: ["tgz"]
        default: [rawValue]
        }
    }

    public func matches(_ url: URL) -> Bool {
        aliases.contains(url.pathExtension.lowercased()) || self == .targz && url.lastPathComponent.lowercased().hasSuffix(".tar.gz")
    }

    fileprivate func isAvailable(_ capabilities: ConversionCapabilities) -> Bool {
        switch self {
        case .webp: capabilities.writesWebP
        case .avif: capabilities.writesAVIF
        case .mp3: capabilities.encoders.contains("libmp3lame")
        case .opus: capabilities.encoders.contains("libopus")
        case .webm: capabilities.encoders.isSuperset(of: ["libvpx-vp9", "libopus"])
        case .mkv: capabilities.hasFFmpeg
        default: true
        }
    }

    private static func all(for kind: FileKind) -> [ConvertTarget] {
        switch kind {
        case .image: [.jpg, .png, .heic, .webp, .avif, .tiff, .gif, .bmp, .pdf]
        case .video: [.mp4, .mov, .gif, .mp3, .m4a, .wav, .webm, .mkv, .srt, .txt]
        case .audio: [.mp3, .m4a, .wav, .flac, .aiff, .opus, .srt, .txt]
        case .pdf: [.jpg, .png, .txt, .docx]
        case .document: [.pdf, .docx, .rtf, .odt, .html, .txt]
        case .subtitle: [.srt, .vtt, .txt]
        case .archive: [.zip, .targz]
        case .other: [.zip]
        }
    }

    /// Định dạng ghi được từ mọi tệp trong lượt, kể cả định dạng chúng đang có.
    static func producible(from urls: [URL], capabilities: ConversionCapabilities) -> [ConvertTarget] {
        guard let first = urls.first else { return [] }
        if !capabilities.hasFFmpeg, urls.contains(where: FileKind.needsFFmpeg) { return [] }
        let kinds = Set(urls.map(FileKind.of))
        return all(for: FileKind.of(first)).filter { target in
            target.isAvailable(capabilities) && kinds.allSatisfy { all(for: $0).contains(target) }
        }
    }

    /// Định dạng đáng mời cho lượt kéo; tệp khác loại không có điểm chung thì còn cách gói lại.
    public static func available(for urls: [URL], capabilities: ConversionCapabilities) -> [ConvertTarget] {
        let common = producible(from: urls, capabilities: capabilities).filter { !urls.allSatisfy($0.matches) }
        let foreign = !capabilities.hasFFmpeg && urls.contains(where: FileKind.needsFFmpeg)
        return common.isEmpty && !foreign && Set(urls.map(FileKind.of)).count > 1 ? [.zip] : common
    }
}

public enum FileTool: String, Sendable, CaseIterable {
    case edit, compress, limit, fit, rotate, removeBackground, stripMetadata, readText, readCode, mergePDF, splitPDF
    case trim, subtitle, subtitleEnglish, subtitleChinese, vertical, mute, snapshot, normalize, join, unzip, zip

    public var title: String {
        switch self {
        case .edit: "Sửa ảnh"
        case .compress: "Nén"
        case .limit: "Nén theo cỡ"
        case .fit: "Thu nhỏ"
        case .rotate: "Xoay phải"
        case .removeBackground: "Xoá nền"
        case .stripMetadata: "Xoá thông tin ẩn"
        case .readText: "Lấy chữ"
        case .readCode: "Đọc mã QR"
        case .mergePDF: "Ghép PDF"
        case .splitPDF: "Tách trang"
        case .trim: "Cắt đoạn"
        case .subtitle: "Gắn phụ đề"
        case .subtitleEnglish: "Phụ đề Anh"
        case .subtitleChinese: "Phụ đề Trung"
        case .vertical: "Khung dọc 9:16"
        case .mute: "Bỏ tiếng"
        case .snapshot: "Lấy ảnh"
        case .normalize: "Cân âm lượng"
        case .join: "Nối lại"
        case .unzip: "Giải nén"
        case .zip: "Gói ZIP"
        }
    }

    public var symbol: String {
        switch self {
        case .edit: "pencil.and.outline"
        case .compress: "arrow.down.right.and.arrow.up.left"
        case .limit: "gauge.with.dots.needle.33percent"
        case .fit: "arrow.down.forward.square"
        case .rotate: "rotate.right"
        case .removeBackground: "person.and.background.dotted"
        case .stripMetadata: "eye.slash"
        case .readText: "text.viewfinder"
        case .readCode: "qrcode"
        case .mergePDF: "doc.on.doc"
        case .splitPDF: "square.split.1x2"
        case .trim: "scissors"
        case .subtitle, .subtitleEnglish, .subtitleChinese: "captions.bubble"
        case .vertical: "crop"
        case .mute: "speaker.slash"
        case .snapshot: "photo"
        case .normalize: "waveform"
        case .join: "link"
        case .unzip: "shippingbox"
        case .zip: "archivebox"
        }
    }

    private static func all(for kind: FileKind) -> [FileTool] {
        switch kind {
        case .image: [.edit, .compress, .limit, .fit, .rotate, .removeBackground, .stripMetadata, .readText, .readCode, .mergePDF, .zip]
        case .video: [.trim, .subtitle, .subtitleEnglish, .subtitleChinese, .vertical, .compress, .limit, .mute, .snapshot, .join, .zip]
        case .audio: [.trim, .compress, .limit, .normalize, .join, .zip]
        case .pdf: [.compress, .rotate, .splitPDF, .mergePDF, .zip]
        case .archive: [.unzip]
        case .document, .subtitle, .other: [.zip]
        }
    }

    public static func available(for urls: [URL], capabilities: ConversionCapabilities) -> [FileTool] {
        guard let first = urls.first else { return [] }
        let kinds = Set(urls.map(FileKind.of))
        let foreign = urls.contains(where: FileKind.needsFFmpeg)
        // Một video kèm một tệp phụ đề: gắn đúng phụ đề đó vào hình.
        if urls.count == 2, kinds == [.video, .subtitle] {
            return (capabilities.translates ? [.subtitle, .subtitleEnglish, .subtitleChinese] : [.subtitle]).filter { _ in !foreign || capabilities.hasFFmpeg } + [.zip]
        }
        let common = all(for: FileKind.of(first)).filter { tool in
            guard kinds.allSatisfy({ all(for: $0).contains(tool) }) else { return false }
            switch tool {
            case .mergePDF: return urls.count > 1
            case .join: return urls.count > 1 && !foreign
            case .normalize: return capabilities.hasFFmpeg
            case .mute, .snapshot: return !foreign
            case .edit: return urls.count == 1
            case .trim: return urls.count == 1 && !foreign
            case .subtitleEnglish, .subtitleChinese: return capabilities.translates && (!foreign || capabilities.hasFFmpeg)
            case .compress, .limit, .subtitle, .vertical: return !foreign || capabilities.hasFFmpeg
            default: return true
            }
        }
        return common.isEmpty ? [.zip] : common
    }

    /// Việc chạy thẳng được; `nil` khi phải mở màn hình cho người dùng làm tiếp.
    public func operation(_ preferences: FileConvertPreferences) -> FileOperation? {
        switch self {
        case .edit, .trim: nil
        case .fit: .fit(edge: preferences.edge)
        case .limit: .limit(megabytes: preferences.megabytes)
        default: .tool(self)
        }
    }
}

public enum FileAction: String, Sendable, CaseIterable {
    case airDrop, shelf, copy, copyPath, copyTo, moveTo, terminal

    public var title: String {
        switch self {
        case .airDrop: "AirDrop"
        case .shelf: "Để tạm"
        case .copy: "Chép tệp"
        case .copyPath: "Chép đường dẫn"
        case .copyTo: "Chép tới…"
        case .moveTo: "Chuyển tới…"
        case .terminal: "Terminal"
        }
    }

    public var symbol: String {
        switch self {
        case .airDrop: "dot.radiowaves.left.and.right"
        case .shelf: "tray.and.arrow.down"
        case .copy: "doc.on.doc"
        case .copyPath: "link"
        case .copyTo: "plus.rectangle.on.folder"
        case .moveTo: "folder"
        case .terminal: "terminal"
        }
    }
}

/// Một bước xử lý. Viết được thành chữ ("to:webp", "edge:1600") để lưu trong công thức và gọi từ dòng lệnh.
public enum FileOperation: Hashable, Sendable, Codable {
    case convert(ConvertTarget), tool(FileTool)
    /// Thu ảnh cho cạnh dài không quá `edge` điểm ảnh.
    case fit(edge: Int)
    case limit(megabytes: Int)
    /// Giữ đoạn từ `start` tới `end`, tính bằng giây.
    case trim(start: Double, end: Double)

    public static let edges = 16...16_000
    public static let megabytes = 1...4_000

    public var title: String {
        switch self {
        case .convert(let target): "Đổi sang \(target.title)"
        case .tool(let tool): tool.title
        case .fit(let edge): "Cạnh \(edge) px"
        case .limit(let megabytes): "Dưới \(megabytes) MB"
        case .trim: FileTool.trim.title
        }
    }

    public var spec: String {
        switch self {
        case .convert(let target): "to:\(target.rawValue)"
        case .tool(let tool): "tool:\(tool.rawValue)"
        case .fit(let edge): "edge:\(edge)"
        case .limit(let megabytes): "mb:\(megabytes)"
        case .trim(let start, let end): "trim:\(start)-\(end)"
        }
    }

    public init?(spec: String) {
        let parts = spec.split(separator: ":", maxSplits: 1).map(String.init)
        guard parts.count == 2 else { return nil }
        switch parts[0] {
        case "to":
            let name = parts[1].lowercased()
            guard let target = ConvertTarget(rawValue: name) ?? ConvertTarget.allCases.first(where: { $0.aliases.contains(name) }) else { return nil }
            self = .convert(target)
        case "tool":
            guard let tool = FileTool(rawValue: parts[1]), tool.operation(.init()) == .tool(tool) else { return nil }
            self = .tool(tool)
        case "edge":
            guard let edge = Int(parts[1]), Self.edges.contains(edge) else { return nil }
            self = .fit(edge: edge)
        case "mb":
            guard let megabytes = Int(parts[1]), Self.megabytes.contains(megabytes) else { return nil }
            self = .limit(megabytes: megabytes)
        case "trim":
            let ends = parts[1].split(separator: "-", omittingEmptySubsequences: false).map { Double($0) }
            guard ends.count == 2, let start = ends[0], let end = ends[1], start.isFinite, end.isFinite, start < end else { return nil }
            self = .trim(start: start, end: end)
        default: return nil
        }
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer(), text = try container.decode(String.self)
        guard let operation = Self(spec: text) else { throw DecodingError.dataCorruptedError(in: container, debugDescription: "bước lạ: \(text)") }
        self = operation
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(spec)
    }

    func accepts(_ urls: [URL], capabilities: ConversionCapabilities) -> Bool {
        switch self {
        case .convert(let target): ConvertTarget.producible(from: urls, capabilities: capabilities).contains(target)
        case .tool(let tool): FileTool.available(for: urls, capabilities: capabilities).contains(tool)
        case .fit: FileTool.available(for: urls, capabilities: capabilities).contains(.fit)
        case .limit: FileTool.available(for: urls, capabilities: capabilities).contains(.limit)
        case .trim: FileTool.available(for: urls, capabilities: capabilities).contains(.trim)
        }
    }

    /// Loại tệp sẽ ra, đủ để biết bước kế tiếp có làm được không.
    fileprivate func predicted(_ url: URL) -> URL {
        func to(_ ext: String) -> URL { url.deletingPathExtension().appendingPathExtension(ext) }
        let kind = FileKind.of(url)
        switch self {
        case .convert(let target): return to(target.rawValue)
        case .tool(.readText), .tool(.readCode): return to("txt")
        case .tool(.mergePDF): return to("pdf")
        case .tool(.removeBackground), .tool(.snapshot): return to("png")
        case .tool(.zip): return to("zip")
        case .tool(.splitPDF), .tool(.unzip): return url.deletingPathExtension()
        default: return kind == .video ? to("mp4") : kind == .audio ? to("m4a") : url
        }
    }

    /// Những bước đưa được vào công thức: mỗi tệp vào cho một tệp ra.
    public static func chainable(after steps: [FileOperation], capabilities: ConversionCapabilities, preferences: FileConvertPreferences) -> [FileOperation] {
        let tools: [FileTool] = [.fit, .limit, .compress, .stripMetadata, .removeBackground, .rotate, .readText, .vertical, .subtitle, .subtitleEnglish, .subtitleChinese, .mute, .normalize]
        let targets: [ConvertTarget] = [.jpg, .png, .heic, .webp, .avif, .pdf, .mp4, .gif, .mp3, .m4a, .wav, .srt, .txt, .docx]
        return (tools.compactMap { $0.operation(preferences) } + targets.map(FileOperation.convert)).filter { step in
            guard !steps.contains(step) else { return false }
            let recipe = FileRecipe(name: "", steps: steps + [step])
            return ["a.png", "a.mp4", "a.wav", "a.pdf", "a.docx"].contains { recipe.accepts([URL(fileURLWithPath: "/\($0)")], capabilities: capabilities) }
        }
    }
}

/// Một chuỗi bước có tên; một định dạng hay công cụ đơn lẻ cũng chạy như chuỗi một bước.
public struct FileRecipe: Hashable, Sendable, Codable, Identifiable {
    public var id: UUID
    public var name: String
    public var steps: [FileOperation]

    public init(id: UUID = UUID(), name: String, steps: [FileOperation]) {
        self.id = id
        self.name = name
        self.steps = steps
    }

    public init(_ operation: FileOperation) { self.init(name: operation.title, steps: [operation]) }

    public func accepts(_ urls: [URL], capabilities: ConversionCapabilities) -> Bool {
        guard !steps.isEmpty, !urls.isEmpty else { return false }
        var current = urls, useful = false
        for step in steps {
            guard step.accepts(current, capabilities: capabilities) else { return false }
            if case .convert(let target) = step { useful = useful || !current.allSatisfy(target.matches) } else { useful = true }
            current = current.map(step.predicted)
        }
        return useful
    }
}

/// Lựa chọn của người dùng cho mục Đổi tệp.
public struct FileConvertPreferences: Equatable, Sendable, Codable {
    /// Số công thức hiện trong vòng: nhiều hơn thì các ô quá hẹp để thả trúng.
    public static let wheelRecipes = 3
    public var edge = 1600
    public var megabytes = 25
    public var recipes = [FileRecipe(name: "Ảnh cho web", steps: [.fit(edge: 1600), .tool(.stripMetadata), .convert(.webp)])]

    public init() {}
}

/// Vòng chọn: các ô chia đều, ô đầu ở giữa phía trên, đi theo chiều kim đồng hồ.
public struct WheelGeometry: Equatable, Sendable {
    public static let innerRadius = 50.0
    public static let outerRadius = 150.0
    public var count: Int

    public init(count: Int) { self.count = count }

    /// Góc giữa ô, tính từ hướng lên, thuận chiều kim đồng hồ.
    public func angle(of index: Int) -> Double { 2 * .pi * Double(index) / Double(max(1, count)) }

    /// `dx` sang phải, `dy` lên trên, tính từ tâm. `nil` ở lõi giữa (huỷ) và ngoài vòng.
    public func index(dx: Double, dy: Double) -> Int? {
        let distance = (dx * dx + dy * dy).squareRoot()
        guard count > 0, distance >= Self.innerRadius, distance <= Self.outerRadius else { return nil }
        let slot = 2 * .pi / Double(count)
        let angle = atan2(dx, dy) + slot / 2
        return Int(((angle < 0 ? angle + 2 * .pi : angle) / slot).rounded(.down)) % count
    }
}

public enum OutputName {
    /// Tên chưa ai dùng: "a.png", rồi "a 2.png", "a 3.png"… Không bao giờ trùng tệp đang có.
    public static func available(in directory: URL, base: String, ext: String, exists: (URL) -> Bool) -> URL {
        var number = 1
        while true {
            let name = (number == 1 ? base : "\(base) \(number)") + (ext.isEmpty ? "" : ".\(ext)")
            let url = directory.appendingPathComponent(name)
            if !exists(url) { return url }
            number += 1
        }
    }

    /// Tên gốc bỏ phần mở rộng, kể cả đuôi kép ".tar.gz".
    public static func base(of url: URL) -> String {
        let name = url.deletingPathExtension().lastPathComponent
        return name.lowercased().hasSuffix(".tar") && name.count > 4 ? String(name.dropLast(4)) : name
    }
}

/// SRT ↔ VTT ↔ chữ thuần.
public enum SubtitleText {
    /// Chia câu dài thành nhiều lần hiện, mỗi lần tối đa `maxCharacters` chữ; thời gian chia theo độ dài chữ.
    public static func split(_ cues: [TranscriptCue], maxCharacters: Int) -> [TranscriptCue] {
        cues.flatMap { cue -> [TranscriptCue] in
            let text = cue.text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
            guard text.count > maxCharacters else { return text.isEmpty ? [] : [TranscriptCue(startMs: cue.startMs, endMs: cue.endMs, text: text)] }
            // Các phần gần bằng nhau, không để phần cuối còn một hai chữ. Tiếng Trung, Nhật không có dấu cách thì cắt theo chữ.
            let share = Int((Double(text.count) / (Double(text.count) / Double(maxCharacters)).rounded(.up)).rounded(.up))
            func ends(_ character: Character?) -> Bool { character.map { ".!?;,。！？；，".contains($0) } ?? false }
            var parts: [String] = []
            for word in text.split(separator: " ") {
                // Đã được nửa phần mà gặp dấu câu thì ngắt luôn ở đó, đọc xuôi hơn ngắt giữa ý.
                if let last = parts.last, last.count < share, last.count + 1 + word.count <= maxCharacters, !(ends(last.last) && last.count * 2 >= share) {
                    parts[parts.count - 1] = last + " " + word
                    continue
                }
                var rest = word[...]
                while rest.count > maxCharacters {
                    let piece = rest.prefix(share)
                    let stop = piece.lastIndex(where: ends).map { piece.distance(from: piece.startIndex, to: $0) + 1 }
                    let length = stop.flatMap { $0 * 2 >= share ? $0 : nil } ?? share
                    parts.append(String(rest.prefix(length)))
                    rest = rest.dropFirst(length)
                }
                parts.append(String(rest))
            }
            let total = parts.reduce(0) { $0 + $1.count }, length = Double(cue.endMs - cue.startMs)
            var passed = 0
            return parts.map { part in
                let start = cue.startMs + Int(length * Double(passed) / Double(total))
                passed += part.count
                return TranscriptCue(startMs: start, endMs: cue.startMs + Int(length * Double(passed) / Double(total)), text: part)
            }
        }
    }
    public static func cues(_ text: String) -> [TranscriptCue] {
        let normalized = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        return normalized.components(separatedBy: "\n\n").compactMap { block in
            let lines = block.split(separator: "\n", omittingEmptySubsequences: true).map(String.init)
            guard let timing = lines.firstIndex(where: { $0.contains("-->") }) else { return nil }
            let ends = lines[timing].components(separatedBy: "-->")
            guard ends.count == 2, let start = milliseconds(ends[0]), let end = milliseconds(ends[1]) else { return nil }
            let body = lines[(timing + 1)...].joined(separator: "\n").replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
            return body.isEmpty ? nil : TranscriptCue(startMs: start, endMs: end, text: body)
        }
    }

    /// "01:02:03,450" hoặc "02:03.450", bỏ qua phần căn vị trí của VTT phía sau.
    private static func milliseconds(_ text: String) -> Int? {
        guard let stamp = text.split(separator: " ", omittingEmptySubsequences: true).first else { return nil }
        let parts = stamp.replacingOccurrences(of: ",", with: ".").split(separator: ":").map { Double($0) }
        guard (2...3).contains(parts.count), !parts.contains(nil) else { return nil }
        return Int((parts.compactMap { $0 }.reduce(0) { $0 * 60 + $1 } * 1000).rounded())
    }
}

/// Markdown thông dụng ra HTML: đủ cho ghi chú và tài liệu trước khi đổi sang PDF/DOCX.
public enum MarkdownHTML {
    public static func render(_ markdown: String) -> String {
        var html: [String] = [], paragraph: [String] = [], listTag: String?, code: [String]?, table: [[String]] = []
        func flush() {
            if !paragraph.isEmpty { html.append("<p>\(paragraph.map(inline).joined(separator: "<br>"))</p>"); paragraph = [] }
            if let tag = listTag { html.append("</\(tag)>"); listTag = nil }
            if !table.isEmpty {
                let rows = table.enumerated().map { index, cells in
                    let tag = index == 0 ? "th" : "td"
                    return "<tr>" + cells.map { "<\(tag)>\(inline($0))</\(tag)>" }.joined() + "</tr>"
                }
                html.append("<table border=\"1\" cellpadding=\"4\">\(rows.joined())</table>")
                table = []
            }
        }
        for line in markdown.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n") {
            let text = line.trimmingCharacters(in: .whitespaces)
            if text.hasPrefix("```") {
                if let lines = code { html.append("<pre>\(lines.map(escape).joined(separator: "\n"))</pre>"); code = nil } else { flush(); code = [] }
            } else if code != nil {
                code?.append(line)
            } else if text.isEmpty {
                flush()
            } else if let heading = text.firstMatch(of: /^(#{1,6})\s+(.+?)\s*#*$/) {
                flush()
                html.append("<h\(heading.1.count)>\(inline(String(heading.2)))</h\(heading.1.count)>")
            } else if text.wholeMatch(of: /([-*_])(\s*\1){2,}/) != nil {
                flush()
                html.append("<hr>")
            } else if text.hasPrefix("|"), text.count > 1 {
                if table.isEmpty { flush() }
                let cells = text.trimmingCharacters(in: CharacterSet(charactersIn: "|")).components(separatedBy: "|").map { $0.trimmingCharacters(in: .whitespaces) }
                if !cells.allSatisfy({ $0.wholeMatch(of: /:?-+:?/) != nil }) { table.append(cells) }
            } else if let item = text.firstMatch(of: /^(?:([-*+])|\d+[.)])\s+(.+)$/) {
                let tag = item.1 == nil ? "ol" : "ul"
                if listTag != tag { flush(); html.append("<\(tag)>"); listTag = tag }
                html.append("<li>\(inline(String(item.2)))</li>")
            } else if text.hasPrefix(">") {
                flush()
                html.append("<blockquote>\(inline(text.drop { $0 == ">" || $0 == " " }.description))</blockquote>")
            } else {
                if listTag != nil || !table.isEmpty { flush() }
                paragraph.append(text)
            }
        }
        if let lines = code { html.append("<pre>\(lines.map(escape).joined(separator: "\n"))</pre>") }
        flush()
        return "<!DOCTYPE html><html><head><meta charset=\"utf-8\"><style>body{font-family:Helvetica;font-size:12pt}</style></head><body>\(html.joined(separator: "\n"))</body></html>"
    }

    private static func escape(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;")
    }

    /// Chữ trong `mã` giữ nguyên dấu sao; mọi phần khác được đổi đậm, nghiêng, liên kết.
    private static func inline(_ text: String) -> String {
        text.components(separatedBy: "`").enumerated().map { index, part in
            if index % 2 == 1 { return "<code>\(escape(part))</code>" }
            return escape(part)
                .replacingOccurrences(of: #"!?\[([^\]]*)\]\(([^)\s"]+)[^)]*\)"#, with: "<a href=\"$2\">$1</a>", options: .regularExpression)
                .replacingOccurrences(of: #"\*\*(.+?)\*\*"#, with: "<b>$1</b>", options: .regularExpression)
                .replacingOccurrences(of: #"(?<![\w*])\*([^*\s][^*]*)\*(?![\w*])"#, with: "<i>$1</i>", options: .regularExpression)
        }.joined()
    }
}
