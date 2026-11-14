import AppKit
import VFlowCore

/// Vẽ chú thích và xuất ảnh chụp. MỘT bộ vẽ dùng chung cho cả khung xem trực tiếp (NSView, toạ độ góc trên-trái,
/// y xuống) lẫn bitmap xuất ra — nên ảnh lưu/sao chép giống hệt những gì thấy trên màn hình. Mọi hàm nhận ngữ cảnh
/// ĐÃ ở hệ toạ độ "điểm màn hình" góc trên-trái (xem `export` cho phép biến đổi sang pixel).
enum ScreenshotRenderer {
    static func cgColor(_ c: ShotColor, alpha: CGFloat = 1) -> CGColor {
        CGColor(srgbRed: c.rgb.r, green: c.rgb.g, blue: c.rgb.b, alpha: alpha)
    }

    static func nsColor(_ c: ShotColor) -> NSColor {
        NSColor(srgbRed: c.rgb.r, green: c.rgb.g, blue: c.rgb.b, alpha: 1)
    }

    static func cgRect(_ r: ShotRect) -> CGRect { CGRect(x: r.minX, y: r.minY, width: r.width, height: r.height) }

    /// Vẽ ảnh ĐÚNG CHIỀU vào `rect` trong ngữ cảnh toạ độ góc trên-trái (y xuống), nơi `CGContext.draw` thường
    /// lật ngược ảnh.
    static func drawUpright(_ image: CGImage, in rect: CGRect, ctx: CGContext) {
        ctx.saveGState()
        ctx.translateBy(x: rect.minX, y: rect.maxY)
        ctx.scaleBy(x: 1, y: -1)
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: rect.width, height: rect.height))
        ctx.restoreGState()
    }

    // MARK: chú thích

    /// `source` + `scale` (pixel/điểm) của MÀN HÌNH gốc — chỉ mosaic cần để lấy lại pixel bên dưới.
    static func draw(_ annotations: [Annotation], in ctx: CGContext, source: CGImage, scale: CGFloat) {
        for a in annotations { draw(a, in: ctx, source: source, scale: scale) }
    }

    static func draw(_ a: Annotation, in ctx: CGContext, source: CGImage, scale: CGFloat) {
        let w = CGFloat(a.width.lineWidth)
        ctx.saveGState()
        defer { ctx.restoreGState() }
        ctx.setStrokeColor(cgColor(a.color))
        ctx.setFillColor(cgColor(a.color))
        ctx.setLineWidth(w)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        switch a.shape {
        case .rectangle(let r):
            ctx.stroke(cgRect(r))
        case .ellipse(let r):
            ctx.strokeEllipse(in: cgRect(r))
        case .arrow(let from, let to):
            guard let g = ArrowGeometry.make(from: from, to: to, lineWidth: Double(w)) else { return }
            ctx.move(to: CGPoint(x: g.tail.x, y: g.tail.y))
            ctx.addLine(to: CGPoint(x: g.shaftEnd.x, y: g.shaftEnd.y))
            ctx.strokePath()
            ctx.move(to: CGPoint(x: g.tip.x, y: g.tip.y))
            ctx.addLine(to: CGPoint(x: g.left.x, y: g.left.y))
            ctx.addLine(to: CGPoint(x: g.right.x, y: g.right.y))
            ctx.closePath()
            ctx.fillPath()
        case .curvedArrow(let from, let to):
            guard let g = CurvedArrowGeometry.make(from: from, to: to, lineWidth: Double(w)) else { return }
            ctx.move(to: CGPoint(x: g.tail.x, y: g.tail.y))
            ctx.addQuadCurve(to: CGPoint(x: g.shaftEnd.x, y: g.shaftEnd.y), control: CGPoint(x: g.control.x, y: g.control.y))
            ctx.strokePath()
            ctx.move(to: CGPoint(x: g.tip.x, y: g.tip.y))
            ctx.addLine(to: CGPoint(x: g.left.x, y: g.left.y))
            ctx.addLine(to: CGPoint(x: g.right.x, y: g.right.y))
            ctx.closePath()
            ctx.fillPath()
        case .pen(let pts):
            guard pts.count >= 2 else { return }
            ctx.addPath(smoothPath(pts))
            ctx.strokePath()
        case .highlight(let pts):
            guard pts.count >= 2 else { return }
            // Nhân màu + nửa trong suốt: nền sáng ra màu dạ, chữ tối bên dưới vẫn đọc được như bút dạ thật.
            ctx.setBlendMode(.multiply)
            ctx.setAlpha(0.75)
            ctx.setLineWidth(CGFloat(a.width.highlightWidth))
            ctx.setLineCap(.butt)
            ctx.addPath(smoothPath(pts))
            ctx.strokePath()
        case .text(let s, let origin):
            drawText(s, at: origin, color: a.color, fontSize: CGFloat(a.width.fontSize), in: ctx)
        case .step(let number, let center):
            let radius = CGFloat(StepMarker.radius(for: a.width))
            ctx.fillEllipse(in: CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2))
            drawCenteredNumber(number, at: center, radius: radius, color: StepMarker.textColor(on: a.color), in: ctx)
        case .mosaic(let r):
            drawMosaic(rect: cgRect(r), block: CGFloat(a.width.mosaicBlock), source: source, scale: scale, in: ctx)
        case .redact(let r):
            ctx.setFillColor(CGColor(gray: 0, alpha: 1)) // khối đen ĐẶC, không trong suốt
            ctx.fill(cgRect(r))
        }
    }

    /// Số bước ở giữa vòng tròn.
    static func drawCenteredNumber(_ n: Int, at c: ShotPoint, radius: CGFloat, color: ShotColor, in ctx: CGContext) {
        let fs = CGFloat(StepMarker.fontSize(number: n, radius: Double(radius)))
        let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: fs, weight: .bold), .foregroundColor: nsColor(color)]
        let s = "\(n)" as NSString
        let size = s.size(withAttributes: attrs)
        let gc = NSGraphicsContext(cgContext: ctx, flipped: true)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = gc
        s.draw(at: NSPoint(x: c.x - size.width / 2, y: c.y - size.height / 2), withAttributes: attrs)
        NSGraphicsContext.restoreGraphicsState()
    }

    /// Nét bút mượt: đi qua trung điểm các đoạn, điểm thật làm điểm điều khiển (đường cong bậc hai).
    static func smoothPath(_ pts: [ShotPoint]) -> CGPath {
        let path = CGMutablePath()
        path.move(to: CGPoint(x: pts[0].x, y: pts[0].y))
        if pts.count == 2 {
            path.addLine(to: CGPoint(x: pts[1].x, y: pts[1].y))
            return path
        }
        for i in 1..<(pts.count - 1) {
            let mid = CGPoint(x: (pts[i].x + pts[i + 1].x) / 2, y: (pts[i].y + pts[i + 1].y) / 2)
            path.addQuadCurve(to: mid, control: CGPoint(x: pts[i].x, y: pts[i].y))
        }
        path.addLine(to: CGPoint(x: pts[pts.count - 1].x, y: pts[pts.count - 1].y))
        return path
    }

    static func textAttributes(color: ShotColor, fontSize: CGFloat) -> [NSAttributedString.Key: Any] {
        let shadow = NSShadow()
        shadow.shadowColor = NSColor.black.withAlphaComponent(0.45)
        shadow.shadowBlurRadius = 2
        shadow.shadowOffset = NSSize(width: 0, height: -0.5)
        return [.font: NSFont.systemFont(ofSize: fontSize, weight: .semibold),
                .foregroundColor: nsColor(color), .shadow: shadow]
    }

    static func drawText(_ s: String, at origin: ShotPoint, color: ShotColor, fontSize: CGFloat, in ctx: CGContext) {
        let gc = NSGraphicsContext(cgContext: ctx, flipped: true) // ngữ cảnh của ta ĐÃ y-xuống
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = gc
        (s as NSString).draw(at: NSPoint(x: origin.x, y: origin.y), withAttributes: textAttributes(color: color, fontSize: fontSize))
        NSGraphicsContext.restoreGraphicsState()
    }

    // MARK: mosaic

    /// Ảnh đã "vỡ hạt": thu nhỏ vùng pixel gốc còn `ceil(cạnh / block)` ô rồi phóng lại không nội suy. Trả về ảnh nhỏ
    /// (mỗi pixel = một ô) + vùng pixel gốc đã cắt.
    static func mosaicTiles(source: CGImage, scale: CGFloat, rect: CGRect, block: CGFloat) -> (tiles: CGImage, pixelRect: CGRect, blockPixels: CGFloat)? {
        let full = CGRect(x: 0, y: 0, width: source.width, height: source.height)
        let px = CGRect(x: rect.minX * scale, y: rect.minY * scale, width: rect.width * scale, height: rect.height * scale)
            .integral.intersection(full)
        guard !px.isNull, px.width >= 1, px.height >= 1, let crop = source.cropping(to: px) else { return nil }
        let blockPx = max(2, block * scale)
        let tw = max(1, Int((px.width / blockPx).rounded(.up)))
        let th = max(1, Int((px.height / blockPx).rounded(.up)))
        guard let small = CGContext(data: nil, width: tw, height: th, bitsPerComponent: 8, bytesPerRow: 0,
                                    space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        small.interpolationQuality = .medium // thu nhỏ ⇒ lấy trung bình mỗi ô
        small.draw(crop, in: CGRect(x: 0, y: 0, width: tw, height: th))
        guard let tiles = small.makeImage() else { return nil }
        return (tiles, px, blockPx)
    }

    static func drawMosaic(rect: CGRect, block: CGFloat, source: CGImage, scale: CGFloat, in ctx: CGContext) {
        guard let m = mosaicTiles(source: source, scale: scale, rect: rect, block: block) else { return }
        ctx.saveGState()
        ctx.clip(to: CGRect(x: m.pixelRect.minX / scale, y: m.pixelRect.minY / scale,
                            width: m.pixelRect.width / scale, height: m.pixelRect.height / scale))
        ctx.interpolationQuality = .none // giữ ô vuông sắc cạnh
        let dest = CGRect(x: m.pixelRect.minX / scale, y: m.pixelRect.minY / scale,
                          width: CGFloat(m.tiles.width) * m.blockPixels / scale,
                          height: CGFloat(m.tiles.height) * m.blockPixels / scale)
        drawUpright(m.tiles, in: dest, ctx: ctx)
        ctx.restoreGState()
    }

    // MARK: xuất ảnh

    /// Ảnh cuối cùng: cắt `selection` (điểm) khỏi ảnh gốc của màn hình rồi vẽ chú thích lên, ở ĐỘ PHÂN GIẢI GỐC
    /// (Retina giữ nguyên pixel). `nil` nếu vùng rỗng hoặc không tạo được bitmap.
    static func export(source: CGImage, scale: CGFloat, selection: ShotRect, annotations: [Annotation]) -> CGImage? {
        guard let crop = ScreenshotPixels.cropRect(selection: selection, scale: Double(scale),
                                                   imageWidth: source.width, imageHeight: source.height),
              let base = source.cropping(to: CGRect(x: crop.x, y: crop.y, width: crop.width, height: crop.height)) else { return nil }
        let space: CGColorSpace = {
            if let cs = source.colorSpace, cs.model == .rgb { return cs }
            return CGColorSpace(name: CGColorSpace.sRGB)!
        }()
        let info = CGImageAlphaInfo.premultipliedLast.rawValue
        guard let ctx = CGContext(data: nil, width: crop.width, height: crop.height, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: space, bitmapInfo: info)
                ?? CGContext(data: nil, width: crop.width, height: crop.height, bitsPerComponent: 8, bytesPerRow: 0,
                             space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: info) else { return nil }
        ctx.draw(base, in: CGRect(x: 0, y: 0, width: crop.width, height: crop.height)) // gốc dưới-trái, ảnh đúng chiều
        // Chuyển sang "điểm màn hình, góc trên-trái": pixel_x = (x − crop.x/scale)·scale; pixel_y_từ_đáy = H − (y − crop.y/scale)·scale.
        ctx.translateBy(x: 0, y: CGFloat(crop.height))
        ctx.scaleBy(x: scale, y: -scale)
        ctx.translateBy(x: -CGFloat(crop.x) / scale, y: -CGFloat(crop.y) / scale)
        ctx.clip(to: CGRect(x: CGFloat(crop.x) / scale, y: CGFloat(crop.y) / scale,
                            width: CGFloat(crop.width) / scale, height: CGFloat(crop.height) / scale))
        draw(annotations, in: ctx, source: source, scale: scale)
        return ctx.makeImage()
    }

    static func pngData(_ image: CGImage) -> Data? {
        NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
    }
}
