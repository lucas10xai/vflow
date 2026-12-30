import AppKit
@preconcurrency import AVFoundation
import CoreImage
import ImageIO
import PDFKit
import UniformTypeIdentifiers
import Vision
import VFlowCore

struct ConvertFailure: LocalizedError, Sendable {
    let errorDescription: String?
    let alreadySmall: Bool
    init(_ text: String, alreadySmall: Bool = false) {
        errorDescription = text
        self.alreadySmall = alreadySmall
    }
}

/// Đổi định dạng và xử lý tệp, tất cả trên máy. Kết quả ghi vào chỗ tạm rồi mới chuyển ra cạnh tệp gốc: không bao giờ có tệp
/// dở dang, không ghi đè, không sửa tệp gốc.
struct FileConverter: Sendable {
    /// Phần đã xong của việc đang làm, 0…1.
    typealias Progress = @Sendable (Double) -> Void

    let capabilities: ConversionCapabilities
    /// Chép lời một tệp macOS đọc được, dùng model nhận dạng đang chọn.
    let transcribe: @Sendable (URL, @escaping Progress) async throws -> [TranscriptCue]
    /// Dịch lời sang ngôn ngữ có mã đã cho, giữ nguyên mốc thời gian.
    let translate: @Sendable ([TranscriptCue], TranslationTarget) async throws -> [TranscriptCue]
    var progress: Progress = { _ in }

    /// Bản chỉ chiếm phần `range` của thanh tiến độ.
    private func part(_ range: ClosedRange<Double>) -> FileConverter {
        var copy = self
        let whole = progress
        copy.progress = { whole(range.lowerBound + min(max($0, 0), 1) * (range.upperBound - range.lowerBound)) }
        return copy
    }

    /// Đo một lần mỗi lần mở app.
    static let detected: Task<ConversionCapabilities, Never> = Task.detached(priority: .utility) {
        let types = CGImageDestinationCopyTypeIdentifiers() as? [String] ?? []
        let encoders = await (try? CommandLineTool.ffmpeg?.run(["-hide_banner", "-encoders"])) ?? ""
        let parsed = ConversionCapabilities.parseEncoders(encoders)
        return ConversionCapabilities(encoders: parsed, writesAVIF: types.contains("public.avif"),
                                      writesWebP: CommandLineTool.cwebp != nil || parsed.contains("libwebp"))
    }

    // MARK: Điều phối

    /// Công cụ gộp nhiều tệp thành một; còn lại xử lý từng tệp.
    static func batches(_ steps: [FileOperation], _ urls: [URL]) -> [[URL]] {
        let together = switch steps.first {
        case .tool(.mergePDF), .tool(.join), .tool(.zip): true
        case .convert(.zip): urls.count > 1
        case .tool(.subtitle), .tool(.subtitleEnglish), .tool(.subtitleChinese): urls.count == 2 && urls.contains { FileKind.of($0) == .subtitle }
        default: false
        }
        return together ? [urls] : urls.map { [$0] }
    }

    func perform(_ operation: FileOperation, on urls: [URL]) async throws -> URL { try await perform([operation], on: urls) }

    /// Chạy lần lượt các bước, chỉ kết quả cuối ra khỏi chỗ tạm. `directory`: nơi đặt kết quả, mặc định cạnh tệp gốc.
    func perform(_ steps: [FileOperation], on urls: [URL], into directory: URL? = nil) async throws -> URL {
        guard let first = urls.first else { throw ConvertFailure("Không có tệp nào.") }
        let work = FileManager.default.temporaryDirectory.appendingPathComponent("vflow-convert-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: work) }
        var current = urls, output: Output?
        for (index, step) in steps.enumerated() {
            if try current.allSatisfy({ try isDone(step, $0) }) { continue }
            let stage = work.appendingPathComponent("\(index)", isDirectory: true)
            try FileManager.default.createDirectory(at: stage, withIntermediateDirectories: false)
            let share = part(Double(index) / Double(steps.count)...Double(index + 1) / Double(steps.count))
            do {
                output = try await share.apply(step, to: current, in: stage)
            } catch let failure as ConvertFailure where failure.alreadySmall && steps.count > 1 {
                continue // nén không gọn thêm thì các bước sau vẫn làm tiếp
            }
            try Task.checkCancellation()
            if let file = output?.file, index < steps.count - 1 {
                // Bước sau đặt tên các tệp con theo tên tệp vào, nên trả lại tên gốc cho tệp trung gian.
                let folder = stage.appendingPathComponent("ten", isDirectory: true)
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
                let named = folder.appendingPathComponent(OutputName.base(of: first) + (file.pathExtension.isEmpty ? "" : ".\(file.pathExtension)"))
                try FileManager.default.moveItem(at: file, to: named)
                output?.file = named
                current = [named]
            }
        }
        guard var output else { throw ConvertFailure("Tệp đã đạt sẵn yêu cầu này.") }
        if steps.count > 1 { output.name = OutputName.base(of: first) }
        return try publish(output, into: directory ?? first.deletingLastPathComponent())
    }

    /// Bước này không còn gì để làm với tệp.
    private func isDone(_ step: FileOperation, _ url: URL) throws -> Bool {
        switch step {
        case .convert(let target): target.matches(url)
        case .limit(let megabytes): try size(url) <= megabytes * 1_000_000
        case .fit(let edge): ImageFile.longEdge(url).map { $0 <= edge } ?? false
        default: false
        }
    }

    private func apply(_ step: FileOperation, to urls: [URL], in work: URL) async throws -> Output {
        let source = urls[0], name = OutputName.base(of: source)
        switch step {
        case .convert(let target): return try await convert(urls, to: target, in: work)
        case .tool(let tool): return try await apply(tool, to: urls, in: work)
        case .fit(let edge):
            let output = work.appendingPathComponent("ra.\(ImageFile.writableExtension(for: source))")
            try await Blocking.run {
                let image = try ImageFile(source)
                try image.scaled(min(1, Double(edge) / Double(max(image.image.width, image.image.height)))).write(to: output)
            }
            return Output(output, name: "\(name) nhỏ")
        case .limit(let megabytes):
            let output = try await shrink(source, under: megabytes * 1_000_000, in: work)
            guard try size(output) <= megabytes * 1_000_000 else { throw ConvertFailure("Không nén được xuống dưới \(megabytes) MB.") }
            return Output(output, name: "\(name) \(megabytes) MB")
        case .trim(let start, let end):
            let output = work.appendingPathComponent(FileKind.of(source) == .audio ? "ra.m4a" : "ra.mp4")
            try await MediaExport.trim(try await readable(source, in: work), from: start, to: end, output: output, progress: progress)
            return Output(output, name: "\(name) cắt")
        }
    }

    /// Kết quả nằm trong thư mục tạm. `ext` rỗng: một thư mục nhiều tệp.
    private struct Output {
        var file: URL
        var name: String
        var ext: String
        init(_ file: URL, name: String, ext: String? = nil) {
            self.file = file
            self.name = name
            self.ext = ext ?? file.pathExtension
        }
    }

    private func publish(_ output: Output, into preferred: URL) throws -> URL {
        let files = FileManager.default
        var directory = preferred
        if !files.isWritableFile(atPath: directory.path) {
            directory = files.urls(for: .downloadsDirectory, in: .userDomainMask)[0]
        }
        let destination = OutputName.available(in: directory, base: output.name, ext: output.ext) { files.fileExists(atPath: $0.path) }
        try files.moveItem(at: output.file, to: destination)
        return destination
    }

    private func convert(_ urls: [URL], to target: ConvertTarget, in work: URL) async throws -> Output {
        let source = urls[0], name = OutputName.base(of: source), file = work.appendingPathComponent("ra.\(target.rawValue)")
        switch FileKind.of(source) {
        case _ where target == .zip && urls.count > 1: return try await pack(urls, in: work)
        case .image where target == .webp: // macOS đọc được WebP nhưng không ghi được
            let png = work.appendingPathComponent("nguon.png")
            try await Blocking.run { try ImageFile(source).write(to: png) }
            if let cwebp = CommandLineTool.cwebp {
                _ = try await cwebp.run(["-quiet", "-q", "85", "-m", "6", png.path, "-o", file.path])
            } else {
                try await ffmpeg(["-i", png.path, "-c:v", "libwebp", "-quality", "85", file.path])
            }
        case .image:
            try await Blocking.run { try ImageFile(source).write(to: file) }
        case .video, .audio:
            try await convertMedia(source, to: target, output: file, in: work)
        case .pdf:
            switch target {
            case .jpg, .png: return try await renderPages(source, as: target, in: work)
            case .txt: try await pdfText(source).string.write(to: file, atomically: true, encoding: .utf8)
            case .docx:
                let text = try await pdfText(source)
                try text.data(from: NSRange(location: 0, length: text.length),
                              documentAttributes: [.documentType: NSAttributedString.DocumentType.officeOpenXML]).write(to: file)
            default: throw unsupported(source, target)
            }
        case .document:
            try await convertDocument(source, to: target, output: file, in: work)
        case .subtitle:
            guard let format = TranscriptFormat(rawValue: target.rawValue) else { throw unsupported(source, target) }
            let cues = SubtitleText.cues(try String(contentsOf: source, encoding: .utf8))
            guard !cues.isEmpty else { throw ConvertFailure("Không thấy phụ đề nào trong tệp.") }
            try format.render(cues).write(to: file, atomically: true, encoding: .utf8)
        case .archive:
            let content = try await unpack(source, in: work)
            let entries = try FileManager.default.contentsOfDirectory(at: content, includingPropertiesForKeys: nil)
            try await archive(entries, to: file)
        case .other:
            return try await pack(urls, in: work)
        }
        return Output(file, name: name, ext: target.rawValue)
    }

    private func apply(_ tool: FileTool, to urls: [URL], in work: URL) async throws -> Output {
        let source = urls[0], name = OutputName.base(of: source), kind = FileKind.of(source)
        func file(_ ext: String) -> URL { work.appendingPathComponent("ra.\(ext)") }
        switch tool {
        case .zip: return try await pack(urls, in: work)
        case .unzip: return Output(try await unpack(source, in: work), name: name, ext: "")
        case .compress:
            let output = try await compress(source, kind: kind, in: work)
            guard try size(output) < size(source) else { throw ConvertFailure("Tệp đã gọn sẵn, nén thêm không nhỏ hơn.", alreadySmall: true) }
            return Output(output, name: "\(name) nén")
        case .rotate where kind == .pdf:
            let output = file("pdf")
            try await Blocking.run {
                let document = try openPDF(source)
                for index in 0..<document.pageCount { document.page(at: index)?.rotation += 90 }
                guard document.write(to: output) else { throw ConvertFailure("Không ghi được PDF.") }
            }
            return Output(output, name: "\(name) xoay")
        case .rotate:
            let output = file(ImageFile.writableExtension(for: source))
            try await Blocking.run { try ImageFile(source).rotatedRight().write(to: output) }
            return Output(output, name: "\(name) xoay")
        case .stripMetadata:
            let output = file(ImageFile.writableExtension(for: source))
            try await Blocking.run { try ImageFile(source).withoutMetadata().write(to: output) }
            return Output(output, name: "\(name) sạch")
        case .removeBackground:
            let output = file("png")
            try await Blocking.run { try ImageFile(source).withoutBackground().write(to: output) }
            return Output(output, name: "\(name) xoá nền")
        case .readText:
            let image = try await Blocking.run { try ImageFile(source).image }
            let text = try await ScreenshotOCR.analyze(image, detectSensitive: false).text
            guard !text.isEmpty else { throw ConvertFailure("Không thấy chữ nào trong ảnh.") }
            try text.write(to: file("txt"), atomically: true, encoding: .utf8)
            return Output(file("txt"), name: name)
        case .readCode:
            let codes = try await ScreenshotOCR.codes(try await Blocking.run { try ImageFile(source).image }).payloads
            guard !codes.isEmpty else { throw ConvertFailure("Không thấy mã QR nào trong ảnh.") }
            try codes.joined(separator: "\n").write(to: file("txt"), atomically: true, encoding: .utf8)
            return Output(file("txt"), name: "\(name) QR")
        case .mergePDF:
            let output = file("pdf")
            try await Blocking.run {
                let merged = PDFDocument()
                for url in urls {
                    let part = FileKind.of(url) == .pdf ? try openPDF(url) : try ImageFile(url).pdf()
                    for index in 0..<part.pageCount { if let page = part.page(at: index) { merged.insert(page, at: merged.pageCount) } }
                }
                guard merged.write(to: output) else { throw ConvertFailure("Không ghi được PDF.") }
            }
            return Output(output, name: "\(name) ghép")
        case .splitPDF:
            let folder = work.appendingPathComponent("trang", isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
            try await Blocking.run {
                let document = try openPDF(source)
                guard document.pageCount > 1 else { throw ConvertFailure("PDF chỉ có một trang.") }
                for index in 0..<document.pageCount {
                    let single = PDFDocument()
                    if let page = document.page(at: index) { single.insert(page, at: 0) }
                    guard single.write(to: folder.appendingPathComponent(pageName(name, index, of: document.pageCount) + ".pdf")) else {
                        throw ConvertFailure("Không ghi được trang \(index + 1).")
                    }
                }
            }
            return Output(folder, name: "\(name) tách trang", ext: "")
        case .mute:
            let output = file("mp4")
            try await MediaExport.silent(source, to: output, progress: progress)
            return Output(output, name: "\(name) không tiếng")
        case .vertical:
            let output = file("mp4")
            try await MediaExport.vertical(try await readable(source, in: work), to: output, progress: progress)
            return Output(output, name: "\(name) dọc")
        case .subtitle, .subtitleEnglish, .subtitleChinese:
            guard let video = urls.first(where: { FileKind.of($0) == .video }) else { throw ConvertFailure("Cần một video để gắn phụ đề.") }
            let movie = try await readable(video, in: work)
            var cues: [TranscriptCue]
            if let given = urls.first(where: { FileKind.of($0) == .subtitle }) {
                cues = SubtitleText.cues(try String(contentsOf: given, encoding: .utf8))
                guard !cues.isEmpty else { throw ConvertFailure("Không thấy phụ đề nào trong tệp.") }
            } else {
                cues = try await transcribe(movie, part(0...0.4).progress)
                guard !cues.isEmpty else { throw ConvertFailure("Không nghe thấy lời nói nào.") }
            }
            if tool != .subtitle { cues = try await translate(cues, tool == .subtitleEnglish ? .english : .chinese) }
            let output = file("mp4")
            try await MediaExport.burn(cues, into: movie, to: output, progress: part(0.5...1).progress)
            let suffix = tool == .subtitle ? "phụ đề" : tool == .subtitleEnglish ? "phụ đề Anh" : "phụ đề Trung"
            return Output(output, name: "\(OutputName.base(of: video)) \(suffix)")
        case .snapshot:
            let output = file("png")
            let frame = try await MediaExport.middleFrame(source)
            try await Blocking.run { try ImageFile(image: frame).write(to: output) }
            return Output(output, name: name)
        case .normalize:
            let output = file("m4a")
            try await ffmpeg(["-i", source.path, "-vn", "-af", "loudnorm=I=-16:TP=-1.5:LRA=11", "-c:a", "aac", "-b:a", "192k", "-ar", "48000", output.path])
            return Output(output, name: "\(name) cân âm lượng")
        case .join:
            let output = file(kind == .audio ? "m4a" : "mp4")
            try await MediaExport.join(urls, to: output, audioOnly: kind == .audio, progress: progress)
            return Output(output, name: "\(name) nối")
        case .edit, .fit, .limit, .trim: // có đường riêng, xem `FileTool.operation`
            throw ConvertFailure("\(tool.title) không chạy trực tiếp được.")
        }
    }

    private func unsupported(_ source: URL, _ target: ConvertTarget) -> ConvertFailure {
        ConvertFailure("Chưa đổi được \(source.pathExtension.uppercased()) sang \(target.title).")
    }

    /// Không dùng `resourceValues`: `URL` nhớ giá trị cũ, ghi lại cùng tệp thì vẫn thấy cỡ lần trước.
    private func size(_ url: URL) throws -> Int { try FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int ?? 0 }

    // MARK: Tiếng và hình động

    /// `source`: tệp tiếng hoặc video đang xử lý, để biết đã xong bao nhiêu phần.
    private func ffmpeg(_ arguments: [String], source: URL? = nil) async throws {
        guard let tool = CommandLineTool.ffmpeg else { throw ConvertFailure("Cần cài ffmpeg cho định dạng này.") }
        let common = ["-v", "error", "-nostdin", "-y"]
        guard let source, let seconds = await duration(source) else { return _ = try await tool.run(common + arguments) }
        _ = try await tool.run(common + ["-nostats", "-progress", "pipe:1"] + arguments) { [progress] text in
            guard let line = text.split(separator: "\n").last(where: { $0.hasPrefix("out_time_us=") }), let done = Double(line.dropFirst(12)) else { return }
            progress(done / 1_000_000 / seconds)
        }
    }

    private func duration(_ url: URL) async -> Double? {
        if !FileKind.needsFFmpeg(url), let seconds = try? await AVURLAsset(url: url).load(.duration).seconds, seconds > 0 { return seconds }
        guard let text = try? await CommandLineTool.ffprobe?.run(["-v", "error", "-show_entries", "format=duration", "-of", "csv=p=0", url.path]),
              let seconds = Double(text.trimmingCharacters(in: .whitespacesAndNewlines)), seconds > 0 else { return nil }
        return seconds
    }

    private func convertMedia(_ source: URL, to target: ConvertTarget, output: URL, in work: URL) async throws {
        let foreign = FileKind.needsFFmpeg(source)
        switch target {
        case .mp4, .mov:
            if foreign {
                try await ffmpeg(["-i", source.path, "-c:v", "h264_videotoolbox", "-q:v", "65", "-pix_fmt", "yuv420p", "-c:a", "aac", "-b:a", "192k", output.path], source: source)
            } else {
                try await MediaExport.rewrap(source, to: output, progress: progress)
            }
        case .gif:
            try await MediaExport.gif(try await readable(source, in: work), to: output, progress: progress)
        case .webm: try await ffmpeg(["-i", source.path, "-c:v", "libvpx-vp9", "-crf", "33", "-b:v", "0", "-row-mt", "1", "-cpu-used", "4", "-c:a", "libopus", output.path], source: source)
        case .mkv: try await ffmpeg(["-i", source.path, "-map", "0:v?", "-map", "0:a?", "-c", "copy", output.path], source: source)
        case .mp3: try await ffmpeg(["-i", source.path, "-vn", "-c:a", "libmp3lame", "-q:a", "2", output.path], source: source)
        case .opus: try await ffmpeg(["-i", source.path, "-vn", "-c:a", "libopus", "-b:a", "128k", output.path], source: source)
        case .m4a, .wav, .flac, .aiff:
            if foreign {
                try await ffmpeg(["-i", source.path, "-vn"] + (target == .m4a ? ["-c:a", "aac", "-b:a", "192k"] : []) + [output.path], source: source)
            } else {
                let format = switch target {
                case .m4a: ["-f", "m4af", "-d", "aac", "-b", "192000"]
                case .wav: ["-f", "WAVE", "-d", "LEI16"]
                case .flac: ["-f", "flac", "-d", "flac"]
                default: ["-f", "AIFF", "-d", "BEI16"]
                }
                _ = try await CommandLineTool.afconvert.run(format + [try await audioOnly(source, in: work).path, output.path])
            }
        case .srt, .txt:
            let cues = try await transcribe(try await readable(source, in: work), progress)
            guard !cues.isEmpty else { throw ConvertFailure("Không nghe thấy lời nói nào.") }
            try (target == .srt ? TranscriptFormat.srt : .txt).render(cues).write(to: output, atomically: true, encoding: .utf8)
        default: throw unsupported(source, target)
        }
    }

    /// Tệp macOS đọc được: chính nó, hoặc bản MP4/WAV tạm do ffmpeg tạo.
    private func readable(_ source: URL, in work: URL) async throws -> URL {
        guard FileKind.needsFFmpeg(source) else { return source }
        let copy = work.appendingPathComponent(FileKind.of(source) == .audio ? "doc-duoc.wav" : "doc-duoc.mp4")
        try await ffmpeg(["-i", source.path] + (copy.pathExtension == "wav" ? [] : ["-c:v", "h264_videotoolbox", "-q:v", "65", "-pix_fmt", "yuv420p", "-c:a", "aac"]) + [copy.path], source: source)
        return copy
    }

    /// `afconvert` không mở được tệp có hình: tách riêng phần tiếng trước.
    private func audioOnly(_ source: URL, in work: URL) async throws -> URL {
        guard FileKind.of(source) == .video else { return source }
        let audio = work.appendingPathComponent("tieng.m4a")
        try await MediaExport.audio(source, to: audio, progress: progress)
        return audio
    }

    /// Nén cho lọt dưới `bytes`: hạ chất lượng trước, chỉ thu nhỏ hình khi chưa đủ.
    private func shrink(_ source: URL, under bytes: Int, in work: URL) async throws -> URL {
        let kind = FileKind.of(source)
        if kind == .image {
            return try await Blocking.run {
                let image = try ImageFile(source)
                let ext = image.isTransparent || ["heic", "heif"].contains(source.pathExtension.lowercased()) ? "heic" : "jpg"
                let output = work.appendingPathComponent("ra.\(ext)")
                for scale in [1, 0.75, 0.5, 0.35, 0.2] {
                    let smaller = scale == 1 ? image : try image.scaled(scale)
                    for quality in [0.85, 0.7, 0.5, 0.35] {
                        try smaller.write(to: output, quality: quality)
                        if try size(output) <= bytes { return output }
                    }
                }
                return output
            }
        }
        guard let seconds = await duration(source) else { throw ConvertFailure("Không đọc được độ dài của tệp.") }
        let budget = Double(bytes) * 8 * 0.96 / seconds // bit mỗi giây, chừa phần cho vỏ tệp
        if kind == .audio {
            let output = work.appendingPathComponent("ra.m4a")
            guard let rate = [192, 160, 128, 96, 64, 48, 32].first(where: { Double($0) * 1000 <= budget }) else { throw ConvertFailure("Tệp quá dài để nén xuống cỡ này.") }
            if FileKind.needsFFmpeg(source) {
                try await ffmpeg(["-i", source.path, "-vn", "-c:a", "aac", "-b:a", "\(rate)k"] + (rate <= 64 ? ["-ac", "1"] : []) + [output.path], source: source)
            } else {
                _ = try await CommandLineTool.afconvert.run(["-f", "m4af", "-d", "aac", "-b", "\(rate * 1000)"] + (rate <= 64 ? ["-c", "1"] : []) + [source.path, output.path])
            }
            return output
        }
        let output = work.appendingPathComponent("ra.mp4")
        guard capabilities.encoders.contains("libx264") else {
            // Bộ xuất của macOS không nhận tốc độ bit: thử từ cỡ lớn xuống tới khi lọt.
            for preset in [AVAssetExportPreset1920x1080, AVAssetExportPreset1280x720, AVAssetExportPreset960x540, AVAssetExportPreset640x480] {
                try? FileManager.default.removeItem(at: output)
                try await MediaExport.export(AVURLAsset(url: source), preset: preset, to: output, progress: progress)
                if try size(output) <= bytes { break }
            }
            return output
        }
        let sound = budget > 800_000 ? 128_000.0 : 64_000.0, picture = budget - sound
        guard picture >= 80_000 else { throw ConvertFailure("Video quá dài để nén xuống cỡ này.") }
        let edge = picture > 2_500_000 ? 1920 : picture > 900_000 ? 1280 : 854
        let video = ["-i", source.path, "-vf", "scale='if(gte(iw,ih),min(\(edge),iw),-2)':'if(gte(iw,ih),-2,min(\(edge),ih))'", "-c:v", "libx264", "-preset", "fast",
                     "-b:v", "\(Int(picture))", "-pix_fmt", "yuv420p", "-passlogfile", work.appendingPathComponent("luot").path]
        try await part(0...0.4).ffmpeg(video + ["-pass", "1", "-an", "-f", "null", "/dev/null"], source: source)
        try await part(0.4...1).ffmpeg(video + ["-pass", "2", "-c:a", "aac", "-b:a", "\(Int(sound))", "-movflags", "+faststart", output.path], source: source)
        return output
    }

    private func compress(_ source: URL, kind: FileKind, in work: URL) async throws -> URL {
        switch kind {
        case .image:
            return try await Blocking.run {
                let image = try ImageFile(source)
                let ext = image.isTransparent || ["heic", "heif"].contains(source.pathExtension.lowercased()) ? "heic" : "jpg"
                let output = work.appendingPathComponent("ra.\(ext)")
                try image.write(to: output, quality: 0.6)
                return output
            }
        case .pdf:
            let output = work.appendingPathComponent("ra.pdf")
            try await Blocking.run {
                guard try openPDF(source).write(to: output, withOptions: [.saveImagesAsJPEGOption: true, .optimizeImagesForScreenOption: true]) else {
                    throw ConvertFailure("Không ghi được PDF.")
                }
            }
            return output
        case .audio:
            let output = work.appendingPathComponent("ra.m4a")
            if FileKind.needsFFmpeg(source) {
                try await ffmpeg(["-i", source.path, "-vn", "-c:a", "aac", "-b:a", "96k", output.path], source: source)
            } else {
                _ = try await CommandLineTool.afconvert.run(["-f", "m4af", "-d", "aac", "-b", "96000", source.path, output.path])
            }
            return output
        default:
            let output = work.appendingPathComponent("ra.mp4")
            if capabilities.encoders.contains("libx264") {
                try await ffmpeg(["-i", source.path, "-vf", "scale='min(1920,iw)':-2", "-c:v", "libx264", "-crf", "28", "-preset", "fast",
                                  "-pix_fmt", "yuv420p", "-c:a", "aac", "-b:a", "128k", "-movflags", "+faststart", output.path], source: source)
            } else {
                try await MediaExport.export(AVURLAsset(url: source), preset: AVAssetExportPreset1280x720, to: output, progress: progress)
            }
            return output
        }
    }

    // MARK: PDF và văn bản

    private func renderPages(_ source: URL, as target: ConvertTarget, in work: URL) async throws -> Output {
        let name = OutputName.base(of: source)
        let folder = work.appendingPathComponent("trang", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        let pages = try await Blocking.run {
            let document = try openPDF(source)
            for index in 0..<document.pageCount {
                guard let page = document.page(at: index) else { continue }
                try ImageFile(image: try pageImage(page)).write(to: folder.appendingPathComponent(pageName(name, index, of: document.pageCount) + ".\(target.rawValue)"))
            }
            return document.pageCount
        }
        guard pages == 1 else { return Output(folder, name: "\(name) \(target.title)", ext: "") }
        return Output(folder.appendingPathComponent("\(pageName(name, 0, of: 1)).\(target.rawValue)"), name: name)
    }

    /// Chữ có sẵn trong PDF; trang chỉ có ảnh quét thì đọc bằng OCR.
    private func pdfText(_ source: URL) async throws -> NSAttributedString {
        let result = NSMutableAttributedString()
        let count = try await Blocking.run { try openPDF(source).pageCount }
        for index in 0..<count {
            try Task.checkCancellation()
            let page: PageText = try await Blocking.run {
                guard let page = try openPDF(source).page(at: index) else { return PageText(text: nil, scan: nil) }
                if let text = page.attributedString, !text.string.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return PageText(text: text, scan: nil) }
                return PageText(text: nil, scan: try pageImage(page))
            }
            if let text = page.text { result.append(text) }
            if let scan = page.scan { result.append(NSAttributedString(string: try await ScreenshotOCR.analyze(scan, detectSensitive: false).text)) }
            result.append(NSAttributedString(string: "\n"))
        }
        guard !result.string.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw ConvertFailure("PDF không có chữ nào.") }
        return result
    }

    private struct PageText: @unchecked Sendable { // chỉ một nơi đọc sau khi tạo xong
        let text: NSAttributedString?
        let scan: CGImage?
    }

    private func convertDocument(_ source: URL, to target: ConvertTarget, output: URL, in work: URL) async throws {
        var input = source
        if ["md", "markdown"].contains(source.pathExtension.lowercased()) {
            let html = MarkdownHTML.render(try String(contentsOf: source, encoding: .utf8))
            if target == .html { return try html.write(to: output, atomically: true, encoding: .utf8) }
            input = work.appendingPathComponent("nguon.html")
            try html.write(to: input, atomically: true, encoding: .utf8)
        }
        let format = target == .pdf ? "rtfd" : target.rawValue
        let converted = target == .pdf ? work.appendingPathComponent("nguon.rtfd") : output
        // `-noload`: trang HTML không được tải gì từ mạng.
        let encoding = input.pathExtension.lowercased() == "txt" ? ["-inputencoding", "UTF-8"] : []
        _ = try await CommandLineTool.textutil.run(["-noload"] + encoding + ["-convert", format, "-output", converted.path, input.path])
        guard FileManager.default.fileExists(atPath: converted.path) else { throw unsupported(source, target) }
        if target == .pdf { try await DocumentPrinter.pdf(from: converted, to: output) }
    }

    // MARK: Gói

    private func pack(_ urls: [URL], in work: URL) async throws -> Output {
        let output = work.appendingPathComponent("ra.zip")
        try await archive(urls, to: output)
        return Output(output, name: urls.count == 1 ? urls[0].deletingPathExtension().lastPathComponent : "Lưu trữ")
    }

    private func archive(_ urls: [URL], to output: URL) async throws {
        let entries = urls.flatMap { ["-C", $0.deletingLastPathComponent().path, "./" + $0.lastPathComponent] }
        _ = try await CommandLineTool.tar.run(["--no-mac-metadata", "--no-xattrs", "-a", "-cf", output.path] + entries)
    }

    private func unpack(_ source: URL, in work: URL) async throws -> URL {
        let folder = work.appendingPathComponent("noi-dung", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        do {
            _ = try await CommandLineTool.tar.run(["-xf", source.path, "-C", folder.path])
        } catch where source.pathExtension.lowercased() == "gz" { // .gz của một tệp lẻ, không phải tar
            let copy = work.appendingPathComponent(source.lastPathComponent)
            try FileManager.default.copyItem(at: source, to: copy)
            _ = try await CommandLineTool.gunzip.run([copy.path])
            try FileManager.default.moveItem(at: copy.deletingPathExtension(), to: folder.appendingPathComponent(copy.deletingPathExtension().lastPathComponent))
        }
        return folder
    }
}

private func openPDF(_ url: URL) throws -> PDFDocument {
    guard let document = PDFDocument(url: url), document.pageCount > 0 else { throw ConvertFailure("Không mở được PDF.") }
    guard !document.isLocked else { throw ConvertFailure("PDF đang khoá bằng mật khẩu.") }
    return document
}

private func pageName(_ name: String, _ index: Int, of count: Int) -> String {
    String(format: "%@ %0\(String(count).count)d", name, index + 1)
}

private func pageImage(_ page: PDFPage) throws -> CGImage {
    let bounds = page.bounds(for: .cropBox), scale = 200.0 / 72, sideways = page.rotation % 180 != 0
    let size = CGSize(width: (sideways ? bounds.height : bounds.width) * scale, height: (sideways ? bounds.width : bounds.height) * scale)
    guard let context = ImageFile.canvas(size) else { throw ConvertFailure("Trang PDF quá lớn.") }
    context.setFillColor(CGColor(gray: 1, alpha: 1))
    context.fill(CGRect(origin: .zero, size: size))
    context.scaleBy(x: scale, y: scale)
    page.draw(with: .cropBox, to: context)
    guard let image = context.makeImage() else { throw ConvertFailure("Không dựng được trang PDF.") }
    return image
}

/// Chạy việc nặng đồng bộ ngoài bể luồng async (xem `MediaReading`).
enum Blocking {
    private static let queue = DispatchQueue(label: "org.aios.vflow.convert", qos: .userInitiated, attributes: .concurrent)

    static func run<T: Sendable>(_ work: @escaping @Sendable () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            queue.async { continuation.resume(with: Result { try autoreleasepool(invoking: work) }) }
        }
    }
}

/// Công cụ dòng lệnh có sẵn của macOS, và ffmpeg, cwebp nếu người dùng tự cài.
struct CommandLineTool: Sendable {
    let path: String

    static let afconvert = CommandLineTool(path: "/usr/bin/afconvert")
    static let textutil = CommandLineTool(path: "/usr/bin/textutil")
    static let tar = CommandLineTool(path: "/usr/bin/tar")
    static let gunzip = CommandLineTool(path: "/usr/bin/gunzip")
    static let ffmpeg = installed("ffmpeg"), ffprobe = installed("ffprobe"), cwebp = installed("cwebp")

    private static func installed(_ name: String) -> CommandLineTool? {
        ["/opt/homebrew/bin/", "/usr/local/bin/", "/opt/local/bin/"].map { $0 + name }
            .first(where: FileManager.default.isExecutableFile).map(CommandLineTool.init)
    }

    /// Trả đầu ra; huỷ tác vụ thì dừng tiến trình. `onOutput`: từng mẩu đầu ra ngay khi có.
    func run(_ arguments: [String], onOutput: (@Sendable (String) -> Void)? = nil) async throws -> String {
        let process = Process(), pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = pipe
        process.standardError = pipe
        // Không dùng `waitUntilExit`: gọi ngoài luồng chính nó có thể kẹt vĩnh viễn dù tiến trình đã thoát.
        let (exits, exit) = AsyncStream<Int32>.makeStream()
        process.terminationHandler = {
            exit.yield($0.terminationStatus)
            exit.finish()
        }
        try Task.checkCancellation()
        try process.run()
        return try await withTaskCancellationHandler {
            let text = try await Blocking.run {
                var data = Data()
                while true {
                    let piece = pipe.fileHandleForReading.availableData
                    if piece.isEmpty { return String(decoding: data, as: UTF8.self) }
                    data.append(piece)
                    onOutput?(String(decoding: piece, as: UTF8.self))
                }
            }
            var status: Int32 = -1
            for await code in exits { status = code }
            try Task.checkCancellation()
            guard status == 0 else {
                // Bỏ các dòng tiến độ "khoá=giá trị" của ffmpeg.
                let reason = text.split(separator: "\n").last { $0.range(of: "^[a-z_0-9]+=", options: .regularExpression) == nil }.map(String.init) ?? "mã \(status)"
                throw ConvertFailure("\((path as NSString).lastPathComponent): \(reason.prefix(160))")
            }
            return text
        } onCancel: { process.terminate() }
    }
}

/// Một ảnh đã dựng đúng chiều, kèm thông tin ẩn của tệp gốc.
struct ImageFile: @unchecked Sendable { // CGImage và từ điển thuộc tính đều bất biến
    private(set) var image: CGImage
    private var properties: [CFString: Any] = [:]

    init(image: CGImage) { self.image = image }

    init(_ url: URL) throws {
        if url.pathExtension.lowercased() == "svg" {
            guard let vector = NSImage(contentsOf: url), vector.size.width > 0 else { throw ConvertFailure("Không mở được SVG.") }
            let scale = max(1, 2048 / max(vector.size.width, vector.size.height))
            var frame = CGRect(x: 0, y: 0, width: vector.size.width * scale, height: vector.size.height * scale)
            guard let image = vector.cgImage(forProposedRect: &frame, context: nil, hints: nil) else { throw ConvertFailure("Không dựng được SVG.") }
            self.image = image
            return
        }
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil), CGImageSourceGetCount(source) > 0 else { throw ConvertFailure("Không mở được ảnh.") }
        properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] ?? [:]
        let orientation = properties[kCGImagePropertyOrientation] as? Int ?? 1
        let edge = max(properties[kCGImagePropertyPixelWidth] as? Int ?? 0, properties[kCGImagePropertyPixelHeight] as? Int ?? 0)
        // Nướng luôn chiều xoay vào ảnh: PNG, GIF, BMP không ghi được chiều.
        let decoded = orientation == 1 ? CGImageSourceCreateImageAtIndex(source, 0, nil) : CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: edge,
        ] as CFDictionary)
        guard let decoded else { throw ConvertFailure("Không giải mã được ảnh.") }
        image = decoded
        properties[kCGImagePropertyOrientation] = 1
        if var tiff = properties[kCGImagePropertyTIFFDictionary] as? [CFString: Any] {
            tiff[kCGImagePropertyTIFFOrientation] = 1
            properties[kCGImagePropertyTIFFDictionary] = tiff
        }
    }

    var hasAlpha: Bool { ![.none, .noneSkipFirst, .noneSkipLast].contains(image.alphaInfo) }

    /// Có điểm nào thật sự trong suốt không: ảnh chụp màn hình có kênh trong suốt nhưng mọi điểm đều đặc.
    var isTransparent: Bool {
        guard hasAlpha, let context = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: image.width,
                                                space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.alphaOnly.rawValue) else { return false }
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        guard let data = context.data else { return false }
        return UnsafeRawBufferPointer(start: data, count: image.width * image.height).contains { $0 < 255 }
    }

    /// Cạnh dài theo điểm ảnh, đọc từ phần đầu tệp nên không phải giải mã cả ảnh.
    static func longEdge(_ url: URL) -> Int? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int, let height = properties[kCGImagePropertyPixelHeight] as? Int else { return nil }
        return max(width, height)
    }

    static func canvas(_ size: CGSize, opaque: Bool = true) -> CGContext? {
        CGContext(data: nil, width: max(1, Int(size.width.rounded())), height: max(1, Int(size.height.rounded())), bitsPerComponent: 8, bytesPerRow: 0,
                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                  bitmapInfo: (opaque ? CGImageAlphaInfo.noneSkipLast : .premultipliedLast).rawValue)
    }

    /// Giữ định dạng gốc khi macOS ghi được, không thì PNG.
    static func writableExtension(for url: URL) -> String {
        switch url.pathExtension.lowercased() {
        case "jpg", "jpeg": "jpg"
        case "heic", "heif": "heic"
        case "tif", "tiff": "tiff"
        default: "png"
        }
    }

    private func replacing(_ image: CGImage) -> ImageFile {
        var copy = self
        copy.image = image
        copy.properties[kCGImagePropertyPixelWidth] = nil
        copy.properties[kCGImagePropertyPixelHeight] = nil
        return copy
    }

    func scaled(_ factor: Double) throws -> ImageFile {
        let size = CGSize(width: Double(image.width) * factor, height: Double(image.height) * factor)
        guard let context = Self.canvas(size, opaque: !hasAlpha) else { throw ConvertFailure("Ảnh quá lớn.") }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: context.width, height: context.height))
        guard let result = context.makeImage() else { throw ConvertFailure("Không thu nhỏ được ảnh.") }
        return replacing(result)
    }

    func rotatedRight() throws -> ImageFile {
        guard let context = Self.canvas(CGSize(width: image.height, height: image.width), opaque: !hasAlpha) else { throw ConvertFailure("Ảnh quá lớn.") }
        context.translateBy(x: 0, y: CGFloat(image.width))
        context.rotate(by: -.pi / 2)
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        guard let result = context.makeImage() else { throw ConvertFailure("Không xoay được ảnh.") }
        return replacing(result)
    }

    func withoutMetadata() -> ImageFile { ImageFile(image: image) }

    func withoutBackground() throws -> ImageFile {
        let request = VNGenerateForegroundInstanceMaskRequest(), handler = VNImageRequestHandler(cgImage: image)
        try handler.perform([request])
        guard let mask = request.results?.first, !mask.allInstances.isEmpty else { throw ConvertFailure("Không tách được chủ thể khỏi nền.") }
        let pixels = CIImage(cvPixelBuffer: try mask.generateMaskedImage(ofInstances: mask.allInstances, from: handler, croppedToInstancesExtent: false))
        guard let result = CIContext().createCGImage(pixels, from: pixels.extent) else { throw ConvertFailure("Không ghi được ảnh đã xoá nền.") }
        return ImageFile(image: result)
    }

    /// Một trang vừa khít ảnh, 144 điểm ảnh mỗi inch.
    func pdf() throws -> PDFDocument {
        let data = NSMutableData()
        var box = CGRect(x: 0, y: 0, width: Double(image.width) / 2, height: Double(image.height) / 2)
        guard let consumer = CGDataConsumer(data: data), let context = CGContext(consumer: consumer, mediaBox: &box, nil) else { throw ConvertFailure("Không tạo được PDF.") }
        context.beginPDFPage(nil)
        context.draw(image, in: box)
        context.endPDFPage()
        context.closePDF()
        guard let document = PDFDocument(data: data as Data) else { throw ConvertFailure("Không tạo được PDF.") }
        return document
    }

    func write(to url: URL, quality: Double = 0.9) throws {
        switch ConvertTarget(rawValue: url.pathExtension) {
        case .pdf:
            guard try pdf().write(to: url) else { throw ConvertFailure("Không ghi được PDF.") }
        case let target?:
            let type: String = switch target {
            case .avif: "public.avif"
            case .bmp: UTType.bmp.identifier
            default: UTType(filenameExtension: target.rawValue)?.identifier ?? UTType.png.identifier
            }
            let flat = hasAlpha && (target == .jpg || target == .bmp) ? try onWhite() : image
            guard let destination = CGImageDestinationCreateWithURL(url as CFURL, type as CFString, 1, nil) else { throw ConvertFailure("Máy này không ghi được \(target.title).") }
            var options = properties
            options[kCGImageDestinationLossyCompressionQuality] = quality
            CGImageDestinationAddImage(destination, flat, options as CFDictionary)
            guard CGImageDestinationFinalize(destination) else { throw ConvertFailure("Không ghi được \(target.title).") }
        case nil:
            throw ConvertFailure("Không rõ định dạng \(url.pathExtension).")
        }
    }

    private func onWhite() throws -> CGImage {
        let frame = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        guard let context = Self.canvas(frame.size) else { throw ConvertFailure("Ảnh quá lớn.") }
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(frame)
        context.draw(image, in: frame)
        guard let result = context.makeImage() else { throw ConvertFailure("Không ghép được nền trắng.") }
        return result
    }
}

/// Dàn trang văn bản ra PDF khổ A4 bằng hệ in của macOS, không hiện hộp thoại nào.
@MainActor
private enum DocumentPrinter {
    static func pdf(from rtfd: URL, to output: URL) throws {
        let text = try NSAttributedString(url: rtfd, options: [.documentType: NSAttributedString.DocumentType.rtfd], documentAttributes: nil)
        guard text.length > 0 else { throw ConvertFailure("Tài liệu trống.") }
        let info = NSPrintInfo(dictionary: [.jobDisposition: NSPrintInfo.JobDisposition.save, .jobSavingURL: output])
        info.paperSize = NSSize(width: 595, height: 842)
        (info.topMargin, info.bottomMargin, info.leftMargin, info.rightMargin) = (56, 56, 56, 56)
        info.isVerticallyCentered = false
        info.horizontalPagination = .fit
        let view = NSTextView(frame: NSRect(x: 0, y: 0, width: 595 - 112, height: 842 - 112))
        view.appearance = NSAppearance(named: .aqua) // chữ mặc định phải đen kể cả khi máy ở giao diện tối
        view.textStorage?.setAttributedString(text)
        view.sizeToFit()
        let operation = NSPrintOperation(view: view, printInfo: info)
        operation.showsPrintPanel = false
        operation.showsProgressPanel = false
        guard operation.run() else { throw ConvertFailure("Không dàn được trang PDF.") }
    }
}
