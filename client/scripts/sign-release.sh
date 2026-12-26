#!/bin/bash
# Ký bundle phát hành được dựng bằng build-app.sh --no-model --unsigned.
# In đúng một trạng thái ra stdout (adhoc | notarized); nhật ký đi qua stderr.
set +x
set -euo pipefail

APP="${1:?dùng: sign-release.sh <VFlow.app>}"
SCRIPTS_DIR="$(cd "$(dirname "$0")" && pwd)"
# shellcheck source=client/scripts/lib-signing.sh
source "$SCRIPTS_DIR/lib-signing.sh"
export LC_ALL=C

expected="$APP/Contents"
[ -x "$expected/MacOS/VFlow" ] && [ -x "$expected/Resources/engine/node/bin/node" ] || {
  echo "LỖI: thiếu ứng dụng hoặc Node đi kèm trong $APP." >&2
  exit 1
}
# Không gửi model cá nhân hoặc model có giấy phép hạn chế tới dịch vụ công chứng.
models="$(find "$APP" \( -iname '*.onnx' -o -iname '*.gguf' -o -path '*/Resources/models/*' \) -print)"
if [ -n "$models" ]; then
  echo "LỖI: gói phát hành không được chứa model; hãy dựng lại bằng --no-model." >&2
  exit 1
fi

required=(VFLOW_DEVELOPER_ID_P12_BASE64 VFLOW_DEVELOPER_ID_P12_PASSWORD VFLOW_ASC_KEY_P8_BASE64 VFLOW_ASC_KEY_ID VFLOW_ASC_ISSUER_ID)
missing=()
for name in "${required[@]}"; do
  if [ -z "${!name:-}" ]; then missing+=("$name"); fi
done
if [ "${#missing[@]}" -gt 0 ]; then
  echo "• Thiếu cấu hình ký phát hành (${missing[*]}): ký ad-hoc, không công chứng." >&2
  unset "${required[@]}"
  vflow_sign_app "$APP" - >&2
  echo adhoc
  exit 0
fi

umask 077
work="$(mktemp -d)"
keychain="$work/release.keychain-db"
cleanup() {
  if [ -f "$keychain" ]; then
    security delete-keychain "$keychain" >/dev/null || true
  fi
  rm -rf "$work"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

printf '%s' "$VFLOW_DEVELOPER_ID_P12_BASE64" | base64 -D > "$work/signing.p12"
printf '%s' "$VFLOW_ASC_KEY_P8_BASE64" | base64 -D > "$work/asc.p8"
unset VFLOW_DEVELOPER_ID_P12_BASE64 VFLOW_ASC_KEY_P8_BASE64
keychain_password="$(openssl rand -hex 32)"
security create-keychain -p "$keychain_password" "$keychain" >&2
security set-keychain-settings -l -u -t 3600 "$keychain" >&2
security unlock-keychain -p "$keychain_password" "$keychain" >&2
security import "$work/signing.p12" -f pkcs12 -k "$keychain" -P "$VFLOW_DEVELOPER_ID_P12_PASSWORD" -T /usr/bin/codesign >&2
rm -f "$work/signing.p12"
unset VFLOW_DEVELOPER_ID_P12_PASSWORD
security set-key-partition-list -S apple-tool:,apple: -s -k "$keychain_password" "$keychain" >/dev/null
unset keychain_password

identity="$(security find-identity -v -p codesigning "$keychain" | awk '/"Developer ID Application: / { print $2 }')"
if [[ ! "$identity" =~ ^[0-9A-Fa-f]{40}$ ]]; then
  echo 'LỖI: cần đúng một danh tính Developer ID Application hợp lệ trong tệp p12.' >&2
  exit 1
fi
vflow_sign_app "$APP" "$identity" "$keychain" >&2

# Apple nhận zip, rồi đóng vé lên .app gốc; workflow phải nén lại sau khi stapler xong.
ditto -c -k --sequesterRsrc --keepParent "$APP" "$work/submit.zip"
auth=(--key "$work/asc.p8" --key-id "$VFLOW_ASC_KEY_ID" --issuer "$VFLOW_ASC_ISSUER_ID")
xcrun notarytool submit "$work/submit.zip" "${auth[@]}" --wait --timeout 25m --output-format json > "$work/result.json"
status="$(plutil -extract status raw -expect string -o - "$work/result.json")"
if [ "$status" != Accepted ]; then
  request_id="$(plutil -extract id raw -expect string -o - "$work/result.json")"
  echo "LỖI: công chứng không được chấp nhận ($status, $request_id)." >&2
  xcrun notarytool log "$request_id" "${auth[@]}" >&2 || true
  exit 1
fi
xcrun stapler staple "$APP" >&2
xcrun stapler validate "$APP" >&2
codesign --verify --deep --strict "$APP" >&2
spctl --assess --type execute --verbose=2 "$APP" >&2
echo notarized
