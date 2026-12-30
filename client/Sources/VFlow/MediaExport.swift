@preconcurrency import AVFoundation
import AppKit
import CoreImage
import ImageIO
import UniformTypeIdentifiers
import Vision
import VFlowCore

/// Các lượt xuất bằng AVFoundation.
enum MediaExport {
    typealias Progress = FileConverter.Progress

    static func export(_ asset: AVAsset, preset: String, to output: URL, range: CMTimeRange? = nil,
                       composition: AVVideoComposition? = nil, audioMix: AVAudioMix? = nil, progress: @escaping Progress) async throws {
        guard let session = AVAssetExportSession(asset: asset, presetName: preset) else { throw ConvertFailure("macOS không đọc được tệp này.") }
        if let range { session.timeRange = range }
        session.videoComposition = composition
        session.audioMix = audioMix
        session.audioTimePitchAlgorithm = .spectral // đổi tốc độ mà giọng không bị cao hay trầm đi
        session.outputURL = output
        session.outputFileType = output.pathExtension == "mov" ? .mov : output.pathExtension == "m4a" ? .m4a : .mp4
        session.shouldOptimizeForNetworkUse = true
        nonisolated(unsafe) let running = session
        let watch = Task {
            while !Task.isCancelled {
                progress(Double(running.progress))
                try? await Task.sleep(for: .milliseconds(250))
            }
        }
        defer { watch.cancel() }
        await withTaskCancellationHandler { await running.export() } onCancel: { running.cancelExport() }
        try Task.checkCancellation()
        guard session.status == .completed else { throw session.error ?? ConvertFailure("macOS không xuất được tệp này.") }
    }

    /// Đổi vỏ, giữ nguyên hình và tiếng khi định dạng đích chứa được; không thì mã hoá lại ở chất lượng cao nhất.
    static func rewrap(_ source: URL, to output: URL, progress: @escaping Progress) async throws {
        let asset = AVURLAsset(url: source)
        let fits = await AVAssetExportSession.compatibility(ofExportPreset: AVAssetExportPresetPassthrough, with: asset,
                                                            outputFileType: output.pathExtension == "mov" ? .mov : .mp4)
        try await export(asset, preset: fits ? AVAssetExportPresetPassthrough : AVAssetExportPresetHighestQuality, to: output, progress: progress)
    }

    static func audio(_ source: URL, to output: URL, progress: @escaping Progress) async throws {
        let asset = AVURLAsset(url: source)
        guard try await !asset.loadTracks(withMediaType: .audio).isEmpty else { throw ConvertFailure("Video không có tiếng.") }
        try await export(asset, preset: AVAssetExportPresetAppleM4A, to: output, progress: progress)
    }

    /// Mã hoá lại thay vì chép nguyên: chép nguyên chỉ cắt được ở khung chính, đầu đoạn sẽ lệch.
    static func trim(_ source: URL, from start: Double, to end: Double, output: URL, progress: @escaping Progress) async throws {
        let asset = AVURLAsset(url: source), duration = try await asset.load(.duration).seconds
        let range = CMTimeRange(start: CMTime(seconds: max(0, start), preferredTimescale: 600), end: CMTime(seconds: min(end, duration), preferredTimescale: 600))
        guard range.duration.seconds > 0.05 else { throw ConvertFailure("Đoạn chọn nằm ngoài tệp.") }
        try await export(asset, preset: output.pathExtension == "m4a" ? AVAssetExportPresetAppleM4A : AVAssetExportPresetHighestQuality,
                         to: output, range: range, progress: progress)
    }

    /// Cỡ hình như mắt thấy, đã tính chiều xoay.
    private static func displaySize(_ asset: AVAsset) async throws -> CGSize {
        guard let track = try await asset.loadTracks(withMediaType: .video).first else { throw ConvertFailure("Tệp không có hình.") }
        let (size, transform) = try await track.load(.naturalSize, .preferredTransform)
        let shown = CGRect(origin: .zero, size: size).applying(transform)
        return CGSize(width: abs(shown.width), height: abs(shown.height))
    }

    /// Cắt khung 9:16 quanh khuôn mặt; không thấy mặt nào thì lấy giữa.
    static func vertical(_ source: URL, to output: URL, progress: @escaping Progress) async throws {
        let asset = AVURLAsset(url: source), size = try await displaySize(asset)
        let width = (size.height * 9 / 32).rounded(.down) * 2 // số chẵn, bộ mã hoá đòi vậy
        guard width < size.width else { throw ConvertFailure("Video đã là khung dọc.") }
        let center = try await faceCenter(asset) ?? 0.5
        let left = min(max(size.width * center - width / 2, 0), size.width - width)
        let crop = CGRect(x: left, y: 0, width: width, height: size.height)
        let composition = try await AVMutableVideoComposition.videoComposition(with: asset, applyingCIFiltersWithHandler: { request in
            request.finish(with: request.sourceImage.cropped(to: crop).transformed(by: CGAffineTransform(translationX: -left, y: 0)), context: nil)
        })
        composition.renderSize = crop.size
        try await export(asset, preset: AVAssetExportPresetHighestQuality, to: output, composition: composition, progress: progress)
    }

    /// Vị trí ngang (0…1) hay gặp nhất của khuôn mặt lớn nhất, xem ở vài khung rải đều.
    private static func faceCenter(_ asset: AVAsset) async throws -> Double? {
        let duration = try await asset.load(.duration).seconds, frames = generator(asset, maxEdge: 960), samples = 9
        var centers: [Double] = []
        for index in 0..<samples {
            try Task.checkCancellation()
            let time = CMTime(seconds: duration * (Double(index) + 0.5) / Double(samples), preferredTimescale: 600)
            guard let frame = try? await frames.image(at: time).image else { continue }
            let face = try await Blocking.run { () -> Double? in
                let request = VNDetectFaceRectanglesRequest()
                try VNImageRequestHandler(cgImage: frame).perform([request])
                return request.results?.max { $0.boundingBox.width < $1.boundingBox.width }.map { Double($0.boundingBox.midX) }
            }
            if let face { centers.append(face) }
        }
        return centers.isEmpty ? nil : centers.sorted()[centers.count / 2]
    }

    /// Vẽ phụ đề thẳng vào hình.
    static func burn(_ cues: [TranscriptCue], into source: URL, to output: URL, progress: @escaping Progress) async throws {
        let asset = AVURLAsset(url: source), painter = SubtitlePainter(cues, size: try await displaySize(asset))
        let composition = try await AVMutableVideoComposition.videoComposition(with: asset, applyingCIFiltersWithHandler: { request in
            let text = painter.image(at: Int((request.compositionTime.seconds * 1000).rounded()))
            request.finish(with: text?.composited(over: request.sourceImage) ?? request.sourceImage, context: nil)
        })
        try await export(asset, preset: AVAssetExportPresetHighestQuality, to: output, composition: composition, progress: progress)
    }

    static func silent(_ source: URL, to output: URL, progress: @escaping Progress) async throws {
        let asset = AVURLAsset(url: source), composition = AVMutableComposition()
        guard let video = try await asset.loadTracks(withMediaType: .video).first,
              let track = composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid) else { throw ConvertFailure("Tệp không có hình.") }
        let (range, transform) = try await video.load(.timeRange, .preferredTransform)
        try track.insertTimeRange(range, of: video, at: .zero)
        track.preferredTransform = transform
        try await export(composition, preset: AVAssetExportPresetPassthrough, to: output, progress: progress)
    }

    static func join(_ urls: [URL], to output: URL, audioOnly: Bool, progress: @escaping Progress) async throws {
        let composition = AVMutableComposition()
        let video = audioOnly ? nil : composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid)
        let audio = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid)
        var cursor = CMTime.zero, shape: (size: CGSize, transform: CGAffineTransform)?
        for url in urls {
            let asset = AVURLAsset(url: url), range = CMTimeRange(start: .zero, duration: try await asset.load(.duration))
            if let video {
                guard let track = try await asset.loadTracks(withMediaType: .video).first else { throw ConvertFailure("\(url.lastPathComponent) không có hình.") }
                let (size, transform) = try await track.load(.naturalSize, .preferredTransform)
                if let shape, shape.size != size || shape.transform != transform { throw ConvertFailure("Các video khác cỡ hoặc khác chiều, chưa nối được.") }
                shape = (size, transform)
                try video.insertTimeRange(range, of: track, at: cursor)
                video.preferredTransform = transform
            }
            if let track = try await asset.loadTracks(withMediaType: .audio).first { try audio?.insertTimeRange(range, of: track, at: cursor) }
            cursor = cursor + range.duration
        }
        if let audio, audio.segments.isEmpty { composition.removeTrack(audio) }
        try await export(composition, preset: audioOnly ? AVAssetExportPresetAppleM4A : AVAssetExportPresetHighestQuality, to: output, progress: progress)
    }

    private static func generator(_ asset: AVAsset, maxEdge: CGFloat) -> AVAssetImageGenerator {
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: maxEdge, height: maxEdge)
        return generator
    }

    static func middleFrame(_ source: URL) async throws -> CGImage {
        let asset = AVURLAsset(url: source)
        let middle = CMTimeMultiplyByRatio(try await asset.load(.duration), multiplier: 1, divisor: 2)
        return try await generator(asset, maxEdge: 0).image(at: middle).image
    }

    /// 12 khung mỗi giây, cạnh dài 640: GIF lớn hơn thì nặng hơn cả video gốc.
    static func gif(_ source: URL, to output: URL, progress: @escaping Progress) async throws {
        let asset = AVURLAsset(url: source), seconds = try await asset.load(.duration).seconds
        guard seconds <= 60 else { throw ConvertFailure("Video dài hơn 60 giây, GIF sẽ quá nặng.") }
        let count = max(1, Int(seconds * 12)), frames = generator(asset, maxEdge: 640)
        let tolerance = CMTime(value: 1, timescale: 24)
        frames.requestedTimeToleranceBefore = tolerance
        frames.requestedTimeToleranceAfter = tolerance
        guard let gif = CGImageDestinationCreateWithURL(output as CFURL, UTType.gif.identifier as CFString, count, nil) else { throw ConvertFailure("Không ghi được GIF.") }
        CGImageDestinationSetProperties(gif, [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFLoopCount: 0]] as CFDictionary)
        for index in 0..<count {
            try Task.checkCancellation()
            progress(Double(index) / Double(count))
            let frame = try await frames.image(at: CMTime(value: CMTimeValue(index), timescale: 12)).image
            CGImageDestinationAddImage(gif, frame, [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: 1.0 / 12]] as CFDictionary)
        }
        guard CGImageDestinationFinalize(gif) else { throw ConvertFailure("Không ghi được GIF.") }
    }
}

/// Dựng ảnh của câu phụ đề đang hiện; các khung liền nhau dùng chung một ảnh.
private final class SubtitlePainter: @unchecked Sendable { // mọi trạng thái đổi được đều sau `lock`
    private let cues: [TranscriptCue]
    private let size: CGSize
    private let lock = NSLock()
    private var shown: (index: Int, image: CIImage?)?

    init(_ cues: [TranscriptCue], size: CGSize) {
        self.size = size
        // Tối đa hai dòng mỗi lần hiện; khung dọc hẹp nên dòng ngắn hơn.
        self.cues = SubtitleText.split(cues, maxCharacters: size.height > size.width ? 44 : 84)
    }

    func image(at milliseconds: Int) -> CIImage? {
        lock.withLock {
            guard let index = cues.lastIndex(where: { $0.startMs <= milliseconds }), milliseconds < cues[index].endMs else { return nil }
            if shown?.index != index { shown = (index, draw(cues[index].text)) }
            return shown?.image
        }
    }

    private func draw(_ text: String) -> CIImage? {
        let upright = size.height > size.width
        // Khung dọc: chừa phần đáy bị nút và chú thích của Reels, TikTok, Shorts che.
        return CaptionArt.image(text, fontSize: CaptionArt.fontSize(for: size), maxWidth: size.width * 0.84).map {
            $0.transformed(by: CGAffineTransform(translationX: ((size.width - $0.extent.width) / 2).rounded(), y: (size.height * (upright ? 0.2 : 0.06)).rounded()))
        }
    }
}

/// Chữ trắng trên hộp tối bo góc (hoặc chỉ chữ có bóng), thành ảnh có góc dưới-trái ở gốc toạ độ.
enum CaptionArt {
    static func fontSize(for size: CGSize) -> CGFloat { size.height > size.width ? size.width * 0.055 : size.height * 0.05 }

    static func image(_ text: String, fontSize: CGFloat, maxWidth: CGFloat, boxed: Bool = true) -> CIImage? {
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .center
        var attributes: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: fontSize, weight: boxed ? .semibold : .bold),
                                                         .foregroundColor: NSColor.white, .paragraphStyle: paragraph]
        if !boxed {
            let shadow = NSShadow()
            shadow.shadowColor = NSColor.black.withAlphaComponent(0.55)
            shadow.shadowBlurRadius = fontSize * 0.18
            shadow.shadowOffset = NSSize(width: 0, height: -fontSize * 0.04)
            attributes[.shadow] = shadow
        }
        let string = NSAttributedString(string: text, attributes: attributes)
        let box = string.boundingRect(with: CGSize(width: maxWidth, height: .greatestFiniteMagnitude), options: [.usesLineFragmentOrigin, .usesFontLeading])
        guard box.width > 0, box.height > 0 else { return nil }
        let margin = fontSize * 0.28
        let canvas = CGSize(width: box.width.rounded(.up) + margin * 3, height: box.height.rounded(.up) + margin * 2)
        guard let context = ImageFile.canvas(canvas, opaque: false) else { return nil }
        let bounds = CGRect(origin: .zero, size: canvas)
        if boxed {
            context.addPath(CGPath(roundedRect: bounds, cornerWidth: margin, cornerHeight: margin, transform: nil))
            context.setFillColor(CGColor(gray: 0, alpha: 0.6))
            context.fillPath()
        }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        string.draw(with: bounds.insetBy(dx: margin * 1.5, dy: margin), options: [.usesLineFragmentOrigin, .usesFontLeading])
        NSGraphicsContext.restoreGraphicsState()
        return context.makeImage().map { CIImage(cgImage: $0) }
    }
}
