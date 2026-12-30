cask "vflow" do
  version "0.5.0"
  sha256 "88b08b5f1237fe0b7abb6063ea9ed9cb6ef854a2fada2f695d388f1cc7dc098f"

  url "https://github.com/lucas10xai/vflow/releases/download/v#{version}/vflow-#{version}-macos-arm64.zip"
  name "vflow"
  desc "Đọc chính tả tiếng Việt trên máy Mac"
  homepage "https://github.com/lucas10xai/vflow"

  livecheck do
    url :url
    regex(/^v?(\d+(?:\.\d+)+)$/i)
    strategy :github_latest
  end

  depends_on arch: :arm64
  depends_on macos: ">= :sonoma"

  app "VFlow.app"

  uninstall quit: "org.aios.vflow"

  zap trash: "~/Library/Caches/org.aios.vflow"

  caveats <<~EOS
    Bản này chỉ ký ad-hoc, chưa được Apple công chứng; nếu macOS chặn, xem hướng dẫn trong ghi chú phát hành.
    Model giọng nói không kèm theo. Hãy đọc giấy phép trước khi tải trong app.
    Gỡ cài đặt, kể cả với --zap, không xoá ~/.vflow (lịch sử, cài đặt và model).
  EOS
end
