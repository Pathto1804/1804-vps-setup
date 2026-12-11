#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "${ROOT_DIR}"

chmod +x tools/hooks/pre-push 2>/dev/null || true
git config core.hooksPath tools/hooks
git config fetch.prune true
git config pull.ff only

echo "已启用仓库内置 Git hooks（core.hooksPath = tools/hooks），并配置 fetch.prune=true、pull.ff=only。"
echo "如需停用 hooks 可执行：git config --unset core.hooksPath"
