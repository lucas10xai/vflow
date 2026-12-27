import AVFoundation
import CoreMedia
import Foundation

public enum PCMStreamError: LocalizedError, Sendable {
    case noAudioTrack, noSamples, unsupportedFormat, allocation, invalidTimestamp, cannotRead(String), copySamples(OSStatus), convert(String)

    public var errorDescription: String? {
        switch self {
        case .noAudioTrack: "Không tìm thấy đường âm thanh trong tệp."
        case .noSamples: "Đường âm thanh không có mẫu nào."
        case .unsupportedFormat: "Không đổi được định dạng âm thanh sang PCM mono 16 kHz."
        case .allocation: "Không cấp phát được bộ đệm âm thanh."
        case .invalidTimestamp: "Mốc thời gian của âm thanh không hợp lệ."
        case let .cannotRead(reason): "Không đọc được âm thanh: \(reason)"
        case let .copySamples(code): "Không đọc được mẫu âm thanh (mã \(code))."
        case let .convert(reason): "Không chuyển đổi được mẫu âm thanh: \(reason)"
        }
    }
}

/// Mỗi phiên converter được dùng tuần tự trên chính luồng/hàng đợi gọi nó.
public final class PCM16StreamConverter {
    public static let sampleRate = 16_000
    private let converter: AVAudioConverter
    private let destination: AVAudioFormat
    public let source: AVAudioFormat

    public init(source: AVAudioFormat) throws {
        guard source.sampleRate.isFinite, source.sampleRate > 0, source.channelCount > 0,
              let format = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: Double(Self.sampleRate),
                                         channels: 1, interleaved: true),
              let converter = AVAudioConverter(from: source, to: format) else { throw PCMStreamError.unsupportedFormat }
        self.source = source
        self.converter = converter
        self.destination = format
        // Không chèn mẫu priming vào đầu mỗi đường; PTS của hai đường giữ nguyên ý nghĩa.
        converter.primeMethod = .none
        converter.downmix = true
    }

    public static func buffer(copying sample: CMSampleBuffer) throws -> AVAudioPCMBuffer {
        let frames = CMSampleBufferGetNumSamples(sample)
        guard let description = CMSampleBufferGetFormatDescription(sample),
              CMAudioFormatDescriptionGetStreamBasicDescription(description) != nil,
              frames > 0, frames <= Int(Int32.max),
              let buffer = AVAudioPCMBuffer(pcmFormat: AVAudioFormat(cmAudioFormatDescription: description),
                                             frameCapacity: AVAudioFrameCount(frames)) else { throw PCMStreamError.unsupportedFormat }
        buffer.frameLength = AVAudioFrameCount(frames)
        let status = CMSampleBufferCopyPCMDataIntoAudioBufferList(sample, at: 0, frameCount: Int32(frames), into: buffer.mutableAudioBufferList)
        guard status == noErr else { throw PCMStreamError.copySamples(status) }
        return buffer
    }

    public func convert(_ input: AVAudioPCMBuffer) throws -> Data { try render(input, final: false) }
    public func finish() throws -> Data { try render(nil, final: true) }

    private func render(_ input: AVAudioPCMBuffer?, final: Bool) throws -> Data {
        let frames = ceil(Double(input?.frameLength ?? 0) * destination.sampleRate / source.sampleRate) + 256
        guard frames < Double(UInt32.max), let output = AVAudioPCMBuffer(pcmFormat: destination, frameCapacity: AVAudioFrameCount(frames)) else {
            throw PCMStreamError.allocation
        }
        // AVAudioConverter gọi input block đồng bộ trong convert; không chia sẻ trạng thái giữa các lượt.
        nonisolated(unsafe) var pending = input
        var bytes = Data()
        while true {
            var failure: NSError?
            let status = converter.convert(to: output, error: &failure) { _, status in
                if let buffer = pending {
                    pending = nil
                    status.pointee = .haveData
                    return buffer
                }
                status.pointee = final ? .endOfStream : .noDataNow
                return nil
            }
            if status == .error { throw PCMStreamError.convert(failure?.localizedDescription ?? "Lỗi AVAudioConverter.") }
            let count = Int(output.frameLength) * MemoryLayout<Int16>.size
            if count > 0, let data = output.audioBufferList.pointee.mBuffers.mData {
                if bytes.isEmpty { bytes = Data(bytes: data, count: count) }
                else { bytes.append(data.assumingMemoryBound(to: UInt8.self), count: count) }
            }
            if status != .haveData || count == 0 { return bytes }
        }
    }
}

/// AVAssetReader chỉ giải mã một buffer mỗi lượt; không kéo tiếp khi consumer đang gửi một khúc.
public enum FileTranscribeDecoder {
    @MediaReading public static func stream(
        url: URL,
        limitMs: Int = 300_000,
        overlapMs: Int = 2_000,
        consume: @Sendable (FileTranscribeChunk, Int?) async throws -> Void
    ) async throws {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let asset = AVURLAsset(url: url)
        guard let track = try await asset.loadTracks(withMediaType: .audio).first else { throw PCMStreamError.noAudioTrack }
        let time = try await asset.load(.duration).seconds
        let durationMs = time.isFinite && time > 0 && time < Double(Int.max / 1000) ? Int((time * 1000).rounded(.up)) : nil
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVLinearPCMBitDepthKey: 32,
            AVLinearPCMIsFloatKey: true,
            AVLinearPCMIsNonInterleaved: false,
            AVLinearPCMIsBigEndianKey: false,
        ])
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else { throw PCMStreamError.unsupportedFormat }
        reader.add(output)
        guard reader.startReading() else {
            throw PCMStreamError.cannotRead(reader.error?.localizedDescription ?? "Không khởi động được bộ đọc.")
        }
        defer { if reader.status == .reading { reader.cancelReading() } }

        var chunks = FileTranscribeChunker(limitMs: limitMs, overlapMs: overlapMs)
        var converter: PCM16StreamConverter?
        var previousEnd: Double?
        var writtenFrames = 0

        func send(_ pcm: Data) async throws {
            var remainder = pcm[pcm.startIndex...]
            while !remainder.isEmpty {
                let count = min(chunks.bytesNeeded, remainder.count)
                chunks.append(remainder.prefix(count))
                remainder = remainder.dropFirst(count)
                if let chunk = chunks.next() { try await consume(chunk, durationMs) }
            }
            writtenFrames += pcm.count / 2
        }

        func align(to timestamp: Double) async throws {
            let target = timestamp * Double(PCM16StreamConverter.sampleRate)
            guard target.isFinite, abs(target) < Double(Int.max / 2) else { throw PCMStreamError.invalidTimestamp }
            var missing = max(0, Int(target.rounded()) - writtenFrames)
            while missing > 0 {
                try Task.checkCancellation()
                let count = min(PCM16StreamConverter.sampleRate, missing)
                try await send(Data(count: count * 2))
                missing -= count
            }
        }

        while true {
            try Task.checkCancellation()
            // CMSampleBuffer và AVAudioPCMBuffer hết vòng đời trước khi chờ mạng.
            let decoded: (Data, Data, Double)? = try autoreleasepool {
                guard let sample = output.copyNextSampleBuffer() else { return nil }
                let input = try PCM16StreamConverter.buffer(copying: sample)
                let start = CMSampleBufferGetPresentationTimeStamp(sample).seconds
                guard start.isFinite else { throw PCMStreamError.invalidTimestamp }
                let previous = previousEnd
                let gap = previous.map { start - $0 > 0.003 } ?? true
                let changeFormat = converter?.source != input.format
                let tail = gap || changeFormat ? try converter?.finish() ?? Data() : Data()
                if gap || changeFormat { converter = try PCM16StreamConverter(source: input.format) }
                let pcm = try converter?.convert(input) ?? Data()
                previousEnd = start + Double(input.frameLength) / input.format.sampleRate
                return (tail, pcm, gap ? start : 0)
            }
            guard let (tail, pcm, start) = decoded else { break }
            if !tail.isEmpty { try await send(tail) }
            if start > 0 { try await align(to: start) }
            if !pcm.isEmpty { try await send(pcm) }
        }
        try Task.checkCancellation()
        guard reader.status == .completed else {
            throw PCMStreamError.cannotRead(reader.error?.localizedDescription ?? "Tệp kết thúc không hợp lệ.")
        }
        guard let converter else { throw PCMStreamError.noSamples }
        try await send(converter.finish())
        guard writtenFrames > 0 else { throw PCMStreamError.noSamples }
        if let chunk = chunks.next(final: true) { try await consume(chunk, durationMs) }
    }
}
