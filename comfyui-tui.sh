#!/usr/bin/env bash
# ComfyUI 部署 TUI · 与 00-tui.sh 并列的第二入口
# 自包含 + 原生状态 + 动作隔离。用法：sudo -i 后 bash <(curl -fsSL .../comfyui-tui.sh)
# 默认访问方式：--listen 0.0.0.0 --port 8188；菜单 7 可切换为仅回环 + SSH 隧道。
# 不保存项目私有状态：GPU/驱动读 nvidia-smi，环境读 miniforge/env，服务读 systemd 或 /start.d，
# 端口读 ss，防火墙读 ufw，ComfyUI 读 git；用户输入的偏好只存在于本次进程。

set -euo pipefail
# 命令替换默认不继承 errexit：开启后顶层命令替换继承 -e；
# act 动作内临时关闭 -e，所有 $(ask_input*) 调用点均须显式接 || return 1 拦截输入中断。（bash >= 4.4）
shopt -s inherit_errexit

SCRIPT_NAME="$(basename "${BASH_SOURCE[0]}")"
ROOT_HOME="$(getent passwd root 2>/dev/null | cut -d: -f6)" || ROOT_HOME="/root"
[[ -n "${ROOT_HOME}" ]] || ROOT_HOME="/root"
BK_ROOT="/root/vps-init-backups"
BK_KEEP_PER_FILE="${BK_KEEP_PER_FILE:-10}"

COMFY_BASE="git curl wget vim build-essential tmux htop ca-certificates ffmpeg libgl1 libglib2.0-0 aria2 nvtop ncdu pciutils iproute2"
MINIFORGE_URL="https://mirrors.tuna.tsinghua.edu.cn/github-release/conda-forge/miniforge/LatestRelease/Miniforge3-Linux-x86_64.sh"
MINIFORGE_FALLBACK="https://github.com/conda-forge/miniforge/releases/latest/download/Miniforge3-Linux-x86_64.sh"
CONDA_MIRROR="https://mirrors.tuna.tsinghua.edu.cn/anaconda/cloud"
PIP_MIRROR="https://mirrors.aliyun.com/pypi/simple/"
PIP_MIRROR_FALLBACK="https://pypi.tuna.tsinghua.edu.cn/simple"
CPU_INDEX="https://download.pytorch.org/whl/cpu"
CPU_INDEX_FALLBACK="https://mirror.nju.edu.cn/pytorch/whl/cpu"
LINUXMIRRORS_URL="https://linuxmirrors.cn/main.sh"

MINIFORGE_DIR="${ROOT_HOME}/miniforge3"
CONDA_BIN="${MINIFORGE_DIR}/bin/conda"
MAMBA_BIN="${MINIFORGE_DIR}/bin/mamba"
ENV_DIR="${MINIFORGE_DIR}/envs/comfyui"
ENV_PY="${ENV_DIR}/bin/python"
ENV_BIN="${ENV_DIR}/bin"
COMFY_DIR="${ROOT_HOME}/ComfyUI"
COMFY_REPO="https://github.com/Comfy-Org/ComfyUI.git"
COMFY_REPO_PROXY="https://ghproxy.net/https://github.com/Comfy-Org/ComfyUI.git"

SERVICE_NAME="comfyui"
UNIT_FILE="/etc/systemd/system/${SERVICE_NAME}.service"
STARTD_DIR="/start.d"
STARTD_FILE="${STARTD_DIR}/comfyui.sh"
STARTD_LOG_DIR="${STARTD_DIR}/log"
STARTD_LOG_FILE="${STARTD_LOG_DIR}/comfyui.log"
PORT=8188

# 本次进程内的选择；不落盘
CPU_MODE=0; CPU_MODE_DECIDED=0; ACCESS_MODE=""
PY_VER="3.13"; CONDA_ENV_NAME="comfyui"; CUSTOM_TARGET_SET=0
DRIVER_CHANGED=0; AUTOSTART_CHANGED=0
TMPD=""; UI_REPLY=""; MAIN_REPLY=""
declare -a COMFY_ARGS=() COMFY_EXTRA_ARGS=() CMD_WORDS=()

cleanup() { [[ -n "${TMPD}" && -d "${TMPD}" ]] && rm -rf -- "${TMPD}"; return 0; }
trap cleanup EXIT

APP_VERSION="0.2.0"

if [[ -t 1 ]]; then
  C_G=$'\e[32m'; C_Y=$'\e[33m'; C_R=$'\e[31m'; C_B=$'\e[1m'; C_D=$'\e[90m'; C_0=$'\e[0m'
else
  C_G=''; C_Y=''; C_R=''; C_B=''; C_D=''; C_0=''
fi

log()  { printf '%s[%s]%s %s\n' "${C_B}" "${SCRIPT_NAME}" "${C_0}" "$*"; }
warn() { printf '%s[%s]%s %s\n' "${C_Y}" "${SCRIPT_NAME}" "${C_0}" "$*" >&2; }
die()  { printf '%s[%s]%s %s\n' "${C_R}" "${SCRIPT_NAME}" "${C_0}" "$*" >&2; exit 1; }

err_trap() { die "行 ${1}: ${2}"; }

# 动作级失败：打印原因后返回 1，由调用方中止当前动作/流程。
# 与 die 的区别：die 用于启动前置检查与输入中断（进程已无法继续），
# die_action 用于动作内的安全检查（TUI 必须活下来，用户可改完再来）。
die_action() { warn "$*"; return 1; }

# 动作隔离：菜单里的动作一律经 act 调用。
# 关掉 errexit 与 ERR trap 只作用于本次动作——TUI 必须活下来，
# 动作内的每一步危险操作都有显式 `|| die_action` / `if !` 判错（与 08-swap 的段落内判错同源）。
act() {
  local rc=0 had_e=0
  case "$-" in *e*) had_e=1 ;; esac
  set +e
  trap - ERR
  "$@" || rc=$?
  trap 'err_trap "${LINENO}" "${BASH_COMMAND}"' ERR
  # 只恢复调用前的状态：菜单动作内可能再嵌套 act，不能把 -e 强推给外层
  if (( had_e )); then set -e; fi
  return "${rc}"
}
trap 'err_trap "${LINENO}" "${BASH_COMMAND}"' ERR

# Ctrl-C：写操作可能只做了一半，提示按当前系统状态收敛
ui_abort() {
  printf '\n%s[中断]%s 已停止。若刚做过写操作，配置可能只改了一半；重新进入 TUI 会按当前系统状态收敛。\n' \
    "${C_Y}" "${C_0}" >&2
  exit 130
}
trap 'ui_abort' INT

# ============ 屏幕契约与通用显示原语 ============
SCR_CLEAR=0
if [[ -t 1 ]]; then
  case "${TERM:-}" in
    ''|dumb|unknown) ;;
    *) SCR_CLEAR=1 ;;
  esac
fi
DW=0

scr_clear() { (( SCR_CLEAR )) && printf '\e[H\e[2J'; return 0; }
scr_pause() { local _x; printf '%s%s%s' "${C_D}" "${1:-按回车继续…}" "${C_0}"; read -r _x || true; }
page_wait() { scr_pause "${1:-按回车返回…}"; scr_clear; }

# 显示宽度写入全局 DW：CJK/全角按 2 列，不依赖 wc 或 locale 子进程
_disp_w() {
  local s="$1" i=0 w=0 c n
  while (( i < ${#s} )); do
    c="${s:i:1}"
    printf -v n '%d' "'${c}"
    (( n < 0 )) && n=$(( n + 256 ))
    if (( n < 128 )); then
      w=$((w+1)); i=$((i+1))
    elif (( n <= 255 )); then
      # C locale：按 UTF-8 字节序列长度推进，宽字符仍按 2 列
      if (( n >= 240 )); then w=$((w+2)); i=$((i+4))
      elif (( n >= 224 )); then w=$((w+2)); i=$((i+3))
      elif (( n >= 192 )); then w=$((w+1)); i=$((i+2))
      else w=$((w+1)); i=$((i+1)); fi
    else
      if (( (n>=0x1100&&n<=0x115F) || (n>=0x2E80&&n<=0xA4CF) || (n>=0xAC00&&n<=0xD7A3) \
             || (n>=0xF900&&n<=0xFAFF) || (n>=0xFE30&&n<=0xFE6F) || (n>=0xFF00&&n<=0xFF60) \
             || (n>=0xFFE0&&n<=0xFFE6) )); then w=$((w+2)); else w=$((w+1)); fi
      i=$((i+1))
    fi
  done
  DW="${w}"
}

ui_kv() {
  local label="$1" val="$2" pad
  _disp_w "${label}"; pad=$(( 12 - DW ))
  (( pad < 1 )) && pad=1
  printf '  %s%*s%s\n' "${label}" "${pad}" '' "${val}"
}
ui_item() { printf '  %s%s%s) %s\n' "${C_G}" "$1" "${C_0}" "$2"; }
ui_quit() { printf '  %s0%s) %s\n' "${C_R}" "${C_0}" "${1:-返回主菜单}"; }
ui_yes()  { printf '%s%s%s' "${C_G}" "$1" "${C_0}"; }
ui_no()   { printf '%s%s%s' "${C_Y}" "$1" "${C_0}"; }

handle_cli_meta() {
  (( $# > 0 )) || return 1
  case "$1" in
    -v|--version) printf '%s v%s\n' "${SCRIPT_NAME}" "${APP_VERSION}"; return 0 ;;
    -h|--help)    print_usage; return 0 ;;
    *)
      printf '%s: 未知参数：%s（使用 --help 查看用法；本工具不支持无人值守参数）\n' "${SCRIPT_NAME}" "$1" >&2
      exit 2
      ;;
  esac
}

# ============ 环境前置检查 ============
require_x86_64() { [[ "$(uname -m)" == "x86_64" ]] || die "仅支持 x86_64，当前：$(uname -m)"; }
distro_pretty()  { awk -F= '/^PRETTY_NAME=/{gsub(/"/,"",$2); print $2; exit}' /etc/os-release 2>/dev/null || true; }
is_ubuntu()      { [[ "$(distro_id)" == "ubuntu" ]]; }

# 校验器
v_nonempty()  { [[ -n "$1" ]] || { printf '不能为空\n' >&2; return 1; }; }
v_pyver()     { [[ "$1" =~ ^3\.(12|13)$ ]] || { printf '仅支持 3.12 / 3.13\n' >&2; return 1; }; }
v_action()    { [[ "$1" =~ ^(start|stop|restart|status)$ ]] || { printf '仅支持 start/stop/restart/status\n' >&2; return 1; }; }
v_dir()       { [[ -d "$1" ]] || { printf '目录不存在：%s\n' "$1" >&2; return 1; }; }
v_pybin()     { [[ -x "$1" ]] && "$1" --version >/dev/null 2>&1 || { printf '可执行 Python 无效：%s\n' "$1" >&2; return 1; }; }
v_comfy_dir() { [[ -f "$1/main.py" ]] || { printf '未在该目录找到 main.py：%s\n' "$1" >&2; return 1; }; }

ui_sep()  { printf '%s\n' "${C_D}───────────────────────────────────${C_0}"; }
ui_rule() { printf '%s\n' "${C_D}━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━${C_0}"; }

# ============ 包管理 ============
run_with_timeout() {
  local secs="$1"; shift
  command -v timeout >/dev/null 2>&1 && timeout "${secs}" "$@" || "$@"
}

apt_clean_archives() { apt-get clean >/dev/null 2>&1 || true; }

ensure_cmd() {
  local cmd="$1" pkg="${2:-$1}"
  command -v "${cmd}" >/dev/null 2>&1 && return 0
  warn "缺少命令 ${cmd}（安装包：${pkg}）"
  ask_yesno "现在单独安装 ${pkg}？" y || { die_action "缺少 ${cmd}，已取消（也可在菜单 2 安装基础包）"; return 1; }
  apt_update_index || return 1
  apt_run install -y "${pkg}" || { die_action "安装 ${pkg} 失败"; return 1; }
  apt_clean_archives
}

fetch_file() {
  local url="$1" out="$2" part="${2}.part"
  rm -f -- "${part}"
  if ! command -v curl >/dev/null 2>&1 && command -v wget >/dev/null 2>&1; then
    wget --timeout=20 --tries=3 -O "${part}" "${url}" && [[ -s "${part}" ]] && { mv -f -- "${part}" "${out}"; return 0; }
    rm -f -- "${part}"; return 1
  fi
  command -v curl >/dev/null 2>&1 || ensure_cmd curl curl || return 1
  if curl -fSL --connect-timeout 15 --speed-limit 1024 --speed-time 30 -o "${part}" "${url}" && [[ -s "${part}" ]]; then
    mv -f -- "${part}" "${out}"; return 0
  fi
  rm -f -- "${part}"; return 1
}

install_base_packages() {
  local miss
  local -a miss_arr=() pkgs=()
  read -r -a pkgs <<< "${COMFY_BASE}"
  miss="$(missing_pkgs "${pkgs[@]}")"
  [[ -n "${miss}" ]] || { log "ComfyUI 基础包已全部安装（已满足）"; return 0; }
  printf '缺少基础包：%s\n' "${miss}"
  ask_yesno "确认安装以上基础包？" y || { die_action "已取消安装基础包"; return 1; }
  apt_update_index || return 1
  read -r -a miss_arr <<< "${miss}"
  log "安装：${miss}"
  apt_run install -y "${miss_arr[@]}" || { die_action "安装失败：${miss}（检查网络/源后重试）"; return 1; }
  apt_clean_archives
}

base_missing_summary() {
  local miss
  local -a pkgs=() miss_arr=()
  read -r -a pkgs <<< "${COMFY_BASE}"
  miss="$(missing_pkgs "${pkgs[@]}")"
  [[ -n "${miss}" ]] || { printf '已满足'; return 0; }
  read -r -a miss_arr <<< "${miss}"
  printf '缺 %s 项' "${#miss_arr[@]}"
}

# ============ 状态探测 ============
gpu_hardware_present() {
  local out
  if command -v lspci >/dev/null 2>&1; then
    out="$(lspci 2>/dev/null || true)"
    [[ "${out}" == *NVIDIA* ]] && return 0
  fi
  [[ -e /dev/nvidiactl || -e /dev/nvidia0 ]]
}
gpu_driver_ready() {
  command -v nvidia-smi >/dev/null 2>&1 && run_with_timeout 5 nvidia-smi -L >/dev/null 2>&1
}
gpu_name_and_driver() {
  local out line
  out="$(run_with_timeout 5 nvidia-smi --query-gpu=name,driver_version --format=csv,noheader 2>/dev/null || true)"
  line="${out%%$'\n'*}"; line="${line//$'\r'/}"
  if [[ "${line}" == *", "* ]]; then printf '%s|%s' "${line%, *}" "${line##*, }"
  elif [[ -n "${line}" ]]; then printf '%s|' "${line}"
  else printf '|'; fi
}
gpu_cuda_version() {
  local out
  out="$(run_with_timeout 5 nvidia-smi 2>/dev/null || true)"
  awk '/CUDA Version/ {for (i=1;i<=NF;i++) if ($i=="CUDA" && $(i+1)=="Version:") {print $(i+2); exit}}' <<< "${out}"
}
cuda_major() { printf '%s' "${1%%.*}"; }

disk_target_dir() { [[ -d "${COMFY_DIR}" ]] && printf '%s' "${COMFY_DIR}" || printf '%s' "${ROOT_HOME}"; }
disk_avail_gb() {
  local out; out="$(df -Pk "$(disk_target_dir)" 2>/dev/null || true)"
  awk 'NR==2 {printf "%d", $4/1024/1024}' <<< "${out}"
}

port_listening() {
  local out hex_port
  local -a tcp_files=()
  if command -v ss >/dev/null 2>&1; then
    out="$(ss -tln 2>/dev/null || true)"
    [[ -n "${out}" ]] && { grep -Eq ":${PORT}([[:space:]]|$)" <<< "${out}"; return $?; }
  fi
  [[ -r /proc/net/tcp ]]  && tcp_files+=(/proc/net/tcp)
  [[ -r /proc/net/tcp6 ]] && tcp_files+=(/proc/net/tcp6)
  (( ${#tcp_files[@]} > 0 )) || return 1
  printf -v hex_port '%04X' "${PORT}"
  awk -v p=":${hex_port}" 'FNR>1 && $4=="0A" && toupper($2) ~ (p "$") {found=1; exit} END{exit !found}' "${tcp_files[@]}" 2>/dev/null
}

fw_installed() { command -v ufw >/dev/null 2>&1; }
fw_raw()       { LC_ALL=C ufw status 2>/dev/null || true; }
fw_active()    { [[ "$(fw_raw)" == Status:\ active* ]]; }
fw_has_port_from_raw() {
  local out="$1"
  if [[ "${out}" == Status:\ active* ]]; then
    awk -v p="${PORT}" '($1==p"/tcp"||$1==p) && ($2=="ALLOW"||$2=="LIMIT") && $3!="OUT" && $3!="FWD" {f=1; exit} END{exit !f}' <<< "${out}"
  else
    grep -qE "^ufw (allow|limit) (${PORT}(/tcp)?|from .* to any port ${PORT}( proto tcp)?)\$" <<< "$(fw_added)"
  fi
}
fw_has_port() { fw_installed && fw_has_port_from_raw "$(fw_raw)"; }

unit_exists()       { [[ -f "${UNIT_FILE}" ]]; }
startd_exists()     { [[ -d "${STARTD_DIR}" ]]; }
startd_configured() { startd_exists && [[ -x "${STARTD_FILE}" ]]; }
_svc_state()        { unit_exists && systemd_present && [[ "$(systemctl "$1" "${SERVICE_NAME}" 2>/dev/null || true)" == "$2" ]]; }
service_active()    { _svc_state is-active active; }
service_enabled()   { _svc_state is-enabled enabled; }

tokenize_cmdline() {
  local s="$1" i=0 len="${#1}" ch tok="" in_sq=0 in_dq=0 has_tok=0
  CMD_WORDS=()
  while (( i < len )); do
    ch="${s:i:1}"
    if (( in_sq )); then
      if [[ "${ch}" == "'" ]]; then in_sq=0; else tok+="${ch}"; fi
    elif (( in_dq )); then
      if [[ "${ch}" == '"' ]]; then
        in_dq=0
      elif [[ "${ch}" == '\' ]] && (( i + 1 < len )); then
        i=$((i+1)); tok+="${s:i:1}"
      else
        tok+="${ch}"
      fi
    else
      case "${ch}" in
        [[:space:]])
          if (( has_tok )); then CMD_WORDS+=("${tok}"); tok=""; has_tok=0; fi
          ;;
        "'") in_sq=1; has_tok=1 ;;
        '"') in_dq=1; has_tok=1 ;;
        '\')
          has_tok=1
          if (( i + 1 < len )); then i=$((i+1)); tok+="${s:i:1}"; fi
          ;;
        *) tok+="${ch}"; has_tok=1 ;;
      esac
    fi
    i=$((i+1))
  done
  if (( has_tok )); then CMD_WORDS+=("${tok}"); fi
}

config_file() {
  if systemd_present && [[ -f "${UNIT_FILE}" ]]; then printf '%s' "${UNIT_FILE}"
  elif [[ -f "${STARTD_FILE}" ]]; then printf '%s' "${STARTD_FILE}"
  elif [[ -f "${UNIT_FILE}" ]]; then printf '%s' "${UNIT_FILE}"
  fi
}

config_exec_line() {
  local f="${1:-$(config_file)}"
  [[ -n "${f}" && -f "${f}" ]] || return 0
  if [[ "${f}" == "${UNIT_FILE}" ]]; then
    awk '/^[[:space:]]*ExecStart=/{sub(/^[[:space:]]*ExecStart=[[:space:]]*/, ""); print; exit}' "${f}" 2>/dev/null || true
  else
    awk '
      /^[[:space:]]*#/ || /^[[:space:]]*$/ { next }
      /^[[:space:]]*exec[[:space:]]+/ { sub(/^[[:space:]]*exec[[:space:]]+/, ""); print; exit }
      /main\.py([[:space:]]|$)/ { sub(/^[[:space:]]+/, ""); print; exit }
    ' "${f}" 2>/dev/null || true
  fi
}

is_loopback_addr() {
  case "$1" in
    127.0.0.1|::1|localhost|127.0.0.1,::1|::1,127.0.0.1) return 0 ;;
    *) return 1 ;;
  esac
}

_load_config_words() {
  local f line
  f="$(config_file)"; [[ -n "${f}" ]] || return 1
  line="$(config_exec_line "${f}")"; [[ -n "${line}" ]] || return 1
  tokenize_cmdline "${line}"
}

current_access_mode() {
  local f idx=1 n tok next_tok
  f="$(config_file)"
  [[ -n "${f}" ]] || { printf 'listen'; return 0; }
  _load_config_words || { printf 'tunnel'; return 0; }
  n="${#CMD_WORDS[@]}"
  while (( idx < n )); do
    tok="${CMD_WORDS[$idx]}"
    case "${tok}" in
      --listen=*) is_loopback_addr "${tok#--listen=}" && printf 'tunnel' || printf 'listen'; return 0 ;;
      --listen)
        if (( idx + 1 < n )) && [[ "${CMD_WORDS[$((idx+1))]}" != -* ]]; then
          next_tok="${CMD_WORDS[$((idx+1))]}"
          is_loopback_addr "${next_tok}" && printf 'tunnel' || printf 'listen'
        else
          printf 'listen'
        fi
        return 0
        ;;
    esac
    idx=$((idx+1))
  done
  printf 'tunnel'
}

config_has_cpu() {
  local idx=1
  _load_config_words || return 1
  while (( idx < ${#CMD_WORDS[@]} )); do
    [[ "${CMD_WORDS[$idx]}" == "--cpu" ]] && return 0
    idx=$((idx+1))
  done
  return 1
}

parse_config_port() {
  local idx=1 n tok val=""
  _load_config_words || return 0
  n="${#CMD_WORDS[@]}"
  while (( idx < n )); do
    tok="${CMD_WORDS[$idx]}"
    case "${tok}" in
      --port=*) val="${tok#--port=}"; break ;;
      --port)
        (( idx + 1 < n )) && [[ "${CMD_WORDS[$((idx+1))]}" != -* ]] && val="${CMD_WORDS[$((idx+1))]}"
        break
        ;;
    esac
    idx=$((idx+1))
  done
  [[ "${val}" =~ ^[0-9]+$ ]] && (( 10#${val} >= 1 && 10#${val} <= 65535 )) && printf '%s' "$((10#${val}))"
  return 0
}

sync_env_bin() {
  ENV_BIN="$(dirname "${ENV_PY}")"
  if [[ "${ENV_PY}" == */envs/*/bin/python ]]; then
    ENV_DIR="${ENV_PY%/bin/python}"
    CONDA_ENV_NAME="$(basename "${ENV_DIR}")"
  fi
}

parse_unit_workdir() {
  local line
  [[ -f "${UNIT_FILE}" ]] || return 0
  line="$(awk '/^[[:space:]]*WorkingDirectory=/{sub(/^[[:space:]]*WorkingDirectory=[[:space:]]*/, ""); print; exit}' "${UNIT_FILE}" 2>/dev/null || true)"
  line="${line#\"}"
  line="${line%\"}"
  printf '%s' "${line}"
}

parse_startd_workdir() {
  local line
  [[ -f "${STARTD_FILE}" ]] || return 0
  line="$(awk '
    /^[[:space:]]*cd[[:space:]]+/ {
      sub(/^[[:space:]]*cd[[:space:]]+/, "")
      sub(/[[:space:]]*(\|\||&&|;).*$/, "")
      sub(/[[:space:]]+$/, "")
      if ( (substr($0,1,1)=="\"" && substr($0,length($0),1)=="\"") ||
           (substr($0,1,1)=="\x27" && substr($0,length($0),1)=="\x27") ) {
        $0 = substr($0, 2, length($0)-2)
      }
      print
      exit
    }
  ' "${STARTD_FILE}" 2>/dev/null || true)"
  printf '%s' "${line}"
}

parse_config_python() {
  _load_config_words || return 0
  (( ${#CMD_WORDS[@]} > 0 )) && [[ -x "${CMD_WORDS[0]}" ]] && printf '%s' "${CMD_WORDS[0]}"
  return 0
}

discover_conda_bin() {
  local cand
  for cand in "${CONDA_BIN}" "${ROOT_HOME}/miniforge3/bin/conda" "${ROOT_HOME}/miniconda3/bin/conda" "${ROOT_HOME}/anaconda3/bin/conda" "/opt/conda/bin/conda" "$(command -v conda 2>/dev/null || true)"; do
    [[ -n "${cand}" && -x "${cand}" ]] && { printf '%s' "${cand}"; return 0; }
  done
  return 1
}

discover_native_context() {
  local d="" py="" cbin envline cfg_port
  cfg_port="$(parse_config_port || true)"
  PORT="${cfg_port:-8188}"
  (( CUSTOM_TARGET_SET )) && return 0

  local -a wd_probes=(parse_startd_workdir parse_unit_workdir)
  systemd_present && wd_probes=(parse_unit_workdir parse_startd_workdir)
  for fn in "${wd_probes[@]}"; do
    d="$("${fn}")"; [[ -n "${d}" && -d "${d}" ]] && break || d=""
  done
  if [[ -n "${d}" ]]; then
    COMFY_DIR="${d}"
  elif [[ -f "${ROOT_HOME}/ComfyUI/main.py" || -d "${ROOT_HOME}/ComfyUI/.git" ]]; then
    COMFY_DIR="${ROOT_HOME}/ComfyUI"
  else
    for d in "${ROOT_HOME}/autodl-tmp/ComfyUI" "/workspace/ComfyUI" "/data/ComfyUI" "/opt/ComfyUI"; do
      [[ -f "${d}/main.py" ]] && { COMFY_DIR="${d}"; break; }
    done
  fi

  cbin="$(discover_conda_bin || true)"
  if [[ -n "${cbin}" ]]; then
    CONDA_BIN="${cbin}"; MINIFORGE_DIR="$(dirname "$(dirname "${CONDA_BIN}")")"; MAMBA_BIN="${MINIFORGE_DIR}/bin/mamba"
  fi

  py="$(parse_config_python || true)"
  if [[ -z "${py}" ]]; then
    for d in "${MINIFORGE_DIR}/envs/comfyui/bin/python" "${ROOT_HOME}/miniforge3/envs/comfyui/bin/python" \
             "${COMFY_DIR}/venv/bin/python" "${COMFY_DIR}/.venv/bin/python" "${MINIFORGE_DIR}/envs/comfy/bin/python"; do
      [[ -x "${d}" ]] && { py="${d}"; break; }
    done
  fi
  if [[ -z "${py}" && -f "${ROOT_HOME}/.conda/environments.txt" ]]; then
    while IFS= read -r envline; do
      [[ "${envline}" == */comfyui || "${envline}" == */comfy ]] && [[ -x "${envline}/bin/python" ]] && { py="${envline}/bin/python"; break; }
    done < "${ROOT_HOME}/.conda/environments.txt"
  fi
  [[ -n "${py}" && -x "${py}" ]] && { ENV_PY="${py}"; sync_env_bin; }
  return 0
}

env_py() { HOME="${ROOT_HOME}" "${ENV_PY}" "$@"; }
conda_ok() { [[ -x "${CONDA_BIN}" ]] && "${CONDA_BIN}" --version >/dev/null 2>&1; }
env_ok()   { [[ -x "${ENV_PY}" ]] && env_py --version >/dev/null 2>&1; }
env_python_version() { local out; [[ -x "${ENV_PY}" ]] && out="$(env_py --version 2>&1)" && printf '%s' "${out}" || printf '未创建/未选择'; }
comfy_present() { [[ -f "${COMFY_DIR}/main.py" ]]; }
comfy_git_ok()  { [[ -d "${COMFY_DIR}/.git" ]]; }
comfy_commit()  { comfy_git_ok && git -C "${COMFY_DIR}" rev-parse --short HEAD 2>/dev/null || true; }
comfy_summary() {
  local c
  if comfy_git_ok; then c="$(comfy_commit)"; printf '%s (%s)' "${c:-git}" "${COMFY_DIR}"
  elif comfy_present; then printf '非Git (%s)' "${COMFY_DIR}"
  else printf '未安装'; fi
}
pip_versions() {
  local i
  if [[ ! -x "${ENV_PY}" ]]; then
    for (( i=1; i<$#; i++ )); do printf '|'; done
    return 0
  fi
  HOME="${ROOT_HOME}" run_with_timeout 20 "${ENV_PY}" -c '
import importlib.metadata as m, sys
out = []
for p in sys.argv[1:]:
    try: out.append(m.version(p))
    except Exception: out.append("")
print("|".join(out))
' "$@" 2>/dev/null || { for (( i=1; i<$#; i++ )); do printf '|'; done; }
}
pip_version()       { pip_versions "$1"; }
manager_installed() { [[ -n "$(pip_version comfyui_manager)" ]]; }

public_ip() {
  local url out
  for url in https://api.ipify.org https://ifconfig.me https://ipinfo.io/ip; do
    out="$(curl -4 -fsS --max-time 5 "${url}" 2>/dev/null || true)"
    out="${out//[$'\r\n']/}"
    [[ "${out}" =~ ^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$ ]] && { printf '%s' "${out}"; return 0; }
  done
  return 1
}

mirror_check() {
  curl -fsI --max-time 12 -o /dev/null "$2" 2>/dev/null && { log "镜像可达：$1"; return 0; }
  warn "镜像不可达：$1（$2）"; return 1
}

# ============ 交互原语 ============
# 提示后缀口径（四种，全脚本只允许这四种；中文圆括号，方括号只放输入类别/编号区间）：
#   有默认值  （回车=默认 X）   可留空  （可留空=留空的后果）
#   必填      （必填）          取消/返回（回车=取消）/（回车=返回）/（回车=暂不指定）
ask_yesno() {
  # 显示恒为小写 [y/n]，默认值写在圆括号里；输入大小写不限，只认 y/yes/n/no
  local prompt="$1" def="${2:-n}" ans hint
  case "${def}" in
    y|Y) def=y; hint="是" ;;
    *)   def=n; hint="否" ;;
  esac
  while :; do
    read -rp "${prompt} [y/n]（回车=${hint}） " ans || return 1
    ans="${ans:-${def}}"
    case "${ans,,}" in
      y|yes) return 0 ;;
      n|no)  return 1 ;;
      *)     printf '%s无效输入：请输入 y 或 n。%s\n' "${C_Y}" "${C_0}" >&2 ;;
    esac
  done
}

_ask_loop() {
  local prompt_str="$1" v="$2" def="${3:-}" has_def=0 val
  (( $# >= 3 )) && has_def=1
  while :; do
    read -rp "${prompt_str}" val || die "输入中断"
    if (( has_def )) && [[ -z "${val}" ]]; then val="${def}"; fi
    if "${v}" "${val}"; then printf '%s' "${val}"; return 0; fi
  done
}

ask_input()     { _ask_loop "$1（必填）: " "$2"; }
ask_input_def() { _ask_loop "$1（回车=默认 $3）: " "$2" "$3"; }
ask_input_opt() { _ask_loop "$1（可留空=$3）: " "$2"; }

# ask_menu <提示> <最大编号> [零号含义]：结果写入全局 UI_REPLY（0..max）
# 空回车 = 0（子菜单返回）；非法输入原地重问，不重绘菜单
ask_menu() {
  local prompt="$1" max="$2" zero="${3:-返回主菜单}" input
  while :; do
    read -rp "${prompt} [0-${max}]（回车=${zero}）: " input || die "输入中断"
    input="${input:-0}"
    if [[ "${input}" =~ ^[0-9]+$ ]] && (( 10#${input} <= max )); then
      # shellcheck disable=SC2034  # 由调用方读取
      UI_REPLY="$((10#${input}))"; return 0
    fi
    warn "无效输入：请输入 0-${max}"
  done
}

ask_main() {
  local input
  while :; do
    read -rp "选择 [0-9]（q=退出）: " input || die "输入中断"
    case "${input}" in
      q|Q) MAIN_REPLY="q"; return 0 ;;
      0|1|2|3|4|5|6|7|8|9) MAIN_REPLY="${input}"; return 0 ;;
      *) warn "无效输入：请输入 0-9，或 q 退出" ;;
    esac
  done
}

# ============ 备份 ============
_bk_dirs() {
  [[ -d "${BK_ROOT}" ]] || return 0
  local sort_opt=""
  [[ "${1:-}" == "-r" ]] && sort_opt="-r"
  find "${BK_ROOT}" -mindepth 1 -maxdepth 1 -type d \
    -regextype posix-extended -regex '.*/[0-9]{8}-[0-9]{6}' 2>/dev/null | LC_ALL=C sort ${sort_opt} || true
}

_bk_meta_file() {   # _bk_meta_file <dir> <saved_name> -> <dir>/.<saved_name>.path
  printf '%s/.%s.path' "$1" "$2"
}

_bk_read_meta_path() {   # _bk_read_meta_path <bak_file> -> 原路径（无有效元文件输出空）
  local bak_file="$1" dir name meta p=""
  if [[ "${bak_file}" == */* ]]; then
    dir="${bak_file%/*}"
    name="${bak_file##*/}"
    [[ -n "${dir}" ]] || dir="/"
  else
    dir="."
    name="${bak_file}"
  fi
  meta="$(_bk_meta_file "${dir}" "${name}")"
  if [[ -f "${meta}" && -r "${meta}" ]]; then
    IFS= read -r p < "${meta}" || true
    p="${p%$'\r'}"
    [[ -n "${p}" ]] && printf '%s' "${p}"
  fi
  return 0
}

_bk_write_meta_path() {   # _bk_write_meta_path <dir> <saved_name> <orig_path>
  local meta
  meta="$(_bk_meta_file "$1" "$2")"
  printf '%s\n' "$3" > "${meta}"
}

_bk_alloc_name() {   # _bk_alloc_name <dir> <base>：同秒同目录已有同名备份顺延 <base>.2/.3，绝不覆盖
  local dir="$1" base="$2"
  local cand="${base}" n=1
  while [[ -e "${dir}/${cand}" || -L "${dir}/${cand}" ]]; do
    n=$((n + 1))
    cand="${base}.${n}"
  done
  printf '%s' "${cand}"
}

_bk_find_reusable() {   # _bk_find_reusable <dir> <base> <orig_path>：选同路径中编号最大（最新）的备份名
  local dir="$1" base="$2" orig_path="$3" cand cname meta_p best="" best_num=-1 suf num
  [[ -d "${dir}" ]] || return 0
  for cand in "${dir}/${base}" "${dir}/${base}".[0-9]*; do
    [[ -f "${cand}" ]] || continue
    cname="${cand##*/}"
    if [[ "${cname}" == "${base}" ]]; then
      num=0
    else
      suf="${cname#"${base}".}"
      [[ "${suf}" =~ ^[0-9]+$ ]] || continue
      num=$((10#${suf}))
    fi
    meta_p="$(_bk_read_meta_path "${cand}")"
    if [[ "${meta_p}" == "${orig_path}" ]] || [[ -z "${meta_p}" && "${cname}" == "${base}" ]]; then
      if (( num > best_num )); then
        best_num="${num}"
        best="${cname}"
      fi
    fi
  done
  [[ -n "${best}" ]] && printf '%s' "${best}"
  return 0
}

backup_file() {
  local path="$1" stamp dir newest base reuse_name="" dest_name="" saved_name=""
  [[ -e "${path}" ]] || { printf ''; return 0; }
  base="$(basename -- "${path}")"
  # 最新目录内同目标路径且内容未变则不新建备份，只刷新时间戳并迁移/补写元数据
  newest="$(_bk_dirs | tail -n 1)" || true
  stamp="$(date +%Y%m%d-%H%M%S)"
  dir="${BK_ROOT}/${stamp}"
  if [[ -n "${newest}" ]]; then
    reuse_name="$(_bk_find_reusable "${newest}" "${base}" "${path}")"
  fi
  if [[ -n "${reuse_name}" ]] && cmp -s "${path}" "${newest}/${reuse_name}"; then
    if [[ "${dir}" != "${newest}" ]]; then
      mkdir -p -- "${dir}" || return 1
      dest_name="$(_bk_alloc_name "${dir}" "${base}")"
      mv -- "${newest}/${reuse_name}" "${dir}/${dest_name}" || return 1
      rm -f -- "$(_bk_meta_file "${newest}" "${reuse_name}")"
      _bk_write_meta_path "${dir}" "${dest_name}" "${path}" || return 1
      rmdir -- "${newest}" 2>/dev/null || true
    else
      dest_name="${reuse_name}"
      _bk_write_meta_path "${dir}" "${dest_name}" "${path}" || return 1
    fi
    printf '%s%s 内容未变，复用备份 %s/%s%s\n' "${C_G}" "${path}" "${dir}" "${dest_name}" "${C_0}" >&2
  else
    mkdir -p -- "${dir}" || return 1
    saved_name="$(_bk_alloc_name "${dir}" "${base}")"
    cp -a -- "${path}" "${dir}/${saved_name}" || return 1
    _bk_write_meta_path "${dir}" "${saved_name}" "${path}" || return 1
    printf '%s已备份 %s -> %s/%s%s\n' "${C_G}" "${path}" "${dir}" "${saved_name}" "${C_0}" >&2
  fi
  bk_prune
  printf '%s' "${dir}"
}

# bk_prune：按目标文件维度裁剪，每个分组各自保留最新 BK_KEEP_PER_FILE 份
bk_prune() {
  local keep="${BK_KEEP_PER_FILE:-10}" d f name meta_p gkey cnt mbase orig_name
  local -a dirs=() files=() metas=()
  local -A seen_counts=()
  [[ "${keep}" =~ ^[0-9]+$ ]] && (( keep >= 1 )) || keep=10
  mapfile -t dirs < <(_bk_dirs -r)
  (( ${#dirs[@]} > 0 )) || return 0
  for d in "${dirs[@]}"; do
    [[ -d "${d}" ]] || continue
    mapfile -t files < <(
      find "${d}" -mindepth 1 -maxdepth 1 \( -type f -o -type l \) ! -name '.*.path' 2>/dev/null \
        | awk -F/ '{
            n = $NF
            if (match(n, /\.[0-9]+$/)) { b = substr(n, 1, RSTART - 1); num = substr(n, RSTART + 1) + 0 }
            else { b = n; num = 0 }
            printf "%s\t%010d\t%s\n", b, num, $0
          }' \
        | LC_ALL=C sort -t$'\t' -k1,1 -k2,2nr \
        | cut -f3- || true
    )
    for f in "${files[@]}"; do
      [[ -n "${f}" ]] || continue
      name="$(basename -- "${f}")"
      meta_p="$(_bk_read_meta_path "${f}")"
      if [[ -n "${meta_p}" ]]; then
        gkey="${meta_p}"
      elif [[ "${name}" =~ ^fstab\.[0-9]+$ ]]; then
        gkey="fstab"
      else
        gkey="${name}"
      fi
      cnt="${seen_counts["${gkey}"]:-0}"
      cnt=$((cnt + 1))
      seen_counts["${gkey}"]="${cnt}"
      if (( cnt > keep )); then
        rm -f -- "${f}" "$(_bk_meta_file "${d}" "${name}")"
      fi
    done
    mapfile -t metas < <(find "${d}" -mindepth 1 -maxdepth 1 \( -type f -o -type l \) -name '.*.path' 2>/dev/null || true)
    for meta_p in "${metas[@]}"; do
      [[ -n "${meta_p}" ]] || continue
      mbase="$(basename -- "${meta_p}")"
      orig_name="${mbase#.}"
      orig_name="${orig_name%.path}"
      if [[ ! -e "${d}/${orig_name}" && ! -L "${d}/${orig_name}" ]]; then
        rm -f -- "${meta_p}"
      fi
    done
    rmdir -- "${d}" 2>/dev/null || true
  done
}

# atomic_write_file <目标路径> [权限=644]：从 stdin 原子写入（自动 mkdir/备份/chmod/审计）
atomic_write_file() {
  local path="$1" mode="${2:-644}" dir tmp=""
  dir="$(dirname "${path}")"
  mkdir -p "${dir}" || { audit_log "write_file" "${path}" "fail" "mkdir_failed"; die_action "创建目录 ${dir} 失败"; return 1; }
  if [[ -e "${path}" ]]; then
    backup_file "${path}" >/dev/null || { audit_log "write_file" "${path}" "fail" "backup_failed"; die_action "备份 ${path} 失败，已中止写入"; return 1; }
  fi
  tmp="$(mktemp "${path}.tmp.XXXXXX")" || { audit_log "write_file" "${path}" "fail" "mktemp_failed"; die_action "创建临时文件失败"; return 1; }
  if ! cat > "${tmp}" || ! chmod "${mode}" "${tmp}" || ! mv -f -- "${tmp}" "${path}"; then
    rm -f -- "${tmp}"
    audit_log "write_file" "${path}" "fail" "write_failed"
    die_action "写入 ${path} 失败"
    return 1
  fi
  audit_log "write_file" "${path}" "ok" "mode=${mode}"
  return 0
}

# ============ 共享系统前置、审计、包管理与换源原语 ============
AUDIT_TAG="${AUDIT_TAG:-1804-vps-tui}"

audit_log() {   # audit_log <action> <target> <result> [detail]：写入原生系统日志，缺失 logger 时静默降级
  local action="${1:-unknown}" target="${2:--}" result="${3:-unknown}" detail="${4:-}"
  command -v logger >/dev/null 2>&1 || return 0
  logger -t "${AUDIT_TAG}" -- "action=${action} target=${target} result=${result}${detail:+ detail=${detail}}" 2>/dev/null || true
  return 0
}

require_root() { [[ "${EUID}" -eq 0 ]] || die "${1:-需要 root 运行，请用：sudo -i 后重跑}"; }
require_tty()  { [[ -t 0 ]] || die "${1:-需要交互终端运行，不支持无人值守}"; }

distro_id()      { awk -F= '/^ID=/{gsub(/"/,"",$2); print $2; exit}' /etc/os-release 2>/dev/null || true; }
distro_version() { awk -F= '/^VERSION_ID=/{gsub(/"/,"",$2); print $2; exit}' /etc/os-release 2>/dev/null || true; }
distro_major()   { local v; v="$(distro_version)"; printf '%s' "${v%%.*}"; }

require_distro() {
  local min_u="${1:-0}" min_d="${2:-0}" id major
  id="$(distro_id)"; major="$(distro_major)"
  [[ "${major}" =~ ^[0-9]+$ ]] || major=0
  case "${id}" in
    ubuntu) (( min_u == 0 || 10#${major} >= min_u )) || die "需要 Ubuntu ${min_u}.04+，当前：$(distro_version)" ;;
    debian) (( min_d == 0 || 10#${major} >= min_d )) || die "需要 Debian ${min_d}+，当前：$(distro_version)" ;;
    *) die "仅支持 Debian/Ubuntu，当前：${id:-未知}" ;;
  esac
}

systemd_present() {
  [[ -d /run/systemd/system ]] || [[ "$(ps -p 1 -o comm= 2>/dev/null || true)" == "systemd" ]]
}

missing_pkgs() {   # 输出未安装的包名（空格分隔，单次 dpkg-query 批量查询）
  local out pkg st p
  local -A installed=()
  (( $# > 0 )) || return 0
  out="$(dpkg-query -W -f='${Package}\t${Status}\n' "$@" 2>/dev/null || true)"
  while IFS=$'\t' read -r pkg st; do
    [[ -n "${pkg}" ]] || continue
    [[ "${st}" == *"install ok installed"* ]] && installed["${pkg}"]=1
  done <<< "${out}"
  for p in "$@"; do
    [[ -n "${installed[${p}]:-}" ]] || printf '%s ' "${p}"
  done
}

apt_run() {
  DEBIAN_FRONTEND=noninteractive apt-get -o DPkg::Lock::Timeout=60 "$@"
}

apt_update_index() {
  log "apt-get update"
  apt_run update || { die_action "apt-get update 失败（检查网络与软件源）"; return 1; }
  # shellcheck disable=SC2034
  APT_UPDATED=1
  declare -F apt_pending_invalidate >/dev/null 2>&1 && apt_pending_invalidate || true
  return 0
}

fw_added() {
  local out
  out="$(LC_ALL=C ufw show added 2>/dev/null)" || true
  printf '%s' "${out}"
}

mirror_instructions() {
  printf '  第三方来源：SuperManito 的 LinuxMirrors（%s）\n' "${LINUXMIRRORS_URL}"
  printf '  免责声明：本项目不提供或维护该脚本，也未对当前在线版本完成全量安全审计。\n'
  printf '  只有在你自行审阅并接受以 root 执行第三方代码的风险后才运行。\n'
  printf '  运行前确认已创建 Snapshot；对应命令：\n'
  printf '    bash <(curl -fsSL %s)\n' "${LINUXMIRRORS_URL}"
  printf '  若随后继续本流程，请在第三方脚本中选择不升级软件包；本流程稍后会处理升级。\n'
}

exec_linuxmirrors_script() {   # exec_linuxmirrors_script <标签> <URL> [额外参数...]
  local label="$1" url="$2" tmp rc=0
  shift 2
  if ! command -v curl >/dev/null 2>&1; then
    warn "缺少 curl 命令，无法自动拉取${label}脚本"
    ask_yesno "现在安装 curl？" y || { die_action "已取消（请先安装 curl 或手动执行）"; return 1; }
    apt_update_index || return 1
    apt_run install -y curl || { die_action "安装 curl 失败"; return 1; }
  fi
  tmp="$(mktemp "${TMPDIR:-/tmp}/linuxmirrors.XXXXXX.sh")" || { die_action "创建临时脚本失败"; return 1; }
  log "拉取 ${url}"
  if ! curl -fsSL --connect-timeout 15 --max-time 60 -o "${tmp}" "${url}" || [[ ! -s "${tmp}" ]]; then
    rm -f -- "${tmp}"
    die_action "下载${label}脚本失败（检查网络或手动执行上方命令）"
    return 1
  fi
  bash "${tmp}" "$@" || rc=$?
  rm -f -- "${tmp}"
  (( rc == 0 )) || { die_action "${label}脚本退出异常（exit ${rc}）"; return 1; }
  log "${label}脚本执行完成"
  return 0
}

mirror_execute_linuxmirrors() {   # mirror_execute_linuxmirrors [标签]
  local label="${1:-换源}"
  if declare -F apt_backup_sources >/dev/null 2>&1; then
    apt_backup_sources
  fi
  exec_linuxmirrors_script "${label}" "${LINUXMIRRORS_URL}"
}
# ============ 驱动 ============
nvidia_repo_name() {
  local id major
  id="$(distro_id)"; major="$(distro_major)"
  case "${id}:${major}" in
    ubuntu:20|ubuntu:22|ubuntu:24) printf '%s%s04' "${id}" "${major}" ;;
    debian:11|debian:12|debian:13) printf '%s%s' "${id}" "${major}" ;;
    *) return 1 ;;
  esac
}

nvidia_repo_configured() {
  grep -rnq "developer.download.nvidia.com/compute/cuda/repos" /etc/apt/sources.list /etc/apt/sources.list.d/ 2>/dev/null
}

driver_dpkg_owner() {
  local smi real out
  smi="$(command -v nvidia-smi 2>/dev/null || true)"
  [[ -n "${smi}" ]] || return 0
  real="$(readlink -f "${smi}" 2>/dev/null || printf '%s' "${smi}")"
  out="$(dpkg -S "${real}" 2>/dev/null || dpkg -S "${smi}" 2>/dev/null || true)"
  printf '%s' "${out%%:*}"
}

driver_installed_pkg() {
  local out pkg ver st exact_pkg="" branch_pkg="" first_driver=""
  out="$(dpkg-query -W -f='${Package}\t${Version}\t${Status}\n' \
    'nvidia-open' 'nvidia-open-*' 'cuda-drivers' 'cuda-drivers-*' 'nvidia-driver-*' 2>/dev/null || true)"
  while IFS=$'\t' read -r pkg ver st; do
    [[ "${st}" == *"install ok installed"* ]] || continue
    [[ "${pkg}" == "nvidia-open" || "${pkg}" == "cuda-drivers" ]] && { exact_pkg="${pkg}"; break; }
    [[ -z "${branch_pkg}" && "${pkg}" =~ ^(nvidia-open|cuda-drivers)-[0-9]+$ ]] && branch_pkg="${pkg}"
    [[ -z "${first_driver}" && "${pkg}" =~ ^nvidia-driver-[0-9]+(-server)?(-open)?$ ]] && first_driver="${pkg}"
  done <<< "${out}"
  printf '%s' "${exact_pkg:-${branch_pkg:-${first_driver}}}"
}

apt_pkg_policy() {
  local pkg="$1" out inst cand
  out="$(LC_ALL=C apt-cache policy "${pkg}" 2>/dev/null || true)"
  inst="$(awk '/^[[:space:]]*Installed:/ {print $2; exit}' <<< "${out}")"
  cand="$(awk '/^[[:space:]]*Candidate:/ {print $2; exit}' <<< "${out}")"
  [[ "${inst}" == "(none)" ]] && inst=""
  [[ "${cand}" == "(none)" ]] && cand=""
  printf '%s|%s' "${inst}" "${cand}"
}

driver_flavor_label() {
  local pkg owner
  pkg="$(driver_installed_pkg)"
  [[ -n "${pkg}" ]] && { printf '%s (dpkg)' "${pkg}"; return 0; }
  if gpu_driver_ready; then
    owner="$(driver_dpkg_owner)"
    [[ -n "${owner}" ]] && printf '%s (dpkg)' "${owner}" || printf '非dpkg(.run或宿主机透传)'
    return 0
  fi
  printf '未安装'
}

driver_guard_environment() {
  if ! systemd_present && gpu_driver_ready; then
    printf '\n'
    warn "检测到非 systemd 环境（疑似容器实例），且 nvidia-smi 已就绪。"
    printf '  容器的 GPU 驱动通常由宿主机提供，一般无需在容器内重装。\n\n'
    ask_yesno "仍要在当前环境继续安装/升级驱动？" n || { log "已取消驱动操作"; return 1; }
  fi
  if gpu_driver_ready && [[ -z "$(driver_dpkg_owner)" ]]; then
    printf '\n'
    warn "当前 nvidia-smi 不归属于任何 apt/dpkg 包（疑似 .run 手动安装或宿主机透传）。"
    printf '  - 直接通过 apt 安装/升级可能与现有内核模块冲突并破坏驱动。\n'
    printf '  - 继续前建议先确认已在云平台创建 Snapshot。\n\n'
    ask_yesno "确认仍通过 apt 安装/升级驱动？" n || { die_action "已中止，避免覆盖非 dpkg 驱动"; return 1; }
  fi
}

nvidia_repo_setup() {
  local repo keyring="${TMPD}/cuda-keyring.deb"
  nvidia_repo_configured && { log "NVIDIA 官方源已配置（刷新索引）"; apt_update_index; return $?; }
  repo="$(nvidia_repo_name)" || { die_action "当前发行版不支持 NVIDIA 官方源"; return 1; }
  fetch_file "https://developer.download.nvidia.com/compute/cuda/repos/${repo}/x86_64/cuda-keyring_1.1-1_all.deb" "${keyring}" \
    || { die_action "下载 cuda-keyring 失败"; return 1; }
  dpkg -i "${keyring}" || { rm -f "${keyring}"; die_action "安装 cuda-keyring 失败"; return 1; }
  rm -f "${keyring}"
  apt_update_index
}

v_driver_branch() {
  [[ "$1" =~ ^[0-9]{3}$ ]] || { printf '请输入 3 位数字大版本号（如 580、590）\n' >&2; return 1; }
  (( 10#$1 >= 580 )) || { printf 'v1 要求驱动 >=580，拒绝分支 %s\n' "$1" >&2; return 1; }
}
v_choice_three() { [[ "$1" =~ ^(1|2|3)$ ]] || { printf '请输入 1、2 或 3\n' >&2; return 1; }; }
v_choice_driver() { [[ "$1" =~ ^(1|2)$ ]] || { printf '请输入 1 或 2\n' >&2; return 1; }; }

pkg_ver_major() {
  local v="${1#*:}"; v="${v%%.*}"; v="${v%%-*}"
  printf '%s' "${v}"
}

driver_apt_install_pkg() {
  local pkg="$1" pol inst cand cand_major
  local -a apt_flags=(-y)
  pol="$(apt_pkg_policy "${pkg}")"; inst="${pol%%|*}"; cand="${pol#*|}"
  [[ -n "${cand}" ]] || { die_action "软件源中未找到 ${pkg}（检查分支号或 apt 源）"; return 1; }
  cand_major="$(pkg_ver_major "${cand}")"
  if [[ "${cand_major}" =~ ^[0-9]+$ ]] && (( 10#${cand_major} < 580 )); then
    die_action "软件源中 ${pkg} 最高候选为 ${cand}（低于 580 / CUDA 13 门槛；旧发行版如 Ubuntu 20.04 / Debian 11 请升级到 Ubuntu 22.04+ 或 Debian 12+）"
    return 1
  fi
  if [[ -n "${inst}" && "${inst}" == "${cand}" ]]; then
    log "${pkg} 当前已是源内最新稳定版（${inst}）"
    ask_yesno "是否仍强制重装 ${pkg}？" n || { DRIVER_CHANGED=0; return 0; }
    apt_flags+=(--reinstall)
  else
    printf '  目标包：%s（当前：%s -> 候选：%s）\n' "${pkg}" "${inst:-未安装}" "${cand}"
    ask_yesno "确认安装/升级到 ${pkg} (${cand})？" y || { DRIVER_CHANGED=0; log "已取消驱动安装/升级"; return 0; }
  fi
  apt_run install "${apt_flags[@]}" "${pkg}" || { die_action "安装/升级 ${pkg} 失败"; return 1; }
  apt_clean_archives
  DRIVER_CHANGED=1
}

driver_install_path_a() {
  local out max branches target_branch pkg pol inst cand suffix="" avail_branches
  if ! command -v ubuntu-drivers >/dev/null 2>&1; then
    apt_update_index || return 1
    apt_run install -y ubuntu-drivers-common || { die_action "安装 ubuntu-drivers-common 失败"; return 1; }
  fi
  out="$(ubuntu-drivers devices 2>/dev/null || true)"
  printf '%s\n' "${out}"
  branches="$(sed -n 's/.*nvidia-driver-\([0-9][0-9]*\).*/\1/p' <<< "${out}" | sort -nu || true)"
  max="$(tail -n 1 <<< "${branches}")"
  if [[ -z "${max}" ]] || (( 10#${max} < 580 )); then
    warn "系统源最高驱动：${max:-未知}（低于 580），改走 NVIDIA 官方源"
    driver_install_path_b; return $?
  fi
  [[ "$(driver_installed_pkg)" == *-open ]] && suffix="-open"
  avail_branches="$(awk '$1>=580{printf "%s ", $1}' <<< "${branches}")"
  target_branch="$(ask_input_def "Ubuntu 系统源目标大版本（可用 >=580：${avail_branches}）" v_driver_branch "${max}")" || return 1
  pkg="nvidia-driver-${target_branch}${suffix}"
  pol="$(apt_pkg_policy "${pkg}")"; inst="${pol%%|*}"; cand="${pol#*|}"
  if [[ -z "${cand}" && -n "${suffix}" ]]; then
    pkg="nvidia-driver-${target_branch}"; pol="$(apt_pkg_policy "${pkg}")"; inst="${pol%%|*}"; cand="${pol#*|}"
  fi
  if [[ -n "${inst}" && "${inst}" == "${cand}" ]]; then
    log "Ubuntu 系统源 ${pkg} 已是最新（${inst}）"
    ask_yesno "改用 NVIDIA 官方源检查是否有更新的稳定版本？" n && { driver_install_path_b; return $?; }
    DRIVER_CHANGED=0; return 0
  fi
  driver_apt_install_pkg "${pkg}"
}

driver_install_path_b() {
  local cur_pkg pol_open pol_cuda def="1" mode branch pkg
  nvidia_repo_setup || return 1
  cur_pkg="$(driver_installed_pkg)"
  pol_open="$(apt_pkg_policy nvidia-open)"; pol_cuda="$(apt_pkg_policy cuda-drivers)"
  printf '\n%sNVIDIA 官方源最新稳定候选：%s\n' "${C_B}" "${C_0}"
  printf '  1) nvidia-open  （开源内核模块，Turing+ 推荐） 当前: %-16s 候选: %s\n' "${pol_open%%|*}" "${pol_open#*|}"
  printf '  2) cuda-drivers （官方闭源/全兼容稳定版）        当前: %-16s 候选: %s\n' "${pol_cuda%%|*}" "${pol_cuda#*|}"
  printf '  3) 指定驱动大版本号（如 580 / 590）\n\n'
  [[ "${cur_pkg}" == cuda-drivers* ]] && def="2"
  mode="$(ask_input_def "选择安装/升级方式" v_choice_three "${def}")" || return 1
  case "${mode}" in
    1) pkg="nvidia-open" ;;
    2) pkg="cuda-drivers" ;;
    3)
      branch="$(ask_input_def "输入驱动大版本号（>=580）" v_driver_branch "580")" || return 1
      ask_yesno "使用开源内核模块分支（nvidia-open-${branch}）？选 n 则装 cuda-drivers-${branch}" y \
        && pkg="nvidia-open-${branch}" || pkg="cuda-drivers-${branch}"
      ;;
  esac
  if ! driver_apt_install_pkg "${pkg}"; then
    [[ "${pkg}" == nvidia-open* ]] && warn "nvidia-open 安装失败。Volta 及更老 GPU 或部分云环境可改选 2) cuda-drivers"
    return 1
  fi
}

driver_install_action() {
  local choice="2" g_info
  DRIVER_CHANGED=0
  g_info="$(gpu_name_and_driver)"
  printf '  当前驱动：%s / %s（CUDA %s）\n' "${g_info#*|}" "$(driver_flavor_label)" "$(gpu_cuda_version)"
  driver_guard_environment || return 1
  if is_ubuntu; then
    printf '  1) Ubuntu 系统源（支持 >=580 分支）\n  2) NVIDIA 官方源（最新稳定版 / 可选版本）\n'
    choice="$(ask_input_def "选择驱动来源" v_choice_driver "2")" || return 1
  else
    log "Debian 无 ubuntu-drivers，直接使用 NVIDIA 官方源"
  fi
  case "${choice}" in
    1) driver_install_path_a || return 1 ;;
    2) driver_install_path_b || return 1 ;;
    *) die_action "无效选择"; return 1 ;;
  esac
  (( DRIVER_CHANGED )) && warn "驱动已安装/更新：必须重启后新版驱动才会生效"
  return 0
}

cuda_toolkit_install() {
  local nvcc_ver="未安装" pol inst cand bashrc="${ROOT_HOME}/.bashrc"
  local -a apt_flags=(-y)
  if command -v nvcc >/dev/null 2>&1; then
    nvcc_ver="$(nvcc --version 2>/dev/null | awk '/release/ {for(i=1;i<=NF;i++) if($i=="release"){print $(i+1); exit}}' || true)"
    nvcc_ver="${nvcc_ver%,}"
  else
    warn "未检测到 nvcc；安装 cuda-toolkit 仅用于本地编译 sageattention/flash-attn 等插件"
  fi
  printf '  当前 nvcc：%s\n' "${nvcc_ver:-未知}"
  ask_yesno "检查并安装/升级系统级 cuda-toolkit（体积较大）？" n || { log "已取消 cuda-toolkit 安装"; return 0; }
  nvidia_repo_setup || return 1
  pol="$(apt_pkg_policy cuda-toolkit)"; inst="${pol%%|*}"; cand="${pol#*|}"
  printf '  cuda-toolkit 当前：%s -> 候选：%s\n' "${inst:-未安装}" "${cand:-未知}"
  if [[ -n "${inst}" && "${inst}" == "${cand}" ]]; then
    log "cuda-toolkit 已是最新（${inst}）"
    ask_yesno "仍重装 cuda-toolkit？" n || return 0
    apt_flags+=(--reinstall)
  fi
  apt_run install "${apt_flags[@]}" cuda-toolkit || { die_action "cuda-toolkit 安装失败"; return 1; }
  apt_clean_archives
  backup_file "${bashrc}" >/dev/null || { die_action "备份 ${bashrc} 失败"; return 1; }
  if ! grep -qF '/usr/local/cuda/bin' "${bashrc}" 2>/dev/null; then
    # shellcheck disable=SC2016
    printf '\nexport PATH="/usr/local/cuda/bin${PATH:+:${PATH}}"\nexport LD_LIBRARY_PATH="/usr/local/cuda/lib64${LD_LIBRARY_PATH:+:${LD_LIBRARY_PATH}}"\n' \
      >> "${bashrc}" || { die_action "写入 ${bashrc} 失败"; return 1; }
  fi
  log "cuda-toolkit 已安装/更新；重新登录 SSH 后 nvcc 指向 /usr/local/cuda"
}

# 返回：0 继续；1 失败；2 驱动已安装或升级，必须重启后续跑
detect_or_install_driver() {
  local cv major g_info
  DRIVER_CHANGED=0
  if gpu_hardware_present; then
    CPU_MODE=0; CPU_MODE_DECIDED=1
    if gpu_driver_ready; then
      cv="$(gpu_cuda_version)"; major="$(cuda_major "${cv}")"
      if [[ "${major}" =~ ^[0-9]+$ ]] && (( 10#${major} >= 13 )); then
        g_info="$(gpu_name_and_driver)"
        log "GPU：${g_info%%|*}；驱动 ${g_info#*|} [$(driver_flavor_label)]；CUDA ${cv}"
        log "说明：当前满足最低要求（>=580 / CUDA 13.0+），是否已是最新稳定版需与软件源对比"
        if ! systemd_present; then
          log "当前为非 systemd 环境（疑似容器实例），驱动由宿主机提供，跳过容器内驱动升级"
        elif ask_yesno "是否联网检查软件源，对比当前驱动与最新稳定版并按需升级？" n; then
          driver_install_action || return 1
          (( DRIVER_CHANGED )) && return 2
        fi
        return 0
      fi
      warn "驱动 CUDA ${cv:-未知} 低于 13.0（驱动 <580），v1 不支持 cu126 回退"
      ask_yesno "现在安装/升级驱动？安装后必须重启" y || { die_action "驱动不足，已中止。请先升级到 580+ 或换带新版驱动的镜像"; return 1; }
      driver_install_action || return 1
      (( DRIVER_CHANGED )) && return 2
      die_action "未安装或升级驱动，当前仍不满足 >=580 / CUDA 13 要求，已中止"; return 1
    fi
    warn "检测到 NVIDIA 硬件，但 nvidia-smi 不可用（驱动未安装或未加载）"
    if ask_yesno "现在安装驱动？安装后必须重启" y; then
      driver_install_action || return 1
      (( DRIVER_CHANGED )) && return 2
      die_action "未安装驱动，当前无可用 GPU 驱动，已中止"; return 1
    fi
    ask_yesno "不装驱动，改用 CPU 测试模式继续？" n && { CPU_MODE=1; CPU_MODE_DECIDED=1; return 0; }
    die_action "已中止"; return 1
  fi
  ask_yesno "未检测到 NVIDIA GPU，进入 CPU 测试模式？" n && { CPU_MODE=1; CPU_MODE_DECIDED=1; return 0; }
  die_action "没有 GPU 且未选择 CPU 模式，已中止"; return 1
}

reboot_now() {
  ask_yesno "现在重启服务器？未保存的工作会丢失" n || { log "已取消重启"; return 0; }
  log "即将重启"
  systemctl reboot 2>/dev/null || reboot || { die_action "重启命令失败，请手动执行 reboot"; return 1; }
}

# ============ Miniforge / Python ============
_set_conda_env() {
  ENV_DIR="${MINIFORGE_DIR}/envs/${CONDA_ENV_NAME}"
  ENV_PY="${ENV_DIR}/bin/python"
  sync_env_bin
}

condarc_write() {
  local f="${ROOT_HOME}/.condarc" cur
  cur="$(cat "${f}" 2>/dev/null || true)"
  [[ "${cur}" == *"${CONDA_MIRROR}"* ]] && { log ".condarc 已指向清华镜像（已满足）"; return 0; }
  if [[ -e "${f}" ]]; then
    backup_file "${f}" >/dev/null || { die_action "备份 ${f} 失败"; return 1; }
    ask_yesno "覆盖现有 .condarc（将备份）？" y || { warn "保留现有 .condarc；mamba 可能仍走旧源"; return 0; }
  fi
  cat > "${f}" <<EOF
channels:
  - conda-forge
show_channel_urls: true
custom_channels:
  conda-forge: ${CONDA_MIRROR}
EOF
  log "已写入 ${f}（清华 conda-forge 镜像）"
}

conda_init_bash() {
  backup_file "${ROOT_HOME}/.bashrc" >/dev/null || { die_action "备份 ${ROOT_HOME}/.bashrc 失败"; return 1; }
  HOME="${ROOT_HOME}" "${CONDA_BIN}" init bash || warn "conda init bash 失败；脚本仍用绝对路径调用 conda"
}

miniforge_install() {
  local installer="${TMPD}/miniforge.sh" target_dir="${MINIFORGE_DIR}" want_new_miniforge=0
  if conda_ok; then
    if [[ "${MINIFORGE_DIR}" == "${ROOT_HOME}/miniforge3" ]]; then
      log "Miniforge 已安装（已满足）：$("${CONDA_BIN}" --version 2>/dev/null || true)"
      conda_init_bash || return 1
      condarc_write; return $?
    fi
    warn "检测到系统已有其他 conda：${CONDA_BIN}（$("${CONDA_BIN}" --version 2>/dev/null || true)）"
    if ask_yesno "直接复用已有 conda（选 n 则另行安装 Miniforge 到 ${ROOT_HOME}/miniforge3）？" y; then
      conda_init_bash || return 1
      condarc_write; return $?
    fi
    target_dir="${ROOT_HOME}/miniforge3"; want_new_miniforge=1
  fi
  log "下载 Miniforge（清华镜像）"
  if ! fetch_file "${MINIFORGE_URL}" "${installer}"; then
    warn "清华 Miniforge 下载失败"
    ask_yesno "改用 GitHub 官方地址重试？" y || { die_action "已取消 Miniforge 安装"; return 1; }
    fetch_file "${MINIFORGE_FALLBACK}" "${installer}" || { die_action "Miniforge 下载失败"; return 1; }
  fi
  bash "${installer}" -b -u -p "${target_dir}" || { die_action "Miniforge 安装失败"; return 1; }
  rm -f "${installer}"
  [[ -x "${target_dir}/bin/conda" ]] && "${target_dir}/bin/conda" --version >/dev/null 2>&1 || { die_action "Miniforge 安装后不可用"; return 1; }
  MINIFORGE_DIR="${target_dir}"; CONDA_BIN="${MINIFORGE_DIR}/bin/conda"; MAMBA_BIN="${MINIFORGE_DIR}/bin/mamba"
  _set_conda_env
  (( want_new_miniforge )) && CUSTOM_TARGET_SET=1
  conda_init_bash || return 1
  condarc_write || return 1
  log "Miniforge 安装完成：$("${CONDA_BIN}" --version 2>/dev/null || true)"
}

conda_update_action() {
  conda_ok || { die_action "未检测到可用的 conda/Miniforge"; return 1; }
  log "当前：$("${CONDA_BIN}" --version 2>/dev/null || true)"
  ask_yesno "更新 base 环境中的 conda / mamba 到最新稳定版？" y || { log "已取消更新"; return 0; }
  HOME="${ROOT_HOME}" "${CONDA_BIN}" update -n base conda -y || { die_action "conda 更新失败"; return 1; }
  [[ -x "${MAMBA_BIN}" ]] && { HOME="${ROOT_HOME}" "${CONDA_BIN}" update -n base mamba -y || warn "mamba 更新未完成，不影响使用"; }
  log "更新后：$("${CONDA_BIN}" --version 2>/dev/null || true)"
}

env_py_minor_ok() {
  env_ok && env_py -c 'import sys; raise SystemExit(0 if sys.version_info >= (3, 12) else 1)' >/dev/null 2>&1
}

env_create() {
  local ver="${1:-${PY_VER}}" runner="${MAMBA_BIN}"
  if ! conda_ok; then
    env_py_minor_ok && { log "Python 环境已存在（已满足）：$(env_python_version)"; return 0; }
    die_action "未检测到 conda/Miniforge，请先安装或切换 Python 环境"; return 1
  fi
  if env_ok; then
    env_py_minor_ok && { log "Python 环境已存在（已满足）：$(env_python_version)"; return 0; }
    warn "当前探测到的 Python 版本较低：$(env_python_version)（${ENV_PY}），推荐使用 Python 3.12+"
    ask_yesno "仍保留当前 Python 环境继续？（选 n 则新建 conda 环境 comfyui Python ${ver}）" n && return 0
    CONDA_ENV_NAME="comfyui"; _set_conda_env; CUSTOM_TARGET_SET=1
    env_py_minor_ok && { log "已切换到现有 conda 环境：$(env_python_version)"; return 0; }
    if [[ -d "${ENV_DIR}" ]]; then
      HOME="${ROOT_HOME}" "${CONDA_BIN}" env remove -n "${CONDA_ENV_NAME}" -y || { die_action "清理旧 ${CONDA_ENV_NAME} 环境失败"; return 1; }
    fi
  fi
  [[ -x "${runner}" ]] || runner="${CONDA_BIN}"
  log "创建 conda 环境 ${CONDA_ENV_NAME}（Python ${ver}）"
  HOME="${ROOT_HOME}" "${runner}" create -n "${CONDA_ENV_NAME}" "python=${ver}" -y \
    || { die_action "创建 ${CONDA_ENV_NAME} 环境失败（检查 condarc 镜像与网络）"; return 1; }
  _set_conda_env
  env_ok || { die_action "环境创建后 ${ENV_PY} 不可用"; return 1; }
}

env_recreate() {
  local ver target_dir="${MINIFORGE_DIR}/envs/${CONDA_ENV_NAME}"
  conda_ok || { die_action "未检测到 conda/Miniforge，无法重建 conda 环境"; return 1; }
  warn "重建会删除 conda 环境 ${CONDA_ENV_NAME}（${target_dir}，模型与 ComfyUI 代码不受影响）"
  ask_yesno "确认重建 ${CONDA_ENV_NAME} 环境？" n || { log "已取消重建"; return 0; }
  ver="$(ask_input_def "Python 版本" v_pyver "${PY_VER}")" || return 1
  if [[ -d "${target_dir}" ]]; then
    HOME="${ROOT_HOME}" "${CONDA_BIN}" env remove -n "${CONDA_ENV_NAME}" -y || { die_action "删除环境失败"; return 1; }
  fi
  _set_conda_env; CUSTOM_TARGET_SET=1
  env_create "${ver}"
}

_pick_candidate() {   # _pick_candidate <清单标题> <提示> <校验器> <失败提示> <"path|display"...> -> 写入 PICKED_VAL
  local header="$1" prompt="$2" validator="$3" errmsg="$4" entry idx=1 custom
  shift 4
  local -a paths=()
  if (( $# > 0 )); then
    printf '\n%s\n' "${header}"
    for entry in "$@"; do
      paths+=("${entry%%|*}")
      printf '  %d) %s\n' "${idx}" "${entry#*|}"
      idx=$((idx+1))
    done
  fi
  custom="$(ask_input "${prompt}" v_nonempty)" || return 1
  if [[ "${custom}" =~ ^[0-9]+$ ]] && (( 10#${custom} >= 1 && 10#${custom} <= ${#paths[@]} )); then
    custom="${paths[$((10#${custom}-1))]}"
  fi
  "${validator}" "${custom}" || { die_action "${errmsg}：${custom}"; return 1; }
  PICKED_VAL="${custom}"
}

select_python_target() {
  local line PICKED_VAL=""
  local -a cands=()
  if conda_ok && [[ -f "${ROOT_HOME}/.conda/environments.txt" ]]; then
    while IFS= read -r line; do
      [[ -n "${line}" && -x "${line}/bin/python" ]] && cands+=("${line}/bin/python|${line}/bin/python ($("${line}/bin/python" --version 2>&1 || true))")
    done < "${ROOT_HOME}/.conda/environments.txt"
  fi
  for line in "${COMFY_DIR}/venv/bin/python" "${COMFY_DIR}/.venv/bin/python" "$(command -v python3 2>/dev/null || true)"; do
    [[ -n "${line}" && -x "${line}" ]] && cands+=("${line}|${line} ($("${line}" --version 2>&1 || true))")
  done
  printf '当前 Python：%s (%s)\n' "${ENV_PY}" "$(env_python_version)"
  printf '  可直接输入候选编号，或输入任意 python 可执行文件完整路径\n'
  _pick_candidate "已探测到的候选 Python：" "选择编号或输入 Python 路径" v_pybin "Python 路径无效" "${cands[@]}" || return 1
  ENV_PY="${PICKED_VAL}"; sync_env_bin; CUSTOM_TARGET_SET=1
  log "本次会话已切换 Python：${ENV_PY}（$(env_python_version)）"
}

select_comfy_target() {
  local d PICKED_VAL=""
  local -a cands=()
  for d in "${ROOT_HOME}/ComfyUI" "${ROOT_HOME}/autodl-tmp/ComfyUI" "/workspace/ComfyUI" "/data/ComfyUI" "/opt/ComfyUI"; do
    [[ -f "${d}/main.py" ]] && cands+=("${d}|${d}")
  done
  printf '当前 ComfyUI 目录：%s（%s）\n' "${COMFY_DIR}" "$(comfy_summary)"
  printf '  可输入候选编号，或输入任意包含 main.py 的 ComfyUI 目录路径\n'
  _pick_candidate "已探测到的 ComfyUI 目录：" "选择编号或输入 ComfyUI 目录" v_comfy_dir "目录无效（缺少 main.py）" "${cands[@]}" || return 1
  COMFY_DIR="${PICKED_VAL%/}"; CUSTOM_TARGET_SET=1
  log "本次会话已切换 ComfyUI 目录：${COMFY_DIR}（$(comfy_summary)）"
}

# ============ ComfyUI / PyTorch ============
pip_config_write() {
  local f="${ROOT_HOME}/.config/pip/pip.conf" cur=""
  if env_ok; then
    cur="$(env_py -m pip config get global.index-url 2>/dev/null || true)"
  elif [[ -f "${f}" ]]; then
    cur="$(awk -F= '/^[[:space:]]*index-url[[:space:]]*=/{gsub(/[[:space:]]/,"",$2); print $2; exit}' "${f}" 2>/dev/null || true)"
  fi
  [[ "${cur}" == "${PIP_MIRROR}" ]] && { log "pip 已指向阿里云镜像（已满足）"; return 0; }
  if [[ -e "${f}" ]]; then
    backup_file "${f}" >/dev/null || { die_action "备份 ${f} 失败"; return 1; }
    ask_yesno "覆盖现有 pip 配置 ${f}（将备份）？" y || { warn "保留现有 pip 配置"; return 0; }
  fi
  mkdir -p "$(dirname "${f}")" || { die_action "创建 pip 配置目录失败"; return 1; }
  printf '[global]\nindex-url = %s\n' "${PIP_MIRROR}" > "${f}"
  log "pip 全局源已设为 ${PIP_MIRROR}（写入 ${f}）"
}

pip_install() { env_py -m pip install --timeout 30 --retries 3 "$@"; }

pip_install_fallback() {
  local desc="$1"; shift
  pip_install "$@" && return 0
  warn "${desc} 安装失败（阿里 PyPI）"
  ask_yesno "改用清华 PyPI 重试？" y && pip_install --index-url "${PIP_MIRROR_FALLBACK}" "$@"
}

git_net() { GIT_TERMINAL_PROMPT=0 git -c http.lowSpeedLimit=1024 -c http.lowSpeedTime=30 "$@"; }

comfy_clone_or_pull() {
  ensure_cmd git git || return 1
  if [[ -d "${COMFY_DIR}" && ! -d "${COMFY_DIR}/.git" ]]; then
    comfy_present && { warn "${COMFY_DIR} 已存在（非 git 目录，跳过 git pull 并保留现有代码）"; return 0; }
    die_action "${COMFY_DIR} 存在且既无 .git 也无 main.py，拒绝覆盖"; return 1
  fi
  if comfy_git_ok; then
    local before after
    before="$(git -C "${COMFY_DIR}" rev-parse --short HEAD 2>/dev/null || true)"
    git_net -C "${COMFY_DIR}" pull --ff-only || { warn "git pull 失败（可能有本地改动或分支分叉）；保留当前代码继续"; return 0; }
    after="$(git -C "${COMFY_DIR}" rev-parse --short HEAD 2>/dev/null || true)"
    log "ComfyUI：${before} -> ${after:-未知}"
    return 0
  fi
  log "克隆 ComfyUI 到 ${COMFY_DIR}"
  if ! git_net clone "${COMFY_REPO}" "${COMFY_DIR}"; then
    warn "GitHub clone 失败"
    ask_yesno "使用 ghproxy 代理重试 clone？" n || { die_action "已取消 ComfyUI 克隆"; return 1; }
    git_net clone "${COMFY_REPO_PROXY}" "${COMFY_DIR}" || { die_action "ComfyUI 克隆失败"; return 1; }
  fi
}

torch_report() {
  env_ok || return 1
  HOME="${ROOT_HOME}" run_with_timeout 30 "${ENV_PY}" -c \
    'import torch, torchvision; print(torch.__version__); print(torch.version.cuda or ""); print(torch.cuda.is_available())' 2>/dev/null || true
}

parse_torch_report() {
  ver=""; cuda=""; avail=""
  { IFS= read -r ver; IFS= read -r cuda; IFS= read -r avail; } <<< "$1" || true
}

_pip_install_cpu() {
  pip_install "$@" torch torchvision --index-url "${CPU_INDEX}" && return 0
  warn "官方 CPU 索引失败"
  ask_yesno "改用南京大学 CPU 镜像重试？" y || return 1
  pip_install "$@" torch torchvision --index-url "${CPU_INDEX_FALLBACK}"
}

_torch_verify_post() {   # _torch_verify_post <preinstall_no_driver> <verb>
  local pre="$1" verb="$2" out
  out="$(torch_report || true)"
  [[ -n "${out}" ]] || { die_action "PyTorch ${verb}后 import 失败"; return 1; }
  parse_torch_report "${out}"
  (( CPU_MODE )) && { log "PyTorch ${ver}（CPU）可用"; return 0; }
  if (( pre )); then
    [[ "$(cuda_major "${cuda}")" == "13" ]] || { die_action "预装的 PyTorch ${ver} / CUDA ${cuda:-无} 不是 CUDA 13 版本"; return 1; }
    warn "已预装 PyTorch ${ver}（CUDA ${cuda}）；待安装驱动并重启后运行菜单 9 验证 cuda.is_available"
    return 0
  fi
  [[ "$(cuda_major "${cuda}")" == "13" && "${avail}" == "True" ]] \
    || { die_action "PyTorch ${ver} / CUDA ${cuda:-无} / cuda.is_available=${avail}，与驱动不匹配"; return 1; }
  log "PyTorch ${ver}（CUDA ${cuda}）可用"
}

torch_install() {
  local allow_upgrade="${1:-0}" ver cuda avail out preinstall_no_driver=0 mode_choice
  env_ok || { die_action "Python 环境未就绪，请先在菜单 4 创建或切换已有 Python 环境"; return 1; }
  if (( CPU_MODE == 0 )) && ! gpu_driver_ready; then
    if gpu_hardware_present; then
      warn "检测到 NVIDIA GPU，但当前驱动未就绪（nvidia-smi 不可用）"
      printf '\n  1) 预装 CUDA 13 版 PyTorch（装完驱动并重启后再验证可用性）\n  2) 安装 CPU 版 PyTorch（仅测试用途）\n  3) 取消（先去菜单 3 安装驱动）\n\n'
      mode_choice="$(ask_input_def "选择处理方式" v_choice_three "3")" || return 1
      case "${mode_choice}" in
        1) preinstall_no_driver=1 ;;
        2) CPU_MODE=1 ;;
        3) die_action "已取消，请先完成菜单 3 的驱动安装"; return 1 ;;
      esac
    else
      ask_yesno "未检测到可用 GPU，安装 CPU 版 PyTorch？" n && CPU_MODE=1 || { die_action "已取消"; return 1; }
    fi
  fi
  out="$(torch_report || true)"
  if [[ -n "${out}" ]]; then
    parse_torch_report "${out}"
    if (( CPU_MODE )) && [[ "${ver}" == *"+cpu"* || -z "${cuda}" ]]; then
      if (( allow_upgrade )) && ask_yesno "当前已装 CPU 版 PyTorch ${ver}，是否升级到最新稳定版？" n; then
        _pip_install_cpu -U || { die_action "PyTorch 升级失败"; return 1; }
        _torch_verify_post "${preinstall_no_driver}" "升级"
        return $?
      fi
      log "已安装 CPU 版 PyTorch ${ver}（已满足）"; return 0
    elif (( ! CPU_MODE )) && [[ "$(cuda_major "${cuda}")" == "13" ]] && { (( preinstall_no_driver )) || [[ "${avail}" == "True" ]]; }; then
      if (( allow_upgrade )) && ask_yesno "当前已装 CUDA 13 PyTorch ${ver}，是否升级到最新稳定版（pip install -U）？" n; then
        pip_install_fallback "PyTorch 升级" -U torch torchvision || { die_action "PyTorch 升级失败（检查 pip 镜像与网络）"; return 1; }
        _torch_verify_post "${preinstall_no_driver}" "升级"
        return $?
      fi
      log "已安装 CUDA 13 PyTorch ${ver}（已满足）"; return 0
    fi
    warn "现有 PyTorch 与目标模式不匹配：${ver} / CUDA ${cuda:-无} / avail=${avail:-未知}"
    ask_yesno "卸载旧版并重新安装 PyTorch？" y || { die_action "保留不匹配的 PyTorch（${ver}），已中止当前步骤"; return 1; }
    log "卸载旧 torch / torchvision 后重装"
    env_py -m pip uninstall -y torch torchvision >/dev/null 2>&1 || true
  fi
  if (( CPU_MODE )); then
    log "安装 CPU 版 torch / torchvision（官方 CPU 索引）"
    _pip_install_cpu || { die_action "PyTorch 安装失败"; return 1; }
  else
    log "安装 CUDA 13 版 torch / torchvision（阿里 PyPI，预计下载约 3GB）"
    ask_yesno "确认安装 PyTorch？" y || { die_action "已取消"; return 1; }
    pip_install_fallback "PyTorch" torch torchvision || { die_action "PyTorch 安装失败（检查 pip 镜像与网络）"; return 1; }
  fi
  _torch_verify_post "${preinstall_no_driver}" "安装"
}

requirements_install() {
  env_ok || { die_action "Python 环境未就绪，请先在菜单 4 创建或切换已有 Python 环境"; return 1; }
  comfy_present || { die_action "未在 ${COMFY_DIR} 检测到 ComfyUI（缺少 main.py），请先克隆或切换目录"; return 1; }
  [[ -f "${COMFY_DIR}/requirements.txt" ]] || { die_action "缺少依赖清单：${COMFY_DIR}/requirements.txt"; return 1; }
  log "安装 ComfyUI requirements"
  pip_install_fallback "ComfyUI requirements" -r "${COMFY_DIR}/requirements.txt" || { die_action "ComfyUI requirements 安装失败"; return 1; }
  if [[ -f "${COMFY_DIR}/manager_requirements.txt" ]]; then
    log "安装 Manager requirements"
    pip_install_fallback "Manager requirements" -r "${COMFY_DIR}/manager_requirements.txt" || { die_action "Manager requirements 安装失败"; return 1; }
    manager_installed || warn "已执行 manager_requirements.txt，但仍未检测到 comfyui_manager 包"
  else
    warn "未找到 manager_requirements.txt，跳过内置 Manager 依赖"
  fi
}

smoke_test() {
  local -a args=(main.py --quick-test-for-ci)
  comfy_present && env_ok || { die_action "ComfyUI 或 Python 环境未就绪"; return 1; }
  manager_installed && args+=(--enable-manager) || warn "未检测到 comfyui_manager，冒烟测试不带 --enable-manager"
  (( CPU_MODE )) && args+=(--cpu)
  if service_active || [[ -n "$(comfy_running_pids)" ]]; then
    log "ComfyUI 已在运行，跳过前台冒烟测试（终检会验证 HTTP）"; return 0
  fi
  log "冒烟测试：ComfyUI 启动检查"
  ( cd "${COMFY_DIR}" && HOME="${ROOT_HOME}" run_with_timeout 180 "${ENV_PY}" "${args[@]}" ) \
    || { die_action "ComfyUI 冒烟测试失败（查看上方报错）"; return 1; }
  log "冒烟测试通过"
}

# ============ 访问方式 / 防火墙 ============
ensure_fw_8188() {
  if ! fw_installed; then
    systemd_present || { warn "容器环境（非 systemd）未安装 UFW：${PORT} 的可达性由平台端口映射与云安全组决定"; return 0; }
    warn "UFW 未安装：${PORT} 的可达性目前由云安全组决定（如需本机防火墙建议配合 00-tui.sh）"
    if ask_yesno "现在安装 UFW 并预放行 ${PORT}/tcp（不自动启用 UFW，避免影响 SSH）？" n; then
      apt_update_index || return 1
      apt_run install -y ufw || { die_action "安装 ufw 失败"; return 1; }
      apt_clean_archives
      ufw allow "${PORT}/tcp" && log "已安装 ufw 并预放行 ${PORT}/tcp（当前仍为 inactive，请用 00-tui.sh 放行 SSH 后再启用）" \
        || warn "已安装 ufw，但预写入 ${PORT}/tcp 规则失败"
    fi
    return 0
  fi
  fw_active || { warn "UFW 未启用：${PORT} 的可达性完全由云安全组决定（建议先跑 00-tui.sh 做安全基线）"; return 0; }
  fw_has_port && { log "UFW 已放行 ${PORT}/tcp（已满足）"; return 0; }
  if ask_yesno "UFW 放行 ${PORT}/tcp？来源不限制，建议在云安全组限制为你自己的 IP" y; then
    ufw allow "${PORT}/tcp" || { die_action "ufw allow ${PORT}/tcp 失败"; return 1; }
    log "已放行 ${PORT}/tcp"
  else
    warn "未放行 ${PORT}：UFW active 时公网将无法访问"
  fi
}

# ============ 开机自启 ============
systemd_quote_arg() {
  local s="$1"
  [[ "${s}" =~ ^[A-Za-z0-9_./:=+@-]+$ ]] && { printf '%s' "${s}"; return 0; }
  s="${s//\\/\\\\}"; s="${s//\"/\\\"}"
  printf '"%s"' "${s}"
}

shell_quote_arg() {
  local s="$1"
  [[ "${s}" =~ ^[A-Za-z0-9_./:=+@-]+$ ]] && printf '%s' "${s}" || printf '%q' "${s}"
}

_format_args() {
  local fn="$1" out="" arg first=1; shift
  for arg in "$@"; do
    (( first )) && { out="$("${fn}" "${arg}")"; first=0; } || out+=" $("${fn}" "${arg}")"
  done
  printf '%s' "${out}"
}
format_systemd_cmd() { _format_args systemd_quote_arg "$@"; }
format_shell_args()  { _format_args shell_quote_arg "$@"; }

extract_existing_extra_args() {
  local idx=1 n tok
  COMFY_EXTRA_ARGS=()
  _load_config_words || return 0
  n="${#CMD_WORDS[@]}"
  while (( idx < n )); do
    tok="${CMD_WORDS[$idx]}"
    case "${tok}" in
      main.py|*/main.py|--enable-manager|--cpu|--listen=*|--port=*) ;;
      --listen|--port) (( idx + 1 < n )) && [[ "${CMD_WORDS[$((idx+1))]}" != -* ]] && idx=$((idx+1)) ;;
      *) COMFY_EXTRA_ARGS+=("${tok}") ;;
    esac
    idx=$((idx+1))
  done
}

build_comfy_args() {
  extract_existing_extra_args
  COMFY_ARGS=(main.py)
  manager_installed && COMFY_ARGS+=(--enable-manager) || warn "未检测到 comfyui_manager，自启参数暂不带 --enable-manager"
  if [[ "${ACCESS_MODE}" == "listen" ]]; then COMFY_ARGS+=(--listen 0.0.0.0 --port "${PORT}")
  elif (( PORT != 8188 )); then COMFY_ARGS+=(--port "${PORT}"); fi
  (( CPU_MODE )) && COMFY_ARGS+=(--cpu)
  (( ${#COMFY_EXTRA_ARGS[@]} > 0 )) && COMFY_ARGS+=("${COMFY_EXTRA_ARGS[@]}")
  return 0
}

sync_runtime_mode() {
  if ! gpu_hardware_present; then CPU_MODE=1
  elif (( CPU_MODE_DECIDED == 0 )) && config_has_cpu; then CPU_MODE=1; fi
}

ensure_comfy_args() {
  [[ -n "${ACCESS_MODE}" ]] || ACCESS_MODE="$(current_access_mode)"
  sync_runtime_mode
  build_comfy_args
}

write_systemd_unit() {
  local tmp_unit="${TMPD}/comfyui.service.new" exec_cmd workdir_q env_path_q
  AUTOSTART_CHANGED=0
  systemd_present || { die_action "当前 PID 1 不是 systemd，不能写 systemd 服务"; return 1; }
  env_ok && comfy_present || { die_action "Python 环境或 ComfyUI（main.py）未就绪，不能写自启配置"; return 1; }
  ensure_comfy_args
  exec_cmd="$(format_systemd_cmd "${ENV_PY}" "${COMFY_ARGS[@]}")"
  workdir_q="$(systemd_quote_arg "${COMFY_DIR}")"
  env_path_q="$(systemd_quote_arg "PATH=${ENV_BIN}:/usr/local/cuda/bin:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin")"
  cat > "${tmp_unit}" <<EOF
[Unit]
Description=ComfyUI Service
After=network-online.target
Wants=network-online.target

[Service]
Type=simple
User=root
WorkingDirectory=${workdir_q}
ExecStart=${exec_cmd}
Restart=always
RestartSec=10
Environment=${env_path_q}
Environment=PYTHONUNBUFFERED=1

[Install]
WantedBy=multi-user.target
EOF
  if [[ -f "${UNIT_FILE}" ]] && cmp -s "${tmp_unit}" "${UNIT_FILE}"; then
    rm -f -- "${tmp_unit}"
    service_enabled || systemctl enable "${SERVICE_NAME}" || { die_action "systemctl enable ${SERVICE_NAME} 失败"; return 1; }
    service_active  && { log "systemd 服务配置未变化且已在运行（已满足）"; return 0; }
    systemctl start "${SERVICE_NAME}" || { die_action "systemctl start ${SERVICE_NAME} 失败"; return 1; }
    return 0
  fi
  backup_file "${UNIT_FILE}" >/dev/null || { rm -f -- "${tmp_unit}"; die_action "备份 ${UNIT_FILE} 失败"; return 1; }
  mv -f -- "${tmp_unit}" "${UNIT_FILE}" || { die_action "写入 ${UNIT_FILE} 失败"; return 1; }
  AUTOSTART_CHANGED=1
  systemctl daemon-reload               || { die_action "systemctl daemon-reload 失败"; return 1; }
  systemctl enable "${SERVICE_NAME}"    || { die_action "systemctl enable ${SERVICE_NAME} 失败"; return 1; }
  systemctl restart "${SERVICE_NAME}"   || { die_action "systemctl restart ${SERVICE_NAME} 失败"; return 1; }
}

write_startd_script() {
  local tmp_script="${TMPD}/comfyui.sh.new" args_str
  AUTOSTART_CHANGED=0
  startd_exists || { die_action "未检测到 ${STARTD_DIR}，不能写容器自启脚本"; return 1; }
  env_ok && comfy_present || { die_action "Python 环境或 ComfyUI（main.py）未就绪，不能写自启配置"; return 1; }
  ensure_comfy_args
  args_str="$(format_shell_args "${COMFY_ARGS[@]}")"
  cat > "${tmp_script}" <<EOF
#!/bin/bash
export PATH="${ENV_BIN}:/usr/local/cuda/bin:\$PATH"
cd "${COMFY_DIR}" || exit 1
exec "${ENV_PY}" ${args_str}
EOF
  if [[ -f "${STARTD_FILE}" && -x "${STARTD_FILE}" ]] && cmp -s "${tmp_script}" "${STARTD_FILE}"; then
    rm -f -- "${tmp_script}"; log "${STARTD_FILE} 配置未变化（已满足）"; return 0
  fi
  backup_file "${STARTD_FILE}" >/dev/null || { rm -f -- "${tmp_script}"; die_action "备份 ${STARTD_FILE} 失败"; return 1; }
  mv -f -- "${tmp_script}" "${STARTD_FILE}" || { die_action "写入 ${STARTD_FILE} 失败"; return 1; }
  chmod +x "${STARTD_FILE}" || { die_action "chmod +x ${STARTD_FILE} 失败"; return 1; }
  AUTOSTART_CHANGED=1
  log "已写入 ${STARTD_FILE}；容器平台重启实例后生效"
}

comfy_running_pids() {
  local p cwd comfy_real exe_base arg matched
  local -a argv=()
  comfy_real="$(readlink -f "${COMFY_DIR}" 2>/dev/null || printf '%s' "${COMFY_DIR}")"
  for p in /proc/[0-9]*; do
    [[ "${p##*/}" != "$$" && -r "${p}/cmdline" ]] || continue
    argv=()
    mapfile -d '' -t argv 2>/dev/null < "${p}/cmdline" || continue
    (( ${#argv[@]} >= 2 )) || continue
    exe_base="${argv[0]##*/}"
    [[ "${exe_base}" == "python" || "${exe_base}" == "python3" || "${exe_base}" =~ ^python3\.[0-9]+$ ]] || continue
    cwd="$(readlink -f "${p}/cwd" 2>/dev/null || true)"
    matched=0
    for arg in "${argv[@]:1}"; do
      if [[ "${arg}" == "${COMFY_DIR}/main.py" || "${arg}" == "${comfy_real}/main.py" ]] \
         || { [[ "${arg}" == "main.py" || "${arg}" == "./main.py" ]] && [[ "${cwd}" == "${COMFY_DIR}" || "${cwd}" == "${comfy_real}" ]]; }; then
        matched=1; break
      fi
    done
    (( matched )) && printf '%s\n' "${p##*/}"
  done
}

startd_stop() {
  local -a pids=()
  local i alive p
  mapfile -t pids < <(comfy_running_pids)
  (( ${#pids[@]} > 0 )) || return 0
  kill "${pids[@]}" 2>/dev/null || true
  for (( i = 0; i < 10; i++ )); do
    alive=0
    for p in "${pids[@]}"; do kill -0 "${p}" 2>/dev/null && { alive=1; break; }; done
    (( alive == 0 )) && return 0
    sleep 1
  done
  kill -9 "${pids[@]}" 2>/dev/null || true
}

startd_launch_bg() {
  local logf="${STARTD_LOG_FILE}" bg_pid
  local -a pids=()
  startd_configured || { die_action "${STARTD_FILE} 尚未配置或缺少可执行权限"; return 1; }
  mapfile -t pids < <(comfy_running_pids)
  (( ${#pids[@]} > 0 )) && { log "ComfyUI 已在运行（PID ${pids[*]}），跳过重复拉起"; return 0; }
  ! port_listening || { die_action "端口 ${PORT} 已被其他进程占用，无法拉起 ComfyUI（请检查 ss -tlnp | grep :${PORT}）"; return 1; }
  mkdir -p "${STARTD_LOG_DIR}" 2>/dev/null || logf="/tmp/comfyui-startd.log"
  nohup "${STARTD_FILE}" </dev/null >>"${logf}" 2>&1 &
  bg_pid=$!
  sleep 1
  kill -0 "${bg_pid}" 2>/dev/null || { die_action "后台启动 ComfyUI 失败；查看日志：${logf}"; return 1; }
  log "已在后台启动 ComfyUI（PID ${bg_pid}，日志：${logf}）"
}

autostart_write() {
  [[ -n "${ACCESS_MODE}" ]] || ACCESS_MODE="$(current_access_mode)"
  if (( CPU_MODE == 0 )) && gpu_hardware_present && ! gpu_driver_ready; then
    if ask_yesno "GPU 驱动未就绪，按 CPU 模式写入启动参数？" n; then
      CPU_MODE=1; CPU_MODE_DECIDED=1
    else
      warn "将写入 GPU 启动参数；服务可能无法启动"
    fi
  fi
  if systemd_present; then write_systemd_unit
  elif startd_exists; then write_startd_script
  else warn "未检测到 systemd 或 /start.d；跳过开机自启配置"; fi
}

autostart_remove() {
  ask_yesno "删除 ComfyUI 开机自启配置？" n || { log "已取消"; return 0; }
  if unit_exists; then
    backup_file "${UNIT_FILE}" >/dev/null || { die_action "备份 ${UNIT_FILE} 失败"; return 1; }
    systemctl disable --now "${SERVICE_NAME}" >/dev/null 2>&1 || true
    rm -f "${UNIT_FILE}" || { die_action "删除 ${UNIT_FILE} 失败"; return 1; }
    systemctl daemon-reload >/dev/null 2>&1 || true
    log "已删除 systemd 服务"
  fi
  if startd_exists && [[ -f "${STARTD_FILE}" ]]; then
    backup_file "${STARTD_FILE}" >/dev/null || { die_action "备份 ${STARTD_FILE} 失败"; return 1; }
    rm -f "${STARTD_FILE}" || { die_action "删除 ${STARTD_FILE} 失败"; return 1; }
    log "已删除 /start.d 自启脚本"
  fi
}

wait_http_report() {
  local ok_msg="${1:-服务已在 127.0.0.1:${PORT} 响应}" warn_msg="${2:-服务 60 秒内未响应；查看 ${STARTD_LOG_FILE}}"
  wait_http_up && log "${ok_msg}" || warn "${warn_msg}"
}

service_restart() {
  if unit_exists && systemd_present; then
    systemctl restart "${SERVICE_NAME}" || { die_action "重启 ${SERVICE_NAME} 失败；查看 journalctl -u ${SERVICE_NAME}"; return 1; }
    log "服务已重启"; return 0
  fi
  if startd_configured; then
    startd_stop; startd_launch_bg || return 1
    wait_http_report
    return 0
  fi
  warn "服务尚未配置"
}

service_action() {
  local action
  action="$(ask_input_def "动作" v_action "status")" || return 1
  if unit_exists && systemd_present; then
    if [[ "${action}" == "status" ]]; then
      systemctl status "${SERVICE_NAME}" --no-pager || true
    else
      systemctl "${action}" "${SERVICE_NAME}" || { die_action "systemctl ${action} ${SERVICE_NAME} 失败"; return 1; }
    fi
    return 0
  fi
  startd_configured || { warn "服务尚未配置"; return 0; }
  case "${action}" in
    start)   startd_launch_bg || return 1; wait_http_report ;;
    stop)    startd_stop; log "已停止 ComfyUI 后台进程" ;;
    restart) service_restart || return 1 ;;
    status)
      local -a pids=()
      mapfile -t pids < <(comfy_running_pids)
      (( ${#pids[@]} > 0 )) && log "运行中 PID：${pids[*]}" || warn "当前未检测到运行中的 ComfyUI 进程"
      [[ -f "${STARTD_LOG_FILE}" ]] && tail -n 20 "${STARTD_LOG_FILE}" 2>&1 || true
      ;;
  esac
}

comfy_http_ok() {
  local body
  body="$(curl -fsS --max-time 4 "http://127.0.0.1:${PORT}/system_stats" 2>/dev/null || true)"
  [[ "${body}" == *'"system"'* && "${body}" == *'"devices"'* ]]
}

wait_http_up() {
  local i
  for (( i = 0; i < 60; i++ )); do
    port_listening && comfy_http_ok && return 0
    sleep 1
  done
  return 1
}

show_access_info() {
  local mode ip
  mode="$(current_access_mode)"; ip="$(public_ip || true)"
  printf '\n'
  ui_sep
  printf '%s访问指引%s\n  访问方式：%s\n' "${C_B}" "${C_0}" "${mode}"
  if [[ "${mode}" == "listen" ]]; then
    printf '  公网地址：%shttp://%s:%s%s\n  备用隧道：ssh -N -L %s:127.0.0.1:%s root@%s\n' \
      "${C_G}" "${ip:-<公网IP>}" "${PORT}" "${C_0}" "${PORT}" "${PORT}" "${ip:-<公网IP>}"
  else
    printf '  本地隧道：%sssh -N -L %s:127.0.0.1:%s root@%s%s\n  本地打开：http://127.0.0.1:%s\n' \
      "${C_G}" "${PORT}" "${PORT}" "${ip:-<公网IP>}" "${C_0}" "${PORT}"
  fi
  cat <<EOF

  ${C_D}注意事项：${C_0}
    - 上方 IP 为本机出口 IP；若使用独立 EIP，请以云控制台为准。
    - 云安全组需放行 ${PORT}/tcp，来源建议限制为你自己的 IP/32。
    - Manager 插件安装受限于安全策略，listen 模式下可到菜单 7 切换隧道模式或调整 Manager 安全等级。
EOF
  ui_sep
}

# ============ 终检 ============
V_OK=0
V_WARN=0
V_FAIL=0
check_ok()   { printf '%s✓%s %s\n' "${C_G}" "${C_0}" "$*"; V_OK=$((V_OK+1)); }
check_warn() { printf '%s!%s %s\n' "${C_Y}" "${C_0}" "$*"; V_WARN=$((V_WARN+1)); }
check_fail() { printf '%s✗%s %s\n' "${C_R}" "${C_0}" "$*"; V_FAIL=$((V_FAIL+1)); }

verify_all() {
  local out ver cuda avail cv major g_info g_name g_drv listening=0
  sync_runtime_mode
  V_OK=0; V_WARN=0; V_FAIL=0
  printf '\n%sComfyUI 终检%s\n' "${C_B}" "${C_0}"
  ui_sep

  if (( CPU_MODE )); then
    check_warn "CPU 测试模式（无 GPU 或已显式选择）"
  else
    if gpu_driver_ready; then
      g_info="$(gpu_name_and_driver)"
      g_name="${g_info%%|*}"
      g_drv="${g_info#*|}"
      cv="$(gpu_cuda_version)"; major="$(cuda_major "${cv}")"
      if [[ "${major}" =~ ^[0-9]+$ ]] && (( 10#${major} >= 13 )); then
        check_ok "GPU ${g_name}；驱动 ${g_drv}；CUDA ${cv}"
      else
        check_fail "GPU CUDA ${cv:-未知} < 13.0（驱动 <580）"
      fi
    else
      check_fail "nvidia-smi 不可用"
    fi
  fi

  if conda_ok; then check_ok "Conda：$("${CONDA_BIN}" --version 2>/dev/null || true)"
  else check_fail "Miniforge/conda 未安装"; fi

  env_ok && check_ok "Python 环境：$(env_python_version) (${ENV_PY})" || check_fail "Python 环境未就绪 (${ENV_PY})"
  comfy_present && check_ok "ComfyUI：$(comfy_summary)" || check_fail "ComfyUI 未安装 (${COMFY_DIR})"

  if env_ok; then
    local mgr_ver
    out="$(torch_report || true)"
    if [[ -n "${out}" ]]; then
      parse_torch_report "${out}"
      if (( CPU_MODE )); then check_ok "PyTorch ${ver}（CPU）"
      elif [[ "$(cuda_major "${cuda}")" == "13" && "${avail}" == "True" ]]; then check_ok "PyTorch ${ver}；CUDA ${cuda}；cuda.is_available=True"
      else check_fail "PyTorch ${ver:-未知}；CUDA ${cuda:-无}；cuda.is_available=${avail:-未知}"; fi
    else
      check_fail "PyTorch import 失败"
    fi
    mgr_ver="$(pip_version comfyui_manager)"
    [[ -n "${mgr_ver}" ]] && check_ok "ComfyUI-Manager：${mgr_ver}" || check_warn "comfyui_manager 未安装（重跑菜单 5 的依赖安装）"
  fi

  if unit_exists && systemd_present; then
    service_active  && check_ok "systemd 服务 active"      || check_fail "systemd 服务未运行"
    service_enabled && check_ok "systemd 开机自启 enabled" || check_warn "systemd 开机自启未启用"
  elif startd_configured; then
    check_ok "/start.d 自启脚本已配置"
  elif startd_exists && [[ -f "${STARTD_FILE}" ]]; then
    check_fail "${STARTD_FILE} 存在但缺少可执行权限（chmod +x）"
  elif ! systemd_present && ! startd_exists; then
    check_warn "当前容器无 systemd 且无 /start.d，无法配置系统级开机自启"
  else
    check_fail "未配置开机自启"
  fi

  port_listening && { listening=1; check_ok "端口 ${PORT} 正在监听"; } || check_fail "端口 ${PORT} 未监听"
  if comfy_http_ok; then check_ok "ComfyUI HTTP 127.0.0.1:${PORT}/system_stats 响应正常"
  elif (( listening )); then check_fail "端口 ${PORT} 虽在监听，但 /system_stats 非 ComfyUI 响应（疑似端口冲突或正在初始化）"
  else check_fail "HTTP 127.0.0.1:${PORT} 不可访问"; fi

  if [[ "$(current_access_mode)" == "listen" ]]; then
    if ! fw_installed; then
      systemd_present && check_warn "UFW 未安装；放行 ${PORT} 只能靠云安全组" \
        || check_warn "容器环境未安装 UFW；放行 ${PORT} 由平台映射/云安全组控制"
    elif ! fw_active; then
      check_warn "UFW 未启用；放行 ${PORT} 只能靠云安全组"
    elif fw_has_port; then
      check_ok "UFW 已放行 ${PORT}/tcp"
    else
      check_fail "UFW active 但未放行 ${PORT}/tcp"
    fi
  fi

  ui_sep
  printf '结果：%s%d 绿%s / %s%d 黄%s / %s%d 红%s\n' "${C_G}" "${V_OK}" "${C_0}" "${C_Y}" "${V_WARN}" "${C_0}" "${C_R}" "${V_FAIL}" "${C_0}"
  show_access_info
  (( V_FAIL == 0 ))
}

# ============ 标准部署 ============
step_banner() { printf '\n%s== 步骤 %s：%s ==%s\n' "${C_B}" "$1" "$2" "${C_0}"; }

preflight_deploy() {
  local gb item
  log "环境：$(distro_pretty)；$(uname -m)"
  cat <<EOF

${C_Y}部署前安全提醒${C_0}
  - 默认以 --listen 0.0.0.0:${PORT} 对外监听，ComfyUI 本身无登录鉴权。
  - 请确认已在云平台创建 Snapshot，避免操作失误无法回滚。
  - 如需公网直连，请提前在云安全组放行 ${PORT}/tcp（建议限制来源 IP）。

EOF
  ask_yesno "已创建 Snapshot 并知晓公网暴露风险，继续部署？" n || { die_action "已取消部署"; return 1; }

  gb="$(disk_avail_gb)"
  if [[ -z "${gb}" ]]; then warn "无法读取磁盘剩余空间"
  elif (( gb < 10 )); then die_action "磁盘可用 ${gb}GB，低于 10GB 安全线，已中止"; return 1
  elif (( gb < 30 )); then
    warn "磁盘可用 ${gb}GB，低于建议的 30GB；模型下载前请扩容"
    ask_yesno "仍然继续？" n || { die_action "已取消"; return 1; }
  else log "磁盘可用 ${gb}GB"; fi

  command -v curl >/dev/null 2>&1 || { warn "curl 未安装，跳过镜像预检（菜单 2 会安装基础包）"; return 0; }
  for item in \
    "清华 Miniforge|${MINIFORGE_URL}|Miniforge" \
    "清华 conda-forge|${CONDA_MIRROR}/conda-forge/linux-64/repodata.json|conda" \
    "阿里 PyPI|${PIP_MIRROR}|pip"; do
    local label="${item%%|*}" rest="${item#*|}"
    mirror_check "${label}" "${rest%%|*}" || { ask_yesno "${rest##*|} 镜像不可达，仍继续？" n || return 1; }
  done
}

deploy_cleanup_caches() {
  apt_clean_archives
  { env_ok && env_py -m pip cache purge >/dev/null 2>&1; } || rm -rf -- "${ROOT_HOME}/.cache/pip"
  conda_ok && HOME="${ROOT_HOME}" "${CONDA_BIN}" clean -t -p -y >/dev/null 2>&1 || true
  log "已清理流程下载缓存（apt / pip / conda 临时包）"
}

do_standard_deploy() {
  local rc=0
  step_banner 1 "预检：发行版、快照、磁盘、镜像"
  preflight_deploy || { warn "标准部署已中止"; return 1; }

  step_banner 2 "系统换源与基础工具"
  if ask_yesno "安装必要基础组件前，是否先更换系统 apt 软件源（LinuxMirrors，国内服务器推荐）？" n; then
    mirror_change_action || rc=$?
    if (( rc == 1 )); then
      ask_yesno "换源脚本未成功完成，是否仍继续安装基础包？" n || { warn "标准部署已中止"; return 1; }
    elif (( rc == 2 )); then
      ask_yesno "未自动执行换源，是否继续安装基础包？" y || { warn "标准部署已中止"; return 1; }
    fi
    rc=0
  fi
  install_base_packages || { warn "标准部署已中止"; return 1; }

  step_banner 3 "GPU 与驱动"
  detect_or_install_driver || rc=$?
  (( rc == 2 )) && { warn "驱动已安装：请执行 reboot，重启后重新运行本脚本继续"; return 0; }
  (( rc == 0 )) || { warn "GPU/驱动步骤失败，标准部署已中止"; return 1; }
  (( CPU_MODE )) && log "CPU 测试模式（不安装 CUDA 版 PyTorch）"

  step_banner 4 "Miniforge 与 conda 镜像"; miniforge_install || { warn "标准部署已中止"; return 1; }
  step_banner 5 "Python 3.13 环境";       env_create "3.13"   || { warn "标准部署已中止"; return 1; }
  step_banner 6 "ComfyUI 代码";           comfy_clone_or_pull || { warn "标准部署已中止"; return 1; }
  step_banner 7 "pip 镜像、PyTorch 与依赖"
  pip_config_write || { warn "标准部署已中止"; return 1; }
  torch_install 0  || { warn "标准部署已中止"; return 1; }
  requirements_install || { warn "标准部署已中止"; return 1; }
  step_banner 8 "冒烟测试"; smoke_test || { warn "标准部署已中止"; return 1; }

  step_banner 9 "访问方式：默认 listen 0.0.0.0:${PORT}"
  if [[ -n "$(config_file)" && "$(current_access_mode)" == "tunnel" ]]; then
    ask_yesno "检测到现有自启配置为隧道模式（仅监听回环），是否保留隧道模式？（选 n 则改为公网 listen）" y \
      && ACCESS_MODE="tunnel" || ACCESS_MODE="listen"
  else
    ACCESS_MODE="listen"
  fi
  [[ "${ACCESS_MODE}" == "listen" ]] && { ensure_fw_8188 || warn "UFW 放行失败；公网访问可能不可用"; } \
    || log "保留当前隧道模式（仅监听回环 ${PORT}）"

  step_banner 10 "开机自启"
  autostart_write || { warn "自启配置失败"; return 1; }
  if unit_exists && systemd_present; then
    wait_http_report "服务已在 127.0.0.1:${PORT} 响应" "服务 60 秒内未响应；查看 journalctl -u ${SERVICE_NAME} -n 100"
  elif startd_configured; then
    if (( AUTOSTART_CHANGED )) && [[ -n "$(comfy_running_pids)" ]]; then
      service_restart && log "服务已在 127.0.0.1:${PORT} 重启响应（重启容器后由 ${STARTD_FILE} 自动拉起）" \
        || warn "当前会话重启未成功；请检查日志或重启实例后由 ${STARTD_FILE} 自动拉起"
    elif startd_launch_bg; then
      wait_http_report "服务已在 127.0.0.1:${PORT} 响应（重启容器后由 ${STARTD_FILE} 自动拉起）" "服务 60 秒内未响应；查看 ${STARTD_LOG_FILE}"
    else
      warn "当前会话后台启动未成功；请检查日志或重启实例后由 ${STARTD_FILE} 自动拉起"
    fi
  fi

  step_banner 11 "终检"
  verify_all || warn "终检存在红项；按上方提示修复后可重跑终检"
  ask_yesno "清理部署下载缓存（apt / pip / conda 安装包缓存，可释放约 3-5GB）？" n && deploy_cleanup_caches
  printf '\n%sComfyUI 标准部署完成%s\n' "${C_B}" "${C_0}"
}

# ============ 菜单公共辅助 ============
_menu_hdr() { scr_clear; ui_rule; printf '%s %s%s\n' "${C_B}" "$1" "${C_0}"; ui_sep; }
_menu_ask() { ui_quit; ui_sep; ask_menu "选择" "$1"; }
run_act()   { act "$@" || true; scr_pause; }

# ============ 菜单：检查 ============
status_menu() {
  local v_torch v_tv v_mgr
  _menu_hdr "ComfyUI 环境检查"
  printf '系统：%s\n' "$(distro_pretty)"
  printf '\n[GPU]\n'
  if command -v nvidia-smi >/dev/null 2>&1; then
    printf '驱动包：%s\n' "$(driver_flavor_label)"
    nvidia-smi 2>&1 || true
  else
    printf 'nvidia-smi 未安装\n'
  fi
  printf '\n[CUDA Toolkit]\n'
  if command -v nvcc >/dev/null 2>&1; then nvcc --version 2>&1 || true; else printf 'nvcc 未安装\n'; fi
  printf '\n[磁盘 / 内存]\n'
  df -h "$(disk_target_dir)" 2>&1 || true
  free -h 2>&1 || true
  printf '\n[Miniforge / Python]\n'
  if conda_ok; then "${CONDA_BIN}" --version 2>&1 || true; else printf 'Miniforge/conda 未安装\n'; fi
  printf '当前 Python：%s (%s)\n' "${ENV_PY}" "$(env_python_version)"
  conda_ok && HOME="${ROOT_HOME}" "${CONDA_BIN}" env list 2>&1 || true
  printf '\n[ComfyUI]\n'
  printf '目标目录：%s\n' "${COMFY_DIR}"
  if comfy_git_ok; then
    git -C "${COMFY_DIR}" log -1 --oneline 2>&1 || true
    printf '分支：%s\n' "$(git -C "${COMFY_DIR}" branch --show-current 2>/dev/null || true)"
  elif comfy_present; then
    printf '已存在（非 Git 目录，包含 main.py）\n'
  else
    printf '未安装\n'
  fi
  printf '\n[PyTorch]\n'
  IFS='|' read -r v_torch v_tv v_mgr <<< "$(pip_versions torch torchvision comfyui_manager)"
  printf 'torch：%s\ntorchvision：%s\ncomfyui_manager：%s\n' "${v_torch}" "${v_tv}" "${v_mgr}"
  printf '\n[服务 / 端口 / 防火墙]\n'
  if unit_exists && systemd_present; then systemctl status "${SERVICE_NAME}" --no-pager 2>&1 || true
  elif startd_configured; then printf '/start.d 自启脚本已配置\n'
  else printf '服务未配置\n'; fi
  if command -v ss >/dev/null 2>&1; then
    ss -tlnp 2>&1 | grep -E ":${PORT}\b|State" || true
  elif port_listening; then
    printf '端口 %s 正在监听（/proc/net/tcp）\n' "${PORT}"
  else
    printf 'ss 未安装且未检测到端口 %s 监听\n' "${PORT}"
  fi
  if fw_installed; then ufw status 2>&1 || true; else printf 'UFW 未安装\n'; fi
  printf '\n[镜像连通性]\n'
  mirror_check "清华 Miniforge" "${MINIFORGE_URL}" || true
  mirror_check "清华 conda-forge" "${CONDA_MIRROR}/conda-forge/linux-64/repodata.json" || true
  mirror_check "阿里 PyPI" "${PIP_MIRROR}" || true
  ui_sep
  page_wait "按回车返回主菜单…"
}

# ============ 菜单：基础包与镜像 ============
# 返回：0 已执行成功；1 执行失败；2 用户未执行（仅展示说明）
mirror_change_action() {
  printf '\n'
  ui_sep
  printf '%s第三方系统换源说明（LinuxMirrors）%s\n' "${C_B}" "${C_0}"
  mirror_instructions
  ui_sep
  printf '\n'
  if ask_yesno "已阅读以上免责声明并自愿承担风险，是否立即执行换源命令？" n; then
    mirror_execute_linuxmirrors "系统换源" || return 1
    return 0
  fi
  log "未自动执行；如需手动运行可复制上方命令"
  return 2
}

base_menu() {
  while :; do
    _menu_hdr "基础工具与镜像"
    ui_kv "基础包" "$(base_missing_summary)"
    ui_sep
    ui_item 1 "安装缺失的基础包"
    ui_item 2 "配置 conda 清华镜像"
    ui_item 3 "配置 pip 阿里镜像"
    ui_item 4 "测试镜像连通性"
    ui_item 5 "系统软件源换源（LinuxMirrors 第三方脚本）"
    _menu_ask 5
    case "${UI_REPLY}" in
      0) return 0 ;;
      1) run_act install_base_packages ;;
      2) run_act condarc_write ;;
      3) run_act pip_config_write ;;
      4) run_act mirror_check_all ;;
      5) run_act mirror_change_action ;;
    esac
  done
}

mirror_check_all() {
  mirror_check "清华 Miniforge" "${MINIFORGE_URL}" || true
  mirror_check "清华 conda-forge" "${CONDA_MIRROR}/conda-forge/linux-64/repodata.json" || true
  mirror_check "阿里 PyPI" "${PIP_MIRROR}" || true
  mirror_check "清华 PyPI" "${PIP_MIRROR_FALLBACK}" || true
  mirror_check "PyTorch 官方 CPU 索引" "${CPU_INDEX}/torch/" || true
  return 0
}

# ============ 菜单：GPU 驱动 ============
gpu_menu() {
  local g_info g_name g_drv
  while :; do
    _menu_hdr "GPU 驱动与 CUDA"
    if gpu_hardware_present; then
      g_info="$(gpu_name_and_driver)"
      g_name="${g_info%%|*}"; g_drv="${g_info#*|}"
      ui_kv "GPU" "${g_name}"
      ui_kv "驱动" "${g_drv}"
      ui_kv "驱动包" "$(driver_flavor_label)"
      ui_kv "CUDA" "$(gpu_cuda_version)"
    else
      ui_kv "GPU" "$(ui_no '未检测到')"
    fi
    ui_sep
    ui_item 1 "查看 nvidia-smi / nvcc"
    ui_item 2 "安装 / 升级驱动（可选稳定分支或最新稳定版）"
    ui_item 3 "安装 / 升级 cuda-toolkit（可选）"
    ui_item 4 "重启服务器"
    _menu_ask 4
    case "${UI_REPLY}" in
      0) return 0 ;;
      1) act gpu_status_page || true ;;
      2) run_act driver_install_action ;;
      3) run_act cuda_toolkit_install ;;
      4) act reboot_now || true ;;
    esac
  done
}

gpu_status_page() {
  nvidia-smi 2>&1 || true; printf '\n'; nvcc --version 2>&1 || true
  page_wait "按回车返回…"
}

# ============ 菜单：Miniforge / Python ============
env_menu() {
  local ver
  while :; do
    _menu_hdr "Miniforge 与 Python 环境"
    ui_kv "Conda" "$(conda_ok && printf '已安装 (%s)' "${CONDA_BIN}" || printf '未安装')"
    ui_kv "Python" "$(env_python_version)"
    ui_kv "解释器" "${ENV_PY}"
    ui_kv "conda 镜像" "$(grep -qF "${CONDA_MIRROR}" "${ROOT_HOME}/.condarc" 2>/dev/null && printf '清华' || printf '未配置')"
    ui_sep
    ui_item 1 "安装 / 修复 Miniforge"
    ui_item 2 "配置 conda 清华镜像"
    ui_item 3 "创建 Python 环境（3.13 默认）"
    ui_item 4 "重建 Python 环境"
    ui_item 5 "查看 conda 环境"
    ui_item 6 "更新 conda / mamba"
    ui_item 7 "切换当前 Python 环境（仅本次会话）"
    _menu_ask 7
    case "${UI_REPLY}" in
      0) return 0 ;;
      1) run_act miniforge_install ;;
      2) run_act condarc_write ;;
      3) if env_ok; then
           warn "Python 环境已存在：$(env_python_version)（${ENV_PY}）"
           ask_yesno "是否通过重建替换为其他 Python 版本？" n && { act env_recreate || true; }
         else
           ver="$(ask_input_def "Python 版本" v_pyver "${PY_VER}")" || { warn "输入中断"; return 1; }
           act env_create "${ver}" || true
         fi
         scr_pause ;;
      4) run_act env_recreate ;;
      5) act env_show || true ;;
      6) run_act conda_update_action ;;
      7) run_act select_python_target ;;
    esac
  done
}

env_show() {
  if conda_ok; then HOME="${ROOT_HOME}" "${CONDA_BIN}" env list 2>&1 || true
  else printf 'Miniforge/conda 未安装\n'; fi
  page_wait "按回车返回…"
}

# ============ 菜单：ComfyUI / PyTorch ============
comfy_menu() {
  local v_torch v_tv v_mgr
  while :; do
    _menu_hdr "ComfyUI 与 PyTorch"
    IFS='|' read -r v_torch v_tv v_mgr <<< "$(pip_versions torch torchvision comfyui_manager)"
    ui_kv "目录" "${COMFY_DIR}"
    ui_kv "ComfyUI" "$(comfy_summary)"
    ui_kv "Python" "$(env_python_version)"
    ui_kv "torch" "${v_torch}"
    ui_kv "torchvision" "${v_tv}"
    ui_kv "Manager" "${v_mgr}"
    ui_sep
    ui_item 1 "克隆 / 更新 ComfyUI"
    ui_item 2 "配置 pip 阿里镜像"
    ui_item 3 "安装 / 修复 / 升级 PyTorch"
    ui_item 4 "安装 / 修复 requirements"
    ui_item 5 "完整更新（代码 + 依赖 + 重启）"
    ui_item 6 "查看版本"
    ui_item 7 "切换当前 ComfyUI 目录（仅本次会话）"
    _menu_ask 7
    case "${UI_REPLY}" in
      0) return 0 ;;
      1) run_act comfy_clone_or_pull ;;
      2) run_act pip_config_write ;;
      3) run_act torch_install 1 ;;
      4) run_act requirements_install ;;
      5) run_act comfy_update ;;
      6) act comfy_versions || true ;;
      7) run_act select_comfy_target ;;
    esac
  done
}

comfy_versions() {
  local v_torch v_tv v_mgr
  IFS='|' read -r v_torch v_tv v_mgr <<< "$(pip_versions torch torchvision comfyui_manager)"
  printf '目录：%s\nComfyUI：%s\nPython：%s (%s)\ntorch：%s\ntorchvision：%s\ncomfyui_manager：%s\n' \
    "${COMFY_DIR}" "$(comfy_summary)" "$(env_python_version)" "${ENV_PY}" "${v_torch}" "${v_tv}" "${v_mgr}"
  page_wait "按回车返回…"
}

comfy_update() {
  local before after
  comfy_git_ok && env_ok || { die_action "ComfyUI（需为 Git 仓库）或 Python 环境未就绪"; return 1; }
  before="$(git -C "${COMFY_DIR}" rev-parse --short HEAD 2>/dev/null || true)"
  git_net -C "${COMFY_DIR}" pull --ff-only || { warn "git pull 失败；请先处理本地改动或分支分叉（git -C ${COMFY_DIR} status）"; return 1; }
  after="$(git -C "${COMFY_DIR}" rev-parse --short HEAD 2>/dev/null || true)"
  log "ComfyUI：${before} -> ${after:-未知}"
  if ! requirements_install; then
    [[ -n "${before}" && "${before}" != "${after}" ]] && warn "依赖安装失败；可回滚代码：git -C ${COMFY_DIR} checkout ${before}"
    return 1
  fi
  if ! service_restart; then
    [[ -n "${before}" && "${before}" != "${after}" ]] && warn "服务重启失败；可回滚：git -C ${COMFY_DIR} checkout ${before} 后重装 requirements 并重启"
    return 1
  fi
  warn "若服务异常，可回滚：git -C ${COMFY_DIR} checkout ${before} 后重装 requirements 并重启"
  return 0
}

# ============ 菜单：模型 ============
declare -a MODEL_DIRS=(checkpoints diffusion_models text_encoders vae loras controlnet upscale_models)

model_dirs_show() {
  local d base
  if [[ ! -d "${COMFY_DIR}" ]]; then
    die_action "ComfyUI 目录不存在（${COMFY_DIR}），请先克隆或切换目录"
    return 1
  fi
  for d in "${MODEL_DIRS[@]}"; do
    base="${COMFY_DIR}/models/${d}"
    mkdir -p "${base}" || { die_action "创建 ${base} 失败"; return 1; }
    printf '%-20s %s\n' "${d}" "$(du -sh "${base}" 2>/dev/null | awk '{print $1}' || true)"
  done
  return 0
}

resolve_download_py() {
  if env_ok; then
    printf '%s' "${ENV_PY}"
    return 0
  fi
  local syspy
  syspy="$(command -v python3 2>/dev/null || true)"
  if [[ -n "${syspy}" && -x "${syspy}" ]]; then
    printf '%s' "${syspy}"
    return 0
  fi
  return 1
}

ENSURED_CLI=""

_ensure_py_cli() {
  local pkg="$1" label="$2" c py=""
  shift 2
  ENSURED_CLI=""
  for c in "$@"; do
    [[ -x "${ENV_BIN}/${c}" ]] && { ENSURED_CLI="${ENV_BIN}/${c}"; return 0; }
    command -v "${c}" >/dev/null 2>&1 && { ENSURED_CLI="$(command -v "${c}")"; return 0; }
  done
  py="$(resolve_download_py || true)"
  [[ -n "${py}" ]] || { die_action "未找到可用的 Python/${label}（请在菜单 4 准备环境或菜单 6 用 aria2c 直链）"; return 1; }
  log "安装 ${pkg}（使用 ${py}）"
  # shellcheck disable=SC2086
  HOME="${ROOT_HOME}" "${py}" -m pip install -U ${pkg} || { die_action "${label} 安装失败"; return 1; }
  for c in "$@"; do
    ENSURED_CLI="$(dirname "${py}")/${c}"; [[ -x "${ENSURED_CLI}" ]] && return 0
    ENSURED_CLI="$(command -v "${c}" 2>/dev/null || true)"; [[ -x "${ENSURED_CLI}" ]] && return 0
  done
  ENSURED_CLI=""
  die_action "${label} 命令不可用"; return 1
}

download_modelscope() {
  local repo="$1" file="$2" dir="$3"
  _ensure_py_cli modelscope modelscope modelscope || return 1
  log "ModelScope 下载 ${repo}/${file}"
  mkdir -p "${dir}" || { die_action "创建目录失败：${dir}"; return 1; }
  HOME="${ROOT_HOME}" "${ENSURED_CLI}" download --model "${repo}" "${file}" --local_dir "${dir}" || { die_action "ModelScope 下载失败"; return 1; }
  ls -lh "${dir}/${file}" 2>/dev/null || true
}

download_hf() {
  local repo="$1" file="$2" dir="$3"
  _ensure_py_cli "huggingface_hub[cli] hf_transfer" "huggingface_hub" hf huggingface-cli || return 1
  log "hf-mirror 下载 ${repo}/${file}"
  mkdir -p "${dir}" || { die_action "创建目录失败：${dir}"; return 1; }
  HF_ENDPOINT="https://hf-mirror.com" HF_HUB_ENABLE_HF_TRANSFER=1 \
    HOME="${ROOT_HOME}" "${ENSURED_CLI}" download "${repo}" "${file}" --local-dir "${dir}" || { die_action "hf-mirror 下载失败"; return 1; }
  ls -lh "${dir}/${file}" 2>/dev/null || true
}

download_aria2() {
  local url="$1" dir="$2" file="$3"
  ensure_cmd aria2c aria2 || return 1
  mkdir -p "${dir}" || { die_action "创建目录失败：${dir}"; return 1; }
  log "aria2c 下载 ${file}"
  aria2c -x 16 -s 16 -c -d "${dir}" -o "${file}" "${url}" || { die_action "aria2c 下载失败"; return 1; }
  ls -lh "${dir}/${file}" 2>/dev/null || true
}

copy_extra_model_paths() {
  local src="${COMFY_DIR}/extra_model_paths.yaml.example" dst="${COMFY_DIR}/extra_model_paths.yaml"
  [[ -f "${dst}" ]] && { warn "${dst} 已存在，未覆盖"; return 0; }
  [[ -f "${src}" ]] || { die_action "未找到模板 ${src}"; return 1; }
  cp "${src}" "${dst}" || { die_action "复制模板失败"; return 1; }
  log "已复制 ${dst}；按数据盘路径编辑后重启服务"
}

model_default_dir() {
  if [[ -d "${COMFY_DIR}/models/checkpoints" ]]; then printf '%s' "${COMFY_DIR}/models/checkpoints"
  elif [[ -d "${COMFY_DIR}" ]]; then printf '%s' "${COMFY_DIR}"
  else printf '%s' "${ROOT_HOME}"; fi
}

model_menu() {
  local repo file dir url def_dir
  while :; do
    def_dir="$(model_default_dir)"
    _menu_hdr "模型目录与下载"
    ui_kv "ComfyUI" "${COMFY_DIR}"
    ui_kv "默认保存" "${def_dir}"
    ui_sep
    ui_item 1 "创建 / 查看模型目录"
    ui_item 2 "下载 SDXL Base（ModelScope）"
    ui_item 3 "下载 SDXL Base（hf-mirror）"
    ui_item 4 "aria2c 直链下载"
    ui_item 5 "自定义 ModelScope 仓库/文件"
    ui_item 6 "复制 extra_model_paths 模板"
    _menu_ask 6
    case "${UI_REPLY}" in
      0) return 0 ;;
      1) run_act model_dirs_show ;;
      2) ask_yesno "下载 SDXL Base（约 6.9GB）到 ${def_dir}？" n && { act download_modelscope "AI-ModelScope/stable-diffusion-xl-base-1.0" "sd_xl_base_1.0.safetensors" "${def_dir}" || true; }; scr_pause ;;
      3) ask_yesno "下载 SDXL Base（约 6.9GB）到 ${def_dir}？" n && { act download_hf "stabilityai/stable-diffusion-xl-base-1.0" "sd_xl_base_1.0.safetensors" "${def_dir}" || true; }; scr_pause ;;
      4) url="$(ask_input "下载直链" v_nonempty)" || { warn "输入中断"; return 1; }
         file="$(ask_input "文件名" v_nonempty)" || { warn "输入中断"; return 1; }
         dir="$(ask_input_def "目标目录" v_dir "${def_dir}")" || { warn "输入中断"; return 1; }
         run_act download_aria2 "${url}" "${dir}" "${file}" ;;
      5) repo="$(ask_input "ModelScope 仓库（owner/name）" v_nonempty)" || { warn "输入中断"; return 1; }
         file="$(ask_input "文件名" v_nonempty)" || { warn "输入中断"; return 1; }
         dir="$(ask_input_def "目标目录" v_dir "${def_dir}")" || { warn "输入中断"; return 1; }
         run_act download_modelscope "${repo}" "${file}" "${dir}" ;;
      6) run_act copy_extra_model_paths ;;
    esac
  done
}

# ============ ComfyUI-Manager 安全等级 ============
manager_config_file() {
  local p
  for p in \
    "${COMFY_DIR}/user/__manager/config.ini" \
    "${COMFY_DIR}/user/default/ComfyUI-Manager/config.ini" \
    "${COMFY_DIR}/custom_nodes/ComfyUI-Manager/config.ini"; do
    if [[ -f "${p}" ]]; then
      printf '%s' "${p}"
      return 0
    fi
  done
  return 0
}

manager_security_raw() {
  local cfg val
  cfg="$(manager_config_file)"
  [[ -n "${cfg}" && -f "${cfg}" ]] || return 0
  val="$(awk -F= '/^[[:space:]]*security_level[[:space:]]*=/{sub(/^[[:space:]]+/, "", $2); sub(/[[:space:]]*([#;].*)?$/, "", $2); gsub(/\r/, "", $2); print $2; exit}' "${cfg}" 2>/dev/null || true)"
  printf '%s' "${val}"
}

manager_security_summary() {
  local cfg val
  if ! comfy_present; then
    printf 'ComfyUI 未安装'
    return 0
  fi
  cfg="$(manager_config_file)"
  if [[ -z "${cfg}" ]]; then
    printf 'normal（默认，未生成 config.ini）'
    return 0
  fi
  val="$(manager_security_raw)"
  if [[ -n "${val}" ]]; then
    printf '%s (%s)' "${val}" "${cfg}"
  else
    printf 'normal（默认，%s）' "${cfg}"
  fi
}

write_manager_security_level() {
  local level="$1" cfg tmp src="/dev/null"
  case "${level}" in
    normal|weak|strong) ;;
    *) die_action "不支持的 Manager 安全等级：${level}"; return 1 ;;
  esac
  comfy_present || { die_action "未在 ${COMFY_DIR} 检测到 ComfyUI（缺少 main.py）"; return 1; }
  cfg="$(manager_config_file)"; [[ -n "${cfg}" ]] || cfg="${COMFY_DIR}/user/__manager/config.ini"
  mkdir -p "$(dirname "${cfg}")" || { die_action "创建 Manager 配置目录失败：$(dirname "${cfg}")"; return 1; }
  [[ -f "${cfg}" ]] && { backup_file "${cfg}" >/dev/null || { die_action "备份 ${cfg} 失败"; return 1; }; src="${cfg}"; }
  tmp="${TMPD}/manager-config.ini.new"
  if ! awk -v lvl="${level}" '
    BEGIN { done=0; in_def=0; has_def=0 }
    /^[[:space:]]*\[default\][[:space:]]*\r?$/ { has_def=1; in_def=1; print; next }
    /^[[:space:]]*\[[^]]+\][[:space:]]*\r?$/ { if (in_def && !done) { print "security_level = " lvl; done=1 }; in_def=0; print; next }
    /^[[:space:]]*security_level[[:space:]]*=/ { if (!done) { print "security_level = " lvl; done=1 }; next }
    { print }
    END { if (!done) { if (!has_def) print "[default]"; print "security_level = " lvl } }
  ' "${src}" > "${tmp}" || ! mv -f -- "${tmp}" "${cfg}"; then
    rm -f -- "${tmp}"; die_action "生成或写入 Manager 配置失败：${cfg}"; return 1
  fi
  log "已将 Manager security_level 设为 ${level}（${cfg}）"
}

manager_security_action() {
  local cur cfg target running=0
  comfy_present || { die_action "未在 ${COMFY_DIR} 检测到 ComfyUI（缺少 main.py）"; return 1; }
  cfg="$(manager_config_file)"; cur="$(manager_security_raw)"
  printf '\n%sComfyUI-Manager 安全等级（security_level）%s\n' "${C_B}" "${C_0}"
  ui_sep
  ui_kv "当前等级" "${cur:-normal（默认）}"
  ui_kv "配置文件" "${cfg:-${COMFY_DIR}/user/__manager/config.ini（将新建）}"
  ui_sep
  printf '  %s说明：%s--listen 0.0.0.0 模式下，normal 会拦截网页端安装/更新插件。\n' "${C_D}" "${C_0}"
  printf '  %s警告：%sweak 会允许任何能访问 %s 端口的人安装/执行插件代码；装完建议切回 normal。\n' "${C_Y}" "${C_0}" "${PORT}"
  ui_sep
  ui_item 1 "normal（默认，推荐：公网模式禁止网页安装插件）"
  ui_item 2 "weak（允许 --listen 0.0.0.0 下网页安装插件）"
  ui_item 3 "strong（最严格限制）"
  ui_item 0 "取消并返回"
  ui_sep
  ask_menu "选择安全等级" 3 "取消"
  case "${UI_REPLY}" in
    0) return 0 ;; 1) target="normal" ;; 2) target="weak" ;; 3) target="strong" ;;
  esac
  [[ -n "${cfg}" && "${cur}" == "${target}" ]] && { log "Manager security_level 已是 ${target}（${cfg}），无需修改"; return 0; }
  if [[ "${target}" == "weak" ]] && ! ask_yesno "确认将 security_level 设为 weak？（公网暴露时存在远程代码执行风险）" n; then
    warn "已取消修改 security_level"; return 0
  fi
  write_manager_security_level "${target}" || return 1
  if service_active || { startd_configured && [[ -n "$(comfy_running_pids)" ]]; }; then running=1; fi
  if (( running )); then
    ask_yesno "配置已写入，是否立即重启 ComfyUI 服务使其生效？" y && { service_restart || return 1; } \
      || warn "请稍后手动重启 ComfyUI 服务使 security_level=${target} 生效"
  else
    log "提示：下次启动 ComfyUI 时将应用 security_level=${target}"
  fi
}

# ============ 菜单：访问方式 ============
access_menu() {
  while :; do
    _menu_hdr "远程访问与防火墙"
    ui_kv "当前方式" "$(current_access_mode)"
    ui_kv "UFW/${PORT}" "$(fw_header)"
    ui_kv "Manager安全" "$(manager_security_summary)"
    ui_sep
    printf '  %s默认监听 0.0.0.0:%s，无鉴权；公网直连风险自负。%s\n' "${C_Y}" "${PORT}" "${C_0}"
    ui_sep
    ui_item 1 "查看访问地址与隧道命令"
    ui_item 2 "设置为监听 0.0.0.0:${PORT}（公网直连）"
    ui_item 3 "设置为仅回环 + SSH 隧道"
    ui_item 4 "仅检查 / 放行 UFW ${PORT} 端口（不改服务）"
    ui_item 5 "重启服务使配置生效"
    ui_item 6 "切换 Manager 安全等级（normal / weak / strong）"
    _menu_ask 6
    case "${UI_REPLY}" in
      0) return 0 ;;
      1) run_act access_info_page ;;
      2) ACCESS_MODE="listen"; run_act apply_access_mode ;;
      3) ACCESS_MODE="tunnel"; run_act apply_access_mode ;;
      4) run_act ensure_fw_8188 ;;
      5) run_act service_restart ;;
      6) run_act manager_security_action ;;
    esac
  done
}

access_info_page() {
  show_access_info; printf '\n'
  if fw_installed; then ufw status 2>&1 || true; else printf 'UFW 未安装\n'; fi
  page_wait "按回车返回…"
}

apply_access_mode() {
  [[ "${ACCESS_MODE}" == "listen" ]] && { ensure_fw_8188 || warn "UFW 放行失败"; }
  sync_runtime_mode
  if { systemd_present && unit_exists; } || { startd_exists && [[ -f "${STARTD_FILE}" ]]; }; then
    autostart_write || return 1
    if ! systemd_present && startd_configured && (( AUTOSTART_CHANGED )) && [[ -n "$(comfy_running_pids)" ]]; then
      service_restart || return 1
    fi
  elif env_ok && comfy_present; then
    if ask_yesno "尚未配置开机自启，现在按 ${ACCESS_MODE} 模式写入自启配置？" y; then
      autostart_write || return 1
      if ! systemd_present && startd_configured; then
        startd_launch_bg || return 1
        wait_http_up || warn "服务 60 秒内未响应；查看 ${STARTD_LOG_FILE}"
      fi
    else
      warn "未写入自启服务；如手动启动，请按需加减 --listen 0.0.0.0 --port ${PORT}"
    fi
  else
    warn "未检测到可用的 ComfyUI 或 Python 环境，仅处理防火墙策略（未写自启服务）"
  fi
  show_access_info
}

# ============ 菜单：自启 ============
autostart_method() {
  if systemd_present; then printf 'systemd'
  elif startd_exists; then printf '/start.d'
  else printf '无（未检测到）'; fi
}

autostart_menu() {
  while :; do
    _menu_hdr "开机自启"
    ui_kv "方式" "$(autostart_method)"
    ui_kv "状态" "$(service_header)"
    ui_kv "CPU 参数" "$(config_has_cpu && printf '--cpu' || printf 'GPU')"
    ui_kv "ComfyUI" "${COMFY_DIR}"
    ui_kv "Python" "${ENV_PY}"
    ui_sep
    ui_item 1 "写入 / 更新自启配置（当前访问方式）"
    ui_item 2 "写入 systemd 服务"
    ui_item 3 "写入 /start.d 脚本"
    ui_item 4 "启动 / 停止 / 重启服务"
    ui_item 5 "切换 CPU / GPU 启动参数"
    ui_item 6 "删除自启配置"
    _menu_ask 6
    case "${UI_REPLY}" in
      0) return 0 ;;
      1) run_act autostart_write ;;
      2) run_act write_systemd_unit ;;
      3) run_act write_startd_script ;;
      4) run_act service_action ;;
      5) run_act toggle_cpu_mode ;;
      6) run_act autostart_remove ;;
    esac
  done
}

toggle_cpu_mode() {
  if config_has_cpu; then
    gpu_hardware_present || { die_action "未检测到 NVIDIA GPU，无法切换为 GPU 启动参数"; return 1; }
    CPU_MODE=0; log "切换为 GPU 启动参数"
  else
    CPU_MODE=1; log "切换为 CPU 启动参数（--cpu）"
  fi
  CPU_MODE_DECIDED=1
  ACCESS_MODE="$(current_access_mode)"
  if systemd_present && unit_exists; then
    write_systemd_unit || return 1
  elif startd_exists && [[ -f "${STARTD_FILE}" ]]; then
    write_startd_script || return 1
    (( AUTOSTART_CHANGED )) && [[ -n "$(comfy_running_pids)" ]] && { service_restart || return 1; }
  else
    warn "尚未配置自启，先在菜单 8 写入"
  fi
  return 0
}

# ============ 菜单：终检与维护 ============
verify_menu() {
  while :; do
    _menu_hdr "终检与维护"
    ui_item 1 "完整终检"
    ui_item 2 "更新 ComfyUI 与依赖"
    ui_item 3 "清理 pip / conda / journal 缓存"
    ui_item 4 "查看服务日志"
    _menu_ask 4
    case "${UI_REPLY}" in
      0) return 0 ;;
      1) act verify_all || true; page_wait "按回车返回…" ;;
      2) run_act comfy_update ;;
      3) run_act cache_clean ;;
      4) act show_logs || true ;;
    esac
  done
}

cache_clean() {
  local size pip_cmd=""
  size="$(du -sh "${ROOT_HOME}/.cache/pip" 2>/dev/null | awk '{print $1}' || true)"
  printf 'pip 缓存：%s\n' "${size:-未知}"
  if ask_yesno "清理 pip 缓存？" n; then
    if env_ok; then
      env_py -m pip cache purge 2>/dev/null || rm -rf -- "${ROOT_HOME}/.cache/pip"
    else
      pip_cmd="$(command -v pip3 2>/dev/null || command -v pip 2>/dev/null || true)"
      [[ -n "${pip_cmd}" ]] && HOME="${ROOT_HOME}" "${pip_cmd}" cache purge 2>/dev/null || rm -rf -- "${ROOT_HOME}/.cache/pip"
    fi
    log "pip 缓存已清理"
  fi
  conda_ok && ask_yesno "清理 conda 包缓存？" n && { HOME="${ROOT_HOME}" "${CONDA_BIN}" clean -a -y 2>/dev/null || warn "conda clean 失败"; }
  systemd_present && ask_yesno "只保留最近 7 天 journal 日志（影响全系统日志）？" n && { journalctl --vacuum-time=7d 2>/dev/null || warn "journalctl vacuum 失败"; }
  return 0
}

show_logs() {
  if unit_exists && systemd_present; then
    journalctl -u "${SERVICE_NAME}" -n 100 --no-pager 2>&1 || true
  elif startd_exists && [[ -d "${STARTD_DIR}/log" ]]; then
    find "${STARTD_DIR}/log" -maxdepth 1 -type f -name '*comfyui*' -print -exec tail -n 100 {} \; 2>/dev/null || true
  else
    warn "没有可读的服务日志"
  fi
  page_wait "按回车返回…"
}

# ============ 主菜单 ============
gpu_header() {
  local g_info g_name g_drv
  if gpu_driver_ready; then
    g_info="$(gpu_name_and_driver)"
    g_name="${g_info%%|*}"
    g_drv="${g_info#*|}"
    printf '%s / %s / CUDA %s' "${g_name}" "${g_drv}" "$(gpu_cuda_version)"
  elif gpu_hardware_present; then
    printf '%s' "$(ui_no '有 GPU，驱动未就绪 ⚠')"
  else
    printf '%s' "$(ui_no '未检测到 GPU（可用 CPU 测试）')"
  fi
}

service_header() {
  local mode="${1:-$(current_access_mode)}"
  if unit_exists && systemd_present; then
    if service_active; then
      printf '%s' "$(ui_yes 'active')"
    else
      printf '%s' "$(ui_no 'inactive ⚠')"
    fi
    if service_enabled; then printf ' / enabled'; fi
    printf ' / %s' "${mode}"
  elif startd_configured; then
    if [[ -n "$(comfy_running_pids)" ]] || comfy_http_ok; then
      printf '%s / %s' "$(ui_yes '/start.d active')" "${mode}"
    else
      printf '%s / %s' "$(ui_no '/start.d 未运行')" "${mode}"
    fi
  elif startd_exists && [[ -f "${STARTD_FILE}" ]]; then
    printf '%s' "$(ui_no '/start.d 缺少执行权限 ⚠')"
  else
    printf '%s' "未配置"
  fi
}

fw_header() {
  local out
  if ! fw_installed; then
    printf '%s' "$(ui_no '未安装')"
    return 0
  fi
  out="$(fw_raw)"
  if [[ "${out}" == Status:\ active* ]]; then
    if fw_has_port_from_raw "${out}"; then printf '%s' "$(ui_yes "active / ${PORT} 已放行")"
    else printf '%s' "$(ui_no "active / ${PORT} 未放行 ⚠")"; fi
  else
    if fw_has_port_from_raw "${out}"; then printf '%s' "$(ui_no "inactive（已预写 ${PORT}）")"
    else printf '%s' "$(ui_no 'inactive')"; fi
  fi
}

draw_main_menu() {
  local mode
  mode="$(current_access_mode)"
  scr_clear
  ui_rule
  printf '%s ComfyUI 部署 TUI v%s%s %s（原生状态，无项目私有配置）%s\n' \
    "${C_B}" "${APP_VERSION}" "${C_0}" "${C_D}" "${C_0}"
  ui_sep
  ui_kv "GPU" "$(gpu_header)"
  ui_kv "磁盘" "$(disk_avail_gb) GB 可用"
  ui_kv "Conda"   "$(conda_ok && printf '已安装' || printf '未安装')"
  ui_kv "Python" "$(env_python_version)"
  ui_kv "ComfyUI" "$(comfy_summary)"
  ui_kv "PyTorch" "$(pip_version torch)"
  ui_kv "服务" "$(service_header "${mode}")"
  ui_kv "访问" "${mode}:${PORT}"
  ui_kv "UFW" "$(fw_header)"
  ui_sep
  ui_item 0 "ComfyUI 标准部署（按顺序引导全流程）"
  ui_item 1 "环境与依赖检查"
  ui_item 2 "基础工具与镜像"
  ui_item 3 "GPU 驱动与 CUDA"
  ui_item 4 "Miniforge 与 Python 环境"
  ui_item 5 "ComfyUI 与 PyTorch"
  ui_item 6 "模型目录与下载"
  ui_item 7 "远程访问与防火墙"
  ui_item 8 "开机自启"
  ui_item 9 "终检与维护"
  printf '  %sq%s) 退出\n' "${C_R}" "${C_0}"
  ui_sep
}

print_usage() {
  cat <<EOF
${SCRIPT_NAME} v${APP_VERSION} — Ubuntu/Debian 个人云主机 ComfyUI 部署与运维 TUI

用法：
  sudo -i
  bash ${SCRIPT_NAME}              进入交互式主菜单（要求 root + x86_64 + 交互终端，不自动改系统）
  bash ${SCRIPT_NAME} --version    输出版本号并退出（无需 root / TTY）
  bash ${SCRIPT_NAME} --help       输出本帮助并退出（无需 root / TTY）

文档：https://github.com/Pathto1804/1804-vps-setup
EOF
}

main() {
  if handle_cli_meta "$@"; then return 0; fi
  require_root
  require_tty
  require_x86_64
  require_distro 20 11
  TMPD="$(mktemp -d /tmp/comfyui-tui.XXXXXX)" || die "创建临时目录失败"
  while :; do
    discover_native_context
    draw_main_menu
    ask_main
    case "${MAIN_REPLY}" in
      q) break ;;
      0) act do_standard_deploy || true; page_wait "按回车返回主菜单…" ;;
      1) act status_menu || true ;;
      2) act base_menu || true ;;
      3) act gpu_menu || true ;;
      4) act env_menu || true ;;
      5) act comfy_menu || true ;;
      6) act model_menu || true ;;
      7) act access_menu || true ;;
      8) act autostart_menu || true ;;
      9) act verify_menu || true ;;
    esac
  done
  printf '\n%s再见。%s\n' "${C_D}" "${C_0}"
  return 0
}

main "$@"