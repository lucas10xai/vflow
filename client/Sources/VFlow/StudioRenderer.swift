import AppKit
@preconcurrency import AVFoundation
import CoreImage
import CoreImage.CIFilterBuiltins
import Vision
import VFlowCore

/// Mọi thứ cần để vẽ một khung hình của dự án ở một cỡ khung. Bất biến; đổi thiết lập là tạo bản mới, nên bộ xem trước và
/// bộ xuất dùng chung mà không cần khoá ngoài hai bộ đệm nhỏ.
final class StudioLook: @unchecked Sendable { // `lock` che `labels` và `segmenter`
    let project: StudioProject
    let canvas: CGSize
    let timeline: StudioTimeline
    private let motion: StudioMotion
    private let input: StudioInput?
    private let cursors: [CIImage]
    private let background: CIImage
    private let captions: [TranscriptCue]
    private let ring: CIImage?
    private let lock = NSLock()
    private var labels: [String: CIImage] = [:]
    private lazy var segmenter: VNGeneratePersonSegmentationRequest = {
        let request = VNGeneratePersonSegmentationRequest()
        request.qualityLevel = .balanced
        request.outputPixelFormat = kCVPixelFormatType_OneComponent8
        return request
    }()

    /// Hình con trỏ và đường chuyển động tốn công tính nhất, nên dùng lại từ `previous` khi phần liên quan không đổi.
    init(project: StudioProject, folder: StudioFolder, input: StudioInput?, canvas: CGSize, previous: StudioLook? = nil) {
        self.project = project
        self.canvas = canvas
        self.input = input
        timeline = project.timeline
        let style = project.style
        if let previous, previous.project.zooms == project.zooms, previous.project.style.smoothing == style.smoothing,
           previous.project.style.hidesIdleCursor == style.hidesIdleCursor { motion = previous.motion }
        else { motion = StudioMotion(input: input, zooms: project.zooms, style: style, duration: project.duration) }
        cursors = previous?.cursors ?? (input?.cursors.indices ?? 0..<0).map { CIImage(contentsOf: folder.cursor($0)) ?? CIImage.empty() }
        if let previous, previous.canvas == canvas, previous.project.style.background == style.background { background = previous.background }
        else { background = Self.makeBackground(style.background, size: canvas) }
        ring = previous?.canvas == canvas ? previous?.ring : Self.makeRing(diameter: min(canvas.width, canvas.height) * 0.09)
        captions = style.showsCaptions ? SubtitleText.split(project.cues, maxCharacters: canvas.height > canvas.width ? 44 : 84) : []
    }

    private static func makeBackground(_ background: StudioStyle.Background, size: CGSize) -> CIImage {
        let bounds = CGRect(origin: .zero, size: size), space = CGColorSpace(name: CGColorSpace.sRGB)!
        switch background {
        case .preset(let fill):
            guard let context = ImageFile.canvas(size) else { break }
            ScreenshotRenderer.drawBackground(fill, size: size, space: space, ctx: context)
            if let image = context.makeImage() { return CIImage(cgImage: image) }
        case .color(let hex):
            if let color = CIColor(color: NSColor(srgbHex: hex)) { return CIImage(color: color).cropped(to: bounds) }
        case .image(let name):
            if let image = try? ImageFile(StudioFolder.backgrounds.appendingPathComponent(name)).image { return fill(CIImage(cgImage: image), bounds) }
        }
        return CIImage(color: .black).cropped(to: bounds)
    }

    private static func makeRing(diameter: CGFloat) -> CIImage? {
        guard let context = ImageFile.canvas(CGSize(width: diameter, height: diameter), opaque: false) else { return nil }
        // Viền trắng nằm trong viền tối: thấy được trên cả nền sáng lẫn nền tối.
        let line = diameter * 0.06, area = CGRect(x: line, y: line, width: CGFloat(context.width) - line * 2, height: CGFloat(context.height) - line * 2)
        context.setFillColor(CGColor(gray: 0, alpha: 0.18))
        context.setStrokeColor(CGColor(gray: 0, alpha: 0.4))
        context.setLineWidth(line * 2)
        context.addEllipse(in: area)
        context.drawPath(using: .fillStroke)
        context.setStrokeColor(CGColor(gray: 1, alpha: 1))
        context.setLineWidth(line)
        context.strokeEllipse(in: area)
        return context.makeImage().map { CIImage(cgImage: $0) }
    }

    // MARK: Ghép

    /// `time`: giờ của bản dựng.
    func frame(screen: CIImage?, camera: CVPixelBuffer?, at time: Double) -> CIImage {
        let source = timeline.locate(time)?.source ?? 0, bounds = CGRect(origin: .zero, size: canvas)
        let scene = project.scenes.first { $0.start <= source && source < $0.end }
        var image = compose(screen: screen, camera: camera, layout: scene?.layout, at: source)
        // Hoà dần sang bố cục mới trong 0,25 giây đầu; đầu phim thì vào thẳng.
        let changed = scene?.start ?? project.scenes.map(\.end).filter { $0 <= source }.max() ?? 0
        let age = source - changed
        if changed > 0.1, age < 0.25 {
            let before = project.scenes.first { $0.start <= changed - 0.001 && changed - 0.001 < $0.end }
            if before?.layout != scene?.layout { image = Self.mix(compose(screen: screen, camera: camera, layout: before?.layout, at: source), image, age / 0.25) }
        }
        for text in project.texts where text.start <= source && source < text.end && !text.text.isEmpty {
            let size = canvas.height * text.size
            guard let label = label(text.text, fontSize: size, maxWidth: canvas.width * 0.9, boxed: false) else { continue }
            let fade = min(1, (source - text.start) / 0.25, (text.end - source) / 0.25)
            let position = CGPoint(x: canvas.width * text.center.x - label.extent.width / 2, y: canvas.height * (1 - text.center.y) - label.extent.height / 2)
            image = Self.faded(label.transformed(by: CGAffineTransform(translationX: position.x.rounded(), y: position.y.rounded())), fade).composited(over: image)
        }
        return overlayWords(on: image, at: source).cropped(to: bounds)
    }

    private func overlayWords(on base: CIImage, at source: Double) -> CIImage {
        var image = base
        let style = project.style, font = CaptionArt.fontSize(for: canvas) * style.captionScale
        let bottom = (canvas.height * (canvas.height > canvas.width ? 0.2 : 0.06)).rounded()
        var next = bottom
        let milliseconds = Int(source * 1000)
        if let cue = captions.last(where: { $0.startMs <= milliseconds && milliseconds < $0.endMs }),
           let label = label(cue.text, fontSize: font, maxWidth: canvas.width * 0.84, boxed: true) {
            let y = style.captionsOnTop ? canvas.height - label.extent.height - bottom : bottom
            image = label.transformed(by: CGAffineTransform(translationX: ((canvas.width - label.extent.width) / 2).rounded(), y: y)).composited(over: image)
            if !style.captionsOnTop { next = bottom + label.extent.height + font * 0.4 }
        }
        if style.showsKeys, let key = input?.key(at: source), let label = label(key.label, fontSize: font, maxWidth: canvas.width, boxed: true) {
            let fade = min(1, key.age / 0.08, (1.3 - key.age) / 0.2)
            image = Self.faded(label.transformed(by: CGAffineTransform(translationX: ((canvas.width - label.extent.width) / 2).rounded(), y: next)), fade).composited(over: image)
        }
        return image
    }

    private func compose(screen: CIImage?, camera: CVPixelBuffer?, layout: StudioScene.Layout?, at source: Double) -> CIImage {
        let style = project.style, bounds = CGRect(origin: .zero, size: canvas), short = min(canvas.width, canvas.height)
        let gap = short * style.padding
        var area = bounds.insetBy(dx: gap, dy: gap), image = background
        let hasCamera = camera != nil && project.hasCamera
        if layout == .cameraOnly, hasCamera, let camera { return Self.fill(person(camera), bounds) }
        if layout == .split, hasCamera, let camera {
            let space = max(gap, short * 0.02), pane: CGRect
            if canvas.width > canvas.height {
                let width = (bounds.width - space * 3) * 0.32
                pane = CGRect(x: bounds.maxX - space - width, y: space, width: width, height: bounds.height - space * 2)
                area = CGRect(x: space, y: space, width: bounds.width - space * 3 - width, height: bounds.height - space * 2)
            } else {
                let height = (bounds.height - space * 3) * 0.45
                pane = CGRect(x: space, y: space, width: bounds.width - space * 2, height: height)
                area = CGRect(x: space, y: space * 2 + height, width: bounds.width - space * 2, height: bounds.height - space * 3 - height)
            }
            image = card(Self.fill(person(camera), pane), in: pane, radius: short * max(0.02, style.corner), shadow: style.shadow, over: image)
        }
        let view = motion.viewport(at: source)
        if let screen {
            let rest = StudioLayout.fit(width: Double(project.width), height: Double(project.height), in: area)
            let frame = StudioLayout.zoomed(rest, scale: view.scale, focus: view.focus, canvas: canvas)
            let masked = masks(on: screen, at: source)
            let sized = masked.transformed(by: CGAffineTransform(translationX: -masked.extent.minX, y: -masked.extent.minY)
                .concatenating(CGAffineTransform(scaleX: frame.width / masked.extent.width, y: frame.height / masked.extent.height))
                .concatenating(CGAffineTransform(translationX: frame.minX, y: frame.minY)), highQualityDownsample: true).cropped(to: bounds)
            image = card(sized, in: frame, radius: rest.height * style.corner * view.scale, shadow: style.shadow, over: image)
            image = pointer(on: image, in: frame, at: source)
        }
        if layout == nil, style.showsCamera, hasCamera, let camera { image = bubble(camera, zoom: view.scale, over: image) }
        return image
    }

    /// Hình bo góc có bóng, đặt lên `base`.
    private func card(_ content: CIImage, in frame: CGRect, radius: CGFloat, shadow: Double, over base: CIImage) -> CIImage {
        let bounds = CGRect(origin: .zero, size: canvas)
        // Thẻ phủ kín khung thì không còn góc hay bóng nào để vẽ.
        guard !frame.insetBy(dx: radius, dy: radius).contains(bounds) else { return content.composited(over: base) }
        let shape = Self.rounded(frame, radius: radius), short = min(canvas.width, canvas.height)
        var image = base
        if shadow > 0, frame.minX > 1 || frame.minY > 1 {
            let none = CIVector(x: 0, y: 0, z: 0, w: 0)
            let dark = Self.faded(shape.applyingFilter("CIColorMatrix", parameters: ["inputRVector": none, "inputGVector": none, "inputBVector": none]), shadow * 0.7)
            image = dark.transformed(by: CGAffineTransform(translationX: 0, y: -short * 0.012)).applyingGaussianBlur(sigma: short * 0.022).cropped(to: bounds).composited(over: image)
        }
        return content.applyingFilter("CISourceInCompositing", parameters: [kCIInputBackgroundImageKey: shape]).composited(over: image)
    }

    private func masks(on screen: CIImage, at source: Double) -> CIImage {
        var image = screen
        let extent = screen.extent
        for mask in project.masks where mask.start <= source && source < mask.end {
            let area = CGRect(x: extent.minX + mask.origin.x * extent.width, y: extent.minY + (1 - mask.origin.y - mask.size.y) * extent.height,
                              width: mask.size.x * extent.width, height: mask.size.y * extent.height).intersection(extent).integral
            guard !area.isEmpty else { continue }
            switch mask.style {
            case .blur:
                image = image.cropped(to: area).clampedToExtent().applyingGaussianBlur(sigma: extent.height * 0.018).cropped(to: area).composited(over: image)
            case .pixelate:
                image = image.cropped(to: area).clampedToExtent().applyingFilter("CIPixellate", parameters: [kCIInputScaleKey: extent.height * 0.028, kCIInputCenterKey: CIVector(x: area.minX, y: area.minY)])
                    .cropped(to: area).composited(over: image)
            case .highlight:
                let fade = min(1, (source - mask.start) / 0.2, (mask.end - source) / 0.2)
                let dim = CIImage(color: CIColor(red: 0, green: 0, blue: 0, alpha: 0.6 * fade)).cropped(to: extent).composited(over: image)
                image = image.applyingFilter("CISourceInCompositing", parameters: [kCIInputBackgroundImageKey: Self.rounded(area, radius: extent.height * 0.01)]).composited(over: dim)
            }
        }
        return image
    }

    private func pointer(on base: CIImage, in frame: CGRect, at source: Double) -> CIImage {
        guard project.style.showsCursor, let input, !input.moves.isEmpty else { return base }
        let style = project.style, cursor = motion.cursor(at: source), click = input.click(at: source)
        guard (-0.01...1.01).contains(cursor.position.x), (-0.01...1.01).contains(cursor.position.y) else { return base }
        func place(_ point: StudioPoint) -> CGPoint { CGPoint(x: frame.minX + point.x * frame.width, y: frame.minY + (1 - point.y) * frame.height) }
        var image = base
        if style.showsClicks, let click, let ring {
            let progress = click.age / 0.45, scale = 0.35 + 0.65 * (1 - pow(1 - progress, 3)), at = place(StudioPoint(x: click.click.x, y: click.click.y))
            let sized = ring.transformed(by: CGAffineTransform(translationX: -ring.extent.midX, y: -ring.extent.midY).concatenating(.init(scaleX: scale, y: scale)).concatenating(.init(translationX: at.x, y: at.y)))
            image = Self.faded(sized, 1 - progress).composited(over: image)
        }
        guard let index = input.cursor(at: source), cursors.indices.contains(index), input.cursors.indices.contains(index), !cursors[index].extent.isEmpty, cursor.opacity > 0.01 else { return image }
        let art = cursors[index], shape = input.cursors[index]
        // Nhấn xuống thì con trỏ thu lại một chút rồi bật ra.
        let press = click.map { $0.age < 0.18 ? 1 - 0.18 * sin(.pi * $0.age / 0.18) : 1 } ?? 1
        let unit = frame.width / input.pointWidth * style.cursorSize * press, scale = unit * shape.width / art.extent.width, at = place(cursor.position)
        let moved = CGAffineTransform(scaleX: scale, y: scale).concatenating(.init(translationX: at.x - shape.hotX * unit, y: at.y - (shape.height - shape.hotY) * unit))
        return Self.faded(art.transformed(by: moved, highQualityDownsample: true), cursor.opacity).composited(over: image)
    }

    private func bubble(_ camera: CVPixelBuffer, zoom: Double, over base: CIImage) -> CIImage {
        let style = project.style, short = min(canvas.width, canvas.height), margin = short * 0.025
        let shrink = style.shrinksCameraOnZoom ? 1 - 0.3 * min(1, max(0, zoom - 1)) : 1
        let side = (short * style.cameraSize * shrink).rounded(), half = side / 2
        let center = CGPoint(x: min(max(canvas.width * style.cameraCenter.x, half + margin), canvas.width - half - margin),
                             y: min(max(canvas.height * (1 - style.cameraCenter.y), half + margin), canvas.height - half - margin))
        let frame = CGRect(x: center.x - half, y: center.y - half, width: side, height: side)
        let radius = style.cameraShape == .circle ? half : style.cameraShape == .rounded ? side * 0.22 : side * 0.04
        return card(Self.fill(person(camera), frame), in: frame, radius: radius, shadow: max(0.4, style.shadow), over: base)
    }

    /// Hình webcam đã lật gương và làm mờ nền theo thiết lập.
    private func person(_ buffer: CVPixelBuffer) -> CIImage {
        var image = CIImage(cvPixelBuffer: buffer)
        if project.style.blursCameraBackground, let mask = lock.withLock({ () -> CVPixelBuffer? in
            try? VNImageRequestHandler(cvPixelBuffer: buffer).perform([segmenter])
            return segmenter.results?.first?.pixelBuffer
        }) {
            let raw = CIImage(cvPixelBuffer: mask), extent = image.extent
            let sized = raw.transformed(by: CGAffineTransform(scaleX: extent.width / raw.extent.width, y: extent.height / raw.extent.height))
            image = image.applyingFilter("CIBlendWithMask", parameters: [
                kCIInputBackgroundImageKey: image.clampedToExtent().applyingGaussianBlur(sigma: extent.height * 0.022).cropped(to: extent), kCIInputMaskImageKey: sized])
        }
        guard project.style.mirrorsCamera else { return image }
        return image.transformed(by: CGAffineTransform(scaleX: -1, y: 1).concatenating(.init(translationX: image.extent.width, y: 0)))
    }

    private func label(_ text: String, fontSize: CGFloat, maxWidth: CGFloat, boxed: Bool) -> CIImage? {
        let key = "\(boxed)|\(Int(fontSize * 10))|\(Int(maxWidth))|\(text)"
        return lock.withLock {
            if let known = labels[key] { return known }
            if labels.count > 200 { labels.removeAll() }
            let image = CaptionArt.image(text, fontSize: fontSize, maxWidth: maxWidth, boxed: boxed)
            labels[key] = image
            return image
        }
    }

    // MARK: Hình cơ bản

    private static func rounded(_ frame: CGRect, radius: CGFloat) -> CIImage {
        let filter = CIFilter.roundedRectangleGenerator()
        filter.extent = frame
        filter.radius = Float(min(radius, frame.width / 2, frame.height / 2))
        filter.color = .white
        return filter.outputImage ?? CIImage(color: .white).cropped(to: frame)
    }

    /// Phủ kín `frame`, cắt phần thừa đều hai bên.
    private static func fill(_ image: CIImage, _ frame: CGRect) -> CIImage {
        let scale = max(frame.width / image.extent.width, frame.height / image.extent.height)
        return image.transformed(by: CGAffineTransform(translationX: -image.extent.midX, y: -image.extent.midY)
            .concatenating(.init(scaleX: scale, y: scale)).concatenating(.init(translationX: frame.midX, y: frame.midY)), highQualityDownsample: true).cropped(to: frame)
    }

    private static func faded(_ image: CIImage, _ opacity: Double) -> CIImage {
        guard opacity < 0.999 else { return image }
        return image.applyingFilter("CIColorMatrix", parameters: ["inputAVector": CIVector(x: 0, y: 0, z: 0, w: max(0, opacity))])
    }

    private static func mix(_ a: CIImage, _ b: CIImage, _ amount: Double) -> CIImage {
        a.applyingFilter("CIDissolveTransition", parameters: [kCIInputTargetImageKey: b, kCIInputTimeKey: amount])
    }
}

final class StudioInstruction: NSObject, AVVideoCompositionInstructionProtocol, @unchecked Sendable { // chỉ gồm hằng số
    let timeRange: CMTimeRange
    let enablePostProcessing = false
    let containsTweening = true
    let requiredSourceTrackIDs: [NSValue]?
    let passthroughTrackID = kCMPersistentTrackID_Invalid
    let look: StudioLook
    let screen: CMPersistentTrackID
    let camera: CMPersistentTrackID?

    init(look: StudioLook, duration: CMTime, screen: CMPersistentTrackID, camera: CMPersistentTrackID?) {
        self.look = look
        self.screen = screen
        self.camera = camera
        timeRange = CMTimeRange(start: .zero, duration: duration)
        requiredSourceTrackIDs = [screen, camera].compactMap { $0.map { NSNumber(value: $0) } }
    }
}

/// Cầu nối AVFoundation: xem trước và xuất cùng đi qua đây nên luôn giống nhau.
final class StudioCompositor: NSObject, AVVideoCompositing, @unchecked Sendable { // không giữ trạng thái nào
    /// Pha màu trong sRGB thay vì ánh sáng tuyến tính, để độ mờ của bóng, hộp chữ và phần làm tối đúng như con số đặt ra.
    private static let context = CIContext(options: [.cacheIntermediates: false, .name: "vflow.studio", .workingColorSpace: CGColorSpace(name: CGColorSpace.sRGB)!])
    private static let space = CGColorSpace(name: CGColorSpace.itur_709)!
    private let queue = DispatchQueue(label: "org.aios.vflow.studio.compositor", qos: .userInteractive)

    let sourcePixelBufferAttributes: [String: any Sendable]? = [kCVPixelBufferPixelFormatTypeKey as String: [kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange, kCVPixelFormatType_32BGRA]]
    let requiredPixelBufferAttributesForRenderContext: [String: any Sendable] = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]

    func renderContextChanged(_ newRenderContext: AVVideoCompositionRenderContext) {}

    func startRequest(_ request: AVAsynchronousVideoCompositionRequest) {
        queue.async {
            autoreleasepool {
                guard let instruction = request.videoCompositionInstruction as? StudioInstruction, let output = request.renderContext.newPixelBuffer() else {
                    return request.finish(with: ConvertFailure("Không dựng được khung hình."))
                }
                let screen = request.sourceFrame(byTrackID: instruction.screen).map { CIImage(cvPixelBuffer: $0) }
                let camera = instruction.camera.flatMap { request.sourceFrame(byTrackID: $0) }
                let image = instruction.look.frame(screen: screen, camera: camera, at: request.compositionTime.seconds)
                Self.context.render(image, to: output, bounds: CGRect(origin: .zero, size: instruction.look.canvas), colorSpace: Self.space)
                request.finish(withComposedVideoFrame: output)
            }
        }
    }

    /// Mỗi khung chỉ mất vài mili giây, nên làm nốt cho xong thay vì bỏ dở.
    func cancelAllPendingVideoCompositionRequests() { queue.sync {} }
}

/// Ghép các đoạn phim, tiếng và nhạc thành một bản chiếu được.
struct StudioAssembly: @unchecked Sendable { // dựng xong là không đổi nữa
    let composition: AVMutableComposition
    private let screen: CMPersistentTrackID
    private let camera: CMPersistentTrackID?
    private let microphone: CMPersistentTrackID?
    private let system: CMPersistentTrackID?
    private let music: CMPersistentTrackID?

    init(project: StudioProject, folder: StudioFolder) async throws {
        let composition = AVMutableComposition(), movie = AVURLAsset(url: folder.screen)
        func track(_ type: AVMediaType) throws -> AVMutableCompositionTrack {
            guard let track = composition.addMutableTrack(withMediaType: type, preferredTrackID: kCMPersistentTrackID_Invalid) else { throw ConvertFailure("Không dựng được phim.") }
            return track
        }
        guard let screenSource = try await movie.loadTracks(withMediaType: .video).first else { throw ConvertFailure("Bản quay không có hình.") }
        var sources: [(from: AVAssetTrack, range: CMTimeRange, to: AVMutableCompositionTrack)] = []
        func add(_ source: AVAssetTrack, _ type: AVMediaType) async throws -> CMPersistentTrackID {
            let target = try track(type)
            sources.append((source, try await source.load(.timeRange), target))
            return target.trackID
        }
        screen = try await add(screenSource, .video)
        let sounds = try await movie.loadTracks(withMediaType: .audio)
        microphone = project.hasMicrophone && !sounds.isEmpty ? try await add(sounds[0], .audio) : nil
        system = project.hasSystemAudio && sounds.count > (project.hasMicrophone ? 1 : 0) ? try await add(sounds[project.hasMicrophone ? 1 : 0], .audio) : nil
        let webcam = AVURLAsset(url: folder.camera)
        camera = if project.hasCamera, let source = try? await webcam.loadTracks(withMediaType: .video).first { try await add(source, .video) } else { nil }

        func time(_ seconds: Double) -> CMTime { CMTime(seconds: seconds, preferredTimescale: 60000) }
        var cursor = CMTime.zero
        for clip in project.clips {
            let wanted = CMTimeRange(start: time(clip.start), end: time(clip.end))
            for source in sources {
                let range = wanted.intersection(source.range)
                guard range.duration > .zero else { continue }
                try source.to.insertTimeRange(range, of: source.from, at: cursor + (range.start - wanted.start))
            }
            if clip.speed != 1 { composition.scaleTimeRange(CMTimeRange(start: cursor, duration: wanted.duration), toDuration: CMTimeMultiplyByFloat64(wanted.duration, multiplier: 1 / clip.speed)) }
            cursor = cursor + CMTimeMultiplyByFloat64(wanted.duration, multiplier: 1 / clip.speed)
        }

        if let name = project.music, let source = try? await AVURLAsset(url: folder.url.appendingPathComponent(name)).loadTracks(withMediaType: .audio).first {
            let target = try track(.audio), range = try await source.load(.timeRange), end = cursor
            var at = CMTime.zero
            while at < end, range.duration.seconds > 0.1 { // nhạc ngắn hơn phim thì lặp
                let part = CMTimeMinimum(range.duration, end - at)
                try target.insertTimeRange(CMTimeRange(start: range.start, duration: part), of: source, at: at)
                at = at + part
            }
            music = target.trackID
        } else { music = nil }
        self.composition = composition
    }

    func video(_ look: StudioLook, fps: Int) -> AVMutableVideoComposition {
        let video = AVMutableVideoComposition()
        video.customVideoCompositorClass = StudioCompositor.self
        video.renderSize = look.canvas
        video.frameDuration = CMTime(value: 1, timescale: CMTimeScale(fps))
        video.colorPrimaries = AVVideoColorPrimaries_ITU_R_709_2
        video.colorTransferFunction = AVVideoTransferFunction_ITU_R_709_2
        video.colorYCbCrMatrix = AVVideoYCbCrMatrix_ITU_R_709_2
        video.instructions = [StudioInstruction(look: look, duration: composition.duration, screen: screen, camera: camera)]
        return video
    }

    func audio(_ project: StudioProject) -> AVMutableAudioMix {
        let mix = AVMutableAudioMix(), end = composition.duration
        mix.inputParameters = [(microphone, project.microphoneVolume), (system, project.systemVolume), (music, project.musicVolume)].compactMap { id, volume in
            guard let id else { return nil }
            let parameters = AVMutableAudioMixInputParameters()
            parameters.trackID = id
            parameters.setVolume(Float(volume), at: .zero)
            if id == music, end.seconds > 3 { // nhạc nhỏ dần ở hai giây cuối
                parameters.setVolumeRamp(fromStartVolume: Float(volume), toEndVolume: 0, timeRange: CMTimeRange(start: end - CMTime(value: 2, timescale: 1), end: end))
            }
            return parameters
        }
        return mix
    }

    var hasSound: Bool { microphone != nil || system != nil || music != nil }
}

enum StudioExport {
    enum Format: String, CaseIterable, Sendable { case mp4, gif }
    struct Options: Sendable, Equatable {
        var format = Format.mp4
        var shortEdge = 1080
        var fps = 60
    }

    static func run(project: StudioProject, folder: StudioFolder, options: Options, to output: URL, progress: @escaping FileConverter.Progress) async throws {
        let assembly = try await StudioAssembly(project: project, folder: folder)
        let gif = options.format == .gif
        let look = StudioLook(project: project, folder: folder, input: folder.loadInput(), canvas: project.canvasSize(shortEdge: gif ? 720 : options.shortEdge))
        let work = FileManager.default.temporaryDirectory.appendingPathComponent("vflow-dung-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: work) }
        let movie = work.appendingPathComponent("ra.mp4")
        try await MediaExport.export(assembly.composition, preset: AVAssetExportPresetHighestQuality, to: movie,
                                     composition: assembly.video(look, fps: gif ? 24 : options.fps), audioMix: assembly.hasSound ? assembly.audio(project) : nil) { progress($0 * (gif ? 0.6 : 1)) }
        var result = movie
        if gif {
            result = work.appendingPathComponent("ra.gif")
            try await MediaExport.gif(movie, to: result) { progress(0.6 + $0 * 0.4) }
        }
        try Task.checkCancellation()
        if FileManager.default.fileExists(atPath: output.path) { _ = try FileManager.default.replaceItemAt(output, withItemAt: result) }
        else { try FileManager.default.moveItem(at: result, to: output) }
    }
}
