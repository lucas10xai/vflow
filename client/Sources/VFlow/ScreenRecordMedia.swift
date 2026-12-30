@preconcurrency import AVFoundation
import CoreImage
import Foundation
import ImageIO
import UniformTypeIdentifiers
import VFlowCore

struct ScreenRecordIssue: LocalizedError, Sendable {
    let errorDescription: String?
    static func message(_ text: String) -> Self { Self(errorDescription: text) }
}

/// Chỉ dùng trên hàng đợi ghi; bộ kiểm dùng cùng writer với khung tổng hợp. Không đọc/giữ toàn bộ video trong RAM.
final class ScreenRecordMovieWriter: @unchecked Sendable {
    private let writer: AVAssetWriter
    private let video: AVAssetWriterInput
    private let audio: [AVAssetWriterInput]
    private let adaptor: AVAssetWriterInputPixelBufferAdaptor
    private var lastFrame: CVPixelBuffer?
    private var lastFrameTime = CMTime.invalid
    private(set) var frameCount = 0

    init(url: URL, dimensions: ScreenRecordDimensions, fps: Int, audioTracks: Int = 0) throws {
        writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        // Fragment tự chứa giúp giữ đoạn đã ghi khi hết đĩa hoặc ứng dụng bị tắt cưỡng bức.
        writer.initialMovieFragmentInterval = CMTime(seconds: 1, preferredTimescale: 600)
        writer.movieFragmentInterval = CMTime(seconds: 2, preferredTimescale: 600)
        video = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: dimensions.width, AVVideoHeightKey: dimensions.height,
            AVVideoColorPropertiesKey: [
                AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
                AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
                AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2,
            ],
            AVVideoCompressionPropertiesKey: [
                AVVideoExpectedSourceFrameRateKey: fps,
                AVVideoMaxKeyFrameIntervalKey: fps,
                AVVideoAllowFrameReorderingKey: false,
                AVVideoAverageBitRateKey: max(160_000, dimensions.width * dimensions.height * fps / 12),
            ],
        ])
        video.expectsMediaDataInRealTime = true
        guard writer.canAdd(video) else { throw ScreenRecordIssue.message("Không tạo được luồng video H.264.") }
        writer.add(video)
        adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: video, sourcePixelBufferAttributes: nil)
        audio = try (0..<audioTracks).map { [writer] _ in
            let track = AVAssetWriterInput(mediaType: .audio, outputSettings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: ScreenRecordAudioMixer.sampleRate,
                AVNumberOfChannelsKey: 2, AVEncoderBitRateKey: 128_000,
            ])
            track.expectsMediaDataInRealTime = true
            guard writer.canAdd(track) else { throw ScreenRecordIssue.message("Không tạo được luồng âm thanh AAC.") }
            writer.add(track)
            return track
        }
        guard writer.startWriting() else { throw failure }
        writer.startSession(atSourceTime: .zero)
    }

    private var failure: Error { writer.error ?? ScreenRecordIssue.message("Bộ mã hóa không thể ghi tiếp tệp MP4.") }

    @discardableResult func appendVideo(_ pixels: CVPixelBuffer, at time: CMTime) throws -> Bool {
        guard writer.status == .writing else { throw failure }
        guard video.isReadyForMoreMediaData, !lastFrameTime.isValid || time > lastFrameTime else { return false }
        guard adaptor.append(pixels, withPresentationTime: time) else { throw failure }
        lastFrameTime = time
        lastFrame = pixels
        frameCount += 1
        return true
    }

    func repeatFrame(at time: CMTime) throws -> Bool {
        guard let lastFrame else { return false }
        return try appendVideo(lastFrame, at: time)
    }

    func appendAudio(_ sample: CMSampleBuffer, track: Int) throws -> Bool {
        guard writer.status == .writing else { throw failure }
        guard audio[track].isReadyForMoreMediaData else { return false }
        guard audio[track].append(sample) else { throw failure }
        return true
    }

    /// Đóng tệp sau khi dừng nhận mẫu. Giữ khung đứng yên đến lúc nhấn Dừng (SCK chỉ gửi ảnh mới khi có thay đổi).
    func finish(at end: CMTime, holdLast: Bool = true, completion: @escaping @Sendable (String?) -> Void) {
        guard writer.status == .writing else { completion(failure.localizedDescription); return }
        guard lastFrame != nil else {
            writer.cancelWriting()
            completion("Không nhận được khung hình nào từ nguồn quay.")
            return
        }
        // Lùi một tick để khung giữ cuối vẫn nằm trong khoảng thời gian của tệp.
        let tail = end - CMTime(value: 1, timescale: 60000)
        if holdLast, tail > lastFrameTime { _ = try? repeatFrame(at: tail) }
        guard writer.status == .writing else { completion(failure.localizedDescription); return }
        if end > lastFrameTime { writer.endSession(atSourceTime: end) }
        video.markAsFinished()
        audio.forEach { $0.markAsFinished() }
        self.lastFrame = nil
        writer.finishWriting { [self] in completion(writer.status == .completed ? nil : failure.localizedDescription) }
    }
}

enum ScreenRecordMedia {
    /// Chỉ gọi với tệp tạm của vflow sau khi writer đã đóng/hỏng. Khi máy mất nguồn giữa lúc ghi
    /// `moof`/`mdat`, cắt từ đầu fragment dở để AVAsset đọc được những fragment đã chốt phía trước.
    static func trimBrokenTail(_ url: URL) throws {
        let file = try FileHandle(forUpdating: url)
        defer { try? file.close() }
        let length = try file.seekToEnd()
        var offset: UInt64 = 0
        var safeEnd: UInt64 = 0
        var openFragment = false
        var hasMetadata = false
        var hasMedia = false
        while length - offset >= 8 {
            try file.seek(toOffset: offset)
            guard let header = try file.read(upToCount: 8), header.count == 8 else { break }
            var size = UInt64(header.withUnsafeBytes { UInt32(bigEndian: $0.loadUnaligned(as: UInt32.self)) })
            let type = header.withUnsafeBytes { UInt32(bigEndian: $0.loadUnaligned(fromByteOffset: 4, as: UInt32.self)) }
            var headerSize: UInt64 = 8
            if size == 1 {
                guard let extended = try file.read(upToCount: 8), extended.count == 8 else { break }
                size = extended.withUnsafeBytes { UInt64(bigEndian: $0.loadUnaligned(as: UInt64.self)) }
                headerSize = 16
            } else if size == 0 { return } // Hộp kéo tới EOF; không thể xác định nó đã được ghi hết chưa.
            guard size >= headerSize, size <= length - offset else { break }
            offset += size
            switch type {
            case 0x6D6F6F76: hasMetadata = true // moov
            case 0x6D6F6F66: openFragment = true // moof
            case 0x6D646174: hasMedia = true; openFragment = false // mdat
            default: break
            }
            if !openFragment, hasMetadata, hasMedia { safeEnd = offset }
        }
        if safeEnd > 0, safeEnd < length { try file.truncate(atOffset: safeEnd) }
    }

    /// Kiểm tra cả track, thời lượng và khả năng giải mã; không báo đã lưu dựa trên việc tệp tồn tại.
    @MediaReading static func isPlayableMovie(_ url: URL) async -> Bool {
        let asset = AVURLAsset(url: url)
        do {
            let duration = try await asset.load(.duration)
            guard duration.isNumeric, duration.seconds > 0, let track = try await asset.loadTracks(withMediaType: .video).first else { return false }
            let reader = try videoReader(asset, track: track, decode: true)
            let hasFrame = reader.output.copyNextSampleBuffer() != nil
            reader.reader.cancelReading()
            return hasFrame
        } catch { return false }
    }

    @MediaReading static func writeGIF(movie url: URL, to output: URL) async throws {
        let asset = AVURLAsset(url: url)
        let duration = try await asset.load(.duration).seconds
        guard let track = try await asset.loadTracks(withMediaType: .video).first else {
            throw ScreenRecordIssue.message("Tệp không có khung hình để tạo GIF.")
        }
        // ImageIO cần số khung khi mở đích. Đếm mẫu H.264 trước, sau đó giải mã từng khung; chỉ giữ hai khung.
        let counter = try videoReader(asset, track: track, decode: false)
        var count = 0
        while let sample = counter.output.copyNextSampleBuffer() {
            try Task.checkCancellation()
            // Bản đọc nén có thể trả thêm buffer đánh dấu không chứa khung nào.
            if sample.numSamples > 0 { count += 1 }
        }
        guard counter.reader.status == .completed, count > 0,
              let gif = CGImageDestinationCreateWithURL(output as CFURL, UTType.gif.identifier as CFString, count, nil) else {
            throw ScreenRecordIssue.message("Không mở được đích GIF hoặc không đọc được bản quay.")
        }
        CGImageDestinationSetProperties(gif, [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFLoopCount: 0]] as CFDictionary)
        let decoder = try videoReader(asset, track: track, decode: true)
        let context = CIContext(options: [.cacheIntermediates: false])
        var current = decoder.output.copyNextSampleBuffer()
        while let sample = current {
            try Task.checkCancellation()
            guard let buffer = sample.imageBuffer else { throw ScreenRecordIssue.message("Không giải mã được khung GIF.") }
            current = decoder.output.copyNextSampleBuffer()
            let pts = sample.presentationTimeStamp.seconds
            let until = current?.presentationTimeStamp.seconds ?? duration
            let delay = max(1.0 / Double(ScreenRecordDimensions.gifFPS), until - pts)
            let ci = CIImage(cvPixelBuffer: buffer)
            guard let image = context.createCGImage(ci, from: ci.extent) else {
                throw ScreenRecordIssue.message("Không chuyển được khung video thành ảnh GIF.")
            }
            CGImageDestinationAddImage(gif, image, [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: delay]] as CFDictionary)
        }
        guard decoder.reader.status == .completed, CGImageDestinationFinalize(gif), isValidGIF(output, frameCount: count) else {
            throw ScreenRecordIssue.message("Không hoàn tất được tệp GIF (kiểm tra chỗ trống nơi lưu).")
        }
    }

    private static func isValidGIF(_ url: URL, frameCount: Int) -> Bool {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              CGImageSourceGetStatus(source) == .statusComplete, CGImageSourceGetCount(source) == frameCount else { return false }
        return CGImageSourceGetStatusAtIndex(source, frameCount - 1) == .statusComplete
    }

    private static func videoReader(_ asset: AVAsset, track: AVAssetTrack, decode: Bool) throws -> (reader: AVAssetReader, output: AVAssetReaderTrackOutput) {
        let reader = try AVAssetReader(asset: asset)
        let settings = decode ? [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA] : nil
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: settings)
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else { throw ScreenRecordIssue.message("Không mở được track hình ảnh.") }
        reader.add(output)
        guard reader.startReading() else { throw reader.error ?? ScreenRecordIssue.message("Không đọc được tệp video.") }
        return (reader, output)
    }
}
