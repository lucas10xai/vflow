# Đo khớp gần âm trong từ điển

**Chốt:** dùng ngưỡng khoảng cách `0.085`, chênh lệch tối thiểu giữa hai thuật ngữ lớn hơn `0.025`; đề xuất `dictionary_fuzzy` **tắt mặc định**. Khi bật, `đi lôi` và `đi bờ lôi` có thể thành `deploy`. Bộ đo tìm thấy **2 lần sửa nhầm thêm trên 17.702 từ**, trong đó lời thường ngày **1/3.182 từ**. Cả hai đạt mục tiêu quan sát ≤ 1 lần/2.000 từ, nhưng có lần sửa nhầm cụm thông dụng `một giờ`. Chưa có cơ sở bật cho mọi người dùng.

## Cách đo

Chạy `node eval/dictionary-fuzzy-bench.mjs` từ gốc repo; `--tune-only` bỏ bước kiểm tập giữ riêng và đo tốc độ. Không nạp model, không dùng từ điển hay dữ liệu ghi âm cá nhân. Các lượt đo độ đúng dùng cả 149 mục từ `config/dictionary.seed.json`. Từ được đếm theo tokenizer của engine (các âm tiết viết rời tính riêng).

- **Âm tính (17.702 từ):** [văn bản đời thường tự soạn](../dictionary-fuzzy-everyday.txt) 3.182 từ, `eval/prompts/vi-en-40.txt` 505 từ, `eval/multilingual/corpus.json` 366 từ chỉ lấy câu có tiếng Việt và bỏ nhóm D vốn cố tình phiên âm thuật ngữ, và 13.649 từ trong `README.md`, `CONTRIBUTING.md`, `docs/manual-test-checklist.md`, `contract/engine-api.md` sau khi bỏ khối mã và đích liên kết. Giữ cả ngữ cảnh Anh–Việt trong văn bản tham chiếu. Đếm mỗi lần thực sự đổi chữ do `dictionary_fuzzy` là một lỗi mới; 16 lần đổi do khớp đúng đã có từ trước được thống kê riêng, không quy cho khớp gần.
- **Dương tính:** hai tập tự soạn tách hẳn theo thuật ngữ: 29 biến thể chỉnh ngưỡng và 84 biến thể giữ riêng. Mọi biến thể đều khác toàn bộ cách nói trong từ điển ngay cả sau khi gấp dấu thanh. Chỉ tính đúng khi toàn bộ đoạn ra đúng thuật ngữ và có dùng khớp gần; khớp đúng một mảnh thành thuật ngữ khác không được tính. Không có câu đọc thật hay đầu ra thật từ `zipformer-vi-30m`, nên kết quả không phải recall của STT.

| Ngưỡng | Sửa nhầm mới / 17.702 từ | Riêng đời thường / 3.182 từ | Bắt đúng / 29 mẫu chỉnh | Sửa sai do khớp gần / 29 |
|---:|---:|---:|---:|---:|
| 0,025 | 0 | 0 | 6 | 0 |
| 0,040 | 0 | 0 | 17 | 0 |
| 0,055 | 1 | 1 | 19 | 0 |
| 0,070 | 2 | 1 | 21 | 0 |
| **0,085** | **2** | **1** | **22** | **0** |
| 0,100 | 6 | 2 | 22 | 0 |
| 0,120 | 8 | 3 | 22 | 1 |

`0.040` không có lỗi quan sát được, nhưng không bắt hai ví dụ `deploy` trên. `0.085` bắt thêm một mẫu chỉnh so với `0.070` mà không tăng lỗi quan sát được; cao hơn thì lỗi tăng mà số bắt đúng không tăng. Ở ngưỡng đã chọn, lỗi mới gồm `một giờ → merge` (đời thường) và `cờ dòng → cron` (tài liệu). Một lượt thử riêng chuyển từng đoạn xuống chữ thường và bỏ dấu câu vẫn cho 2/17.702 lần sửa nhầm mới; không cộng hai lượt vì dùng cùng văn bản.

**Kiểm giữ riêng tại `0.085`: 53/84 đúng (63,1%)**, 22 giữ nguyên, 9 bị đổi không đúng do khớp đúng từ trước, 0 bị đổi không đúng có sử dụng khớp gần. Kết quả có thể khác trên từ điển cá nhân và văn bản nói thật. Chỉ mục cần ít nhất một âm neo cùng nhóm và chỉ cho thêm/bớt một âm đệm *ở giữa* cụm; đổi vần quá xa, mất âm chính hoặc toàn cụm thành từ bản ngữ có thể không bắt được. Một âm tiết bản ngữ được giữ nguyên trong lượt khớp gần, kể cả khi từ đó hiếm; khớp đúng không đổi quy tắc.

## Độ trễ

Apple M1 Pro, Node v22.23.2. Mỗi bộ có 5.000 mục (hạt giống và mục giả có tiền tố chung); 12 đoạn khác nhau, mỗi đoạn 200 token không dấu câu và chứa một biến thể `deploy`. Làm nóng 36 lần, đo 240 lượt `applyPreview`; thêm 12 lượt `apply` có ghi lượt dùng đồng bộ ra tệp tạm. Số đo tính bằng ms.

| Số biến thể | Đọc tệp + tạo chỉ mục | Xem trước đầu tiên sau mở | Xem trước p50 / p95 / tối đa | Áp dụng + ghi lượt dùng p50 / tối đa |
|---:|---:|---:|---:|---:|
| 19.945 | 147,26 | 1,60 | 1,39 / 1,94 / 2,88 | 6,79 / 14,78 |
| 97.561 | 549,65 | 2,81 | 2,12 / 3,98 / 10,81 | 14,25 / 23,71 |

Tất cả lượt khớp **không ghi đĩa** dưới 15 ms khi chỉ mục đã sẵn sàng. Lượt `apply` phải lưu lượt dùng đồng bộ; bộ lớn có lượt vượt 15 ms. Mở/nạp lại từ điển hoặc bật khớp gần khi chỉ mục chưa có cũng phải trả chi phí dựng lại.

## Tệp dùng chung

Engine đối chiếu `ino:mtimeMs:size` trước khi đọc, trước khi cập nhật lượt dùng, và kiểm tra lại ngay trước khi đổi tên tệp tạm. Tệp không hợp lệ báo lỗi thay vì dùng bản cũ. Hai lượt ghi chồng nhau được phát hiện ở bước kiểm tra cuối thì bỏ cập nhật lượt dùng, không ghi đè phiên bản mới. Đây không phải khóa liên tiến trình: vẫn có cửa sổ rất nhỏ nếu tiến trình khác đổi tệp đúng giữa kiểm tra cuối và `rename`. Hai phép `replaceAll` cạnh tranh vẫn có nghĩa là lần ghi cuối thay cả danh sách.

Kiểm tự động: `node --test engine/post/phonetic.test.js engine/post/dictionary.test.js engine/post/pipeline.test.js` — 35 đạt, 0 lỗi.
