import AppKit
@preconcurrency import AVFoundation
import Foundation
import ImageIO
import PDFKit
import Testing
import UniformTypeIdentifiers
@testable import VFlow
import VFlowCore

/// Đổi tệp thật do test tự tạo; mỗi test một thư mục riêng, tự xoá.
@Suite struct FileConverterTests {
    private let directory: URL
    private let converter = FileConverter(capabilities: ConversionCapabilities(), transcribe: { _, _ in
        [TranscriptCue(startMs: 0, endMs: 900, text: "Xin chào")]
    }, translate: { cues, language in cues.map { TranscriptCue(startMs: $0.startMs, endMs: $0.endMs, text: "[\(language.rawValue)] \($0.text)") } })

    private final class Cleanup: Sendable {
        let url: URL
        init(_ url: URL) { self.url = url }
        deinit { try? FileManager.default.removeItem(at: url) }
    }
    private let cleanup: Cleanup

    init() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("vflow-convert-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        cleanup = Cleanup(directory)
    }

    private func names() throws -> Set<String> { Set(try FileManager.default.contentsOfDirectory(atPath: directory.path)) }

    /// Nửa trái đỏ, nửa phải trong suốt (hoặc xanh khi `opaque`).
    private func makeImage(_ name: String, width: Int = 80, height: Int = 40, opaque: Bool = true, properties: [CFString: Any] = [:]) throws -> URL {
        let context = try #require(ImageFile.canvas(CGSize(width: width, height: height), opaque: opaque))
        if opaque { context.setFillColor(CGColor(red: 0, green: 0, blue: 1, alpha: 1)); context.fill(CGRect(x: 0, y: 0, width: width, height: height)) }
        context.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width / 2, height: height))
        let url = directory.appendingPathComponent(name)
        let type = try #require(UTType(filenameExtension: url.pathExtension))
        let destination = try #require(CGImageDestinationCreateWithURL(url as CFURL, type.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, try #require(context.makeImage()), properties as CFDictionary)
        #expect(CGImageDestinationFinalize(destination))
        return url
    }

    private func pixel(_ url: URL, x: Double, y: Double) throws -> [UInt8] {
        let image = try ImageFile(url).image
        let context = try #require(ImageFile.canvas(CGSize(width: image.width, height: image.height)))
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        let data = try #require(context.data).assumingMemoryBound(to: UInt8.self)
        let offset = Int(Double(image.height - 1) * y) * context.bytesPerRow + Int(Double(image.width - 1) * x) * 4
        return [data[offset], data[offset + 1], data[offset + 2]]
    }

    private func properties(_ url: URL) throws -> [CFString: Any] {
        let source = try #require(CGImageSourceCreateWithURL(url as CFURL, nil))
        return try #require(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
    }

    @Test func imageLandsBesideTheOriginalWithoutOverwritingAnything() async throws {
        let png = try makeImage("ảnh.png")
        let original = try Data(contentsOf: png)
        try Data("giữ".utf8).write(to: directory.appendingPathComponent("ảnh.jpg"))
        let result = try await converter.perform(.convert(.jpg), on: [png])
        #expect(result.lastPathComponent == "ảnh 2.jpg")
        #expect(try Data(contentsOf: png) == original)
        #expect(try names() == ["ảnh.png", "ảnh.jpg", "ảnh 2.jpg"])
        #expect(try pixel(result, x: 0.1, y: 0.5)[0] > 200)
    }

    @Test func transparencyBecomesWhiteWhereTheFormatHasNone() async throws {
        let png = try makeImage("trong.png", opaque: false)
        let result = try await converter.perform(.convert(.jpg), on: [png])
        #expect(try pixel(result, x: 0.9, y: 0.5).allSatisfy { $0 > 240 }, "không được thành đen")
        #expect(try ImageFile(png).isTransparent)
        #expect(try !ImageFile(try makeImage("đặc.png")).isTransparent)
    }

    @Test func rotatedPhotoKeepsLookingUprightAndMetadataCanBeRemoved() async throws {
        let gps: [CFString: Any] = [kCGImagePropertyGPSLatitude: 10.7, kCGImagePropertyGPSLatitudeRef: "N"]
        let jpg = try makeImage("xoay.jpg", properties: [kCGImagePropertyOrientation: 6, kCGImagePropertyGPSDictionary: gps])
        let png = try await converter.perform(.convert(.png), on: [jpg])
        #expect(try ImageFile(png).image.width == 40)
        #expect(try ImageFile(png).image.height == 80)
        #expect(try pixel(png, x: 0.5, y: 0.1)[0] > 200, "nửa trái của ảnh gốc phải lên trên")
        let kept = try await converter.perform(.fit(edge: 40), on: [jpg])
        #expect(try properties(kept)[kCGImagePropertyGPSDictionary] != nil)
        #expect(try ImageFile(kept).image.height == 40)
        let clean = try await converter.perform(.tool(.stripMetadata), on: [jpg])
        #expect(try properties(clean)[kCGImagePropertyGPSDictionary] == nil)
        #expect(try ImageFile(clean).image.width == 40, "bỏ thông tin ẩn không được làm ảnh nằm ngang lại")
    }

    @Test func rotateTurnsClockwise() async throws {
        let png = try makeImage("quay.png")
        let result = try await converter.perform(.tool(.rotate), on: [png])
        #expect(try ImageFile(result).image.height == 80)
        #expect(try pixel(result, x: 0.5, y: 0.1)[0] > 200)
    }

    @Test func pdfPagesMergeSplitAndRender() async throws {
        let a = try makeImage("a.png"), b = try makeImage("b.png")
        let merged = try await converter.perform(.tool(.mergePDF), on: [a, b])
        #expect(PDFDocument(url: merged)?.pageCount == 2)
        let split = try await converter.perform(.tool(.splitPDF), on: [merged])
        #expect(try FileManager.default.contentsOfDirectory(atPath: split.path).sorted() == ["a ghép 1.pdf", "a ghép 2.pdf"])
        let pages = try await converter.perform(.convert(.png), on: [merged])
        #expect(try FileManager.default.contentsOfDirectory(atPath: pages.path).count == 2)
        let single = try await converter.perform(.convert(.pdf), on: [a])
        let image = try await converter.perform(.convert(.jpg), on: [single])
        #expect(image.lastPathComponent == "a.jpg")
        #expect(try pixel(image, x: 0.1, y: 0.5)[0] > 200)
    }

    @Test func markdownBecomesReadablePDFAndWord() async throws {
        let md = directory.appendingPathComponent("ghi chú.md")
        try ("# Kế hoạch quý\n\n" + (1...120).map { "- Việc số \($0) cần làm" }.joined(separator: "\n")).write(to: md, atomically: true, encoding: .utf8)
        let pdf = try await converter.perform(.convert(.pdf), on: [md])
        let document = try #require(PDFDocument(url: pdf))
        #expect(document.pageCount > 1)
        #expect(document.string?.contains("Kế hoạch quý") == true)
        #expect(document.string?.contains("Việc số 120") == true, "dòng cuối không được mất khi sang trang")
        let docx = try await converter.perform(.convert(.docx), on: [md])
        let text = try await converter.perform(.convert(.txt), on: [docx])
        #expect(try String(contentsOf: text, encoding: .utf8).contains("Kế hoạch quý"))
        let back = try await converter.perform(.convert(.txt), on: [pdf])
        #expect(back.lastPathComponent == "ghi chú 2.txt")
        #expect(try String(contentsOf: back, encoding: .utf8).contains("Việc số 120"))
    }

    @Test func zipKeepsVietnameseNamesAndUnpacks() async throws {
        let a = try makeImage("ảnh một.png"), b = directory.appendingPathComponent("-ghi chú.txt")
        try "nội dung".write(to: b, atomically: true, encoding: .utf8)
        let zip = try await converter.perform(.tool(.zip), on: [a, b])
        #expect(zip.lastPathComponent == "Lưu trữ.zip")
        let folder = try await converter.perform(.tool(.unzip), on: [zip])
        #expect(Set(try FileManager.default.contentsOfDirectory(atPath: folder.path)) == ["ảnh một.png", "-ghi chú.txt"])
        let tar = try await converter.perform(.convert(.targz), on: [zip])
        #expect(tar.lastPathComponent == "Lưu trữ.tar.gz")
        let again = try await converter.perform(.convert(.zip), on: [tar])
        #expect(again.lastPathComponent == "Lưu trữ 2.zip")
    }

    @Test func recipeRunsEveryStepAndLeavesOneFile() async throws {
        let png = try makeImage("lớn.png", width: 400, height: 200)
        let steps: [FileOperation] = [.fit(edge: 100), .tool(.stripMetadata), .convert(.jpg)]
        let result = try await converter.perform(steps, on: [png])
        #expect(result.lastPathComponent == "lớn.jpg")
        #expect(try ImageFile(result).image.width == 100)
        #expect(try names() == ["lớn.png", "lớn.jpg"])
        // Ảnh đã nhỏ và đúng định dạng: chỉ bước còn lại chạy; không còn bước nào thì báo rõ, không chép ra một bản y hệt.
        let again = try await converter.perform(steps, on: [result])
        #expect(again.lastPathComponent == "lớn 2.jpg")
        await #expect(throws: ConvertFailure.self) { try await converter.perform([.fit(edge: 100), .convert(.jpg)], on: [result]) }
        let elsewhere = directory.appendingPathComponent("khác", isDirectory: true)
        try FileManager.default.createDirectory(at: elsewhere, withIntermediateDirectories: false)
        #expect(try await converter.perform(steps, on: [png], into: elsewhere).path == elsewhere.appendingPathComponent("lớn.jpg").path)
    }

    @Test func limitKeepsImageUnderTheRequestedSize() async throws {
        let side = 1_400
        var seed: UInt64 = 1
        let context = try #require(ImageFile.canvas(CGSize(width: side, height: side)))
        let pixels = try #require(context.data).assumingMemoryBound(to: UInt8.self)
        for i in 0..<(context.bytesPerRow * side) { seed = seed &* 6_364_136_223_846_793_005 &+ 1; pixels[i] = UInt8(truncatingIfNeeded: seed >> 33) }
        let png = directory.appendingPathComponent("nhiễu.png")
        try ImageFile(image: try #require(context.makeImage())).write(to: png)
        let result = try await converter.perform(.limit(megabytes: 1), on: [png])
        #expect(try #require(result.resourceValues(forKeys: [.fileSizeKey]).fileSize) <= 1_000_000)
        await #expect(throws: ConvertFailure.self) { try await converter.perform(.limit(megabytes: 1), on: [result]) }
    }

    @Test func videoIsTrimmedCroppedAndSubtitled() async throws {
        let movie = try await makeMovie(width: 640, height: 360, seconds: 2)
        let cut = try await converter.perform(.trim(start: 0.5, end: 1.5), on: [movie])
        #expect(abs(try await AVURLAsset(url: cut).load(.duration).seconds - 1) < 0.15)
        await #expect(throws: ConvertFailure.self) { try await converter.perform(.trim(start: 5, end: 6), on: [movie]) }

        let vertical = try await converter.perform(.tool(.vertical), on: [movie])
        let track = try #require(try await AVURLAsset(url: vertical).loadTracks(withMediaType: .video).first)
        let size = try await track.load(.naturalSize)
        #expect(size == CGSize(width: 202, height: 360))
        await #expect(throws: ConvertFailure.self) { try await converter.perform(.tool(.vertical), on: [vertical]) }

        // Nền xám đều: chỗ có phụ đề phải khác đi, và hết câu thì trở lại như cũ.
        let srt = directory.appendingPathComponent("lời.srt")
        try "1\n00:00:00,000 --> 00:00:01,000\nXin chào mọi người\n".write(to: srt, atomically: true, encoding: .utf8)
        #expect(FileConverter.batches([.tool(.subtitle)], [srt, movie]).count == 1)
        let burned = try await converter.perform(.tool(.subtitle), on: [srt, movie])
        #expect(burned.lastPathComponent == "quay phụ đề.mp4")
        let during = try await contrast(burned, at: 0.5), after = try await contrast(burned, at: 1.6)
        #expect(during > 100 && after < 30, "\(during) \(after)")
        #expect(try await converter.perform(.tool(.subtitleEnglish), on: [movie]).lastPathComponent == "quay phụ đề Anh.mp4")
    }

    /// Chênh lệch sáng tối trong dải dưới của khung hình.
    private func contrast(_ url: URL, at seconds: Double) async throws -> Int {
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        let frame = try await generator.image(at: CMTime(seconds: seconds, preferredTimescale: 600)).image
        let context = try #require(ImageFile.canvas(CGSize(width: frame.width, height: frame.height)))
        context.draw(frame, in: CGRect(x: 0, y: 0, width: frame.width, height: frame.height))
        let data = try #require(context.data).assumingMemoryBound(to: UInt8.self)
        let values = (frame.height * 3 / 4..<frame.height).flatMap { row in (0..<frame.width).map { Int(data[row * context.bytesPerRow + $0 * 4]) } }
        return try #require(values.max()) - #require(values.min())
    }

    private func makeMovie(width: Int, height: Int, seconds: Int) async throws -> URL {
        let movie = directory.appendingPathComponent("quay.mp4")
        let dimensions = try #require(ScreenRecordDimensions(width: CGFloat(width), height: CGFloat(height), pointPixelScale: 1, maxEdge: 720))
        let writer = try ScreenRecordMovieWriter(url: movie, dimensions: dimensions, fps: 10)
        for i in 0..<(seconds * 10) {
            var buffer: CVPixelBuffer?
            CVPixelBufferCreate(nil, dimensions.width, dimensions.height, kCVPixelFormatType_32BGRA, [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &buffer)
            let frame = try #require(buffer)
            CVPixelBufferLockBaseAddress(frame, [])
            memset(CVPixelBufferGetBaseAddress(frame), 0x80, CVPixelBufferGetDataSize(frame))
            CVPixelBufferUnlockBaseAddress(frame, [])
            while try !writer.appendVideo(frame, at: CMTime(value: Int64(i), timescale: 10)) { try await Task.sleep(for: .milliseconds(5)) }
        }
        #expect(await withCheckedContinuation { done in
            writer.finish(at: CMTime(value: Int64(seconds * 10), timescale: 10), holdLast: false) { done.resume(returning: $0) }
        } == nil)
        return movie
    }

    @MainActor @Test func imageDraggedFromAnotherAppBecomesAFile() async throws {
        let png = try makeImage("web.png")
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        pasteboard.clearContents()
        #expect(!DraggedImport.canRead(pasteboard))
        pasteboard.setData(try Data(contentsOf: png), forType: .png)
        #expect(DraggedImport.canRead(pasteboard) && DraggedImport.localFiles(pasteboard).isEmpty)
        #expect(DraggedImport.placeholders(pasteboard).map(\.pathExtension) == ["png"])
        let pending = DraggedImport(pasteboard)
        let files = try await pending.files()
        #expect(try ImageFile(try #require(files.first)).image.width == 80)
        pending.discard()
        #expect(!FileManager.default.fileExists(atPath: pending.folder.path))
        pasteboard.clearContents()
        pasteboard.setString("chỉ là chữ", forType: .string)
        #expect(!DraggedImport.canRead(pasteboard), "kéo chữ thì không được mở vòng")
    }

    @Test func videoChangesContainerAndLosesOnlyWhatWasAsked() async throws {
        let movie = directory.appendingPathComponent("quay.mp4")
        let dimensions = try #require(ScreenRecordDimensions(width: 64, height: 48, pointPixelScale: 2, maxEdge: 720))
        let writer = try ScreenRecordMovieWriter(url: movie, dimensions: dimensions, fps: 10)
        for i in 0..<10 {
            var buffer: CVPixelBuffer?
            CVPixelBufferCreate(nil, dimensions.width, dimensions.height, kCVPixelFormatType_32BGRA, [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &buffer)
            let frame = try #require(buffer)
            while try !writer.appendVideo(frame, at: CMTime(value: Int64(i), timescale: 10)) { try await Task.sleep(for: .milliseconds(5)) }
        }
        #expect(await withCheckedContinuation { done in
            writer.finish(at: CMTime(value: 10, timescale: 10), holdLast: false) { done.resume(returning: $0) }
        } == nil)
        let mov = try await converter.perform(.convert(.mov), on: [movie])
        #expect(await ScreenRecordMedia.isPlayableMovie(mov))
        let gif = try await converter.perform(.convert(.gif), on: [movie])
        let source = try #require(CGImageSourceCreateWithURL(gif as CFURL, nil))
        #expect(CGImageSourceGetCount(source) == 12)
        let joined = try await converter.perform(.tool(.join), on: [movie, movie])
        #expect(abs(try await AVURLAsset(url: joined).load(.duration).seconds - 2) < 0.2)
        await #expect(throws: ConvertFailure.self) { try await converter.perform(.convert(.m4a), on: [movie]) }
    }

    @Test func audioConvertsAndSpeechBecomesSubtitles() async throws {
        let wav = directory.appendingPathComponent("tiếng.wav")
        do {
            let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1))
            let file = try AVAudioFile(forWriting: wav, settings: format.settings)
            let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 48_000))
            buffer.frameLength = 48_000
            for i in 0..<48_000 { buffer.floatChannelData![0][i] = sin(Float(i) * 0.05) * 0.4 }
            try file.write(from: buffer)
        }
        for target in [ConvertTarget.m4a, .flac, .aiff] {
            let result = try await converter.perform(.convert(target), on: [wav])
            #expect(abs(try await AVURLAsset(url: result).load(.duration).seconds - 1) < 0.1, "\(target)")
        }
        let srt = try await converter.perform(.convert(.srt), on: [wav])
        #expect(try String(contentsOf: srt, encoding: .utf8).contains("00:00:00,000 --> 00:00:00,900\nXin chào"))
    }

    @Test func failureLeavesNothingBehind() async throws {
        let broken = directory.appendingPathComponent("hỏng.png")
        try Data("không phải ảnh".utf8).write(to: broken)
        await #expect(throws: ConvertFailure.self) { try await converter.perform(.convert(.jpg), on: [broken]) }
        #expect(try names() == ["hỏng.png"])
    }
}
