# Kiểm tay bản phát hành macOS

Dùng Mac Apple Silicon thật (ưu tiên thử macOS 14 và bản hiện hành), tài khoản thử nghiệm riêng, thư mục dữ liệu trống. Tải ZIP bằng trình duyệt để có quarantine, đối chiếu SHA-256. Dùng văn bản và âm thanh thử do bạn tạo; không ghi màn hình riêng tư, cuộc họp thật hay dữ liệu của người khác. Ghi lại phiên bản app, macOS, model, thiết bị đầu vào/đầu ra và kết quả từng mục (**Đạt / Lỗi / Chưa kiểm**). Không đánh dấu đạt dựa vào test tự động.

## Cài đặt và quyền

- [ ] Bản công chứng mở bình thường từ Finder sau khi giải nén; bản ad-hoc có thể cần **Quyền riêng tư & Bảo mật › Vẫn mở** như ghi chú phát hành. App không tự bỏ quarantine.
- [ ] Cấp rồi thu hồi lần lượt quyền **Micro**, **Theo dõi đầu vào**, **Trợ năng**; tính năng tương ứng hoạt động khi được cấp và báo đúng quyền khi thiếu. Khi vừa cài, quyền ghi màn hình/âm thanh hệ thống không được yêu cầu cho đến khi chọn tính năng dùng chúng.
- [ ] Khi chưa có model, app hỏi xác nhận giấy phép trước khi tải. Từ chối không tải; đồng ý và tải xong thì nhận dạng được câu tiếng Việt mẫu. Xem thêm [kiểm hồi quy client](../client/MANUAL-TEST.md).

## Chụp, vẽ và quay màn hình

- [ ] Chụp một vùng có nội dung mẫu; kiểm đúng mép cắt, độ nét trên Retina, preview, lưu và sao chép. Với hai màn hình khác độ phân giải, thử chọn ở cả hai màn hình. Esc đóng lớp phủ và không tạo ảnh; từ chối quyền thì không có tệp mới.
- [ ] Bật/tắt ảnh xem trước, thử chụp lại vùng trước và chụp cuộn trên nội dung dài; ảnh không chứa cửa sổ/lớp phủ của vflow, không có dòng trùng hoặc thiếu tại chỗ nối.
- [ ] Bật vẽ-và-nói bằng **⌃⌘X**, vẽ rồi đọc chú thích. Chữ vào đúng bản vẽ, không chèn vào ứng dụng sau lớp phủ; huỷ không lưu bản vẽ.
- [ ] Quay với **⌃⌘E** hoặc nút quay, thử với mic và không mic. Dừng và mở tệp đã lưu: đúng vùng/màn, hình không đen, đổi nội dung xuất hiện trong video, tiếng nói khớp hình khi có bật mic. Huỷ hoặc từ chối quyền phải báo trạng thái thật, không để lại tệp rỗng hay báo đã lưu.

## Phím tắt, Phím tắt macOS và URL

- [ ] Giữ/nhả phím đọc, chạm nhanh, huỷ khi đang ghi và giữ quá lâu; không để trạng thái thu âm bị kẹt. Thử đổi và tắt từng phím chụp/vẽ/quay/đọc to; phím cũ phải được trả lại cho ứng dụng khác. Kiểm **⌃⌘S** bắt đầu/dừng đọc to văn bản đã chọn.
- [ ] Trong lúc giữ phím nói, chạm **⇧ trái** để thử dịch một lần. Lần kế tiếp quay về chế độ cũ; nếu chưa cấu hình LLM dùng để dịch, app phải báo lỗi thật. Thử cả trường hợp chạm Shift ngoài cửa sổ thời gian.
- [ ] Trong ứng dụng **Phím tắt** của macOS, tìm tác vụ vflow và thử một thao tác vô hại (ví dụ bắt đầu rồi huỷ ghi). Thử cùng thao tác từ `vflow app start` / `vflow app cancel` bằng CLI đi kèm. URL không hỗ trợ hoặc chứa dữ liệu để chèn không được thực thi ngoài hợp đồng.

## Ghi và xử lý cuộc họp

- [ ] Dùng micro đọc câu mẫu và phát một đoạn giọng thử từ máy (ví dụ giọng tổng hợp do bạn tạo). Ghi/dừng cuộc họp với hai nguồn, rồi thử từng nguồn riêng và thử khi từ chối quyền thu tiếng máy. Kiểm app phân biệt nguồn bị thiếu/lỗi với nguồn thu thành công.
- [ ] Đợi bản chép hiện tiến độ rồi hoàn tất. Kiểm mốc thời gian theo đoạn, tiếng micro gắn với **Tôi**, các giọng từ tiếng máy được tách khi model hỗ trợ; tên người nói đổi được và còn sau khi mở lại app. Thử xử lý lại sau một lỗi có chủ đích (model chưa tải, hoặc quyền bị từ chối).
- [ ] Tạo tóm tắt khi đã cấu hình LLM; nếu thiếu cấu hình, ghi nhận thông báo thay vì coi kết quả rỗng là thành công. Thử xoá một cuộc họp thử sau khi xác nhận, rồi kiểm các cuộc họp khác còn nguyên.

## Gõ trực tiếp, clipboard và nhạc

- [ ] Thử chế độ **Gõ trực tiếp** với tiếng Việt có dấu và xuống dòng trong TextEdit, Terminal và trình duyệt. Chữ vào đúng vị trí, không gửi Enter ngoài ý muốn trong Terminal, không làm đổi clipboard. Thử ứng dụng không hỗ trợ gõ trực tiếp và ô mật khẩu; chú ý lỗi/trạng thái và không ghi hoặc học nội dung ô mật khẩu.
- [ ] Thử **Dán/Tự động** với clipboard đã có văn bản định dạng hoặc ảnh. Sau khi đọc chính tả, clipboard được khôi phục. Huỷ giữa chừng hoặc thiếu Trợ năng không được báo đã gõ/dán thành công.
- [ ] Phát một tệp âm thanh thử do bạn tạo. Bật tuỳ chọn giảm nhạc khi thu âm; kiểm âm lượng giảm khi ghi và khôi phục mức trước đó khi dừng, khi Esc/huỷ hoặc khi rút thiết bị đầu vào. Khi tuỳ chọn tắt, không đổi âm lượng; khi đã tắt tiếng từ trước, vflow không được bật tiếng. Thử riêng công tắc âm báo vflow.

## Hiệu chỉnh, sửa bằng lời, ghi nhanh, giao việc

- [ ] Cài đặt › Giọng nói › **Hiệu chỉnh theo giọng…**: đọc ít nhất 10 câu, chấm, xem đề xuất. Giữa lúc đọc mẫu, giữ phím nói: lượt đọc mẫu phải dừng và nhường micro.
- [ ] Nói một câu vào TextEdit, rồi nói "đổi <từ có trong câu> thành <từ khác>": chỉ từ đó đổi. Lặp lại trong terminal. Bấm một phím bất kỳ sau khi chèn rồi nói lệnh đó: phải được chèn như lời nói thường, không xoá gì.
- [ ] Thêm một app vào **Giao việc cho agent**, nói một câu trên 20 từ có "đừng…": kết quả gọn, còn nguyên phủ định. Câu ngắn giữ nguyên lời.
- [ ] Chọn vault thử, bấm ⌃⌘N, nói "nhắc tôi 3 giờ chiều mai gọi khách": có dòng trong nhật ký và một mục trong Lời nhắc. Từ chối quyền Lời nhắc: ghi chú vẫn được lưu và có báo.
- [ ] Bật **Hiểu chữ quanh con trỏ**, nói tiếp giữa câu trong Notes: chữ đầu viết thường, tên riêng khớp với tên đã viết phía trước.

## Nói tiếng Việt, ra tiếng Anh hoặc tiếng Trung

- [ ] Giữ ⌥ trái, chạm ⇧ trái: thanh ghi báo dịch sang tiếng Anh. Giữ ⌥ trái, chạm ⌃ trái: tiếng Trung. Đang nói mà chạm phím kia: đổi ngôn ngữ, không huỷ câu. Nhả phím: chữ ra đúng ngôn ngữ đang hiện.
- [ ] Giữ ⌥ trái rồi bấm ⌥ phải: vào Command Mode.
- [ ] Menu › **Dịch sang tiếng Trung**: các câu sau đều ra tiếng Trung tới khi chọn chế độ khác.
- [ ] Chế độ Tự động, thêm luật **Dịch sang tiếng Trung** cho một app: nói trong app đó ra tiếng Trung, app khác vẫn tiếng Việt.
- [ ] Ngắt máy chủ LLM rồi dịch: không chèn gì, có báo lỗi; bật lại rồi bấm "Thử lại lần cuối" thì ra bản dịch.
