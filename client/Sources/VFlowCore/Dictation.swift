import Foundation

/// HUD ngắn tiếng Việt cho `post.degraded_reason` (contract mục "Chế độ", item 7) — bản dự phòng
/// cục bộ đã dùng thay cho đám mây đã định; chữ đã chèn KHÔNG đổi, chỉ báo đúng nguyên nhân.
public enum DegradedText {
    public static func message(_ reason: String) -> String {
        switch reason {
        case "llm_timeout": return "9Router chậm — đã dùng bản làm sạch trong máy"
        case "llm_error": return "9Router lỗi — đã dùng bản làm sạch trong máy"
        case "guard": return "Bản viết lại bị chặn vì đổi nghĩa — đã dùng bản làm sạch trong máy"
        case "cloud_disabled": return "Đám mây đang tắt — dùng Làm sạch"
        case "translate_guard": return "Bản dịch không đạt kiểm tra — chưa chèn gì"
        case "local_llm_missing": return "Chưa có model xử lý chữ trong máy — đã dùng bản làm sạch"
        case "local_llm_unsuitable": return "Model trong máy đang chọn dịch sai nghĩa — chưa chèn gì. Chọn Qwen3 4B hoặc máy chủ"
        case "custom_mode_missing": return "Không tìm thấy chế độ tuỳ biến — đã dùng chế độ Thường"
        default: return "Không dùng được chế độ đã chọn (\(reason)) — đã dùng chế độ dự phòng"
        }
    }

    /// Engine cố ý trả chữ rỗng (dịch hỏng thì không chèn nguyên văn tiếng Việt): nói đúng lý do, không phải "không nghe thấy gì".
    public static func nothingInserted(_ reason: String) -> String {
        switch reason {
        case "translate_guard", "local_llm_unsuitable": return message(reason)
        case "llm_timeout": return "LLM quá thời gian — chưa chèn gì, có thể thử lại"
        case "llm_error": return "Máy chủ LLM lỗi — chưa chèn gì. Kiểm tra máy chủ (vd. hết hạn đăng nhập) rồi thử lại"
        case "cloud_disabled": return "Đám mây đang tắt — chưa chèn gì"
        case "local_llm_missing": return "Chưa có model xử lý chữ trong máy — chưa chèn gì"
        default: return "Không xử lý được (\(reason)) — chưa chèn gì, có thể thử lại"
        }
    }
}

/// Quyết định sau khi engine trả kết quả: chèn gì, hiện gì. Thuần để test.
public enum DictationDecision {
    public struct Plan: Equatable, Sendable {
        public var insert: String?
        public var overlay: OverlayState
        /// Xoá bản âm thanh “thử lại” (thành công thật).
        public var clearRetry: Bool
    }

    public static func plan(for result: Result<TranscribeResult, ClientError>) -> Plan {
        switch result {
        case .failure(let e):
            return Plan(insert: nil, overlay: .error(ErrorText.message(e)), clearRetry: false)
        case .success(let r):
            let trimmed = r.text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !r.silence, trimmed.isEmpty, r.degraded, let reason = r.degradedReason {
                return Plan(insert: nil, overlay: .notice(DegradedText.nothingInserted(reason)), clearRetry: false)
            }
            if r.silence || trimmed.isEmpty {
                return Plan(insert: nil, overlay: .notice(OverlayText.heardNothing), clearRetry: true)
            }
            if r.degraded, let reason = r.degradedReason {
                return Plan(insert: r.text, overlay: .notice(DegradedText.message(reason)), clearRetry: true)
            }
            if let code = r.rewriteError {
                // Hợp đồng: text vẫn dùng được (chưa viết lại) ⇒ vẫn dán, nhưng báo rõ.
                return Plan(insert: r.text, overlay: .error("Viết lại thư lỗi (\(code)), đã dán bản chưa viết lại"),
                            clearRetry: true)
            }
            return Plan(insert: r.text, overlay: .done, clearRetry: true)
        }
    }

    /// Thông điệp sau khi dán.
    public static func overlay(after paste: PasteOutcome, planned: OverlayState) -> OverlayState {
        switch paste {
        case .typed, .pastedRestored, .pastedNotRestoredUserChanged, .nothingToPaste: return planned
        case .typingFailedTextLeftOnClipboard(let secure):
            let reason = secure ? "đang bật Nhập liệu bảo mật" : "không gửi được sự kiện bàn phím"
            return .error("Không gõ được (\(reason)); chữ đã nằm trong clipboard")
        case .pasteFailedTextLeftOnClipboard:
            return .error("Không dán được (thiếu quyền Trợ năng); chữ đã nằm trong clipboard, bấm ⌘V")
        }
    }
}

/// "Lỗi gần nhất" (thẻ ở Tổng quan, mục trong menu, thẻ "Có vấn đề cần xử lý") sau khi MỘT lượt kết thúc.
/// Lỗi chỉ giữ lại khi chính lượt vừa rồi lại lỗi; mọi kết quả khác (đã dán, "không nghe thấy gì", nhắc
/// nhẹ) xoá lỗi cũ — người dùng không phải bấm X sau khi đã dùng lại được bình thường.
public enum LastErrorPolicy {
    public static func after(overlay: OverlayState) -> String? {
        if case .error(let message) = overlay { return message }
        return nil
    }
}
