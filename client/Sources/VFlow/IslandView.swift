import AppKit
import SwiftUI
import VFlowCore

/// Ánh sáng chạy dọc MÉP DƯỚI viên thuốc (kiểu Siri, tiết chế: trắng lạnh + xanh dịu): các khối sáng mịn trôi
/// theo mép dưới, viền sáng bám theo đường cong đáy rồi nhạt dần lên trên. Cao/sáng theo mức âm; xử lý ⇒
/// "thở"; lỗi ⇒ đỏ. Vẽ bên trong khung viên (cha cắt theo hình viên).
struct RimGlow: View {
    let level: Float
    let processing: Bool
    let isError: Bool
    let animated: Bool
    let cornerRadius: CGFloat

    private struct Blob {
        let u: Double, width: Double, phase: Double, speed: Double
        let color: Color
    }

    private static let blobs: [Blob] = [
        Blob(u: 0.14, width: 90, phase: 0.0, speed: 0.8, color: Color(red: 0.35, green: 0.55, blue: 1.00)),
        Blob(u: 0.36, width: 90, phase: 1.7, speed: 1.1, color: Color(red: 0.60, green: 0.75, blue: 1.00)),
        Blob(u: 0.56, width: 80, phase: 3.1, speed: 0.9, color: Color(red: 0.72, green: 0.84, blue: 1.00)),
        Blob(u: 0.76, width: 90, phase: 4.4, speed: 1.2, color: Color(red: 0.62, green: 0.68, blue: 1.00)),
        Blob(u: 0.90, width: 80, phase: 5.2, speed: 1.0, color: Color(red: 0.40, green: 0.62, blue: 1.00)),
    ]
    private static let errorBlobs: [Blob] = [
        Blob(u: 0.20, width: 100, phase: 0.0, speed: 0.9, color: Color(red: 1.00, green: 0.25, blue: 0.30)),
        Blob(u: 0.50, width: 100, phase: 2.0, speed: 1.1, color: Color(red: 1.00, green: 0.50, blue: 0.35)),
        Blob(u: 0.80, width: 100, phase: 4.0, speed: 1.0, color: Color(red: 1.00, green: 0.30, blue: 0.50)),
    ]

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: !animated)) { ctx in
            glow(time: animated ? ctx.date.timeIntervalSinceReferenceDate : 0)
        }
    }

    private func glow(time t: Double) -> some View {
        let lvl = Double(min(max(level, 0), 1))
        let breathe = processing ? 0.5 + 0.5 * sin(t * 3.2) : 0
        let amp = isError ? 0.7 : (processing ? 0.35 + 0.4 * breathe : 0.3 + 0.7 * lvl)
        let blobs = isError ? Self.errorBlobs : Self.blobs
        let rimTint: Color = isError ? Color(red: 1, green: 0.5, blue: 0.5) : .white
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        return GeometryReader { geo in
            ZStack {
                // Khối sáng mịn dọc mép dưới: cộng sáng (plusLighter) rồi làm mờ — ra dải sáng, không phải đường kẻ.
                ZStack {
                    ForEach(0..<blobs.count, id: \.self) { i in
                        let b = blobs[i]
                        let drift = animated ? 0.05 * sin(t * b.speed + b.phase) : 0
                        let u = min(max(b.u + drift, 0), 1)
                        let pulse = animated ? 0.8 + 0.2 * sin(t * b.speed * 1.7 + b.phase) : 1
                        Ellipse().fill(b.color)
                            .frame(width: b.width, height: 16 * (0.45 + 0.6 * amp) * pulse)
                            .blur(radius: 9)
                            .position(x: u * geo.size.width, y: geo.size.height + 1)
                            .blendMode(.plusLighter)
                    }
                }
                .compositingGroup()
                .opacity(min(1, 0.4 + 0.4 * amp))
                // Viền sáng bám đường cong đáy, nhạt dần lên trên và về hai đầu viên (chỉ phần đáy được thắp sáng).
                ZStack {
                    shape.strokeBorder(LinearGradient(stops: [.init(color: .clear, location: 0.4),
                                                              .init(color: rimTint.opacity(0.75 * amp), location: 1)],
                                                      startPoint: .top, endPoint: .bottom), lineWidth: 1)
                    shape.strokeBorder(LinearGradient(stops: [.init(color: .clear, location: 0.5),
                                                              .init(color: rimTint.opacity(0.45 * amp), location: 1)],
                                                      startPoint: .top, endPoint: .bottom), lineWidth: 3)
                        .blur(radius: 3)
                }
                .mask(LinearGradient(stops: [.init(color: .clear, location: 0.04), .init(color: .black, location: 0.3),
                                             .init(color: .black, location: 0.7), .init(color: .clear, location: 0.96)],
                                     startPoint: .leading, endPoint: .trailing))
            }
            .animation(animated ? .easeOut(duration: 0.1) : nil, value: level)
        }
        .accessibilityHidden(true)
    }
}

/// HUD "Dynamic Island": viên thuốc đen lơ lửng dưới notch, mọc ra từ notch khi bắt đầu ghi và thu lại khi
/// xong. Nhãn trạng thái ở giữa, ánh sáng chạy dọc mép dưới, chữ chạy trực tiếp (nếu có) nằm dưới nhãn.
struct IslandView: View {
    @ObservedObject var model: OverlayModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let m = model.islandMetrics
        let p = OverlayText.present(model.state)
        let open = model.presented
        let canvas = model.islandCanvas
        let radius = open ? m.cornerRadius : IslandLayout.collapsedHeight / 2
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        ZStack(alignment: .top) {
            shape.fill(Color.black)
            content(m, p)
                .frame(width: m.width, height: m.height)
                .opacity(open ? 1 : 0)
                .animation(.easeOut(duration: open ? 0.22 : 0.08).delay(open && !reduceMotion ? 0.08 : 0), value: open)
        }
        .frame(width: open ? m.width : IslandLayout.collapsedWidth,
               height: open ? m.height : IslandLayout.collapsedHeight, alignment: .top)
        .clipShape(shape)
        .overlay(shape.strokeBorder(Color.white.opacity(open ? 0.08 : 0), lineWidth: 0.5))
        .shadow(color: .black.opacity(open ? 0.3 : 0), radius: 14, y: 6)
        .offset(y: open ? m.topOffset : m.collapsedTopOffset)
        .animation(reduceMotion ? nil : .spring(response: 0.42, dampingFraction: 0.74), value: open)
        .animation(reduceMotion ? nil : .spring(response: 0.34, dampingFraction: 0.86), value: m)
        // Thu lại: máy có notch thì viên chìm vào notch (đen trên đen) nên không cần mờ; Giảm chuyển động
        // hoặc máy không notch thì mờ dần thay vì trượt.
        .opacity(open || (model.notch != nil && !reduceMotion) ? 1 : 0)
        .animation(.easeOut(duration: 0.15), value: open)
        .frame(width: canvas.width, height: canvas.height, alignment: .top)
        .environment(\.colorScheme, .dark) // luôn đen như notch phần cứng, bất kể Sáng/Tối của hệ thống
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(p.accessibilityLabel)
    }

    private func content(_ m: IslandLayout.Metrics, _ p: OverlayPresentation) -> some View {
        let measure = model.islandMeasure
        return ZStack {
            RimGlow(level: model.level, processing: p.showsSpinner, isError: p.isError,
                    animated: !reduceMotion && model.presented, cornerRadius: m.cornerRadius)
            VStack(spacing: IslandLayout.bodySpacing) {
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
                        .accessibilityHidden(true) // chữ tạm — VoiceOver không cần đọc liên tục khi đang gõ
                }
            }
            // Nhích nhãn lên một chút để chừa chỗ cho ánh sáng ở mép dưới.
            .padding(.bottom, 3)
        }
    }
}
