# So sánh ASR cục bộ: Zipformer, VietNote, Cohere và Qwen3

**Chưa đo nhận dạng thật trong lượt này.** Máy 16 GiB báo `kern.memorystatus_vm_pressure_level: 2` và `vm.swapusage: total = 10240.00M, used = 9598.94M, free = 641.06M`; không tải/nạp model khi bộ nhớ đang chịu áp lực. Không có số ước lượng cho WER/CER, từ tiếng Anh đúng, RTF, RSS đỉnh hay thời gian nạp.

| Model | WER/CER | Từ Anh đúng | RTF | RSS đỉnh | Nạp |
|---|---|---|---|---|---|
| `zipformer-vi-30m` | Chưa đo | Chưa đo | Chưa đo | Chưa đo | Chưa đo |
| `vietnote-78m` | Chưa đo | Chưa đo | Chưa đo | Chưa đo | Chưa đo |
| `vietnote-78m-streaming` | Chưa đo | Chưa đo | Chưa đo | Chưa đo | Chưa đo |
| `cohere-transcribe-2-nano` | Chặn bởi runtime | — | — | — | — |
| `whisper-tiny-multilingual` | Chưa đo | Chưa đo | Chưa đo | Chưa đo | Chưa đo |
| `qwen3-asr-0.6b` | Chưa đo | Chưa đo | Chưa đo | Chưa đo | Chưa đo |

## Nhận dạng và nguồn trọng số

- **Cohere Nano:** gói [GitHub `asr-models`, asset 868240637](https://api.github.com/repos/k2-fsa/sherpa-onnx/releases/assets/868240637), 515.904.224 byte; đối chiếu SHA-256 với `digest` của GitHub. [Tài liệu sherpa-onnx](https://k2-fsa.github.io/sherpa/onnx/cohere_transcribe/index.html) liệt kê 14 ngôn ngữ và hỗ trợ `auto` trong Nano; khi biết ngôn ngữ, nên chỉ định cho clip dưới 4 giây. [Tag 2.0.4](https://github.com/k2-fsa/sherpa-onnx/releases/tag/v2.0.4) phát hành ngày 09/12, còn [commit hỗ trợ Nano trong native runtime](https://github.com/k2-fsa/sherpa-onnx/commit/6c0b71b67a56dfde0ceb08e41789e66419818583) ghép ngày 12/12. Cả 2.0.0 và 2.0.4 chỉ hỗ trợ Cohere v1. Registry đặt ngưỡng giả định 2.0.5 cho bản ổn định tiếp theo; cần xác minh bản phát hành trước khi nâng. Engine 2.0.4 trả `runtime_unsupported`, không tải trọng số và không gọi addon cho Nano.
- **VietNote:** dựa trên [VietNote ASR](https://github.com/kaisye/vietnote-asr). [Model card tại revision ghim](https://huggingface.co/Kaisye/VietNote-Zipformer-78M-Streaming/blob/250d1d7194f0f19daf9897ee9229a6f0d83f4bad/README.md) nêu trọng số CC BY-NC-SA 4.0, **không dùng thương mại**; Apache-2.0 của mã nguồn không áp dụng cho các trọng số này. SHA-256 của các tệp ONNX là LFS oid của revision đó; `tokens.txt`, `LICENSE` và `NOTICE` là tệp Git thường do vflow tự băm. Cả hai biến thể dùng `greedy_search`, không dùng hotwords.
- **Qwen3:** [model card Qwen3-ASR 0.6B](https://huggingface.co/Qwen/Qwen3-ASR-0.6B/blob/5eb144179a02acc5e5ba31e748d22b0cf3e303b0/README.md) khai Apache-2.0 và hỗ trợ tiếng Việt, tiếng Anh. [GitHub `asr-models`, asset 390698077](https://api.github.com/repos/k2-fsa/sherpa-onnx/releases/assets/390698077) là 878.702.423 byte (~838 MiB), với SHA-256 từ `digest` của GitHub. Dung lượng tải không phải lượng RAM dùng khi chạy.

## Lệnh đo khi máy đủ RAM

```sh
node eval/multilingual/compare-local.mjs --out /tmp/vflow-cohere-vietnote
```

Cần cài giọng macOS Linh và Samantha. Bộ đối chiếu cố định gồm 12 câu: 4 tiếng Việt, 4 tiếng Anh, 4 Việt–Anh (`a-01…a-04`, `b-01…b-04`, `c-01…c-04` trong `eval/multilingual/corpus.json`). **Đây là giọng tổng hợp, KHÔNG phải giọng thật.** Số liệu chỉ có giá trị đối chiếu trên bộ câu này; **không đổi `DEFAULT_MODEL`**.

Runner dùng `VFLOW_HOME` riêng trong thư mục `mkdtemp`, ghi WAV 16 kHz mono ngoài repo, và không dùng cấu hình/từ điển người dùng. Tải rồi nạp từng model trong tiến trình con riêng. Kiểm swap và áp lực RAM trước tải, và kiểm lại trước nạp; dừng ở mức áp lực trên 1. Các thư mục model và thư mục tạm được dọn kể cả khi một lần đo thất bại. Lệnh lưu `/tmp/vflow-cohere-vietnote.json` cùng phần báo cáo `.md` để chép số đo đã quan sát vào đây. Mã thoát khác 0 nếu chưa đo đủ, ví dụ Nano bị chặn; số liệu đã đo vẫn giữ nguyên trong báo cáo.

Đo bản chép thô (không post), chạy 2 luồng CPU và bỏ lượt làm nóng đầu tiên khỏi điểm số. WER/CER là tổng lỗi trên tổng tham chiếu; từ tiếng Anh đúng tính theo căn hàng từ (có riêng kết quả clip pha hai ngôn ngữ); tất cả chỉ trên clip đo thành công. Clip thuần Anh dùng `en` ở model có hỗ trợ, dùng `vi` ở Zipformer chỉ hỗ trợ tiếng Việt. Whisper thử `auto`. RTF là thời gian nhận dạng chia độ dài audio; RSS đỉnh lấy từ hệ điều hành trong tiến trình nhận dạng, không tính tiến trình tải/giải nén. Thời gian nạp là từ lúc gọi engine đến khi recognizer sẵn sàng.

## Chạy thử (không phải WER)

Quan sát trên M1 Pro 16 GB bằng giọng tổng hợp của macOS, chỉ để biết model nạp và chạy được. Giọng này đọc sai từ tiếng Anh xen câu nên **không dùng để so chất lượng hay chọn model mặc định**.

| Model | RAM tiến trình | Ghi chú |
|---|---|---|
| `zipformer-vi-30m` | ~260–290 MB | mặc định |
| `vietnote-78m-streaming` | ~330–410 MB | |
| `vietnote-78m` | ~470 MB | đôi khi bỏ từ giữa câu |
| `qwen3-asr-0.6b` | đỉnh 1,4–1,5 GB | ~0,62 s cho câu 4 s, nạp 1,58 s |
| `cohere-transcribe-2-nano` | — | chưa chạy được với sherpa-onnx-node 2.0.4 |

WER chưa đo: bộ đo tự dừng khi macOS báo áp lực bộ nhớ. Cần chạy lại lúc máy rảnh, kèm bộ giọng thật (`eval/RECORDING.md`).
