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

    public init(encoders: Set<String> = [], writesAVIF: Bool = false) {
        self.encoders = encoders
        self.writesAVIF = writesAVIF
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

    func matches(_ url: URL) -> Bool {
        aliases.contains(url.pathExtension.lowercased()) || self == .targz && url.lastPathComponent.lowercased().hasSuffix(".tar.gz")
    }

    fileprivate func isAvailable(_ capabilities: ConversionCapabilities) -> Bool {
        switch self {
        case .webp: capabilities.encoders.contains("libwebp")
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

    /// Định dạng dùng được cho mọi tệp trong lượt kéo; tệp khác loại không có điểm chung thì còn cách gói lại.
    public static func available(for urls: [URL], capabilities: ConversionCapabilities) -> [ConvertTarget] {
        guard let first = urls.first else { return [] }
        if !capabilities.hasFFmpeg, urls.contains(where: FileKind.needsFFmpeg) { return [] }
        let kinds = Set(urls.map(FileKind.of))
        let common = all(for: FileKind.of(first)).filter { target in
            target.isAvailable(capabilities) && kinds.allSatisfy { all(for: $0).contains(target) } && !urls.allSatisfy(target.matches)
        }
        return common.isEmpty && kinds.count > 1 ? [.zip] : common
    }
}

public enum FileTool: String, Sendable, CaseIterable {
    case compress, half, rotate, removeBackground, stripMetadata, readText, readCode, mergePDF, splitPDF
    case mute, snapshot, normalize, join, unzip, zip

    public var title: String {
        switch self {
        case .compress: "Nén"
        case .half: "Thu nhỏ 50%"
        case .rotate: "Xoay phải"
        case .removeBackground: "Xoá nền"
        case .stripMetadata: "Xoá thông tin ẩn"
        case .readText: "Lấy chữ"
        case .readCode: "Đọc mã QR"
        case .mergePDF: "Ghép PDF"
        case .splitPDF: "Tách trang"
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
        case .compress: "arrow.down.right.and.arrow.up.left"
        case .half: "arrow.down.forward.square"
        case .rotate: "rotate.right"
        case .removeBackground: "person.and.background.dotted"
        case .stripMetadata: "eye.slash"
        case .readText: "text.viewfinder"
        case .readCode: "qrcode"
        case .mergePDF: "doc.on.doc"
        case .splitPDF: "square.split.1x2"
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
        case .image: [.compress, .half, .rotate, .removeBackground, .stripMetadata, .readText, .readCode, .mergePDF, .zip]
        case .video: [.compress, .mute, .snapshot, .join, .zip]
        case .audio: [.compress, .normalize, .join, .zip]
        case .pdf: [.compress, .rotate, .splitPDF, .mergePDF, .zip]
        case .archive: [.unzip]
        case .document, .subtitle, .other: [.zip]
        }
    }

    public static func available(for urls: [URL], capabilities: ConversionCapabilities) -> [FileTool] {
        guard let first = urls.first else { return [] }
        let kinds = Set(urls.map(FileKind.of))
        let foreign = urls.contains(where: FileKind.needsFFmpeg)
        let common = all(for: FileKind.of(first)).filter { tool in
            guard kinds.allSatisfy({ all(for: $0).contains(tool) }) else { return false }
            switch tool {
            case .mergePDF: return urls.count > 1
            case .join: return urls.count > 1 && !foreign
            case .normalize: return capabilities.hasFFmpeg
            case .mute, .snapshot: return !foreign
            case .compress: return !foreign || capabilities.hasFFmpeg
            default: return true
            }
        }
        return common.isEmpty ? [.zip] : common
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

public enum FileOperation: Hashable, Sendable {
    case convert(ConvertTarget), tool(FileTool)

    public var title: String {
        switch self {
        case .convert(let target): "Đổi sang \(target.title)"
        case .tool(let tool): tool.title
        }
    }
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
