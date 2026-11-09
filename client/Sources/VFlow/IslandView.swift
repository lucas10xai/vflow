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

    private static let spectrum: [Color] = [
        Color(red: 0.30, green: 0.45, blue: 1.00), Color(red: 0.50, green: 0.38, blue: 1.00),
        Color(red: 0.90, green: 0.42, blue: 0.95), Color(red: 1.00, green: 0.50, blue: 0.45),
        Color(red: 1.00, green: 0.78, blue: 0.40), Color(red: 0.45, green: 0.85, blue: 1.00),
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

    private func glow(time t: Double) -> some View {
        let lvl = Double(min(max(level, 0), 1))
        let breathe = processing ? 0.5 + 0.5 * sin(t * 3.2) : 0
        let amp = isError ? 0.7 : (processing ? 0.35 + 0.4 * breathe : 0.35 + 0.65 * lvl)
        let colors = isError ? Self.errorSpectrum : Self.spectrum
        // Gradient trôi chậm sang hai bên để vòng cung "sống", không đứng yên.
        let drift = animated ? 0.18 * sin(t * 0.9) : 0
        let gradient = LinearGradient(colors: colors,
                                      startPoint: UnitPoint(x: -0.1 + drift, y: 0.5),
                                      endPoint: UnitPoint(x: 1.1 + drift, y: 0.5))
        let taper = LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black, location: 0.22),
                                           .init(color: .black, location: 0.78), .init(color: .clear, location: 1)],
                                   startPoint: .leading, endPoint: .trailing)
        let fade = LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom)
        return GeometryReader { geo in
            let arcHeight = geo.size.height * (0.55 + 0.4 * (isError ? 0.4 : (processing ? 0.4 + 0.3 * breathe : lvl)))
            let arcWidth = geo.size.width * 0.84
            let rect = CGRect(x: (geo.size.width - arcWidth) / 2, y: geo.size.height - arcHeight - 2, width: arcWidth, height: arcHeight)
            ZStack {
                HorizonArc(closed: true).fill(gradient)
                    .frame(width: rect.width, height: rect.height)
                    .mask(fade.frame(width: rect.width, height: rect.height))
                    .blur(radius: 16).opacity(0.5 * amp)
                // Điểm sáng ở đỉnh vòng cung — nét đặc trưng của ánh sáng Siri.
                Ellipse().fill(RadialGradient(colors: [.white.opacity(0.85), Color(red: 0.55, green: 0.7, blue: 1).opacity(0.4), .clear],
                                              center: .center, startRadius: 0, endRadius: 46))
                    .frame(width: 110, height: 30).blur(radius: 6).opacity(0.55 * amp)
                    .position(x: rect.width / 2, y: 2)
                HorizonArc().stroke(gradient, style: StrokeStyle(lineWidth: 8, lineCap: .round))
                    .frame(width: rect.width, height: rect.height).mask(taper)
                    .blur(radius: 8).opacity(0.95 * amp)
                HorizonArc().stroke(gradient, style: StrokeStyle(lineWidth: 2.6, lineCap: .round))
                    .frame(width: rect.width, height: rect.height).mask(taper)
                    .blur(radius: 0.5).opacity(min(1, 0.6 + 0.4 * amp))
                HorizonArc().stroke(Color.white, style: StrokeStyle(lineWidth: 1.1, lineCap: .round))
                    .frame(width: rect.width, height: rect.height).mask(taper)
                    .opacity(0.8 * amp)
            }
            .frame(width: rect.width, height: rect.height)
            .position(x: geo.size.width / 2, y: rect.midY)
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
        let body = LinearGradient(colors: [.black, .black, Color(red: 0.03, green: 0.05, blue: 0.09)],
                                  startPoint: .top, endPoint: .bottom)
        ZStack(alignment: .top) {
            shape.fill(body)
            content(m, p)
                .frame(width: m.width, height: m.height, alignment: .top)
                .opacity(open ? 1 : 0)
                .animation(.easeOut(duration: open ? 0.25 : 0.08).delay(open && !reduceMotion ? 0.1 : 0), value: open)
        }
        .frame(width: open ? m.width : m.collapsedWidth, height: open ? m.height : m.collapsedHeight, alignment: .top)
        .clipShape(shape)
        .overlay(shape.stroke(LinearGradient(colors: [.clear, .white.opacity(open ? 0.16 : 0)],
                                             startPoint: .top, endPoint: .bottom), lineWidth: 0.5))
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
