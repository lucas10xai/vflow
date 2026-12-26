/// Điểm cắm duy nhất: script dựng riêng thay TỆP NÀY bằng bản trả về module của nó. Bản chuẩn không có module nào.
@MainActor
enum LocalModules {
    static func makeMeetingModule() -> (any MeetingModule)? { nil }
}
