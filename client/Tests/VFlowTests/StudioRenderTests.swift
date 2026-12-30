import AppKit
@preconcurrency import AVFoundation
import Foundation
import Testing
@testable import VFlow
import VFlowCore

/// Dựng bản quay giả rồi đọc lại từng điểm ảnh của bản xuất.
@Suite struct StudioRenderTests {
    private final class Cleanup: Sendable {
        let url: URL
        init(_ url: URL) { self.url = url }
        deinit { try? FileManager.default.removeItem(at: url) }
    }
    private let folder: StudioFolder
    private let cleanup: Cleanup

    init() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("vflow-studio-test-\(UUID().uuidString).vflowquay", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        folder = StudioFolder(url: url)
        cleanup = Cleanup(url)
    }

    /// Nửa trái đỏ, nửa phải xanh dương; `solid` thì một màu xanh lá.
    private func makeMovie(_ url: URL, width: Double, height: Double, seconds: Int, solid: Bool = false) async throws {
        let size = try #require(ScreenRecordDimensions(width: width, height: height, pointPixelScale: 1, maxEdge: 3840))
        let writer = try ScreenRecordMovieWriter(url: url, dimensions: size, fps: 10)
        for i in 0..<(seconds * 10) {
            var buffer: CVPixelBuffer?
            CVPixelBufferCreate(nil, size.width, size.height, kCVPixelFormatType_32BGRA, [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &buffer)
            let frame = try #require(buffer)
            CVPixelBufferLockBaseAddress(frame, [])
            let context = try #require(CGContext(data: CVPixelBufferGetBaseAddress(frame), width: size.width, height: size.height, bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(frame),
                                                 space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue))
            context.setFillColor(solid ? CGColor(red: 0, green: 1, blue: 0, alpha: 1) : CGColor(red: 1, green: 0, blue: 0, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: size.width, height: size.height))
            if !solid {
                context.setFillColor(CGColor(red: 0, green: 0, blue: 1, alpha: 1))
                context.fill(CGRect(x: size.width / 2, y: 0, width: size.width / 2, height: size.height))
            }
            CVPixelBufferUnlockBaseAddress(frame, [])
            while try !writer.appendVideo(frame, at: CMTime(value: Int64(i), timescale: 10)) { try await Task.sleep(for: .milliseconds(5)) }
        }
        #expect(await withCheckedContinuation { done in
            writer.finish(at: CMTime(value: Int64(seconds * 10), timescale: 10), holdLast: false) { done.resume(returning: $0) }
        } == nil)
    }

    private func plain(_ project: inout StudioProject) {
        project.style.background = .color("000000")
        project.style.shadow = 0
        project.style.corner = 0
    }

    private struct Shot {
        let image: CGImage
        let data: [UInt8]
        let row: Int
        /// Điểm theo tỉ lệ khung, gốc trên-trái.
        func color(_ x: Double, _ y: Double) -> (r: Int, g: Int, b: Int) {
            let offset = Int(Double(image.height - 1) * y) * row + Int(Double(image.width - 1) * x) * 4
            return (Int(data[offset]), Int(data[offset + 1]), Int(data[offset + 2]))
        }
    }

    private func export(_ project: StudioProject, at times: [Double], edge: Int = 360) async throws -> (shots: [Shot], duration: Double) {
        let output = folder.url.appendingPathComponent("ra-\(UUID().uuidString).mp4")
        try await StudioExport.run(project: project, folder: folder, options: .init(shortEdge: edge, fps: 30), to: output) { _ in }
        let asset = AVURLAsset(url: output), generator = AVAssetImageGenerator(asset: asset)
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        var shots: [Shot] = []
        for time in times {
            let image = try await generator.image(at: CMTime(seconds: time, preferredTimescale: 600)).image
            let context = try #require(ImageFile.canvas(CGSize(width: image.width, height: image.height)))
            context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
            let bytes = try #require(context.data).assumingMemoryBound(to: UInt8.self)
            shots.append(Shot(image: image, data: Array(UnsafeBufferPointer(start: bytes, count: context.bytesPerRow * image.height)), row: context.bytesPerRow))
        }
        return (shots, try await asset.load(.duration).seconds)
    }

    private func isRed(_ c: (r: Int, g: Int, b: Int)) -> Bool { c.r > 170 && c.g < 90 && c.b < 90 }
    private func isBlue(_ c: (r: Int, g: Int, b: Int)) -> Bool { c.b > 170 && c.r < 90 && c.g < 90 }
    private func isGreen(_ c: (r: Int, g: Int, b: Int)) -> Bool { c.g > 150 && c.r < 140 && c.b < 140 }
    private func isDark(_ c: (r: Int, g: Int, b: Int)) -> Bool { max(c.r, c.g, c.b) < 40 }

    @Test func screenSitsOnTheBackgroundAndCutsChangeTheLength() async throws {
        try await makeMovie(folder.screen, width: 640, height: 360, seconds: 4)
        var project = try await folder.load(style: .init())
        #expect(project.width == 640 && project.zooms.isEmpty && !project.hasCamera)
        plain(&project)
        project.style.padding = 0.1
        project.style.aspect = .square
        project.cut(from: 1, to: 2)
        project.clips[1].speed = 2
        let (shots, duration) = try await export(project, at: [0.5])
        #expect(abs(duration - 2) < 0.1)
        #expect(shots[0].image.width == 360 && shots[0].image.height == 360)
        #expect(isDark(shots[0].color(0.02, 0.5)) && isDark(shots[0].color(0.5, 0.05)), "lề và phần dư của khung vuông là nền")
        #expect(isRed(shots[0].color(0.3, 0.5)) && isBlue(shots[0].color(0.7, 0.5)))
    }

    @Test func zoomMovesTowardItsFocusThenReturns() async throws {
        try await makeMovie(folder.screen, width: 640, height: 360, seconds: 4)
        var project = try await folder.load(style: .init())
        plain(&project)
        project.style.padding = 0
        project.zooms = [StudioZoom(start: 1, end: 3, amount: 3, focus: StudioPoint(x: 1, y: 0.5))]
        let (shots, _) = try await export(project, at: [0.1, 2, 3.9])
        #expect(isRed(shots[0].color(0.1, 0.5)) && isRed(shots[2].color(0.1, 0.5)))
        #expect(isBlue(shots[1].color(0.1, 0.5)) && isBlue(shots[1].color(0.9, 0.5)), "phóng vào mép phải thì chỉ còn nửa xanh")
    }

    @Test func cameraFollowsShapeSceneAndMirrors() async throws {
        try await makeMovie(folder.screen, width: 640, height: 360, seconds: 4)
        try await makeMovie(folder.camera, width: 640, height: 360, seconds: 4)
        var project = try await folder.load(style: .init())
        #expect(project.hasCamera)
        plain(&project)
        project.style.padding = 0
        project.style.cameraSize = 0.5
        project.style.cameraCenter = StudioPoint(x: 0.25, y: 0.5)
        project.scenes = [StudioScene(start: 2, end: 4, layout: .cameraOnly)]
        let (shots, _) = try await export(project, at: [1, 3])
        #expect(isBlue(shots[0].color(0.2, 0.5)), "webcam lật gương: nửa phải của nó nằm bên trái")
        #expect(isRed(shots[0].color(0.25 - 0.13, 0.5 - 0.23)), "góc ngoài hình tròn vẫn là màn hình")
        #expect(isBlue(shots[1].color(0.2, 0.5)) && isRed(shots[1].color(0.8, 0.5)), "chỉ webcam thì phủ kín khung")
    }

    @Test func cursorMaskTextAndCaptionsAreDrawnOnlyInTheirTime() async throws {
        try await makeMovie(folder.screen, width: 640, height: 360, seconds: 4, solid: true)
        var input = StudioInput(pointWidth: 640)
        input.moves = [.init(time: 0, x: 0.5, y: 0.5)]
        input.shapes = [.init(time: 0, cursor: 0)]
        input.cursors = [.init(width: 40, height: 40, hotX: 0, hotY: 0)]
        input.keys = [.init(time: 0.2, label: "⌘S")]
        let context = try #require(ImageFile.canvas(CGSize(width: 40, height: 40)))
        context.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 40, height: 40))
        let art = try #require(context.makeImage()), png = try #require(ScreenshotRenderer.pngData(art))
        try png.write(to: folder.cursor(0))
        try JSONEncoder().encode(input).write(to: folder.input)
        var project = try await folder.load(style: .init())
        plain(&project)
        project.style.padding = 0
        project.style.cursorSize = 1
        project.masks = [StudioMask(start: 2, end: 4, style: .highlight, origin: StudioPoint(x: 0, y: 0), size: StudioPoint(x: 0.3, y: 0.3))]
        project.cues = [TranscriptCue(startMs: 2_000, endMs: 4_000, text: "Xin chào mọi người, đây là phụ đề")]
        let (shots, _) = try await export(project, at: [0.6, 3])
        #expect(isRed(shots[0].color(0.53, 0.54)) && isGreen(shots[0].color(0.47, 0.46)), "điểm bấm nằm đúng góc trên-trái của hình con trỏ")
        let key = (0..<40).contains { !isGreen(shots[0].color(0.5, 0.86 + Double($0) * 0.0025)) }
        #expect(key, "phím tắt hiện ở phía dưới")
        #expect(isGreen(shots[0].color(0.9, 0.2)) && shots[1].color(0.9, 0.2).g < 130, "ngoài vùng làm nổi thì tối đi")
        #expect(isGreen(shots[1].color(0.1, 0.1)))
        #expect(shots[1].color(0.5, 0.92).g < 200 || shots[1].color(0.45, 0.9).g < 200)
    }

    @Test func gifExportPlaysTheWholeCut() async throws {
        try await makeMovie(folder.screen, width: 320, height: 180, seconds: 3)
        var project = try await folder.load(style: .init())
        project.cut(from: 0, to: 1)
        let gif = folder.url.appendingPathComponent("ra.gif")
        try await StudioExport.run(project: project, folder: folder, options: .init(format: .gif), to: gif) { _ in }
        let source = try #require(CGImageSourceCreateWithURL(gif as CFURL, nil))
        #expect((23...25).contains(CGImageSourceGetCount(source)), "2 giây, 12 hình mỗi giây")
    }

    /// Micro và tiếng máy ở hai track riêng: chỉnh cái này không đụng cái kia.
    @Test func microphoneAndSystemSoundKeepSeparateVolumes() async throws {
        let size = try #require(ScreenRecordDimensions(width: 64, height: 48, pointPixelScale: 1, maxEdge: 720))
        let writer = try ScreenRecordMovieWriter(url: folder.screen, dimensions: size, fps: 10, audioTracks: 2)
        let microphone = try ScreenRecordAudioMixer(), system = try ScreenRecordAudioMixer()
        var buffer: CVPixelBuffer?
        CVPixelBufferCreate(nil, size.width, size.height, kCVPixelFormatType_32BGRA, [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &buffer)
        let frame = try #require(buffer)
        for i in 0..<20 {
            let time = Double(i) / 10
            while try !writer.appendVideo(frame, at: CMTime(value: Int64(i), timescale: 10)) { try await Task.sleep(for: .milliseconds(5)) }
            try microphone.add(try tone(amplitude: 0.5), at: time, microphone: true)
            try system.add(try tone(amplitude: 0.05), at: time, microphone: false)
            for (track, mixer) in [microphone, system].enumerated() { try mixer.flush(upTo: time + 0.1, final: i == 19) { try writer.appendAudio($0, track: track) } }
        }
        #expect(await withCheckedContinuation { done in writer.finish(at: CMTime(value: 2, timescale: 1)) { done.resume(returning: $0) } } == nil)
        try JSONEncoder().encode(StudioFolder.Recording(microphone: true, systemAudio: true)).write(to: folder.recording)
        var project = try await folder.load(style: .init())
        #expect(project.hasMicrophone && project.hasSystemAudio)
        let both = try await loudness(project)
        project.microphoneVolume = 0
        let systemOnly = try await loudness(project)
        #expect(both > 0.4 && systemOnly > 0.02 && systemOnly < 0.1, "\(both) \(systemOnly)")
    }

    /// 0,1 giây âm 440 Hz.
    private func tone(amplitude: Float) throws -> CMSampleBuffer {
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1))
        let pcm = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 4_800))
        pcm.frameLength = 4_800
        for i in 0..<4_800 { pcm.floatChannelData![0][i] = amplitude * sin(Float(i) * 2 * .pi * 440 / 48_000) }
        var sample: CMSampleBuffer?
        CMAudioSampleBufferCreateWithPacketDescriptions(allocator: nil, dataBuffer: nil, dataReady: false, makeDataReadyCallback: nil, refcon: nil, formatDescription: format.formatDescription,
                                                        sampleCount: 4_800, presentationTimeStamp: .zero, packetDescriptions: nil, sampleBufferOut: &sample)
        let result = try #require(sample)
        #expect(CMSampleBufferSetDataBufferFromAudioBufferList(result, blockBufferAllocator: nil, blockBufferMemoryAllocator: nil, flags: 0, bufferList: pcm.audioBufferList) == noErr)
        return result
    }

    private func loudness(_ project: StudioProject) async throws -> Float {
        let output = folder.url.appendingPathComponent("tieng-\(UUID().uuidString).mp4")
        try await StudioExport.run(project: project, folder: folder, options: .init(shortEdge: 48, fps: 10), to: output) { _ in }
        let sound = output.deletingPathExtension().appendingPathExtension("m4a")
        try await MediaExport.audio(output, to: sound) { _ in }
        let file = try AVAudioFile(forReading: sound), pcm = try #require(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)))
        try file.read(into: pcm)
        let middle = Int(pcm.frameLength) / 4..<Int(pcm.frameLength) * 3 / 4
        return middle.map { abs(pcm.floatChannelData![0][$0]) }.max() ?? 0
    }

    @Test func missingProjectFilesFailClearly() async throws {
        await #expect(throws: (any Error).self) { try await folder.load(style: .init()) }
        try Data("hỏng".utf8).write(to: folder.project)
        await #expect(throws: ConvertFailure.self) { try await folder.load(style: .init()) }
    }
}
