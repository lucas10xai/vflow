#!/bin/bash
# Giữ nguyên thư mục hiện tại, đối số và stdin/stdout (MCP qua stdio).
set -euo pipefail
bin="$(cd -- "$(dirname -- "$0")" && pwd -P)"
exec "$bin/../node/bin/node" "$bin/vflow.js" "$@"
