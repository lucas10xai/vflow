@preconcurrency import AVFoundation
import Foundation
import ImageIO
import Testing
@testable import VFlow
import VFlowCore

@Suite struct ScreenRecordMediaTests {
    @Test func encodedH264AndDerivedGIFCanBeReadBack() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let movie = directory.appendingPathComponent("tong-hop.mp4")
        let gif = directory.appendingPathComponent("tong-hop.gif")
        let dimensions = try #require(ScreenRecordDimensions(width: 64, height: 48, pointPixelScale: 2, maxEdge: 720))
        let writer = try ScreenRecordMovieWriter(url: movie, dimensions: dimensions, fps: 10, audio: false)
        for i in 0..<3 {
            let pixels = try makePixels(dimensions, red: i != 1)
            let submitted = try writer.appendVideo(pixels, at: CMTime(value: Int64(i), timescale: 10))
            try #require(submitted)
        }
        let failure = await withCheckedContinuation { done in
            writer.finish(at: CMTime(value: 3, timescale: 10), holdLast: false) { done.resume(returning: $0) }
        }
        #expect(failure == nil)
        #expect(await ScreenRecordMedia.isPlayableMovie(movie))
        let asset = AVURLAsset(url: movie)
        let tracks = try await asset.loadTracks(withMediaType: .video)
        let video = try #require(tracks.first)
        let size = try await video.load(.naturalSize)
        let formats = try await video.load(.formatDescriptions)
        let duration = try await asset.load(.duration)
        #expect(size == CGSize(width: 128, height: 96))
        #expect(formats.contains { CMFormatDescriptionGetMediaSubType($0) == kCMVideoCodecType_H264 })
        #expect(abs(duration.seconds - 0.3) < 0.03)

        try await ScreenRecordMedia.writeGIF(movie: movie, to: gif)
        let source = try #require(CGImageSourceCreateWithURL(gif as CFURL, nil))
        #expect(CGImageSourceGetCount(source) == 3)
        let first = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
        let second = try #require(CGImageSourceCreateImageAtIndex(source, 1, nil))
        #expect(first.width == 128 && first.height == 96)
        let red = try pixel(first)
        let blue = try pixel(second)
        #expect(Int(red.0) - Int(red.1) > 150)
        #expect(Int(blue.1) - Int(blue.0) > 150)
    }

    @Test func recoveryDropsAnIncompleteFragmentButKeepsCompleteMedia() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).mp4")
        defer { try? FileManager.default.removeItem(at: file) }
        let complete = Data([0, 0, 0, 8, 0x6D, 0x6F, 0x6F, 0x76,  // moov
                             0, 0, 0, 8, 0x6D, 0x6F, 0x6F, 0x66,  // moof
                             0, 0, 0, 9, 0x6D, 0x64, 0x61, 0x74, 1]) // mdat và mẫu hoàn tất
        let incomplete = Data([0, 0, 0, 8, 0x6D, 0x6F, 0x6F, 0x66,
                               0, 0, 0, 20, 0x6D, 0x64, 0x61, 0x74, 2])
        try (complete + incomplete).write(to: file)
        try ScreenRecordMedia.trimBrokenTail(file)
        #expect(try Data(contentsOf: file) == complete)
    }

    @Test func noFramesDoesNotProduceAPlayableRecording() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let movie = folder.appendingPathComponent("rong.mp4")
        let size = try #require(ScreenRecordDimensions(width: 128, height: 96, pointPixelScale: 1, maxEdge: 720))
        let writer = try ScreenRecordMovieWriter(url: movie, dimensions: size, fps: 10, audio: false)
        let failure = await withCheckedContinuation { done in
            writer.finish(at: CMTime(value: 3, timescale: 10)) { done.resume(returning: $0) }
        }
        #expect(failure != nil)
        #expect(!(await ScreenRecordMedia.isPlayableMovie(movie)))
    }

    private func makePixels(_ size: ScreenRecordDimensions, red: Bool) throws -> CVPixelBuffer {
        var pixels: CVPixelBuffer?
        let status = CVPixelBufferCreate(nil, size.width, size.height, kCVPixelFormatType_32BGRA,
                                         [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &pixels)
        try #require(status == kCVReturnSuccess)
        let buffer = try #require(pixels)
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        let data = try #require(CVPixelBufferGetBaseAddress(buffer)).assumingMemoryBound(to: UInt8.self)
        let pitch = CVPixelBufferGetBytesPerRow(buffer)
        for y in 0..<size.height {
            for x in 0..<size.width {
                let offset = y * pitch + x * 4
                data[offset] = red ? 12 : 242
                data[offset + 1] = 15
                data[offset + 2] = red ? 240 : 10
                data[offset + 3] = 255
            }
        }
        return buffer
    }

    private func pixel(_ image: CGImage) throws -> (UInt8, UInt8) {
        let ctx = try #require(CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                         space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        let bytes = try #require(ctx.data).assumingMemoryBound(to: UInt8.self)
        return (bytes[0], bytes[2])
    }
}
