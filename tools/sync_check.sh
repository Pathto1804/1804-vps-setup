#!/usr/bin/env bash
# 三入口与构建产物一致性自检
# 检查项：
#   1. 三个入口存在；已退役步骤脚本与根目录其他 NN-*.sh 不得复活
#   2. 关键行与版本号：00-tui.sh / comfyui-tui.sh 含 shopt -s inherit_errexit；三入口 APP_VERSION 合法且一致
#   3. 包清单：00-tui.sh 的 BASE/TOOLS_EXTRA_DEFAULT vs README/教程；
#      comfyui-tui.sh 的 COMFY_BASE vs README 及 comfyui-docs/README 的 ComfyUI 包清单
#   4. 项目私有状态文件不得复活：/root/.vps-init.conf、/root/.comfyui-tui.conf、~/.tunnel-tui.conf
#      tunnel-tui.sh Bash 3.2 静态兼容性门禁
#   5. 两套文档树存在（docs/、comfyui-docs/）
#   6. 源码构建一致性：tools/build.sh --check
#   [--full] 追加：逐文件 bash -n（含 src/**/*.sh）、shellcheck -S warning、bash tests/run.sh
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"
cd "${ROOT_DIR}"

FULL_MODE=0
case "${1:-}" in
  "") ;;
  --full) FULL_MODE=1 ;;
  *) echo "用法：$0 [--full]" >&2; exit 2 ;;
esac

ENTRY="00-tui.sh"
COMFY_ENTRY="comfyui-tui.sh"
TUNNEL_ENTRY="tunnel-tui.sh"
RETIRED="01-base.sh 04-user.sh 05-ufw-ssh.sh 07-fail2ban.sh 08-swap.sh 09-bbr.sh 12-verify.sh"
declare -i BAD=0

# ---- 1. 入口存在；旧步骤脚本不得复活 ----
for f in "${ENTRY}" "${COMFY_ENTRY}" "${TUNNEL_ENTRY}"; do
  [[ -f "${f}" ]] || { echo "❌ 缺少入口脚本：${f}"; BAD+=1; }
done
for f in ${RETIRED}; do
  [[ -f "${f}" ]] && { echo "❌ 已退役的步骤脚本仍在：${f}（功能应已并入 ${ENTRY}）"; BAD+=1; }
done
while IFS= read -r f; do
  [[ "$(basename "${f}")" == "${ENTRY}" ]] && continue
  echo "❌ 根目录出现编号步骤脚本：${f}（三个入口之外不要再拆步骤脚本）"
  BAD+=1
done < <(find . -maxdepth 1 -type f -name '[0-9][0-9]-*.sh' -print 2>/dev/null)

# ---- 2. 关键行存在性与三端版本号一致性 ----
for f in "${ENTRY}" "${COMFY_ENTRY}"; do
  [[ -f "${f}" ]] || continue
  grep -qxF 'shopt -s inherit_errexit' "${f}" 2>/dev/null || {
    echo "❌ ${f} 缺少关键行：shopt -s inherit_errexit"; BAD+=1; }
done

BASE_VER="$(sed -n 's/^APP_VERSION="\(.*\)"$/\1/p' "${ENTRY}" 2>/dev/null || true)"
COMFY_VER="$(sed -n 's/^APP_VERSION="\(.*\)"$/\1/p' "${COMFY_ENTRY}" 2>/dev/null || true)"
TUNNEL_VER="$(sed -n 's/^APP_VERSION="\(.*\)"$/\1/p' "${TUNNEL_ENTRY}" 2>/dev/null || true)"
if [[ ! "${BASE_VER}" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
  echo "❌ ${ENTRY} 的 APP_VERSION 缺失或格式非法（须为单行 X.Y.Z）：${BASE_VER:-<空>}"
  BAD+=1
else
  for pair in "${COMFY_ENTRY}:${COMFY_VER}" "${TUNNEL_ENTRY}:${TUNNEL_VER}"; do
    n="${pair%%:*}" v="${pair#*:}"
    [[ "${v}" == "${BASE_VER}" ]] || { echo "❌ ${n} 的 APP_VERSION (${v:-<空>}) 与 ${ENTRY} (${BASE_VER}) 不一致"; BAD+=1; }
  done
fi

# ---- 3. 包清单一致性 ----
norm_list() { tr ' ' '\n' | awk 'NF' | LC_ALL=C sort | tr '\n' ' ' | sed 's/ *$//'; }
BASE_LIST="$(sed -n 's/^BASE="\(.*\)"$/\1/p' "${ENTRY}" | norm_list || true)"
EXTRA_LIST="$(sed -n 's/^TOOLS_EXTRA_DEFAULT="\(.*\)"$/\1/p' "${ENTRY}" | norm_list || true)"
README_BASE="$(sed -n 's/.*必要项：`\([^`]*\)`.*/\1/p' README.md | head -n 1 | norm_list || true)"
README_EXTRA="$(sed -n 's/.*可选工具默认 `\([^`]*\)`.*/\1/p' README.md | head -n 1 | norm_list || true)"
TUT_LIST="$(awk '/^### 基础工具/{in_sec=1; next} in_sec && /^apt install -y /{in_apt=1} in_apt{print; if ($0 !~ /\\$/) exit}' docs/tutorial.md \
            | tr -d '\\' | sed 's/^apt install -y //' | norm_list || true)"
EXPECT_ALL="$(printf '%s %s' "${BASE_LIST}" "${EXTRA_LIST}" | norm_list || true)"
COMFY_LIST="$(sed -n 's/^COMFY_BASE="\(.*\)"$/\1/p' "${COMFY_ENTRY}" | norm_list || true)"
README_COMFY="$(sed -n 's/.*ComfyUI 基础包：`\([^`]*\)`.*/\1/p' README.md | head -n 1 | norm_list || true)"
COMFY_DOC_LIST="$(sed -n 's/.*ComfyUI 基础包：`\([^`]*\)`.*/\1/p' comfyui-docs/README.md 2>/dev/null | head -n 1 | norm_list || true)"

check_list() {   # check_list <名称> <脚本侧> <文档侧>
  [[ "$2" == "$3" ]] && return 0
  echo "❌ $1 与脚本不一致"
  echo "    脚本: $2"
  echo "    文档: $3"
  BAD+=1
}

if [[ -z "${BASE_LIST}" ]]; then
  echo "❌ 未能从 ${ENTRY} 提取 BASE 包清单"
  BAD+=1
else
  check_list "README 包清单" "${BASE_LIST}" "${README_BASE}"
  check_list "README TOOLS_EXTRA 默认值" "${EXTRA_LIST}" "${README_EXTRA}"
  check_list "tutorial 包清单" "${EXPECT_ALL}" "${TUT_LIST}"
fi

if [[ -z "${COMFY_LIST}" ]]; then
  echo "❌ 未能从 ${COMFY_ENTRY} 提取 COMFY_BASE 包清单"
  BAD+=1
else
  check_list "README ComfyUI 包清单" "${COMFY_LIST}" "${README_COMFY}"
  check_list "comfyui-docs/README ComfyUI 包清单" "${COMFY_LIST}" "${COMFY_DOC_LIST}"
fi

# ---- 4. 项目私有状态文件不得复活 ----
for f in "${ENTRY}" "${COMFY_ENTRY}" "${TUNNEL_ENTRY}"; do
  [[ -f "${f}" ]] || continue
  if grep -nE '\.(vps-init|comfyui-tui|tunnel-tui)\.conf' "${f}" >/dev/null 2>&1; then
    echo "❌ ${f} 引用了项目私有状态文件"
    BAD+=1
  fi
done

# ---- 4b. tunnel-tui.sh Bash 3.2 静态兼容性门禁 ----
if [[ -f "${TUNNEL_ENTRY}" ]]; then
  bash32_re='(^|[^[:alnum:]_])(declare[[:space:]]+-[a-zA-Z]*[An]|local[[:space:]]+-[a-zA-Z]*n|mapfile|readarray|coproc)([^[:alnum:]_]|$)|shopt[[:space:]]+-s[[:space:]]+globstar|\[\[[[:space:]]+-v([^[:alnum:]_]|$)|\$\{[^}]*(,,|\^\^)[^}]*\}|&>>|\|&|;;&|;&'
  bash32_hits="$(awk '!/^[[:space:]]*#/ { printf "%d:%s\n", NR, $0 }' "${TUNNEL_ENTRY}" | grep -E "${bash32_re}" || true)"
  if [[ -n "${bash32_hits}" ]]; then
    echo "❌ ${TUNNEL_ENTRY} 检测到 Bash 4+ 语法（须兼容 macOS Bash 3.2）："
    printf '%s\n' "${bash32_hits}" | sed 's/^/    /'
    BAD+=1
  fi
fi

# ---- 5. 两套文档树 ----
for d in docs/codewiki comfyui-docs/codewiki; do
  [[ -d "${d}" ]] || { echo "❌ 缺少文档目录：${d}"; BAD+=1; }
done

# ---- 6. 源码构建一致性 ----
if [[ -f "${SCRIPT_DIR}/build.sh" ]]; then
  bash "${SCRIPT_DIR}/build.sh" --check || BAD+=1
fi

[[ $BAD -eq 0 ]] && echo "=== 一致性 OK ===" || { echo "=== ${BAD} 处仍有差异 ==="; exit 1; }

if (( FULL_MODE )); then
  find_shellcheck() {
    command -v shellcheck 2>/dev/null && return 0
    local cand base=""
    if [[ -n "${APPDATA:-}" ]] && command -v cygpath >/dev/null 2>&1; then
      base="$(cygpath -u "${APPDATA}")/Python"
    elif [[ -d "${HOME:-}/AppData/Roaming/Python" ]]; then
      base="${HOME}/AppData/Roaming/Python"
    fi
    for cand in ${base:+${base}/Python*/Scripts/shellcheck.exe} /mnt/c/Users/*/AppData/Roaming/Python/Python*/Scripts/shellcheck.exe; do
      [[ -x "${cand}" ]] && { printf '%s' "${cand}"; return 0; }
    done
    return 1
  }

  declare -a ALL_SCRIPTS=(
    00-tui.sh comfyui-tui.sh tunnel-tui.sh
    tools/build.sh tools/sync_check.sh tools/install_hooks.sh tools/hooks/pre-push
    tests/run.sh tests/lib/*.sh tests/test_*.sh
  )
  for f in "${ALL_SCRIPTS[@]}"; do
    bash -n "${f}" || BAD+=1
  done
  while IFS= read -r f; do
    [[ -z "${f}" ]] && continue
    bash -n "${f}" || BAD+=1
  done < <(find src -type f -name '*.sh' | LC_ALL=C sort)
  if sc_bin="$(find_shellcheck)"; then
    "${sc_bin}" -S warning "${ALL_SCRIPTS[@]}" || BAD+=1
  elif [[ "${SYNC_CHECK_ALLOW_NO_SHELLCHECK:-0}" == "1" ]]; then
    echo "[sync_check] 提示：未找到 shellcheck，已跳过本地静态检查（CI 会复核）。" >&2
  else
    echo "❌ 未找到 shellcheck" >&2
    BAD+=1
  fi
  bash tests/run.sh || BAD+=1
  (( BAD == 0 )) || { echo "=== 全量校验失败（${BAD} 处）==="; exit 1; }
  echo "=== 全量校验 OK ==="
fi
