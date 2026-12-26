import AppKit
import Foundation
import Testing
@testable import VFlow
@testable import VFlowCore

/// Xuất ảnh chụp là phần người dùng thấy cuối cùng (sao chép/lưu): kiểm TRỰC TIẾP trên pixel, bằng ảnh nguồn tổng
/// hợp — không chụp màn hình thật, không hiện cửa sổ nào.
@MainActor
@Suite struct ScreenshotRendererTests {
    struct Pixel { var r: Int, g: Int, b: Int, a: Int }

    /// Ảnh nguồn `wPt × hPt` điểm ở `scale` pixel/điểm, nền trắng; `paint` vẽ bằng toạ độ ĐIỂM góc TRÊN-TRÁI.
    func makeSource(wPt: Int, hPt: Int, scale: Int, paint: (CGContext) -> Void) -> CGImage {
        let ctx = CGContext(data: nil, width: wPt * scale, height: hPt * scale, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(CGColor(gray: 1, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: wPt * scale, height: hPt * scale))
        ctx.translateBy(x: 0, y: CGFloat(hPt * scale))
        ctx.scaleBy(x: CGFloat(scale), y: -CGFloat(scale))
        paint(ctx)
        return ctx.makeImage()!
    }

    /// Pixel tại cột `x`, hàng `y` TÍNH TỪ TRÊN.
    func pixel(_ img: CGImage, _ x: Int, _ y: Int) -> Pixel {
        let w = img.width, h = img.height
        var data = [UInt8](repeating: 0, count: w * h * 4)
        let ctx = CGContext(data: &data, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h))
        let i = (y * w + x) * 4
        return Pixel(r: Int(data[i]), g: Int(data[i + 1]), b: Int(data[i + 2]), a: Int(data[i + 3]))
    }

    func isWhite(_ p: Pixel) -> Bool { p.r > 250 && p.g > 250 && p.b > 250 }
    func isRed(_ p: Pixel) -> Bool { p.r > 220 && p.g < 90 && p.b < 90 }
    func isBlue(_ p: Pixel) -> Bool { p.b > 200 && p.r < 60 }

    func blueBlockSource() -> CGImage {
        makeSource(wPt: 200, hPt: 100, scale: 2) { ctx in
            ctx.setFillColor(CGColor(srgbRed: 0, green: 0, blue: 1, alpha: 1))
            ctx.fill(CGRect(x: 50, y: 20, width: 50, height: 20)) // điểm (50…100, 20…40)
        }
    }

    @Test func exportCropsTheSelectionAtFullRetinaResolution() throws {
        let src = blueBlockSource()
        let out = try #require(ScreenshotRenderer.export(source: src, scale: 2, selection: ShotRect(minX: 40, minY: 10, width: 100, height: 60), annotations: []))
        #expect(out.width == 200 && out.height == 120, "100×60 điểm ở 2x ⇒ 200×120 pixel, không bị thu nhỏ")
        // Khối xanh (50,20) điểm ⇒ pixel xuất ra ((50−40)·2, (20−10)·2) = (20, 20).
        #expect(isBlue(pixel(out, 21, 21)))
        #expect(isWhite(pixel(out, 5, 5)))
        #expect(isWhite(pixel(out, 19, 21)), "ngay TRƯỚC mép khối xanh vẫn trắng — cắt không lệch")
    }

    @Test func rectangleAnnotationLandsExactlyWhereItsPointsSayAndLeavesTheInsideUntouched() throws {
        let src = blueBlockSource()
        let rect = Annotation(shape: .rectangle(ShotRect(minX: 120, minY: 30, width: 40, height: 30)), color: .red, width: .medium)
        let out = try #require(ScreenshotRenderer.export(source: src, scale: 2, selection: ShotRect(minX: 100, minY: 10, width: 100, height: 80), annotations: [rect]))
        // Cạnh trái hình chữ nhật ở x = 120 điểm ⇒ pixel (120−100)·2 = 40; giữa cạnh y = 45 điểm ⇒ (45−10)·2 = 70. Nét 4 điểm = 8 pixel.
        #expect(isRed(pixel(out, 40, 70)))
        #expect(isRed(pixel(out, 37, 70)) && isRed(pixel(out, 43, 70)), "nét dày 8 pixel, canh giữa cạnh")
        #expect(isWhite(pixel(out, 60, 70)), "bên trong hình chữ nhật không bị tô")
        #expect(isWhite(pixel(out, 20, 70)), "bên ngoài cũng không")
    }

    @Test func annotationsOutsideTheSelectionAreClippedAway() throws {
        let src = blueBlockSource()
        let outside = Annotation(shape: .rectangle(ShotRect(minX: 0, minY: 0, width: 30, height: 30)), color: .red, width: .large)
        let out = try #require(ScreenshotRenderer.export(source: src, scale: 2, selection: ShotRect(minX: 60, minY: 50, width: 80, height: 40), annotations: [outside]))
        for (x, y) in [(0, 0), (10, 10), (60, 30), (159, 79)] { #expect(isWhite(pixel(out, x, y)), "(\(x), \(y))") }
    }

    @Test func mosaicTurnsAnEdgeIntoOneFlatBlockAndLeavesTheRestSharp() throws {
        // Nửa trái đen, nửa phải trắng, ranh giới ở x = 100 điểm.
        let src = makeSource(wPt: 200, hPt: 100, scale: 2) { ctx in
            ctx.setFillColor(CGColor(gray: 0, alpha: 1))
            ctx.fill(CGRect(x: 0, y: 0, width: 100, height: 100))
        }
        // Ô đầu tiên phủ x 89…111 điểm (pixel 178…222): ranh giới đen/trắng (x = 100 điểm = pixel 200) nằm GIỮA ô.
        let mosaic = Annotation(shape: .mosaic(ShotRect(minX: 89, minY: 20, width: 44, height: 40)), color: .red, width: .large) // ô 22 điểm
        let out = try #require(ScreenshotRenderer.export(source: src, scale: 2, selection: ShotRect(minX: 0, minY: 0, width: 200, height: 100), annotations: [mosaic]))
        let a = pixel(out, 190, 60), b = pixel(out, 210, 60)
        #expect(abs(a.r - b.r) <= 2, "cùng một ô ⇒ cùng một màu (a=\(a.r), b=\(b.r))")
        #expect(a.r > 90 && a.r < 165, "nửa đen nửa trắng ⇒ xám trung bình, không còn đen/trắng thuần (\(a.r))")
        #expect(pixel(out, 150, 60).r == 0, "ngoài vùng làm mờ vẫn đen sắc nét")
        #expect(pixel(out, 330, 60).r == 255, "ngoài vùng làm mờ vẫn trắng sắc nét")
    }

    @Test func arrowFillsItsHeadAndDrawsAShaft() throws {
        let src = makeSource(wPt: 200, hPt: 100, scale: 1) { _ in }
        let arrow = Annotation(shape: .arrow(from: ShotPoint(x: 20, y: 50), to: ShotPoint(x: 180, y: 50)), color: .red, width: .medium)
        let out = try #require(ScreenshotRenderer.export(source: src, scale: 1, selection: ShotRect(minX: 0, minY: 0, width: 200, height: 100), annotations: [arrow]))
        #expect(isRed(pixel(out, 80, 50)), "thân mũi tên")
        #expect(isRed(pixel(out, 172, 50)), "đầu mũi tên đặc")
        #expect(isRed(pixel(out, 165, 54)), "cánh đầu mũi tên rộng hơn thân (thân chỉ dày 4 pixel quanh y = 50, nên y = 54 chỉ đỏ nếu là đầu mũi tên)")
        #expect(isWhite(pixel(out, 60, 70)))
    }

    @Test func penStrokeFollowsItsPoints() throws {
        let src = makeSource(wPt: 100, hPt: 100, scale: 1) { _ in }
        let pen = Annotation(shape: .pen([ShotPoint(x: 10, y: 50), ShotPoint(x: 50, y: 50), ShotPoint(x: 90, y: 50)]), color: .red, width: .medium)
        let out = try #require(ScreenshotRenderer.export(source: src, scale: 1, selection: ShotRect(minX: 0, minY: 0, width: 100, height: 100), annotations: [pen]))
        #expect(isRed(pixel(out, 50, 50)) && isRed(pixel(out, 30, 50)))
        #expect(isWhite(pixel(out, 50, 80)))
    }

    @Test func emptyOrOutOfImageSelectionProducesNoImage() {
        let src = blueBlockSource()
        #expect(ScreenshotRenderer.export(source: src, scale: 2, selection: ShotRect(minX: 500, minY: 500, width: 10, height: 10), annotations: []) == nil)
    }

    @Test func pngDataRoundTripsToTheSameSize() throws {
        let src = blueBlockSource()
        let out = try #require(ScreenshotRenderer.export(source: src, scale: 2, selection: ShotRect(minX: 0, minY: 0, width: 100, height: 50), annotations: []))
        let png = try #require(ScreenshotRenderer.pngData(out))
        let rep = try #require(NSBitmapImageRep(data: png))
        #expect(rep.pixelsWide == 200 && rep.pixelsHigh == 100)
    }

    @Test func modelRendersOnlyOnceASelectionExistsOnTheActiveDisplay() throws {
        let src = blueBlockSource()
        let shot = DisplayShot(image: src, scale: 2, size: CGSize(width: 200, height: 100), appKitFrame: NSRect(x: 0, y: 0, width: 200, height: 100),
                               quartzOrigin: ShotPoint(x: 0, y: 0))
        let m = ScreenshotModel(shots: [shot], windows: [])
        #expect(m.renderResult() == nil)
        m.activeDisplay = 0
        m.selection = ShotRect(minX: 0, minY: 0, width: 100, height: 50)
        #expect(m.renderResult()?.width == 200)
        m.commit(.rectangle(ShotRect(minX: 5, minY: 5, width: 20, height: 20)))
        #expect(m.annotations.count == 1)
        m.undo()
        #expect(m.annotations.isEmpty && m.canRedo)
    }

    @Test func hoveringPicksTheTopWindowInLocalCoordinatesOfThatDisplay() {
        // Màn hình thứ hai nằm bên phải, gốc Quartz (1000, 0).
        let src = blueBlockSource()
        let shot = DisplayShot(image: src, scale: 2, size: CGSize(width: 200, height: 100), appKitFrame: NSRect(x: 1000, y: 0, width: 200, height: 100),
                               quartzOrigin: ShotPoint(x: 1000, y: 0))
        let win = WindowInfo(id: 1, ownerPID: 7, layer: 0, alpha: 1, frame: ShotRect(minX: 1050, minY: 20, width: 100, height: 60))
        let m = ScreenshotModel(shots: [shot], windows: [win])
        m.updateHover(display: 0, at: ShotPoint(x: 60, y: 40)) // toàn cục (1060, 40) nằm trong cửa sổ
        #expect(m.hover == ShotRect(minX: 50, minY: 20, width: 100, height: 60))
        #expect(m.hoverDisplay == 0)
        m.updateHover(display: 0, at: ShotPoint(x: 5, y: 5))
        #expect(m.hover == nil && m.hoverDisplay == nil, "rời cửa sổ ⇒ bỏ viền")
    }

    @Test func spotlightKeepsOnlyItsHoleBrightAndLeavesBackdropUntouched() throws {
        let source = makeSource(wPt: 80, hPt: 60, scale: 2) { _ in }
        let selection = ShotRect(minX: 10, minY: 10, width: 60, height: 40)
        let hole = ShotRect(minX: 25, minY: 20, width: 20, height: 20)
        let a = Annotation(shape: .spotlight(hole), color: .black, width: .medium)
        let backdrop = ScreenshotBackdrop(fill: .paper, aspect: .square, margin: 8, corner: 0, shadow: false)
        let original = try #require(ScreenshotRenderer.export(source: source, scale: 2, selection: selection, annotations: [], backdrop: backdrop))
        let image = try #require(ScreenshotRenderer.export(source: source, scale: 2, selection: selection, annotations: [a], backdrop: backdrop))
        #expect(image.width == 152 && image.height == 152)
        #expect(isWhite(pixel(image, 65, 70)))
        #expect(pixel(image, 25, 50).r < 100)
        #expect(pixel(image, 4, 4).r == pixel(original, 4, 4).r)
    }

    @Test func backgroundKeepsNativeImagePixelsAndRoundsOnlyItsCorners() throws {
        let source = makeSource(wPt: 40, hPt: 20, scale: 2) { ctx in
            ctx.setFillColor(ScreenshotRenderer.cgColor(.red))
            ctx.fill(CGRect(x: 19, y: 0, width: 1, height: 20))
        }
        let selection = ShotRect(minX: 0, minY: 0, width: 40, height: 20)
        let backdrop = ScreenshotBackdrop(fill: .ink, margin: 8, corner: 5, shadow: false)
        let image = try #require(ScreenshotRenderer.export(source: source, scale: 2, selection: selection, annotations: [], backdrop: backdrop))
        #expect(image.width == 112 && image.height == 72)
        #expect(isRed(pixel(image, 54, 36)) && isRed(pixel(image, 55, 36)))
        #expect(isWhite(pixel(image, 53, 36)) && isWhite(pixel(image, 56, 36)))
        #expect(pixel(image, 16, 16).r < 70)
    }

    @Test func translatedTextCoversItsOwnBoxAndCannotDrawOverRedaction() throws {
        let source = makeSource(wPt: 180, hPt: 110, scale: 2) { _ in }
        let selection = ShotRect(minX: 5, minY: 7, width: 160, height: 95)
        let textBox = ShotRect(minX: 20, minY: 15, width: 80, height: 16)
        let translated = Annotation(shape: .translatedText("Một dòng dịch dài hơn vị trí chữ gốc", rect: textBox),
                                    color: .white, width: .medium)
        let masked = Annotation(shape: .redact(ShotRect(minX: 20, minY: 19, width: 18, height: 6)), color: .black, width: .medium)
        let image = try #require(ScreenshotRenderer.export(source: source, scale: 2, selection: selection, annotations: [masked, translated]))
        #expect(isWhite(pixel(image, 29, 16)))
        #expect(pixel(image, 184, 17).r < 60)
        #expect(pixel(image, 35, 24).r == 0)
        #expect((20..<44).contains { y in (72..<180).contains { x in pixel(image, x, y).r > 170 } })
    }

    @Test func editingDocumentRebasesCropAndKeepsSourceRedactedInFlattenedOutput() throws {
        let source = makeSource(wPt: 50, hPt: 40, scale: 2) { ctx in
            ctx.setFillColor(ScreenshotRenderer.cgColor(.blue))
            ctx.fill(CGRect(x: 20, y: 12, width: 6, height: 6))
        }
        let shot = DisplayShot(image: source, scale: 2, size: CGSize(width: 50, height: 40),
                               appKitFrame: CGRect(x: 0, y: 0, width: 50, height: 40), quartzOrigin: ShotPoint(x: 0, y: 0))
        let model = ScreenshotModel(shots: [shot], windows: [])
        model.activeDisplay = 0
        model.selection = ShotRect(minX: 16.3, minY: 6.5, width: 20, height: 18)
        model.commit(.redact(ShotRect(minX: 20, minY: 12, width: 6, height: 6)))
        let edit = try #require(model.editSource())
        let document = try ScreenshotDocument.decode(edit.document().encode())
        #expect(document.annotations[0].shape == .redact(ShotRect(minX: 4, minY: 5.5, width: 6, height: 6)))
        let flattened = try #require(model.renderResult())
        #expect(isBlue(pixel(edit.image, 11, 14)))
        #expect(pixel(flattened, 11, 14).b == 0)

        model.commit(.mosaic(ShotRect(minX: 30, minY: 12, width: 3, height: 3)))
        let analysis = try #require(model.analysisImage())
        #expect(pixel(analysis, 11, 14).b == 0)
        #expect(isWhite(pixel(edit.image, 30, 14)))
        #expect(pixel(analysis, 30, 14).b == 0, "OCR/dịch không được nhận pixel gốc trong mosaic")
    }

    // MARK: chữ — ô nhập và chữ đã chốt phải nằm CÙNG chỗ

    final class FlippedView: NSView { override var isFlipped: Bool { true } }

    /// Hộp bao (điểm, gốc trên-trái) của các pixel đủ đậm (alpha > 200 — bỏ bóng đổ mờ).
    func inkBox(_ rep: NSBitmapImageRep, pointsWide: CGFloat) -> CGRect? {
        let s = CGFloat(rep.pixelsWide) / pointsWide
        var minX = Int.max, minY = Int.max, maxX = -1, maxY = -1
        for y in 0..<rep.pixelsHigh {
            for x in 0..<rep.pixelsWide {
                guard let c = rep.colorAt(x: x, y: y), c.alphaComponent > 0.8 else { continue }
                minX = min(minX, x); maxX = max(maxX, x); minY = min(minY, y); maxY = max(maxY, y)
            }
        }
        guard maxX >= 0 else { return nil }
        return CGRect(x: CGFloat(minX) / s, y: CGFloat(minY) / s, width: CGFloat(maxX - minX + 1) / s, height: CGFloat(maxY - minY + 1) / s)
    }

    @Test func committedTextLandsWhereTheEditingFieldShowedIt() throws {
        for width in StrokeWidth.allCases {
            let fs = CGFloat(width.fontSize)
            // 1) Ô nhập đúng như lúc gõ thật (`makeTextField`), màu đen để đo.
            let container = FlippedView(frame: NSRect(x: 0, y: 0, width: 400, height: 120))
            let field = ScreenshotCanvasView.makeTextField(at: ShotPoint(x: 22, y: 32), width: width, color: .black)
            field.frame.size.width = 300
            field.stringValue = "HEI"
            container.addSubview(field)
            let fieldRep = try #require(container.bitmapImageRepForCachingDisplay(in: container.bounds))
            container.cacheDisplay(in: container.bounds, to: fieldRep)
            let fieldInk = try #require(inkBox(fieldRep, pointsWide: 400))

            // 2) Chữ đã chốt, vẽ bằng bộ vẽ xuất ảnh tại gốc do `annotationOrigin` tính từ chính ô nhập.
            let origin = ScreenshotCanvasView.annotationOrigin(for: field)
            let ctx = CGContext(data: nil, width: 400, height: 120, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            ctx.translateBy(x: 0, y: 120)
            ctx.scaleBy(x: 1, y: -1)
            ScreenshotRenderer.drawText("HEI", at: origin, color: .black, fontSize: fs, in: ctx)
            let committedRep = NSBitmapImageRep(cgImage: ctx.makeImage()!)
            let committedInk = try #require(inkBox(committedRep, pointsWide: 400))

            #expect(abs(fieldInk.minX - committedInk.minX) <= 1, "\(width): lệch ngang \(fieldInk.minX) vs \(committedInk.minX)")
            #expect(abs(fieldInk.minY - committedInk.minY) <= 1, "\(width): lệch dọc \(fieldInk.minY) vs \(committedInk.minY)")
            #expect(abs(fieldInk.width - committedInk.width) <= 1, "\(width): khác bề rộng chữ")
        }
    }
}
