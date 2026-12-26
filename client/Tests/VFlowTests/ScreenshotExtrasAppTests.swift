import AppKit
import Foundation
import Testing
import UniformTypeIdentifiers
@testable import VFlow
@testable import VFlowCore

/// Ảnh nguồn tổng hợp (nền màu `bg`) ở 1 pixel/điểm; đọc pixel bằng toạ độ từ TRÊN-TRÁI.
@MainActor
private enum Img {
    static func make(_ w: Int, _ h: Int, bg: (UInt8, UInt8, UInt8) = (255, 255, 255), paint: ((CGContext) -> Void)? = nil) -> CGImage {
        let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(CGColor(red: CGFloat(bg.0) / 255, green: CGFloat(bg.1) / 255, blue: CGFloat(bg.2) / 255, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        ctx.translateBy(x: 0, y: CGFloat(h))
        ctx.scaleBy(x: 1, y: -1)
        paint?(ctx)
        return ctx.makeImage()!
    }

    static func bytes(_ image: CGImage) -> (px: [UInt8], w: Int, h: Int) {
        let w = image.width, h = image.height
        var px = [UInt8](repeating: 0, count: w * h * 4)
        let ctx = CGContext(data: &px, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        return (px, w, h)
    }

    static func at(_ b: (px: [UInt8], w: Int, h: Int), _ x: Int, _ y: Int) -> (r: Int, g: Int, b: Int) {
        let i = (y * b.w + x) * 4
        return (Int(b.px[i]), Int(b.px[i + 1]), Int(b.px[i + 2]))
    }
}

@MainActor
@Suite struct ScreenshotNewShapeRenderingTests {
    let full = ShotRect(minX: 0, minY: 0, width: 200, height: 200)

    func render(_ source: CGImage, _ shape: Annotation.Shape, color: ShotColor = .red, width: StrokeWidth = .medium) -> (px: [UInt8], w: Int, h: Int) {
        let out = ScreenshotRenderer.export(source: source, scale: 1, selection: full,
                                            annotations: [Annotation(shape: shape, color: color, width: width)])!
        return Img.bytes(out)
    }

    @Test func redactIsSolidBlackAndHidesWhatIsUnderneath() {
        // Nền có chữ đen mảnh trên trắng: sau khi che, mọi pixel trong khung phải đen ĐẶC (mosaic thì không đảm bảo thế).
        let src = Img.make(200, 200) { c in
            c.setFillColor(CGColor(gray: 0.1, alpha: 1))
            for x in stride(from: 40, to: 160, by: 6) { c.fill(CGRect(x: x, y: 60, width: 2, height: 30)) }
        }
        let b = render(src, .redact(ShotRect(minX: 30, minY: 50, width: 140, height: 50)))
        for (x, y) in [(31, 51), (100, 75), (168, 98), (60, 62), (63, 80)] {
            let p = Img.at(b, x, y)
            #expect(p.r == 0 && p.g == 0 && p.b == 0, "pixel (\(x),\(y)) = \(p)")
        }
        let outside = Img.at(b, 10, 10)
        #expect(outside.r == 255 && outside.g == 255)
    }

    @Test func stepMarkerIsAFilledCircleWithAWhiteNumber() {
        let b = render(Img.make(200, 200), .step(number: 3, center: ShotPoint(x: 100, y: 100)))
        let rim = Img.at(b, 100 + 12, 100)       // trong bán kính (14) nhưng ngoài chữ
        #expect(rim.r > 200 && rim.g < 90 && rim.b < 90, "viền/nền vòng phải đỏ: \(rim)")
        let outside = Img.at(b, 100 + 24, 100)
        #expect(outside.r == 255 && outside.g == 255 && outside.b == 255)
        // Có pixel trắng (chữ số) NẰM TRONG vòng.
        var whiteInside = 0
        for y in 92...108 { for x in 92...108 { let p = Img.at(b, x, y); if p.r > 230 && p.g > 230 && p.b > 230 { whiteInside += 1 } } }
        #expect(whiteInside > 8, "thiếu chữ số trắng trong vòng: \(whiteInside)")
    }

    @Test func highlighterMultipliesSoTextBeneathStaysReadable() {
        let src = Img.make(200, 200) { c in
            c.setFillColor(CGColor(gray: 0, alpha: 1))
            c.fill(CGRect(x: 90, y: 90, width: 20, height: 20)) // "chữ" đen
        }
        let pts = (0...20).map { ShotPoint(x: 40 + Double($0) * 6, y: 100) }
        let b = render(src, .highlight(pts), color: .yellow)
        let onText = Img.at(b, 100, 100)
        #expect(onText.r < 40 && onText.g < 40 && onText.b < 40, "chữ đen phải vẫn đen dưới bút dạ: \(onText)")
        let onPaper = Img.at(b, 60, 100)
        #expect(onPaper.b < 150 && onPaper.r > 200 && onPaper.g > 170, "nền trắng phải ngả vàng: \(onPaper)")
        let far = Img.at(b, 100, 150)
        #expect(far.r == 255 && far.g == 255 && far.b == 255)
    }

    @Test func curvedArrowBowsAwayFromTheStraightLine() {
        let b = render(Img.make(200, 200), .curvedArrow(from: ShotPoint(x: 20, y: 100), to: ShotPoint(x: 180, y: 100)), width: .large)
        func isRed(_ p: (r: Int, g: Int, b: Int)) -> Bool { p.r > 200 && p.g < 120 && p.b < 120 }
        #expect(!isRed(Img.at(b, 100, 100)), "giữa đoạn thẳng không được có nét — mũi tên phải cong")
        var offLine = 0
        for y in 0..<200 where abs(y - 100) > 6 { if isRed(Img.at(b, 100, y)) { offLine += 1 } }
        #expect(offLine > 0, "không thấy nét cong lệch khỏi đường thẳng")
        #expect(isRed(Img.at(b, 20, 100)) || isRed(Img.at(b, 22, 100)) || (0..<200).contains { isRed(Img.at(b, 22, $0)) })
    }
}

@MainActor
@Suite struct ScreenshotDragOutTests {
    func model() -> ScreenshotModel {
        let image = Img.make(200, 120, bg: (30, 120, 220))
        let shot = DisplayShot(image: image, scale: 2, size: CGSize(width: 100, height: 60),
                               appKitFrame: NSRect(x: 0, y: 0, width: 100, height: 60), quartzOrigin: ShotPoint(x: 0, y: 0))
        let m = ScreenshotModel(shots: [shot], windows: [])
        m.activeDisplay = 0
        m.selection = ShotRect(minX: 10, minY: 10, width: 50, height: 30)
        return m
    }

    @Test func dragProviderYieldsDecodablePNGOfTheSelection() async throws {
        let provider = model().makeDragProvider()
        let data: Data = try await withCheckedThrowingContinuation { cont in
            _ = provider.loadDataRepresentation(forTypeIdentifier: UTType.png.identifier) { d, e in
                if let d { cont.resume(returning: d) } else { cont.resume(throwing: e ?? CocoaError(.fileReadUnknown)) }
            }
        }
        let rep = try #require(NSBitmapImageRep(data: data))
        #expect(rep.pixelsWide == 100 && rep.pixelsHigh == 60) // 50×30 điểm × 2
    }

    @Test func dragFileIsPrivateAndCleanedUp() async throws {
        defer { ScreenshotDragStaging.cleanup() }
        let provider = model().makeDragProvider()
        let url: URL = try await withCheckedThrowingContinuation { cont in
            _ = provider.loadFileRepresentation(forTypeIdentifier: UTType.png.identifier) { u, e in
                guard let u else { cont.resume(throwing: e ?? CocoaError(.fileReadUnknown)); return }
                // Hệ thống xoá bản của nó sau callback ⇒ sao chép ra nơi khác để kiểm.
                let copy = FileManager.default.temporaryDirectory.appendingPathComponent("drag-check-\(UUID().uuidString).png")
                try? FileManager.default.copyItem(at: u, to: copy)
                cont.resume(returning: copy)
            }
        }
        defer { try? FileManager.default.removeItem(at: url) }
        #expect(NSBitmapImageRep(data: try Data(contentsOf: url)) != nil)
        let dir = ScreenshotDragStaging.directory
        let mode = (try FileManager.default.attributesOfItem(atPath: dir.path)[.posixPermissions] as? NSNumber)?.intValue
        #expect(mode == 0o700)
        ScreenshotDragStaging.cleanup()
        #expect(!FileManager.default.fileExists(atPath: dir.path))
    }
}

@MainActor
@Suite struct ScreenshotVisionOCRTests {
    @Test func readsTheCompleteHTTPSPayloadFromASyntheticQR() async throws {
        let payload = "https://example.org/docs?from=qr#first"
        let image = try #require(ScreenshotDemo.qrImage(payload))
        let result = try await ScreenshotOCR.codes(image)
        #expect(result.payloads == [payload])
        #expect(result.unreadable == 0)
    }

    /// Vẽ chữ thật (không phải ảnh mẫu giả) rồi cho Vision đọc — kiểm chuỗi OCR chạy được trên máy này.
    func textImage(_ lines: [String]) -> CGImage {
        let w = 1000, h = 100 * lines.count + 40
        let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(CGColor(gray: 1, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
        let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 48), .foregroundColor: NSColor.black]
        for (i, s) in lines.enumerated() {
            (s as NSString).draw(at: NSPoint(x: 30, y: h - 100 * (i + 1)), withAttributes: attrs)
        }
        NSGraphicsContext.restoreGraphicsState()
        return ctx.makeImage()!
    }

    @Test func readsPrintedTextOnThisMachine() async throws {
        let r = try await ScreenshotOCR.analyze(textImage(["Invoice 2024 total 1500", "Nguyễn Văn Nghĩa — Hà Nội"]), detectSensitive: false)
        print("VISION_OCR_OUTPUT: \(r.text.replacingOccurrences(of: "\n", with: " ⏎ "))")
        #expect(r.text.contains("2024"))
        #expect(r.text.localizedCaseInsensitiveContains("invoice"))
        #expect(r.text.contains("Nguy")) // phần dấu tiếng Việt in ra ở dòng trên để người đọc xem độ chính xác thật
        #expect(!r.boxes.isEmpty)
    }

    @Test func flagsSensitiveStringsWithBoxesInsideTheImage() async throws {
        let r = try await ScreenshotOCR.analyze(textImage(["Email: an.nguyen@example.com", "Card 4111 1111 1111 1111"]), detectSensitive: true)
        print("VISION_OCR_SENSITIVE: \(r.masks.map { "\($0.kind)" }) text=\(r.text.replacingOccurrences(of: "\n", with: " ⏎ "))")
        #expect(!r.masks.isEmpty)
        for m in r.masks { #expect(m.x >= 0 && m.y >= 0 && m.x + m.width <= 1.0001 && m.y + m.height <= 1.0001 && m.width > 0 && m.height > 0) }
    }
}
