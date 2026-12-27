# Quy trình phát hành vflow

GitHub Actions dựng `VFlow.app` cho Apple Silicon, macOS 14+, **không kèm model**. Workflow phát hành ZIP, SHA-256 và `vflow.rb` (cask Homebrew cùng phiên bản). Nếu cấu hình đủ thông tin Apple, app được ký Developer ID, công chứng, gắn vé và kiểm qua Gatekeeper. Thiếu bất cứ mục nào thì ký ad-hoc, không công chứng; cả ghi chú phát hành và cask ghi rõ điều đó. Đã có đủ mục nhưng ký hoặc công chứng lỗi thì workflow dừng, không phát hành bản thay thế.

## 1. Việc chủ dự án tự làm (một lần)

### Ký và công chứng (tuỳ chọn cho bản ad-hoc)

1. Đăng ký và trả phí [Apple Developer Program](https://developer.apple.com/programs/). Trong tài khoản Apple Developer, tạo chứng chỉ **Developer ID Application** (không phải Developer ID Installer hoặc Apple Development). Dùng Keychain Access xuất chứng chỉ **kèm khoá riêng** thành `.p12` và đặt mật khẩu không rỗng. Nếu báo thiếu chuỗi tin cậy, kiểm chứng chỉ trung gian Developer ID tương ứng trên [Apple PKI](https://www.apple.com/certificateauthority/).
2. Trong App Store Connect › Users and Access › Integrations, tạo **Team API key** có quyền công chứng (Developer trở lên), tải `.p8`, ghi lại Key ID và Issuer ID. Đây là Team API key, không phải Individual API key hoặc mật khẩu Apple ID.
3. Vào GitHub repo › Settings › Secrets and variables › Actions, thêm năm **repository secrets** dưới đây. Mã hoá Base64 cục bộ (`base64 -i <tệp> | tr -d '\n'`); Base64 không bảo mật khoá. Không đưa tệp, giá trị secret hoặc đầu ra mã hoá vào repo/log. Chỉ người duy trì tin cậy được sửa workflow hoặc tạo thẻ phát hành.

| Secret | Giá trị |
|---|---|
| `VFLOW_DEVELOPER_ID_P12_BASE64` | `.p12` có chứng chỉ Developer ID Application và khoá riêng, dạng Base64 |
| `VFLOW_DEVELOPER_ID_P12_PASSWORD` | Mật khẩu của `.p12` |
| `VFLOW_ASC_KEY_P8_BASE64` | Khoá App Store Connect `.p8`, dạng Base64 |
| `VFLOW_ASC_KEY_ID` | Key ID của khoá App Store Connect |
| `VFLOW_ASC_ISSUER_ID` | Issuer ID của Team API key |

Chỉ bước ký/công chứng nhận các secret Apple. Script nhập chứng chỉ vào keychain tạm, không dùng danh tính cài sẵn trong login keychain; dọn keychain và các tệp bí mật khi thoát. GitHub Release vẫn dùng `GITHUB_TOKEN` tự cấp (quyền `contents: write`).

### Tap Homebrew (tuỳ chọn)

Chủ dự án tự tạo repo công khai `homebrew-vflow` trong tài khoản/tổ chức muốn quản lý tap, clone repo đó và tạo thư mục `Casks/`. Workflow và script không tạo repo, không commit và không push vào tap. Bản ad-hoc vẫn có thể bị Gatekeeper chặn; cask không tự tắt Gatekeeper hoặc xoá quarantine. Nếu muốn gửi vào `homebrew/cask` chính thức, kiểm [chính sách Gatekeeper hiện hành](https://docs.brew.sh/Acceptable-Casks#platform-compatibility-and-macos-security-protections) trước.

## 2. Chuẩn bị bản phát hành

1. Chọn phiên bản SemVer `X.Y.Z`; thẻ `vX.Y.Z-rc.1` tạo GitHub Pre-release. Cập nhật `VERSION` trong `engine/server/index.js` và `CFBundleShortVersionString` trong `client/scripts/build-app.sh` theo `X.Y.Z` (không thêm hậu tố `-rc.1` vào hai chỗ này).
2. Trong `CHANGELOG.md`, đổi `## [Chưa phát hành]` thành `## [X.Y.Z] - YYYY-MM-DD` (với RC dùng `## [X.Y.Z-rc.1]`), rồi thêm lại mục `[Chưa phát hành]` trống. Ghi hành vi người dùng thấy, lưu ý dữ liệu/quyền và hạn chế đã biết. Workflow lấy mục này làm ghi chú và tự thêm thông tin ký theo kết quả thật.
3. Chạy `npm ci && npm test` và `(cd client && swift test)` trên Mac Apple Silicon. Rà giấy phép phụ thuộc và `NOTICE`; không đưa model, dữ liệu cá nhân hay khoá vào repo hoặc bộ cài.
4. Chạy thử workflow trên GitHub Actions; tải Artifacts, đối chiếu SHA-256 và kiểm theo [checklist kiểm tay](manual-test-checklist.md) trên máy phụ/tài khoản thử nghiệm. Swift trên `macos-latest` có thể cũ hơn máy phát triển; không bỏ qua bước dry-run vì build cục bộ xanh.

## 3. Chạy thử và đóng gói cục bộ

### Trên GitHub Actions

Vào **Actions › Phát hành › Run workflow**. Giữ `dry_run` bật để không tạo Release. Mặc định không truyền bí mật ký và thử nhánh ad-hoc. Sau khi cài đủ secret, bật thêm `sign_dry_run` trên ref tin cậy để thử ký/công chứng mà vẫn không tạo Release. Có thể chọn nhãn `runner` nếu cần thử phiên bản Xcode khác; mặc định `macos-latest` (arm64).

```sh
gh workflow run "Phát hành" --ref main -f dry_run=true
gh run watch <ID> --exit-status
gh run download <ID> --dir /tmp/vflow-dry-run
```

### Trên Mac cục bộ

Yêu cầu Node 22 và Xcode có Swift 6+, bao gồm `appintentsmetadataprocessor`. Lệnh dưới đây chỉ ghi vào `client/build/` và thư mục tạm; không chạy app, không tạo Release. Để công chứng, truyền đủ năm biến môi trường cùng tên với bảng trên qua trình quản lý bí mật ở **bước ký**; nếu không truyền, script ký ad-hoc. Tránh đặt bí mật trực tiếp trên dòng lệnh, trong lịch sử shell hoặc trong tệp nằm trong repo. Dùng đúng `--no-model`.

```sh
client/scripts/build-app.sh --no-model --unsigned
app=client/build/VFlow.app
mode="$(client/scripts/sign-release.sh "$app")" || exit 1
codesign --verify --deep --strict "$app"
node client/scripts/check-release-engine.mjs "$app"

version=0.3.0 # Đổi thành phiên bản đang dựng
work="$(mktemp -d)"
mkdir "$work/stage" "$work/dist"
ditto "$app" "$work/stage/VFlow.app"
cp LICENSE NOTICE "$work/stage/"
file="vflow-${version}-macos-arm64.zip"
ditto -c -k --sequesterRsrc "$work/stage" "$work/dist/$file"
(cd "$work/dist" && shasum -a 256 "$file" > "$file.sha256")
scripts/update-homebrew-cask.sh "$version" "$work/dist/$file" "$mode" "$work/dist"
```

Khi `mode=notarized`, kiểm thêm `xcrun stapler validate "$app"` và `spctl --assess --type execute --verbose=2 "$app"`, cả trên app giải nén từ ZIP. Khi `mode=adhoc`, `codesign -dv "$app"` phải có `Signature=adhoc`; không kỳ vọng qua Gatekeeper. ZIP gửi Apple chỉ là bản tạm: phải gắn vé vào `.app` trước khi tạo ZIP cuối và tính SHA-256.

## 4. Chủ dự án tạo thẻ và kiểm Release

Khi các mục ở trên đã đạt, chủ dự án cập nhật `main`, tạo thẻ `vX.Y.Z` (hoặc thẻ RC), sau đó push thẻ. Theo dõi workflow **Phát hành**. Bản đăng thành công phải có đúng ZIP, `.zip.sha256` và `vflow.rb`; trạng thái ký trong ghi chú và cask phải giống nhau. Tải ZIP từ Release, chạy `shasum -a 256 -c *.sha256`, giải nén và kiểm lại chữ ký. Nếu run hỏng, không sửa hoặc thay âm thầm ZIP mà người dùng có thể đã tải; sửa lỗi và tạo bản vá mới.

## 5. Cập nhật tap Homebrew

Chỉ cập nhật tap ổn định từ bản ổn định; `livecheck` theo GitHub Latest Release, không theo RC. Chép asset `vflow.rb` từ GitHub Release vào `Casks/vflow.rb` của bản clone tap. Nếu cần sinh lại từ ZIP cuối cùng đã đối chiếu SHA-256, truyền **đúng trạng thái đã kiểm ở mục 3**:

```sh
scripts/update-homebrew-cask.sh "$version" "$zip" "$mode" ../homebrew-vflow/Casks
brew style ../homebrew-vflow/Casks/vflow.rb
brew livecheck --cask ../homebrew-vflow/Casks/vflow.rb
```

Xem diff, kiểm `version`, `sha256`, URL và `caveats`, rồi chủ dự án tự commit/push vào tap. Khi tap đã công bố, dùng `brew install --cask <chủ-tap>/vflow/vflow`. `brew uninstall --cask --zap vflow` không xoá `~/.vflow`; nếu muốn xoá dữ liệu, xem và sao lưu thư mục đó trước, rồi tự xoá.

CLI/MCP của app đóng gói không cần Node hệ thống. Nếu app nằm ở `/Applications/VFlow.app`, dùng `/Applications/VFlow.app/Contents/Resources/engine/bin/vflow --help`. Cấu hình ứng dụng MCP với đường dẫn ấy làm `command`, `args: ["mcp"]`; mở VFlow trước khi gọi các công cụ cần engine HTTP. Với vị trí cài khác, sửa tiền tố đường dẫn. Cask chỉ cài ứng dụng, không thêm lệnh vào `PATH`.
