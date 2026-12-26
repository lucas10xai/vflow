import AVFoundation
import Foundation
import Testing
@testable import VFlowCore

@Suite struct FileTranscribeTests {
    private func pcm(ms: Int, sample: Int16) -> Data {
        let frames = Array(repeating: sample.littleEndian, count: ms * 16)
        return frames.withUnsafeBytes { Data($0) }
    }

    @Test func overlappingChunksCoverEverySampleAndRemoveRepeatedBoundaryWords() throws {
        let source = pcm(ms: 750, sample: 500) + pcm(ms: 250, sample: -900)
        var chunks = FileTranscribeChunker(limitMs: 600, overlapMs: 100)
        chunks.append(source.prefix(chunks.bytesNeeded))
        let firstChunk = chunks.next()
        let first = try #require(firstChunk)
        chunks.append(source.suffix(400 * 32))
        let lastChunk = chunks.next(final: true)
        let last = try #require(lastChunk)
        #expect(first.offsetMs == 0 && first.endMs == 600)
        #expect(last.offsetMs == 500 && last.overlapMs == 100 && last.endMs == 1_000)
        #expect(first.pcm + last.pcm.dropFirst(100 * 32) == source)

        var output: [TranscriptCue] = [
            .init(startMs: 100, endMs: 490, text: "Câu đầu."),
            .init(startMs: 490, endMs: 595, text: "Tôi thích học"),
        ]
        FileTranscribeStitch.append([
            .init(startMs: 505, endMs: 590, text: "thích"),
            .init(startMs: 555, endMs: 900, text: "học, tiếng Việt"),
            .init(startMs: 900, endMs: 980, text: "Tiếng Việt!"),
        ], to: &output, chunk: last)
        #expect(output.map(\.text) == ["Câu đầu.", "Tôi thích học", "tiếng Việt", "Tiếng Việt!"])
        #expect(output[2].startMs == 600)
    }

    @Test func aQuietBoundaryDoesNotResendOrDropAnyAudio() throws {
        let expected = pcm(ms: 650, sample: 400) + pcm(ms: 300, sample: 0) + pcm(ms: 50, sample: 400)
        var chunker = FileTranscribeChunker(limitMs: 1_000, overlapMs: 200)
        chunker.append(expected)
        let firstChunk = chunker.next()
        let lastChunk = chunker.next(final: true)
        let first = try #require(firstChunk)
        let last = try #require(lastChunk)
        #expect(first.endMs == 825)
        #expect(last.offsetMs == first.endMs && last.overlapMs == 0)
        #expect(first.pcm + last.pcm == expected)
    }

    @Test func noDuplicateFinalChunkWhenAudioEndsExactlyAtCut() throws {
        var chunker = FileTranscribeChunker(limitMs: 200, overlapMs: 50)
        chunker.append(pcm(ms: 200, sample: 1_000))
        let firstChunk = chunker.next()
        let chunk = try #require(firstChunk)
        let finalChunk = chunker.next(final: true)
        #expect(chunk.endMs == 200)
        #expect(finalChunk == nil)
    }

    @Test func validSubtitleTimingAndNoEmptyCues() {
        let cues = [
            TranscriptCue(startMs: 0, endMs: 1_200, text: " \n"),
            TranscriptCue(startMs: 3_601_003, endMs: 3_601_078, text: "Dòng một\n\nDòng <hai>", speaker: "Tôi"),
            TranscriptCue(startMs: 3_601_100, endMs: 3_601_100, text: "Xong."),
        ]
        #expect(TranscriptFormat.srt.render(cues) == "1\n01:00:01,003 --> 01:00:01,078\nTôi: Dòng một\nDòng &lt;hai&gt;\n\n2\n01:00:01,100 --> 01:00:01,101\nXong.\n\n")
        #expect(TranscriptFormat.vtt.render(cues) == "WEBVTT\n\n01:00:01.003 --> 01:00:01.078\nTôi: Dòng một\nDòng &lt;hai&gt;\n\n01:00:01.100 --> 01:00:01.101\nXong.\n\n")
    }

    @Test(arguments: ["wav", "m4a"])
    func decodesRealStereoIntoStreamingMono(_ ext: String) async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("synthetic." + ext)
        try Self.writeStereo(url, aac: ext == "m4a")
        let received = Collector()
        try await FileTranscribeDecoder.stream(url: url, limitMs: 350, overlapMs: 50) { chunk, duration in
            await received.append(chunk, duration: duration)
        }
        let (chunks, duration) = await received.result()
        let durationMs = try #require(duration)
        #expect((990...1_030).contains(durationMs))
        #expect(chunks.map(\.offsetMs) == [0, 300, 600, 900])
        let total = chunks.reduce(0) { $0 + $1.pcm.count - $1.overlapMs * 32 } / 2
        #expect(abs(total - 16_000) < 500)
        let samples = chunks[0].pcm.withUnsafeBytes { Array($0.bindMemory(to: Int16.self)) }
        // Hai kênh khác biên độ: kết quả mono lấy cả hai, không bỏ một kênh hoặc trộn thành im lặng.
        let peak = samples.dropFirst(128).map { abs(Int($0)) }.max() ?? 0
        #expect((4_500...11_000).contains(peak))
    }

    private actor Collector {
        var chunks: [FileTranscribeChunk] = []
        var duration: Int?
        func append(_ chunk: FileTranscribeChunk, duration: Int?) { chunks.append(chunk); self.duration = duration }
        func result() -> ([FileTranscribeChunk], Int?) { (chunks, duration) }
    }

    private static func writeStereo(_ url: URL, aac: Bool) throws {
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 2))
        let settings: [String: Any] = aac ? [
            AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 48_000, AVNumberOfChannelsKey: 2,
            AVEncoderBitRateKey: 128_000,
        ] : [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 48_000, AVNumberOfChannelsKey: 2,
            AVLinearPCMBitDepthKey: 16,
        ]
        let audio = try AVAudioFile(forWriting: url, settings: settings)
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 48_000))
        buffer.frameLength = 48_000
        let channels = try #require(buffer.floatChannelData)
        for i in 0..<48_000 {
            let sample = Float(sin(2 * Double.pi * 317 * Double(i) / 48_000))
            channels[0][i] = 0.3 * sample
            channels[1][i] = 0.17 * sample
        }
        try audio.write(from: buffer)
    }
}
