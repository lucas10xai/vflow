#!/bin/bash
# Dựng client/build/VFlow.app (bản release), ký (dùng danh tính ổn định "vflow Local Signing" nếu
# có trong keychain — xem make-signing-identity.sh — ngược lại ký ad-hoc) và kiểm chữ ký.
# Dùng: client/scripts/build-app.sh [--clean] [--no-bundle] [--no-model] [--unsigned]
#   --unsigned    chỉ dựng, chưa ký bundle; dùng trước sign-release.sh khi đóng gói phát hành
#   --clean       xoá .build trung gian sau khi dựng
#   --no-bundle   bỏ qua bundle-engine.sh (dựng nhanh khi phát triển; app sẽ cần repo + Node hệ
#                 thống như trước M4b, không tự đủ)
#   --no-model    (hoặc VFLOW_BUNDLE_MODEL=0) bản CÔNG KHAI: KHÔNG kèm model zipformer-vi-30m (giấy phép
#                 CC-BY-NC-ND-4.0 cấm phát hành lại). Vẫn kèm engine + LICENSES. App xin tải model (có đồng
#                 ý giấy phép) khi ~/.vflow/models chưa có; đã có thì chạy ngay. MẶC ĐỊNH (không cờ) = KÈM
#                 model như trước — đây là bản dùng cá nhân, không phát hành.
set -euo pipefail

CLIENT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
APP="$CLIENT_DIR/build/VFlow.app"
BUNDLE_ENGINE=1
MODEL_ID="zipformer-vi-30m"
# Mặc định KÈM model (bản chủ dự án dùng — không đổi). VFLOW_BUNDLE_MODEL=0 hoặc --no-model ⇒ KHÔNG kèm.
BUNDLE_MODEL="${VFLOW_BUNDLE_MODEL:-1}"
case "$BUNDLE_MODEL" in 0|1) ;; *) echo "LỖI: VFLOW_BUNDLE_MODEL chỉ nhận 0 hoặc 1 (nhận: $BUNDLE_MODEL)" >&2; exit 64 ;; esac
CLEAN=0
SIGN=1
for arg in "$@"; do
  case "$arg" in
    --no-bundle) BUNDLE_ENGINE=0 ;;
    --no-model) BUNDLE_MODEL=0 ;;
    --clean) CLEAN=1 ;;
    --unsigned) SIGN=0 ;;
    *) echo "LỖI: cờ không rõ: $arg" >&2; exit 64 ;;
  esac
done
if [ "$BUNDLE_MODEL" = "0" ]; then
  echo "• --no-model: bản KHÔNG kèm model (phát hành công khai)"
fi
cd "$CLIENT_DIR"
# Bản dựng riêng trỏ sang gói Swift khác có cùng sản phẩm VFlow; mặc định là gói của repo.
PACKAGE_DIR="${VFLOW_PACKAGE_DIR:-$CLIENT_DIR}"
echo "• swift build -c release (VFlow)…"
swift build --package-path "$PACKAGE_DIR" -c release --product VFlow -j "${VFLOW_BUILD_JOBS:-2}"
BIN_DIR="$(swift build --package-path "$PACKAGE_DIR" -c release --product VFlow --show-bin-path)"
BIN="$BIN_DIR/VFlow"
[ -x "$BIN" ] || { echo "LỖI: không thấy nhị phân $BIN" >&2; exit 1; }

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/VFlow"
if [ -f "$CLIENT_DIR/Resources/AppIcon.icns" ]; then
  cp "$CLIENT_DIR/Resources/AppIcon.icns" "$APP/Contents/Resources/AppIcon.icns"
else
  echo "CẢNH BÁO: thiếu $CLIENT_DIR/Resources/AppIcon.icns — chạy client/scripts/make-icon.sh trước." >&2
fi
MENUBAR_MARKS=(
  "menubar-mark-18-template.png" "menubar-mark-18-template@2x.png" "menubar-mark-18-template@3x.png"
)
for f in "${MENUBAR_MARKS[@]}"; do
  if [ -f "$CLIENT_DIR/Resources/$f" ]; then
    cp "$CLIENT_DIR/Resources/$f" "$APP/Contents/Resources/$f"
  else
    echo "CẢNH BÁO: thiếu $CLIENT_DIR/Resources/$f — chạy client/scripts/make-icon.sh trước." >&2
  fi
done

cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleIdentifier</key><string>org.aios.vflow</string>
  <key>CFBundleName</key><string>vflow</string>
  <key>CFBundleDisplayName</key><string>vflow</string>
  <key>CFBundleExecutable</key><string>VFlow</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>0.7.0</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>CFBundleDevelopmentRegion</key><string>vi</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>LSApplicationCategoryType</key><string>public.app-category.productivity</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>CFBundleURLTypes</key>
  <array>
    <dict>
      <key>CFBundleURLName</key><string>org.aios.vflow.commands</string>
      <key>CFBundleTypeRole</key><string>Viewer</string>
      <key>CFBundleURLSchemes</key><array><string>vflow</string></array>
    </dict>
  </array>
  <key>NSMicrophoneUsageDescription</key>
  <string>vflow dùng micro để nhận dạng giọng nói, quay màn hình có lời nói hoặc ghi cuộc họp khi bạn yêu cầu.</string>
  <key>NSCameraUsageDescription</key>
  <string>vflow quay webcam kèm màn hình khi bạn chọn webcam trong bảng quay màn hình. Hình chỉ lưu trên máy.</string>
  <key>NSAudioCaptureUsageDescription</key>
  <string>vflow thu âm thanh đang phát trên máy khi bạn chọn ghi cuộc họp hoặc ghi âm thanh khi quay màn hình.</string>
  <key>NSDesktopFolderUsageDescription</key>
  <string>vflow đọc tệp bạn thả vào để đổi định dạng và đặt tệp mới ngay cạnh tệp gốc.</string>
  <key>NSDocumentsFolderUsageDescription</key>
  <string>vflow đọc tệp bạn thả vào để đổi định dạng và đặt tệp mới ngay cạnh tệp gốc.</string>
  <key>NSDownloadsFolderUsageDescription</key>
  <string>vflow đọc tệp bạn thả vào để đổi định dạng và đặt tệp mới ngay cạnh tệp gốc.</string>
  <key>NSRemindersFullAccessUsageDescription</key>
  <string>vflow tạo Lời nhắc khi câu ghi nhanh của bạn có hẹn giờ. vflow không đọc các lời nhắc khác.</string>
</dict>
</plist>
PLIST
# Lấy đúng mức macOS tối thiểu mà nhị phân được dựng cho.
MIN_MACOS="$(xcrun vtool -show-build "$BIN" | awk '$1 == "minos" {print $2; exit}')"
plutil -replace LSMinimumSystemVersion -string "$MIN_MACOS" "$APP/Contents/Info.plist"
plutil -lint "$APP/Contents/Info.plist" >/dev/null

echo "• trích metadata cho Phím tắt…"
"$CLIENT_DIR/scripts/extract-app-intents.sh" "$APP" "$BIN_DIR"

if [ "$BUNDLE_ENGINE" = "1" ]; then
  VFLOW_BUNDLE_MODEL="$BUNDLE_MODEL" "$CLIENT_DIR/scripts/bundle-engine.sh" "$APP"
else
  echo "• --no-bundle: bỏ qua đóng gói engine (app cần repo + Node hệ thống như trước M4b)"
fi

if [ "$SIGN" = "1" ]; then
  # shellcheck source=client/scripts/lib-signing.sh
  source "$CLIENT_DIR/scripts/lib-signing.sh"
  SIGN_STATE="$(vflow_signing_state)"
  vflow_signing_report "$SIGN_STATE"
  vflow_sign_app "$APP" "$(vflow_signing_codesign_arg "$SIGN_STATE")"
  echo "• chữ ký OK; designated requirement:"
  vflow_signing_check_dr "$APP"
else
  echo "• bundle chưa ký: chạy sign-release.sh trước khi phân phối."
fi

if [ "$CLEAN" = "1" ]; then
  rm -rf "$CLIENT_DIR/.build"
  echo "• đã xoá client/.build"
fi
APP_SIZE="$(du -sh "$APP" | cut -f1 | tr -d " ")"
if [ -f "$APP/Contents/Resources/models/$MODEL_ID/manifest.json" ]; then
  MODEL_SIZE="$(du -sh "$APP/Contents/Resources/models" | cut -f1 | tr -d " ")"
  echo "Xong: $APP ($APP_SIZE) — BẢN KÈM MODEL ($MODEL_ID, $MODEL_SIZE trong Resources/models): chỉ để dùng cá nhân, KHÔNG phát hành công khai (giấy phép model CC-BY-NC-ND-4.0)."
elif [ "$BUNDLE_ENGINE" = "1" ]; then
  echo "Xong: $APP ($APP_SIZE) — BẢN KHÔNG KÈM MODEL (công khai): model được tải về ~/.vflow/models sau khi người dùng đồng ý giấy phép; nếu ~/.vflow/models/$MODEL_ID đã có thì chạy ngay, không tải lại."
else
  echo "Xong: $APP ($APP_SIZE) — BẢN --no-bundle (không kèm engine, không kèm model; chỉ để phát triển)."
fi
