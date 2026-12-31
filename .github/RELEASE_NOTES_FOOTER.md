---

### Tải về và cài đặt

- `vflow-<phiên bản>-macos-arm64.zip` — app cho **Mac Apple Silicon, macOS 14 trở lên** (không có bản Intel). Kèm `LICENSE` và `NOTICE`.
- `…zip.sha256` — đối chiếu bằng: `shasum -a 256 -c vflow-<phiên bản>-macos-arm64.zip.sha256` (chạy trong thư mục chứa cả hai tệp).
- `vflow.rb` — cask Homebrew của bản này dành cho người duy trì tap; người cài bằng tay chỉ cần ZIP và SHA-256.

### Model KHÔNG kèm theo

Bản phát hành này **không chứa model nhận dạng giọng nói**. Lần đầu mở app, app xin tải model `tinyasr-vi` (~40 MB, **Apache-2.0**, dùng thương mại được). Máy nâng cấp từ 0.7 trở về trước vẫn dùng tiếp model `zipformer-vi-30m` đã tải: model đó **chỉ được dùng phi thương mại** (CC-BY-NC-ND-4.0), đổi ở *Cài đặt › Giọng nói*. Xem `NOTICE`.

### Quyền riêng tư

Đọc chính tả cục bộ không gửi âm thanh ra ngoài. Tính năng ghi cuộc họp, quay màn hình và tuỳ chọn lưu âm thanh ghi dữ liệu vào máy. Nếu bạn chọn nhận dạng qua mạng hoặc xử lý văn bản qua LLM từ xa, dữ liệu tương ứng được gửi tới máy chủ mà bạn đã cấu hình. Không telemetry, không tự cài bản cập nhật.
