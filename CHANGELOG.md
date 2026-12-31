# Lịch sử thay đổi

Định dạng theo [Keep a Changelog](https://keepachangelog.com/vi/1.1.0/); đánh số phiên bản theo [SemVer](https://semver.org/lang/vi/) (xem [`docs/release-process.md`](docs/release-process.md)). Workflow phát hành lấy đúng mục `## [X.Y.Z]` của thẻ làm ghi chú phát hành — **giữ nguyên dạng tiêu đề này**.

## [Chưa phát hành]

## [0.8.0] - 2026-12-31

### Đổi
- **Model mặc định giờ là TinyASR tiếng Việt** (Apache-2.0, dùng thương mại được, tải ~40 MB). Máy nâng cấp đã có Zipformer thì vẫn dùng tiếp Zipformer, không phải tải lại; muốn đổi thì vào *Cài đặt › Giọng nói*. Zipformer chỉ được dùng phi thương mại.

### Sửa
- **Tải model trong app:** TinyASR, Whisper và Qwen tải xong bị báo "thiếu encoder" hoặc "thiếu joiner" rồi xoá. Giờ tải được bình thường.

## [0.7.0] - 2026-12-31

### Thêm
- **Model nhận dạng `tinyasr-vi`** (TinyASR của Telegram, tải 38 MB, Cài đặt › Giọng nói › Quản lý model): giấy phép Apache-2.0 nên dùng thương mại được, tự viết hoa và có một phần dấu câu, ưu tiên nghe ra các từ trong Từ điển của bạn. Độ đúng ngang model mặc định, chậm hơn khoảng 5 lần (~0,25 giây cho câu 5 giây). Model mặc định không đổi.

## [0.6.0] - 2026-12-30

### Thêm
- **Đổi tệp bằng cách kéo** (thanh bên › Công cụ › Đổi tệp, ⌘0; mặc định tắt): đang kéo tệp ở bất cứ đâu, chạm ⇧ để hiện vòng chọn quanh con trỏ rồi thả vào định dạng muốn đổi. Tệp mới nằm cạnh tệp gốc, tệp gốc giữ nguyên, tất cả chạy trên máy.
  - **Định dạng:** ảnh (JPG, PNG, HEIC, AVIF, TIFF, GIF, BMP, PDF; đọc cả RAW, WebP, SVG), video (MP4, MOV, GIF, tách tiếng), âm thanh (M4A, WAV, FLAC, AIFF), PDF (ảnh từng trang, chữ, DOCX), tài liệu (PDF, DOCX, RTF, ODT, HTML, TXT; đọc cả Markdown), phụ đề (SRT, VTT, TXT), gói nén (ZIP, TAR.GZ; đọc cả RAR, 7Z).
  - **Tiếng và video ra phụ đề SRT hoặc chữ** bằng model nhận dạng đang chọn.
  - **Gắn phụ đề vào hình:** thả video vào "Gắn phụ đề" là ra bản có chữ sẵn trên hình; kéo video cùng một tệp SRT/VTT thì dùng đúng phụ đề đó. "Phụ đề Anh", "Phụ đề Trung" dịch lời thoại qua bộ dịch đang chọn ở Cài đặt (có thể là đám mây).
  - **Chạm ⌘ khi vòng đang mở để đổi sang công cụ:** sửa ảnh, nén, nén xuống dưới số MB tự đặt, thu cạnh dài về số px tự đặt, xoay, xoá nền ảnh, xoá thông tin ẩn (vị trí chụp…), lấy chữ, đọc mã QR, ghép và tách PDF, cắt đoạn video/âm thanh, khung dọc 9:16 bám theo khuôn mặt, bỏ tiếng, lấy ảnh từ video, nối, giải nén.
  - **Chạm ⌃ để đổi sang thao tác:** AirDrop, để tạm trong khay nổi, chép tệp, chép đường dẫn, chép/chuyển tới thư mục, mở Terminal tại đó.
  - **Công thức:** gộp nhiều bước vào một ô, ví dụ "cạnh 1600 px → xoá thông tin ẩn → WebP".
  - **Kéo ảnh từ trình duyệt, Photos, ứng dụng khác** cũng mở được vòng; kết quả ra thư mục Downloads.
  - Máy có sẵn ffmpeg thì có thêm MP3, WebM, MKV, Opus, cân âm lượng và đọc MKV, WebM, AVI, WMV, OGG; có `cwebp` (`brew install webp`) thì ghi được WebP.
- **Quay rồi dựng màn hình** (thanh bên › Công cụ › Quay màn hình, ⌘R; hoặc ⌃⌘E): bảng quay có thêm kiểu "Quay rồi dựng", đứng đầu danh sách. Dừng quay là trình dựng mở ra; mọi chỉnh sửa hoàn tác được và không đụng bản quay gốc.
  - **Tự zoom** theo cú bấm chuột, đi theo con trỏ; thêm, kéo, đổi độ phóng và điểm nhìn bằng tay.
  - **Khung và nền:** màu, chuyển màu hoặc ảnh riêng, lề, bo góc, bóng; tỉ lệ 16:9, 9:16, 1:1, 4:3, 3:4.
  - **Con trỏ** vẽ lại sắc nét: đổi cỡ, làm mượt, ẩn khi đứng yên, vòng sáng khi bấm. Hiện phím tắt đã bấm; chữ gõ thường không bao giờ được ghi.
  - **Webcam** ghi riêng: đổi dáng, cỡ, chỗ đặt, lật gương, làm mờ nền; từng đoạn có thể chỉ webcam, ẩn webcam hoặc chia đôi.
  - **Dòng thời gian:** cắt đôi, xoá, đổi thứ tự, tốc độ 0,5× tới 8×; vùng che (làm mờ, ô vuông, làm nổi), chữ, nhạc nền, âm lượng micro và tiếng máy riêng.
  - **Phụ đề** chép bằng model đang chọn, sửa tại chỗ, dịch, và bỏ luôn đoạn phim của một câu.
  - Mở được video có sẵn để dựng. Xuất MP4 720p, 1080p, 4K ở 30 hoặc 60 hình/giây, hoặc GIF.
- **Hướng dẫn trong app** (chân thanh bên, menu Trợ giúp): bài cho từng tính năng, tìm được không cần dấu, phím tắt trong bài theo đúng phím bạn đang đặt, có nút mở thẳng tính năng. Nút **?** ở thanh công cụ, hoặc ⌘/, mở đúng bài của mục đang xem.
- **`vflow convert`** và hai công cụ MCP `list_conversions`, `convert_files`: agent và script gọi được phần đổi tệp.

### Thay đổi
- **Nhẹ máy hơn:**
  - Model nhanh nhận dạng bằng 2 luồng thay vì 4: bớt khoảng 40% CPU mỗi câu, câu 10 giây chậm thêm khoảng 0,02 giây.
  - Model tự nhả khỏi bộ nhớ sau 5 phút không dùng (trước là 15), và tự nạp lại ngay khi bấm phím nói. Đổi ở Cài đặt › Nâng cao.
  - Cửa sổ chưa mở thì chưa dựng giao diện (có ích khi tắt "Hiện cửa sổ khi mở app").
  - Chữ chạy trực tiếp chỉ nhận dạng 20 giây cuối và nghỉ khi bạn ngừng nói, nên ghi rảnh tay lâu không nặng dần.
  - Khi không ai xem, vflow đánh thức máy thưa hơn nhiều. Dê chạy chậm hơn khi máy bận, và đứng yên ở chế độ nguồn điện thấp.

### Sửa
- ⌘V, ⌘C, ⌘X, ⌘A, ⌘Z không có tác dụng trong các ô nhập của cửa sổ vflow (Từ điển, Snippets, Cài đặt…).
- Quay màn hình: màu đậm không còn nhạt hơn thật; bảng chọn nguồn quay không còn biến mất khi gọi bằng phím tắt từ app khác; bảng điều khiển nằm ở mép dưới thay vì giữa màn hình.
- Bật dê trên thanh menu mà chưa từng bấm vào nó: thoát app (hoặc tắt dê) làm vflow sập và để engine chạy lại một mình. Lỗi có từ 0.5.0.

### Đã biết
- Đổi PDF sang DOCX chỉ giữ chữ, không giữ cách dàn trang. Chưa có trình sửa PDF, và chưa đọc bảng tính, trình chiếu, Pages, EPUB.
- Trình dựng quay màn hình: chưa ghép được nhiều bản quay, chưa có hiệu ứng chuyển cảnh, và không có link chia sẻ (vflow không có máy chủ).

## [0.5.0] - 2026-12-30

### Thêm
- **Tài nguyên máy** (thanh bên › Công cụ, ⌘9): CPU, bộ nhớ, mạng, ổ đĩa và pin, cập nhật mỗi 2 giây, kèm đồ thị 2 phút gần nhất. Số liệu chỉ đọc trên máy, không cần quyền nào.
- **Dê chạy trên thanh menu** (mặc định tắt, bật ở mục Tài nguyên máy): CPU và bộ nhớ dùng càng nhiều, dê chạy càng nhanh, bấm vào dê để xem số liệu; có thể hiện thêm % CPU hoặc bộ nhớ bên cạnh. Bật "Giảm chuyển động" của macOS thì dê đứng yên.

### Sửa
- Bấm biểu tượng vflow trên thanh menu khi một app khác đang toàn màn hình: menu giờ hiện ra, trước đây biểu tượng chỉ sáng lên.

### Đã biết
- Thanh menu đầy hoặc có notch: macOS có thể giấu dê. Giữ ⌘ rồi kéo dê sang phải để đổi chỗ.

## [0.4.0] - 2026-12-29

### Thêm
- **Nói tiếng Việt, ra tiếng Anh hoặc tiếng Trung:** menu có sẵn *Dịch sang tiếng Anh* và *Dịch sang tiếng Trung*; ở Tổng quan và Cài đặt đổi ngôn ngữ bằng một lần bấm. Giữ phím nói rồi chạm ⇧ trái để câu đó ra tiếng Anh, chạm ⌃ trái để ra tiếng Trung; chạm nhầm thì chạm phím kia để đổi.
- **Tự dịch theo ứng dụng hoặc website:** thêm luật *Dịch sang tiếng Anh/Trung* ở Cài đặt › Ứng dụng, dùng khi chế độ là Tự động. Mặc định không có luật nào.

### Đổi
- **Command Mode mặc định chuyển từ ⌃ trái sang ⌥ phải** (giữ ⌥ trái rồi bấm ⌥ phải), nhường ⌃ trái cho dịch tiếng Trung. Muốn dùng lại ⌃ trái: Cài đặt › Giọng nói › Command Mode; khi đó ⌃ trái không dịch.
- Bản dịch tự nhiên hơn: câu hỏi và câu nhờ được dịch thay vì bị trả lời, giữ nguyên lệnh và thuật ngữ. Tên người Việt giữ nguyên dấu, dấu câu tiếng Trung đúng kiểu, bỏ lời chú thích model tự thêm. Kết quả sai ngôn ngữ đích thì bị chặn, không chèn.
- Máy chủ LLM lỗi khi dịch: báo rõ là do máy chủ và nhắc kiểm tra đăng nhập.

### Đã biết
- Dịch cần máy chủ LLM bạn tự cấu hình; chữ (không phải âm thanh) được gửi tới đó.
- Tên người hai chữ dễ lẫn với từ thường (ví dụ "quốc bảo") có thể bị hiểu sai khi dịch; thêm tên đó vào Từ điển để viết hoa sẵn.

## [0.3.1] - 2026-12-27

### Sửa
- App nhẹ hơn khi cửa sổ đang mở và phản hồi nhanh hơn lúc bắt đầu/kết thúc đọc chính tả: không còn hỏi hệ thống trạng thái "Bật khi đăng nhập" (chặn giao diện 0,2–0,4 giây mỗi lần) ở mỗi lượt cập nhật, và không vẽ lại khi không có gì đổi.

## [0.3.0] - 2026-12-27

### Thêm
- **Chụp màn hình kiểu Zalo:** phím tắt **⌃⌘A** (đổi/tắt ở Cài đặt › Phím tắt) hoặc menu "Chụp màn hình". Kéo để chọn vùng, hoặc bấm để chọn cả cửa sổ đang rê qua; kéo tay nắm/dời vùng; vẽ chú thích (hình chữ nhật, elip, mũi tên, bút, chữ gõ được tiếng Việt, làm mờ/mosaic; 6 màu, 3 độ dày; giữ ⇧ để vuông/tròn/mũi tên 45°; ⌘Z hoàn tác); **Sao chép** (Enter) hoặc **Lưu…** (⌘S, PNG); Esc để huỷ. Ảnh xuất ra giữ độ phân giải Retina gốc. Hỗ trợ nhiều màn hình.
- Tính năng này cần thêm quyền **Ghi màn hình** (chỉ khi bạn dùng; không thuộc 3 quyền bắt buộc, không đổi tờ Chào mừng): vflow xin lần đầu bạn chụp, sau đó bật ở Cài đặt hệ thống rồi **thoát hẳn và mở lại** vflow. Ảnh chỉ nằm trong máy: không gửi đi đâu, chỉ ghi ra đĩa khi bấm Lưu, chỉ lên clipboard khi bấm Sao chép.
- **Chụp màn hình — bản mở rộng:**
  - **Chú thích mới:** *Che kín* (khối đen đặc, che hẳn nội dung), mosaic ô lớn hơn (10/16/24 pt, khó khôi phục chữ), *đánh số bước* ①②③ (tự tăng, tính lại khi hoàn tác), *bút dạ* (nửa trong suốt, chữ bên dưới vẫn đọc được), *mũi tên cong*.
  - **Sao chép chữ (OCR):** đọc chữ trong vùng chọn bằng Vision, chạy hoàn toàn trên máy (ưu tiên tiếng Việt + tiếng Anh), chép vào clipboard và hiện thẻ kết quả.
  - **Gợi ý che:** tự tìm thông tin nhạy cảm trong vùng chọn (email, số điện thoại, số thẻ/tài khoản dài, mật khẩu/OTP/khoá API) và thêm các ô che kín trong MỘT nhóm hoàn tác (⌘Z gỡ cả nhóm). Là gợi ý — vẫn phải tự xem lại trước khi gửi ảnh đi.
  - **Dịch chữ trong ảnh:** gửi CHỮ đã nhận dạng (không gửi ảnh) tới chế độ Dịch hiện có; chỉ khi bạn bấm nút và chỉ khi đã bật "Dịch" (đám mây) ở Cài đặt › Nâng cao.
  - **Ghim ảnh lên màn hình:** cửa sổ nổi đúng chỗ vùng vừa chọn, kéo được, cuộn/chụm để phóng-thu, đổi độ trong suốt, nhấp đúp hoặc Esc để đóng; tối đa 20 ảnh; menu có "Đóng tất cả ảnh ghim".
  - **Chụp lại vùng vừa chụp** (⌃⌘R, đổi ở Cài đặt › Phím tắt) và **chụp hẹn giờ** 3/5/10 giây (menu thanh trạng thái; HUD được thu về trước khi chụp để không lọt vào ảnh).
  - **Kính lúp + lấy mã màu:** con trỏ có đường kẻ ngang/dọc tự vẽ (ứng dụng không hoạt động thì hệ thống bỏ qua lệnh đổi con trỏ), kính lúp phóng pixel và hiện mã `#RRGGBB`; phím **C** chép mã màu.
  - **Kéo ảnh ra khỏi thanh công cụ** thả vào Zalo/Mail/Finder/trình duyệt (PNG; tệp tạm 0600 trong thư mục 0700, xoá khi xong và khi khởi động).
  - **Chụp cuộn:** đóng lớp phủ, vflow tự cuộn xuống từng bước, chụp và ghép thành MỘT ảnh dài rồi sao chép; Esc để dừng sớm (giữ phần đã ghép). Tự đảo chiều cuộn nếu bị ngược, dừng khi hết trang/nội dung đổi, trần 40 khung và 24.000 px cao. Cần quyền **Trợ năng**.
  - **Đọc chú thích bằng giọng:** khi lớp phủ đang mở và đang gõ chữ chú thích, giữ phím nói như thường — chữ nhận dạng được vào ô chú thích, KHÔNG dán vào ứng dụng phía sau (lớp phủ hiện nhãn "Đang nghe…/Đang xử lý…").
  - **Lịch sử ảnh chụp (tuỳ chọn, MẶC ĐỊNH TẮT):** Cài đặt › Phím tắt › Lịch sử ảnh chụp — lưu ảnh vừa sao chép/lưu/ghim vào `<VFLOW_HOME>/screenshots` (thư mục 0700, tệp 0600), tự xoá theo số ngày (mặc định 7) / dung lượng (500 MB) / tối đa 300 ảnh, dọn cả lúc khởi động kể cả khi đang tắt; menu "Ảnh chụp gần đây", mở thư mục, xoá toàn bộ (có hỏi lại).
  - **Mục "Chụp màn hình" trong cửa sổ chính** (thanh bên › Công cụ, ⌘4): nút **Chụp ngay**, **Chụp lại vùng vừa chụp**, **Hẹn giờ** 3/5/10 giây, "Đóng N ảnh ghim", danh sách mọi công cụ có trong lúc chụp, trạng thái quyền Ghi màn hình/Trợ năng (kèm nút mở Cài đặt hệ thống) và "Ảnh chụp gần đây" (bật/tắt lịch sử, ảnh thu nhỏ, Mở/Hiện trong Finder). Bấm chụp từ cửa sổ vflow thì cửa sổ chính/Cài đặt được ẩn trước để không lọt vào ảnh. Phím chuyển mục Từ điển/Snippets đổi từ ⌘4/⌘5 thành ⌘5/⌘6. `--open-tab chupmanhinh`.
- **Chọn model nhận dạng ngay trong Cài đặt › Giọng nói** (đầu tab, mục "Model nhận dạng"): ô chọn các model ĐÃ TẢI kèm dòng đánh đổi (tốc độ/RAM/giấy phép) của model đang chọn; chọn xong vflow nạp thử model ngay (lỗi hiện tại chỗ, giữ lựa chọn cũ) rồi mới lưu. Tải thêm/xoá/xem giấy phép vẫn ở "Quản lý model…". "Mặc định của engine" = dùng `default_model` trong cấu hình engine.
- **Nhận dạng:** thêm model `qwen3-asr-0.6b` (Apache-2.0, đa ngôn ngữ, ~838 MiB) và `vietnote-78m`/`vietnote-78m-streaming` (Việt pha Anh, cấm thương mại). `cohere-transcribe-2-nano` có trong danh sách nhưng đang khoá, chờ bản sherpa-onnx hỗ trợ. Model mặc định không đổi.
- **Số đọc thành chữ số**, **chế độ tự tạo bằng prompt riêng**, **luật theo website**, **lệnh thoại gán phím tắt**, **đọc tên tệp ⇒ `@đường/dẫn`**, **script tự sửa chữ trước khi dán** (mặc định tắt).
- **LLM chạy trong máy** cho Gọn, Thư, Command Mode, chế độ tự tạo và tóm tắt họp: chữ không rời máy, dùng được cả khi tắt đám mây.
- **Đọc chính tả:** hoàn tác khi lỡ huỷ (8 giây), âm báo bằng âm có sẵn của macOS, giảm âm lượng máy khi nói, dịch một lần bằng ⇧ trái, gõ trực tiếp ở nơi chặn dán, học từ chỗ sửa ngay trong ô vừa dán (mặc định tắt), nhận dạng lại câu cũ bằng model khác, tự nhả model khi rảnh.
- **Vừa nói vừa khoanh màn hình** (⌃⌘X) và **quay màn hình MP4/GIF** (⌃⌘E).
- **Chụp màn hình:** ảnh thu nhỏ nổi, đọc QR, nền đẹp, spotlight, mở lại để sửa chú thích, dịch đè lên ảnh, OCR bảng ra TSV/Markdown.
- **Tệp âm thanh/video ra chữ, SRT, VTT**; **ghi chú cuộc họp** có tách người nói và tóm tắt; **đọc to** đoạn đang chọn (⌃⌘S).
- **Điều khiển từ ngoài:** `vflow://`, Phím tắt macOS, `vflow app …`, và máy chủ MCP `vflow mcp`.
- **Nhập từ điển/snippets** từ Wispr Flow, Superwhisper, CSV/JSON; **kiểm tra bản mới** (mặc định tắt, không tự thay app).
- **Hiệu chỉnh theo giọng** (Cài đặt › Giọng nói): đọc 25–30 câu mẫu, vflow chấm từng model đã tải trên giọng bạn (độ đúng, thuật ngữ bắt được, thời gian mỗi câu), đề xuất model và cách nói nên thêm vào từ điển. Bản ghi chỉ nằm trên máy, xoá được.
- **Sửa câu vừa nói bằng lời:** trong 30 giây sau khi chèn, nói "đổi A thành B", "xoá câu cuối", "viết hoa A". Chỉ chạy khi bạn chưa bấm phím hay chuột; không cần LLM.
- **Chế độ Giao việc cho agent:** viết câu dài thành yêu cầu gọn cho coding agent, tự bật trong các app bạn chọn. Đầu ra thêm tên tệp, số hoặc đổi phủ định thì bị bỏ, dùng lại lời nói.
- **Ghi nhanh (⌃⌘N):** ghi vào nhật ký ngày trong vault Obsidian; câu có ý nhắc và giờ rõ ràng thì thêm vào Lời nhắc của macOS. Có cả `vflow://note` và Phím tắt macOS.
- **Từ điển khớp gần âm** (mặc định tắt): nhận cả cụm nghe gần giống cách nói đã lưu.
- **Hiểu chữ quanh con trỏ** (mặc định tắt): viết hoa, dấu cách và tên riêng theo chữ có sẵn; chỉ trong máy.
- **Phát hành:** ký Developer ID và công chứng khi có bí mật; tự sinh Homebrew cask.

### Đổi
- **Nhẹ máy hơn hẳn lúc rảnh:** mỗi model nhận dạng chạy trong một tiến trình riêng và tắt hẳn sau thời gian rảnh, nên RAM được trả lại thật (trước đây engine vẫn giữ hàng trăm MB dù báo đã nhả). Không còn nạp model lúc mở app; model nạp khi bạn bắt đầu nói.
- **Giao diện cửa sổ chính gọn và đồng nhất hơn:** mỗi mục có tiêu đề và dòng mô tả ở đầu trang (bỏ tên trang trên thanh công cụ), Tổng quan đưa số liệu hôm nay lên trên và xếp thẳng hàng thẻ chế độ, nhóm trong thanh bên gập lại được.
- **Cài đặt nằm ngay trong cửa sổ chính:** bấm Cài đặt ở chân thanh bên, bánh răng, ⌘, hay menu đều chuyển sang mục Cài đặt, không mở cửa sổ khác. Trang chọn, tải và xoá model cũng nằm trong đó, có nút quay lại.
- **Bỏ màu cam:** app dùng màu nhấn bạn chọn trong Cài đặt hệ thống của macOS, chỉ ở nút chính và mục đang chọn; phần còn lại trung tính, cảnh báo màu vàng, logo trong app đơn sắc.
- Ký hiệu theo ngữ cảnh ("gạch dưới" ⇒ `_`) chạy cả trong Orca.
- Từ điển tự nạp lại khi tệp bị chương trình khác sửa, không ghi đè lên thay đổi đó.
- Nâng `sherpa-onnx-node` lên 2.0.4.
- Nhãn "gửi ra ngoài/trong máy" của từng chế độ nay theo nơi chạy LLM đang chọn.
- Thanh ghi âm mặc định giờ là **Dynamic Island**: một viên thuốc đen lơ lửng ngay dưới notch, mọc ra từ notch khi bắt đầu ghi và thu lại khi xong (máy không có notch: ngay dưới thanh menu). Nhãn trạng thái nằm giữa viên; ánh sáng kiểu Siri tiết chế (trắng lạnh/xanh dịu) chạy dọc mép dưới, cao và sáng theo giọng nói (khi xử lý thì "thở", khi lỗi chuyển đỏ); chữ chạy trực tiếp nằm dưới nhãn. Tôn trọng Giảm chuyển động (ánh sáng đứng yên, chỉ mờ dần, không nhún). Cài đặt › Chung › Thanh ghi âm › Vị trí vẫn cho chọn lại "Dưới màn hình" / "Cạnh notch"; ai đã chọn tay từ trước thì giữ nguyên lựa chọn.

### Sửa
- App không còn treo cứng (giao diện, phím tắt, đồng hồ) khi hệ thống âm thanh (coreaudiod) phản hồi chậm hoặc kẹt lúc bắt đầu ghi âm — thường gặp khi có micro iPhone (Continuity) hoặc thiết bị âm thanh vừa đổi. Việc mở micro giờ chạy trên hàng đợi nền với hạn chót 3 giây; quá hạn thì báo lỗi "micro hoặc âm thanh hệ thống không phản hồi" thay vì đứng im. Áp dụng cả cho ghi âm chính và sheet Dạy từ.
- Engine: Whisper được nạp ngay với đúng `stt_language` thay vì nạp rỗng rồi dựng lại cả model (~1 GB) ở câu nói đầu tiên — bỏ ~1 giây trễ và đỉnh RAM gấp đôi ở câu đầu sau khi engine khởi động.
- App đóng gọn khi hệ thống yêu cầu dừng (SIGTERM) thay vì crash.
- Dùng model Claude làm LLM: câu ngắn không còn bị trả về rỗng và kết quả dài không còn bị cắt giữa chừng.
- Model đã tải nhưng đang nhả không còn bị coi là "chưa có model sẵn sàng" (biểu tượng thanh menu, Tổng quan, danh sách ngôn ngữ).
- Dịch thất bại giờ báo đúng lý do và giữ bản ghi để thử lại, thay vì báo "Không nghe thấy gì" rồi xoá mất câu nói.
- Model streaming không còn mất chữ cuối câu (đệm im lặng ngắn hơn một khúc xử lý).
- Đọc chữ (OCR) và mã QR trong ảnh chụp, chép lời tệp âm thanh/video và xuất GIF không còn có thể kẹt vĩnh viễn, kéo theo cả app, trên máy ít nhân hoặc đang bận.

### Đã biết
- Chưa kiểm trên máy thật: chụp/quay màn hình, phím tắt mới, micro và tiếng máy trong cuộc họp, gõ trực tiếp, giảm âm lượng (xem `docs/manual-test-checklist.md`).
- LLM 1,5B trong máy bị chặn dịch vì sai nghĩa; bản 4B có thể nhầm ngôi xưng. Thư do model nhỏ soạn có thể thêm ý.
- Chép tệp dài: chữ ở chỗ nối hai khúc có thể lặp nếu model nghe hai lượt khác nhau.
- Micro mở chậm hơn 3 giây (dù bình thường) sẽ bị báo lỗi; nhả phím rất nhanh trước khi micro lên gửi âm thanh rỗng như một cú chạm nhanh; engine âm thanh bị kẹt thật sẽ giữ một luồng nền cho tới khi hệ thống nhả.
- Chụp cuộn: footer dính (thanh cố định ở đáy) bị lặp ở mỗi mối nối; nội dung lặp tuần hoàn hoàn toàn (bảng kẻ đều) có thể bị ghép lệch; cuộn có hoạt ảnh quá lâu hoặc trang tải thêm khi cuộn làm dừng sớm. Chiều cuộn thật (cuộn tự nhiên) chưa kiểm trên máy thật — bộ điều phối tự thử chiều ngược nếu thấy ngược.
- Gợi ý che dựa trên chữ Vision đọc được và luật mẫu: có thể sót (chữ mờ/nhỏ, ảnh chụp có nhiễu) và che thừa. Không thay thế việc tự kiểm tra.
- Hiệu chỉnh theo giọng, sửa câu bằng lời, ghi nhanh và giao việc cho agent mới được thử bằng giọng tổng hợp của macOS, chưa thử bằng giọng người qua micro.
- Từ điển khớp gần âm có thể sửa nhầm lời nói thường (ví dụ "một giờ" thành "merge") nên mặc định tắt. Số đo: `eval/reports/2026-12-27-dictionary-fuzzy.md`.
- Khi thêm app vào *Giao việc cho agent*, câu từ 20 từ trở lên nói trong app đó được gửi dạng chữ tới máy chủ LLM bạn đã cấu hình.

## [0.2.0] - 2026-10-31

### Nhận dạng đa ngôn ngữ
- Thêm Whisper (OpenAI, giấy phép **MIT**) làm lựa chọn STT song song với `zipformer-vi-30m`: `whisper-tiny-multilingual` (đã có checksum trong registry) và `whisper-base`/`whisper-small` (thêm vào registry). Màn hình chọn model mới trong app liệt kê từng lựa chọn kèm đánh đổi thật (dung lượng, RAM, độ trễ) để người dùng tự quyết, **không đổi model mặc định**.
- Gỡ **SenseVoice** khỏi registry: không hỗ trợ tiếng Việt theo tài liệu chính thức, và giấy phép TRỌNG SỐ model (khác giấy phép mã nguồn MIT) mơ hồ về thương mại — xem `eval/reports/2026-10-30-multilingual.md`.
- Sửa lỗi: tham số `stt_language` (`vi`/`en`/tự nhận biết) của API trước đây chỉ được dùng để kiểm năng lực model, **không hề** đổi hành vi giải mã thật của Whisper (luôn tự nhận biết ngầm). Giờ áp dụng đúng tham số được chọn.
- Sửa lỗi: Whisper trả dấu câu kép ở một số câu do hậu xử lý cộng thêm dấu câu sẵn có trong văn bản gốc.
- Sửa lỗi: từ điển cá nhân (phiên âm) không hoạt động trên văn bản đã có dấu câu/viết hoa chuẩn (như Whisper trả về) vì so khớp theo dạng chưa chuẩn hoá.

### Chế độ Dịch
- Thêm chế độ Dịch: gửi văn bản tiếng Việt ra ngoài máy qua endpoint LLM do người dùng tự cấu hình để dịch sang ngôn ngữ khác, có lựa chọn độ trang trọng. Có bộ chặn (guard) từ chối kết quả là lời bình, quá ngắn/quá dài bất thường, hoặc vẫn còn nguyên tiếng Việt (dịch thất bại âm thầm thay vì trả sai). Chế độ `auto` (theo ứng dụng) **không bao giờ** tự chọn Dịch — phải người dùng chọn tay, vì đây là đường duy nhất chủ động gửi nội dung ra ngoài máy.

### Đã biết / đánh đổi (đọc kỹ trước khi đổi mặc định)
- **Whisper làm từ điển cá nhân (phiên âm) kém hiệu quả hơn hẳn zipformer**: trên bộ đo 36 câu, từ điển sửa đúng 2/36 câu cho zipformer nhưng 0/36 cho Whisper — lỗi của Whisper (nhận nhầm ngôn ngữ, lặp vô nghĩa) khác bản chất với lỗi phiên âm gần-âm mà từ điển hiện tại được thiết kế để bắt.
- **Mọi số đo trong `eval/reports/2026-10-30-multilingual.md` là từ giọng TỔNG HỢP** (`say` của macOS), **KHÔNG phải giọng người dùng thật** — WER/CER/RTF/RAM giữa `whisper-tiny/base/small` và `zipformer-vi-30m` trên 36 câu chỉ mang tính tham khảo; quyết định đổi mặc định cần đo lại bằng giọng thật trước.
- `whisper-base`/`whisper-small` chưa có số đo "sau post-processing/từ điển" qua engine thật (ngoài phạm vi registry hiện tại khi đo); chỉ có số "thô" qua gọi trực tiếp sherpa-onnx.

## [0.1.0] - 2026-10-27

Bản đầu tiên. Tổng hợp từ lịch sử `git log` của repo (các đợt M0–M4, E1–E2, C1–C4, U1–U3, V1–V2, nhóm A và các bản sửa).

### Nhận dạng giọng nói và engine
- Engine Node cục bộ (`127.0.0.1`, token Bearer) nhận dạng tiếng Việt bằng model `zipformer-vi-30m` qua sherpa-onnx trên CPU; có model streaming tuỳ chọn và nhà cung cấp STT từ xa (PhoWhisper-large qua máy chủ riêng, theo `contract/remote-stt.md`).
- Tải model có kiểm sha256 (`vflow models pull`); CLI `vflow` (transcribe, models, serve, snippets, settings, bench, eval, doctor, record-set, compare).
- Công cụ đo WER/CER/RTF/RAM và bộ câu thoại mẫu trong `eval/`.
- Ghi âm dài tới 20 phút (STT chia đoạn có chồng lấn để RAM không tăng theo độ dài).

### Hậu xử lý và chế độ
- Từ điển cá nhân (kèm hạt giống thuật ngữ chung), gợi ý từ mới từ các lần sửa lặp lại, **dạy từ bằng giọng** (nghe thử → thêm vào từ điển).
- Chế độ Thường · Làm sạch · Lập trình · Gọn · Thư · Tự động theo ứng dụng (mặc định chỉ chọn chế độ chạy trong máy, không gọi LLM); luật theo ứng dụng sửa được.
- **Lệnh dấu câu bằng giọng** và **ký hiệu theo ngữ cảnh** (terminal/IDE/chat); quy tắc đọc kiểu lập trình (snake_case, camelCase…).
- **Snippets**, hành động "nhấn enter" ở cuối câu, giọng điệu (neutral/formal/casual), chế độ nói nhỏ.
- Làm gọn/viết lại/Command Mode qua endpoint tương thích OpenAI do người dùng tự cấu hình, có guard chống thêm nội dung và bản dự phòng cục bộ khi lỗi/quá giờ.
- Thống kê cục bộ (số từ, chuỗi ngày, WPM, ứng dụng dùng nhiều), xuất/nhập dữ liệu, chẩn đoán không chứa bí mật.
- **Lưu âm thanh tuỳ chọn, mặc định TẮT:** có ngân sách MB, hạn ngày, tự dựng lại mục lục an toàn, xuất ZIP.

### App macOS
- Giữ ⌥ trái để nói, đúp ⌥ trái ghi hands-free, Esc huỷ, Command Mode (⌥ + ⌃); chèn chữ bằng clipboard + ⌘V rồi khôi phục clipboard.
- App thường: Dock, ⌘-Tab, cửa sổ chính (Tổng quan, Thống kê, Lịch sử, Từ điển, Snippets) và cửa sổ Cài đặt riêng; biểu tượng thanh menu phụ.
- Thanh trạng thái ghi âm với sóng âm, xem chữ chạy trực tiếp, tuỳ chọn vị trí (dưới màn hình / cạnh notch) và cỡ; giao diện sáng/tối/theo hệ thống; chọn micro, tự dừng khi im lặng, phục hồi khi micro đổi tuyến.
- Phím tắt tuỳ chỉnh, chèn lại câu vừa rồi, lịch sử theo ngày, tờ Chào mừng hướng dẫn cấp 3 quyền, cảnh báo xung đột với app đọc chính tả khác.
- Đóng gói tự đủ (Node 22 + engine), ký ad-hoc hoặc bằng danh tính ký cục bộ; script cài/gỡ; công cụ chụp ảnh giao diện ngoài màn hình (`client/scripts/snapshot.sh`).

### Giấy phép và tài liệu
- Mã nguồn theo **Apache-2.0** (`LICENSE`); `NOTICE` liệt kê thành phần bên thứ ba; model `zipformer-vi-30m` là **CC-BY-NC-ND-4.0** (chỉ phi thương mại, cấm bản sửa đổi) và **không kèm theo bản phát hành công khai**.
- `README.md` cho người dùng, `CONTRIBUTING.md`, `SECURITY.md`, quy trình phát hành và quyết định giấy phép trong `docs/`.
- Workflow GitHub Actions phát hành bản dựng không kèm model, chưa công chứng.

### Đã biết / chưa làm
- Chưa có số đo chất lượng công khai; model thuần Việt kém ở từ tiếng Anh xen câu.
- Chỉ Apple Silicon, macOS 14+. App **chưa được Apple công chứng** — người dùng phải tự gỡ chặn (xem README).
- Tăng cường từ khoá (`vocab_boost`/hotwords) đã thử và **gỡ bỏ** sau khi đo không cải thiện.
