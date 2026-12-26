/// Phần thay cho mục "Cuộc họp" có sẵn, dùng cho bản dựng riêng ghép thêm app khác vào vflow.
@MainActor
protocol MeetingModule: AnyObject {
    var isRecording: Bool { get }
    func start()
    /// Mở cửa sổ của module.
    func show()
    /// Bắt đầu hoặc dừng ghi.
    func toggle()
    /// `false` ⇒ người dùng chọn chưa thoát.
    func confirmQuit() -> Bool
    func shutdown() async
}
