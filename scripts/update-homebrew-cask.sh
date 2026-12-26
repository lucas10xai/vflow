#!/bin/bash
# Sinh vflow.rb vào thư mục đích có sẵn (dist/ hoặc Casks/ của tap). Không cần Git/mạng.
set -euo pipefail

if [ "$#" -ne 4 ]; then
  echo 'Dùng: scripts/update-homebrew-cask.sh <phiên bản> <zip> <adhoc|notarized> <thư mục đích>' >&2
  exit 64
fi
version="$1"
zip="$2"
mode="$3"
dest="$4"
repo="${GITHUB_REPOSITORY:-lucas10xai/vflow}"
root="$(cd "$(dirname "$0")/.." && pwd)"

if [[ ! "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+(-[0-9A-Za-z][0-9A-Za-z.-]*)?$ ]] ||
   [[ ! "$repo" =~ ^[a-zA-Z0-9_-]+/[a-zA-Z0-9_.-]+$ ]]; then
  echo 'LỖI: phiên bản hoặc tên kho GitHub không hợp lệ.' >&2
  exit 64
fi
if [ ! -f "$zip" ] || [ "${zip##*/}" != "vflow-${version}-macos-arm64.zip" ] || [ ! -d "$dest" ]; then
  echo 'LỖI: cần đúng tệp zip của phiên bản và một thư mục đích có sẵn.' >&2
  exit 64
fi

case "$mode" in
  adhoc) signing='Bản này chỉ ký ad-hoc, chưa được Apple công chứng; nếu macOS chặn, xem hướng dẫn trong ghi chú phát hành.' ;;
  notarized) signing='Bản này đã ký Developer ID và được Apple công chứng.' ;;
  *) echo 'LỖI: trạng thái ký phải là adhoc hoặc notarized.' >&2; exit 64 ;;
esac

# Hash chính ZIP cuối cùng, không lấy từ bộ cài cũ hoặc zip tạm trước khi gắn vé công chứng.
sha="$(shasum -a 256 < "$zip" | awk '{print $1}')"
tmp="$(mktemp "$dest/.vflow.rb.XXXXXX")"
trap 'rm -f "$tmp"' EXIT
awk -v version="$version" -v sha="$sha" -v repo="$repo" -v signing="$signing" '
  /^  version / { $0 = "  version \"" version "\""; versions++ }
  /^  sha256 / { $0 = "  sha256 \"" sha "\""; hashes++ }
  /^  (url|homepage) "https:\/\/github\.com/ { sub(/lucas10xai\/vflow/, repo) }
  /^  caveats <<~EOS$/ { print; if (getline <= 0) exit 1; $0 = "    " signing; caveats++ }
  { print }
  END { if (versions != 1 || hashes != 1 || caveats != 1) exit 1 }
' "$root/packaging/homebrew/vflow.rb" > "$tmp"
chmod 644 "$tmp"
mv -f "$tmp" "$dest/vflow.rb"
echo "• Đã sinh $dest/vflow.rb cho v$version ($mode)." >&2
