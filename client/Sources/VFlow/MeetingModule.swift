import AppKit
import SwiftUI

/// Phần thay cho mục "Cuộc họp" có sẵn, dùng cho bản dựng riêng ghép thêm app khác vào vflow.
/// Module hiện NGAY trong cửa sổ chính: một nhóm mục ở thanh bên và nội dung ở khung bên phải.
/// `items`, `selectedItem`, `isRecording` được đọc trong `body` nên phải dựa trên trạng thái `@Observable`.
@MainActor
protocol MeetingModule: AnyObject {
    /// `group`: tên nhóm ở thanh bên; thứ tự nhóm theo mục đầu tiên. `badge`: số việc, hoặc "!" khi chỉ cần chú ý.
    typealias Item = (id: String, group: String, title: String, symbol: String, badge: String?)
    /// Bài hướng dẫn cho một mục trong `items` (`item` là id của mục); chữ dùng markdown một dòng như `GuideTopic`.
    typealias Guide = (item: String, summary: String, steps: [String], points: [String])
    var guide: [Guide] { get }
    var isRecording: Bool { get }
    var items: [Item] { get }
    var selectedItem: String { get set }
    /// `present`: đưa cửa sổ chính lên và chuyển sang module. `passive`: chỉ để chụp ảnh giao diện, không gắn phím tắt,
    /// thông báo hay theo dõi micro.
    func start(passive: Bool, present: @escaping @MainActor () -> Void)
    /// Cửa sổ đang hiện nội dung module; `nil` khi đang ở mục khác hoặc cửa sổ đã đóng.
    func attach(to window: NSWindow?)
    func makeView() -> AnyView
    /// Bắt đầu hoặc dừng ghi.
    func toggle()
    /// `false` ⇒ người dùng chọn chưa thoát.
    func confirmQuit() -> Bool
    func shutdown() async
}
