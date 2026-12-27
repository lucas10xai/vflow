import AppKit
import SwiftUI
import VFlowCore

/// Hệ thống thiết kế (U1) phía SwiftUI/AppKit — bọc lại hằng số/hàm thuần của
/// `VFlowCore.DesignSystem` thành `Color`/khoảng cách dùng chung cho Tổng quan, Cài đặt, Chào
/// mừng, và sau này (U2) Lịch sử/Từ điển/Snippets. Giữ MỘT nơi định nghĩa để đổi màu nhấn không
/// phải sửa từng view.
enum Theme {
    /// Màu nhấn người dùng chọn trong Cài đặt hệ thống › Giao diện. Chỉ dành cho nút chính, mục đang chọn và số liệu
    /// biểu đồ; phần còn lại dùng màu trung tính.
    static let accent = Color(nsColor: .controlAccentColor)

    /// Chữ trên nền màu nhấn: macOS tự chọn theo màu nhấn.
    static let textOnAccent = Color(nsColor: .alternateSelectedControlTextColor)

    /// Màu nhấn cho CHỮ và biểu tượng nhỏ: đậm hơn ở giao diện sáng, sáng hơn ở giao diện tối cho dễ đọc.
    static let accentText = Color(nsColor: NSColor(name: nil) { appearance in
        var color = NSColor.controlAccentColor
        appearance.performAsCurrentDrawingAppearance {
            let toward: NSColor = isDark(appearance) ? .white : .black
            color = NSColor.controlAccentColor.usingColorSpace(.sRGB)?.blended(withFraction: 0.2, of: toward) ?? color
        }
        return color
    })

    /// Vàng cảnh báo, đủ tương phản làm chữ ở cả hai giao diện.
    static let warningText = Color(nsColor: NSColor(name: nil) {
        NSColor(srgbHex: isDark($0) ? BrandColor.warningTextOnDarkHex : BrandColor.warningTextOnLightHex)
    })

    /// Nền mục đang chọn ở thanh bên: xám trung tính như Finder.
    static let selection = Color.primary.opacity(0.10)

    /// Lưới khoảng cách 4/8pt dùng trong các thẻ Tổng quan/Cài đặt.
    enum Spacing {
        static let xs: CGFloat = 4
        static let sm: CGFloat = 8
        static let md: CGFloat = 12
        static let lg: CGFloat = 16
        static let xl: CGFloat = 24
    }

    static let cardCornerRadius: CGFloat = 12

    /// Nền thẻ nổi khỏi nền cửa sổ ở cả hai giao diện. Giao diện sáng: cửa sổ xám (macOS cũ) thì thẻ trắng, cửa sổ
    /// trắng (macOS mới) thì thẻ xám nhạt.
    static let surface = Color(nsColor: NSColor(name: nil) { appearance in
        if isDark(appearance) { return NSColor(white: 1, alpha: 0.05) }
        var window: CGFloat = 1
        appearance.performAsCurrentDrawingAppearance {
            window = NSColor.windowBackgroundColor.usingColorSpace(.sRGB)?.brightnessComponent ?? 1
        }
        return window > 0.97 ? NSColor(white: 0, alpha: 0.03) : .white
    })

    private static func isDark(_ appearance: NSAppearance) -> Bool { appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua }
}

extension NSColor {
    /// `hex`: 6 ký tự RRGGBB, không dấu `#`.
    convenience init(srgbHex hex: String) {
        var value: UInt64 = 0
        Scanner(string: hex).scanHexInt64(&value)
        self.init(srgbRed: CGFloat((value >> 16) & 0xFF) / 255, green: CGFloat((value >> 8) & 0xFF) / 255,
                  blue: CGFloat(value & 0xFF) / 255, alpha: 1)
    }
}

/// Thẻ nền "nâng" khỏi nền cửa sổ, luôn rộng hết cột để các thẻ thẳng mép nhau.
struct CardBackground: ViewModifier {
    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: Theme.cardCornerRadius, style: .continuous)
        content
            .padding(Theme.Spacing.lg)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.surface, in: shape)
            .overlay(shape.strokeBorder(Color(nsColor: .separatorColor).opacity(0.6), lineWidth: 1))
    }
}

/// Đầu trang của mọi mục: tên, một dòng phụ, và nút thao tác bên phải.
struct PageHeader<Actions: View>: View {
    let title: String
    var subtitle: String?
    @ViewBuilder var actions: Actions

    var body: some View {
        HStack(alignment: .center, spacing: Theme.Spacing.sm) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 22, weight: .bold)).accessibilityAddTraits(.isHeader)
                if let subtitle {
                    Text(subtitle).font(.system(size: 12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: Theme.Spacing.lg)
            actions
        }
        .controlSize(.large)
    }
}

extension PageHeader where Actions == EmptyView {
    init(title: String, subtitle: String? = nil) { self.init(title: title, subtitle: subtitle) { EmptyView() } }
}

extension View {
    func cardBackground() -> some View { modifier(CardBackground()) }

    /// `List` trong một thẻ bo góc, cùng nền với các thẻ khác, chừa lề dưới cửa sổ.
    func listCard() -> some View {
        let shape = RoundedRectangle(cornerRadius: Theme.cardCornerRadius, style: .continuous)
        return listStyle(.inset).scrollContentBackground(.hidden)
            .background(Theme.surface, in: shape).clipShape(shape)
            .overlay(shape.strokeBorder(Color(nsColor: .separatorColor).opacity(0.6), lineWidth: 1))
            .padding(.bottom, Theme.Spacing.xl)
    }
}
