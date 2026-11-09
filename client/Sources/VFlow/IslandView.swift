import AppKit
import SwiftUI
import VFlowCore

/// Hình notch: đỉnh phẳng, hai góc trên LOE ra ngoài `topRadius` (hoà vào thanh menu như notch thật), hai
/// góc dưới bo tròn `bottomRadius`. Cả hai bán kính đều hoạt ảnh được.
struct NotchShape: Shape {
    var topRadius: CGFloat
    var bottomRadius: CGFloat

    var animatableData: AnimatablePair<CGFloat, CGFloat> {
        get { .init(topRadius, bottomRadius) }
        set { topRadius = newValue.first; bottomRadius = newValue.second }
    }

    func path(in rect: CGRect) -> Path {
        let w = rect.width, h = rect.height
        let t = max(0, min(topRadius, w / 2, h))
        let b = max(0, min(bottomRadius, (w - 2 * t) / 2, h - t))
        var p = Path()
        p.move(to: CGPoint(x: rect.minX, y: rect.minY))
        p.addQuadCurve(to: CGPoint(x: rect.minX + t, y: rect.minY + t), control: CGPoint(x: rect.minX + t, y: rect.minY))
        p.addLine(to: CGPoint(x: rect.minX + t, y: rect.maxY - b))
        p.addQuadCurve(to: CGPoint(x: rect.minX + t + b, y: rect.maxY), control: CGPoint(x: rect.minX + t, y: rect.maxY))
        p.addLine(to: CGPoint(x: rect.maxX - t - b, y: rect.maxY))
        p.addQuadCurve(to: CGPoint(x: rect.maxX - t, y: rect.maxY - b), control: CGPoint(x: rect.maxX - t, y: rect.maxY))
        p.addLine(to: CGPoint(x: rect.maxX - t, y: rect.minY + t))
        p.addQuadCurve(to: CGPoint(x: rect.maxX, y: rect.minY), control: CGPoint(x: rect.maxX - t, y: rect.minY))
        p.closeSubpath()
        return p
    }
}

/// Vòng cung "đường chân trời" của Siri: parabol từ đáy-trái lên đỉnh giữa rồi về đáy-phải của `rect`.
struct HorizonArc: Shape {
    var closed = false

    func path(in r: CGRect) -> Path {
        var p = Path()
        p.move(to: CGPoint(x: r.minX, y: r.maxY))
        // Điểm điều khiển phía trên khung để đỉnh parabol chạm đúng `r.minY`.
        p.addQuadCurve(to: CGPoint(x: r.maxX, y: r.maxY), control: CGPoint(x: r.midX, y: 2 * r.minY - r.maxY))
        if closed { p.closeSubpath() }
        return p
    }
}

/// Ánh sáng Siri: vòng cung nhiều màu + quầng sáng mờ phía dưới, cao/sáng theo mức âm; xử lý ⇒ thở nhẹ.
struct SiriGlow: View {
    let level: Float
    let processing: Bool
    let isError: Bool
    let animated: Bool

    // Bảng màu tiết chế: trắng lạnh và xanh dịu, chỉ điểm một chút tím nhạt — không sặc sỡ.
    private static let spectrum: [Color] = [
        Color(red: 0.55, green: 0.70, blue: 1.00), Color(red: 0.85, green: 0.90, blue: 1.00),
        Color(red: 1.00, green: 1.00, blue: 1.00), Color(red: 0.85, green: 0.88, blue: 1.00),
        Color(red: 0.70, green: 0.72, blue: 1.00),
    ]
    private static let errorSpectrum: [Color] = [
        Color(red: 1.00, green: 0.30, blue: 0.30), Color(red: 1.00, green: 0.55, blue: 0.40),
        Color(red: 1.00, green: 0.30, blue: 0.45),
    ]

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: !animated)) { ctx in
            let t = ctx.date.timeIntervalSinceReferenceDate
            glow(time: animated ? t : 0)
        }
    }

    private struct Blob {
        let u: Double, width: Double, phase: Double, speed: Double
        let color: Color
    }

    private static let blobs: [Blob] = [
        Blob(u: 0.12, width: 120, phase: 0.0, speed: 0.8, color: Color(red: 0.35, green: 0.55, blue: 1.00)),
        Blob(u: 0.32, width: 120, phase: 1.7, speed: 1.1, color: Color(red: 0.60, green: 0.75, blue: 1.00)),
        Blob(u: 0.52, width: 110, phase: 3.1, speed: 0.9, color: Color(red: 0.92, green: 0.95, blue: 1.00)),
        Blob(u: 0.72, width: 120, phase: 4.4, speed: 1.2, color: Color(red: 0.62, green: 0.68, blue: 1.00)),
        Blob(u: 0.90, width: 110, phase: 5.2, speed: 1.0, color: Color(red: 0.40, green: 0.62, blue: 1.00)),
    ]
    private static let errorBlobs: [Blob] = [
        Blob(u: 0.20, width: 130, phase: 0.0, speed: 0.9, color: Color(red: 1.00, green: 0.25, blue: 0.30)),
        Blob(u: 0.50, width: 130, phase: 2.0, speed: 1.1, color: Color(red: 1.00, green: 0.50, blue: 0.35)),
        Blob(u: 0.80, width: 130, phase: 4.0, speed: 1.0, color: Color(red: 1.00, green: 0.30, blue: 0.50)),
    ]

    private func glow(time t: Double) -> some View {
        let lvl = Double(min(max(level, 0), 1))
        let breathe = processing ? 0.5 + 0.5 * sin(t * 3.2) : 0
        let amp = isError ? 0.7 : (processing ? 0.35 + 0.4 * breathe : 0.35 + 0.65 * lvl)
        let blobs = isError ? Self.errorBlobs : Self.blobs
        let colors = isError ? Self.errorSpectrum : Self.spectrum
        let line = LinearGradient(colors: colors, startPoint: .leading, endPoint: .trailing)
        let taper = LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black, location: 0.2),
                                           .init(color: .black, location: 0.8), .init(color: .clear, location: 1)],
                                   startPoint: .leading, endPoint: .trailing)
        return GeometryReader { geo in
            let arcHeight = geo.size.height * (0.5 + 0.38 * (isError ? 0.4 : (processing ? 0.4 + 0.3 * breathe : lvl)))
            let arcWidth = geo.size.width * 0.9
            let chordY = geo.size.height - 3
            let rect = CGRect(x: (geo.size.width - arcWidth) / 2, y: chordY - arcHeight, width: arcWidth, height: arcHeight)
            ZStack {
                // Khối ánh sáng "lỏng": các đốm màu trôi dọc theo vòng cung, cộng sáng (plusLighter) rồi làm mờ —
                // ra dải màu mịn, không phải đường kẻ.
                ZStack {
                    ForEach(0..<blobs.count, id: \.self) { i in
                        let b = blobs[i]
                        let drift = animated ? 0.05 * sin(t * b.speed + b.phase) : 0
                        let u = min(max(b.u + drift, 0), 1)
                        let pulse = animated ? 0.8 + 0.2 * sin(t * b.speed * 1.7 + b.phase) : 1
                        Ellipse().fill(b.color)
                            .frame(width: b.width, height: 24 * (0.55 + 0.7 * amp) * pulse)
                            .blur(radius: 11)
                            .position(x: rect.minX + u * rect.width, y: chordY - 4 * arcHeight * u * (1 - u) + 6)
                            .blendMode(.plusLighter)
                    }
                }
                .compositingGroup()
                // Mặt nạ cao hơn vùng ánh sáng để quầng sáng không bị cắt phẳng ở mép dưới.
                .mask(taper.frame(width: geo.size.width, height: geo.size.height + 120))
                .opacity(min(1, 0.4 + 0.4 * amp))
                // Điểm sáng ở đỉnh vòng cung.
                Ellipse().fill(RadialGradient(colors: [.white.opacity(0.8), Color(red: 0.6, green: 0.75, blue: 1).opacity(0.35), .clear],
                                              center: .center, startRadius: 0, endRadius: 40))
                    .frame(width: 96, height: 24).blur(radius: 5).opacity(0.5 * amp)
                    .position(x: geo.size.width / 2, y: chordY - arcHeight + 4)
                // Đường chân trời: nét mảnh sáng + quầng gần.
                HorizonArc().stroke(line, style: StrokeStyle(lineWidth: 3, lineCap: .round))
                    .frame(width: rect.width, height: rect.height).mask(taper)
                    .blur(radius: 3).opacity(0.9 * amp)
                    .position(x: geo.size.width / 2, y: rect.midY)
                HorizonArc().stroke(Color.white, style: StrokeStyle(lineWidth: 1.2, lineCap: .round))
                    .frame(width: rect.width, height: rect.height).mask(taper)
                    .opacity(0.85 * amp)
                    .position(x: geo.size.width / 2, y: rect.midY)
            }
            .animation(animated ? .easeOut(duration: 0.1) : nil, value: level)
        }
        .accessibilityHidden(true)
    }
}

/// HUD "Dynamic Island" kiểu Siri: khối đen liền notch, phình XUỐNG từ notch; vùng ánh sáng Siri nằm ngay
/// dưới notch, nhãn trạng thái và chữ chạy trực tiếp ở dưới.
struct IslandView: View {
    @ObservedObject var model: OverlayModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let m = model.islandMetrics
        let p = OverlayText.present(model.state)
        let open = model.presented
        let canvas = model.islandCanvas
        let shape = NotchShape(topRadius: open ? IslandLayout.flare : 0, bottomRadius: open ? IslandLayout.bottomRadius : 12)
        let body = LinearGradient(colors: [.black, Color(red: 0.02, green: 0.02, blue: 0.03), Color(red: 0.06, green: 0.07, blue: 0.10)],
                                  startPoint: .top, endPoint: .bottom)
        // Thân được "chiếu sáng" bởi vùng ánh sáng Siri phía trên nó.
        let lit = RadialGradient(colors: [Color(red: 0.45, green: 0.55, blue: 0.85).opacity(0.14), .clear],
                                 center: UnitPoint(x: 0.5, y: (m.topInset + IslandLayout.glowHeight * 0.75) / max(m.height, 1)),
                                 startRadius: 0, endRadius: m.width * 0.55)
        ZStack(alignment: .top) {
            shape.fill(body)
            shape.fill(lit).opacity(open ? 1 : 0)
            content(m, p)
                .frame(width: m.width, height: m.height, alignment: .top)
                .opacity(open ? 1 : 0)
                .animation(.easeOut(duration: open ? 0.25 : 0.08).delay(open && !reduceMotion ? 0.1 : 0), value: open)
        }
        .frame(width: open ? m.width : m.collapsedWidth, height: open ? m.height : m.collapsedHeight, alignment: .top)
        .clipShape(shape)
        .overlay(shape.stroke(LinearGradient(stops: [.init(color: .clear, location: 0.3),
                                                     .init(color: .white.opacity(open ? 0.2 : 0), location: 1)],
                                             startPoint: .top, endPoint: .bottom), lineWidth: 0.6))
        .shadow(color: .black.opacity(open ? 0.32 : 0), radius: 16, y: 7)
        .frame(width: canvas.width, height: canvas.height, alignment: .top)
        .environment(\.colorScheme, .dark) // luôn đen như notch phần cứng, bất kể Sáng/Tối của hệ thống
        .animation(reduceMotion ? nil : .spring(response: 0.5, dampingFraction: 0.76), value: open)
        .animation(reduceMotion ? nil : .spring(response: 0.36, dampingFraction: 0.86), value: m)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(p.accessibilityLabel)
    }

    private func content(_ m: IslandLayout.Metrics, _ p: OverlayPresentation) -> some View {
        let measure = model.islandMeasure
        return VStack(spacing: 0) {
            Color.clear.frame(height: m.topInset)
            SiriGlow(level: model.level, processing: p.showsSpinner, isError: p.isError, animated: !reduceMotion && model.presented)
                .frame(width: m.width - 2 * IslandLayout.flare, height: IslandLayout.glowHeight)
            Text(model.islandLabel)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(p.isError ? Color(red: 1, green: 0.5, blue: 0.5) : Color.white)
                .multilineTextAlignment(.center)
                .lineLimit(2)
                .frame(width: measure.label.width, height: measure.label.height)
            if let preview = model.islandPreview, let size = measure.preview {
                Text(preview)
                    .font(.system(size: 12))
                    .foregroundStyle(.white.opacity(0.55))
                    .multilineTextAlignment(.leading)
                    .lineLimit(model.size.livePreviewLineCount)
                    .truncationMode(.head)
                    .frame(width: size.width, height: size.height, alignment: .topLeading)
                    .padding(.top, IslandLayout.bodySpacing)
                    .accessibilityHidden(true) // chữ tạm — VoiceOver không cần đọc liên tục khi đang gõ
            }
        }
    }
}
