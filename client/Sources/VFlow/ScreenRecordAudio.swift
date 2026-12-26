@preconcurrency import AVFoundation
import Foundation

/// Một track AAC stereo để cả tiếng máy lẫn micro cùng phát trong các trình phát MP4.
/// Trộn theo PTS sau khi loại thời gian tạm dừng; chờ ngắn để hai callback độc lập đến đủ.
final class ScreenRecordAudioMixer {
    static let sampleRate = 48_000
    private static let blockLength = 960 // 20 ms
    private static let holdFrames = sampleRate / 3
    private var blocks: [Int: [Float]] = [:]
    private var sealedBefore = 0
    private var systemConverter: AVAudioConverter?
    private var micConverter: AVAudioConverter?
    private let canonical = AVAudioFormat(standardFormatWithSampleRate: Double(sampleRate), channels: 2)!
    private let outputDescription: CMAudioFormatDescription
    private(set) var hadBackpressure = false

    init() throws {
        var asbd = AudioStreamBasicDescription(mSampleRate: Double(Self.sampleRate), mFormatID: kAudioFormatLinearPCM,
                                               mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked,
                                               mBytesPerPacket: 8, mFramesPerPacket: 1, mBytesPerFrame: 8,
                                               mChannelsPerFrame: 2, mBitsPerChannel: 32, mReserved: 0)
        var format: CMAudioFormatDescription?
        let status = CMAudioFormatDescriptionCreate(allocator: nil, asbd: &asbd, layoutSize: 0, layout: nil,
                                                    magicCookieSize: 0, magicCookie: nil, extensions: nil,
                                                    formatDescriptionOut: &format)
        guard status == noErr, let format else { throw ScreenRecordIssue.message("Không tạo được định dạng track âm thanh.") }
        outputDescription = format
    }

    func add(_ sample: CMSampleBuffer, at seconds: Double, microphone: Bool) throws {
        guard let desc = sample.formatDescription, let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(desc),
              let format = AVAudioFormat(streamDescription: asbd), sample.numSamples > 0,
              let input = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(sample.numSamples)) else {
            throw ScreenRecordIssue.message("Không đọc được định dạng âm thanh từ nguồn quay.")
        }
        input.frameLength = input.frameCapacity
        guard CMSampleBufferCopyPCMDataIntoAudioBufferList(sample, at: 0, frameCount: Int32(input.frameLength),
                                                          into: input.mutableAudioBufferList) == noErr else {
            throw ScreenRecordIssue.message("Không đọc được mẫu âm thanh từ nguồn quay.")
        }
        let pcm = if microphone { try normalized(input, converter: &micConverter) } else { try normalized(input, converter: &systemConverter) }
        guard let channels = pcm.floatChannelData, pcm.format.channelCount > 0 else {
            throw ScreenRecordIssue.message("Không chuyển được mẫu âm thanh sang PCM.")
        }
        let first = Int((seconds * Double(Self.sampleRate)).rounded())
        let stride = pcm.stride
        let right = channels[pcm.format.channelCount > 1 ? 1 : 0]
        var i = max(0, sealedBefore - first)
        if i > 0 { hadBackpressure = true }
        while i < Int(pcm.frameLength) {
            let block = (i + first) / Self.blockLength
            let offset = (i + first) % Self.blockLength
            let count = min(Self.blockLength - offset, Int(pcm.frameLength) - i)
            blocks[block, default: [Float](repeating: 0, count: Self.blockLength * 2)].withUnsafeMutableBufferPointer { samples in
                for j in 0..<count {
                    let at = (offset + j) * 2
                    let read = (i + j) * stride
                    samples[at] += channels[0][read]
                    samples[at + 1] += right[read]
                }
            }
            i += count
        }
    }

    private final class ConverterInput: @unchecked Sendable {
        var pcm: AVAudioPCMBuffer?
        init(_ pcm: AVAudioPCMBuffer) { self.pcm = pcm }
    }

    private func normalized(_ pcm: AVAudioPCMBuffer, converter: inout AVAudioConverter?) throws -> AVAudioPCMBuffer {
        let format = pcm.format
        if format.sampleRate == Double(Self.sampleRate), format.commonFormat == .pcmFormatFloat32 { return pcm }
        if converter?.inputFormat != format {
            converter = AVAudioConverter(from: format, to: canonical)
            converter?.primeMethod = .none
        }
        let capacity = AVAudioFrameCount(ceil(Double(pcm.frameLength) * canonical.sampleRate / format.sampleRate))
        guard let converter, let output = AVAudioPCMBuffer(pcmFormat: canonical, frameCapacity: capacity) else {
            throw ScreenRecordIssue.message("Không khởi tạo được bộ đổi tần số âm thanh.")
        }
        let box = ConverterInput(pcm)
        var error: NSError?
        let status = converter.convert(to: output, error: &error) { _, state in
            if let value = box.pcm { box.pcm = nil; state.pointee = .haveData; return value }
            state.pointee = .noDataNow
            return nil
        }
        guard status != .error else {
            if let error { throw error }
            throw ScreenRecordIssue.message("Đổi tần số âm thanh thất bại.")
        }
        return output
    }

    func discard(after seconds: Double) {
        let end = Int((seconds * Double(Self.sampleRate)).rounded())
        let block = end / Self.blockLength
        let offset = end % Self.blockLength
        blocks = blocks.filter { $0.key <= block }
        if offset == 0 { blocks[block] = nil }
        else if var samples = blocks.removeValue(forKey: block) {
            for i in (offset * 2)..<samples.count { samples[i] = 0 }
            blocks[block] = samples
        }
    }

    func flush(upTo seconds: Double, final: Bool = false, append: (CMSampleBuffer) throws -> Bool) throws {
        let latest = Int((seconds * Double(Self.sampleRate)).rounded())
        let before = final ? latest : max(0, latest - Self.holdFrames)
        for block in blocks.keys.sorted() {
            let first = block * Self.blockLength
            let end = first + Self.blockLength
            guard final ? first < before : end <= before else { break }
            guard var samples = blocks.removeValue(forKey: block) else { continue }
            let frameCount = min(Self.blockLength, before - first)
            for i in 0..<(frameCount * 2) { samples[i] = max(-1, min(1, samples[i])) }
            let sample = try makeSample(samples, firstFrame: first, frameCount: frameCount)
            if try !append(sample) {
                if !final, latest - end < 2 * Self.sampleRate { blocks[block] = samples; return }
                hadBackpressure = true
            }
            sealedBefore = max(sealedBefore, end)
        }
        if !final { sealedBefore = max(sealedBefore, (before / Self.blockLength) * Self.blockLength) }
    }

    private func makeSample(_ samples: [Float], firstFrame: Int, frameCount: Int) throws -> CMSampleBuffer {
        let bytes = frameCount * 8
        var memory: CMBlockBuffer?
        guard CMBlockBufferCreateWithMemoryBlock(allocator: nil, memoryBlock: nil, blockLength: bytes,
                                                 blockAllocator: nil, customBlockSource: nil, offsetToData: 0,
                                                 dataLength: bytes, flags: 0, blockBufferOut: &memory) == noErr,
              let memory,
              samples.withUnsafeBytes({ CMBlockBufferReplaceDataBytes(with: $0.baseAddress!, blockBuffer: memory,
                                                                     offsetIntoDestination: 0, dataLength: bytes) }) == noErr else {
            throw ScreenRecordIssue.message("Không cấp phát được bộ đệm âm thanh.")
        }
        var sample: CMSampleBuffer?
        let pts = CMTime(value: CMTimeValue(firstFrame), timescale: CMTimeScale(Self.sampleRate))
        guard CMAudioSampleBufferCreateReadyWithPacketDescriptions(allocator: nil, dataBuffer: memory,
                                                                  formatDescription: outputDescription, sampleCount: frameCount,
                                                                  presentationTimeStamp: pts, packetDescriptions: nil,
                                                                  sampleBufferOut: &sample) == noErr, let sample else {
            throw ScreenRecordIssue.message("Không tạo được mẫu âm thanh để mã hóa.")
        }
        return sample
    }
}
