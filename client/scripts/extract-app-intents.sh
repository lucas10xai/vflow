#!/bin/bash
# SwiftPM không tự sinh Metadata.appintents cho app bundle dựng tay.
set -euo pipefail

APP="${1:?dùng: extract-app-intents.sh <VFlow.app> <swift-bin-dir>}"
BIN_DIR="${2:?thiếu thư mục nhị phân SwiftPM}"
CLIENT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

swiftc_path="$(xcrun --find swiftc)"
toolchain="$(cd "$(dirname "$swiftc_path")/../.." && pwd)"
sdk="$(xcrun --sdk macosx --show-sdk-path)"
xcode_build="$(plutil -extract ProductBuildVersion raw -o - "$toolchain/../../../version.plist")"
target_version="$(plutil -extract LSMinimumSystemVersion raw -o - "$APP/Contents/Info.plist")"
arch="$(lipo -archs "$BIN_DIR/VFlow")"
triple="${arch}-apple-macos${target_version}"
resources="$APP/Contents/Resources"

# Chỉ trích các protocol được dùng trong app. Đây là bước type-check, không biên dịch lại nhị phân.
printf '%s\n' '["AppIntent", "AppShortcutsProvider"]' > "$TMP/protocols.json"
find "$CLIENT_DIR/Sources/VFlow" -type f -name '*.swift' | LC_ALL=C sort > "$TMP/sources"
sources=()
while IFS= read -r source; do sources+=("$source"); done < "$TMP/sources"
# SwiftPM cũ đặt .swiftmodule trong Modules/, bản đi kèm Xcode 27 đặt ngay cạnh nhị phân.
# swiftc 6.3 chưa có -const-gather-protocols-list; cờ -file của frontend có ở cả 6.3 lẫn 6.4.
xcrun swiftc -typecheck -whole-module-optimization -swift-version 6 -D SWIFT_PACKAGE -module-name VFlow \
  -sdk "$sdk" -target "$triple" -I "$BIN_DIR" -I "$BIN_DIR/Modules" \
  -Xfrontend -const-gather-protocols-file -Xfrontend "$TMP/protocols.json" \
  -emit-const-values-path "$TMP/VFlow.swiftconstvalues" "${sources[@]}"
printf '%s\n' "$TMP/VFlow.swiftconstvalues" > "$TMP/constvals"

# Xcode cũ cần các cờ này; công cụ mới chỉ nhận danh sách hằng Swift và danh sách nguồn.
help="$(xcrun appintentsmetadataprocessor --help 2>&1 || true)"
options=(--deployment-aware-processing --no-app-shortcuts-localization --force)
if [[ "$help" == *--compile-time-extraction* ]]; then options+=(--compile-time-extraction); fi
if [[ "$help" == *--binary-file* ]]; then options+=(--binary-file "$BIN_DIR/VFlow"); fi
if [[ "$help" == *--bundle-identifier* ]]; then options+=(--bundle-identifier org.aios.vflow); fi
xcrun appintentsmetadataprocessor --output "$resources" --toolchain-dir "$toolchain" \
  --module-name VFlow --sdk-root "$sdk" --xcode-version "$xcode_build" \
  --platform-family macOS --deployment-target "$target_version" --target-triple "$triple" \
  --source-file-list "$TMP/sources" --swift-const-vals-list "$TMP/constvals" "${options[@]}"
[ -s "$resources/Metadata.appintents/extract.actionsdata" ] || {
  echo "LỖI: thiếu Metadata.appintents cho Phím tắt." >&2
  exit 1
}
