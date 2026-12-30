import CoreGraphics

/// Con dê chạy trên thanh menu, vẽ bằng công thức: mọi khung hình ra từ một góc pha duy nhất nên vòng chạy khép kín
/// và không cần tệp ảnh. Toạ độ thiết kế 28×18 pt, gốc dưới-trái, dê chạy sang phải.
enum RunnerArt {
    static let size = CGSize(width: 28, height: 18)
    static let frameCount = 8

    /// Các khung của một vòng chạy, tô `color` trên nền trong suốt.
    static func frames(color: CGColor, scale: CGFloat) -> [CGImage] {
        (0..<frameCount).compactMap { index in
            let width = Int((size.width * scale).rounded()), height = Int((size.height * scale).rounded())
            guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                          space: CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
            context.scaleBy(x: scale, y: scale)
            // Màu chữ hệ thống hơi trong suốt: vẽ đặc rồi mới giảm cả hình, nếu không chỗ các nét chồng nhau sẽ đậm hơn.
            context.setAlpha(color.alpha)
            context.beginTransparencyLayer(auxiliaryInfo: nil)
            draw(phase: 2 * .pi * CGFloat(index) / CGFloat(frameCount), color: color.copy(alpha: 1) ?? color, in: context)
            context.endTransparencyLayer()
            return context.makeImage()
        }
    }

    /// `phase` 0: duỗi hết cỡ, bốn chân rời đất; `phase` π: co người, chân gom dưới bụng.
    private static func draw(phase: CGFloat, color: CGColor, in context: CGContext) {
        context.setFillColor(color)
        context.setStrokeColor(color)
        context.setLineCap(.round)
        context.setLineJoin(.round)

        let stretch = cos(phase)
        let lift = 0.5 * stretch
        let hip = CGPoint(x: 8.0 - 0.9 * stretch, y: 7.6 + lift - 0.5 * sin(phase))
        let shoulder = CGPoint(x: 16.2 + 0.9 * stretch, y: 7.8 + lift + 0.5 * sin(phase))

        // Lưng cong lên khi co người.
        context.setLineWidth(5.4)
        context.move(to: hip)
        context.addQuadCurve(to: shoulder, control: CGPoint(x: (hip.x + shoulder.x) / 2, y: (hip.y + shoulder.y) / 2 + 0.7 - 1.1 * stretch))
        context.strokePath()

        // Chân trước và chân sau ngược pha; hai chân cùng cặp lệch nhau một chút cho khỏi dính làm một.
        for offset in [CGFloat(0), 0.75] {
            leg(from: CGPoint(x: shoulder.x + 0.6, y: shoulder.y - 1.2), phase: phase - offset, kneeBend: -1.0, in: context)
            leg(from: CGPoint(x: hip.x - 0.6, y: hip.y - 1.2), phase: phase + .pi - offset, kneeBend: 1.2, in: context)
        }

        // Đuôi ngắn, vểnh.
        context.setLineWidth(1.7)
        context.move(to: CGPoint(x: hip.x - 1.8, y: hip.y + 1.2))
        context.addLine(to: CGPoint(x: hip.x - 4.0, y: hip.y + 3.6 + 0.5 * sin(phase - 0.9)))
        context.strokePath()

        // Đầu gật nhẹ theo nhịp chạy.
        let head = CGPoint(x: shoulder.x + 4.2, y: shoulder.y + 3.9 - 0.4 * sin(phase))
        context.setLineWidth(3.4)
        context.move(to: CGPoint(x: shoulder.x + 0.6, y: shoulder.y + 0.6))
        context.addLine(to: head)
        context.strokePath()
        // Mõm dài chúc xuống.
        context.setLineWidth(3.0)
        context.move(to: head)
        context.addLine(to: CGPoint(x: head.x + 2.7, y: head.y - 1.3))
        context.strokePath()
        // Râu cằm.
        context.move(to: CGPoint(x: head.x + 0.9, y: head.y - 1.8))
        context.addLine(to: CGPoint(x: head.x + 2.9, y: head.y - 2.2))
        context.addLine(to: CGPoint(x: head.x + 1.3, y: head.y - 5.0))
        context.closePath()
        context.fillPath()
        // Sừng cong ra sau.
        context.setLineWidth(1.4)
        context.move(to: CGPoint(x: head.x + 0.4, y: head.y + 1.0))
        context.addQuadCurve(to: CGPoint(x: head.x - 4.0, y: head.y + 3.0), control: CGPoint(x: head.x - 0.6, y: head.y + 4.6))
        context.strokePath()
        // Tai cụp ngang phía sau đầu.
        context.setLineWidth(1.3)
        context.move(to: CGPoint(x: head.x - 0.8, y: head.y + 0.4))
        context.addLine(to: CGPoint(x: head.x - 3.0, y: head.y - 0.2))
        context.strokePath()
    }

    /// Một chân hai đốt: nửa vòng đầu chạm đất và lùi về sau, nửa vòng sau nhấc lên đưa ra trước.
    private static func leg(from joint: CGPoint, phase: CGFloat, kneeBend: CGFloat, in context: CGContext) {
        let raise = max(0, -sin(phase))
        let foot = CGPoint(x: joint.x + 4.4 * cos(phase), y: 1.0 + 2.4 * raise + 0.9 * abs(cos(phase)))
        let knee = CGPoint(x: (joint.x + foot.x) / 2 + kneeBend * (0.4 + raise), y: (joint.y + foot.y) / 2 + 0.3)
        context.setLineWidth(1.6)
        context.move(to: joint)
        context.addLine(to: knee)
        context.addLine(to: foot)
        context.strokePath()
    }
}
