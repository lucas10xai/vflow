import AVFoundation
import Foundation
import Testing
@testable import VFlowCore

@Suite struct MeetingWAVTests {
    @Test func wavHeaderIsReadableBeforeClosingAndWithUncommittedTail() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: directory) }
        let path = directory.appendingPathComponent("mic.wav")
        let writer = try MeetingWAVWriter(url: path)
        let pcm = Data([1, 0, 2, 0, 3, 0, 4, 0])
        try writer.append(pcm, droppingFrames: 1, silenceFrames: 2)
        try writer.append(Data([5, 0]))
        // Giả mất tiến trình sau khi ghi một phần block tiếp theo nhưng chưa công bố header.
        let uncommitted = try FileHandle(forWritingTo: path)
        try uncommitted.seekToEnd()
        try uncommitted.write(contentsOf: Data([0xff]))
        try uncommitted.close()
        let committedSize = 12
        let bytes = try Data(contentsOf: path)
        let riffSize = Int(bytes[4]) + Int(bytes[5]) * 256
        let dataSize = Int(bytes[40]) + Int(bytes[41]) * 256
        #expect(bytes.count == 44 + committedSize + 1)
        #expect(riffSize == 36 + committedSize && dataSize == committedSize)
        #expect(bytes[44..<(44 + committedSize)] == Data([0, 0, 0, 0, 2, 0, 3, 0, 4, 0, 5, 0]))
        let playable = try AVAudioFile(forReading: path)
        #expect(playable.fileFormat.sampleRate == 16_000 && playable.fileFormat.channelCount == 1)
        #expect(playable.length == 6)
        let mode = try FileManager.default.attributesOfItem(atPath: path.path)[.posixPermissions] as? NSNumber
        #expect(mode?.intValue == 0o600)
        try writer.close()
    }

    @Test func captureClocksShareEpochButAccommodateDifferentStartTimes() throws {
        let epoch = 25_500.125
        let firstMic = try #require(MeetingTimeline.place(timestamp: epoch - 0.010, epoch: epoch, written: 0, incoming: 480))
        let firstSystem = try #require(MeetingTimeline.place(timestamp: epoch + 0.275, epoch: epoch, written: 0, incoming: 480))
        #expect(firstMic == MeetingTimeline.Placement(silenceFrames: 0, skipFrames: 160))
        #expect(firstSystem == MeetingTimeline.Placement(silenceFrames: 4_400, skipFrames: 0))
        let gap = try #require(MeetingTimeline.place(timestamp: epoch + 0.325, epoch: epoch, written: 4_880, incoming: 480))
        #expect(gap == MeetingTimeline.Placement(silenceFrames: 320, skipFrames: 0))
        let jitter = try #require(MeetingTimeline.place(timestamp: epoch + 0.3054, epoch: epoch, written: 4_880, incoming: 480))
        #expect(jitter == MeetingTimeline.Placement(silenceFrames: 0, skipFrames: 0))
        #expect(MeetingTimeline.place(timestamp: .infinity, epoch: epoch, written: 8, incoming: 8) == nil)
    }
}
