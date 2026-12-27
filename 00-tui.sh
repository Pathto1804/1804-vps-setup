#!/usr/bin/env bash
# 1804 VPS Setup · 00 单入口 TUI
# 自包含 + 原生状态 + 交互闸门。用法：sudo -i 后 bash <(curl -fsSL .../00-tui.sh)
# 启动即进入主菜单：只做环境前置检查与状态探测，不安装软件、不初始化系统、不写文件。
# 状态一律读系统原生来源（sshd -T / ss -tlnp / ufw / authorized_keys / fail2ban-client /
# /proc/swaps / sysctl / 20auto-upgrades），不保存项目私有运行态。
# 项目：https://raw.githubusercontent.com/Pathto1804/1804-vps-setup/main/00-tui.sh

set -euo pipefail
# 命令替换默认不继承 errexit：不开这个，$(ask_input ...) 里的 die 只终止子 shell，
# 空值会被照常写进系统配置。开启后交互读取遇 EOF/Ctrl-D 即中止脚本。（bash >= 4.4）
shopt -s inherit_errexit

case "${BASH_SOURCE[0]:-}" in
  ""|/dev/fd/*|/proc/self/fd/*|/proc/[0-9]*/fd/*)
    SCRIPT_NAME="00-tui.sh"
    SCRIPT_RUN_MODE="raw"
    SCRIPT_RUN_PATH=""
    ;;
  *)
    SCRIPT_NAME="$(basename "${BASH_SOURCE[0]}")"
    if [[ -f "${BASH_SOURCE[0]}" && -r "${BASH_SOURCE[0]}" ]]; then
      SCRIPT_RUN_MODE="local"
      _src_dir="$(cd "$(dirname -- "${BASH_SOURCE[0]}")" 2>/dev/null && pwd -P)" || _src_dir=""
      if [[ -n "${_src_dir}" ]]; then
        SCRIPT_RUN_PATH="${_src_dir}/${SCRIPT_NAME}"
      else
        SCRIPT_RUN_PATH="${BASH_SOURCE[0]}"
      fi
      unset _src_dir
    else
      SCRIPT_RUN_MODE="raw"
      SCRIPT_RUN_PATH=""
    fi
    ;;
esac
BK_ROOT="/root/vps-init-backups"
# 备份按目标文件维度保留份数（超出删最旧；bk_prune 只匹配 YYYYmmdd-HHMMSS 目录）
BK_KEEP_PER_FILE="${BK_KEEP_PER_FILE:-10}"
# 运行时并发互斥锁路径（仅存易失运行时目录，不引入项目私有配置）
LOCK_FILE="${LOCK_FILE:-/run/1804-vps-tui.lock}"
LOCK_FD=""
LOCK_MODE=""
LOCK_DIR_HELD=""
REPORT="/root/vps-init-report.md"
UA_FILE="/etc/apt/apt.conf.d/20auto-upgrades"
SSHD_CFG="/etc/ssh/sshd_config"
SSHD_D="/etc/ssh/sshd_config.d"
HARD="${SSHD_D}/01-hardening.conf"
JAIL="/etc/fail2ban/jail.local"
BBR_CONF="/etc/sysctl.d/99-bbr.conf"
GAI_CONF="/etc/gai.conf"
APT_CACHE_DIR="/var/cache/apt/archives"

BASE="sudo ca-certificates curl gnupg ufw fail2ban unattended-upgrades needrestart iproute2 procps iputils-ping cron tzdata nano"
TOOLS_EXTRA_DEFAULT="git wget vim tmux htop ncdu rsync lsof unzip zip xz-utils less jq"
SCRIPT_RAW_URL="https://raw.githubusercontent.com/Pathto1804/1804-vps-setup/main/00-tui.sh"
LINUXMIRRORS_URL="https://linuxmirrors.cn/main.sh"
LINUXMIRRORS_DOCKER_URL="https://linuxmirrors.cn/docker.sh"
GITHUB_KEYS_BASE_URL="${GITHUB_KEYS_BASE_URL:-https://github.com}"

# 本次进程内的管理员用户（不落盘；来源见 resolve_admin_user）
ADMIN_USER=""
# 纯本地探测到的 SSH 连接展示地址与提示（不调用外网 API）
CONNECT_HOST_DISPLAY="<host>"
CONNECT_HOST_NOTE=""
# authorized_keys 原子替换的临时文件；异常退出时清掉半成品
AK_TMP=""
declare -a AK_LINES=()

_on_exit_cleanup() {
  local rc=$?
  if [[ -n "${AK_TMP:-}" ]]; then rm -f -- "${AK_TMP}"; fi
  if declare -F release_runtime_lock >/dev/null 2>&1; then
    release_runtime_lock
  fi
  return "${rc}"
}
trap '_on_exit_cleanup' EXIT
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

# ============ 极客终端 ASCII TUI 渲染层（00-tui 专属，不落盘） ============
# shellcheck disable=SC2034  # 启动单次探测缓存，供测试与诊断检查
UI_COLOR=0
UI_UTF8=0
UI_W=80
C_C=""

ui_init_caps() {
  local tty_ok=0 loc=""
  [[ -t 1 || "${UI_TEST_TTY:-0}" == "1" ]] && [[ -z "${NO_COLOR:-}" ]] && \
    case "${TERM:-}" in dumb|unknown) ;; *) tty_ok=1 ;; esac

  if (( tty_ok )); then
    # shellcheck disable=SC2034
    UI_COLOR=1
    C_G=$'\e[32m'; C_Y=$'\e[33m'; C_R=$'\e[31m'; C_B=$'\e[1m'
    C_D=$'\e[90m'; C_C=$'\e[36m'; C_0=$'\e[0m'
  else
    # shellcheck disable=SC2034
    UI_COLOR=0
    C_G=''; C_Y=''; C_R=''; C_B=''; C_D=''; C_C=''; C_0=''
  fi

  loc="${LC_ALL:-${LC_CTYPE:-${LANG:-}}}"
  # shellcheck disable=SC2034
  case "${loc}" in
    *UTF-8*|*utf8*|*utf-8*) UI_UTF8=1 ;;
    *) UI_UTF8=0 ;;
  esac
}

# 宽度探测：优先读取 Bash 内置 $COLUMNS（零 fork），仅未设置/为 0 时尝试 stty 兜底；钳位 [56, 88]
ui_refresh_width() {
  local cols="${COLUMNS:-0}" sz=""
  if [[ ! "${cols}" =~ ^[0-9]+$ ]] || (( cols <= 0 )); then
    if [[ -c /dev/tty ]]; then
      sz="$( { stty size </dev/tty; } 2>/dev/null )" || true
      cols="${sz##* }"
    fi
  fi
  [[ "${cols}" =~ ^[0-9]+$ ]] && (( cols > 0 )) || cols=80
  (( cols < 56 )) && cols=56
  (( cols > 88 )) && cols=88
  UI_W="${cols}"
}

_ui_strip_ansi() {
  local s="$1" re=$'\e\\[[0-9;]*m'
  while [[ "${s}" =~ ${re} ]]; do
    s="${s//"${BASH_REMATCH[0]}"/}"
  done
  _UI_PLAIN="${s}"
}

_ui_vis_w() {
  _ui_strip_ansi "$1"
  _disp_w "${_UI_PLAIN}"
}

_ui_rep() {
  local ch="$1" n="$2" out=""
  if (( n <= 0 )); then _UI_REP=""; return 0; fi
  printf -v out '%*s' "${n}" ''
  _UI_REP="${out// /${ch}}"
}

# 统一前置状态徽章：ok / warn / none / err
ui_badge() {
  local level="$1" text="${2:-}" color="${C_D}" glyph="[-]"
  case "${level}" in
    ok)   color="${C_G}"; glyph="[OK]" ;;
    warn) color="${C_Y}"; glyph="[!]" ;;
    err)  color="${C_R}"; glyph="[X]" ;;
  esac
  if [[ -n "${text}" ]]; then
    if [[ "${level}" == "none" ]]; then printf '%s%s %s%s' "${color}" "${glyph}" "${text}" "${C_0}"
    else printf '%s%s%s %s' "${color}" "${glyph}" "${C_0}" "${text}"; fi
  else
    printf '%s%s%s' "${color}" "${glyph}" "${C_0}"
  fi
}

ui_badge_fw() {
  case "$1" in
    active) ui_badge ok "active" ;;
    未安装) ui_badge none "未安装" ;;
    *)      ui_badge warn "$1" ;;
  esac
}

ui_badge_bbr() {
  case "$1" in
    bbr)  ui_badge ok "bbr" ;;
    未知) ui_badge none "未知" ;;
    *)    ui_badge warn "$1" ;;
  esac
}

ui_badge_eq() {
  local val="$1" want="$2" ok_txt="${3:-$1}" bad_lvl="${4:-none}" bad_txt="${5:-$1}"
  if [[ "${val}" == "${want}" ]]; then ui_badge ok "${ok_txt}"
  else ui_badge "${bad_lvl}" "${bad_txt}"; fi
}

# 主菜单顶部 4 行 Slant 纯 ASCII 大字 Banner（每行 <=52 列，保证 56 列最小宽度不断行）
ui_banner() {
  local version="$1" subtitle="${2:-}" line
  local -a art_lines=(
    '    ___  ____    ____    __ __   _   __  ____   ____'
    '   <  / ( __ )  / __ \  / // /  | | / / / __ \ / __/'
    '   / / / __  / / /_/ / /_  __/  | |/ / / /_/ / \__ \'
    '  /_/  \____/  \____/    /_/    |___/ /_/     /____/'
  )
  ui_refresh_width
  for line in "${art_lines[@]}"; do
    printf '%s%s%s\n' "${C_C}${C_B}" "${line}" "${C_0}"
  done
  if [[ -n "${subtitle}" ]]; then
    printf '  %sv%s%s %s· %s%s\n' "${C_C}" "${version}" "${C_0}" "${C_D}" "${subtitle}" "${C_0}"
  else
    printf '  %sv%s%s\n' "${C_C}" "${version}" "${C_0}"
  fi
}

_ui_box_hdr() {
  local prefix="$1" label="$2" rem
  _ui_vis_w "${label}"
  rem=$(( UI_W - ${#prefix} - DW - 4 ))
  (( rem < 3 )) && rem=3
  _ui_rep '-' "${rem}"
  printf '%s%s[ %s%s%s ]%s%s\n' "${C_C}" "${prefix}" "${C_B}" "${label}" "${C_0}${C_C}" "${_UI_REP}" "${C_0}"
}

ui_box_top() {
  ui_refresh_width
  _ui_box_hdr "+--" "$1"
  [[ -z "${2:-}" ]] || ui_box_line "${C_D}$2${C_0}"
}

ui_box_sec() {
  if [[ -n "${1:-}" ]]; then
    _ui_box_hdr "|--" "$1"
  else
    _ui_rep '-' "$(( UI_W - 1 ))"
    printf '%s|%s%s%s\n' "${C_C}" "${C_D}" "${_UI_REP}" "${C_0}"
  fi
}

ui_box_line() {
  if [[ -z "${1:-}" ]]; then printf '%s|%s\n' "${C_C}" "${C_0}"
  else printf '%s|%s  %s\n' "${C_C}" "${C_0}" "$1"; fi
}

ui_box_kv() {
  local label="$1" val="$2" lw="${3:-10}" pad
  _ui_vis_w "${label}"
  pad=$(( lw - DW )); (( pad < 1 )) && pad=1
  printf '%s|%s  %s%s%s%*s%s\n' "${C_C}" "${C_0}" "${C_D}" "${label}" "${C_0}" "${pad}" '' "${val}"
}

ui_box_kv2_grid() {
  local lw="$1" lk lv rk rv lpad rpad lcell rcell two_col=1 left_col_w gap i
  local -a lcells=() rcells=() lw_arr=() rw_arr=()
  shift
  while (( $# >= 4 )); do
    lk="$1"; lv="$2"; rk="$3"; rv="$4"; shift 4
    _ui_vis_w "${lk}"; lpad=$(( lw - DW )); (( lpad < 1 )) && lpad=1
    printf -v lcell '%s%s%s%*s%s' "${C_D}" "${lk}" "${C_0}" "${lpad}" '' "${lv}"
    _ui_vis_w "${lcell}"; lw_arr+=("${DW}"); lcells+=("${lcell}")

    _ui_vis_w "${rk}"; rpad=$(( lw - DW )); (( rpad < 1 )) && rpad=1
    printf -v rcell '%s%s%s%*s%s' "${C_D}" "${rk}" "${C_0}" "${rpad}" '' "${rv}"
    _ui_vis_w "${rcell}"; rw_arr+=("${DW}"); rcells+=("${rcell}")
  done

  left_col_w=$(( (UI_W - 5) / 2 ))
  if (( UI_W < 78 )); then
    two_col=0
  else
    for i in "${!lcells[@]}"; do
      if (( lw_arr[i] > left_col_w )) || (( 3 + left_col_w + 2 + rw_arr[i] > UI_W )); then
        two_col=0; break
      fi
    done
  fi

  if (( two_col )); then
    for i in "${!lcells[@]}"; do
      gap=$(( left_col_w - lw_arr[i] + 2 ))
      printf '%s|%s  %s%*s%s\n' "${C_C}" "${C_0}" "${lcells[i]}" "${gap}" '' "${rcells[i]}"
    done
  else
    for i in "${!lcells[@]}"; do
      printf '%s|%s  %s\n%s|%s  %s\n' "${C_C}" "${C_0}" "${lcells[i]}" "${C_C}" "${C_0}" "${rcells[i]}"
    done
  fi
}

ui_box_item()         { printf '%s|%s  %s[%s]%s %s\n' "${C_C}" "${C_0}" "${C_G}" "$1" "${C_0}" "$2"; }
ui_box_item_primary() { printf '%s|%s  %s[%s]%s %s%s%s\n' "${C_C}" "${C_0}" "${C_C}${C_B}" "$1" "${C_0}" "${C_B}" "$2" "${C_0}"; }
ui_box_quit()         { printf '%s|%s  %s[0]%s %s\n' "${C_C}" "${C_0}" "${C_R}" "${C_0}" "${1:-返回主菜单}"; }
ui_box_quit_q()       { printf '%s|%s  %sq%s) 退出\n' "${C_C}" "${C_0}" "${C_R}" "${C_0}"; }
ui_box_end()          { _ui_rep '-' "$(( UI_W - 1 ))"; printf '%s+%s%s%s\n' "${C_C}" "${C_D}" "${_UI_REP}" "${C_0}"; }

# 标准初始化步骤进度条：+-- [3/9] ###>------  时区与 NTP / +-- [9/9] ##########  终检
ui_step_bar() {
  local step="$1" total="$2" title="$3" bar_w=10 fill_cnt empty_cnt fill_s="" head_s="" empty_s=""
  (( step < 0 )) && step=0
  (( total < 1 )) && total=1
  if (( step >= total )); then
    _ui_rep '#' "${bar_w}"; fill_s="${_UI_REP}"
  else
    fill_cnt="${step}"
    (( fill_cnt >= bar_w )) && fill_cnt=$(( bar_w - 1 ))
    empty_cnt=$(( bar_w - fill_cnt - 1 ))
    _ui_rep '#' "${fill_cnt}"; fill_s="${_UI_REP}"
    head_s=">"
    _ui_rep '-' "${empty_cnt}"; empty_s="${_UI_REP}"
  fi
  printf '\n%s+--%s %s[%s/%s]%s %s%s%s%s%s%s  %s%s%s\n' \
    "${C_C}" "${C_0}" "${C_B}" "${step}" "${total}" "${C_0}" \
    "${C_G}" "${fill_s}${head_s}" "${C_0}" "${C_D}" "${empty_s}" "${C_0}" "${C_B}" "${title}" "${C_0}"
}

ui_sep()  { _ui_rep '-' "${UI_W}"; printf '%s%s%s\n' "${C_D}" "${_UI_REP}" "${C_0}"; }
ui_rule() { ui_refresh_width; _ui_rep '=' "${UI_W}"; printf '%s%s%s\n' "${C_C}" "${_UI_REP}" "${C_0}"; }

# 高危闸门视觉警示框（纯 7-bit ASCII，黄/红警示色，严禁调用 scr_clear）
ui_gate_top() {
  local title="高危闸门 · $1" rem
  ui_refresh_width
  _ui_vis_w "${title}"
  rem=$(( UI_W - DW - 10 ))
  (( rem < 3 )) && rem=3
  _ui_rep '=' "${rem}"
  printf '\n%s+=!=[ %s%s%s ]=!%s%s\n' \
    "${C_Y}${C_B}" "${C_R}" "${title}" "${C_0}${C_Y}${C_B}" "${_UI_REP}" "${C_0}"
}
ui_gate_line() {
  if [[ -z "${1:-}" ]]; then printf '%s|!%s\n' "${C_Y}" "${C_0}"
  else printf '%s|!%s  %s\n' "${C_Y}" "${C_0}" "$1"; fi
}
ui_gate_end() {
  _ui_rep '=' "$(( UI_W - 3 ))"
  printf '%s+=!%s%s\n' "${C_Y}" "${_UI_REP}" "${C_0}"
}

# Unified Diff 着色过滤器（从 stdin 读取；UI_COLOR=0 原样输出）
ui_color_diff() {
  local line=""
  if (( ! UI_COLOR )); then
    cat
    return 0
  fi
  while IFS= read -r line || [[ -n "${line}" ]]; do
    case "${line}" in
      '+++'*|'---'*) printf '%s%s%s\n' "${C_B}" "${line}" "${C_0}" ;;
      '@@'*)         printf '%s%s%s\n' "${C_C}" "${line}" "${C_0}" ;;
      '+'*)          printf '%s%s%s\n' "${C_G}" "${line}" "${C_0}" ;;
      '-'*)          printf '%s%s%s\n' "${C_R}" "${line}" "${C_0}" ;;
      *)             printf '%s\n' "${line}" ;;
    esac
  done
}

# 可选分页输出：默认直接输出以兼容终端原生滚屏（避免进入 less 后逐行回车或停在 (END)）；
# 仅显式设置 UI_PAGER=1（交互终端）或 UI_TEST_PAGER=1 + 有效 TERM + 存在 less 时启用
_ui_can_page() {
  if [[ "${UI_TEST_PAGER:-0}" == "1" ]]; then
    :
  elif [[ "${UI_PAGER:-0}" == "1" && -t 1 && -t 0 ]]; then
    :
  else
    return 1
  fi
  case "${TERM:-}" in ''|dumb|unknown) return 1 ;; esac
  command -v less >/dev/null 2>&1
}

ui_pager() {
  local rc=0
  if _ui_can_page; then
    ( set +o pipefail; LESS='' less -FRX ) || rc=$?
    (( rc == 0 || rc == 141 )) && return 0
    return 0
  fi
  cat || rc=$?
  (( rc == 0 || rc == 141 )) && return 0
  return "${rc}"
}

ui_page_text() {
  local text="$1" rc=0
  [[ -n "${text}" ]] || return 0
  if _ui_can_page; then
    ( set +o pipefail; printf '%s\n' "${text}" | LESS='' less -FRX ) || rc=$?
    (( rc == 0 || rc == 141 )) && return 0
    return 0
  fi
  printf '%s\n' "${text}"
}

# 标准初始化步骤完成回执（紧凑纯 ASCII）
ui_step_done() {
  printf '  %s\n' "$(ui_badge ok "第 $1/$2 步完成：$3")"
}

# 步骤内子阶段轻量分隔行（纯 7-bit ASCII，前留空行）
ui_substep() {
  printf '\n  %s--%s %s%s%s\n' "${C_D}" "${C_0}" "${C_B}" "$1" "${C_0}"
}

# 清爽缩进状态行（纯 7-bit ASCII，用于默认流程减少日志前缀噪点）
ui_ok()   { printf '  %s\n' "$(ui_badge ok "$*")"; }
ui_info() { printf '  %s\n' "$(ui_badge none "$*")"; }

# 需要用户复制执行的单行命令高亮（无色自动降级，保持单行完整可复制）
ui_cmd() { printf '%s%s%s' "${C_C}${C_B}" "$1" "${C_0}"; }

ui_init_caps
# ============ 公共校验器：合法返回 0，非法打印原因返回 1 ============
v_ssh_port() {
  local p="$1"
  [[ "${p}" =~ ^[1-9][0-9]*$ ]]           || { printf '端口须为正整数且不含前导零\n' >&2; return 1; }
  (( 10#${p} >= 1024 && 10#${p} <= 65535 )) || { printf '端口需在 1024-65535\n' >&2; return 1; }
  [[ "$((10#${p}))" != "22" && "$((10#${p}))" != "2222" ]] || { printf '避开常用端口 22/2222\n' >&2; return 1; }
  return 0
}
v_user() {
  [[ "$1" =~ ^[a-z_][a-z0-9_-]{0,31}$ ]] || { printf '用户名不合法（小写字母开头，允许 a-z 0-9 _ -）\n' >&2; return 1; }
  return 0
}
v_ports_list() {
  local s="$1" p
  local -a _ps=()
  [[ -z "${s}" ]] && return 0
  IFS=', ' read -ra _ps <<< "${s}"
  for p in "${_ps[@]}"; do
    [[ -n "${p}" ]] || continue
    [[ "${p}" =~ ^[1-9][0-9]*$ ]] && (( 10#${p} >= 1 && 10#${p} <= 65535 )) || { printf '端口列表含非法项：%s\n' "${p}" >&2; return 1; }
  done
  return 0
}
v_posint() { [[ "$1" =~ ^[1-9][0-9]*$ ]] || { printf '须为正整数\n' >&2; return 1; }; }
v_ipv4() {
  local ip="$1" IFS=. parts p
  [[ "${ip}" =~ ^([0-9]{1,3}\.){3}[0-9]{1,3}$ ]] || return 1
  IFS=. read -r -a parts <<< "${ip}"
  for p in "${parts[@]}"; do
    [[ "${p}" =~ ^(0|[1-9][0-9]{0,2})$ ]] && (( 10#${p} <= 255 )) || return 1
  done
  return 0
}
_ipv6_groups_ok() {
  local has_v4=0 g
  local -a parts=("$@")
  if (( ${#parts[@]} > 0 )) && [[ "${parts[-1]}" == *.* ]]; then
    v_ipv4 "${parts[-1]}" || return 1
    unset 'parts[-1]'
    has_v4=1
  fi
  for g in "${parts[@]}"; do
    [[ "${g}" =~ ^[0-9A-Fa-f]{1,4}$ ]] || return 1
  done
  _IPV6_CNT=$(( ${#parts[@]} + (has_v4 ? 2 : 0) ))
}
v_ipv6() {
  local ip="$1" left right _IPV6_CNT=0
  local -a lparts=() rparts=() all_parts=()
  [[ -n "${ip}" && "${ip}" == *:* && "${ip}" =~ ^[0-9A-Fa-f:.]+$ && "${ip}" != *:::* ]] || return 1
  [[ "${ip}" == :* && "${ip}" != ::* ]] && return 1
  [[ "${ip}" == *: && "${ip}" != *:: ]] && return 1
  if [[ "${ip}" == *::* ]]; then
    left="${ip%%::*}"; right="${ip#*::}"
    [[ "${right}" != *::* && "${left}" != *.* ]] || return 1
    [[ -n "${left}" ]]  && IFS=: read -r -a lparts <<< "${left}"
    [[ -n "${right}" ]] && IFS=: read -r -a rparts <<< "${right}"
    _ipv6_groups_ok "${lparts[@]}" "${rparts[@]}" || return 1
    (( _IPV6_CNT <= 7 ))
  else
    IFS=: read -r -a all_parts <<< "${ip}"
    _ipv6_groups_ok "${all_parts[@]}" || return 1
    (( _IPV6_CNT == 8 ))
  fi
}
v_ip() {
  local ip="$1"
  if v_ipv4 "${ip}" || v_ipv6 "${ip}"; then
    return 0
  fi
  printf 'IP 格式不合法（须为有效 IPv4 如 1.2.3.4 或 IPv6 如 2001:db8::1）\n' >&2
  return 1
}
v_ip_opt() { [[ -z "$1" ]] && return 0; v_ip "$1"; }
v_ip_or_cidr() {
  local entry="$1" addr mask
  [[ -n "${entry}" ]] || { printf '地址不能为空\n' >&2; return 1; }
  if [[ "${entry}" == */* ]]; then
    addr="${entry%%/*}"
    mask="${entry#*/}"
    [[ "${mask}" != */* ]] || { printf 'CIDR 格式非法（仅允许一个 /）：%s\n' "${entry}" >&2; return 1; }
    [[ "${mask}" =~ ^(0|[1-9][0-9]*)$ ]] || { printf 'CIDR 掩码须为非负整数：%s\n' "${mask}" >&2; return 1; }
    if v_ipv4 "${addr}"; then
      (( 10#${mask} >= 0 && 10#${mask} <= 32 )) && return 0
      printf 'IPv4 CIDR 掩码须在 0-32：%s\n' "${entry}" >&2
      return 1
    elif v_ipv6 "${addr}"; then
      (( 10#${mask} >= 0 && 10#${mask} <= 128 )) && return 0
      printf 'IPv6 CIDR 掩码须在 0-128：%s\n' "${entry}" >&2
      return 1
    fi
    printf 'CIDR 地址部分不合法：%s\n' "${entry}" >&2
    return 1
  fi
  if v_ipv4 "${entry}" || v_ipv6 "${entry}"; then
    return 0
  fi
  printf '地址格式不合法（须为有效 IPv4/IPv6 或 CIDR，如 1.2.3.4、10.0.0.0/8、2001:db8::/32）\n' >&2
  return 1
}
v_ip_or_cidr_opt() { [[ -z "$1" ]] && return 0; v_ip_or_cidr "$1"; }
v_ufw_comment_opt() {
  local c="$1"
  [[ -z "${c}" ]] && return 0
  (( ${#c} <= 64 )) || { printf '备注长度不能超过 64 个字符\n' >&2; return 1; }
  if [[ "${c}" == *"'"* || "${c}" == *'"'* || "${c}" == *'\'* || "${c}" == *[[:cntrl:]]* ]]; then
    printf '备注禁止包含引号、反斜杠或控制字符\n' >&2
    return 1
  fi
  return 0
}
v_pubkey() {
  local line
  while IFS= read -r line; do
    [[ -n "${line}" ]] || continue
    [[ "${line}" =~ ^(sk-)?(ssh|ecdsa)- ]] || { printf '公钥应以 ssh-、ecdsa-、sk-ssh- 或 sk-ecdsa- 开头：%s\n' "${line:0:40}" >&2; return 1; }
  done <<< "$1"
  return 0
}
v_github_user() {
  local u="$1"
  [[ "${u}" =~ ^[A-Za-z0-9]([A-Za-z0-9-]{0,37}[A-Za-z0-9])?$ && "${u}" != *--* ]] || {
    printf 'GitHub 用户名不合法（1-39 位字母/数字/连字符，首尾为字母或数字，禁止连续 --）\n' >&2
    return 1
  }
  return 0
}
v_github_user_opt() { [[ -z "$1" ]] && return 0; v_github_user "$1"; }
v_unit_name() {
  [[ -z "$1" ]] && return 0
  [[ "$1" =~ ^[A-Za-z0-9][A-Za-z0-9_.@:-]{0,127}$ ]] || {
    printf '服务单元名不合法（仅允许字母、数字、._@:-，且须以字母或数字开头）\n' >&2
    return 1
  }
  return 0
}
v_scan_path() {
  local p="$1"
  [[ -n "${p}" && "${p}" == /* ]] || { printf '请输入以 / 开头的绝对目录路径\n' >&2; return 1; }
  [[ -d "${p}" ]] || { printf '目录不存在：%s\n' "${p}" >&2; return 1; }
  return 0
}
v_hostname() {
  local h="$1"
  [[ -n "${h}" ]] || { printf '主机名不能为空\n' >&2; return 1; }
  (( ${#h} <= 64 )) || { printf '主机名总长度不能超过 64 个字符\n' >&2; return 1; }
  [[ "${h}" =~ ^([A-Za-z0-9]([A-Za-z0-9-]{0,61}[A-Za-z0-9])?)(\.([A-Za-z0-9]([A-Za-z0-9-]{0,61}[A-Za-z0-9])?))*$ ]] || {
    printf '主机名不合法（遵循 RFC 1123：仅允许字母、数字、连字符和点分标签，禁止首尾连字符、下划线与空格）\n' >&2
    return 1
  }
  return 0
}
v_hostname_opt() { [[ -z "$1" ]] && return 0; v_hostname "$1"; }
v_journal_size() {
  local s="$1" unit num
  [[ "${s}" =~ ^[1-9][0-9]*[MGmg]$ ]] || {
    printf '容量格式须为正整数加 M 或 G（如 100M、200M、1G）\n' >&2
    return 1
  }
  unit="${s: -1}"
  num="${s%?}"
  case "${unit}" in
    M|m)
      (( 10#${num} >= 16 )) || { printf '容量不能低于 16M（避免 journal 无法轮转）\n' >&2; return 1; }
      ;;
    G|g)
      (( 10#${num} >= 1 && 10#${num} <= 1024 )) || { printf 'G 单位容量需在 1G-1024G 之间\n' >&2; return 1; }
      ;;
  esac
  return 0
}
v_journal_size_opt() { [[ -z "$1" ]] && return 0; v_journal_size "$1"; }

# ============ 状态探测：sshd ============
ssh_eff() {   # sshd -T 全量输出；失败输出空串
  local out
  out="$(sshd -T 2>/dev/null)" || true
  printf '%s' "${out}"
}

eff_val() {   # eff_val <ssh_eff 输出> <键名>：取该键生效值，缺失显示「未知」
  local out="$1" key="$2" v
  v="$(printf '%s\n' "${out}" | awk -v k="${key}" 'tolower($1)==k{v=$2} END{print v}')" || true
  printf '%s' "${v:-未知}"
}

sshd_port() {   # sshd_port [ssh_eff输出]：sshd 实际生效端口；读不到输出空串
  # 不用 `awk '/^port /{print $2; exit}'`：awk 提前退出会让 sshd 收到 SIGPIPE（141），
  # 在 set -o pipefail 下整条管道非零 → 赋值失败 → ERR trap 裸奔退出。
  local eff p
  if (( $# > 0 )); then eff="$1"; else eff="$(ssh_eff)"; fi
  [[ -n "${eff}" ]] || { printf ''; return 0; }
  p="$(awk '/^port /{p=$2} END{print p}' <<<"${eff}" | tr -d '\r')" || true
  [[ "${p}" =~ ^[0-9]+$ ]] || { printf ''; return 0; }
  printf '%s' "${p}"
}

sshd_kbd_key() {   # sshd_kbd_key [ssh_eff输出]：按 OpenSSH 版本返回键盘交互认证键名（小写）
  local eff="${1-}"
  if printf '%s\n' "${eff}" | tr -d '\r' | grep -qiE '^kbdinteractiveauthentication[[:space:]]'; then
    printf 'kbdinteractiveauthentication'
  elif printf '%s\n' "${eff}" | tr -d '\r' | grep -qiE '^challengeresponseauthentication[[:space:]]'; then
    printf 'challengeresponseauthentication'
  else
    printf 'kbdinteractiveauthentication'
  fi
}

sshd_kbd_directive() {   # sshd_kbd_directive [ssh_eff输出]：返回 sshd 配置指令名（CamelCase）
  if [[ "$(sshd_kbd_key "${1-}")" == "challengeresponseauthentication" ]]; then
    printf 'ChallengeResponseAuthentication'
  else
    printf 'KbdInteractiveAuthentication'
  fi
}

ip_is_private() {   # ip_is_private <ip>：判断是否为私网/回环/链路本地/CGNAT/ULA 地址（非公网返回 0）
  local ip="${1:-}" low first a b
  [[ -n "${ip}" ]] || return 1
  if v_ipv4 "${ip}" >/dev/null 2>&1; then
    IFS=. read -r a b _ _ <<< "${ip}"
    a=$((10#${a})); b=$((10#${b}))
    (( a == 0 || a == 10 || a == 127 )) && return 0
    (( a == 169 && b == 254 )) && return 0
    (( a == 172 && b >= 16 && b <= 31 )) && return 0
    (( a == 192 && b == 168 )) && return 0
    (( a == 100 && b >= 64 && b <= 127 )) && return 0
    return 1
  fi
  if v_ipv6 "${ip}" >/dev/null 2>&1; then
    low="${ip,,}"
    [[ "${low}" == "::1" || "${low}" == "::" ]] && return 0
    first="${low%%:*}"
    [[ "${first}" =~ ^fe[89ab][0-9a-f]$ ]] && return 0
    [[ "${first}" =~ ^f[cd][0-9a-f]{2}$ ]] && return 0
    return 1
  fi
  return 1
}

detect_connect_host() {   # 纯本地探测 SSH 连接地址（严禁调用外网 API），写入 CONNECT_HOST_DISPLAY / CONNECT_HOST_NOTE
  local ip="" cand="" out=""
  CONNECT_HOST_DISPLAY="<host>"
  CONNECT_HOST_NOTE=""

  if [[ -n "${SSH_CONNECTION:-}" ]]; then
    read -r _ _ cand _ <<< "${SSH_CONNECTION}"
    if v_ip "${cand}" >/dev/null 2>&1; then
      ip="${cand}"
    fi
  fi

  if [[ -z "${ip}" ]] && command -v ip >/dev/null 2>&1; then
    out="$(LC_ALL=C ip -4 route get 1.1.1.1 2>/dev/null | tr -d '\r')" || true
    cand="$(awk '{for(i=1;i<NF;i++) if($i=="src" && !s) s=$(i+1)} END{print s}' <<<"${out}")" || true
    if [[ -n "${cand}" ]] && v_ip "${cand}" >/dev/null 2>&1; then
      ip="${cand}"
    fi
  fi

  if [[ -z "${ip}" ]] && command -v ip >/dev/null 2>&1; then
    out="$(LC_ALL=C ip -o -4 addr show scope global 2>/dev/null | tr -d '\r')" || true
    cand="$(awk '{for(i=1;i<NF;i++) if($i=="inet"){a=$(i+1); sub(/\/.*/,"",a); if(!s) s=a}} END{print s}' <<<"${out}")" || true
    if [[ -n "${cand}" ]] && v_ip "${cand}" >/dev/null 2>&1; then
      ip="${cand}"
    fi
  fi

  if [[ -z "${ip}" ]] && command -v ip >/dev/null 2>&1; then
    out="$(LC_ALL=C ip -6 route get 2606:4700:4700::1111 2>/dev/null | tr -d '\r')" || true
    cand="$(awk '{for(i=1;i<NF;i++) if($i=="src" && !s) s=$(i+1)} END{print s}' <<<"${out}")" || true
    if [[ -n "${cand}" ]] && v_ip "${cand}" >/dev/null 2>&1; then
      ip="${cand}"
    fi
  fi

  if [[ -z "${ip}" ]] && command -v ip >/dev/null 2>&1; then
    out="$(LC_ALL=C ip -o -6 addr show scope global 2>/dev/null | tr -d '\r')" || true
    cand="$(awk '{for(i=1;i<NF;i++) if($i=="inet6"){a=$(i+1); sub(/\/.*/,"",a); if(!s) s=a}} END{print s}' <<<"${out}")" || true
    if [[ -n "${cand}" ]] && v_ip "${cand}" >/dev/null 2>&1; then
      ip="${cand}"
    fi
  fi

  if [[ -z "${ip}" ]]; then
    return 0
  fi
  if ip_is_private "${ip}"; then
    CONNECT_HOST_DISPLAY="<host>"
    CONNECT_HOST_NOTE="检测到本机内网地址 ${ip}，NAT/VPC 机型请将 <host> 替换为云平台公网 IP"
  else
    CONNECT_HOST_DISPLAY="${ip}"
    CONNECT_HOST_NOTE=""
  fi
}

ssh_client_config_snippet() {   # ssh_client_config_snippet <port> <user>：纯本地生成 ~/.ssh/config 片段
  local port="$1" user="${2:-}" alias=""
  [[ -n "${user}" ]] || user="<admin_user>"
  detect_connect_host
  alias="$(sys_hostname)"
  if [[ -z "${alias}" || "${alias}" == "不可用" ]]; then
    alias="my-vps"
  else
    alias="${alias//[^A-Za-z0-9._-]/}"
    [[ -n "${alias}" ]] || alias="my-vps"
  fi
  [[ -n "${CONNECT_HOST_NOTE}" ]] && printf '# 提示：%s\n' "${CONNECT_HOST_NOTE}"
  cat <<EOF
Host ${alias}
  HostName ${CONNECT_HOST_DISPLAY}
  Port ${port}
  User ${user}
  ServerAliveInterval 60
  ServerAliveCountMax 3
  IdentitiesOnly yes
EOF
}

rand_port() { shuf -i 10000-65535 -n 1 2>/dev/null || printf '%s' 54321; }

ss_listen_ports() {   # 监听端口的本地地址列（如 0.0.0.0:2222）
  local out
  out="$(ss -tln 2>/dev/null | awk '{print $4}')" || true
  printf '%s' "${out}"
}

# ============ 状态探测：ufw ============
_ufw_out()           { local out; out="$(LC_ALL=C ufw "$@" 2>/dev/null)" || true; printf '%s' "${out}"; }
fw_status_numbered() { _ufw_out status numbered; }
fw_status_verbose()  { _ufw_out status verbose; }
FW_RAW="" FW_VERB="" FW_ADDED=""
fw_refresh() {
  if ! command -v ufw >/dev/null 2>&1; then FW_RAW=""; FW_VERB=""; FW_ADDED=""; return 0; fi
  FW_RAW="$(fw_status_numbered)"; FW_VERB="$(fw_status_verbose)"
  if [[ "$(fw_state)" == "active" ]]; then FW_ADDED=""; else FW_ADDED="$(fw_added)"; fi
}
fw_first_line() { printf '%s' "${1%%$'\n'*}"; }   # 取首行：代替 `| head -n 1`（head 早退会 SIGPIPE 上游）
_fw_parse_state() {
  command -v ufw >/dev/null 2>&1 || { printf '未安装'; return 0; }
  local s; s="$(sed -n 's/^Status: \(.*\)$/\1/p' <<<"$1")"
  fw_first_line "${s:-未知}"
}
fw_state_quick() { _fw_parse_state "$(_ufw_out status)"; }
fw_state()       { _fw_parse_state "${FW_RAW}"; }
_fw_default_dir() {
  local s; s="$(sed -n "s/^$1/\\1/p" <<<"${FW_VERB}")"
  fw_first_line "${s:-未知}"
}
fw_default_in()  { _fw_default_dir 'Default: \([a-z]*\) (incoming).*'; }
fw_default_out() { _fw_default_dir 'Default: [a-z]* (incoming), \([a-z]*\) (outgoing).*'; }
fw_rule_count()  { local n; n="$(grep -cE '^\[[[:space:]]*[0-9]+\]' <<<"${FW_RAW}" || true)"; printf '%s' "${n:-0}"; }
fw_has_rule() {   # fw_has_rule <端口/协议>：ufw 启用时读 verbose，未启用时读 show added（调用前需 fw_refresh）
  [[ -n "$1" ]] || return 1
  if [[ "$(fw_state)" == "active" ]]; then
    awk -v s="$1" '$1 == s && ($2 == "ALLOW" || $2 == "LIMIT") && $3 != "OUT" && $3 != "FWD" { f=1 } END { exit !f }' <<<"${FW_VERB}"
  else
    local port="${1%%/*}" proto="${1##*/}"
    grep -qE "^ufw (allow|limit) (${1}|from .* to any port ${port} proto ${proto})([[:space:]]+comment[[:space:]]+.*)?\$" <<<"${FW_ADDED}"
  fi
}
_ufw_rule_matches_ssh_port() {   # _ufw_rule_matches_ssh_port <rule_line> <sshp>
  local rule="$1" sshp="$2"
  [[ -n "${rule}" && "${sshp}" =~ ^[0-9]+$ ]] || return 1
  [[ "${rule}" =~ ^${sshp}(/tcp)?([[:space:]]|\(v6\)|$) ]] || return 1
  [[ "${rule}" =~ [[:space:]](ALLOW|LIMIT)[[:space:]] ]] || return 1
  ! [[ "${rule}" =~ [[:space:]](ALLOW|LIMIT)[[:space:]]+(OUT|FWD)([[:space:]]|$) ]]
}
fw_rule_line() {
  local s; s="$(sed -n "s/^\[[[:space:]]*$1\][[:space:]]*//p" <<<"${FW_RAW}")"
  fw_first_line "${s}"
}

# ============ 状态探测：用户 / sudo / 公钥 ============
user_home() { getent passwd "$1" | cut -d: -f6; }
user_gid()  { id -g "$1"; }
user_exists() { id -u "$1" >/dev/null 2>&1; }   # 不打印 id 的报错；账号不存在返回 1
user_is_nonroot() {   # user_is_nonroot <用户>：管理员账号不得是 UID 0
  local uid
  uid="$(id -u "$1" 2>/dev/null)" || return 1
  [[ "${uid}" =~ ^[0-9]+$ ]] && (( uid > 0 ))
}
add_nonroot_user() {   # 兼容 Debian 13 (trixie) 移除 --gecos 改用 --comment；禁用交互式 passwd，由调用方统一设密
  local help_out
  help_out="$(adduser --help 2>&1)" || true
  if grep -q -- '--comment' <<<"${help_out}"; then
    adduser --disabled-password --comment "" "$1"
  else
    adduser --disabled-password --gecos "" "$1"
  fi
}


human_users() {   # 可登录普通用户（UID 1000..59999 且 shell 可用）
  local u uid shell
  while IFS=: read -r u _ uid _ _ _ shell; do
    shell="${shell%$'\r'}"
    [[ "${uid}" =~ ^[0-9]+$ ]] || continue
    (( uid >= 1000 && uid < 60000 )) || continue
    [[ "${shell}" == */nologin || "${shell}" == */false ]] && continue
    printf '%s\n' "${u}"
  done < <(getent passwd 2>/dev/null || true)
}

_human_cands_print() {
  local i=1 c
  ui_box_top "系统现有可登录用户"
  if (( ${#@} > 0 )); then
    for c in "$@"; do ui_box_item "${i}" "${c}"; i=$((i + 1)); done
  else
    ui_box_line "${C_D}（无）${C_0}"
  fi
  ui_box_end
}

admin_from_allowusers() {   # 有效 AllowUsers 中「唯一且存在的非 root 用户」；否则输出空
  local entries tok u
  local -a users=()
  entries="$(ssh_allowusers_entries "${1-}")"
  [[ -n "${entries}" ]] || return 0
  while IFS= read -r tok; do
    [[ -n "${tok}" ]] || continue
    u="${tok%%@*}"
    [[ -n "${u}" ]] && users+=("${u}")
  done <<< "${entries}"
  (( ${#users[@]} == 1 )) && user_is_nonroot "${users[0]}" && printf '%s' "${users[0]}"
  return 0
}

auto_detect_admin() {   # 仅只读探测：未指定或账号失效时尝试从 AllowUsers 回填 ADMIN_USER
  local auto_u
  if [[ -n "${ADMIN_USER}" ]] && user_exists "${ADMIN_USER}" && user_is_nonroot "${ADMIN_USER}"; then return 0; fi
  auto_u="$(admin_from_allowusers "${1-}")"
  [[ -n "${auto_u}" ]] && ADMIN_USER="${auto_u}"
  return 0
}

ssh_root_only_allowusers() {   # 当前有效 AllowUsers 只列 root（可带 @host）
  local entries tok u has_u=0
  entries="$(ssh_allowusers_entries)"
  [[ -n "${entries}" ]] || return 1
  while IFS= read -r tok; do
    [[ -n "${tok}" ]] || continue
    has_u=1; u="${tok%%@*}"
    [[ "${u}" == "root" ]] || return 1
  done <<< "${entries}"
  (( has_u ))
}

select_admin_user() {
  local u new_u
  local -a cands=()
  mapfile -t cands < <(human_users | LC_ALL=C sort)
  ui_box_top "选择管理员用户"
  ui_box_line "${C_D}系统现有可登录用户${C_0}"
  ui_box_item 0 "创建新用户"
  if (( ${#cands[@]} > 0 )); then
    local i=1 c; for c in "${cands[@]}"; do ui_box_item "${i}" "${c}"; i=$((i + 1)); done
  else
    ui_box_line "${C_D}（无）${C_0}"
  fi
  ui_box_end
  while :; do
    read -rp "管理员用户（输入编号）（回车=取消）: " u || die "输入中断"
    [[ -n "${u}" ]] || return 1
    if [[ "${u}" =~ ^[0-9]+$ ]]; then
      if (( 10#${u} == 0 )); then
        while :; do
          read -rp "新用户名（必填）: " new_u || die "输入中断"
          v_user "${new_u}" >/dev/null 2>&1 || { warn "用户名不合法，请重新输入"; continue; }
          if user_exists "${new_u}"; then warn "用户 ${new_u} 已存在，请从上面的已有用户列表选择"; break; fi
          ADMIN_USER="${new_u}"; log "账号 ${new_u} 尚不存在：稍后按提示创建"; return 0
        done
        continue
      fi
      if (( ${#cands[@]} > 0 )) && (( 10#${u} >= 1 && 10#${u} <= ${#cands[@]} )); then
        ADMIN_USER="${cands[10#${u} - 1]}"; return 0
      fi
      warn "无效编号：请输入 0-${#cands[@]}"; continue
    fi
    warn "无效输入：请输入用户编号"
  done
}

resolve_admin_user() {
  local u
  local -a cands=()
  if [[ -n "${ADMIN_USER}" ]] && user_exists "${ADMIN_USER}"; then
    user_is_nonroot "${ADMIN_USER}" && return 0
    warn "root（UID 0）不能作为管理员账号；请选择或创建非 root 用户"
    ADMIN_USER=""
  fi
  [[ "${1-}" == "--allow-new" ]] && { select_admin_user --allow-new; return $?; }

  u="$(admin_from_allowusers)"
  if [[ -n "${u}" ]]; then
    ADMIN_USER="${u}"; log "从 sshd 有效 AllowUsers 取到管理员账号：${ADMIN_USER}"; return 0
  fi
  mapfile -t cands < <(human_users | LC_ALL=C sort)
  _human_cands_print "${cands[@]}"
  while :; do
    read -rp "管理员用户名（输入编号或用户名）（回车=暂不指定）: " u || die "输入中断"
    [[ -n "${u}" ]] || { warn "未指定管理员账号：本页面的写操作都会被拒绝"; return 1; }
    if [[ "${u}" =~ ^[0-9]+$ ]]; then
      if (( ${#cands[@]} > 0 )) && (( 10#${u} >= 1 && 10#${u} <= ${#cands[@]} )); then
        ADMIN_USER="${cands[10#${u} - 1]}"; return 0
      fi
      warn "无效编号：请输入 1-${#cands[@]}，或用户名"
    elif v_user "${u}" >/dev/null 2>&1; then
      if user_exists "${u}"; then
        user_is_nonroot "${u}" || { warn "root（UID 0）不能作为管理员账号，请选择或创建非 root 用户"; continue; }
        ADMIN_USER="${u}"; return 0
      fi
      warn "用户 ${u} 不存在：请在本菜单选 1 创建，或重新输入已有用户名"
    else
      warn "无效输入：请输入 1-${#cands[@]} 的编号，或合法用户名（小写字母开头）"
    fi
  done
}

need_admin() {   # 写操作前置：管理员账号必须已确定且存在
  if [[ -z "${ADMIN_USER}" ]]; then
    die_action "未确定管理员账号：请先在本菜单选 1 指定用户"
    return 1
  fi
  if ! user_exists "${ADMIN_USER}"; then
    die_action "用户 ${ADMIN_USER} 不存在：请先在本菜单选 1 创建（或改用已有账号）"
    return 1
  fi
  return 0
}

SUDOERS_D_DIR="${SUDOERS_D_DIR:-/etc/sudoers.d}"

user_in_sudo_group() {   # user_in_sudo_group <用户>：是否在 sudo 组中
  local g groups_str
  local -a groups=()
  groups_str="$(id -nG "$1" 2>/dev/null | tr -d '\r')" || return 1
  read -ra groups <<< "${groups_str}"
  for g in "${groups[@]}"; do
    [[ "${g}" == "sudo" ]] && return 0
  done
  return 1
}

ssh_allowusers_entries() {   # 从 ssh_eff 输出提取 allowusers 条目（每行一个，含 @host）
  local eff="${1-}"
  [[ -n "${eff}" ]] || eff="$(ssh_eff)"
  [[ -n "${eff}" ]] || return 0
  awk 'tolower($1)=="allowusers"{for(i=2;i<=NF;i++) print $i}' <<<"${eff}" | tr -d '\r'
}

ssh_allowusers_has_directive() {   # ssh_eff 中是否配置了 allowusers 指令
  local eff="${1-}"
  [[ -n "${eff}" ]] || return 1
  awk 'tolower($1)=="allowusers"{found=1} END{exit !found}' <<<"${eff}"
}

user_allowusers_matched_tokens() {   # user_allowusers_matched_tokens <用户> [ssh_eff输出]
  local target="$1" eff="${2-}" entries tok u
  local -a matched_tokens=()
  [[ -n "${eff}" ]] || eff="$(ssh_eff)"
  [[ -n "${eff}" ]] || return 0
  entries="$(ssh_allowusers_entries "${eff}")"
  [[ -n "${entries}" ]] || return 0
  while IFS= read -r tok; do
    [[ -n "${tok}" ]] || continue
    u="${tok%%@*}"
    [[ "${u}" == "${target}" ]] && matched_tokens+=("${tok}")
  done <<< "${entries}"
  (( ${#matched_tokens[@]} > 0 )) && printf '%s' "${matched_tokens[*]}"
  return 0
}

user_in_allowusers() {   # user_in_allowusers <用户> [ssh_eff输出]
  local m
  m="$(user_allowusers_matched_tokens "$1" "${2-}")"
  [[ -n "${m}" ]]
}

is_sole_allowusers_nonroot() {   # 目标用户是否为 sshd AllowUsers 中唯一存在的非 root 用户
  local target="$1" eff="${2-}" entries tok u seen=""
  local -a uniq=()
  [[ -n "${eff}" ]] || eff="$(ssh_eff)"
  [[ -n "${eff}" ]] || return 1
  entries="$(ssh_allowusers_entries "${eff}")"
  [[ -n "${entries}" ]] || return 1
  while IFS= read -r tok; do
    [[ -n "${tok}" ]] || continue
    u="${tok%%@*}"
    [[ -n "${u}" && "${u}" != "root" ]] || continue
    user_is_nonroot "${u}" || continue
    if [[ " ${seen} " != *" ${u} "* ]]; then
      seen+=" ${u}"
      uniq+=("${u}")
    fi
  done <<< "${entries}"
  (( ${#uniq[@]} == 1 )) && [[ "${uniq[0]}" == "${target}" ]]
}

is_current_operator_user() {   # 综合检查 SUDO_USER / logname / who 判断是否为当前登录操作用户
  local target="$1" ln="" wm="" who_all=""
  [[ -n "${target}" ]] || return 1
  if [[ -n "${SUDO_USER:-}" && "${SUDO_USER}" == "${target}" ]]; then
    return 0
  fi
  ln="$(logname 2>/dev/null | tr -d '\r')" || true
  if [[ -n "${ln}" && "${ln}" == "${target}" ]]; then
    return 0
  fi
  wm="$(who -m 2>/dev/null | awk 'NR==1{print $1}' | tr -d '\r')" || true
  if [[ -n "${wm}" && "${wm}" == "${target}" ]]; then
    return 0
  fi
  who_all="$(who 2>/dev/null | awk '{print $1}' | tr -d '\r')" || true
  if [[ -n "${who_all}" ]] && grep -Fxq -- "${target}" <<<"${who_all}"; then
    return 0
  fi
  return 1
}

pw_state() {   # P / L / NP / 未知
  local s
  s="$(passwd -S "$1" 2>/dev/null | awk '{print $2}')" || true
  printf '%s' "${s:-未知}"
}

sudo_state() {   # yes / no / unknown —— 用有效权限查询，不用文件存在性推断
  local u="$1" out rc=0
  command -v sudo >/dev/null 2>&1 || { printf 'unknown'; return 0; }
  out="$(LC_ALL=C sudo -l -U "${u}" 2>&1)" || rc=$?
  if [[ "${rc}" -ne 0 ]]; then
    if grep -q 'may not run sudo' <<<"${out}"; then printf 'no'; return 0; fi
    printf 'unknown'; return 0
  fi
  if grep -qE '^[[:space:]]+\(.*\)[[:space:]]+.*NOPASSWD:' <<<"${out}"; then
    printf 'yes'
  else
    printf 'no'
  fi
}

user_ak_path() {   # user_ak_path <用户>：authorized_keys 路径；账号不存在或无主目录时输出空
  local u="$1" h
  [[ -n "${u}" ]] || { printf ''; return 0; }
  user_exists "${u}" || { printf ''; return 0; }
  h="$(user_home "${u}")" || true
  [[ -n "${h}" && -d "${h}" ]] || { printf ''; return 0; }
  printf '%s/.ssh/authorized_keys' "${h}"
}

user_ak_count() {   # user_ak_count <用户>：authorized_keys 中的有效公钥行数
  local ak n
  ak="$(user_ak_path "$1")"
  [[ -n "${ak}" && -f "${ak}" ]] || { printf '0'; return 0; }
  n="$(grep -cE '^(sk-)?(ssh|ecdsa)-' "${ak}" || true)"
  printf '%s' "${n:-0}"
}

ak_path()  { user_ak_path "${ADMIN_USER}"; }
ak_count() { user_ak_count "${ADMIN_USER}"; }

_ak_abort() {
  local ak_target="${2:-${AK_TMP%.*}}"
  rm -f -- "${AK_TMP}"
  AK_TMP=""
  audit_log "authorized_keys_write" "${ak_target}" "fail" "reason=$1"
  die_action "$1"
  return 1
}

ak_write_lines() {   # 用 AK_LINES 原子替换 authorized_keys（保留属主与 700/600 权限）
  local u="${ADMIN_USER}" h gid ak tmp
  user_exists "${u}" || { audit_log "authorized_keys_write" "${u}" "fail" "user_missing"; die_action "用户 ${u} 不存在，无法写 authorized_keys"; return 1; }
  h="$(user_home "${u}")" || true
  [[ -n "${h}" && -d "${h}" ]] || { audit_log "authorized_keys_write" "${u}" "fail" "home_missing"; die_action "无法解析 ${u} 的主目录"; return 1; }
  gid="$(user_gid "${u}")"
  ak="${h}/.ssh/authorized_keys"
  { mkdir -p "${h}/.ssh" && chmod 700 "${h}/.ssh"; } || { audit_log "authorized_keys_write" "${ak}" "fail" "ssh_dir_failed"; die_action "无法准备 ${h}/.ssh（检查目录属主与权限）"; return 1; }
  tmp="${ak}.tmp.$$"; AK_TMP="${tmp}"
  install -m 600 -o "${u}" -g "${gid}" /dev/null "${tmp}" || { _ak_abort "无法在 ${h}/.ssh 创建临时文件（检查属主与权限）" "${ak}"; return 1; }
  if (( ${#AK_LINES[@]} > 0 )); then
    printf '%s\n' "${AK_LINES[@]}" > "${tmp}" || { _ak_abort "写入临时公钥文件失败" "${ak}"; return 1; }
  fi
  { chown "${u}:${gid}" "${tmp}" && chmod 600 "${tmp}" && mv -f "${tmp}" "${ak}"; } || { _ak_abort "替换 ${ak} 失败（临时文件已清理）" "${ak}"; return 1; }
  AK_TMP=""
  chown "${u}:${gid}" "${h}/.ssh" "${ak}" 2>/dev/null || true
  chmod 700 "${h}/.ssh"
  chmod 600 "${ak}"
  audit_log "authorized_keys_write" "${ak}" "ok" "user=${u}"
}

# ============ 状态探测：fail2ban ============
f2b_installed() { command -v fail2ban-client >/dev/null 2>&1; }

_ini_val() {   # _ini_val <文件> <[节]> <键>：不用 exit 以防 SIGPIPE
  local f="$1" sec="$2" k="$3" v=""
  [[ -f "${f}" ]] || { printf ''; return 0; }
  v="$(awk -v s="${sec}" -v k="${k}" '
    /^[[:space:]]*\[/ { t=$0; gsub(/^[[:space:]]+|[[:space:]]+$/,"",t); in_s=(t==s); next }
    in_s && $0 ~ /^[[:space:]]*[^#;[:space:]]+[[:space:]]*=/ {
      p=index($0,"="); key=substr($0,1,p-1); val=substr($0,p+1)
      gsub(/^[[:space:]]+|[[:space:]]+$/,"",key); gsub(/^[[:space:]]+|[[:space:]]+$/,"",val)
      if (key==k) v=val
    }
    END { print v }
  ' "${f}" 2>/dev/null | tr -d '\r')" || true
  printf '%s' "${v}"
}

_ini_has_section() {   # _ini_has_section <文件> <[节]>
  local f="$1" sec="$2"
  [[ -f "${f}" ]] || return 1
  awk -v s="${sec}" '
    /^[[:space:]]*\[/ { t=$0; gsub(/^[[:space:]]+|[[:space:]]+$/,"",t); if (t==s) { found=1; exit 0 } }
    END { exit (found ? 0 : 1) }
  ' "${f}" 2>/dev/null
}

f2b_dropin_path() {
  if [[ -n "${JAIL_DROPIN:-}" ]]; then
    printf '%s' "${JAIL_DROPIN}"
  else
    printf '%s/jail.d/99-1804-sshd.local' "$(dirname -- "${JAIL}")"
  fi
}

f2b_active_conf_file() {   # 优先返回 drop-in，其次回退老机器 jail.local
  local dp
  dp="$(f2b_dropin_path)"
  if [[ -f "${dp}" ]]; then
    printf '%s' "${dp}"
  elif [[ -f "${JAIL}" ]]; then
    printf '%s' "${JAIL}"
  fi
}

f2b_has_legacy_sshd() {   # drop-in 尚不存在且老机器 jail.local 含 [sshd] 段时返回 0
  local dp
  dp="$(f2b_dropin_path)"
  [[ ! -f "${dp}" ]] && _ini_has_section "${JAIL}" "[sshd]"
}

jail_val() {   # 优先读取 drop-in [sshd]，缺失时回退老机器 jail.local [sshd]
  local dp v=""
  dp="$(f2b_dropin_path)"
  if [[ -f "${dp}" ]]; then
    v="$(_ini_val "${dp}" "[sshd]" "$1")"
  fi
  if [[ -z "${v}" && -f "${JAIL}" ]]; then
    v="$(_ini_val "${JAIL}" "[sshd]" "$1")"
  fi
  printf '%s' "${v}"
}

f2b_status_raw() {   # `fail2ban-client status sshd` 原始输出；未就绪输出空串
  local out
  out="$(fail2ban-client status sshd 2>/dev/null)" || true
  printf '%s' "${out}"
}

f2b_banned_ips() {   # 从 f2b_status_raw 提取 Banned IP list 全部 IP（每行一个）
  local raw list tok
  raw="$(f2b_status_raw)"
  [[ -n "${raw}" ]] || return 0
  list="$(awk -F'Banned IP list:' 'NF>=2{sub(/\r$/,"",$2); print $2}' <<<"${raw}" | tr '\r' ' ')" || true
  for tok in ${list}; do
    [[ -n "${tok}" ]] && printf '%s\n' "${tok}"
  done
}

f2b_banaction() {   # 优先查询 fail2ban 运行态 actions/banaction，回退配置，最后兜底
  local out="" val=""
  if f2b_installed; then
    out="$(fail2ban-client get sshd actions 2>/dev/null | tr -d '\r')" || true
    if [[ -n "${out}" && "${out}" != *"Status for the jail:"* && "${out}" != *"ERROR"* && "${out}" != *"Sorry"* && "${out}" != *"Total banned:"* && "${out}" != *"Currently failed:"* ]]; then
      val="$(awk '
        /following actions:/ { sub(/.*following actions:[[:space:]]*/, ""); if ($0 != "") out = (out == "" ? $0 : out ", " $0); next }
        /^[[:space:]]*$/ { next }
        { gsub(/^[[:space:]]+|[[:space:]]+$/, ""); out = (out == "" ? $0 : out ", " $0) }
        END { print out }
      ' <<<"${out}")" || true
      if [[ -n "${val}" ]]; then printf '%s' "${val}"; return 0; fi
    fi
    out="$(fail2ban-client get sshd banaction 2>/dev/null | tr -d '\r')" || true
    if [[ -n "${out}" && "${out}" != *"Status for the jail:"* && "${out}" != *"ERROR"* && "${out}" != *"Sorry"* && "${out}" != *"Total banned:"* && "${out}" != *"Currently failed:"* ]]; then
      val="$(awk 'NF{line=$0} END{gsub(/^[[:space:]]+|[[:space:]]+$/,"",line); print line}' <<<"${out}")" || true
      if [[ -n "${val}" ]]; then printf '%s' "${val}"; return 0; fi
    fi
  fi
  val="$(jail_val banaction)"
  if [[ -n "${val}" ]]; then printf '%s' "${val}"; else printf '默认（未显式指定）'; fi
}

f2b_param() {   # f2b_param <键> <默认值>：优先 drop-in/jail.local，否则用默认
  local v
  v="$(jail_val "$1")"
  if [[ -n "${v}" ]]; then printf '%s' "${v}"; else printf '%s' "$2"; fi
}

f2b_ignoreip_tokens() {   # 从 [sshd] 提取 ignoreip 条目（每行一个）
  local raw tok
  raw="$(jail_val ignoreip)"
  raw="${raw//,/ }"
  for tok in ${raw}; do
    [[ -n "${tok}" ]] && printf '%s\n' "${tok}"
  done
}

# ============ 状态探测：其他 ============
_sysctl_val() { local v; v="$(sysctl -n "$1" 2>/dev/null | tr -d '\r')" || true; printf '%s' "${v:-未知}"; }
swap_active()    { [[ -n "$(swapon --show 2>/dev/null)" ]]; }
swap_summary()   { local s; s="$(LC_ALL=C free -h 2>/dev/null | awk '/^Swap:/{print $2}')" || true; [[ -z "${s}" || "${s}" == "0B" || "${s}" == "0" ]] && printf '未启用' || printf '%s' "${s}"; }
swappiness_now() { _sysctl_val vm.swappiness; }
RESOLV_CONF="${RESOLV_CONF:-/etc/resolv.conf}"
bbr_cc()         { _sysctl_val net.ipv4.tcp_congestion_control; }
bbr_qdisc()      { _sysctl_val net.core.default_qdisc; }
bbr_kernel_supported() {   # bbr_kernel_supported [--load]：只读探测；传 --load 时尝试 modprobe tcp_bbr 并复查
  local load_mod=0 avail=""
  [[ "${1:-}" == "--load" ]] && load_mod=1
  avail="$(sysctl -n net.ipv4.tcp_available_congestion_control 2>/dev/null | tr -d '\r')" || true
  [[ " ${avail} " == *" bbr "* ]] && return 0
  if command -v modprobe >/dev/null 2>&1; then
    if (( load_mod )); then
      if modprobe tcp_bbr >/dev/null 2>&1 || modprobe -n tcp_bbr >/dev/null 2>&1; then
        avail="$(sysctl -n net.ipv4.tcp_available_congestion_control 2>/dev/null | tr -d '\r')" || true
        [[ " ${avail} " == *" bbr "* ]] && return 0
      fi
    else
      modprobe -n tcp_bbr >/dev/null 2>&1 && return 0
    fi
  fi
  return 1
}
gai_ipv4_preferred() {
  [[ -f "${GAI_CONF}" ]] || return 1
  awk '{ sub(/#.*/,""); if ($1=="precedence" && $2=="::ffff:0:0/96" && $3=="100") f=1 } END { exit !f }' "${GAI_CONF}" 2>/dev/null
}
gai_state() { gai_ipv4_preferred && printf 'IPv4 优先' || printf 'IPv6 优先（系统默认）'; }
ua_enabled() {
  [[ -f "${UA_FILE}" ]] || return 1
  grep -qE '^[[:space:]]*APT::Periodic::Update-Package-Lists "[1-9]' "${UA_FILE}" || return 1
  grep -qE '^[[:space:]]*APT::Periodic::Unattended-Upgrade "[1-9]' "${UA_FILE}" || return 1
  return 0
}
ua_state() { if ua_enabled; then printf '已启用'; else printf '未启用'; fi; }
ua_clean_file_path() {
  if [[ -n "${UA_CLEAN_FILE:-}" ]]; then
    printf '%s' "${UA_CLEAN_FILE}"
  else
    printf '%s/51unattended-upgrades-1804' "$(dirname -- "${UA_FILE}")"
  fi
}
_ua_file_has_cleanup() {
  local f="$1"
  [[ -f "${f}" ]] || return 1
  grep -qE '^[[:space:]]*Unattended-Upgrade::Remove-Unused-Kernel-Packages[[:space:]]+"true";' "${f}" || return 1
  grep -qE '^[[:space:]]*Unattended-Upgrade::Remove-Unused-Dependencies[[:space:]]+"true";' "${f}" || return 1
  return 0
}
ua_cleanup_enabled() {
  local cf base50
  cf="$(ua_clean_file_path)"
  _ua_file_has_cleanup "${cf}" && return 0
  base50="$(dirname -- "${UA_FILE}")/50unattended-upgrades"
  _ua_file_has_cleanup "${base50}" && return 0
  return 1
}
APT_SOURCES_DIR="${APT_SOURCES_DIR:-/etc/apt}"
apt_source_files() {
  local f
  [[ -f "${APT_SOURCES_DIR}/sources.list" ]] && printf '%s\n' "${APT_SOURCES_DIR}/sources.list"
  if [[ -d "${APT_SOURCES_DIR}/sources.list.d" ]]; then
    for f in "${APT_SOURCES_DIR}/sources.list.d"/*.list "${APT_SOURCES_DIR}/sources.list.d"/*.sources; do
      [[ -f "${f}" ]] && printf '%s\n' "${f}"
    done
  fi
}
apt_active_sources_summary() {
  local f url seen=""
  local -a urls=()
  while IFS= read -r f; do
    [[ -n "${f}" && -r "${f}" ]] || continue
    if [[ "${f}" == *.sources ]]; then
      while IFS= read -r url; do
        [[ -n "${url}" ]] || continue
        if [[ "${seen}" != *"|${url}|"* ]]; then seen+="|${url}|"; urls+=("${url}"); fi
      done < <(awk '
        BEGIN { RS = "" }
        {
          n = split($0, lines, /\n/)
          enabled = 1
          delete stanza_urls
          uc = 0
          for (li = 1; li <= n; li++) {
            line = lines[li]
            sub(/\r$/, "", line)
            sub(/#.*$/, "", line)
            if (tolower(line) ~ /^[[:space:]]*enabled[[:space:]]*:[[:space:]]*no[[:space:]]*$/) {
              enabled = 0
            } else if (tolower(line) ~ /^[[:space:]]*uris[[:space:]]*:/) {
              sub(/^[[:space:]]*[^:]+:[[:space:]]*/, "", line)
              m = split(line, parts, /[[:space:]]+/)
              for (pi = 1; pi <= m; pi++) if (parts[pi] != "") stanza_urls[++uc] = parts[pi]
            }
          }
          if (enabled) for (pi = 1; pi <= uc; pi++) print stanza_urls[pi]
        }
      ' "${f}" 2>/dev/null || true)
    else
      while IFS= read -r url; do
        [[ -n "${url}" ]] || continue
        if [[ "${seen}" != *"|${url}|"* ]]; then seen+="|${url}|"; urls+=("${url}"); fi
      done < <(awk '
        { sub(/\r$/, ""); sub(/#.*$/, "") }
        $1 == "deb" || $1 == "deb-src" {
          for (i = 2; i <= NF; i++) {
            if ($i ~ /^\[/) {
              while (i <= NF && $i !~ /\]$/) i++
              continue
            }
            if ($i != "") { print $i; break }
          }
        }
      ' "${f}" 2>/dev/null || true)
    fi
  done < <(apt_source_files)
  (( ${#urls[@]} > 0 )) && printf '%s\n' "${urls[@]}"
  return 0
}
apt_sources_connectivity_summary() {
  local first_url="" u=""
  while IFS= read -r u; do
    if [[ "${u}" == http://* || "${u}" == https://* ]]; then
      first_url="${u}"
      break
    fi
  done < <(apt_active_sources_summary)
  if [[ -z "${first_url}" ]]; then
    printf '不可用（未检测到 http/https 源）'
    return 0
  fi
  if ! command -v curl >/dev/null 2>&1; then
    printf '不可用（缺少 curl）'
    return 0
  fi
  if curl -fsSI --connect-timeout 2 --max-time 3 "${first_url}" >/dev/null 2>&1; then
    printf '可访问（%s）' "${first_url}"
  else
    printf '超时或不可达（%s）' "${first_url}"
  fi
  return 0
}
CLOUD_CFG_DIR="${CLOUD_CFG_DIR:-/etc/cloud}"
cloud_init_overwrites_hostname() {
  local main_cfg="${CLOUD_CFG_DIR}/cloud.cfg" f val="" last_val=""
  local -a cfg_files=() dropins=()
  [[ -f "${main_cfg}" ]] || return 1
  cfg_files+=("${main_cfg}")
  if [[ -d "${CLOUD_CFG_DIR}/cloud.cfg.d" ]]; then
    mapfile -t dropins < <(find "${CLOUD_CFG_DIR}/cloud.cfg.d" -maxdepth 1 -type f -name '*.cfg' 2>/dev/null | LC_ALL=C sort || true)
    (( ${#dropins[@]} > 0 )) && cfg_files+=("${dropins[@]}")
  fi
  for f in "${cfg_files[@]}"; do
    [[ -r "${f}" ]] || continue
    val="$(awk '
      { sub(/\r$/, ""); sub(/#.*$/, "") }
      /^[[:space:]]*preserve_hostname[[:space:]]*:/ {
        sub(/^[[:space:]]*preserve_hostname[[:space:]]*:[[:space:]]*/, "")
        gsub(/^["'\'']|["'\'']$/, "")
        gsub(/^[[:space:]]+|[[:space:]]+$/, "")
        v = tolower($0)
      }
      END { print v }
    ' "${f}" 2>/dev/null)" || true
    [[ -n "${val}" ]] && last_val="${val}"
  done
  [[ "${last_val}" == "true" ]] && return 1
  return 0
}
ntp_active() {
  local out
  out="$(LC_ALL=C timedatectl 2>/dev/null)" || true
  grep -q 'NTP service: active' <<<"${out}"
}
ntp_synced() {
  local out
  out="$(LC_ALL=C timedatectl 2>/dev/null)" || true
  grep -qE '(System clock|NTP) synchronized: yes' <<<"${out}"
}
sys_clock_now() {
  date '+%Y-%m-%d %H:%M:%S %Z' 2>/dev/null || printf '不可用'
}
ntp_detect_service() {
  local svc
  command -v systemctl >/dev/null 2>&1 || return 0
  for svc in chrony chronyd ntpsec ntp systemd-timesyncd; do
    if systemctl is-active --quiet "${svc}" 2>/dev/null \
       || systemctl is-enabled "${svc}" >/dev/null 2>&1 \
       || systemctl cat "${svc}" >/dev/null 2>&1; then
      printf '%s' "${svc}"
      return 0
    fi
  done
  return 0
}
journald_limit_val() { _ini_val "${JOURNALD_LIMIT_CONF}" "[Journal]" "SystemMaxUse"; }
journald_disk_usage() {
  local out="" u=""
  if ! command -v journalctl >/dev/null 2>&1 || ! systemd_present; then
    printf '不可用'
    return 0
  fi
  out="$(LC_ALL=C journalctl --disk-usage 2>/dev/null)" || true
  out="${out//$'\r'/}"
  [[ -n "${out}" ]] || { printf '不可用'; return 0; }
  u="$(awk '{for(i=1;i<=NF;i++) if($i=="up" && i<NF && u=="") u=$(i+1)} END{print u}' <<<"${out}")" || true
  printf '%s' "${u:-${out%%$'\n'*}}"
}
cur_tz() {
  local out
  out="$(timedatectl show -p Timezone --value 2>/dev/null)" || true
  printf '%s' "${out:-未知}"
}
timezone_valid() {   # timezone_valid <时区>：只接受 timedatectl 声明的时区
  local zones
  [[ -n "$1" ]] || return 1
  zones="$(timedatectl list-timezones 2>/dev/null)" || return 1
  grep -Fxq -- "$1" <<<"${zones}"
}
v_timezone() {
  [[ -n "$1" ]] || { printf '时区不能为空\n' >&2; return 1; }
  timezone_valid "$1" || { printf '系统不支持该时区（不在 timedatectl list-timezones 中）：%s\n' "$1" >&2; return 1; }
  return 0
}
v_timezone_opt() { [[ -z "$1" ]] && return 0; v_timezone "$1"; }

apt_pending_count() {
  local out n
  out="$(DEBIAN_FRONTEND=noninteractive apt-get -s full-upgrade 2>/dev/null)" || true
  n="$(grep -cE '^(Inst|Remv) ' <<<"${out}" || true)"
  printf '%s' "${n:-0}"
}

# ============ 状态探测：Docker ============
DOCKER_KEYRING="${DOCKER_KEYRING:-/etc/apt/keyrings/docker.asc}"
DOCKER_APT_LIST="${DOCKER_APT_LIST:-/etc/apt/sources.list.d/docker.list}"
DOCKER_DAEMON_JSON="${DOCKER_DAEMON_JSON:-/etc/docker/daemon.json}"
DOCKER_DOWNLOAD_BASE="${DOCKER_DOWNLOAD_BASE:-https://download.docker.com/linux}"

_os_release_val() {   # _os_release_val <KEY>：从 OS_RELEASE_FILE 读取键值（兼容打桩测试）
  local key="$1" f="${OS_RELEASE_FILE:-/etc/os-release}" v=""
  [[ -r "${f}" ]] || { printf ''; return 0; }
  v="$(awk -F= -v k="${key}" '$1==k{val=substr($0,length(k)+2)} END{print val}' "${f}" 2>/dev/null | tr -d '\r')" || true
  v="${v#\"}"; v="${v%\"}"
  v="${v#\'}"; v="${v%\'}"
  printf '%s' "${v}"
}

docker_log_rotation_state() {   # 只读解析 ${DOCKER_DAEMON_JSON} 中的 log-driver / max-size / max-file
  local parsed="" drv="" ms="" mf="" trimmed=""
  local -a parts=()
  [[ -f "${DOCKER_DAEMON_JSON}" ]] || { printf '未配置（默认不限制）'; return 0; }
  if command -v jq >/dev/null 2>&1; then
    if ! jq -e 'type == "object"' "${DOCKER_DAEMON_JSON}" >/dev/null 2>&1; then
      printf '配置文件 JSON 语法非法'
      return 0
    fi
    parsed="$(jq -r '(.["log-driver"] // ""), (if (.["log-opts"] | type) == "object" then (.["log-opts"]["max-size"] // "") else "" end), (if (.["log-opts"] | type) == "object" then (.["log-opts"]["max-file"] // "") else "" end)' "${DOCKER_DAEMON_JSON}" 2>/dev/null | tr -d '\r')" || true
    mapfile -t parts <<< "${parsed}"
    drv="${parts[0]:-}"; ms="${parts[1]:-}"; mf="${parts[2]:-}"
  elif command -v python3 >/dev/null 2>&1; then
    if ! parsed="$(python3 -c '
import json, sys
try:
    with open(sys.argv[1], "r", encoding="utf-8") as fh:
        data = json.load(fh)
    if not isinstance(data, dict):
        sys.exit(2)
except Exception:
    sys.exit(1)
opts = data.get("log-opts")
if not isinstance(opts, dict):
    opts = {}
drv = "" if data.get("log-driver") is None else str(data.get("log-driver"))
ms = "" if opts.get("max-size") is None else str(opts.get("max-size"))
mf = "" if opts.get("max-file") is None else str(opts.get("max-file"))
print(drv)
print(ms)
print(mf)
' "${DOCKER_DAEMON_JSON}" 2>/dev/null | tr -d '\r')"; then
      printf '配置文件 JSON 语法非法'
      return 0
    fi
    mapfile -t parts <<< "${parsed}"
    drv="${parts[0]:-}"; ms="${parts[1]:-}"; mf="${parts[2]:-}"
  else
    trimmed="$(tr -d '[:space:]' < "${DOCKER_DAEMON_JSON}" 2>/dev/null || true)"
    if [[ -z "${trimmed}" || "${trimmed}" == "{}" ]]; then
      printf '未配置（默认不限制）'
    else
      printf '已存在（需 jq/python3 解析）'
    fi
    return 0
  fi

  if [[ -n "${ms}" || -n "${mf}" ]]; then
    printf '%s（max-size=%s, max-file=%s）' "${drv:-json-file}" "${ms:-未设}" "${mf:-未设}"
  elif [[ -n "${drv}" ]]; then
    printf '%s（未限制大小/份数）' "${drv}"
  else
    printf '未配置（默认不限制）'
  fi
}

docker_state() {
  local ver="" svc="" st_txt
  command -v docker >/dev/null 2>&1 || { printf '未安装'; return 0; }
  ver="$(docker --version 2>/dev/null | tr -d '\r' | sed -n 's/^Docker version \([^,]*\).*/\1/p')" || true
  ver="${ver%%$'\n'*}"
  if command -v systemctl >/dev/null 2>&1 && systemd_present; then
    svc="$(systemctl is-active docker 2>/dev/null | tr -d '\r')" || true
    svc="${svc%%$'\n'*}"
    case "${svc}" in
      active) st_txt="运行中" ;;
      "")     st_txt="状态未知" ;;
      *)      st_txt="${svc}" ;;
    esac
  else
    docker info >/dev/null 2>&1 && st_txt="运行中" || st_txt="非 systemd/未运行"
  fi
  printf '已安装（%s，%s）' "${ver:-版本未知}" "${st_txt}"
}

# ============ 状态探测：本机只读概览 ============
OS_RELEASE_FILE="${OS_RELEASE_FILE:-/etc/os-release}"
PROC_CPUINFO="${PROC_CPUINFO:-/proc/cpuinfo}"
PROC_LOADAVG="${PROC_LOADAVG:-/proc/loadavg}"
PROC_UPTIME="${PROC_UPTIME:-/proc/uptime}"
PROC_NET_DEV="${PROC_NET_DEV:-/proc/net/dev}"

sys_hostname() {
  local h=""
  if command -v hostname >/dev/null 2>&1; then h="$(hostname 2>/dev/null | tr -d '\r')" || true
  elif [[ -r /proc/sys/kernel/hostname ]]; then read -r h < /proc/sys/kernel/hostname 2>/dev/null || true; h="${h%$'\r'}"; fi
  printf '%s' "${h:-不可用}"
}
sys_os_pretty() {
  local v=""
  [[ -r "${OS_RELEASE_FILE}" ]] && v="$(awk '/^PRETTY_NAME=/{sub(/^PRETTY_NAME=/,""); gsub(/^"|"$/,""); v=$0} END{print v}' "${OS_RELEASE_FILE}" 2>/dev/null | tr -d '\r')" || true
  printf '%s' "${v:-不可用}"
}
_sys_uname() { local v=""; command -v uname >/dev/null 2>&1 && v="$(uname "$1" 2>/dev/null | tr -d '\r')" || true; printf '%s' "${v:-不可用}"; }
sys_kernel() { _sys_uname -r; }
sys_arch()   { _sys_uname -m; }
sys_cpu_model() {
  local m="" lscpu_out="" part=""
  [[ -r "${PROC_CPUINFO}" ]] && m="$(awk -F':[[:space:]]*' '/^(model name|Model|Processor)[[:space:]]*:/{if(!m) m=$2} END{print m}' "${PROC_CPUINFO}" 2>/dev/null | tr -d '\r')" || true
  if [[ -z "${m}" ]] && command -v lscpu >/dev/null 2>&1; then
    lscpu_out="$(LC_ALL=C lscpu 2>/dev/null | tr -d '\r')" || true
    m="$(awk -F':[[:space:]]*' '/^Model name[[:space:]]*:/{sub(/^[[:space:]]+/,"",$2); sub(/[[:space:]]+$/,"",$2); if($2!="" && $2!="-" && !m) m=$2} END{print m}' <<<"${lscpu_out}")" || true
  fi
  if [[ -z "${m}" && -r "${PROC_CPUINFO}" ]]; then
    part="$(awk -F':[[:space:]]*' '/^CPU part[[:space:]]*:/{sub(/^[[:space:]]+/,"",$2); sub(/[[:space:]]+$/,"",$2); if($2!="" && !p) p=$2} END{print p}' "${PROC_CPUINFO}" 2>/dev/null | tr -d '\r')" || true
    [[ -n "${part}" ]] && m="ARM (part ${part})"
  fi
  printf '%s' "${m:-不可用}"
}
sys_cpu_cores() {
  local c=""
  command -v nproc >/dev/null 2>&1 && c="$(nproc 2>/dev/null | tr -d '\r')" || true
  if [[ -z "${c}" && -r "${PROC_CPUINFO}" ]]; then
    c="$(grep -cE '^processor[[:space:]]*:' "${PROC_CPUINFO}" 2>/dev/null || true)"
    [[ "${c}" == "0" ]] && c=""
  fi
  printf '%s' "${c:-不可用}"
}
sys_loadavg() {
  local l=""
  [[ -r "${PROC_LOADAVG}" ]] && l="$(awk 'NF>=3 && !done {printf "%s, %s, %s (1/5/15m)", $1, $2, $3; done=1}' "${PROC_LOADAVG}" 2>/dev/null | tr -d '\r')" || true
  printf '%s' "${l:-不可用}"
}
sys_uptime() {
  local raw="" sec d h m
  [[ -r "${PROC_UPTIME}" ]] || { printf '不可用'; return 0; }
  read -r raw _ < "${PROC_UPTIME}" 2>/dev/null || true
  sec="${raw%%.*}"; sec="${sec%$'\r'}"
  [[ "${sec}" =~ ^[0-9]+$ ]] || { printf '不可用'; return 0; }
  d=$(( sec / 86400 )); h=$(( (sec % 86400) / 3600 )); m=$(( (sec % 3600) / 60 ))
  if (( d > 0 )); then printf '%d 天 %d 小时 %d 分钟' "${d}" "${h}" "${m}"
  elif (( h > 0 )); then printf '%d 小时 %d 分钟' "${h}" "${m}"
  else printf '%d 分钟' "${m}"; fi
}
_sys_free_line() {
  local out line=""
  command -v free >/dev/null 2>&1 || { printf '不可用'; return 0; }
  out="$(LC_ALL=C free -m 2>/dev/null)" || true
  line="$(awk "$1" <<<"${out}" | tr -d '\r')" || true
  printf '%s' "${line:-不可用}"
}
sys_mem_summary() {
  _sys_free_line '/^Mem:/{ if (NF >= 7) printf "总计 %s MiB / 已用 %s MiB / 可用 %s MiB", $2, $3, $7; else if (NF >= 4) printf "总计 %s MiB / 已用 %s MiB / 空闲 %s MiB", $2, $3, $4; }'
}
sys_swap_mem_summary() {
  _sys_free_line '/^Swap:/{ if ($2+0 == 0) printf "未启用 (0 MiB)"; else printf "总计 %s MiB / 已用 %s MiB / 空闲 %s MiB", $2, $3, $4; }'
}

sys_disk_usage() {
  local out lines=""
  command -v df >/dev/null 2>&1 || { printf '不可用'; return 0; }
  out="$(LC_ALL=C df -h 2>/dev/null)" || true
  lines="$(awk '
    NR == 1 { next }
    NF == 1 { prev = $1; next }
    {
      if (prev != "") {
        fs = prev; sz = $1; used = $2; pct = $4; mnt = $5; prev = ""
      } else {
        fs = $1; sz = $2; used = $3; pct = $5; mnt = $6
      }
      if (mnt == "/" || (fs !~ /^(tmpfs|devtmpfs|udev|efivarfs|squashfs|cgmfs|cgroup)/ && mnt !~ /^\/(dev|proc|sys|run)(\/|$)/)) {
        if (sz != "" && pct != "" && mnt != "") {
          printf "%-20s %s / %s (%s) -> %s\n", fs, used, sz, pct, mnt
        }
      }
    }
  ' <<<"${out}" | tr -d '\r')" || true
  printf '%s' "${lines:-不可用}"
}

sys_net_addrs() {
  local out lines=""
  command -v ip >/dev/null 2>&1 || { printf '不可用'; return 0; }
  out="$(LC_ALL=C ip -br addr 2>/dev/null)" || true
  lines="$(awk '$1 != "lo" && NF >= 2 {print}' <<<"${out}" | tr -d '\r')" || true
  if [[ -n "${lines}" ]]; then
    printf '%s' "${lines}"
  elif [[ -n "${out}" ]]; then
    printf '%s' "${out}"
  else
    printf '不可用'
  fi
}

sys_net_traffic() {
  local lines=""
  [[ -r "${PROC_NET_DEV}" ]] || { printf '不可用'; return 0; }
  lines="$(awk '
    function human(b,   u, i) {
      split("B KiB MiB GiB TiB", u, " ")
      i = 1
      while (b >= 1024 && i < 5) { b /= 1024; i++ }
      if (i == 1) return sprintf("%d %s", b, u[i])
      return sprintf("%.2f %s", b, u[i])
    }
    NR > 2 {
      sub(/:/, " ", $0)
      if ($1 == "" || $1 == "lo" || NF < 10) next
      printf "%-12s 收 %s / 发 %s\n", $1, human($2+0), human($10+0)
    }
  ' "${PROC_NET_DEV}" 2>/dev/null | tr -d '\r')" || true
  printf '%s' "${lines:-不可用}"
}

sys_listen_ports() {
  local out=""
  command -v ss >/dev/null 2>&1 || { printf '不可用'; return 0; }
  out="$(LC_ALL=C ss -tulnp 2>/dev/null | tr -d '\r')" || true
  printf '%s' "${out:-不可用}"
}

# ============ 状态探测：只读排障（菜单 9） ============
CRON_D_DIR="${CRON_D_DIR:-/etc/cron.d}"
SYSTEMD_UNIT_DIR="${SYSTEMD_UNIT_DIR:-/etc/systemd/system}"

_need_systemd_msg() {
  command -v systemctl >/dev/null 2>&1 && systemd_present && return 0
  printf '不可用（未检测到运行中的 systemd）'
  return 1
}

diag_failed_units() {
  local out="" rc=0
  _need_systemd_msg || return 0
  out="$(LC_ALL=C systemctl --failed --no-pager 2>/dev/null)" || rc=$?
  out="${out//$'\r'/}"
  if (( rc != 0 )) && [[ -z "${out}" ]]; then printf '不可用（systemctl --failed 查询失败）'; return 0; fi
  if [[ -z "${out}" || "${out}" == *"0 loaded units listed"* ]]; then printf '无失败单元'; return 0; fi
  printf '%s' "${out}"
}

diag_key_services() {
  local svc st en line lines="" sock_st ntp_svc="" seen="" spec opt_svc opt_bin unit_out=""
  _need_systemd_msg || return 0
  local -a svcs=(ssh)
  sock_st="$(LC_ALL=C systemctl is-active ssh.socket 2>/dev/null | tr -d '\r')" || true
  [[ "${sock_st%%$'\n'*}" == "active" ]] && svcs+=(ssh.socket)
  unit_out="$(LC_ALL=C systemctl cat sshd 2>/dev/null | tr -d '\r')" || true
  if [[ -n "${unit_out}" ]]; then
    st="$(LC_ALL=C systemctl is-active sshd 2>/dev/null | tr -d '\r')" || true
    [[ "${st%%$'\n'*}" == "active" ]] && svcs+=(sshd)
  fi
  svcs+=(ufw fail2ban unattended-upgrades cron)
  unit_out="$(LC_ALL=C systemctl cat apt-daily-upgrade.timer 2>/dev/null | tr -d '\r')" || true
  [[ -n "${unit_out}" ]] && svcs+=(apt-daily-upgrade.timer)
  ntp_svc="$(ntp_detect_service)"
  if [[ -n "${ntp_svc}" ]]; then
    unit_out="$(LC_ALL=C systemctl cat "${ntp_svc}" 2>/dev/null | tr -d '\r')" || true
    if [[ -n "${unit_out}" ]] || systemctl is-active --quiet "${ntp_svc}" 2>/dev/null; then
      svcs+=("${ntp_svc}")
    fi
  fi
  for spec in \
    "docker:docker" \
    "containerd:containerd" \
    "nginx:nginx" \
    "caddy:caddy" \
    "postgresql:psql" \
    "mariadb:mariadbd" \
    "mysql:mysqld" \
    "redis-server:redis-server"; do
    opt_svc="${spec%%:*}"
    opt_bin="${spec#*:}"
    unit_out="$(LC_ALL=C systemctl cat "${opt_svc}" 2>/dev/null | tr -d '\r')" || true
    if [[ -n "${unit_out}" ]] || command -v "${opt_bin}" >/dev/null 2>&1; then
      svcs+=("${opt_svc}")
    fi
  done
  for svc in "${svcs[@]}"; do
    [[ " ${seen} " == *" ${svc} "* ]] && continue
    seen+=" ${svc}"
    st="$(LC_ALL=C systemctl is-active "${svc}" 2>/dev/null | tr -d '\r')" || true
    en="$(LC_ALL=C systemctl is-enabled "${svc}" 2>/dev/null | tr -d '\r')" || true
    printf -v line '%-24s active=%-10s enabled=%s' "${svc}" "${st%%$'\n'*}" "${en%%$'\n'*}"
    lines+="${line}"$'\n'
  done
  printf '%s' "${lines%$'\n'}"
}

_diag_last_cmd() {
  local cmd="$1" re="$2" empty_msg="$3" out="" lines=""
  command -v "${cmd}" >/dev/null 2>&1 || { printf '不可用（缺少 %s 命令）' "${cmd}"; return 0; }
  out="$(LC_ALL=C "${cmd}" -n 10 2>/dev/null | tr -d '\r')" || true
  lines="$(grep -vE "${re}" <<<"${out}" || true)"
  [[ -n "${lines}" ]] && printf '%s' "${lines}" || printf '%s' "${empty_msg}"
}
diag_last_logins()    { _diag_last_cmd last  '^(wtmp begins|[[:space:]]*$)' '无近期登录记录'; }
diag_lastb_failures() { _diag_last_cmd lastb '^(btmp begins|[[:space:]]*$)' '无失败登录记录（或 /var/log/btmp 不可用）'; }

diag_ssh_auth_journal() {
  local raw="" matched=""
  if ! command -v journalctl >/dev/null 2>&1 || ! systemd_present; then
    printf '不可用（未检测到运行中的 systemd 或 journalctl）'; return 0
  fi
  raw="$(LC_ALL=C journalctl -u ssh -u sshd -n 200 --no-pager 2>/dev/null | tr -d '\r')" || true
  [[ -n "${raw}" ]] || { printf '无 SSH 服务日志记录'; return 0; }
  matched="$(grep -iE 'Failed password|Invalid user|Connection closed by authenticating user|Disconnected from authenticating user|maximum authentication attempts|authentication failure' <<<"${raw}" | tail -n 15 || true)"
  [[ -n "${matched}" ]] && printf '%s' "${matched}" || printf '近期无 SSH 认证失败日志'
}

diag_du_top() {
  local target="$1" raw="" sorted="" top=""
  command -v du >/dev/null 2>&1 || { printf '不可用（缺少 du 命令）'; return 0; }
  raw="$(LC_ALL=C du -x -h -d 1 "${target}" 2>/dev/null | tr -d '\r')" || true
  [[ -n "${raw}" ]] || { printf '无统计结果（%s）' "${target}"; return 0; }
  sorted="$(LC_ALL=C sort -hr <<<"${raw}" 2>/dev/null)" || sorted="${raw}"
  top="$(awk 'NR <= 20 { print }' <<<"${sorted}")" || true
  printf '%s' "${top:-无统计结果}"
}

diag_timers() {
  local out=""
  _need_systemd_msg || return 0
  out="$(LC_ALL=C systemctl list-timers --all --no-pager 2>/dev/null | tr -d '\r')" || true
  [[ -n "${out}" ]] && printf '%s' "${out}" || printf '无 systemd timer 记录'
}

diag_user_crontab() {
  local u="$1" out="" rc=0 active=""
  command -v crontab >/dev/null 2>&1 || { printf '不可用（缺少 crontab 命令）'; return 0; }
  out="$(LC_ALL=C crontab -u "${u}" -l 2>&1)" || rc=$?
  out="${out//$'\r'/}"
  if (( rc != 0 )); then
    [[ "${out}" == *"no crontab for"* ]] && printf '无 crontab 条目' || printf '不可用或无权限（%s）' "${out:-exit ${rc}}"
    return 0
  fi
  active="$(grep -vE '^[[:space:]]*(#|$)' <<<"${out}" || true)"
  [[ -n "${active}" ]] && printf '%s' "${active}" || printf '无有效任务条目（仅注释或空行）'
}

diag_cron_d() {
  local files="" f active out=""
  [[ -d "${CRON_D_DIR}" ]] || { printf '目录不存在（%s）' "${CRON_D_DIR}"; return 0; }
  files="$(find "${CRON_D_DIR}" -maxdepth 1 -type f ! -name '.*' 2>/dev/null | LC_ALL=C sort)" || true
  [[ -n "${files}" ]] || { printf '无定时任务文件'; return 0; }
  while IFS= read -r f; do
    [[ -n "${f}" ]] || continue
    active="$(grep -vE '^[[:space:]]*(#|$)' "${f}" 2>/dev/null | tr -d '\r' || true)"
    out+="[$(basename "${f}")]${active:+$'\n'}${active:- （无有效任务行）}"$'\n'
  done <<< "${files}"
  printf '%s' "${out%$'\n'}"
}

_diag_top_ps() {
  local sort_key="$1" full_cols="$2" short_cols="$3" out=""
  command -v ps >/dev/null 2>&1 || { printf '不可用（缺少 ps 命令）'; return 0; }
  out="$(LC_ALL=C ps -eo "${full_cols}" --sort="${sort_key}" 2>/dev/null | tr -d '\r')" || true
  [[ -n "${out}" ]] || out="$(LC_ALL=C ps -eo "${short_cols}" 2>/dev/null | tr -d '\r')" || true
  [[ -n "${out}" ]] || out="$(LC_ALL=C ps aux 2>/dev/null | tr -d '\r')" || true
  [[ -n "${out}" ]] || { printf '不可用（ps 查询失败或无输出）'; return 0; }
  awk 'NR <= 11 { print }' <<<"${out}"
}
diag_top_mem() { _diag_top_ps "-%mem" "pid,user,%mem,%cpu,rss,comm" "pid,user,%mem,%cpu,comm"; }
diag_top_cpu() { _diag_top_ps "-%cpu" "pid,user,%cpu,%mem,time,comm" "pid,user,%cpu,%mem,comm"; }

_diag_oom_filter() {
  local raw="$1" src="$2" matched
  matched="$(grep -iE 'Out of memory|Killed process|oom-killer|invoked oom-killer|oom_reaper' <<<"${raw}" || true)"
  if [[ -n "${matched}" ]]; then
    awk '{a[NR]=$0} END{s=NR-19; if(s<1) s=1; for(i=s;i<=NR;i++) print a[i]}' <<<"${matched}"
  else
    printf '近期无 OOM Killer 记录（来源：%s）' "${src}"
  fi
}

diag_oom_events() {
  local raw="" rc=0
  if command -v journalctl >/dev/null 2>&1 && systemd_present; then
    raw="$(LC_ALL=C journalctl -k -n 500 --no-pager 2>/dev/null | tr -d '\r')" || rc=$?
    if (( rc == 0 )) && [[ -n "${raw}" ]]; then _diag_oom_filter "${raw}" "journalctl -k"; return 0; fi
  fi
  if command -v dmesg >/dev/null 2>&1; then
    rc=0; raw="$(LC_ALL=C dmesg -T 2>/dev/null)" || rc=$?
    if (( rc != 0 )) || [[ -z "${raw}" ]]; then rc=0; raw="$(LC_ALL=C dmesg 2>/dev/null)" || rc=$?; fi
    raw="${raw//$'\r'/}"
    if (( rc != 0 )) && [[ -z "${raw}" ]]; then printf '不可用（dmesg 无权限或查询失败）'; return 0; fi
    [[ -n "${raw}" ]] || { printf '无内核环形缓冲区记录（来源：dmesg）'; return 0; }
    _diag_oom_filter "${raw}" "dmesg"
    return 0
  fi
  printf '不可用（缺少 journalctl 与 dmesg）'
}

# ============ 状态探测：公网端口、特权账号与自动更新审计（纯本地只读） ============
UA_STAMP_FILE="${UA_STAMP_FILE:-/var/lib/apt/periodic/upgrade-stamp}"
UA_LOG_FILE="${UA_LOG_FILE:-/var/log/unattended-upgrades/unattended-upgrades.log}"

diag_public_ports() {   # diag_public_ports [ssh_port]：解析 ss -tulnp 非回环监听端口，标注 Docker 绕过风险
  local ssh_port="${1:-}" out="" lines=""
  command -v ss >/dev/null 2>&1 || { printf '不可用（缺少 ss 命令）'; return 0; }
  out="$(LC_ALL=C ss -tulnp 2>/dev/null | tr -d '\r')" || true
  [[ -n "${out}" ]] || { printf '无'; return 0; }
  lines="$(awk -v sp="${ssh_port}" '
    ($1 == "tcp" && $2 == "LISTEN") || ($1 == "udp" && $2 == "UNCONN") {
      loc = $5
      idx = 0
      for (i = length(loc); i >= 1; i--) {
        if (substr(loc, i, 1) == ":") { idx = i; break }
      }
      if (idx == 0) next
      host = substr(loc, 1, idx - 1)
      port = substr(loc, idx + 1)
      if (host ~ /^127\./ || host == "::1" || host == "[::1]" || host ~ /%lo$/) next
      if (sp != "" && $1 == "tcp" && port == sp) next
      proc = ""
      for (i = 7; i <= NF; i++) proc = (proc == "" ? $i : proc " " $i)
      tag = ""
      if (proc ~ /docker-proxy|dockerd/) tag = " [!] Docker 映射端口可能绕过 UFW"
      if (proc != "") printf "%s %s %s%s\n", $1, loc, proc, tag
      else printf "%s %s%s\n", $1, loc, tag
    }
  ' <<<"${out}")" || true
  [[ -n "${lines}" ]] && printf '%s' "${lines}" || printf '无'
}

diag_extra_uid0_users() {   # 从 getent passwd 返回除 root 外 UID 为 0 的账号列表（每行一个）
  local raw=""
  command -v getent >/dev/null 2>&1 || return 0
  raw="$(getent passwd 2>/dev/null | tr -d '\r')" || true
  [[ -n "${raw}" ]] || return 0
  awk -F: '$3 == 0 && $1 != "root" && $1 != "" { print $1 }' <<<"${raw}" || true
}

diag_privileged_accounts() {   # 汇总 UID 0、sudo 组成员与 NOPASSWD 有效账号
  local pw_raw="" grp_raw="" grp_rc=0 grp_members="" u f base seen=""
  local -a uid0_list=() sudo_list=() cands=() nopw_list=()
  if command -v getent >/dev/null 2>&1; then
    pw_raw="$(getent passwd 2>/dev/null | tr -d '\r')" || true
    if [[ -n "${pw_raw}" ]]; then
      while IFS= read -r u; do
        [[ -n "${u}" ]] && uid0_list+=("${u}")
      done < <(awk -F: '$3 == 0 && $1 != "" { print $1 }' <<<"${pw_raw}" || true)
    fi
    grp_raw="$(getent group sudo 2>/dev/null | tr -d '\r')" || grp_rc=$?
  else
    grp_rc=1
  fi
  if (( grp_rc == 0 )) && [[ -n "${grp_raw}" ]]; then
    grp_members="$(cut -d: -f4 <<<"${grp_raw}")"
    grp_members="${grp_members//,/ }"
    for u in ${grp_members}; do
      [[ -n "${u}" ]] && sudo_list+=("${u}")
    done
  else
    while IFS= read -r u; do
      [[ -n "${u}" ]] && user_in_sudo_group "${u}" && sudo_list+=("${u}")
    done < <(human_users)
  fi

  for u in "${sudo_list[@]}"; do
    [[ -n "${u}" && "${u}" != "root" ]] || continue
    if [[ " ${seen} " != *" ${u} "* ]]; then
      seen+=" ${u}"; cands+=("${u}")
    fi
  done
  if [[ -d "${SUDOERS_D_DIR}" ]]; then
    for f in "${SUDOERS_D_DIR}"/*; do
      [[ -f "${f}" ]] || continue
      base="$(basename "${f}")"
      [[ "${base}" != "README" && "${base}" != "root" ]] || continue
      v_user "${base}" >/dev/null 2>&1 || continue
      user_exists "${base}" || continue
      if [[ " ${seen} " != *" ${base} "* ]]; then
        seen+=" ${base}"; cands+=("${base}")
      fi
    done
  fi
  for u in "${cands[@]}"; do
    [[ "$(sudo_state "${u}")" == "yes" ]] && nopw_list+=("${u}")
  done

  printf 'UID 0 账号：%s\n' "${uid0_list[*]:-未知}"
  printf 'sudo 组成员：%s\n' "${sudo_list[*]:-无}"
  printf 'NOPASSWD 有效账号：%s' "${nopw_list[*]:-无}"
}

diag_ua_recent_status() {   # 只读检查自动安全更新近期执行状态（零外网调用）
  local show_out="" unit_summary="" stamp_mtime="" last_log=""
  local -a parts=()
  if command -v systemctl >/dev/null 2>&1 && systemd_present; then
    show_out="$(LC_ALL=C systemctl show -p LastTriggerUSec -p Result apt-daily-upgrade.timer apt-daily-upgrade.service 2>/dev/null | tr -d '\r')" || true
    if [[ -n "${show_out}" ]]; then
      unit_summary="$(awk '
        BEGIN { idx=1; names[1]="apt-daily-upgrade.timer"; names[2]="apt-daily-upgrade.service"; trig=""; res="" }
        function flush() {
          if (trig == "n/a" || trig == "0") trig = ""
          if (trig != "" || res != "") {
            s = names[idx] ":"
            if (trig != "") s = s " LastTrigger=" trig
            if (res != "")  s = s " Result=" res
            out = (out == "" ? s : out "; " s)
          }
          idx++; trig=""; res=""
        }
        /^$/ { flush(); next }
        /^LastTriggerUSec=/ { trig = substr($0, 17); next }
        /^Result=/ { res = substr($0, 8); next }
        END { flush(); print out }
      ' <<<"${show_out}")" || true
      [[ -n "${unit_summary}" ]] && parts+=("${unit_summary}")
    fi
  fi
  if [[ -e "${UA_STAMP_FILE}" ]]; then
    stamp_mtime="$(date -r "${UA_STAMP_FILE}" '+%Y-%m-%d %H:%M:%S' 2>/dev/null | tr -d '\r')" || true
    [[ -n "${stamp_mtime}" ]] && parts+=("upgrade-stamp: ${stamp_mtime}")
  fi
  if [[ -r "${UA_LOG_FILE}" ]]; then
    last_log="$(awk '
      { sub(/\r$/, "") }
      /^[0-9]{4}-[0-9]{2}-[0-9]{2}/ { d = $0 }
      NF { last = $0 }
      END { print (d != "" ? d : last) }
    ' "${UA_LOG_FILE}" 2>/dev/null)" || true
    [[ -n "${last_log}" ]] && parts+=("日志末条: ${last_log}")
  fi
  if (( ${#parts[@]} == 0 )); then
    printf '无近期执行记录'
  else
    local i out=""
    for i in "${!parts[@]}"; do
      out+="${out:+；}${parts[i]}"
    done
    printf '%s' "${out}"
  fi
}

# ============ 状态探测：只读备份中心（菜单 9） ============
HOSTS_FILE="${HOSTS_FILE:-/etc/hosts}"
HOSTNAME_FILE="${HOSTNAME_FILE:-/etc/hostname}"
LOCALTIME_FILE="${LOCALTIME_FILE:-/etc/localtime}"
JOURNALD_LIMIT_CONF="${JOURNALD_LIMIT_CONF:-/etc/systemd/journald.conf.d/99-limit.conf}"

hosts_has_hostname() {
  local h="${1:-}"
  [[ -n "${h}" && "${h}" != "不可用" && -r "${HOSTS_FILE}" ]] || return 1
  awk -v target="${h}" '
    {
      sub(/\r$/, "")
      sub(/#.*$/, "")
      if ($0 ~ /^[[:space:]]*$/) next
      if ($1 !~ /^(127\.[0-9]+\.[0-9]+\.[0-9]+|::1)$/) next
      for (i = 2; i <= NF; i++) {
        if ($i == target) { found = 1; exit 0 }
      }
    }
    END { exit (found ? 0 : 1) }
  ' "${HOSTS_FILE}" 2>/dev/null
}

bk_list_dirs() { _bk_dirs -r; }

bk_list_files() {
  local dir="$1"
  [[ -d "${dir}" ]] || return 0
  find "${dir}" -mindepth 1 -maxdepth 1 \( -type f -o -type l \) ! -name '.*.path' 2>/dev/null | LC_ALL=C sort || true
}

_bk_base_name() {   # _bk_base_name <bak_file>：去掉路径及末尾同秒顺延编号 .[0-9]+
  local b
  b="$(basename -- "$1")"
  if [[ "${b}" =~ ^(.+)\.[0-9]+$ ]]; then
    printf '%s' "${BASH_REMATCH[1]}"
  else
    printf '%s' "${b}"
  fi
}

bk_target_path() {
  local bak_file="$1" base canon meta_path
  meta_path="$(_bk_read_meta_path "${bak_file}")"
  if [[ -n "${meta_path}" ]]; then
    printf '%s' "${meta_path}"
    return 0
  fi
  base="$(basename "${bak_file}")"
  canon="$(_bk_base_name "${bak_file}")"
  case "${canon}" in
    01-hardening.conf) printf '%s' "${HARD}" ;;
    sshd_config)       printf '%s' "${SSHD_CFG}" ;;
    jail.local)        printf '%s' "${JAIL}" ;;
    99-1804-sshd.local) printf '%s' "$(f2b_dropin_path)" ;;
    20auto-upgrades)   printf '%s' "${UA_FILE}" ;;
    51unattended-upgrades-1804) printf '%s' "$(ua_clean_file_path)" ;;
    fstab)             printf '%s' "${SWAP_FSTAB:-/etc/fstab}" ;;
    99-swappiness.conf) printf '%s' "${SWAP_SYSCTL_CONF:-/etc/sysctl.d/99-swappiness.conf}" ;;
    99-bbr.conf)       printf '%s' "${BBR_CONF:-/etc/sysctl.d/99-bbr.conf}" ;;
    daemon.json)       printf '%s' "${DOCKER_DAEMON_JSON:-/etc/docker/daemon.json}" ;;
    gai.conf)          printf '%s' "${GAI_CONF:-/etc/gai.conf}" ;;
    localtime)         printf '%s' "${LOCALTIME_FILE:-/etc/localtime}" ;;
    hosts)             printf '%s' "${HOSTS_FILE:-/etc/hosts}" ;;
    99-limit.conf)     printf '%s' "${JOURNALD_LIMIT_CONF:-/etc/systemd/journald.conf.d/99-limit.conf}" ;;
    authorized_keys)   printf '' ;;
    *)
      if [[ -e "${SUDOERS_D_DIR}/${base}" ]] || { v_user "${base}" >/dev/null 2>&1 && grep -qE 'NOPASSWD:|ALL=\(ALL\)' "${bak_file}" 2>/dev/null; }; then
        printf '%s/%s' "${SUDOERS_D_DIR}" "${base}"
      else
        printf ''
      fi
      ;;
  esac
}

bk_is_restorable() {   # bk_is_restorable <bak_file>：仅白名单常规文件且目标路径可解析时返回 0
  local bak_file="$1" canon live_file
  [[ -f "${bak_file}" && ! -L "${bak_file}" ]] || return 1
  canon="$(_bk_base_name "${bak_file}")"
  case "${canon}" in
    01-hardening.conf|jail.local|99-1804-sshd.local|99-limit.conf|99-swappiness.conf|gai.conf|hosts|20auto-upgrades|51unattended-upgrades-1804|99-bbr.conf|daemon.json) ;;
    *) return 1 ;;
  esac
  live_file="$(bk_target_path "${bak_file}")"
  [[ -n "${live_file}" ]]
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
# ============ 模块 2：系统更新与基础工具 ============
APT_UPDATED=0
# 进程内轻量缓存待升级包计数（绝不落盘；写包操作或手动刷新后失效）
APT_PENDING_CACHE=""
APT_PENDING_CACHED=0

apt_pending_invalidate() {
  APT_PENDING_CACHE=""
  APT_PENDING_CACHED=0
}

apt_pending_cached() {
  if (( ! APT_PENDING_CACHED )) || [[ ! "${APT_PENDING_CACHE}" =~ ^[0-9]+$ ]]; then
    APT_PENDING_CACHE="$(apt_pending_count)"
    APT_PENDING_CACHED=1
  fi
  printf '%s' "${APT_PENDING_CACHE}"
}

apt_list_has_index() {
  compgen -G "/var/lib/apt/lists/*_Packages*" >/dev/null 2>&1 \
    || compgen -G "/var/lib/apt/lists/*_InRelease" >/dev/null 2>&1 \
    || compgen -G "/var/lib/apt/lists/*_Release" >/dev/null 2>&1
}

apt_install_pkgs() {   # apt_install_pkgs <pkg...>: 缺索引或安装失败时自动刷新索引一次，支持单独运行
  if (( ! APT_UPDATED )) && ! apt_list_has_index; then
    log "检测到本地 apt 索引为空，先刷新索引"
    apt_update_index || return 1
  fi
  if apt_run install -y -- "$@"; then
    return 0
  fi
  if (( ! APT_UPDATED )); then
    warn "安装失败，尝试先刷新 apt 索引后重试"
    apt_update_index || return 1
    apt_run install -y -- "$@" && return 0
  fi
  return 1
}

install_missing_base() {
  local miss
  miss="$(missing_pkgs ${BASE})"
  [[ -n "${miss}" ]] || { ui_ok "必要包已全部安装（已满足）"; return 0; }
  printf '  缺少必要包：%s\n\n' "${miss}"
  ask_yesno "确认安装以上必要包？" y || { log "已取消安装必要包"; return 1; }
  log "安装缺失包：${miss}"
  # shellcheck disable=SC2086
  apt_install_pkgs ${miss} || { die_action "安装失败：${miss}（检查网络/源后重试）"; return 1; }
  apt_pending_invalidate
}

ua_configure_cleanup() {
  local cf
  cf="$(ua_clean_file_path)"
  if ua_cleanup_enabled; then
    ui_ok "自动更新旧内核与无用依赖清理：已满足，跳过写入"
    return 0
  fi
  if ! ask_yesno "同时开启自动更新旧内核与无用依赖清理（写入独立片段 ${cf}）？" y; then
    ui_info "已跳过旧内核与无用依赖自动清理配置"
    return 0
  fi
  printf 'Unattended-Upgrade::Remove-Unused-Kernel-Packages "true";\nUnattended-Upgrade::Remove-Unused-Dependencies "true";\n' \
    | atomic_write_file "${cf}" 644 || return 1
  if ua_cleanup_enabled; then
    ui_ok "已启用自动更新旧内核与无用依赖清理（${cf}）"
  else
    warn "写入 ${cf} 后复查未通过，请手动检查"
    return 1
  fi
}

ua_enable() {
  if ua_enabled; then
    ui_ok "自动安全更新：已满足，跳过写入"
  else
    printf 'APT::Periodic::Update-Package-Lists "1";\nAPT::Periodic::Unattended-Upgrade "1";\n' \
      | atomic_write_file "${UA_FILE}" 644 || return 1
    ui_ok "自动安全更新已启用（${UA_FILE}）"
  fi
  systemctl enable --now apt-daily.timer apt-daily-upgrade.timer >/dev/null 2>&1 || \
    warn "apt-daily 定时器启用失败，请手动检查：systemctl status apt-daily.timer"
  ua_configure_cleanup || warn "旧内核与无用依赖清理配置未完成（可稍后在主菜单 2 项 4 重试）"
}

maybe_reboot() {
  [[ -f /var/run/reboot-required ]] || { ui_ok "无需重启"; return 0; }
  warn "检测到需要重启（通常为内核更新）"
  if ask_yesno "现在重启吗？重启后重新登录并继续" y; then
    log "即将重启。重连后请以 root 执行以下命令续跑（进入主菜单 [0] 会按原生状态自动跳过已完成步骤）："
    if [[ "${SCRIPT_RUN_MODE:-raw}" == "local" && -n "${SCRIPT_RUN_PATH:-}" ]]; then
      printf '  sudo -i\n  bash %q\n' "${SCRIPT_RUN_PATH}"
      printf '  （备用 raw 命令：bash <(curl -fsSL %s)）\n' "${SCRIPT_RAW_URL}"
    else
      printf '  sudo -i\n  bash <(curl -fsSL %s)\n' "${SCRIPT_RAW_URL}"
      printf '  （若使用镜像加速或指定 tag 版本，请沿用原拉取命令）\n'
    fi
    systemctl reboot || { die_action "重启命令失败，请手动执行 reboot"; return 0; }
    exit 0
  fi
  warn "跳过重启：后续安全基线建立在旧内核上，建议尽快手动重启"
}

apt_full_upgrade() {
  local n
  n="$(apt_pending_count)"
  [[ "${n}" -eq 0 ]] && { ui_ok "无待升级/移除项（已满足）"; return 0; }
  log "待处理事务 ${n} 项，执行 full-upgrade"
  apt_run full-upgrade -y || { die_action "full-upgrade 失败（检查磁盘空间与软件源）"; return 1; }
  apt_pending_invalidate
}

base_do_update() {
  apt_update_index || return 1
  apt_full_upgrade || return 1
  maybe_reboot
}

base_do_extra() {
  local sel miss tok op pkg existing dup has_mod=0 has_plain=0 skip_if_default_installed=0
  local -a sel_pkgs=() valid_pkgs=() next_pkgs=() miss_arr=()
  case "${1:-}" in
    "") ;;
    --skip-if-default-installed) skip_if_default_installed=1 ;;
    *) die_action "base_do_extra 未知参数：$1"; return 1 ;;
  esac
  if (( skip_if_default_installed )); then
    # shellcheck disable=SC2086
    miss="$(missing_pkgs ${TOOLS_EXTRA_DEFAULT})"
    if [[ -z "${miss}" ]]; then
      ui_ok "默认额外工具已全部安装（已满足；如需增装其他工具可在主菜单 2 项 3 操作）"
      return 0
    fi
    printf '  默认额外工具待补齐：%s\n' "${miss}"
  fi
  printf '  默认额外工具：%s\n' "${TOOLS_EXTRA_DEFAULT}"
  printf '  用法：空格分隔；支持 +包名/-包名 基于默认增减；输入 none 跳过\n'
  read -rp "选择额外工具（回车=默认清单）: " sel || die "输入中断"
  sel="${sel:-${TOOLS_EXTRA_DEFAULT}}"
  [[ "${sel}" == "none" ]] && sel=""
  [[ -n "${sel}" ]] || { log "未选择额外工具"; return 0; }
  read -ra sel_pkgs <<< "${sel}"
  for tok in "${sel_pkgs[@]}"; do
    [[ -n "${tok}" ]] || continue
    if [[ "${tok}" == +* || "${tok}" == -* ]]; then has_mod=1; else has_plain=1; fi
  done
  if (( has_mod && has_plain )); then
    die_action "增减模式（+包名/-包名）不能与普通包名混用，请统一使用前缀或提供完整列表"
    return 1
  fi
  if (( has_mod )); then
    read -ra valid_pkgs <<< "${TOOLS_EXTRA_DEFAULT}"
    for tok in "${sel_pkgs[@]}"; do
      [[ -n "${tok}" ]] || continue
      op="${tok:0:1}"
      pkg="${tok:1}"
      [[ "${pkg}" =~ ^[a-z0-9][a-z0-9+.:-]+$ ]] || { die_action "非法包名：${pkg}"; return 1; }
      if [[ "${op}" == "+" ]]; then
        dup=0
        for existing in "${valid_pkgs[@]}"; do
          if [[ "${existing}" == "${pkg}" ]]; then dup=1; break; fi
        done
        (( dup )) || valid_pkgs+=("${pkg}")
      else
        next_pkgs=()
        for existing in "${valid_pkgs[@]}"; do
          [[ "${existing}" == "${pkg}" ]] || next_pkgs+=("${existing}")
        done
        valid_pkgs=()
        if (( ${#next_pkgs[@]} > 0 )); then valid_pkgs=("${next_pkgs[@]}"); fi
      fi
    done
  else
    for tok in "${sel_pkgs[@]}"; do
      [[ -n "${tok}" ]] || continue
      [[ "${tok}" =~ ^[a-z0-9][a-z0-9+.:-]+$ ]] || { die_action "非法包名：${tok}"; return 1; }
      valid_pkgs+=("${tok}")
    done
  fi
  (( ${#valid_pkgs[@]} > 0 )) || { log "未选择额外工具，已跳过"; return 0; }
  miss="$(missing_pkgs "${valid_pkgs[@]}")"
  [[ -n "${miss}" ]] || { log "所选工具已全部安装（已满足）"; return 0; }
  read -ra miss_arr <<< "${miss}"
  log "安装：${miss}"
  apt_install_pkgs "${miss_arr[@]}" || { die_action "安装失败：${miss}（检查网络/源后重试）"; return 1; }
  apt_pending_invalidate
}

base_do_clean() {
  local sim_out remv_pkgs cache_size="" j_usage rc=0

  sim_out="$(LC_ALL=C DEBIAN_FRONTEND=noninteractive apt-get -s autoremove 2>&1)" || rc=$?
  if (( rc != 0 )); then
    warn "apt-get -s autoremove 预览失败，跳过孤立包清理"
    [[ -n "${sim_out}" ]] && printf '%s\n' "${sim_out}" >&2
  else
    remv_pkgs="$(awk '/^Remv /{print $2}' <<<"${sim_out}" | tr '\n' ' ' | sed 's/ *$//')" || true
    if [[ -z "${remv_pkgs}" ]]; then
      log "无孤立包，无需 autoremove 清理"
    else
      printf '待移除孤立包：%s\n' "${remv_pkgs}"
      if ask_yesno "确认移除以上孤立包（apt-get autoremove -y）？" n; then
        apt_run autoremove -y || { die_action "apt-get autoremove 失败"; return 1; }
        apt_pending_invalidate
        log "已完成孤立包清理"
      else
        log "已跳过孤立包清理"
      fi
    fi
  fi

  [[ -d "${APT_CACHE_DIR}" ]] && cache_size="$(du -sh "${APT_CACHE_DIR}" 2>/dev/null | awk '{print $1}')" || true
  printf '软件包缓存目录（%s）占用：%s\n' "${APT_CACHE_DIR}" "${cache_size:-未知}"
  if ask_yesno "确认清理 apt 软件包缓存（apt-get clean）？" y; then
    apt_run clean || { die_action "apt-get clean 失败"; return 1; }
    apt_pending_invalidate
    log "已清理 apt 软件包缓存"
  else
    log "已跳过 apt 缓存清理"
  fi

  if command -v journalctl >/dev/null 2>&1 && systemd_present; then
    j_usage="$(journalctl --disk-usage 2>/dev/null || true)"
    [[ -n "${j_usage}" ]] && printf '%s\n' "${j_usage}"
    if ask_yesno "是否裁剪 systemd 日志（保留 7 天内且上限 100M）？" n; then
      journalctl --vacuum-time=7d --vacuum-size=100M || { die_action "journalctl 日志裁剪失败"; return 1; }
      log "已完成 systemd 日志裁剪"
    else
      log "已跳过 systemd 日志裁剪"
    fi
  else
    log "未检测到运行中的 systemd 或 journalctl，跳过日志裁剪"
  fi
}

base_do_journald_limit() {
  local cur_lim cur_use new_lim="" want=""
  if ! command -v journalctl >/dev/null 2>&1 || ! command -v systemctl >/dev/null 2>&1 || ! systemd_present; then
    warn "未检测到运行中的 systemd 或 journalctl，跳过 journald 日志上限配置"; return 0
  fi

  cur_lim="$(journald_limit_val)"; cur_use="$(journald_disk_usage)"
  ui_box_top "systemd-journald 日志上限"
  ui_box_sec "当前状态"
  ui_box_kv "配置文件" "${JOURNALD_LIMIT_CONF}"
  if [[ -n "${cur_lim}" ]]; then
    ui_box_kv "当前上限" "SystemMaxUse=${cur_lim}（当前占用：${cur_use}）"
  else
    ui_box_kv "当前上限" "未配置（系统默认；当前占用：${cur_use}）"
  fi
  ui_box_sec "操作"
  ui_box_item 1 "设为 100M（小盘 VPS 推荐）"
  ui_box_item 2 "设为 200M"
  ui_box_item 3 "设为 500M"
  ui_box_item 4 "自定义上限（如 50M、1G，最低 16M）"
  ui_box_item 5 "移除上限配置（恢复系统默认）"
  ui_box_quit "返回系统更新菜单"
  ui_box_end
  ask_menu "选择日志上限操作" 5 "返回系统更新菜单"
  case "${UI_REPLY}" in
    0) return 0 ;;
    1) new_lim="100M" ;;
    2) new_lim="200M" ;;
    3) new_lim="500M" ;;
    4)
      new_lim="$(ask_input_opt "输入 SystemMaxUse（如 50M、200M、1G，最低 16M）" v_journal_size_opt "取消")" \
        || { die_action "输入中断"; return 1; }
      [[ -n "${new_lim}" ]] || { log "已取消设置 journald 日志上限"; return 0; }
      new_lim="${new_lim^^}"
      ;;
    5)
      [[ -e "${JOURNALD_LIMIT_CONF}" ]] || { log "未找到 ${JOURNALD_LIMIT_CONF}，当前已是系统默认"; return 0; }
      ask_yesno "确认移除 ${JOURNALD_LIMIT_CONF} 并重启 systemd-journald 恢复默认？" n || { log "已取消移除"; return 0; }
      backup_file "${JOURNALD_LIMIT_CONF}" >/dev/null || { audit_log "journald_limit_remove" "${JOURNALD_LIMIT_CONF}" "fail" "backup_failed"; die_action "备份 ${JOURNALD_LIMIT_CONF} 失败，已中止移除"; return 1; }
      rm -f -- "${JOURNALD_LIMIT_CONF}" || { audit_log "journald_limit_remove" "${JOURNALD_LIMIT_CONF}" "fail" "rm_failed"; die_action "移除 ${JOURNALD_LIMIT_CONF} 失败"; return 1; }
      ;;
  esac

  if [[ -n "${new_lim}" ]]; then
    [[ "${cur_lim}" != "${new_lim}" ]] || { log "journald 日志上限已是 ${new_lim}（已满足，未改动）"; return 0; }
    ask_yesno "确认将 journald SystemMaxUse 设为 ${new_lim} 并重启 systemd-journald？" y || { log "已取消设置 journald 日志上限"; return 0; }
    printf '[Journal]\nSystemMaxUse=%s\n' "${new_lim}" | atomic_write_file "${JOURNALD_LIMIT_CONF}" 644 || return 1
    want="${new_lim}"
  fi

  systemctl restart systemd-journald || { [[ -z "${want}" ]] && audit_log "journald_limit_remove" "${JOURNALD_LIMIT_CONF}" "fail" "restart_failed"; die_action "重启 systemd-journald 失败；请手动排查：systemctl status systemd-journald"; return 1; }
  local post_lim; post_lim="$(journald_limit_val)"
  [[ "${post_lim}" == "${want}" ]] || { [[ -z "${want}" ]] && audit_log "journald_limit_remove" "${JOURNALD_LIMIT_CONF}" "fail" "postcheck=${post_lim}"; die_action "复查 ${JOURNALD_LIMIT_CONF} 失败（当前值：${post_lim}）"; return 1; }
  if [[ -n "${want}" ]]; then
    log "已将 journald SystemMaxUse 设为 ${want}（${JOURNALD_LIMIT_CONF}，当前占用：$(journald_disk_usage)）"
  else
    audit_log "journald_limit_remove" "${JOURNALD_LIMIT_CONF}" "ok"
    log "已移除 ${JOURNALD_LIMIT_CONF} 并重启 systemd-journald，已恢复系统默认"
  fi
}

base_do_journald_init() {
  local cur_lim post_lim
  if ! command -v journalctl >/dev/null 2>&1 || ! command -v systemctl >/dev/null 2>&1 || ! systemd_present; then
    warn "未检测到运行中的 systemd 或 journalctl，跳过 journald 日志上限配置"; return 0
  fi
  cur_lim="$(journald_limit_val)"
  if [[ -n "${cur_lim}" ]]; then
    ui_ok "journald 日志上限：SystemMaxUse=${cur_lim}（已满足，跳过）"
    return 0
  fi
  if ! ask_yesno "配置 systemd-journald 日志上限为 100M（小盘 VPS 推荐）？" y; then
    ui_info "已跳过 journald 日志上限配置（可随时在主菜单 2 项 6 配置）"
    return 0
  fi
  printf '[Journal]\nSystemMaxUse=100M\n' | atomic_write_file "${JOURNALD_LIMIT_CONF}" 644 || return 1
  systemctl restart systemd-journald || { warn "重启 systemd-journald 失败；请手动排查：systemctl status systemd-journald"; return 1; }
  post_lim="$(journald_limit_val)"
  [[ "${post_lim}" == "100M" ]] || { warn "复查 ${JOURNALD_LIMIT_CONF} 失败（当前值：${post_lim:-空}）"; return 1; }
  ui_ok "已将 journald SystemMaxUse 设为 100M（${JOURNALD_LIMIT_CONF}，当前占用：$(journald_disk_usage)）"
}

docker_instructions() {
  cat <<EOF
  方式 1/2（国内推荐）：SuperManito 的 LinuxMirrors（${LINUXMIRRORS_DOCKER_URL}）
    免责声明：本项目不提供或维护该脚本，也未对当前在线版本完成全量安全审计。
    只有在你自行审阅并接受以 root 执行第三方代码的风险后才运行。
  方式 3（海外推荐）：Docker 官方 APT 仓库（${DOCKER_DOWNLOAD_BASE}/<distro>）
    零第三方脚本：下载官方 GPG 公钥 + 写入标准 APT 源 + apt-get 安装官方套件。
  方式 4：配置容器默认日志轮转上限（${DOCKER_DAEMON_JSON}），防止日志撑爆根分区。
  安全提醒：
    1) 运行前建议先在云平台创建 Snapshot。
    2) 使用 LinuxMirrors 时若询问是否关闭防火墙，必须选否（已默认附加 --close-firewall false）。
    3) 将普通用户加入 docker 组等价于授予 root 权限，知情后按需决定。
    4) Docker 默认直接操作 iptables/nftables 规则，容器 -p 8080:80 映射会绕过 UFW 直接暴露公网；仅限本机访问的服务务必绑定回环（如 -p 127.0.0.1:8080:80）。
  LinuxMirrors 手动参考命令：
    安装/升级：bash <(curl -fsSL ${LINUXMIRRORS_DOCKER_URL}) --close-firewall false
    仅换加速： bash <(curl -fsSL ${LINUXMIRRORS_DOCKER_URL}) --only-registry
EOF
}

v_docker_max_size_opt() {
  [[ -z "$1" ]] && return 0
  [[ "$1" =~ ^[1-9][0-9]*[kKmMgG]$ ]] || {
    printf 'max-size 格式须为正整数加 k/m/g（如 10m、50m、1g）\n' >&2
    return 1
  }
  return 0
}

v_docker_max_file_opt() {
  [[ -z "$1" ]] && return 0
  [[ "$1" =~ ^[1-9][0-9]*$ ]] && (( 10#$1 >= 1 && 10#$1 <= 20 )) || {
    printf 'max-file 须为 1-20 之间的正整数\n' >&2
    return 1
  }
  return 0
}

_docker_validate_json_file() {   # _docker_validate_json_file <file>：有 jq/python3 时校验合法 JSON 对象
  local f="$1"
  [[ -r "${f}" ]] || return 1
  if command -v jq >/dev/null 2>&1; then
    jq -e 'type == "object"' "${f}" >/dev/null 2>&1
    return $?
  elif command -v python3 >/dev/null 2>&1; then
    python3 -c '
import json, sys
with open(sys.argv[1], "r", encoding="utf-8") as fh:
    data = json.load(fh)
sys.exit(0 if isinstance(data, dict) else 1)
' "${f}" >/dev/null 2>&1
    return $?
  fi
  return 0
}

_docker_rollback_daemon_json() {
  local existed="$1" snap_tmp="$2" rb_tmp=""
  if (( existed )) && [[ -n "${snap_tmp}" && -f "${snap_tmp}" ]]; then
    rb_tmp="$(mktemp "${DOCKER_DAEMON_JSON}.rb.XXXXXX")" || { cp -a -- "${snap_tmp}" "${DOCKER_DAEMON_JSON}" 2>/dev/null || true; return 0; }
    if cp -a -- "${snap_tmp}" "${rb_tmp}" && mv -f -- "${rb_tmp}" "${DOCKER_DAEMON_JSON}"; then
      return 0
    fi
    rm -f -- "${rb_tmp}"
    cp -a -- "${snap_tmp}" "${DOCKER_DAEMON_JSON}" 2>/dev/null || true
  else
    rm -f -- "${DOCKER_DAEMON_JSON}"
  fi
}

docker_install_official() {
  local id="" arch="" codename="" before_fw before_ssh keyring_dir="" gpg_url="" tmp="" miss=""
  local -a pkgs=(docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin)
  local -a miss_arr=()

  id="$(_os_release_val ID)"
  id="${id,,}"
  case "${id}" in
    debian|ubuntu) ;;
    *)
      die_action "Docker 官方 APT 仓库仅支持 Debian/Ubuntu，当前识别为：${id:-未知}"
      return 1
      ;;
  esac
  if command -v dpkg >/dev/null 2>&1; then
    arch="$(dpkg --print-architecture 2>/dev/null | tr -d '[:space:]\r')" || true
  fi
  [[ -n "${arch}" ]] || { die_action "无法通过 dpkg --print-architecture 解析系统架构"; return 1; }
  codename="$(_os_release_val VERSION_CODENAME)"
  codename="${codename//[[:space:]]/}"
  [[ -n "${codename}" ]] || { die_action "无法从 ${OS_RELEASE_FILE:-/etc/os-release} 解析 VERSION_CODENAME"; return 1; }

  gpg_url="${DOCKER_DOWNLOAD_BASE}/${id}/gpg"
  printf '  官方 APT 源： %s/%s (%s %s stable)\n' "${DOCKER_DOWNLOAD_BASE}" "${id}" "${arch}" "${codename}"
  printf '  GPG 公钥落点：%s\n' "${DOCKER_KEYRING}"
  printf '  APT 源落点：  %s\n' "${DOCKER_APT_LIST}"
  printf '  将安装包：    %s\n' "${pkgs[*]}"
  warn "安全提醒：将普通用户加入 docker 组等价 root；容器 -p 映射默认绕过 UFW 暴露公网，仅本机访问请绑 127.0.0.1。"
  ask_yesno "确认添加 Docker 官方 APT 仓库并安装以上官方套件？" n || { log "已取消 Docker 官方仓库安装"; return 0; }

  before_fw="$(fw_state_quick)"; before_ssh="$(sshd_port)"

  miss="$(missing_pkgs ca-certificates curl)"
  if [[ -n "${miss}" ]]; then
    read -ra miss_arr <<< "${miss}"
    log "按需安装前置依赖：${miss}"
    apt_install_pkgs "${miss_arr[@]}" || { audit_log "docker_install_official" "${DOCKER_APT_LIST}" "fail" "prereq_install_failed"; die_action "安装前置依赖（${miss}）失败"; return 1; }
  fi

  keyring_dir="$(dirname -- "${DOCKER_KEYRING}")"
  { mkdir -p -- "${keyring_dir}" && chmod 0755 -- "${keyring_dir}"; } || {
    audit_log "docker_install_official" "${DOCKER_KEYRING}" "fail" "keyring_dir_failed"
    die_action "创建 GPG 目录 ${keyring_dir} 失败"
    return 1
  }
  tmp="$(mktemp "${keyring_dir}/.docker-gpg.XXXXXX")" || {
    audit_log "docker_install_official" "${DOCKER_KEYRING}" "fail" "mktemp_failed"
    die_action "创建临时 GPG 公钥文件失败"
    return 1
  }
  log "下载 Docker 官方 GPG 公钥：${gpg_url}"
  if ! curl -fsSL --connect-timeout 15 --max-time 60 -o "${tmp}" "${gpg_url}" || [[ ! -s "${tmp}" ]]; then
    rm -f -- "${tmp}"
    audit_log "docker_install_official" "${DOCKER_KEYRING}" "fail" "gpg_download_failed"
    die_action "下载 Docker 官方 GPG 公钥失败或内容为空（${gpg_url}）"
    return 1
  fi
  if [[ -e "${DOCKER_KEYRING}" ]]; then
    if ! backup_file "${DOCKER_KEYRING}" >/dev/null; then
      rm -f -- "${tmp}"
      audit_log "docker_install_official" "${DOCKER_KEYRING}" "fail" "keyring_backup_failed"
      die_action "备份 ${DOCKER_KEYRING} 失败，已中止"
      return 1
    fi
  fi
  if ! chmod a+r -- "${tmp}" || ! mv -f -- "${tmp}" "${DOCKER_KEYRING}"; then
    rm -f -- "${tmp}"
    audit_log "docker_install_official" "${DOCKER_KEYRING}" "fail" "keyring_write_failed"
    die_action "原子写入 ${DOCKER_KEYRING} 失败"
    return 1
  fi
  audit_log "docker_keyring_write" "${DOCKER_KEYRING}" "ok"

  printf 'deb [arch=%s signed-by=%s] %s/%s %s stable\n' \
    "${arch}" "${DOCKER_KEYRING}" "${DOCKER_DOWNLOAD_BASE}" "${id}" "${codename}" \
    | atomic_write_file "${DOCKER_APT_LIST}" 644 || {
      audit_log "docker_install_official" "${DOCKER_APT_LIST}" "fail" "list_write_failed"
      return 1
    }

  apt_update_index || { audit_log "docker_install_official" "${DOCKER_APT_LIST}" "fail" "apt_update_failed"; return 1; }
  if ! apt_run install -y "${pkgs[@]}"; then
    audit_log "docker_install_official" "${DOCKER_APT_LIST}" "fail" "apt_install_failed"
    die_action "通过 Docker 官方源安装套件失败（检查网络/仓库配置）"
    return 1
  fi
  apt_pending_invalidate

  if command -v systemctl >/dev/null 2>&1 && systemd_present; then
    systemctl enable --now docker >/dev/null 2>&1 || warn "systemctl enable --now docker 失败，请手动检查：systemctl status docker"
  fi

  if ! docker_ufw_postcheck "${before_fw}" "${before_ssh}"; then
    audit_log "docker_install_official" "${DOCKER_APT_LIST}" "fail" "ufw_postcheck_failed"
    return 1
  fi
  audit_log "docker_install_official" "${DOCKER_APT_LIST}" "ok" "distro=${id} arch=${arch} codename=${codename}"
  log "Docker 官方 APT 仓库安装完成，当前状态：$(docker_state)"
  warn "安全提醒：Docker 默认直接操作 iptables/nftables 规则，容器 -p 8080:80 会绕过 UFW 直接暴露公网；仅限本机访问的服务务必绑定回环（如 -p 127.0.0.1:8080:80）。"
}

docker_do_log_rotation() {
  local cur_st max_size="" max_file="" merged="" existed=0 snap_tmp="" trimmed="" docker_running=0
  cur_st="$(docker_log_rotation_state)"

  ui_box_top "配置 Docker 容器默认日志轮转上限"
  ui_box_sec "当前状态"
  ui_box_kv "配置文件" "${DOCKER_DAEMON_JSON}"
  ui_box_kv "当前轮转" "${cur_st}"
  ui_box_sec "选择预设或自定义"
  ui_box_item 1 "max-size=10m, max-file=3（小盘 VPS 推荐）"
  ui_box_item 2 "max-size=50m, max-file=3"
  ui_box_item 3 "max-size=100m, max-file=5"
  ui_box_item 4 "自定义（max-size 如 10m/50m/1g，max-file 为 1-20）"
  ui_box_quit "返回 Docker 菜单"
  ui_box_end
  ask_menu "选择日志轮转方案" 4 "返回 Docker 菜单"
  case "${UI_REPLY}" in
    0) log "已取消 Docker 日志轮转配置"; return 0 ;;
    1) max_size="10m"; max_file="3" ;;
    2) max_size="50m"; max_file="3" ;;
    3) max_size="100m"; max_file="5" ;;
    4)
      max_size="$(ask_input_opt "输入 max-size（如 10m、50m、1g）" v_docker_max_size_opt "取消")" \
        || { die_action "输入中断"; return 1; }
      [[ -n "${max_size}" ]] || { log "已取消 Docker 日志轮转配置"; return 0; }
      max_size="${max_size,,}"
      max_file="$(ask_input_opt "输入 max-file（1-20 的正整数）" v_docker_max_file_opt "取消")" \
        || { die_action "输入中断"; return 1; }
      [[ -n "${max_file}" ]] || { log "已取消 Docker 日志轮转配置"; return 0; }
      ;;
  esac

  if command -v jq >/dev/null 2>&1; then
    if [[ -f "${DOCKER_DAEMON_JSON}" ]]; then
      trimmed="$(tr -d '[:space:]' < "${DOCKER_DAEMON_JSON}" 2>/dev/null || true)"
      if [[ -z "${trimmed}" ]]; then
        merged="$(jq -n --arg ms "${max_size}" --arg mf "${max_file}" '{"log-driver":"json-file","log-opts":{"max-size":$ms,"max-file":$mf}}')" || {
          die_action "生成 ${DOCKER_DAEMON_JSON} 失败"
          return 1
        }
      else
        if ! jq -e 'type == "object"' "${DOCKER_DAEMON_JSON}" >/dev/null 2>&1; then
          audit_log "docker_log_rotation" "${DOCKER_DAEMON_JSON}" "fail" "invalid_existing_json"
          die_action "现有 ${DOCKER_DAEMON_JSON} JSON 语法非法或非对象，已拒绝盲改以防损坏配置"
          return 1
        fi
        merged="$(jq --arg ms "${max_size}" --arg mf "${max_file}" '.["log-driver"] = "json-file" | .["log-opts"] = ((.["log-opts"] // {}) | if type == "object" then . else {} end | .["max-size"] = $ms | .["max-file"] = $mf)' "${DOCKER_DAEMON_JSON}")" || {
          audit_log "docker_log_rotation" "${DOCKER_DAEMON_JSON}" "fail" "merge_failed"
          die_action "合并 ${DOCKER_DAEMON_JSON} 失败"
          return 1
        }
      fi
    else
      merged="$(jq -n --arg ms "${max_size}" --arg mf "${max_file}" '{"log-driver":"json-file","log-opts":{"max-size":$ms,"max-file":$mf}}')" || {
        die_action "生成 ${DOCKER_DAEMON_JSON} 失败"
        return 1
      }
    fi
  elif command -v python3 >/dev/null 2>&1; then
    if ! merged="$(python3 -c '
import json, os, sys
path, ms, mf = sys.argv[1], sys.argv[2], sys.argv[3]
data = {}
if os.path.isfile(path):
    with open(path, "r", encoding="utf-8") as fh:
        raw = fh.read().strip()
    if raw:
        try:
            data = json.loads(raw)
        except Exception:
            sys.exit(2)
        if not isinstance(data, dict):
            sys.exit(2)
data["log-driver"] = "json-file"
opts = data.get("log-opts")
if not isinstance(opts, dict):
    opts = {}
opts["max-size"] = ms
opts["max-file"] = mf
data["log-opts"] = opts
print(json.dumps(data, indent=2, ensure_ascii=False))
' "${DOCKER_DAEMON_JSON}" "${max_size}" "${max_file}" 2>/dev/null)"; then
      audit_log "docker_log_rotation" "${DOCKER_DAEMON_JSON}" "fail" "invalid_existing_json"
      die_action "现有 ${DOCKER_DAEMON_JSON} JSON 语法非法或非对象，已拒绝盲改以防损坏配置"
      return 1
    fi
  else
    if [[ -f "${DOCKER_DAEMON_JSON}" ]]; then
      trimmed="$(tr -d '[:space:]' < "${DOCKER_DAEMON_JSON}" 2>/dev/null || true)"
      if [[ -n "${trimmed}" && "${trimmed}" != "{}" ]]; then
        audit_log "docker_log_rotation" "${DOCKER_DAEMON_JSON}" "fail" "no_json_parser"
        die_action "检测到已有自定义 ${DOCKER_DAEMON_JSON} 但未安装 jq/python3，已拒绝盲覆盖（请先安装 jq）"
        return 1
      fi
    fi
    printf -v merged '{\n  "log-driver": "json-file",\n  "log-opts": {\n    "max-size": "%s",\n    "max-file": "%s"\n  }\n}' "${max_size}" "${max_file}"
  fi

  printf '将写入 %s：\n  log-driver = json-file\n  log-opts.max-size = %s\n  log-opts.max-file = %s\n' \
    "${DOCKER_DAEMON_JSON}" "${max_size}" "${max_file}"
  ask_yesno "确认合并写入以上日志轮转上限（若 Docker 运行中将执行 reload）？" y || { log "已取消 Docker 日志轮转配置"; return 0; }

  if [[ -f "${DOCKER_DAEMON_JSON}" ]]; then
    existed=1
    snap_tmp="$(mktemp)" || { die_action "创建回滚临时快照失败"; return 1; }
    if ! cp -a -- "${DOCKER_DAEMON_JSON}" "${snap_tmp}"; then
      rm -f -- "${snap_tmp}"
      die_action "保存 ${DOCKER_DAEMON_JSON} 回滚快照失败"
      return 1
    fi
  fi

  if ! printf '%s\n' "${merged}" | atomic_write_file "${DOCKER_DAEMON_JSON}" 644; then
    [[ -n "${snap_tmp}" ]] && rm -f -- "${snap_tmp}"
    return 1
  fi

  if ! _docker_validate_json_file "${DOCKER_DAEMON_JSON}"; then
    _docker_rollback_daemon_json "${existed}" "${snap_tmp}"
    [[ -n "${snap_tmp}" ]] && rm -f -- "${snap_tmp}"
    audit_log "docker_log_rotation" "${DOCKER_DAEMON_JSON}" "rollback" "invalid_json_after_write"
    die_action "写入后 JSON 语法校验失败，已自动回滚 ${DOCKER_DAEMON_JSON}"
    return 1
  fi

  if command -v systemctl >/dev/null 2>&1 && systemd_present && systemctl is-active --quiet docker 2>/dev/null; then
    docker_running=1
  fi
  if (( docker_running )); then
    if ! systemctl reload docker >/dev/null 2>&1; then
      warn "systemctl reload docker 失败，尝试回退 systemctl restart docker"
      if ! systemctl restart docker >/dev/null 2>&1; then
        _docker_rollback_daemon_json "${existed}" "${snap_tmp}"
        [[ -n "${snap_tmp}" ]] && rm -f -- "${snap_tmp}"
        audit_log "docker_log_rotation" "${DOCKER_DAEMON_JSON}" "rollback" "reload_and_restart_failed"
        die_action "Docker reload 与 restart 均失败，已自动回滚 ${DOCKER_DAEMON_JSON}"
        return 1
      fi
    fi
  fi

  [[ -n "${snap_tmp}" ]] && rm -f -- "${snap_tmp}"
  audit_log "docker_log_rotation" "${DOCKER_DAEMON_JSON}" "ok" "max-size=${max_size},max-file=${max_file}"
  log "已配置 Docker 日志轮转上限（max-size=${max_size}, max-file=${max_file}）"
  (( docker_running )) && log "注：新日志上限仅对新创建的容器生效，已有容器需重建后应用"
  return 0
}

docker_ufw_postcheck() {   # docker_ufw_postcheck <执行前UFW状态> <执行前SSH端口>
  local before_fw="$1" before_ssh="$2" after_fw=""
  [[ "${before_fw}" == "active" ]] || return 0
  fw_refresh
  after_fw="$(fw_state)"
  if [[ "${after_fw}" != "active" ]]; then
    warn "安全告警：执行前 UFW 为 active，执行后变为 ${after_fw}！SSH 端口保护可能已失效。"
    warn "请立即核查并恢复：${before_ssh:+ufw allow ${before_ssh}/tcp && }ufw enable && ufw status numbered"
    return 1
  fi
  if [[ -n "${before_ssh}" ]] && ! fw_has_rule "${before_ssh}/tcp"; then
    warn "安全告警：UFW 仍为 active，但未检测到当前 SSH 端口 ${before_ssh}/tcp 的放行规则！"
    warn "请立即核查并恢复：ufw allow ${before_ssh}/tcp && ufw status numbered"
    return 1
  fi
  log "UFW 安全复查通过（active，SSH 端口 ${before_ssh:-未知} 规则仍在）"
}

docker_status_badge() {
  local d_st="${1:-$(docker_state)}"
  if [[ "${d_st}" == "未安装" ]]; then ui_badge none "${d_st}"
  elif [[ "${d_st}" == *"运行中"* ]]; then ui_badge ok "${d_st}"
  else ui_badge warn "${d_st}"; fi
}

base_do_docker() {
  local before_fw before_ssh line mode_label=""
  local -a extra_args=()
  before_fw="$(fw_state_quick)"; before_ssh="$(sshd_port)"

  scr_clear
  ui_box_top "安装 / 配置 Docker"
  ui_box_sec "当前状态"
  ui_box_kv "Docker"   "$(docker_status_badge)"
  ui_box_kv "日志轮转" "$(docker_log_rotation_state)"
  ui_box_kv "UFW"      "$(ui_badge_fw "${before_fw}")"
  ui_box_sec "来源、免责声明与安全提醒"
  while IFS= read -r line; do ui_box_line "${line#  }"; done < <(docker_instructions)
  ui_box_sec "执行方式"
  ui_box_item 1 "通过 LinuxMirrors 安装 / 升级 Docker Engine（国内推荐，自动附加 --close-firewall false）"
  ui_box_item 2 "通过 LinuxMirrors 仅配置 / 更换镜像加速器（--only-registry）"
  ui_box_item 3 "通过 Docker 官方 APT 仓库安装 / 升级 Docker Engine（海外推荐，零第三方脚本）"
  ui_box_item 4 "配置 Docker 容器默认日志轮转上限（${DOCKER_DAEMON_JSON}）"
  ui_box_quit "返回系统更新菜单"
  ui_box_end
  ask_menu "选择操作" 4 "返回系统更新菜单"
  case "${UI_REPLY}" in
    0) log "已取消 Docker 操作"; return 0 ;;
    1) mode_label="Docker 安装"; extra_args=("--close-firewall" "false") ;;
    2) mode_label="Docker 镜像加速配置"; extra_args=("--only-registry") ;;
    3) docker_install_official; return $? ;;
    4) docker_do_log_rotation; return $? ;;
  esac

  ask_yesno "已阅读以上免责声明并自愿承担风险，是否立即执行${mode_label}？" n || { log "未自动执行；如需手动运行可复制上方命令"; return 0; }
  if ! exec_linuxmirrors_script "${mode_label}" "${LINUXMIRRORS_DOCKER_URL}" "${extra_args[@]}"; then
    warn "若因上游脚本参数变更导致失败，可手动执行：bash <(curl -fsSL ${LINUXMIRRORS_DOCKER_URL})（交互中务必选不关闭防火墙）"
    docker_ufw_postcheck "${before_fw}" "${before_ssh}" || true
    return 1
  fi
  docker_ufw_postcheck "${before_fw}" "${before_ssh}" || return 1
  log "Docker 当前状态：$(docker_state)"
  warn "安全提醒：Docker 默认直接操作 iptables/nftables 规则，容器 -p 8080:80 会绕过 UFW 直接暴露公网；仅限本机访问的服务务必绑定回环（如 -p 127.0.0.1:8080:80）。"
}

base_menu() {
  local n miss all_miss extra_state ok_m="+" no_m="-" st_pend st_miss st_ua st_reb j_lim j_use st_jrn p
  while :; do
    apt_pending_cached >/dev/null
    n="${APT_PENDING_CACHE}"
    # shellcheck disable=SC2086
    all_miss=" $(missing_pkgs ${BASE} ${TOOLS_EXTRA_DEFAULT}) "
    miss=""; extra_state=""
    for p in ${BASE}; do [[ "${all_miss}" == *" ${p} "* ]] && miss+="${p} "; done
    miss="${miss% }"
    for p in ${TOOLS_EXTRA_DEFAULT}; do
      [[ "${all_miss}" == *" ${p} "* ]] && extra_state+="${p}${no_m} " || extra_state+="${p}${ok_m} "
    done
    [[ "${n}" -eq 0 ]] && st_pend="$(ui_badge ok "无（已是最新）")" || st_pend="$(ui_badge warn "${n} 项待升级/移除")"
    [[ -z "${miss}" ]] && st_miss="$(ui_badge ok "齐全")" || st_miss="$(ui_badge warn "缺：${miss}")"
    if ua_enabled; then
      ua_cleanup_enabled && st_ua="$(ui_badge ok "已启用（含旧内核清理）")" \
        || st_ua="$(ui_badge ok "已启用（未配旧内核清理）")"
    else
      st_ua="$(ui_badge none "未启用")"
    fi
    [[ -f /var/run/reboot-required ]] && st_reb="$(ui_badge warn "需要重启")" || st_reb="$(ui_badge ok "无")"
    if ! command -v journalctl >/dev/null 2>&1 || ! systemd_present; then
      st_jrn="$(ui_badge none "非 systemd 环境")"
    else
      j_lim="$(journald_limit_val)"; j_use="$(journald_disk_usage)"
      [[ -n "${j_lim}" ]] && st_jrn="$(ui_badge ok "SystemMaxUse=${j_lim}（占用 ${j_use}）")" \
        || st_jrn="$(ui_badge none "未限制（占用 ${j_use}）")"
    fi

    scr_clear
    ui_box_top "系统更新与基础工具"
    ui_box_sec "当前状态"
    ui_box_kv "待处理"   "${st_pend}"
    ui_box_kv "必要包"   "${st_miss}"
    ui_box_kv "可选工具" "${extra_state:-$(ui_badge none "无")}"
    ui_box_kv "自动更新" "${st_ua}"
    ui_box_kv "日志上限" "${st_jrn}"
    ui_box_kv "Docker"   "$(docker_status_badge)"
    ui_box_kv "重启标记" "${st_reb}"
    ui_box_sec "操作"
    ui_box_item 1 "刷新索引并升级系统"
    ui_box_item 2 "补齐必要包"
    ui_box_item 3 "选择并安装可选工具"
    ui_box_item 4 "启用自动安全更新"
    ui_box_item 5 "系统安全清理"
    ui_box_item 6 "配置 systemd-journald 日志上限"
    ui_box_item 7 "安装 / 配置 Docker（官方源 / LinuxMirrors / 日志轮转）"
    ui_box_item 8 "刷新待升级包计数（重新模拟检测）"
    ui_box_quit
    ui_box_end
    ask_menu "选择操作" 8
    case "${UI_REPLY}" in
      0) return 0 ;;
      1) act base_do_update ;;
      2) act install_missing_base ;;
      3) act base_do_extra ;;
      4) act ua_enable ;;
      5) act base_do_clean ;;
      6) act base_do_journald_limit || true ;;
      7) act base_do_docker || true ;;
      8) act _base_refresh_pending || true ;;
    esac
    page_wait "按回车返回系统更新菜单…"
  done
}

_base_refresh_pending() {
  apt_pending_invalidate
  apt_pending_cached >/dev/null || { die_action "刷新待升级包计数失败"; return 1; }
  log "已刷新待升级包计数：${APT_PENDING_CACHE} 项"
}

# ============ 模块 4：用户、密码、sudo 和密钥 ============
_admin_ready() {
  [[ -n "${ADMIN_USER}" ]] && user_exists "${ADMIN_USER}" && user_is_nonroot "${ADMIN_USER}"
}

_rm_sudoers_file() {
  local f="$1" visudo_err="$2"
  backup_file "${f}" >/dev/null || { audit_log "sudoers_remove" "${f}" "fail" "backup_failed"; die_action "备份 ${f} 失败"; return 1; }
  rm -f -- "${f}" || { audit_log "sudoers_remove" "${f}" "fail" "rm_failed"; die_action "删除 ${f} 失败"; return 1; }
  visudo -c >/dev/null 2>&1 || { audit_log "sudoers_remove" "${f}" "fail" "visudo_failed"; die_action "${visudo_err}"; return 1; }
  audit_log "sudoers_remove" "${f}" "ok"
}

_user_pw_manual() {
  local target="$1"
  passwd "${target}" || { die_action "passwd 未完成（退出码非零）：密码未改动或强度不足被拒，见上方输出"; return 1; }
  [[ "$(pw_state "${target}")" == "P" ]] || {
    warn "passwd 已返回，但 passwd -S 仍显示非可用密码（$(pw_state "${target}")），请再执行一次 passwd ${target}"
    return 1
  }
}

_user_pw_random() {
  local target="$1" pw out rc=0
  pw="$(gen_random_pw)"
  (( ${#pw} >= 20 )) || { die_action "生成随机密码失败（长度 ${#pw}），未改动账户"; return 1; }
  out="$(printf '%s:%s\n' "${target}" "${pw}" | chpasswd 2>&1)" || rc=$?
  (( rc == 0 )) || { unset pw; die_action "设置密码失败（chpasswd 退出码 ${rc}）：${out:-无输出}"; return 1; }
  [[ "$(pw_state "${target}")" == "P" ]] || { unset pw; die_action "chpasswd 返回 0，但 passwd -S 仍显示非可用密码；请手动执行 passwd ${target}"; return 1; }
  printf '\n'
  ui_box_top "一次性随机密码 · ${target}"
  ui_box_kv "目标账号" "${target}"
  ui_box_line ""
  ui_box_kv "登录密码" "${C_Y}${C_B}${pw}${C_0}"
  ui_box_line ""
  ui_box_line "$(ui_badge ok "密码已生效（passwd -S 已确认）")"
  ui_box_line "$(ui_badge warn "仅显示这一次，系统无法反查明文，请立即保存到密码管理器。")"
  ui_box_end
  printf '\n'
  unset pw
  if [[ -t 0 && -t 1 ]]; then
    scr_pause "确认已保存上述密码后按回车继续…"
    printf '\n'
  fi
}

_user_pw_lock_op() {
  local op="$1" target="$2" st out rc=0 flag="-l" verb="锁定"
  st="$(pw_state "${target}")"
  if [[ "${op}" == "lock" ]]; then
    [[ "${st}" != "L" ]] || { log "用户 ${target} 密码已处于锁定状态（passwd -S = L）"; return 0; }
    if [[ "${target}" == "root" ]]; then
      warn "锁定 root 密码后，将无法通过 root 密码登录或 su 密码验证（SSH 公钥配置不受影响）"
    else
      warn "锁定 ${target} 密码后，需要密码的 sudo 与密码登录将不可用（SSH 公钥登录不受影响）"
    fi
  else
    flag="-u"; verb="解锁"
    [[ "${st}" != "P" ]]  || { log "用户 ${target} 密码已处于可用状态（passwd -S = P），无需解锁"; return 0; }
    [[ "${st}" != "NP" ]] || { warn "用户 ${target} 当前为空密码状态（NP），请先使用手动输入或随机密码设置密码"; return 0; }
  fi
  ask_yesno "确认执行 passwd ${flag} ${target} ${verb}密码？" n || { log "已取消${verb}密码"; return 0; }
  out="$(passwd "${flag}" "${target}" 2>&1)" || rc=$?
  (( rc == 0 )) || { die_action "${verb}密码失败（passwd ${flag} 退出码 ${rc}）：${out:-无输出}"; return 1; }
  st="$(pw_state "${target}")"
  if [[ "${op}" == "lock" ]]; then
    [[ "${st}" == "L" ]] || { die_action "passwd -l 返回 0，但 passwd -S 为 ${st}（预期 L）"; return 1; }
    log "已锁定 ${target} 密码（passwd -S 已确认为 L）"
  else
    [[ "${st}" != "L" ]] || { die_action "passwd -u 返回 0，但 passwd -S 仍为 L"; return 1; }
    log "已解锁 ${target} 密码（当前 passwd -S = ${st}）"
  fi
}

user_do_password() {   # 标准初始化第 4 步直接调用：为 ADMIN_USER 设置密码
  need_admin || return 1
  ui_box_top "设置登录密码 · ${ADMIN_USER}"
  ui_box_item 1 "自己输入（转发 passwd）"
  ui_box_item 2 "生成随机密码（22 位，仅显示一次）"
  ui_box_quit "取消"
  ui_box_end
  ask_menu "选择" 2 "取消"
  [[ "${UI_REPLY}" == "0" ]] && { warn "已取消设置密码"; return 1; }
  if [[ "${UI_REPLY}" == "2" ]]; then _user_pw_random "${ADMIN_USER}"
  else _user_pw_manual "${ADMIN_USER}"; fi
}

user_do_initial_password() {   # 新建用户后：默认生成并设置 22 位随机强密码
  local u="$1"
  if ask_yesno "为新用户 ${u} 生成并设置 22 位随机强密码？" y; then
    _user_pw_random "${u}" || return 1
  else
    warn "未设置密码：可在菜单 4 项 2 手动输入或重新生成"
  fi
  return 0
}

user_do_password_menu() {   # 菜单 4 项 2：支持当前管理用户 / root，及设密 / 锁 / 解锁
  local target=""
  ui_box_top "密码与锁定管理"
  ui_box_line "${C_D}提示：Linux 仅在 /etc/shadow 保存密码单向哈希，无法反查明文密码。${C_0}"
  ui_box_sec "选择操作对象"
  if _admin_ready; then ui_box_item 1 "当前管理用户：${ADMIN_USER}（passwd -S = $(pw_state "${ADMIN_USER}")）"
  else ui_box_item 1 "先选择 / 新建普通用户"; fi
  ui_box_item 2 "root（passwd -S = $(pw_state root)）"
  ui_box_quit "取消"
  ui_box_end
  ask_menu "选择操作对象" 2
  case "${UI_REPLY}" in
    0) return 0 ;;
    1)
      if ! _admin_ready; then user_do_switch || return 0; fi
      _admin_ready && target="${ADMIN_USER}" || return 0
      ;;
    2) target="root" ;;
  esac
  user_exists "${target}" || { die_action "用户 ${target} 不存在"; return 1; }
  ui_box_top "密码操作 · ${target}"
  ui_box_kv "密码状态" "passwd -S = $(pw_state "${target}")"
  ui_box_sec "操作"
  ui_box_item 1 "手动输入设置 / 修改密码（转发 passwd）"
  ui_box_item 2 "生成 22 位随机密码（仅显示一次）"
  ui_box_item 3 "锁定密码（passwd -l）"
  ui_box_item 4 "解锁密码（passwd -u）"
  ui_box_quit "取消"
  ui_box_end
  ask_menu "选择密码操作" 4
  case "${UI_REPLY}" in
    0) return 0 ;;
    1) _user_pw_manual "${target}" ;;
    2) _user_pw_random "${target}" ;;
    3) _user_pw_lock_op lock "${target}" ;;
    4) _user_pw_lock_op unlock "${target}" ;;
  esac
}

gen_random_pw() {
  # 22 位随机密码；不用 `< /dev/urandom | head -c` 避免 SIGPIPE
  if command -v openssl >/dev/null 2>&1; then
    openssl rand -base64 24 | tr -dc 'A-Za-z0-9' | cut -c1-22
  else
    head -c 256 /dev/urandom | tr -dc 'A-Za-z0-9' | cut -c1-22
  fi
}

user_do_sudo() {
  local mode="toggle" u f st new
  case "${1:-}" in
    "")       ;;
    --enable) mode="enable" ;;
    *)        die_action "user_do_sudo 未知参数：$1"; return 1 ;;
  esac
  need_admin || return 1
  u="${ADMIN_USER}"; f="${SUDOERS_D_DIR}/${u}"; st="$(sudo_state "${u}")"
  if [[ "${st}" == "unknown" ]]; then
    [[ "${mode}" == "enable" ]] && warn "无法查询 ${u} 的 sudo 有效权限（sudo -l 失败），拒绝开启" \
      || warn "无法查询 ${u} 的 sudo 有效权限（sudo -l 失败），拒绝切换"
    return 1
  fi
  if [[ "${mode}" == "enable" ]]; then
    [[ "${st}" != "yes" ]] || { log "sudo 免密：已开启（已满足）"; return 0; }
    new="yes"
  else
    [[ "${st}" == "yes" ]] && new="no" || new="yes"
    log "sudo 免密当前有效状态：${st}（本项目管理的文件：${f}）"
    ask_yesno "把 sudo 免密从 ${st} 切换为 ${new}？" n || return 0
  fi
  if [[ "${new}" == "yes" ]]; then
    local tmp="" snap="" existed=0 chown_ok=1
    tmp="$(mktemp "${SUDOERS_D_DIR}/.${u}.tmp.XXXXXX")" \
      || { audit_log "sudoers_write" "${f}" "fail" "mktemp_failed"; die_action "创建临时 sudoers 文件失败（检查 ${SUDOERS_D_DIR} 是否可写、磁盘是否只读）"; return 1; }
    if ! printf '%s ALL=(ALL) NOPASSWD: ALL\n' "${u}" > "${tmp}" || ! chmod 0440 "${tmp}"; then
      rm -f -- "${tmp}"
      audit_log "sudoers_write" "${f}" "fail" "write_or_chmod_failed"
      die_action "写入或设置临时文件权限失败：${f}"
      return 1
    fi
    if ! chown root:root "${tmp}" 2>/dev/null; then
      (( EUID == 0 )) && chown_ok=0
    fi
    if (( ! chown_ok )); then
      rm -f -- "${tmp}"
      audit_log "sudoers_write" "${f}" "fail" "chown_failed"
      die_action "设置临时文件属主 root:root 失败：${f}"
      return 1
    fi
    if ! visudo -cf "${tmp}" >/dev/null 2>&1; then
      rm -f -- "${tmp}"
      audit_log "sudoers_write" "${f}" "fail" "visudo_precheck_failed"
      die_action "sudoers 语法预检失败（visudo -cf），未改动 ${f}"
      return 1
    fi
    if [[ -f "${f}" ]]; then
      existed=1
      backup_file "${f}" >/dev/null || { rm -f -- "${tmp}"; audit_log "sudoers_write" "${f}" "fail" "backup_failed"; die_action "备份 ${f} 失败，已中止写入"; return 1; }
      snap="$(mktemp "${SUDOERS_D_DIR}/.${u}.bak.XXXXXX")" \
        || { rm -f -- "${tmp}"; audit_log "sudoers_write" "${f}" "fail" "snapshot_failed"; die_action "创建回滚快照失败，已中止写入 ${f}"; return 1; }
      cp -a -- "${f}" "${snap}" || { rm -f -- "${tmp}" "${snap}"; audit_log "sudoers_write" "${f}" "fail" "snapshot_copy_failed"; die_action "复制回滚快照失败，已中止写入 ${f}"; return 1; }
    fi
    if ! mv -f -- "${tmp}" "${f}"; then
      rm -f -- "${tmp}"
      [[ -n "${snap}" ]] && rm -f -- "${snap}"
      audit_log "sudoers_write" "${f}" "fail" "mv_failed"
      die_action "原子替换 ${f} 失败"
      return 1
    fi
    if ! visudo -c >/dev/null 2>&1; then
      if (( existed )) && [[ -n "${snap}" && -f "${snap}" ]]; then
        mv -f -- "${snap}" "${f}" 2>/dev/null || rm -f -- "${f}"
      else
        rm -f -- "${f}"
      fi
      [[ -n "${snap}" ]] && rm -f -- "${snap}"
      audit_log "sudoers_write" "${f}" "rollback" "visudo_postcheck_failed"
      die_action "sudoers 全局校验失败（visudo -c），已回滚/删除 ${f}"
      return 1
    fi
    st="$(sudo_state "${u}")"
    if [[ "${st}" != "yes" ]]; then
      if (( existed )) && [[ -n "${snap}" && -f "${snap}" ]]; then
        mv -f -- "${snap}" "${f}" 2>/dev/null || rm -f -- "${f}"
      else
        rm -f -- "${f}"
      fi
      [[ -n "${snap}" ]] && rm -f -- "${snap}"
      audit_log "sudoers_write" "${f}" "rollback" "postcheck=${st}"
      die_action "已写入 ${f} 但 sudo -l 仍显示 NOPASSWD 未生效（${st}），已回滚/删除：确认 /etc/sudoers 里 includedir 未被注释"
      return 1
    fi
    [[ -n "${snap}" ]] && rm -f -- "${snap}"
    audit_log "sudoers_write" "${f}" "ok" "user=${u}"
    log "已开启免密并通过 sudo -l 确认：${f}"
  else
    if [[ -f "${f}" ]]; then
      _rm_sudoers_file "${f}" "删除 ${f} 后 sudoers 校验失败，请立即检查 ${SUDOERS_D_DIR}/" || return 1
      log "已删除本项目管理的 ${f}"
    else
      log "本项目未管理 ${f}（免密可能来自其他 sudoers 规则），不删除其他文件"
    fi
    st="$(sudo_state "${u}")"
    case "${st}" in
      yes)     warn "重新查询后 ${u} 的 NOPASSWD 仍然有效：其他 sudoers 规则仍在放行免密（本程序未改动它们）" ;;
      unknown) warn "重新查询 sudo 权限失败，无法确认免密是否已关闭，请手动核对 sudoers" ;;
      *)       log "重新查询确认：${u} 已无 NOPASSWD 免密" ;;
    esac
  fi
}

user_do_sudo_group() {
  local u out rc=0
  need_admin || return 1
  u="${ADMIN_USER}"
  user_is_nonroot "${u}" || { die_action "拒绝修改非普通用户 ${u} 的 sudo 组"; return 1; }
  if user_in_sudo_group "${u}"; then
    is_sole_allowusers_nonroot "${u}" && { die_action "硬拦截：${u} 是 sshd AllowUsers 中唯一的非 root 管理员，禁止移出 sudo 组（否则将失去特权管理能力）"; return 1; }
    ask_yesno "当前 ${u} 在 sudo 组中，确认移出 sudo 组？" n || return 0
    if command -v gpasswd >/dev/null 2>&1; then out="$(gpasswd -d "${u}" sudo 2>&1)" || rc=$?
    elif command -v deluser >/dev/null 2>&1; then out="$(deluser "${u}" sudo 2>&1)" || rc=$?
    else die_action "未找到 gpasswd 或 deluser 命令，无法移出 sudo 组"; return 1; fi
    (( rc == 0 )) || { die_action "将 ${u} 移出 sudo 组失败（退出码 ${rc}）：${out:-无输出}"; return 1; }
    ! user_in_sudo_group "${u}" || { die_action "移出命令返回 0，但复查 ${u} 仍在 sudo 组中"; return 1; }
    log "已将 ${u} 移出 sudo 组"
    if [[ "$(sudo_state "${u}")" == "yes" ]]; then
      warn "注意：${u} 当前仍存在有效的 NOPASSWD 免密规则（如 ${SUDOERS_D_DIR}/${u}）"
    fi
  else
    ask_yesno "当前 ${u} 不在 sudo 组中，确认加入 sudo 组？" y || return 0
    out="$(usermod -aG sudo "${u}" 2>&1)" || rc=$?
    (( rc == 0 )) || { die_action "将 ${u} 加入 sudo 组失败（退出码 ${rc}）：${out:-无输出}"; return 1; }
    user_in_sudo_group "${u}" || { die_action "usermod 返回 0，但复查 ${u} 仍不在 sudo 组中"; return 1; }
    log "已将 ${u} 加入 sudo 组"
  fi
  return 0
}

user_do_sudo_menu() {   # 菜单 4 项 3：sudo 组与 NOPASSWD 免密管理
  local u grp_badge nopw_badge
  need_admin || return 1
  u="${ADMIN_USER}"
  user_in_sudo_group "${u}" && grp_badge="$(ui_badge ok "在 sudo 组")" || grp_badge="$(ui_badge none "不在 sudo 组")"
  case "$(sudo_state "${u}")" in
    yes) nopw_badge="$(ui_badge ok "开（NOPASSWD 生效）")" ;;
    no)  nopw_badge="$(ui_badge none "关（需密码）")" ;;
    *)   nopw_badge="$(ui_badge warn "未知")" ;;
  esac
  ui_box_top "sudo 权限与免密管理 · ${u}"
  ui_box_kv "sudo 组"  "${grp_badge}"
  ui_box_kv "NOPASSWD" "${nopw_badge}"
  ui_box_sec "操作"
  ui_box_item 1 "加入 / 移出 sudo 组"
  ui_box_item 2 "sudo 免密（NOPASSWD）开 / 关"
  ui_box_quit "取消"
  ui_box_end
  ask_menu "选择 sudo 操作" 2
  case "${UI_REPLY}" in
    0) return 0 ;;
    1) user_do_sudo_group ;;
    2) user_do_sudo ;;
  esac
}

_ak_format_line() {
  local line="$1" fp="" ktype="" kprev=""
  if [[ "${line}" =~ ^(sk-)?(ssh|ecdsa)- ]] && command -v ssh-keygen >/dev/null 2>&1; then
    fp="$(printf '%s\n' "${line}" | ssh-keygen -lf - 2>/dev/null | tr -d '\r')" || true
    fp="${fp%%$'\n'*}"
    if [[ -n "${fp}" ]]; then
      printf '%s' "${fp}"
      return 0
    fi
  fi
  if [[ "${line}" =~ ^(sk-)?(ssh|ecdsa)- ]]; then
    ktype="${line%% *}"
    if (( ${#line} > 52 )); then
      kprev="${line:0:32}...${line: -16}"
    else
      kprev="${line}"
    fi
    printf '%s (%s)' "${ktype}" "${kprev}"
  elif (( ${#line} > 52 )); then
    printf '%s...%s' "${line:0:32}" "${line: -16}"
  else
    printf '%s' "${line}"
  fi
}

user_do_key_add_manual() {
  local line added=0 skipped=0 dup=0 ak k ex
  local -a newl=()
  need_admin || return 1
  printf '粘贴公钥（每行一个，输入空行结束）：\n'
  while IFS= read -r line; do
    line="${line%$'\r'}"
    [[ -z "${line}" ]] && break
    v_pubkey "${line}" >/dev/null 2>&1 || { warn "跳过非法公钥行：${line:0:40}"; continue; }
    newl+=("${line}")
  done
  (( ${#newl[@]} > 0 )) || { log "没有新增公钥（输入为空或全部非法）"; return 0; }
  ak="$(ak_path)"
  [[ -n "${ak}" ]] || { die_action "无法解析 ${ADMIN_USER} 的主目录"; return 1; }
  AK_LINES=()
  [[ -f "${ak}" ]] && mapfile -t AK_LINES < "${ak}"
  for k in "${newl[@]}"; do
    dup=0
    if (( ${#AK_LINES[@]} > 0 )); then
      for ex in "${AK_LINES[@]}"; do
        if [[ "${ex}" == "${k}" ]]; then dup=1; break; fi
      done
    fi
    if (( dup )); then
      skipped=$((skipped + 1))
    else
      AK_LINES+=("${k}")
      added=$((added + 1))
    fi
  done
  if (( added == 0 )); then
    log "以上 ${#newl[@]} 把公钥已全部存在或重复（跳过重复 ${skipped} 把，未改动文件）"
    return 0
  fi
  [[ -f "${ak}" ]] && { backup_file "${ak}" >/dev/null || true; }
  ak_write_lines || return 1
  log "已追加 ${added} 个公钥到 ${ak}（跳过重复 ${skipped} 把，当前共 $(ak_count) 把）"
}

user_do_key_add_github() {
  local gh_user="" raw="" rc=0 line tmp_k="" fp_out="" ak k ex dup=0 added=0 skipped=0 ktype kprev
  local -a newl=()
  need_admin || return 1
  gh_user="$(ask_input_opt "输入 GitHub 用户名（仅允许字母、数字、单连字符）" v_github_user_opt "取消")" \
    || { die_action "输入中断"; return 1; }
  [[ -n "${gh_user}" ]] || { log "已取消从 GitHub 拉取公钥"; return 0; }
  command -v curl >/dev/null 2>&1 || { die_action "未找到 curl 命令，无法从 GitHub 拉取公钥"; return 1; }

  log "拉取 ${GITHUB_KEYS_BASE_URL}/${gh_user}.keys"
  raw="$(curl -fsSL --connect-timeout 10 --max-time 20 --max-filesize 65536 "${GITHUB_KEYS_BASE_URL}/${gh_user}.keys" 2>/dev/null)" || rc=$?
  raw="${raw//$'\r'/}"
  if (( rc != 0 )) || [[ -z "${raw}" ]]; then
    die_action "从 GitHub 拉取公钥失败或响应为空（${gh_user}，exit ${rc}）"
    return 1
  fi

  while IFS= read -r line; do
    line="${line%$'\r'}"
    [[ -n "${line}" ]] || continue
    v_pubkey "${line}" >/dev/null 2>&1 || { warn "跳过非法公钥行：${line:0:40}"; continue; }
    newl+=("${line}")
  done <<< "${raw}"
  if (( ${#newl[@]} == 0 )); then
    die_action "未从 GitHub 响应中解析到任何合法公钥（${gh_user}）"
    return 1
  fi

  tmp_k="$(mktemp)" || { die_action "创建临时公钥校验文件失败"; return 1; }
  if ! printf '%s\n' "${newl[@]}" > "${tmp_k}"; then
    rm -f -- "${tmp_k}"
    die_action "写入临时公钥校验文件失败"
    return 1
  fi

  printf '从 GitHub (%s) 获取到 %d 把合法公钥：\n' "${gh_user}" "${#newl[@]}"
  if command -v ssh-keygen >/dev/null 2>&1; then
    fp_out="$(ssh-keygen -lf "${tmp_k}" 2>/dev/null | tr -d '\r')" || true
    if [[ -n "${fp_out}" ]]; then
      while IFS= read -r line; do
        [[ -n "${line}" ]] && printf '  %s\n' "${line}"
      done <<< "${fp_out}"
    else
      warn "ssh-keygen -lf 未返回指纹，无法校验指纹；以下仅展示公钥类型与截断文本："
      for k in "${newl[@]}"; do
        ktype="${k%% *}"
        kprev="${k:0:32}...${k: -16}"
        printf '  %s (%s)\n' "${ktype}" "${kprev}"
      done
    fi
  else
    warn "未检测到 ssh-keygen 命令，无法校验 SHA256 指纹！以下仅展示公钥类型与前后截断文本："
    for k in "${newl[@]}"; do
      ktype="${k%% *}"
      kprev="${k:0:32}...${k: -16}"
      printf '  %s (%s)\n' "${ktype}" "${kprev}"
    done
  fi
  rm -f -- "${tmp_k}"
  tmp_k=""

  ask_yesno "已核对以上 ${#newl[@]} 把公钥，确认追加到 ${ADMIN_USER} 的 authorized_keys？" n \
    || { log "已取消追加公钥"; return 0; }

  ak="$(ak_path)"
  [[ -n "${ak}" ]] || { die_action "无法解析 ${ADMIN_USER} 的主目录"; return 1; }
  AK_LINES=()
  [[ -f "${ak}" ]] && mapfile -t AK_LINES < "${ak}"
  for k in "${newl[@]}"; do
    dup=0
    if (( ${#AK_LINES[@]} > 0 )); then
      for ex in "${AK_LINES[@]}"; do
        if [[ "${ex}" == "${k}" ]]; then dup=1; break; fi
      done
    fi
    if (( dup )); then
      skipped=$((skipped + 1))
    else
      AK_LINES+=("${k}")
      added=$((added + 1))
    fi
  done
  if (( added == 0 )); then
    log "以上 ${#newl[@]} 把公钥已全部存在于 ${ak}（跳过重复 ${skipped} 把，未改动文件）"
    return 0
  fi
  [[ -f "${ak}" ]] && { backup_file "${ak}" >/dev/null || true; }
  ak_write_lines || return 1
  log "已从 GitHub (${gh_user}) 新增 ${added} 把公钥到 ${ak}（跳过重复 ${skipped} 把，当前共 $(ak_count) 把）"
}

user_do_key_add() {
  need_admin || return 1
  ui_box_top "追加 SSH 公钥 · ${ADMIN_USER}"
  ui_box_item 1 "手动粘贴公钥"
  ui_box_item 2 "从 GitHub 拉取公钥（校验指纹）"
  ui_box_quit "取消"
  ui_box_end
  ask_menu "选择公钥来源" 2 "取消"
  case "${UI_REPLY}" in
    0) log "已取消追加公钥"; return 0 ;;
    1) user_do_key_add_manual ;;
    2) user_do_key_add_github ;;
  esac
}

user_do_key_del() {
  local ak pick del i n=0 eff="" pwd_st="" valid_cnt=0
  local -a raw=() idx=()
  need_admin || return 1
  ak="$(ak_path)"
  [[ -n "${ak}" ]] || { die_action "无法解析 ${ADMIN_USER} 的主目录"; return 1; }
  [[ -f "${ak}" ]] || { log "尚无 ${ak}"; return 0; }
  mapfile -t raw < "${ak}"
  for i in "${!raw[@]}"; do
    [[ -n "${raw[i]}" ]] || continue
    idx+=("${i}")
  done
  n="${#idx[@]}"
  (( n > 0 )) || { log "文件为空，无可删除的行"; return 0; }
  ui_box_top "删除 authorized_keys 公钥"
  for i in "${!idx[@]}"; do
    ui_box_item "$((i + 1))" "$(_ak_format_line "${raw[idx[i]]}")"
  done
  ui_box_end
  while :; do
    read -rp "删除第几行？[1-${n}]（回车=取消）: " pick || die "输入中断"
    [[ -z "${pick}" ]] && return 0
    [[ "${pick}" =~ ^[0-9]+$ ]] && (( 10#${pick} >= 1 && 10#${pick} <= n )) && break
    warn "无效输入：请输入 1-${n}"
  done
  del="${idx[10#${pick} - 1]}"
  if [[ "${raw[del]}" =~ ^(sk-)?(ssh|ecdsa)- ]]; then
    eff="$(ssh_eff)"
    pwd_st="$(eff_val "${eff}" passwordauthentication)"
    for i in "${!raw[@]}"; do
      [[ "${raw[i]}" =~ ^(sk-)?(ssh|ecdsa)- ]] && valid_cnt=$((valid_cnt + 1))
    done
    if [[ -n "${eff}" && "${pwd_st,,}" == "no" ]] && is_sole_allowusers_nonroot "${ADMIN_USER}" "${eff}" && (( valid_cnt <= 1 )); then
      die_action "硬拦截：已禁用密码登录且 ${ADMIN_USER} 是 sshd AllowUsers 唯一的非 root 管理员，删除最后一把公钥将导致永久锁死；请先追加新公钥后再删除旧公钥"
      return 1
    fi
  fi
  printf '将删除：%s\n' "$(_ak_format_line "${raw[del]}")"
  ask_yesno "确认删除这一行？" n || return 0
  AK_LINES=()
  for i in "${!raw[@]}"; do [[ "${i}" == "${del}" ]] || AK_LINES+=("${raw[i]}"); done
  backup_file "${ak}" >/dev/null || true
  ak_write_lines || return 1
  log "已删除 1 行，其余行与权限保持不变（当前 $(ak_count) 把）"
}

user_do_switch() {
  local u previous="${ADMIN_USER}"
  select_admin_user --allow-new || return 0
  u="${ADMIN_USER}"
  if user_exists "${u}"; then
    log "用户 ${u} 已存在，切换为管理目标"
  else
    ask_yesno "用户 ${u} 不存在，确认创建普通用户？" y || { ADMIN_USER="${previous}"; return 0; }
    add_nonroot_user "${u}" || { ADMIN_USER="${previous}"; die_action "创建用户 ${u} 失败（见上方 adduser 输出）"; return 1; }
    user_exists "${u}" || { ADMIN_USER="${previous}"; die_action "adduser 返回成功但 ${u} 仍不存在，未切换管理目标"; return 1; }
    if ask_yesno "将 ${u} 加入 sudo 组？" y; then
      usermod -aG sudo "${u}" || { ADMIN_USER="${previous}"; die_action "用户 ${u} 已创建，但加入 sudo 组失败；请手动 usermod -aG sudo ${u}"; return 1; }
      log "已创建 ${u} 并加入 sudo 组"
    else
      log "已创建普通用户 ${u}（未加入 sudo 组）"
    fi
    user_do_initial_password "${u}" || { ADMIN_USER="${previous}"; die_action "用户 ${u} 已创建，但随机密码设置失败；可稍后在菜单 4 项 2 重试"; return 1; }
  fi
  ADMIN_USER="${u}"
}

user_do_show_keys() {
  local ak line perms i=0
  ak="$(ak_path)"
  [[ -n "${ak}" && -f "${ak}" ]] || { log "尚无 ${ak:-authorized_keys}"; return 0; }
  ui_box_top "authorized_keys · ${ak}"
  while IFS= read -r line; do
    [[ -n "${line}" ]] || continue
    i=$((i + 1)); ui_box_item "${i}" "$(_ak_format_line "${line}")"
  done < "${ak}"
  (( i > 0 )) || ui_box_line "${C_D}（文件为空）${C_0}"
  perms="$(ls -l "${ak}" 2>/dev/null || true)"
  [[ -n "${perms}" ]] && { ui_box_sec "文件权限"; ui_box_line "${C_D}${perms}${C_0}"; }
  ui_box_end
}

_pad_col() {
  local s="$1" target_w="$2" pad
  _disp_w "${s}"
  pad=$(( target_w - DW )); (( pad < 1 )) && pad=1
  printf '%s%*s' "${s}" "${pad}" ''
}

_user_allowusers_col() {
  local u="$1" eff="$2" matched
  [[ -n "${eff}" ]] || { printf '未知'; return 0; }
  ssh_allowusers_has_directive "${eff}" || { printf '未限制'; return 0; }
  matched="$(user_allowusers_matched_tokens "${u}" "${eff}")"
  if [[ -n "${matched}" ]]; then
    [[ "${matched}" == "${u}" ]] && printf '允许' || printf '允许(%s)' "${matched}"
  else
    printf '未列入'
  fi
}

_user_sess_count() {
  local u="$1" who_out="$2" n
  command -v who >/dev/null 2>&1 || { printf '?'; return 0; }
  [[ -n "${who_out}" ]] || { printf '0'; return 0; }
  n="$(awk -v u="${u}" '$1==u{c++} END{print c+0}' <<<"${who_out}")" || true
  printf '%s' "${n:-0}"
}

_user_proc_count() {
  local u="$1" out="" n
  if command -v pgrep >/dev/null 2>&1; then
    out="$(pgrep -u "${u}" 2>/dev/null | tr -d '\r')" || true
  elif command -v ps >/dev/null 2>&1; then
    out="$(ps -u "${u}" -o pid= 2>/dev/null | tr -d '\r')" || true
  else
    printf '?'; return 0
  fi
  [[ -n "${out}" ]] || { printf '0'; return 0; }
  n="$(grep -c '[^[:space:]]' <<<"${out}" || true)"
  printf '%s' "${n:-0}"
}

user_do_overview() {   # 菜单 4 项 7：只读查看系统用户总览
  local eff who_out="" u uid grp_s pw pw_s nopw_s
  local -a users=() humans=()
  eff="$(ssh_eff)"
  command -v who >/dev/null 2>&1 && who_out="$(who 2>/dev/null | tr -d '\r')" || true
  user_exists root && users+=("root")
  mapfile -t humans < <(human_users | LC_ALL=C sort)
  for u in "${humans[@]}"; do [[ -n "${u}" && "${u}" != "root" ]] && users+=("${u}"); done
  ui_box_top "系统用户总览（只读）"
  ui_box_end
  (( ${#users[@]} > 0 )) || { log "未发现 root 或可登录普通用户"; return 0; }
  printf '  %s%s%s%s%s%s%s%s\n' \
    "$(_pad_col "用户名" 14)" "$(_pad_col "UID" 7)" "$(_pad_col "sudo组" 8)" "$(_pad_col "密码" 10)" \
    "$(_pad_col "免密" 6)" "$(_pad_col "公钥" 7)" "$(_pad_col "AllowUsers" 16)" "会话/进程"
  for u in "${users[@]}"; do
    uid="$(id -u "${u}" 2>/dev/null || printf '?')"
    if [[ "${uid}" == "0" ]]; then
      grp_s="UID0"; nopw_s="UID0"
    else
      user_in_sudo_group "${u}" && grp_s="是" || grp_s="否"
      case "$(sudo_state "${u}")" in yes) nopw_s="开" ;; no) nopw_s="关" ;; *) nopw_s="未知" ;; esac
    fi
    pw="$(pw_state "${u}")"
    case "${pw}" in P) pw_s="已设(P)" ;; L) pw_s="锁定(L)" ;; NP) pw_s="空(NP)" ;; *) pw_s="${pw}" ;; esac
    printf '  %s%s%s%s%s%s%s%s\n' \
      "$(_pad_col "${u}" 14)" "$(_pad_col "${uid}" 7)" "$(_pad_col "${grp_s}" 8)" "$(_pad_col "${pw_s}" 10)" \
      "$(_pad_col "${nopw_s}" 6)" "$(_pad_col "$(user_ak_count "${u}")把" 7)" "$(_pad_col "$(_user_allowusers_col "${u}" "${eff}")" 16)" \
      "$(_user_sess_count "${u}" "${who_out}")会话/$(_user_proc_count "${u}")进程"
  done
  printf '\n  %s注：Linux 仅在 /etc/shadow 保存密码单向哈希，无法反查明文密码（P=已设密码，L=已锁定，NP=空密码）。%s\n' "${C_D}" "${C_0}"
}

user_do_delete() {   # 菜单 4 项 8：高危删除普通用户（含三道 fail-closed 硬拦截）
  local target uid eff pids proc_detail cron_out="" cf hits="" cron_d_hits="" svc_hits="" confirm_u="" rm_home=0 in_allowusers=0 sudoers_f del_out="" del_rc=0 cur_port="" i=1 c
  local -a cands=() del_cmd=()
  mapfile -t cands < <(human_users | LC_ALL=C sort)
  (( ${#cands[@]} > 0 )) || { log "当前无可删除的可登录普通用户（已排除 root 与 UID < 1000 系统账号）"; return 0; }
  ui_box_top "删除普通用户（高危）"
  ui_box_line "${C_D}已排除 root 与 UID < 1000 系统账号${C_0}"
  for c in "${cands[@]}"; do ui_box_item "${i}" "${c} (UID $(id -u "${c}" 2>/dev/null || printf '?'))"; i=$((i + 1)); done
  ui_box_quit "取消"
  ui_box_end
  ask_menu "选择要删除的普通用户" "${#cands[@]}" "取消"
  [[ "${UI_REPLY}" == "0" ]] && return 0
  target="${cands[UI_REPLY - 1]}"

  user_exists "${target}" || { die_action "用户 ${target} 不存在"; return 1; }
  uid="$(id -u "${target}" 2>/dev/null || true)"
  [[ "${uid}" =~ ^[0-9]+$ ]] && (( uid >= 1000 && uid < 60000 )) && [[ "${target}" != "root" ]] \
    || { die_action "硬拦截：仅允许删除 UID 1000-59999 的普通用户（拒绝操作 ${target}）"; return 1; }
  ! is_current_operator_user "${target}" \
    || { die_action "硬拦截：禁止删除当前登录操作用户 ${target}（SUDO_USER / logname / who 命中）"; return 1; }
  eff="$(ssh_eff)"
  ! is_sole_allowusers_nonroot "${target}" "${eff}" \
    || { die_action "硬拦截：${target} 是 sshd AllowUsers 中唯一的非 root 用户，禁止删除（请先添加并验证其他管理员）"; return 1; }
  { [[ -n "${eff}" ]] || (( ${#cands[@]} > 1 )); } \
    || { die_action "硬拦截：sshd -T 读取失败且全机仅剩 ${target} 1 个可登录普通用户，拒绝删除（防锁死）"; return 1; }

  if command -v pgrep >/dev/null 2>&1; then
    pids="$(pgrep -u "${target}" 2>/dev/null | tr -d '\r')" || true
    if [[ -n "${pids}" ]]; then
      warn "检测到用户 ${target} 当前存在活跃进程："
      proc_detail="$(ps -u "${target}" -o pid=,comm=,args= 2>/dev/null | tr -d '\r')" || true
      printf '%s\n' "${proc_detail:-${pids}}"
      ask_yesno "该用户仍有活跃进程，确认继续删除 ${target}？" n || { log "已取消删除 ${target}"; return 0; }
    fi
  fi

  if command -v crontab >/dev/null 2>&1; then
    cron_out="$(LC_ALL=C crontab -u "${target}" -l 2>/dev/null | tr -d '\r' | grep -vE '^[[:space:]]*(#|$)' || true)"
    if [[ -n "${cron_out}" ]]; then
      warn "检测到用户 ${target} 存在个人 crontab 任务："
      printf '%s\n' "${cron_out}"
    fi
  fi
  if [[ -d "${CRON_D_DIR}" ]]; then
    cron_d_hits=""
    for cf in "${CRON_D_DIR}"/*; do
      [[ -f "${cf}" ]] || continue
      [[ "$(basename "${cf}")" == .* ]] && continue
      hits="$(awk -v u="${target}" '
        { sub(/\r$/, "") }
        /^[[:space:]]*(#|$)/ { next }
        /^[[:space:]]*[A-Za-z_][A-Za-z0-9_]*[[:space:]]*=/ { next }
        $1 ~ /^@/ { if ($2 == u) print FILENAME ": " $0; next }
        NF >= 7 && $6 == u { print FILENAME ": " $0 }
      ' "${cf}" 2>/dev/null || true)"
      [[ -n "${hits}" ]] && cron_d_hits+="${hits}"$'\n'
    done
    if [[ -n "${cron_d_hits}" ]]; then
      warn "检测到 ${CRON_D_DIR} 中存在引用用户 ${target} 的定时任务："
      printf '%s' "${cron_d_hits}"
    fi
  fi
  if [[ -d "${SYSTEMD_UNIT_DIR}" ]]; then
    svc_hits="$(grep -rsnE "^[[:space:]]*User[[:space:]]*=[[:space:]]*${target}[[:space:]]*$" "${SYSTEMD_UNIT_DIR}" 2>/dev/null || true)"
    if [[ -n "${svc_hits}" ]]; then
      warn "检测到 ${SYSTEMD_UNIT_DIR} 中存在使用 User=${target} 的服务单元："
      printf '%s\n' "${svc_hits}"
    fi
  fi

  ui_gate_top "高危删除普通用户 · ${target}"
  ui_gate_line "风险后果：账号 ${target} 将被立即删除，相关 sudoers 片段将被清理。"
  ui_gate_line "若其仍在 sshd AllowUsers 中，需随后在主菜单 5 重新应用 SSH 加固。"
  ui_gate_line "必做动作：确认该用户无需保留后再输入完整用户名 ${target}。"
  ui_gate_end
  read -rp "高危操作：输入目标用户名 ${target} 全拼以确认删除（回车=取消）: " confirm_u || die "输入中断"
  [[ "${confirm_u}" == "${target}" ]] || { log "用户名不匹配，已取消删除 ${target}"; return 0; }
  ask_yesno "同时删除 ${target} 的主目录（默认保留）？" n && rm_home=1
  user_in_allowusers "${target}" "${eff}" && in_allowusers=1

  sudoers_f="${SUDOERS_D_DIR}/${target}"
  if [[ -f "${sudoers_f}" ]]; then
    _rm_sudoers_file "${sudoers_f}" "删除 ${sudoers_f} 后 visudo -c 校验失败，已中止删除用户；备份位于 ${BK_ROOT}/" || return 1
    log "已备份并清理 ${sudoers_f}（visudo -c 通过）"
  fi

  if command -v deluser >/dev/null 2>&1; then
    del_cmd=(deluser); (( rm_home )) && del_cmd+=(--remove-home)
  elif command -v userdel >/dev/null 2>&1; then
    del_cmd=(userdel); (( rm_home )) && del_cmd+=(-r)
  else
    die_action "未找到 deluser 或 userdel 命令，无法删除用户"; return 1
  fi
  del_out="$("${del_cmd[@]}" "${target}" 2>&1)" || del_rc=$?
  (( del_rc == 0 )) || { audit_log "user_delete" "${target}" "fail" "rc=${del_rc}"; die_action "删除用户 ${target} 失败（退出码 ${del_rc}）：${del_out:-无输出}"; return 1; }
  ! user_exists "${target}" || { audit_log "user_delete" "${target}" "fail" "still_exists"; die_action "删除命令返回 0，但用户 ${target} 仍存在"; return 1; }
  audit_log "user_delete" "${target}" "ok" "rm_home=${rm_home}"
  (( rm_home )) && log "已删除用户 ${target} 及其主目录" || log "已删除用户 ${target}（主目录已保留）"

  [[ "${ADMIN_USER}" == "${target}" ]] && { ADMIN_USER=""; auto_detect_admin; }
  if (( in_allowusers )); then
    warn "提示：${target} 仍在 sshd AllowUsers 白名单中（如不清理，sshd 配置将残留已删账号）。"
    if ask_yesno "是否立即重新应用 SSH 加固以从 AllowUsers 中清理 ${target}？" n; then
      cur_port="$(sshd_port)"
      if [[ -n "${cur_port}" ]]; then
        ssh_harden "${cur_port}" || warn "SSH 加固未完成，请稍后前往主菜单 5 重新应用以清理 AllowUsers。"
      else
        warn "无法读取当前 sshd 端口（sshd -T 失败），请前往主菜单 5 手动处理。"
      fi
    else
      warn "已跳过自动清理；请前往主菜单 5 重新应用 SSH 加固以从 AllowUsers 中清理 ${target}。"
    fi
  fi
  return 0
}

ensure_user_target() {
  _admin_ready && return 0
  user_do_switch || return 1
  need_admin
}

user_run_with_admin() {
  ensure_user_target || return 0
  "$1"
}

user_menu() {
  local pw sudo_st keys eff matched title_tag dash
  local st_pw st_grp st_sudo st_key st_au
  auto_detect_admin
  while :; do
    dash="$(ui_badge none "—（先选 1 指定或执行操作时选择）")"
    st_pw="${dash}"; st_grp="${dash}"; st_sudo="${dash}"; st_key="${dash}"; st_au="${dash}"
    if [[ -n "${ADMIN_USER}" ]] && user_exists "${ADMIN_USER}"; then
      pw="$(pw_state "${ADMIN_USER}")"; sudo_st="$(sudo_state "${ADMIN_USER}")"
      keys="$(ak_count)"; eff="$(ssh_eff)"
      title_tag="${C_G}${ADMIN_USER}${C_0}"
      case "${pw}" in
        P)  st_pw="$(ui_badge ok "已设置")" ;;
        L)  st_pw="$(ui_badge warn "已锁定（L）")" ;;
        NP) st_pw="$(ui_badge warn "未设置（NP）")" ;;
        *)  st_pw="$(ui_badge none "${pw}")" ;;
      esac
      user_in_sudo_group "${ADMIN_USER}" && st_grp="$(ui_badge ok "在 sudo 组")" || st_grp="$(ui_badge none "不在 sudo 组")"
      case "${sudo_st}" in
        yes) st_sudo="$(ui_badge ok "开（NOPASSWD 生效）")" ;;
        no)  st_sudo="$(ui_badge none "关（需密码）")" ;;
        *)   st_sudo="$(ui_badge warn "未知（sudo -l 查询失败）")" ;;
      esac
      [[ "${keys}" -gt 0 ]] && st_key="$(ui_badge ok "${keys} 把")" || st_key="$(ui_badge warn "0 把")"
      if [[ -z "${eff}" ]]; then
        st_au="$(ui_badge warn "未知（sshd -T 失败）")"
      elif ! ssh_allowusers_has_directive "${eff}"; then
        st_au="$(ui_badge none "未限制（未配置 AllowUsers）")"
      else
        matched="$(user_allowusers_matched_tokens "${ADMIN_USER}" "${eff}")"
        [[ -n "${matched}" ]] && st_au="$(ui_badge ok "命中（${matched}）")" || st_au="$(ui_badge warn "未命中（不在白名单）")"
      fi
    elif [[ -n "${ADMIN_USER}" ]]; then
      title_tag="${C_Y}${ADMIN_USER}（不存在）${C_0}"
    else
      title_tag="${C_Y}未指定${C_0}"
    fi

    scr_clear
    ui_box_top "用户、密码、sudo 与密钥 · ${title_tag}"
    ui_box_sec "当前目标状态"
    ui_box_kv "登录密码"   "${st_pw}"
    ui_box_kv "sudo 组"    "${st_grp}"
    ui_box_kv "sudo 免密"  "${st_sudo}"
    ui_box_kv "公钥"       "${st_key}"
    ui_box_kv "AllowUsers" "${st_au}"
    ui_box_sec "操作"
    ui_box_item 1 "切换 / 新建用户"
    ui_box_item 2 "设置或修改密码（含 root / 锁定）"
    ui_box_item 3 "sudo 权限与免密管理"
    ui_box_item 4 "追加公钥"
    ui_box_item 5 "删除公钥（按行）"
    ui_box_item 6 "查看 authorized_keys"
    ui_box_item 7 "查看系统用户总览（只读）"
    ui_box_item 8 "删除普通用户（高危）"
    ui_box_quit
    ui_box_end
    ask_menu "选择操作" 8
    case "${UI_REPLY}" in
      0) return 0 ;;
      1) act user_do_switch ;;
      2) act user_do_password_menu ;;
      3) act user_run_with_admin user_do_sudo_menu ;;
      4) act user_run_with_admin user_do_key_add ;;
      5) act user_run_with_admin user_do_key_del ;;
      6) act user_run_with_admin user_do_show_keys ;;
      7) act user_do_overview ;;
      8) act user_do_delete ;;
    esac
    page_wait "按回车返回用户菜单…"
  done
}

# ============ 模块 5：UFW 与 SSH ============
do_scan_dropins() {
  local f hits
  [[ -d "${SSHD_D}" ]] || return 0
  for f in "${SSHD_D}"/*.conf; do
    [[ -f "${f}" && "${f}" != "${HARD}" ]] || continue
    hits="$(grep -oiE '^[[:space:]]*(Port|PermitRootLogin|AllowUsers|PasswordAuthentication|KbdInteractiveAuthentication|ChallengeResponseAuthentication|PermitEmptyPasswords|X11Forwarding|ClientAliveInterval|ClientAliveCountMax)[[:space:]]' "${f}" 2>/dev/null | awk '{print $1}' | sort -u | tr '\n' ' ' | sed 's/ *$//')" || true
    if [[ -n "${hits}" ]]; then
      if [[ "${f}" < "${HARD}" ]]; then
        warn "警告：${f} 排序在 01- 之前且含 ${hits}，会压过本程序的配置。"
      else
        warn "提示：${f} 含 ${hits}，但排序在 01- 之后，被 01- 压住、不会生效。"
      fi
    fi
  done
}

sshd_allowusers_tokens() {   # 从 sshd -T 提取存在的非 root AllowUsers 列表（空格分隔）
  local entries tok u
  local -a out=()
  entries="$(ssh_allowusers_entries)"
  [[ -n "${entries}" ]] || return 0
  while IFS= read -r tok; do
    [[ -n "${tok}" ]] || continue
    u="${tok%%@*}"
    [[ -n "${u}" && "${u}" != "root" ]] && user_exists "${u}" && out+=("${tok}")
  done <<< "${entries}"
  (( ${#out[@]} > 0 )) && printf '%s' "${out[*]}"
  return 0
}

sshd_allowusers_raw() {   # 从 sshd -T 提取完整 allowusers 列表（空格分隔，含顺序）
  awk 'tolower($1)=="allowusers"{for(i=2;i<=NF;i++) printf "%s%s", (n++?" ":""), $i}' <<<"$1"
}

resolve_harden_allowusers() {   # 解析加固要写入的 AllowUsers，写入 HARDEN_ALLOWUSERS
  local existing_au
  local -a au_arr=()
  HARDEN_ALLOWUSERS=""
  existing_au="$(sshd_allowusers_tokens)"
  [[ -n "${existing_au}" ]] && read -ra au_arr <<< "${existing_au}"
  if (( ${#au_arr[@]} >= 2 )) && ask_yesno "检测到当前 sshd 已配置多个非 root AllowUsers（${existing_au}），沿用该白名单？" y; then
    HARDEN_ALLOWUSERS="${existing_au}"; return 0
  fi
  if [[ -z "${ADMIN_USER}" ]] || ! user_exists "${ADMIN_USER}" || ! user_is_nonroot "${ADMIN_USER}"; then
    resolve_admin_user || true
  fi
  need_admin || return 1
  getent passwd "${ADMIN_USER}" >/dev/null 2>&1 || { die_action "系统用户 ${ADMIN_USER} 不存在。AllowUsers 写它会让所有账号（含当前会话）下次登录被拒"; return 1; }
  user_is_nonroot "${ADMIN_USER}" || { die_action "SSH 加固必须使用非 root 管理员账号（UID 0 禁止）"; return 1; }
  HARDEN_ALLOWUSERS="${ADMIN_USER}"
}

ufw_precheck() {   # ufw_precheck <当前端口> <目标端口>：UFW active 时强制检查放行；否则要求显式确认外部防火墙
  local cur="$1" target="$2" st="未安装"
  if command -v ufw >/dev/null 2>&1; then fw_refresh; st="$(fw_state)"; fi
  if [[ "${st}" == "active" ]]; then
    fw_has_rule "${target}/tcp" || { die_action "ufw 已启用但未放行 ${target}/tcp。请先用本菜单 2 放行（铁律：UFW 先于 sshd）"; return 1; }
    if [[ "${cur}" != "${target}" ]] && ! fw_has_rule "${cur}/tcp"; then
      die_action "迁移期间旧端口 ${cur}/tcp 必须保持放行（闸门二确认前不能断退路）。请先用本菜单 2 放行"
      return 1
    fi
    return 0
  fi
  warn "ufw 当前状态：${st}（本脚本不会自动放行外部防火墙 / nftables / iptables）"
  if [[ "${cur}" != "${target}" ]]; then
    warn "端口迁移期间须在云安全组或现有防火墙中同时放行新端口 ${target}/tcp，并暂留旧端口 ${cur}/tcp"
  else
    warn "须确保云安全组或现有防火墙已放行 ${target}/tcp"
  fi
  ask_yesno "确认已在云安全组或其他防火墙放行 ${target}/tcp，继续 SSH 加固？" n \
    || { warn "已取消：请先放行目标端口或启用 UFW 后再加固"; return 1; }
}

ssh_harden_restore_hard() {
  local existed="$1" bak="$2"
  if (( existed )) && [[ -n "${bak}" && -f "${bak}/01-hardening.conf" ]]; then
    cp -a "${bak}/01-hardening.conf" "${HARD}" 2>/dev/null || true
  elif (( ! existed )); then
    rm -f -- "${HARD}"
  fi
}

_ssh_harden_abort() {
  local existed="$1" bak="$2" msg="$3" hint="${4:-}"
  ssh_harden_restore_hard "${existed}" "${bak}"
  audit_log "ssh_harden" "${HARD}" "rollback" "${msg}"
  die_action "${msg}"
  [[ -n "${hint}" ]] && warn "${hint}"
  return 1
}

ssh_harden() {   # ssh_harden <目标端口> [--key-verified]：写 drop-in + 闸门；成功 0，拒绝 1
  local target="$1" key_verified=0 cur actual listening ports migration=0 HARDEN_ALLOWUSERS="" eff_now login_hint_user gate1_prompt
  [[ "${2:-}" == "--key-verified" ]] && key_verified=1
  local hard_existed=0 prev_bak="" port_listening=1 desired eff_after pwd_after kbd_after root_after empty_after x11_after cai_after cacm_after kbd_key kbd_dir
  [[ -f "${SSHD_CFG}" ]] || { die_action "未找到 ${SSHD_CFG}"; return 1; }
  grep -qiE '^[[:space:]]*Include[[:space:]]' "${SSHD_CFG}" \
    || { die_action "需先在 sshd_config 启用 Include drop-in（本流程依赖 drop-in 覆盖）"; return 1; }
  resolve_harden_allowusers || return 1

  cur="$(sshd_port)"
  [[ -n "${cur}" ]] || { die_action "无法读取 sshd 当前端口（sshd -T 失败）。手动跑 sshd -T 看报错（常见：/run/sshd 缺失，mkdir -p /run/sshd）"; return 1; }
  [[ "${cur}" != "${target}" ]] && migration=1
  if (( migration )); then log "端口迁移：sshd 当前 ${cur} → 目标 ${target}"
  else log "sshd 已在端口 ${target}：只重写加固配置，无端口迁移"; fi

  ufw_precheck "${cur}" "${target}" || return 1

  eff_now="$(ssh_eff)"
  kbd_key="$(sshd_kbd_key "${eff_now}")"
  kbd_dir="$(sshd_kbd_directive "${eff_now}")"
  printf -v desired 'Port %s\nPermitRootLogin no\nPasswordAuthentication no\n%s no\nPubkeyAuthentication yes\nPermitEmptyPasswords no\nX11Forwarding no\nClientAliveInterval 300\nClientAliveCountMax 2\nAllowUsers %s\nMaxAuthTries 3' \
    "${target}" "${kbd_dir}" "${HARDEN_ALLOWUSERS}"
  if command -v ss >/dev/null 2>&1; then
    ports="$(ss_listen_ports)"
    grep -qE "[:.]${target}$" <<<"${ports}" || port_listening=0
  fi
  if (( port_listening )) && [[ -f "${HARD}" ]] && [[ "$(cat "${HARD}")" == "${desired}" ]] \
     && grep -qx 'passwordauthentication no' <<<"${eff_now}" \
     && grep -qx "${kbd_key} no" <<<"${eff_now}" \
     && grep -qx 'permitrootlogin no' <<<"${eff_now}" \
     && grep -qx 'permitemptypasswords no' <<<"${eff_now}" \
     && grep -qx 'x11forwarding no' <<<"${eff_now}" \
     && grep -qx 'clientaliveinterval 300' <<<"${eff_now}" \
     && grep -qx 'clientalivecountmax 2' <<<"${eff_now}" \
     && grep -qx "port ${target}" <<<"${eff_now}" \
     && [[ "$(sshd_allowusers_raw "${eff_now}")" == "${HARDEN_ALLOWUSERS,,}" ]] \
     && grep -qx 'maxauthtries 3' <<<"${eff_now}"; then
    log "SSH 加固已满足：${HARD} 与 sshd -T 生效值均已达标，未重写配置、未重启 sshd"
    return 0
  fi
  do_scan_dropins

  if [[ -f "${HARD}" ]]; then hard_existed=1; prev_bak="$(backup_file "${HARD}")" || true; fi
  printf '%s\n' "${desired}" > "${HARD}" || { _ssh_harden_abort "${hard_existed}" "${prev_bak}" "写入 ${HARD} 失败"; return 1; }
  sshd -t || { _ssh_harden_abort "${hard_existed}" "${prev_bak}" "sshd -t 校验失败，已还原 ${HARD}。可用备份目录核查：${BK_ROOT}/"; return 1; }

  eff_after="$(ssh_eff)"
  actual="$(sshd_port "${eff_after}")"
  [[ "${actual}" == "${target}" ]] || {
    _ssh_harden_abort "${hard_existed}" "${prev_bak}" \
      "sshd -T 实际端口 ${actual:-未知} != 期望 ${target}（已还原 ${HARD}）" \
      "多半是 ${SSHD_D}/ 下的覆盖文件或 ${SSHD_CFG} 前置指令抢了优先权（先出现者优先）；请检查后重试"
    return 1
  }
  pwd_after="$(eff_val "${eff_after}" passwordauthentication)"
  kbd_after="$(eff_val "${eff_after}" "${kbd_key}")"
  root_after="$(eff_val "${eff_after}" permitrootlogin)"
  empty_after="$(eff_val "${eff_after}" permitemptypasswords)"
  x11_after="$(eff_val "${eff_after}" x11forwarding)"
  cai_after="$(eff_val "${eff_after}" clientaliveinterval)"
  cacm_after="$(eff_val "${eff_after}" clientalivecountmax)"
  [[ "${pwd_after}" == "no" && "${kbd_after}" == "no" && "${root_after}" == "no" \
     && "${empty_after}" == "no" && "${x11_after}" == "no" \
     && "${cai_after}" == "300" && "${cacm_after}" == "2" ]] || {
    _ssh_harden_abort "${hard_existed}" "${prev_bak}" \
      "sshd -T 生效策略未达标（PasswordAuthentication=${pwd_after}，${kbd_dir}=${kbd_after}，PermitRootLogin=${root_after}，PermitEmptyPasswords=${empty_after}，X11Forwarding=${x11_after}，ClientAliveInterval=${cai_after}，ClientAliveCountMax=${cacm_after}，已还原 ${HARD}）" \
      "多半是 ${SSHD_D}/ 中排序在 01- 之前的配置或 ${SSHD_CFG} 在 Include 之前已设置同名指令（先出现者优先）；请检查后重试"
    return 1
  }
  log "sshd -T 确认：端口 ${actual}、禁密码/禁键盘交互/禁 root/禁空密/禁 X11 及保活策略均已生效"

  # 闸门一：密钥登录验证（铁律 2；标准初始化第 4 步已验证单用户时跳过重复确认）
  if (( key_verified )) && [[ "${HARDEN_ALLOWUSERS}" != *" "* ]]; then
    log "第 4 步已验证 ${HARDEN_ALLOWUSERS%%@*} 密钥登录与 sudo，跳过重复闸门"
  else
    ui_gate_top "禁密码前确认密钥登录"
    ui_gate_line "风险后果：即将禁用 SSH 密码登录与 root 登录；若密钥不可用将被锁死。"
    if [[ "${HARDEN_ALLOWUSERS}" == *" "* ]]; then
      ui_gate_line "必做动作：确认白名单用户（${HARDEN_ALLOWUSERS}）均可密钥登录且有 sudo。"
      gate1_prompt="已确认白名单用户（${HARDEN_ALLOWUSERS}）均可通过密钥登录且具备 sudo 权限吗？"
    else
      ui_gate_line "必做动作：确认已用新终端验证 ${HARDEN_ALLOWUSERS%%@*} 密钥登录成功。"
      gate1_prompt="已用新终端验证过 ${HARDEN_ALLOWUSERS%%@*} 的密钥登录吗？"
    fi
    ui_gate_line "恢复退路：若取消，脚本会还原 ${HARD} 且不重启 sshd。"
    ui_gate_end
    if ! ask_yesno "${gate1_prompt}" n; then
      ssh_harden_restore_hard "${hard_existed}" "${prev_bak}"
      audit_log "ssh_harden" "${HARD}" "rollback" "gate1_rejected"
      warn "先验证密钥登录再加固。已还原 ${HARD} 且未 reload ssh，当前 ssh 配置未变，可安全返回"
      return 1
    fi
  fi

  # Ubuntu 22.10+ ssh.socket 会覆盖 sshd_config Port；统一转回标准 ssh.service
  if systemctl is-enabled ssh.socket >/dev/null 2>&1 || systemctl is-active ssh.socket >/dev/null 2>&1; then
    log "检测到 ssh.socket 套接字激活，切换回标准 ssh.service 模式（否则新端口不生效）"
    { systemctl disable --now ssh.socket && systemctl enable ssh.service; } \
      || { audit_log "ssh_harden" "${HARD}" "fail" "ssh_socket_switch_failed"; die_action "切换 ssh.socket → ssh.service 失败，未重启 sshd（配置已写但未生效）"; return 1; }
  fi
  systemctl restart ssh || { audit_log "ssh_harden" "${HARD}" "fail" "ssh_restart_failed"; die_action "ssh 启动失败（sshd -t 已过，多为权限/服务名问题）；备份在 ${BK_ROOT}/"; return 1; }
  log "sshd 已生效：新端口 ${target}"

  if command -v ss >/dev/null 2>&1; then
    listening=0
    for _ in $(seq 1 10); do
      ports="$(ss_listen_ports)"
      grep -qE "[:.]${target}$" <<<"${ports}" && { listening=1; break; }
      sleep 0.3
    done
    (( listening )) || warn "3 秒内未见端口 ${target} 监听，请手动检查：ss -tlnp | grep ${target}"
  fi

  login_hint_user="${ADMIN_USER:-${HARDEN_ALLOWUSERS%% *}}"
  login_hint_user="${login_hint_user%%@*}"
  detect_connect_host
  ui_gate_top "切端口后新终端验证"
  ui_gate_line "风险后果：未确认前关闭旧会话或错配安全组会导致无法连接 VPS。"
  ui_gate_line "必做动作：保持本会话不断开！立即新开终端执行："
  ui_gate_line "  $(ui_cmd "ssh -p ${target} ${login_hint_user}@${CONNECT_HOST_DISPLAY}")"
  [[ -n "${CONNECT_HOST_NOTE}" ]] && ui_gate_line "${CONNECT_HOST_NOTE}"
  ui_gate_line "  确认密钥登录成功且 root 被拒。"
  if (( migration )); then
    ui_gate_line "安全组：同步云平台安全组，放行 ${target}、暂留 ${cur} 直至确认。"
  else
    ui_gate_line "安全组：确认云平台安全组已放行 ${target}（本机 UFW 已放行）。"
  fi
  ui_gate_end
  printf '\n'

  # 闸门二：新终端验证（铁律 3）
  if ! ask_yesno "新终端已用新端口成功登录？" n; then
    audit_log "ssh_harden" "${HARD}" "warn" "gate2_unconfirmed port=${target} old=${cur}"
    warn "未确认新端口可用。当前 ${cur}/tcp 放行规则保持不动以保旧会话可回退。"
    if ask_yesno "当前会话仍存活，是否立即就地回滚 ${HARD} 并重启 ssh 服务恢复原端口 ${cur}？" y; then
      local rb_ok=1 rb_listen=0 rb_ports=""
      ssh_harden_restore_hard "${hard_existed}" "${prev_bak}"
      if ! sshd -t; then
        rb_ok=0
        warn "就地回滚后 sshd -t 校验失败"
      elif ! systemctl restart ssh; then
        rb_ok=0
        warn "就地回滚后 systemctl restart ssh 失败"
      elif command -v ss >/dev/null 2>&1; then
        for _ in $(seq 1 10); do
          rb_ports="$(ss_listen_ports)"
          grep -qE "[:.]${cur}$" <<<"${rb_ports}" && { rb_listen=1; break; }
          sleep 0.3
        done
        (( rb_listen )) || warn "3 秒内未见原端口 ${cur} 恢复监听，请手动检查：ss -tlnp | grep ${cur}"
      fi
      if (( rb_ok )); then
        audit_log "ssh_harden" "${HARD}" "rollback" "gate2_inplace_rollback restored_port=${cur}"
        log "已完成就地回滚：已还原 ${HARD} 并重启 ssh 恢复原端口 ${cur}（${cur}/tcp 放行规则保持不动）"
      else
        audit_log "ssh_harden" "${HARD}" "fail" "gate2_inplace_rollback_failed restored_port=${cur}"
        warn "就地回滚未完全成功！恢复指引：保持当前会话勿关，或用云控制台/VNC 登录后还原 ${BK_ROOT}/ 下备份，再 systemctl restart ssh"
      fi
    else
      warn "未执行就地回滚。恢复指引：若已锁死，用云控制台/VNC 登录后还原 ${BK_ROOT}/ 下备份，再 systemctl reload ssh"
    fi
    return 1
  fi
  if (( migration )) && command -v ufw >/dev/null 2>&1; then
    fw_refresh
    if [[ "$(fw_state)" == "active" ]] && fw_has_rule "${cur}/tcp"; then
      if ufw delete allow "${cur}/tcp"; then
        audit_log "ufw_delete" "${cur}/tcp" "ok" "migration_cleanup"
        log "已移除 ${cur}/tcp 临时放行规则（ufw）"
      else
        audit_log "ufw_delete" "${cur}/tcp" "fail" "migration_cleanup"
        warn "删除 ${cur}/tcp 规则失败，请手动执行：ufw delete allow ${cur}/tcp"
      fi
    fi
  fi
  audit_log "ssh_harden" "${HARD}" "ok" "port=${target} allowusers=${HARDEN_ALLOWUSERS}"
  printf '\n'
  log "SSH 加固完成。可粘贴到本地 ~/.ssh/config 的配置片段："
  printf '\n'
  ssh_client_config_snippet "${target}" "${login_hint_user}"
  printf '\n'
  log "提醒：云安全组（或外部防火墙）若仍放行 ${cur}，请手动关闭。"
  log "云厂商预置用户（如 ubuntu/admin）若不在 AllowUsers 内已被屏蔽；确认不用可手动删除。"
}

fw_ensure_port() {   # fw_ensure_port <端口> <日志前缀>：已放行跳过，未放行则 allow 并刷新
  local p="$1" label="${2:-端口}"
  if ! fw_has_rule "${p}/tcp"; then
    ufw allow "${p}/tcp" || { audit_log "ufw_allow" "${p}/tcp" "fail"; die_action "放行${label} ${p}/tcp 失败"; return 1; }
    audit_log "ufw_allow" "${p}/tcp" "ok"
    fw_refresh
    log "已放行${label} ${p}/tcp"
  fi
}

fw_allow_business_port() {   # fw_allow_business_port <端口>：放行 tcp；已存在则不重复添加
  local p="$1"
  fw_refresh
  fw_has_rule "${p}/tcp" && { log "已存在 ${p}/tcp 放行规则（未重复添加）"; return 0; }
  fw_ensure_port "${p}" "业务端口"
}

fw_prepare_for_ssh() {   # fw_prepare_for_ssh <当前端口> <目标端口>
  local cur="$1" target="$2" p ports fresh=0
  command -v ufw >/dev/null 2>&1 || { die_action "未找到 ufw，请先安装基础工具（菜单 2）"; return 1; }
  fw_refresh
  if [[ "$(fw_state)" != "active" ]]; then
    fresh=1
    log "配置 UFW：默认拒绝入站，允许出站"
    ufw default deny incoming  || { audit_log "ufw_default" "incoming" "fail" "policy=deny"; die_action "设置 ufw 默认入站策略失败"; return 1; }
    audit_log "ufw_default" "incoming" "ok" "policy=deny"
    ufw default allow outgoing || { audit_log "ufw_default" "outgoing" "fail" "policy=allow"; die_action "设置 ufw 默认出站策略失败"; return 1; }
    audit_log "ufw_default" "outgoing" "ok" "policy=allow"
  fi
  if [[ "${cur}" != "${target}" ]] && ! fw_has_rule "${cur}/tcp"; then
    ufw allow "${cur}/tcp" || { audit_log "ufw_allow" "${cur}/tcp" "fail" "migration_temp"; die_action "放行当前 SSH 端口 ${cur}/tcp 失败"; return 1; }
    audit_log "ufw_allow" "${cur}/tcp" "ok" "migration_temp"
    fw_refresh
    log "已临时放行当前 SSH 端口 ${cur}/tcp（迁移期间保退路，闸门二确认后才删除）"
  fi
  fw_ensure_port "${target}" "目标 SSH 端口" || return 1
  if (( fresh )); then
    if ask_yesno "放行 80/443（HTTP/HTTPS，仅 tcp）？" n; then
      fw_allow_business_port 80 || return 1
      fw_allow_business_port 443 || return 1
    else
      log "不放行 80/443"
    fi
    ports="$(ask_input_opt "还需放行的端口 逗号分隔，仅 tcp，例如 8080,8443" v_ports_list "不放行")" \
      || { die_action "未取得端口列表，已停止 UFW 配置（可回菜单 5 手动添加）"; return 1; }
    for p in ${ports//,/ }; do
      [[ -n "${p}" ]] && { fw_allow_business_port "${p}" || return 1; }
    done
  else
    log "ufw 已启用：不询问业务端口，现有规则保持不变（可在菜单 5 中直接增删）"
  fi
  fw_refresh
  # 铁律：确认目标端口（及迁移期旧端口）已放行才允许启用防火墙
  fw_has_rule "${target}/tcp" || { die_action "ufw 中未见 ${target}/tcp 放行规则，拒绝启用（防锁死）。请检查 ufw 输出后重试"; return 1; }
  if [[ "${cur}" != "${target}" ]] && ! fw_has_rule "${cur}/tcp"; then
    die_action "ufw 中未见迁移期旧端口 ${cur}/tcp 放行规则，拒绝启用（防锁死）。请检查 ufw 输出后重试"; return 1
  fi
  if [[ "$(fw_state)" != "active" ]]; then
    ufw --force enable || { audit_log "ufw_enable" "ufw" "fail"; die_action "启用 ufw 失败"; return 1; }
    audit_log "ufw_enable" "ufw" "ok"
    log "UFW 已启用（默认拒绝入站：仅上述端口可达）"
  else
    log "UFW 已启用且规则就绪（已满足，未改动现有规则）"
  fi
}

fw_do_status() {
  fw_refresh
  log "ufw 状态："
  printf '%s\n\n' "${FW_VERB}"
  if [[ "$(fw_state)" == "active" ]]; then
    log "规则（编号，删除按编号）："
    printf '%s\n' "${FW_RAW}"
  else
    log "ufw 未启用：以下为已添加的规则（无编号，启用后才能按编号删除）："
    printf '%s\n' "${FW_ADDED}"
  fi
}

fw_do_allow() {
  local act_op op action="allow" action_cn="放行" ports protos src="" comment="" p proto detail
  local -a args=()
  ui_box_top "添加 UFW 规则"
  ui_box_sec "规则动作"
  ui_box_item 1 "allow（放行）"
  ui_box_item 2 "limit（限速，防爆破推荐）"
  ui_box_item 3 "deny（拒绝）"
  ui_box_quit
  ui_box_end
  ask_menu "选择动作" 3
  act_op="${UI_REPLY}"
  [[ "${act_op}" == "0" ]] && return 0
  case "${act_op}" in
    1) action="allow"; action_cn="放行" ;;
    2) action="limit"; action_cn="限速" ;;
    3) action="deny";  action_cn="拒绝" ;;
  esac
  ui_box_top "添加 UFW ${action_cn}规则"
  ui_box_item 1 "tcp"
  ui_box_item 2 "udp"
  ui_box_item 3 "tcp+udp"
  ui_box_quit
  ui_box_end
  ask_menu "选择协议" 3
  op="${UI_REPLY}"
  [[ "${op}" == "0" ]] && return 0
  ports="$(ask_input_opt "端口 1-65535，逗号分隔可多个" v_ports_list "返回")"
  [[ -n "${ports}" ]] || return 0
  if ask_yesno "限制来源 IP（如 1.2.3.4 或 10.0.0.0/8）？" n; then
    src="$(ask_input_opt "来源地址" v_ip_or_cidr_opt "返回")"
    [[ -n "${src}" ]] || return 0
  fi
  comment="$(ask_input_opt "规则备注（可选，<=64 字符，禁引号/反斜杠）" v_ufw_comment_opt "无备注")" \
    || { die_action "备注输入中断"; return 0; }
  case "${op}" in 1) protos="tcp" ;; 2) protos="udp" ;; *) protos="tcp udp" ;; esac
  for p in ${ports//,/ }; do
    [[ -n "${p}" ]] || continue
    for proto in ${protos}; do
      args=("${action}")
      if [[ -n "${src}" ]]; then
        args+=(from "${src}" to any port "${p}" proto "${proto}")
      else
        args+=("${p}/${proto}")
      fi
      [[ -n "${comment}" ]] && args+=(comment "${comment}")
      detail="${src:+from=${src}}"
      [[ -n "${comment}" ]] && detail+="${detail:+ }comment=${comment}"
      if ufw "${args[@]}"; then
        audit_log "ufw_${action}" "${p}/${proto}" "ok" "${detail}"
        log "已${action_cn} ${p}/${proto}${src:+（仅 ${src}）}${comment:+ [备注: ${comment}]}"
      else
        audit_log "ufw_${action}" "${p}/${proto}" "fail" "${detail}"
        die_action "${action_cn} ${p}/${proto} 失败"
        return 0
      fi
    done
  done
  fw_refresh
}

fw_do_delete() {
  local num count port rule sshp
  fw_refresh
  if [[ "$(fw_state)" != "active" ]]; then
    warn "ufw 未启用，拿不到规则编号，无法按编号删除"
    log "可选：先启用防火墙再回来删除；或用 'ufw show added' 查看，再执行 'ufw delete allow <规则>'"
    return 0
  fi
  count="$(fw_rule_count)"
  printf '%s\n' "${FW_RAW}"
  [[ "${count}" != "0" ]] || { log "当前没有可删除的规则"; return 0; }
  ask_menu "删除第几条？" "${count}" "返回"
  [[ "${UI_REPLY}" == "0" ]] && return 0
  num="${UI_REPLY}"
  rule="$(fw_rule_line "${num}")"
  [[ -n "${rule}" ]] || { warn "未找到编号 ${num} 的规则（列表可能已变化）"; return 0; }
  port="${rule%%[[:space:]]*}"
  sshp="$(sshd_port)"
  printf '将删除：[%s] %s\n' "${num}" "${rule}"
  if [[ -n "${sshp}" ]] && _ufw_rule_matches_ssh_port "${rule}" "${sshp}"; then
    ui_gate_top "高危删除当前 SSH 防火墙规则"
    ui_gate_line "命中规则：[${num}] ${rule}"
    ui_gate_line "风险后果：这是当前 SSH 端口（${sshp}/tcp）的放行/限速规则。"
    ui_gate_line "删除后可能立即断开连接，若无其他放行端口或 VNC 退路将被锁死。"
    ui_gate_line "必做动作：确认仍有其他可用 SSH 规则或云控制台退路后再确认。"
    ui_gate_end
  fi
  if ask_yesno "确认删除这条规则？" n; then
    if ufw --force delete "${num}"; then
      audit_log "ufw_delete" "${port:-rule#${num}}" "ok"
      log "已删除编号 ${num}"
    else
      audit_log "ufw_delete" "${port:-rule#${num}}" "fail"
      warn "删除编号 ${num} 失败（列表可能已变化），请重开菜单核对"
    fi
    fw_refresh
  fi
}

fw_do_toggle() {
  local sshp
  fw_refresh
  if [[ "$(fw_state)" == "active" ]]; then
    ui_gate_top "禁用 UFW 防火墙"
    ui_gate_line "风险后果：禁用后所有监听端口将对公网暴露（仅剩 sshd 自身策略）。"
    ui_gate_line "且系统重启后 UFW 不会自动重新启用。"
    ui_gate_line "必做动作：确认外部云安全组或替代防火墙已接管防护后再确认。"
    ui_gate_end
    if ask_yesno "确认禁用 ufw？" n; then
      ufw disable || { audit_log "ufw_disable" "ufw" "fail"; die_action "禁用 ufw 失败"; return 0; }
      audit_log "ufw_disable" "ufw" "ok"
      log "ufw 已禁用"
    else
      log "保持启用"
    fi
    return 0
  fi
  sshp="$(sshd_port)"
  [[ -n "${sshp}" ]] || { warn "无法确定 SSH 端口（sshd -T 读不到），拒绝启用（防锁死）"; return 0; }
  if ! fw_has_rule "${sshp}/tcp"; then
    log "启用前先补放行 SSH 端口 ${sshp}/tcp（铁律：UFW 先于 sshd）"
    fw_ensure_port "${sshp}" "SSH 端口" || return 0
  fi
  if ask_yesno "启用 ufw（默认拒绝入站）？" y; then
    ufw --force enable || { audit_log "ufw_enable" "ufw" "fail"; die_action "启用 ufw 失败"; return 0; }
    audit_log "ufw_enable" "ufw" "ok"
    log "ufw 已启用"
  fi
}

fw_do_default() {
  local dir="incoming" dir_cn="入站" val="deny"
  fw_refresh
  ui_box_top "修改 UFW 默认策略"
  ui_box_kv "当前策略" "入站 $(fw_default_in) / 出站 $(fw_default_out)"
  ui_box_sec "选择方向"
  ui_box_item 1 "入站 incoming"
  ui_box_item 2 "出站 outgoing"
  ui_box_quit
  ui_box_end
  ask_menu "改哪一项" 2
  [[ "${UI_REPLY}" == "0" ]] && return 0
  [[ "${UI_REPLY}" == "2" ]] && { dir="outgoing"; dir_cn="出站"; }
  ui_box_top "设置${dir_cn}默认策略"
  ui_box_item 1 "allow（放行）"
  ui_box_item 2 "deny（拒绝）"
  ui_box_quit
  ui_box_end
  ask_menu "设为" 2
  [[ "${UI_REPLY}" == "0" ]] && return 0
  [[ "${UI_REPLY}" == "1" ]] && val="allow"
  if [[ "${dir}" == "incoming" && "${val}" == "allow" ]]; then
    warn "入站默认放行 = 防火墙基本失效（只剩未放行项被挡不住），仅在调试时用"
    ask_yesno "确认把入站默认策略改为 allow？" n || return 0
  fi
  ufw default "${val}" "${dir}" || { audit_log "ufw_default" "${dir}" "fail" "policy=${val}"; die_action "修改${dir_cn}默认策略失败"; return 0; }
  audit_log "ufw_default" "${dir}" "ok" "policy=${val}"
  fw_refresh
  log "默认策略已更新：入站 $(fw_default_in) / 出站 $(fw_default_out)"
}

fw_do_show_sshd() {
  local eff
  eff="$(ssh_eff)"
  ui_box_top "sshd 生效值与加固文件"
  ui_box_sec "sshd 实际生效值（sshd -T）"
  if [[ -z "${eff}" ]]; then warn "sshd -T 失败，手动排查：sshd -T（常见：/run/sshd 缺失）"
  else printf '%s\n' "${eff}" | grep -E '^(port|permitrootlogin|passwordauthentication|pubkeyauthentication|permitemptypasswords|x11forwarding|clientaliveinterval|clientalivecountmax|maxauthtries|allowusers|kbdinteractiveauthentication|challengeresponseauthentication) ' || true; fi
  ui_box_sec "加固文件（${HARD}）"
  [[ -f "${HARD}" ]] && cat "${HARD}" || warn "未找到 ${HARD}（尚未执行加固）"
  ui_box_sec "drop-in 覆盖检查"
  do_scan_dropins
  ui_box_end
}

fw_do_change_port() {
  local cur target j_port dp
  cur="$(sshd_port)"
  [[ -n "${cur}" ]] || { warn "读不到 sshd 当前端口（sshd -T 失败），无法安全改端口"; return 0; }
  target="$(ask_input_def "新 SSH 端口 1024-65535，避开 22/2222" v_ssh_port "$(rand_port)")" \
    || { warn "输入中断，已取消改端口"; return 0; }
  [[ "${target}" != "${cur}" ]] || { log "与当前生效端口相同，无需迁移"; return 0; }
  if command -v ufw >/dev/null 2>&1; then
    fw_refresh
    if [[ "$(fw_state)" == "active" ]] && ! fw_has_rule "${target}/tcp"; then
      ask_yesno "ufw 未放行 ${target}/tcp，先放行再加固？" y || return 0
      fw_ensure_port "${target}" "目标端口" || return 0
    fi
  fi
  ssh_harden "${target}" || return 0
  # 联动检测并同步 fail2ban sshd jail 端口
  dp="$(f2b_dropin_path)"
  if f2b_installed && { systemctl is-active --quiet fail2ban 2>/dev/null || [[ -f "${dp}" || -f "${JAIL}" ]]; }; then
    j_port="$(jail_val port)"
    if [[ "${j_port}" != "${target}" ]]; then
      warn "fail2ban 当前端口（${j_port:-未配置}）与新 SSH 端口 ${target} 不一致"
      if ask_yesno "检测到 fail2ban 当前端口（${j_port:-未配置}）与新 SSH 端口 ${target} 不一致，是否立即同步更新 fail2ban 并重启服务？" y; then
        if f2b_write_jail "${target}" "$(f2b_param bantime 86400)" "$(f2b_param findtime 600)" "$(f2b_param maxretry 3)"; then
          audit_log "f2b_port_sync" "${dp}" "ok" "port=${target} prev=${j_port:-unset}"
          log "已同步更新 fail2ban sshd jail 端口为 ${target}（${dp}）并重启验证通过"
        else
          audit_log "f2b_port_sync" "${dp}" "fail" "port=${target}"
          warn "同步 fail2ban 失败，请稍后前往主菜单 6 检查并应用"
        fi
      else
        warn "已跳过 fail2ban 同步，请尽快前往主菜单 6 手动更新端口为 ${target}"
      fi
    fi
  fi
}

fw_do_restore() {
  local -a backs=() dir_files=()
  local d f i=1 sel=""
  while IFS= read -r d; do
    [[ -n "${d}" && -d "${d}" ]] || continue
    mapfile -t dir_files < <(
      find "${d}" -mindepth 1 -maxdepth 1 -type f \( -name '01-hardening.conf' -o -name '01-hardening.conf.[0-9]*' \) 2>/dev/null \
        | awk -F/ '{
            n = $NF; num = 0
            if (match(n, /\.[0-9]+$/)) num = substr(n, RSTART + 1) + 0
            printf "%010d\t%s\n", num, $0
          }' \
        | LC_ALL=C sort -t$'\t' -k1,1nr \
        | cut -f2- || true
    )
    for f in "${dir_files[@]}"; do
      [[ -n "${f}" && -f "${f}" ]] && backs+=("${f}")
    done
  done < <(bk_list_dirs)
  (( ${#backs[@]} > 0 )) || { log "没有 01-hardening.conf 的备份（备份目录：${BK_ROOT}）"; return 0; }
  ui_box_top "从备份恢复 01-hardening.conf"
  ui_box_line "${C_D}可用备份（新 -> 旧，统一委托受控恢复中心）${C_0}"
  for f in "${backs[@]}"; do
    ui_box_item "${i}" "$(basename -- "$(dirname -- "${f}")")/$(basename -- "${f}")"
    i=$((i + 1))
  done
  ui_box_quit "返回"
  ui_box_end
  ask_menu "恢复第几份？" "${#backs[@]}" "返回"
  [[ "${UI_REPLY}" == "0" ]] && return 0
  sel="${backs[UI_REPLY - 1]}"
  printf '将用 %s 覆盖 %s，内容预览：\n' "${sel}" "${HARD}"
  cat "${sel}"
  bk_restore_file "${sel}"
}

fw_menu() {
  local eff e_root e_pwd e_kbd kbd_key e_users e_tries hard_users sshp fw_s st_port st_root st_pwd st_kbd st_hard
  auto_detect_admin
  while :; do
    fw_refresh; fw_s="$(fw_state)"; eff="$(ssh_eff)"; sshp="$(sshd_port "${eff}")"
    e_root="$(eff_val "${eff}" permitrootlogin)"
    e_pwd="$(eff_val "${eff}" passwordauthentication)"
    kbd_key="$(sshd_kbd_key "${eff}")"
    e_kbd="$(eff_val "${eff}" "${kbd_key}")"
    e_users="$(sshd_allowusers_raw "${eff}")"; [[ -n "${e_users}" ]] || e_users="未限制"
    e_tries="$(eff_val "${eff}" maxauthtries)"
    hard_users=""; [[ -f "${HARD}" ]] && hard_users="$(sed -n 's/^AllowUsers[[:space:]]\+//p' "${HARD}" | tr -d '\r' || true)"
    if [[ -n "${hard_users}" && -n "${ADMIN_USER:-}" && "${hard_users}" != "${ADMIN_USER}" ]]; then
      e_users="${e_users} ${C_Y}（本进程管理员为 ${ADMIN_USER}，改用单用户加固后将覆盖）${C_0}"
    fi

    if [[ -z "${sshp}" ]]; then st_port="$(ui_badge err "未知（sshd -T 失败）")"
    elif [[ "${fw_s}" != "active" ]]; then st_port="$(ui_badge warn "${sshp}（ufw ${fw_s}，依赖外部防火墙）")"
    elif fw_has_rule "${sshp}/tcp"; then st_port="$(ui_badge ok "${sshp}（ufw 已放行）")"
    else st_port="$(ui_badge err "${sshp}（ufw 未放行）")"; fi

    [[ "${e_root}" == "未知" ]] && st_root="$(ui_badge none "未知")" || st_root="$(ui_badge_eq "${e_root}" "no" "no" warn "${e_root}")"
    [[ "${e_pwd}" == "未知" ]]  && st_pwd="$(ui_badge none "未知")"  || st_pwd="$(ui_badge_eq "${e_pwd}" "no" "no" warn "${e_pwd}")"
    [[ "${e_kbd}" == "未知" ]]  && st_kbd="$(ui_badge none "未知")"  || st_kbd="$(ui_badge_eq "${e_kbd}" "no" "no" warn "${e_kbd}")"
    [[ -f "${HARD}" ]] && st_hard="$(ui_badge ok "已写入")" || st_hard="$(ui_badge none "未写入")"

    scr_clear
    ui_box_top "UFW 与 SSH · ${C_G}${ADMIN_USER:-未指定}${C_0}"
    ui_box_sec "防火墙状态"
    ui_box_kv "防火墙"   "$(ui_badge_fw "${fw_s}")"
    ui_box_kv "默认策略" "入站 $(fw_default_in) / 出站 $(fw_default_out)"
    ui_box_kv "规则数"   "$(fw_rule_count)"
    ui_box_kv "SSH 端口" "${st_port}"
    ui_box_sec "SSH 加固策略"
    ui_box_kv "root 登录"    "${st_root}"
    ui_box_kv "密码登录"     "${st_pwd}"
    ui_box_kv "键盘交互"     "${st_kbd}"
    ui_box_kv "AllowUsers"   "${e_users}"
    ui_box_kv "MaxAuthTries" "${e_tries}"
    ui_box_kv "加固文件"     "${st_hard}"
    ui_box_sec "操作"
    ui_box_item 1 "查看 UFW 状态与规则"
    ui_box_item 2 "添加防火墙规则（放行 / 限速 / 拒绝，支持备注）"
    ui_box_item 3 "删除规则（按编号）"
    ui_box_item 4 "启用 / 禁用防火墙"
    ui_box_item 5 "修改默认策略（入站 / 出站）"
    ui_box_item 6 "应用 SSH 加固（沿用当前生效端口，双闸门）"
    ui_box_item 7 "修改 SSH 端口并加固（双闸门）"
    ui_box_item 8 "查看 sshd 生效值与加固文件"
    ui_box_item 9 "从备份恢复 01-hardening.conf"
    ui_box_quit
    ui_box_end
    ask_menu "选择操作" 9
    case "${UI_REPLY}" in
      0) return 0 ;;
      1) act fw_do_status ;;
      2) act fw_do_allow ;;
      3) act fw_do_delete ;;
      4) act fw_do_toggle ;;
      5) act fw_do_default ;;
      6)
        sshp="$(sshd_port)"
        [[ -n "${sshp}" ]] && { act ssh_harden "${sshp}" || true; } || warn "读不到 sshd 当前端口，无法加固"
        ;;
      7) act fw_do_change_port ;;
      8) act fw_do_show_sshd ;;
      9) act fw_do_restore ;;
    esac
    page_wait "按回车返回 UFW 与 SSH 菜单…"
  done
}

# ============ 模块 6：fail2ban ============
_f2b_legacy_notice_text() {
  local dp
  dp="$(f2b_dropin_path)"
  printf '检测到老机器 %s 含 [sshd] 配置；本工具将写入独立片段 %s 覆盖 [sshd] 且保留 jail.local 内其他规则' \
    "${JAIL}" "$(basename -- "${dp}")"
}

f2b_write_jail() {   # <端口> <bantime> <findtime> <maxretry> [ignoreip] [bt_inc] [bt_factor] [bt_maxtime]；写入独立 drop-in
  local port="$1" bantime="$2" findtime="$3" maxretry="$4" ignoreip="${5-}"
  local bt_inc="${6-}" bt_factor="${7-}" bt_maxtime="${8-}" jail_ok=0 dp
  (( $# < 5 )) && ignoreip="$(jail_val ignoreip)"
  (( $# < 6 )) && bt_inc="$(jail_val bantime.increment)"
  (( $# < 7 )) && bt_factor="$(jail_val bantime.factor)"
  (( $# < 8 )) && bt_maxtime="$(jail_val bantime.maxtime)"
  dp="$(f2b_dropin_path)"
  {
    printf '[sshd]\nenabled = true\nport = %s\nbackend = systemd\nbantime = %s\nfindtime = %s\nmaxretry = %s\n' \
      "${port}" "${bantime}" "${findtime}" "${maxretry}"
    [[ -n "${ignoreip}" ]] && printf 'ignoreip = %s\n' "${ignoreip}"
    if [[ "${bt_inc}" == "true" ]]; then
      printf 'bantime.increment = true\nbantime.factor = %s\nbantime.maxtime = %s\n' \
        "${bt_factor:-1}" "${bt_maxtime:-604800}"
    elif [[ "${bt_inc}" == "false" ]]; then
      printf 'bantime.increment = false\n'
    fi
    true
  } | atomic_write_file "${dp}" 644 || return 1
  systemctl enable fail2ban || warn "启用 fail2ban 开机自启失败，请检查 systemctl status fail2ban"
  systemctl restart fail2ban || { die_action "重启 fail2ban 失败：systemctl status fail2ban / journalctl -u fail2ban -n 50"; return 1; }
  for _ in $(seq 1 20); do
    fail2ban-client status sshd >/dev/null 2>&1 && { jail_ok=1; break; }
    sleep 0.5
  done
  (( jail_ok )) || { warn "fail2ban sshd jail 10 秒内未就绪，请检查：systemctl status fail2ban; journalctl -u fail2ban -n 50"; return 1; }
}

_f2b_commit_jail() {   # _f2b_commit_jail <bantime> <findtime> <maxretry> [ignoreip] [bt_inc] [bt_factor] [bt_maxtime]
  local port dp
  dp="$(f2b_dropin_path)"
  port="$(sshd_port)"
  if [[ -z "${port}" ]]; then
    warn "读不到 sshd 实际端口（sshd -T 失败），拒绝写入 ${dp}"
    warn "先确认 sshd -T 能跑（常见：/run/sshd 缺失，mkdir -p /run/sshd）"
    return 1
  fi
  f2b_write_jail "${port}" "$@" || return 1
}

_f2b_prompt_params() {   # 读取 F2B_B / F2B_F / F2B_M / F2B_INC / F2B_FACTOR / F2B_MAXTIME
  local db="$1" df="$2" dm="$3" dinc="${4:-}" dfactor="${5:-1}" dmax="${6:-604800}" inc_def="n"
  [[ "${dinc}" == "true" ]] && inc_def="y"
  F2B_B="$(ask_input_def "封禁时长 单位秒" v_posint "${db}")" || return 1
  F2B_F="$(ask_input_def "统计窗口 单位秒" v_posint "${df}")" || return 1
  F2B_M="$(ask_input_def "最大重试次数" v_posint "${dm}")" || return 1
  if ask_yesno "启用累进封禁（bantime.increment，重复爆破指数级延长封禁）？" "${inc_def}"; then
    F2B_INC="true"
    F2B_FACTOR="$(ask_input_def "累进封禁系数（bantime.factor）" v_posint "${dfactor}")" || return 1
    F2B_MAXTIME="$(ask_input_def "累进封禁上限 单位秒（bantime.maxtime）" v_posint "${dmax}")" || return 1
  else
    if [[ "${dinc}" == "true" ]]; then
      F2B_INC="false"
    else
      F2B_INC=""
    fi
    F2B_FACTOR=""
    F2B_MAXTIME=""
  fi
}

f2b_apply() {
  local quick=0 port dp db df dm dinc dfactor dmax cur_ignore
  local F2B_B F2B_F F2B_M F2B_INC F2B_FACTOR F2B_MAXTIME
  [[ "${1:-}" == "--quick" ]] && quick=1
  dp="$(f2b_dropin_path)"
  if ! f2b_installed; then
    log "安装 fail2ban……"
    apt_install_pkgs fail2ban || { die_action "安装 fail2ban 失败（检查网络与软件源）"; return 1; }
  fi
  port="$(sshd_port)"
  if [[ -z "${port}" ]]; then
    warn "读不到 sshd 实际端口（sshd -T 失败），拒绝写入 ${dp}"
    warn "先确认 sshd -T 能跑（常见：/run/sshd 缺失，mkdir -p /run/sshd）"
    return 1
  fi
  if f2b_has_legacy_sshd; then
    warn "$(_f2b_legacy_notice_text)"
  fi
  db="$(f2b_param bantime 86400)"
  df="$(f2b_param findtime 600)"
  dm="$(f2b_param maxretry 3)"
  dinc="$(jail_val bantime.increment)"
  dfactor="$(f2b_param bantime.factor 1)"
  dmax="$(f2b_param bantime.maxtime 604800)"
  cur_ignore="$(jail_val ignoreip)"
  if (( quick )); then
    printf '  推荐 fail2ban 参数：bantime=%ss / findtime=%ss / maxretry=%s 次\n' "${db}" "${df}" "${dm}"
    if ask_yesno "使用以上默认参数（封禁 ${db}s / 窗口 ${df}s / 重试 ${dm} 次）？" y; then
      F2B_B="${db}"; F2B_F="${df}"; F2B_M="${dm}"
      F2B_INC="${dinc}"; F2B_FACTOR="${dfactor}"; F2B_MAXTIME="${dmax}"
    else
      _f2b_prompt_params "${db}" "${df}" "${dm}" "${dinc}" "${dfactor}" "${dmax}" \
        || { warn "输入中断，未写入 ${dp}"; return 1; }
    fi
  else
    _f2b_prompt_params "${db}" "${df}" "${dm}" "${dinc}" "${dfactor}" "${dmax}" \
      || { warn "输入中断，未写入 ${dp}"; return 1; }
  fi
  f2b_write_jail "${port}" "${F2B_B}" "${F2B_F}" "${F2B_M}" "${cur_ignore}" "${F2B_INC}" "${F2B_FACTOR}" "${F2B_MAXTIME}" || return 1
  log "fail2ban sshd jail 已启用（${dp}，端口 ${port} / ${F2B_M} 次 / ${F2B_B}s）"
  local f2b_st="" f2b_line=""
  f2b_st="$(fail2ban-client status sshd 2>/dev/null || true)"
  if [[ -n "${f2b_st}" ]]; then
    while IFS= read -r f2b_line; do
      [[ -n "${f2b_line}" ]] && printf '  %s\n' "${f2b_line}"
    done <<< "${f2b_st}"
  fi
}

f2b_do_status() {
  local out dp
  dp="$(f2b_dropin_path)"
  ui_box_top "fail2ban 状态详情"
  if f2b_has_legacy_sshd; then
    ui_box_line "${C_Y}$(_f2b_legacy_notice_text)${C_0}"
  fi
  ui_box_sec "独立片段（${dp}）"
  if [[ -f "${dp}" ]]; then
    cat "${dp}"
  elif [[ -f "${JAIL}" ]]; then
    warn "尚未生成独立片段 ${dp}（当前读取老机器 ${JAIL}）"
  else
    warn "未找到 ${dp} 或 ${JAIL}（尚未应用配置）"
  fi
  if [[ -f "${JAIL}" ]]; then
    ui_box_sec "老机器配置（${JAIL}，只读兼容）"
    cat "${JAIL}"
  fi
  ui_box_sec "封禁后端"
  printf '%s\n' "$(f2b_banaction)"
  ui_box_sec "fail2ban-client status sshd"
  if ! f2b_installed; then
    warn "未安装 fail2ban-client"
  else
    out="$(f2b_status_raw)"
    [[ -n "${out}" ]] && printf '%s\n' "${out}" || warn "查询失败：服务未运行或 sshd jail 未启用（systemctl status fail2ban）"
  fi
  ui_box_sec "服务日志（最近 20 行）"
  journalctl -u fail2ban -n 20 --no-pager 2>/dev/null || warn "无日志输出（journalctl 不可用）"
  ui_box_end
}

f2b_do_params() {
  local dp active_cf cur_b cur_f cur_m cur_inc cur_factor cur_max cur_ignore
  local F2B_B F2B_F F2B_M F2B_INC F2B_FACTOR F2B_MAXTIME
  f2b_installed || { warn "fail2ban 尚未安装：请先选 1 安装并初始化"; return 0; }
  dp="$(f2b_dropin_path)"
  active_cf="$(f2b_active_conf_file)"
  cur_b="$(f2b_param bantime 86400)"; cur_f="$(f2b_param findtime 600)"; cur_m="$(f2b_param maxretry 3)"
  cur_inc="$(jail_val bantime.increment)"
  cur_factor="$(f2b_param bantime.factor 1)"
  cur_max="$(f2b_param bantime.maxtime 604800)"
  cur_ignore="$(jail_val ignoreip)"
  if f2b_has_legacy_sshd; then
    warn "$(_f2b_legacy_notice_text)"
  fi
  log "当前参数（来自 ${active_cf:-${dp}}，缺失取默认）：bantime=${cur_b} / findtime=${cur_f} / maxretry=${cur_m} / increment=${cur_inc:-未启用}"
  _f2b_prompt_params "${cur_b}" "${cur_f}" "${cur_m}" "${cur_inc}" "${cur_factor}" "${cur_max}" \
    || { warn "输入中断，未改动参数"; return 0; }
  if [[ "${F2B_B}" == "${cur_b}" && "${F2B_F}" == "${cur_f}" && "${F2B_M}" == "${cur_m}" \
     && "${F2B_INC}" == "${cur_inc}" \
     && ( "${F2B_INC}" != "true" || ( "${F2B_FACTOR}" == "${cur_factor}" && "${F2B_MAXTIME}" == "${cur_max}" ) ) ]]; then
    log "参数未变化，未改动 ${dp}"
    return 0
  fi
  if ask_yesno "立即写入 ${dp} 并重启 fail2ban？" y; then
    _f2b_commit_jail "${F2B_B}" "${F2B_F}" "${F2B_M}" "${cur_ignore}" "${F2B_INC}" "${F2B_FACTOR}" "${F2B_MAXTIME}" || return 0
    log "参数已应用（${dp}）：bantime=${F2B_B} / findtime=${F2B_F} / maxretry=${F2B_M}${F2B_INC:+ / increment=${F2B_INC}}${F2B_FACTOR:+ factor=${F2B_FACTOR}}${F2B_MAXTIME:+ maxtime=${F2B_MAXTIME}}"
    fail2ban-client status sshd || true
  else
    log "未应用：${dp} 仍是旧参数"
  fi
}

f2b_do_ban() {
  local op ip act_cmd="unbanip" verb="解封" hint="不在" b_ip bi manual_idx
  local -a banned_list=()
  if ! f2b_installed || ! fail2ban-client status sshd >/dev/null 2>&1; then
    warn "fail2ban 未运行或 sshd jail 未启用，先应用配置"; return 0
  fi
  ui_box_top "fail2ban 封禁 / 解封 IP"
  ui_box_item 1 "封禁 IP（IPv4 / IPv6）"
  ui_box_item 2 "解封 IP（选号或手输，IPv4 / IPv6）"
  ui_box_quit
  ui_box_end
  ask_menu "选择操作" 2
  op="${UI_REPLY}"
  [[ "${op}" == "0" ]] && return 0
  if [[ "${op}" == "1" ]]; then
    ip="$(ask_input "IP 地址（IPv4 或 IPv6）" v_ip)" || { warn "输入中断，已取消"; return 0; }
    ask_yesno "确认封禁 ${ip}？" n || { log "已取消"; return 0; }
    act_cmd="banip"; verb="封禁"; hint="已在"
  else
    mapfile -t banned_list < <(f2b_banned_ips)
    if (( ${#banned_list[@]} > 0 )); then
      bi=1
      manual_idx=$(( ${#banned_list[@]} + 1 ))
      ui_box_top "选择要解封的 IP"
      for b_ip in "${banned_list[@]}"; do
        ui_box_item "${bi}" "${b_ip}"
        bi=$((bi + 1))
      done
      ui_box_item "${manual_idx}" "手动输入 IP（IPv4 / IPv6）"
      ui_box_quit "取消"
      ui_box_end
      ask_menu "选择编号" "${manual_idx}" "取消"
      [[ "${UI_REPLY}" == "0" ]] && return 0
      if (( UI_REPLY <= ${#banned_list[@]} )); then
        ip="${banned_list[$((UI_REPLY - 1))]}"
      else
        ip="$(ask_input "IP 地址（IPv4 或 IPv6）" v_ip)" || { warn "输入中断，已取消"; return 0; }
      fi
    else
      log "当前无被封禁 IP"
      ip="$(ask_input_opt "手动输入要解封的 IP（IPv4 或 IPv6）" v_ip_opt "返回")" || { warn "输入中断，已取消"; return 0; }
      [[ -n "${ip}" ]] || return 0
    fi
  fi
  if fail2ban-client set sshd "${act_cmd}" "${ip}"; then
    audit_log "f2b_${act_cmd}" "${ip}" "ok"
    log "已请求${verb} ${ip}"
  else
    audit_log "f2b_${act_cmd}" "${ip}" "fail"
    warn "${verb}失败（该 IP 可能${hint}封禁列表中）"
  fi
  printf '\n'
  fail2ban-client status sshd || true
}

f2b_do_ignoreip() {
  local op entry new_ignore tok pick target i=1 msg="" dp active_cf
  local -a tokens=() next_tokens=()
  f2b_installed || { warn "fail2ban 尚未安装：请先选 1 安装并初始化"; return 0; }
  dp="$(f2b_dropin_path)"
  active_cf="$(f2b_active_conf_file)"

  mapfile -t tokens < <(f2b_ignoreip_tokens)
  ui_box_top "fail2ban 白名单（ignoreip）"
  ui_box_sec "当前白名单（${active_cf:-${dp}}）"
  if (( ${#tokens[@]} > 0 )); then ui_box_line "${tokens[*]}"
  else ui_box_line "${C_D}未显式配置（fail2ban 默认放行回环 127.0.0.1/8 ::1）${C_0}"; fi
  ui_box_sec "操作"
  ui_box_item 1 "添加白名单 IP / CIDR（支持 IPv4 与 IPv6）"
  ui_box_item 2 "移除白名单条目"
  ui_box_quit "返回 fail2ban 菜单"
  ui_box_end
  ask_menu "选择白名单操作" 2 "返回 fail2ban 菜单"
  op="${UI_REPLY}"
  [[ "${op}" == "0" ]] && return 0

  if [[ "${op}" == "1" ]]; then
    entry="$(ask_input_opt "输入白名单 IP 或 CIDR（如 1.2.3.4、10.0.0.0/8、2001:db8::/32）" v_ip_or_cidr_opt "取消")" \
      || { die_action "输入中断"; return 1; }
    [[ -n "${entry}" ]] || { log "已取消添加白名单"; return 0; }
    (( ${#tokens[@]} == 0 )) && tokens=("127.0.0.1/8" "::1")
    for tok in "${tokens[@]}"; do [[ "${tok}" == "${entry}" ]] && { log "条目 ${entry} 已在白名单中，未修改"; return 0; }; done
    tokens+=("${entry}")
    new_ignore="${tokens[*]}"
    ask_yesno "确认将 ${entry} 加入白名单并写入 ${dp} 重启 fail2ban？" y || { log "已取消"; return 0; }
    msg="已更新白名单（${dp}）：${new_ignore}"
  else
    (( ${#tokens[@]} > 0 )) || { log "当前配置未含自定义 ignoreip 条目，无需移除"; return 0; }
    ui_box_top "移除白名单条目"
    for tok in "${tokens[@]}"; do ui_box_item "${i}" "${tok}"; i=$((i + 1)); done
    ui_box_quit "取消"
    ui_box_end
    ask_menu "选择要移除的条目" "${#tokens[@]}" "取消"
    pick="${UI_REPLY}"
    [[ "${pick}" == "0" ]] && return 0
    target="${tokens[$((pick - 1))]}"
    if [[ "${target}" == "127.0.0.1/8" || "${target}" == "127.0.0.1" || "${target}" == "::1" ]]; then
      warn "警告：${target} 为本地回环地址，移除后本机服务可能被 fail2ban 误封"
      ask_yesno "仍确认移除回环地址 ${target}？" n || { log "已取消移除 ${target}"; return 0; }
    else
      ask_yesno "确认从白名单移除 ${target} 并写入 ${dp}？" n || { log "已取消"; return 0; }
    fi
    for i in "${!tokens[@]}"; do (( i != pick - 1 )) && next_tokens+=("${tokens[$i]}"); done
    new_ignore="${next_tokens[*]}"
    msg="已移除 ${target}；当前白名单（${dp}）：${new_ignore:-默认（未显式配置）}"
  fi

  _f2b_commit_jail "$(f2b_param bantime 86400)" "$(f2b_param findtime 600)" "$(f2b_param maxretry 3)" "${new_ignore}" || return 1
  log "${msg}"
  fail2ban-client status sshd || true
}

f2b_menu() {
  local f2b_desc jail_desc p_desc port_desc ig_desc ba_desc a_port j_port j_ignore j_inc j_fac j_max st raw jb jf jm banned
  while :; do
    if ! f2b_installed; then
      f2b_desc="$(ui_badge none "未安装")"
      jail_desc="$(ui_badge none "不可用（未安装 fail2ban）")"
    else
      st="$(systemctl is-active fail2ban 2>/dev/null)" || true
      f2b_desc="$(ui_badge_eq "${st:-未知}" "active" "active" warn "${st:-未知}")"
      raw="$(f2b_status_raw)"
      if [[ -n "${raw}" ]]; then
        banned="$(printf '%s\n' "${raw}" | awk '/Currently banned:/{c=$NF} END{print c+0}' || true)"
        jail_desc="$(ui_badge ok "运行中（封禁 ${banned} 个）")"
      else
        jail_desc="$(ui_badge warn "未启用")"
      fi
    fi
    jb="$(jail_val bantime)"; jf="$(jail_val findtime)"; jm="$(jail_val maxretry)"
    j_inc="$(jail_val bantime.increment)"; j_fac="$(jail_val bantime.factor)"; j_max="$(jail_val bantime.maxtime)"
    j_port="$(jail_val port)"; j_ignore="$(jail_val ignoreip)"
    ba_desc="$(f2b_banaction)"
    if [[ -z "${jb}" && -z "${jf}" && -z "${jm}" ]]; then
      p_desc="$(ui_badge none "未写入配置")"
    else
      p_desc="bantime ${jb:-?} / findtime ${jf:-?} / maxretry ${jm:-?}"
      [[ "${j_inc}" == "true" ]] && p_desc+="（累进封禁 factor=${j_fac:-1} max=${j_max:-604800}）"
    fi
    [[ -n "${j_ignore}" ]] && ig_desc="$(ui_badge ok "${j_ignore}")" || ig_desc="$(ui_badge none "默认（127.0.0.1/8 ::1）")"
    a_port="$(sshd_port)"
    if [[ -z "${a_port}" ]]; then port_desc="$(ui_badge err "sshd 实际端口未知（jail ${j_port:-未写入}）")"
    elif [[ -z "${j_port}" ]]; then port_desc="$(ui_badge warn "jail 端口未写入（sshd 实际 ${a_port}）")"
    elif [[ "${j_port}" == "${a_port}" ]]; then port_desc="$(ui_badge ok "${j_port} = sshd 实际")"
    else port_desc="$(ui_badge err "jail ${j_port} != sshd 实际 ${a_port}")"; fi
    scr_clear
    ui_box_top "fail2ban · sshd jail"
    ui_box_sec "运行状态"
    if f2b_has_legacy_sshd; then
      ui_box_line "${C_Y}$(_f2b_legacy_notice_text)${C_0}"
    fi
    ui_box_kv "服务"      "${f2b_desc}"
    ui_box_kv "jail 状态" "${jail_desc}"
    ui_box_kv "封禁后端"  "${ba_desc}"
    ui_box_kv "参数"      "${p_desc}"
    ui_box_kv "白名单"    "${ig_desc}"
    ui_box_kv "端口"      "${port_desc}"
    ui_box_sec "操作"
    ui_box_item 1 "应用 / 重新应用配置（安装 + 写 99-1804-sshd.local + 重启 + 验证）"
    ui_box_item 2 "查看状态详情（配置片段 / 封禁后端 / 封禁列表 / 日志）"
    ui_box_item 3 "修改参数（封禁时长 / 统计窗口 / 重试次数 / 累进封禁）"
    ui_box_item 4 "封禁 / 解封 IP（解封支持选号或手输，IPv4 / IPv6）"
    ui_box_item 5 "管理白名单（ignoreip：IPv4 / IPv6 / CIDR）"
    ui_box_quit
    ui_box_end
    ask_menu "选择操作" 5
    case "${UI_REPLY}" in
      0) return 0 ;;
      1) act f2b_apply || true ;;
      2) act f2b_do_status ;;
      3) act f2b_do_params ;;
      4) act f2b_do_ban ;;
      5) act f2b_do_ignoreip || true ;;
    esac
    page_wait "按回车返回 fail2ban 菜单…"
  done
}

# ============ 模块 7：Swap（子 shell 内运行，选项与 trap 不外泄） ============
SWAP_FSTAB="/etc/fstab"
SWAP_SYSCTL_CONF="/etc/sysctl.d/99-swappiness.conf"
SWAP_PROC_SWAPS="${SWAP_PROC_SWAPS:-/proc/swaps}"
MEMINFO_FILE="${MEMINFO_FILE:-/proc/meminfo}"
SWAP_SWAPPINESS_RE='^([0-9]|[1-9][0-9]|100)$'
SWAP_MIN_MB=64
SWAP_WARN_FREE_MB=2048
SWAP_ANSWER=""
SWAP_PARTIAL_FILE=""
SWAP_FSTAB_BAK=""
SWAP_FSTAB_BAK_COUNT=0
SWAP_FSTAB_BASELINE=0

swap_info() { printf '%s\n' "$*"; }
swap_ok()   { printf '  %s\n' "$(ui_badge ok "$*")"; }
swap_warn() { printf '  %s\n' "$(ui_badge warn "$*")" >&2; }
swap_err()  { printf '  %s\n' "$(ui_badge err "$*")" >&2; }
swap_die()  { swap_err "$*"; exit 1; }

swap_cleanup() {
  local rc=$?
  if [[ -n "${SWAP_PARTIAL_FILE}" ]]; then
    swapoff "${SWAP_PARTIAL_FILE}" 2>/dev/null || true
    rm -f -- "${SWAP_PARTIAL_FILE}"
    swap_err "操作未完成，已清理残留文件: ${SWAP_PARTIAL_FILE}"
    if [[ -n "${SWAP_FSTAB_BAK}" && -f "${SWAP_FSTAB_BAK}" ]]; then
      swap_err "如 fstab 异常，可用备份恢复: cp -a ${SWAP_FSTAB_BAK} ${SWAP_FSTAB}"
    fi
  fi
  exit "${rc}"
}

swap_ask_value() {   # "提示" "校验正则" "默认值"（默认值必填：留空即取它）
  local prompt="$1" regex="$2" default="$3" input
  while true; do
    printf '%s（回车=默认 %s）: ' "${prompt}" "${default}"
    read -r input || swap_die "输入中断，退出"
    input="${input:-${default}}"
    [[ "${input}" =~ ${regex} ]] && { SWAP_ANSWER="${input}"; return 0; }
    swap_warn "输入无效，请重新输入"
  done
}

swap_get_mem_mb()     { LC_ALL=C free -m | awk '/^Mem:/{print $2}'; }
swap_get_mem_h()      { LC_ALL=C free -h | awk '/^Mem:/{print $2}'; }
swap_get_swappiness() { sysctl -n vm.swappiness 2>/dev/null || echo '?'; }
swap_get_swappiness_default() { local v; v=$(swap_get_swappiness); [[ "${v}" =~ ^[0-9]+$ ]] && echo "${v}" || echo 10; }
swap_active_files()   { [[ -r "${SWAP_PROC_SWAPS}" ]] && awk 'NR>1 && $2=="file"{print $1}' "${SWAP_PROC_SWAPS}"; return 0; }
swap_is_active()      { [[ -r "${SWAP_PROC_SWAPS}" ]] && awk -v p="$1" 'NR>1 && $2=="file" && $1==p{f=1} END{exit (f?0:1)}' "${SWAP_PROC_SWAPS}"; }
swap_zram_devices()   { [[ -r "${SWAP_PROC_SWAPS}" ]] && awk 'NR>1 && $1 ~ /^\/dev\/zram/{print $1}' "${SWAP_PROC_SWAPS}" 2>/dev/null || true; }
swap_show_free_h()    { free -h | sed -n '1,3p' | sed 's/^/  /'; }
swap_get_fstype_of()  { findmnt -n -o FSTYPE "$1" 2>/dev/null; }
swap_get_avail_mb()   { df -BM --output=avail "$1" | awk 'NR==2{gsub(/M$/,"");print}'; }
_swap_fs_id() {
  local target="$1" id=""
  id="$(df -P "${target}" 2>/dev/null | awk 'NR==2{print $1}')" || true
  if [[ -z "${id}" ]] && command -v stat >/dev/null 2>&1; then
    id="$(stat -c %d "${target}" 2>/dev/null || true)"
  fi
  printf '%s' "${id}"
}
_swap_file_size_mb() {
  local p="$1" kb="" bytes=""
  if [[ -r "${SWAP_PROC_SWAPS}" ]]; then
    kb="$(awk -v p="${p}" 'NR>1 && $1==p{print $3; found=1} END{if(!found) print ""}' "${SWAP_PROC_SWAPS}" 2>/dev/null || true)"
  fi
  if [[ "${kb}" =~ ^[0-9]+$ ]] && (( kb > 0 )); then
    printf '%s' "$(( (kb + 1023) / 1024 ))"
    return 0
  fi
  if [[ -f "${p}" ]] && command -v stat >/dev/null 2>&1; then
    bytes="$(stat -c %s "${p}" 2>/dev/null || true)"
    if [[ "${bytes}" =~ ^[0-9]+$ ]] && (( bytes > 0 )); then
      printf '%s' "$(( (bytes + 1048575) / 1048576 ))"
      return 0
    fi
  fi
  printf '0'
}
_swap_used_mb() {
  local p="$1" kb="" mb=""
  if [[ -r "${SWAP_PROC_SWAPS}" ]]; then
    kb="$(awk -v p="${p}" 'NR>1 && $1==p{print $4; found=1} END{if(!found) print ""}' "${SWAP_PROC_SWAPS}" 2>/dev/null || true)"
  fi
  if [[ "${kb}" =~ ^[0-9]+$ ]]; then
    (( kb > 0 )) && printf '%s' "$(( (kb + 1023) / 1024 ))" || printf '0'
    return 0
  fi
  mb="$(LC_ALL=C free -m 2>/dev/null | awk '/^Swap:/{print $3}' || true)"
  [[ "${mb}" =~ ^[0-9]+$ ]] && printf '%s' "${mb}" || printf '0'
}
_swap_mem_avail_mb() {
  local kb="" mb=""
  if [[ -r "${MEMINFO_FILE}" ]]; then
    kb="$(awk '/^MemAvailable:/{print $2; found=1} END{if(!found) print ""}' "${MEMINFO_FILE}" 2>/dev/null || true)"
  fi
  if [[ "${kb}" =~ ^[0-9]+$ ]]; then
    printf '%s' "$(( kb / 1024 ))"
    return 0
  fi
  mb="$(LC_ALL=C free -m 2>/dev/null | awk '/^Mem:/{if(NF>=7) print $7; else print $4}' || true)"
  [[ "${mb}" =~ ^[0-9]+$ ]] && printf '%s' "${mb}" || printf '0'
}
_swap_check_oom_risk() {
  local p="$1" used_mb avail_mem_mb rem_mb
  used_mb="$(_swap_used_mb "${p}")"
  avail_mem_mb="$(_swap_mem_avail_mb)"
  if (( used_mb > 0 )) && (( used_mb >= avail_mem_mb || avail_mem_mb - used_mb < 128 )); then
    rem_mb=$(( avail_mem_mb - used_mb ))
    ui_gate_top "停用 Swap 低内存 OOM 风险"
    ui_gate_line "目标文件：${p}"
    ui_gate_line "当前 Swap 已用：${used_mb} MB | 系统可用内存：${avail_mem_mb} MB（回收后估算余量：${rem_mb} MB）"
    ui_gate_line "风险后果：可用内存不足以承接回收页（安全余量 < 128 MB），停用可能触发 OOM Killer 杀掉关键进程。"
    ui_gate_line "必做动作：建议先释放内存占用进程，再执行停用。"
    ui_gate_end
    ask_yesno "仍要强行停用 ${p}？" n || { swap_warn "已中止停用 ${p}（防 OOM）"; return 1; }
  fi
  return 0
}
swap_fstab_entries()  { awk '$3=="swap"{print $1}' "${SWAP_FSTAB}" 2>/dev/null; }
swap_fstab_has()      { awk -v p="$1" '$1==p{f=1} END{exit (f?0:1)}' "${SWAP_FSTAB}" 2>/dev/null; }

swap_fstab_backup() {
  SWAP_FSTAB_BAK_COUNT=$((SWAP_FSTAB_BAK_COUNT + 1))
  local stamp bak_dir bak_name; stamp="$(date +%Y%m%d-%H%M%S)"
  mkdir -p -- "${BK_ROOT}/${stamp}" || swap_die "创建备份目录 ${BK_ROOT}/${stamp} 失败"
  (( SWAP_FSTAB_BAK_COUNT > 1 )) && SWAP_FSTAB_BAK="${BK_ROOT}/${stamp}/fstab.${SWAP_FSTAB_BAK_COUNT}" \
    || SWAP_FSTAB_BAK="${BK_ROOT}/${stamp}/fstab"
  while [[ -e "${SWAP_FSTAB_BAK}" ]]; do
    SWAP_FSTAB_BAK_COUNT=$((SWAP_FSTAB_BAK_COUNT + 1))
    SWAP_FSTAB_BAK="${BK_ROOT}/${stamp}/fstab.${SWAP_FSTAB_BAK_COUNT}"
  done
  cp -a -- "${SWAP_FSTAB}" "${SWAP_FSTAB_BAK}" || swap_die "备份 ${SWAP_FSTAB} 失败"
  bak_dir="$(dirname -- "${SWAP_FSTAB_BAK}")"
  bak_name="$(basename -- "${SWAP_FSTAB_BAK}")"
  _bk_write_meta_path "${bak_dir}" "${bak_name}" "${SWAP_FSTAB}" || swap_die "写入 ${SWAP_FSTAB} 备份元数据失败"
  bk_prune
  swap_info "已备份 fstab -> ${SWAP_FSTAB_BAK}"
}

swap_fstab_prepare() {
  swap_fstab_backup
  findmnt --verify >/dev/null 2>&1
  SWAP_FSTAB_BASELINE=$?
}

swap_fstab_verify_or_restore() {
  findmnt --verify >/dev/null 2>&1 && return 0
  if (( SWAP_FSTAB_BASELINE == 0 )); then
    swap_err "fstab 校验失败，正在从备份恢复..."
    cat "${SWAP_FSTAB_BAK}" > "${SWAP_FSTAB}" || { audit_log "fstab_restore" "${SWAP_FSTAB}" "fail" "restore_failed"; swap_die "恢复 ${SWAP_FSTAB} 失败，请手动执行: cp -a ${SWAP_FSTAB_BAK} ${SWAP_FSTAB}"; }
    audit_log "fstab_restore" "${SWAP_FSTAB}" "rollback" "verify_failed"
    swap_die "fstab 已恢复原状，操作中止"
  else
    swap_warn "fstab 校验发现问题，但修改前基线同样异常（非本次修改引起），请手动检查: ${SWAP_FSTAB}"
  fi
}

swap_fstab_append() {
  swap_fstab_prepare
  printf '%s none swap sw 0 0\n' "$1" >> "${SWAP_FSTAB}" || { audit_log "fstab_append" "${SWAP_FSTAB}" "fail" "entry=$1"; swap_die "写入 ${SWAP_FSTAB} 失败"; }
  swap_fstab_verify_or_restore
  audit_log "fstab_append" "${SWAP_FSTAB}" "ok" "entry=$1"
}

swap_fstab_remove() {
  local tmp
  swap_fstab_prepare
  tmp=$(mktemp) || { audit_log "fstab_remove" "${SWAP_FSTAB}" "fail" "mktemp_failed"; swap_die "创建临时文件失败"; }
  awk -v p="$1" '$1 != p' "${SWAP_FSTAB}" > "${tmp}" || { rm -f "${tmp}"; audit_log "fstab_remove" "${SWAP_FSTAB}" "fail" "awk_failed"; swap_die "处理 ${SWAP_FSTAB} 失败"; }
  cat "${tmp}" > "${SWAP_FSTAB}" || { rm -f "${tmp}"; audit_log "fstab_remove" "${SWAP_FSTAB}" "fail" "write_failed"; swap_die "写回 ${SWAP_FSTAB} 失败，请手动检查备份: ${SWAP_FSTAB_BAK}"; }
  rm -f "${tmp}"
  swap_fstab_verify_or_restore
  audit_log "fstab_remove" "${SWAP_FSTAB}" "ok" "entry=$1"
}

swap_size_to_mb() {
  local s="$1" n
  [[ "${s}" =~ ^([0-9]+)([GgMm]?)$ ]] || return 1
  n=$((10#${BASH_REMATCH[1]}))
  [[ "${BASH_REMATCH[2],,}" == "g" ]] && echo $((n * 1024)) || echo "${n}"
}

swap_recommend_mb() {
  local mem; mem=$(swap_get_mem_mb)
  [[ "${mem}" =~ ^[0-9]+$ ]] || mem=2048
  (( mem <= 2048 )) && echo 2048 || echo 4096
}

swap_write_swappiness() {
  local val="$1" other="" content=""
  if [[ -f "${SWAP_SYSCTL_CONF}" ]]; then
    other="$(grep -vE '^[[:space:]]*vm\.swappiness([[:space:]]|=|$)' "${SWAP_SYSCTL_CONF}" 2>/dev/null || true)"
  fi
  if [[ -n "${other}" ]]; then
    printf -v content '%s\nvm.swappiness = %s\n' "${other}" "${val}"
  else
    printf -v content 'vm.swappiness = %s\n' "${val}"
  fi
  printf '%s' "${content}" | atomic_write_file "${SWAP_SYSCTL_CONF}" 644 \
    || { audit_log "swappiness_set" "${SWAP_SYSCTL_CONF}" "fail" "write_failed"; swap_die "写入 ${SWAP_SYSCTL_CONF} 失败"; }
  sysctl -p "${SWAP_SYSCTL_CONF}" >/dev/null || { audit_log "swappiness_set" "${SWAP_SYSCTL_CONF}" "fail" "value=${val}"; swap_die "应用 swappiness 失败"; }
  audit_log "swappiness_set" "${SWAP_SYSCTL_CONF}" "ok" "value=${val}"
  swap_ok "swappiness 已设置为 ${val}（写入 ${SWAP_SYSCTL_CONF}）"
}

swap_delete_file() {
  local path="$1"
  if swap_is_active "${path}"; then
    swap_info "正在停用 ${path}（若 swap 正被使用可能需要一些时间）..."
    swapoff "${path}" 2>/dev/null || { audit_log "swap_delete" "${path}" "fail" "swapoff_failed"; swap_err "swapoff 失败: ${path}"; return 1; }
  fi
  rm -f -- "${path}" || { audit_log "swap_delete" "${path}" "fail" "rm_failed"; swap_err "删除文件失败: ${path}"; return 1; }
  swap_fstab_has "${path}" && swap_fstab_remove "${path}"
  audit_log "swap_delete" "${path}" "ok"
  swap_ok "已删除 ${path}"
}

swap_status_line() {
  printf '内存: %s | Swap: %s | swappiness: %s' "$(swap_get_mem_h)" "$(swap_summary)" "$(swappiness_now)"
}

swap_do_status() {
  local -a files entries zrams
  local line
  ui_box_top "Swap 状态"
  ui_box_sec "内存使用"
  while IFS= read -r line; do ui_box_line "${line#  }"; done < <(swap_show_free_h)
  mapfile -t files < <(swap_active_files)
  ui_box_sec "已启用的 swap"
  if ((${#files[@]} > 0)); then
    while IFS= read -r line; do ui_box_line "${line}"; done < <(swapon --show)
  else
    ui_box_line "${C_D}无${C_0}"
  fi
  mapfile -t zrams < <(swap_zram_devices)
  ui_box_sec "zram 设备"
  if ((${#zrams[@]} > 0)); then
    ui_box_kv "设备" "${zrams[*]}"
    ui_box_line "${C_Y}提示：已启用 zram 压缩内存，是否叠加磁盘 Swap 请结合内存需求权衡。${C_0}"
  else
    ui_box_line "${C_D}未启用${C_0}"
  fi
  ui_box_sec "swappiness"
  if [[ -f "${SWAP_SYSCTL_CONF}" ]]; then
    ui_box_kv "当前值" "$(swap_get_swappiness)（配置文件: ${SWAP_SYSCTL_CONF}）"
  else
    ui_box_kv "当前值" "$(swap_get_swappiness)（无独立配置文件，使用系统默认）"
  fi
  mapfile -t entries < <(swap_fstab_entries)
  ui_box_sec "fstab 中的 swap 条目"
  if ((${#entries[@]} > 0)); then
    for line in "${entries[@]}"; do ui_box_line "${line}"; done
  else
    ui_box_line "${C_D}无${C_0}"
  fi
  ui_box_sec "根分区空间"
  line="$(df -h / | sed -n '2p' || true)"
  [[ -n "${line}" ]] && ui_box_line "${line}" || ui_box_line "${C_D}不可用${C_0}"
  ui_box_end
}

_swap_create_core() {   # _swap_create_core <路径> <MB> <文件系统类型>
  local path="$1" size_mb="$2" fstype="$3" virt
  SWAP_PARTIAL_FILE="${path}"

  swap_info "1/5 创建文件（${size_mb}M）..."
  if ! fallocate -l "${size_mb}M" "${path}" 2>/dev/null; then
    swap_warn "fallocate 不可用（${fstype:-该文件系统}可能不支持），改用 dd 逐块写入，无进度显示，请耐心等待..."
    dd if=/dev/zero of="${path}" bs=1M count="${size_mb}" status=none 2>/dev/null || swap_die "创建文件失败"
  fi
  swap_info "2/5 设置权限（600）..."; chmod 600 "${path}" || swap_die "chmod 失败"
  swap_info "3/5 格式化为 swap..."; mkswap "${path}" >/dev/null || swap_die "mkswap 失败"
  swap_info "4/5 启用 swap..."
  if ! swapon "${path}" 2>/dev/null; then
    virt=$(systemd-detect-virt 2>/dev/null || true)
    case "${virt}" in
      openvz|lxc|lxc-libvirt|docker|podman|systemd-nspawn)
        swap_err "swapon 失败: 当前运行在 ${virt} 容器中，内核不允许自行启用 swap。"
        swap_err "此类 VPS 无法使用本流程创建 swap（如需 swap 请联系服务商）。"
        ;;
      *) swap_err "swapon 失败（未知原因），可运行 dmesg | tail 查看内核日志。" ;;
    esac
    swap_die "已清理，未对系统留下改动"
  fi
  swap_ok "  swap 已启用"

  swap_info "5/5 写入 fstab 实现开机持久化..."
  if swap_fstab_has "${path}"; then swap_warn "${SWAP_FSTAB} 已存在 ${path} 的条目，跳过写入"
  else swap_fstab_append "${path}"; fi
  SWAP_PARTIAL_FILE=""
}

swap_do_create() {
  local -a active=() size_opts=()
  local f mb mark rec_mb size_label size_mb path dir fstype avail_mb eff_avail_mb reclaim_mb=0
  local target_fs old_fs old_mb in_active=0 cur_sw new_sw="" i input

  mapfile -t active < <(swap_active_files)
  if ((${#active[@]} > 0)); then
    swap_warn "检测到已启用的 swap 文件:"
    printf '  %s\n' "${active[@]}"
    ask_yesno "替换 = 先完成参数校验与最终确认，再停用删除以上 swap 文件并创建新的。是否进入替换配置？" y || { swap_info "已取消。"; return 0; }
  fi

  rec_mb=$(swap_recommend_mb)
  for mb in 1024 2048 4096 8192; do
    mark=""; (( mb == rec_mb )) && mark="（推荐）"
    size_opts+=("$((mb / 1024))G${mark}")
  done
  size_opts+=("自定义大小")

  while true; do
    ui_box_top "选择 Swap 大小"
    ui_box_kv "物理内存" "$(swap_get_mem_h)"
    ui_box_sec "可选容量"
    for i in "${!size_opts[@]}"; do ui_box_item "$((i + 1))" "${size_opts[$i]}"; done
    ui_box_quit "取消"
    ui_box_end
    printf '请输入编号 [0-%d]（回车=取消）: ' "${#size_opts[@]}"
    read -r input || swap_die "输入中断，退出"
    input="${input//[[:space:]]/}"
    [[ -n "${input}" ]] || { swap_info "已取消。"; return 0; }
    if [[ "${input}" =~ ^[0-9]+$ ]]; then
      if (( 10#${input} == 0 )); then swap_info "已取消。"; return 0; fi
      if (( 10#${input} >= 1 && 10#${input} <= ${#size_opts[@]} )); then
        size_label="${size_opts[10#${input} - 1]}"; break
      fi
    fi
    swap_warn "无效输入: ${input}（请输入 0-${#size_opts[@]} 的编号）"
  done
  case "${size_label}" in
    "1G"*) size_mb=1024 ;; "2G"*) size_mb=2048 ;; "4G"*) size_mb=4096 ;; "8G"*) size_mb=8192 ;;
    *)
      while true; do
        swap_ask_value "自定义大小 例如 2G、512M，纯数字按 MB 计算" '^[0-9]+[GgMm]?$' "1024"
        size_mb=$(swap_size_to_mb "$SWAP_ANSWER") || { swap_warn "无法解析大小"; continue; }
        (( size_mb >= SWAP_MIN_MB )) && break
        swap_warn "Swap 至少需要 ${SWAP_MIN_MB}MB"
      done
      ;;
  esac

  while true; do
    swap_ask_value "Swap 文件路径" '^/[A-Za-z0-9._/-]+$' '/swapfile'
    path=$SWAP_ANSWER
    [[ "${path}" != *".."* && "${path}" != */ ]] || { swap_warn "路径不合法（不能包含 .. 或以 / 结尾）"; continue; }
    dir=$(dirname -- "${path}")
    [[ -d "${dir}" ]] || { swap_warn "目录不存在: ${dir}"; continue; }
    in_active=0
    for f in "${active[@]}"; do
      [[ "${f}" == "${path}" ]] && { in_active=1; break; }
    done
    if [[ -e "${path}" ]] && (( ! in_active )); then
      swap_warn "文件已存在: ${path}（请换一个路径，或先用「删除」功能清理）"; continue
    fi
    break
  done

  fstype=$(swap_get_fstype_of "${dir}")
  case "${fstype}" in
    btrfs|zfs) swap_die "文件系统 ${fstype} 不支持常规方式的 swap 文件（${dir} 所在分区），本程序不处理。" ;;
    "")        swap_warn "无法识别 ${dir} 的文件系统类型，将继续尝试。" ;;
  esac

  avail_mb=$(swap_get_avail_mb "${dir}")
  [[ "${avail_mb}" =~ ^[0-9]+$ ]] || swap_die "无法获取磁盘剩余空间"
  reclaim_mb=0
  if ((${#active[@]} > 0)); then
    target_fs="$(_swap_fs_id "${dir}")"
    for f in "${active[@]}"; do
      old_fs="$(_swap_fs_id "$(dirname -- "${f}")")"
      if [[ -n "${target_fs}" && "${old_fs}" == "${target_fs}" ]]; then
        old_mb="$(_swap_file_size_mb "${f}")"
        reclaim_mb=$(( reclaim_mb + old_mb ))
      fi
    done
  fi
  eff_avail_mb=$(( avail_mb + reclaim_mb ))
  (( reclaim_mb > 0 )) && swap_info "替换空间估算：当前剩余 ${avail_mb}M + 同分区待释放 ${reclaim_mb}M = 有效可用 ${eff_avail_mb}M"
  (( size_mb <= eff_avail_mb )) || { swap_err "空间不足: 需要 ${size_mb}M，该分区有效可用仅 ${eff_avail_mb}M"; return 1; }
  if (( eff_avail_mb - size_mb < SWAP_WARN_FREE_MB )); then
    swap_warn "创建后该分区剩余空间仅 $((eff_avail_mb - size_mb))M（不足 ${SWAP_WARN_FREE_MB}M），系统运行可能紧张"
    ask_yesno "仍要继续？" n || { swap_info "已取消。"; return 0; }
  fi

  cur_sw=$(swap_get_swappiness_default)
  if ask_yesno "是否同时调整 swappiness（当前: ${cur_sw}）？" y; then
    swap_ask_value "swappiness 值 0-100，VPS 常用 10" "${SWAP_SWAPPINESS_RE}" "10"
    new_sw=$SWAP_ANSWER
  fi

  ui_box_top "即将执行"
  ((${#active[@]} > 0)) && ui_box_kv "将替换旧文件" "${active[*]}" 12
  ui_box_kv "Swap 文件"  "${path} (${size_mb}M)" 12
  ui_box_kv "文件系统"   "${fstype:-未知}" 12
  ui_box_kv "开机持久化" "写入 ${SWAP_FSTAB}" 12
  [[ -n "${new_sw}" ]] && ui_box_kv "swappiness" "${cur_sw} -> ${new_sw}" 12
  ui_box_end
  ask_yesno "确认执行？" y || { swap_info "已取消。"; return 0; }

  if ((${#active[@]} > 0)); then
    for f in "${active[@]}"; do
      _swap_check_oom_risk "${f}" || return 1
    done
    for f in "${active[@]}"; do
      swap_delete_file "${f}" || swap_die "替换失败: 无法删除旧 swap 文件 ${f}"
    done
  fi
  _swap_create_core "${path}" "${size_mb}" "${fstype}"
  [[ -n "${new_sw}" ]] && swap_write_swappiness "${new_sw}"
  printf '\n'; swap_ok "完成！当前内存状态:"; swap_show_free_h; printf '\n'
}

swap_do_swappiness() {
  local cur val
  cur=$(swap_get_swappiness)
  ui_box_top "调整 swappiness"
  ui_box_kv "当前值" "${cur}（0 = 尽量不用 swap，100 = 积极使用；VPS 一般推荐 10）"
  if [[ -f "${SWAP_SYSCTL_CONF}" ]]; then ui_box_kv "配置文件" "${SWAP_SYSCTL_CONF}"
  else ui_box_kv "配置文件" "尚无独立配置文件，将创建: ${SWAP_SYSCTL_CONF}"; fi
  ui_box_end
  swap_ask_value "新的 swappiness 值 0-100" "${SWAP_SWAPPINESS_RE}" "$(swap_get_swappiness_default)"
  val=$SWAP_ANSWER
  [[ "${val}" != "$(swap_get_swappiness)" ]] || { swap_info "与当前值相同，未修改。"; return 0; }
  swap_write_swappiness "${val}"
  swap_info "验证: 当前生效值 = $(swap_get_swappiness)"
}

swap_do_delete() {
  local -a files
  local f prompt
  ui_box_top "关闭并删除 Swap"
  ui_box_end
  mapfile -t files < <(swap_active_files)
  while read -r f; do
    [[ -n "${f}" && -f "${f}" ]] || continue
    swap_is_active "${f}" || files+=("${f}")
  done < <(swap_fstab_entries)
  ((${#files[@]} > 0)) || { swap_info "没有可删除的 swap 文件（无已启用的，也无 fstab 残留条目）。"; return 0; }
  [[ -r "${SWAP_PROC_SWAPS}" ]] && awk 'NR>1 && $2=="partition"{f=1} END{exit !f}' "${SWAP_PROC_SWAPS}" && swap_info "注: 检测到 swap 分区，本程序只处理 swap 文件，不会触碰分区。"
  for f in "${files[@]}"; do
    printf '\n'
    swap_is_active "${f}" && prompt="确认删除 ${f} ?（停用 + 删除文件 + 移除 fstab 条目）" \
      || prompt="确认清理 ${f} ?（当前未启用，仅删除文件 + 移除 fstab 条目）"
    if ask_yesno "${prompt}" n; then
      if swap_is_active "${f}" && ! _swap_check_oom_risk "${f}"; then
        swap_warn "已跳过停用/删除 ${f}"
        continue
      fi
      swap_delete_file "${f}" || swap_err "删除 ${f} 失败，已跳过"
    fi
  done
  mapfile -t files < <(swap_active_files)
  if ((${#files[@]} == 0)) && [[ -f "${SWAP_SYSCTL_CONF}" ]] \
     && ask_yesno "是否同时移除 swappiness 配置（${SWAP_SYSCTL_CONF}）？" n; then
    rm -f -- "${SWAP_SYSCTL_CONF}"
    sysctl -w vm.swappiness=60 >/dev/null
    swap_ok "已移除 ${SWAP_SYSCTL_CONF}；运行时 swappiness 已设为 60（Debian/Ubuntu 默认值），重启后同样生效"
  fi
}

swap_menu() {
  local swap_pick
  local -a zrams=()
  while true; do
    scr_clear
    ui_box_top "Swap 管理"
    ui_box_sec "当前状态"
    ui_box_kv "内存"       "$(swap_get_mem_h)" 11
    ui_box_kv "Swap"       "$(swap_summary)" 11
    ui_box_kv "swappiness" "$(swappiness_now)" 11
    mapfile -t zrams < <(swap_zram_devices)
    if ((${#zrams[@]} > 0)); then
      ui_box_kv "zram" "${zrams[*]}（已启用压缩内存，叠加磁盘 Swap 请权衡）" 11
    else
      ui_box_kv "zram" "未启用" 11
    fi
    ui_box_sec "操作"
    ui_box_item 1 "查看 Swap 状态"
    ui_box_item 2 "创建 / 替换 Swap"
    ui_box_item 3 "调整 swappiness"
    ui_box_item 4 "关闭并删除 Swap"
    ui_box_quit
    ui_box_end
    while :; do
      printf '请选择操作 [0-4]（回车=返回主菜单）: '
      read -r swap_pick || swap_die "输入中断，退出"
      swap_pick="${swap_pick//[[:space:]]/}"; swap_pick="${swap_pick:-0}"
      if [[ "${swap_pick}" =~ ^[0-9]+$ ]] && (( 10#${swap_pick} <= 4 )); then swap_pick="$((10#${swap_pick}))"; break; fi
      swap_warn "无效输入: ${swap_pick}（请输入 0-4 的编号）"
    done
    case "${swap_pick}" in
      0) return 0 ;;
      1) swap_do_status ;;
      2) swap_do_create || true ;;
      3) swap_do_swappiness || true ;;
      4) swap_do_delete || true ;;
    esac
    scr_pause "按回车返回 Swap 菜单…"
  done
}

swap_auto_swappiness() {   # 自动路径固定 vm.swappiness=10
  [[ "$(swap_get_swappiness)" == "10" ]] && swap_info "swappiness 已是 10（未改动）" || swap_write_swappiness 10
}

swap_auto_create() {   # swap_auto_create <大小MB>：标准初始化用，全程无交互
  local size_mb="$1" path="/swapfile" fstype avail_mb virt
  fstype="$(swap_get_fstype_of /)"
  case "${fstype}" in
    btrfs|zfs) swap_warn "根分区文件系统为 ${fstype}，不支持常规方式的 swap 文件——跳过（菜单 7 也无法处理）"; return 0 ;;
    "")        swap_warn "无法识别根分区文件系统类型——跳过自动创建，可用菜单 7 手动尝试"; return 0 ;;
  esac
  virt="$(systemd-detect-virt 2>/dev/null || true)"
  case "${virt}" in
    openvz|lxc|lxc-libvirt|docker|podman|systemd-nspawn)
      swap_warn "当前运行在 ${virt} 容器中，内核不允许自行启用 swap——跳过"; return 0 ;;
  esac
  if [[ -e "${path}" ]]; then
    if swap_fstab_has "${path}"; then
      swapon "${path}" 2>/dev/null || { swap_err "重新启用 ${path} 失败（dmesg | tail 查看原因）——跳过"; return 0; }
      swap_ok "已重新启用现有 ${path}（fstab 条目已存在，未重建）"
      swap_auto_swappiness; return 0
    fi
    swap_warn "${path} 已存在但 fstab 无对应条目：为避免覆盖未知文件，跳过自动创建（请用菜单 7 手动处理）"; return 0
  fi
  avail_mb="$(swap_get_avail_mb /)"
  [[ "${avail_mb}" =~ ^[0-9]+$ ]] || { swap_warn "无法获取根分区剩余空间——跳过自动创建"; return 0; }
  (( size_mb <= avail_mb )) || { swap_warn "根分区剩余 ${avail_mb}M 不足 ${size_mb}M——跳过自动创建"; return 0; }
  (( avail_mb - size_mb >= SWAP_WARN_FREE_MB )) || { swap_warn "创建后根分区仅剩 $((avail_mb - size_mb))M（不足 ${SWAP_WARN_FREE_MB}M）——跳过自动创建，请用菜单 7 手动确认"; return 0; }

  _swap_create_core "${path}" "${size_mb}" "${fstype}"
  swap_auto_swappiness
  printf '\n'; swap_ok "完成！当前内存状态:"; swap_show_free_h
}

_swap_subshell() {
  (
    set +e
    set -uo pipefail
    trap - ERR
    trap 'swap_cleanup' EXIT
    trap 'exit 130' INT
    trap 'exit 143' TERM
    "$@"
  )
}
run_swap_menu() { _swap_subshell swap_menu; }
run_swap_auto() { _swap_subshell swap_auto_create "$1"; }

# ============ 模块 8：网络与 BBR ============
# 仅在内核支持时提供原生两行 BBR 开关（net.core.default_qdisc = fq / net.ipv4.tcp_congestion_control = bbr），
# 不内置任何非标 TCP 调优参数集；出站优先级仅维护 /etc/gai.conf；DNS 检查严格纯本地只读。

_bbr_rollback_conf() {
  local existed="$1" snap_tmp="$2" prev_qdisc="$3" prev_cc="$4" rb_tmp=""
  if (( existed )) && [[ -n "${snap_tmp}" && -f "${snap_tmp}" ]]; then
    rb_tmp="$(mktemp "${BBR_CONF}.rb.XXXXXX")" || { cp -a -- "${snap_tmp}" "${BBR_CONF}" 2>/dev/null || true; }
    if [[ -n "${rb_tmp}" ]]; then
      if cp -a -- "${snap_tmp}" "${rb_tmp}" && mv -f -- "${rb_tmp}" "${BBR_CONF}"; then
        :
      else
        rm -f -- "${rb_tmp}"
        cp -a -- "${snap_tmp}" "${BBR_CONF}" 2>/dev/null || true
      fi
    fi
  else
    rm -f -- "${BBR_CONF}"
  fi
  if [[ -n "${prev_qdisc}" && "${prev_qdisc}" != "未知" ]]; then
    sysctl -w "net.core.default_qdisc=${prev_qdisc}" >/dev/null 2>&1 || true
  fi
  if [[ -n "${prev_cc}" && "${prev_cc}" != "未知" ]]; then
    sysctl -w "net.ipv4.tcp_congestion_control=${prev_cc}" >/dev/null 2>&1 || true
  fi
}

bbr_do_enable_core() {
  local prev_cc prev_qdisc new_cc new_qdisc existed=0 snap_tmp="" apply_rc=0
  if ! bbr_kernel_supported --load; then
    audit_log "bbr_toggle" "${BBR_CONF}" "fail" "kernel_unsupported"
    die_action "当前内核不支持 BBR（可能为旧内核或受限容器宿主机），已拒绝写入 ${BBR_CONF}"
    return 1
  fi
  prev_cc="$(bbr_cc)"
  prev_qdisc="$(bbr_qdisc)"
  if [[ -f "${BBR_CONF}" ]]; then
    existed=1
    snap_tmp="$(mktemp)" || { die_action "创建 BBR 回滚临时快照失败"; return 1; }
    if ! cp -a -- "${BBR_CONF}" "${snap_tmp}"; then
      rm -f -- "${snap_tmp}"
      die_action "保存 ${BBR_CONF} 回滚快照失败"
      return 1
    fi
  fi

  if ! printf 'net.core.default_qdisc = fq\nnet.ipv4.tcp_congestion_control = bbr\n' \
    | atomic_write_file "${BBR_CONF}" 644; then
    [[ -n "${snap_tmp}" ]] && rm -f -- "${snap_tmp}"
    return 1
  fi

  sysctl -p "${BBR_CONF}" >/dev/null 2>&1 || apply_rc=$?
  new_cc="$(bbr_cc)"
  new_qdisc="$(bbr_qdisc)"
  if (( apply_rc != 0 )) || [[ "${new_cc}" != "bbr" || "${new_qdisc}" != "fq" ]]; then
    _bbr_rollback_conf "${existed}" "${snap_tmp}" "${prev_qdisc}" "${prev_cc}"
    [[ -n "${snap_tmp}" ]] && rm -f -- "${snap_tmp}"
    audit_log "bbr_toggle" "${BBR_CONF}" "rollback" "rc=${apply_rc},cc=${new_cc},qdisc=${new_qdisc}"
    die_action "应用 ${BBR_CONF} 失败或复查未通过（cc=${new_cc}, qdisc=${new_qdisc}），已自动回滚"
    return 1
  fi

  [[ -n "${snap_tmp}" ]] && rm -f -- "${snap_tmp}"
  audit_log "bbr_toggle" "${BBR_CONF}" "ok" "mode=enable"
  log "已启用原生 BBR（${BBR_CONF}，cc=${new_cc}, qdisc=${new_qdisc}）"
  return 0
}

bbr_do_toggle() {
  local avail="" cur_cc=""
  cur_cc="$(bbr_cc)"
  if [[ "${cur_cc}" == "bbr" && -f "${BBR_CONF}" ]]; then
    printf '当前已启用原生 BBR（配置文件：%s）。\n' "${BBR_CONF}"
    ask_yesno "确认备份并移除 ${BBR_CONF} 以关闭原生 BBR？" n || { log "保持 BBR 开启，未修改 ${BBR_CONF}"; return 0; }
    if ! backup_file "${BBR_CONF}" >/dev/null; then
      audit_log "bbr_toggle" "${BBR_CONF}" "fail" "backup_failed"
      die_action "备份 ${BBR_CONF} 失败，已中止关闭"
      return 1
    fi
    if ! rm -f -- "${BBR_CONF}"; then
      audit_log "bbr_toggle" "${BBR_CONF}" "fail" "rm_failed"
      die_action "移除 ${BBR_CONF} 失败"
      return 1
    fi
    avail="$(sysctl -n net.ipv4.tcp_available_congestion_control 2>/dev/null | tr -d '\r')" || true
    if [[ " ${avail} " == *" cubic "* ]]; then
      if sysctl -w net.ipv4.tcp_congestion_control=cubic >/dev/null 2>&1; then
        log "已移除 ${BBR_CONF} 并切换运行时拥塞控制为 cubic（当前：$(bbr_cc)）"
      else
        warn "已移除 ${BBR_CONF}，但运行时切回 cubic 失败，重启后将恢复系统默认"
      fi
    else
      warn "已移除 ${BBR_CONF}；当前可用拥塞控制算法不含 cubic，重启后将恢复系统默认"
    fi
    audit_log "bbr_toggle" "${BBR_CONF}" "ok" "mode=disable"
    return 0
  fi

  if ! bbr_kernel_supported --load; then
    audit_log "bbr_toggle" "${BBR_CONF}" "fail" "kernel_unsupported"
    die_action "当前内核不支持 BBR（可能为旧内核或受限容器宿主机），已拒绝写入 ${BBR_CONF}"
    return 1
  fi
  printf '即将向 %s 写入以下两行标准 Linux 内核参数（不含任何非标调优参数）：\n' "${BBR_CONF}"
  printf '  net.core.default_qdisc = fq\n'
  printf '  net.ipv4.tcp_congestion_control = bbr\n'
  ask_yesno "确认写入并立即执行 sysctl -p 生效？" y || { log "已取消开启原生 BBR"; return 0; }
  bbr_do_enable_core
}

bbr_do_show() {
  local avail=""
  ui_box_top "网络与 BBR 只读状态"
  ui_box_sec "当前 sysctl 值"
  sysctl net.ipv4.tcp_congestion_control net.core.default_qdisc 2>/dev/null || warn "sysctl 查询失败"
  ui_box_sec "内核 BBR 支持探测"
  avail="$(sysctl -n net.ipv4.tcp_available_congestion_control 2>/dev/null | tr -d '\r')" || true
  if bbr_kernel_supported; then
    printf '  内核支持：%s（可用算法：%s）\n' "支持" "${avail:-tcp_bbr 模块可用}"
  else
    printf '  内核支持：%s（可用算法：%s）\n' "不支持" "${avail:-未知}"
  fi
  ui_box_sec "${BBR_CONF}"
  [[ -f "${BBR_CONF}" ]] && cat "${BBR_CONF}" || warn "未找到 ${BBR_CONF}"
  ui_box_end
}

gai_write_pref() {   # gai_write_pref <1=IPv4优先 | 0=恢复默认>
  local enable="$1"
  {
    if [[ -f "${GAI_CONF}" ]]; then
      awk '{ l=$0; sub(/#.*/,"",l); split(l,f,/[[:space:]]+/); if (f[1]=="precedence" && f[2]=="::ffff:0:0/96" && f[3]=="100") next; print $0 }' "${GAI_CONF}"
    fi
    [[ "${enable}" == "1" ]] && printf 'precedence ::ffff:0:0/96 100\n'
    true
  } | atomic_write_file "${GAI_CONF}" 644 || return 1

  if [[ "${enable}" == "1" ]]; then
    gai_ipv4_preferred || { audit_log "gai_pref" "${GAI_CONF}" "fail" "mode=ipv4"; die_action "写入 ${GAI_CONF} 后复查未生效"; return 1; }
    audit_log "gai_pref" "${GAI_CONF}" "ok" "mode=ipv4"
    log "已切换为 IPv4 优先（${GAI_CONF} 复查通过）"
  else
    ! gai_ipv4_preferred || { audit_log "gai_pref" "${GAI_CONF}" "fail" "mode=default"; die_action "移除 ${GAI_CONF} 规则后复查仍为 IPv4 优先"; return 1; }
    audit_log "gai_pref" "${GAI_CONF}" "ok" "mode=default"
    log "已切回系统默认（IPv6 优先，${GAI_CONF} 复查通过）"
  fi
}

net_do_toggle_gai() {
  local want=1 prompt="当前为系统默认（IPv6 优先），是否切换为 IPv4 优先（写入 precedence ::ffff:0:0/96 100）？" keep="系统默认"
  printf '当前出站优先级：%s（配置文件：%s；仅调整 glibc 解析顺序，不禁用 IPv6）\n' "$(gai_state)" "${GAI_CONF}"
  if gai_ipv4_preferred; then
    want=0; prompt="当前为 IPv4 优先，是否切回系统默认（移除 precedence ::ffff:0:0/96 100）？"; keep="IPv4 优先"
  fi
  ask_yesno "${prompt}" n || { log "保持 ${keep}，未修改 ${GAI_CONF}"; return 0; }
  gai_write_pref "${want}"
}

net_do_dns_check() {
  local link_target="" resolv_lines="" resctl_out="" gai_rules="" hosts_out="" first_addr=""
  ui_box_top "DNS 解析配置与出站优先级验证（纯本地只读）"
  ui_box_sec "DNS 配置（${RESOLV_CONF}）"
  if [[ -L "${RESOLV_CONF}" ]]; then
    link_target="$(readlink "${RESOLV_CONF}" 2>/dev/null || printf '未知')"
    printf '  符号链接：%s -> %s\n' "${RESOLV_CONF}" "${link_target}"
  fi
  if [[ -r "${RESOLV_CONF}" ]]; then
    resolv_lines="$(awk '
      { sub(/\r$/, ""); sub(/^[[:space:]]+/, "") }
      $0 ~ /^(nameserver|search|options)[[:space:]]+/ { print }
    ' "${RESOLV_CONF}" 2>/dev/null || true)"
    if [[ -n "${resolv_lines}" ]]; then
      _print_indented_block "${resolv_lines}"
    else
      printf '  未找到有效的 nameserver / search / options 行\n'
    fi
  else
    warn "未能读取 ${RESOLV_CONF}（不存在或无权限）"
  fi

  ui_box_sec "systemd-resolved 摘要（resolvectl dns）"
  if command -v resolvectl >/dev/null 2>&1 && systemd_present; then
    resctl_out="$(LC_ALL=C resolvectl dns 2>/dev/null | tr -d '\r')" || true
    if [[ -n "${resctl_out}" ]]; then
      _print_indented_block "${resctl_out}"
    else
      printf '  resolvectl dns 无输出或查询不可用\n'
    fi
  else
    printf '  未检测到 systemd-resolved 或非 systemd 环境（已跳过）\n'
  fi

  ui_box_sec "出站优先级（${GAI_CONF}）"
  printf '  当前状态：%s\n' "$(gai_state)"
  if [[ -r "${GAI_CONF}" ]]; then
    gai_rules="$(awk '
      { line=$0; sub(/\r$/, "", line); sub(/#.*/, "", line); gsub(/^[[:space:]]+|[[:space:]]+$/, "", line) }
      line ~ /^(precedence|label|scopev4|reload)[[:space:]]+/ { print line }
    ' "${GAI_CONF}" 2>/dev/null || true)"
    if [[ -n "${gai_rules}" ]]; then
      _print_indented_block "${gai_rules}"
    else
      printf '  未配置有效规则行（使用 glibc 默认规则）\n'
    fi
  else
    printf '  文件不存在（使用 glibc 默认规则）\n'
  fi

  ui_box_sec "本地 glibc 解析顺序检查（零外网）"
  if command -v getent >/dev/null 2>&1; then
    hosts_out="$(LC_ALL=C getent ahosts localhost 2>/dev/null | tr -d '\r')" || true
    if [[ -n "${hosts_out}" ]]; then
      _print_indented_block "${hosts_out}"
      first_addr="$(awk 'NR==1{print $1}' <<<"${hosts_out}")" || true
      if [[ "${first_addr}" == *:* ]]; then
        printf '  顺序说明：localhost 首条返回为 IPv6（%s）\n' "${first_addr}"
      elif [[ -n "${first_addr}" ]]; then
        printf '  顺序说明：localhost 首条返回为 IPv4（%s）\n' "${first_addr}"
      fi
    else
      printf '  getent ahosts localhost 无输出\n'
    fi
  else
    printf '  未检测到 getent 命令（已跳过）\n'
  fi
  printf '  手动验证参考：getent ahosts deb.debian.org（本工具绝不主动发起公网请求）\n'
  ui_box_end
}

bbr_menu() {
  local cfg_state st_gai
  while :; do
    [[ -f "${BBR_CONF}" ]] && cfg_state="$(ui_badge ok "已存在")" || cfg_state="$(ui_badge none "不存在")"
    gai_ipv4_preferred && st_gai="$(ui_badge ok "IPv4 优先")" || st_gai="$(ui_badge none "IPv6 优先（系统默认）")"

    scr_clear
    ui_box_top "网络与 BBR"
    ui_box_sec "当前状态"
    ui_box_kv "拥塞控制" "$(ui_badge_bbr "$(bbr_cc)")"
    ui_box_kv "队列规则" "$(bbr_qdisc)"
    ui_box_kv "配置文件" "${cfg_state}"
    ui_box_kv "出站优先" "${st_gai}"
    ui_box_sec "操作"
    ui_box_item 1 "开启 / 关闭原生 BBR（写入标准两行内核参数并生效）"
    ui_box_item 2 "查看当前 sysctl 值、内核支持与配置文件"
    ui_box_item 3 "切换 IPv4 / IPv6 优先级（/etc/gai.conf）"
    ui_box_item 4 "查看 DNS 解析配置与出站优先级验证（只读）"
    ui_box_quit
    ui_box_end
    ask_menu "选择操作" 4
    case "${UI_REPLY}" in
      0) return 0 ;;
      1) act bbr_do_toggle || true ;;
      2) act bbr_do_show || true ;;
      3) act net_do_toggle_gai || true ;;
      4) act net_do_dns_check || true ;;
    esac
    page_wait "按回车返回网络与 BBR 菜单…"
  done
}
# ============ 模块 9：终检与报告 ============
V_RED=0
V_YEL=0
V_OK=0
V_INFO=0
declare -a V_LINES=()
declare -a V_FIX_MODULES=()
chk_ok()    { V_OK=$((V_OK+1));     V_LINES+=("[OK] $*");  printf '  %s[OK]%s %s\n' "${C_G}" "${C_0}" "$*"; }
chk_bad()   { V_RED=$((V_RED+1));   V_LINES+=("[X] $*");   printf '  %s[X]%s %s\n' "${C_R}" "${C_0}" "$*"; }
chk_warn()  { V_YEL=$((V_YEL+1));   V_LINES+=("[!] $*");   printf '  %s[!]%s %s\n' "${C_Y}" "${C_0}" "$*"; }
chk_info()  { V_INFO=$((V_INFO+1)); V_LINES+=("[-] $*");   printf '  %s[-]%s %s\n' "${C_D}" "${C_0}" "$*"; }

_v_add_fix_module() {   # _v_add_fix_module <模块号> <说明>：按模块号去重登记建议修复模块
  local mnum="$1" label="$2" entry
  for entry in "${V_FIX_MODULES[@]}"; do
    [[ "${entry%%:*}" == "${mnum}" ]] && return 0
  done
  V_FIX_MODULES+=("${mnum}:${label}")
}

_v_collect_fix_from_text() {
  local text="$1" line
  V_FIX_MODULES=()
  while IFS= read -r line; do
    _ui_strip_ansi "${line}"
    line="${_UI_PLAIN}"
    case "${line}" in
      *"[X] "*|*"[!] "*)
        case "${line}" in
          *"unattended-upgrades"*|*"needrestart"*|*"根分区使用率"*|*"reboot-required"*)
            _v_add_fix_module 2 "系统更新/自动更新/needrestart/磁盘或重启" ;;
          *"NTP "*)
            _v_add_fix_module 3 "NTP 时间同步" ;;
          *"sshd "*|*"passwordauthentication"*|*"kbdinteractiveauthentication"*|*"challengeresponseauthentication"*|*"permitrootlogin"*|*"ufw "*)
            _v_add_fix_module 5 "UFW 与 SSH 加固" ;;
          *"fail2ban"*|*"jail "*|*"99-1804-sshd.local"*|*"jail.local"*)
            _v_add_fix_module 6 "fail2ban 防护" ;;
        esac
        ;;
    esac
  done <<< "${text}"
}

_v_read_report_baseline() {   # 读取旧报告中的检查结果摘要与 [OK]/[X]/[!]/[-] 条目至内存（零私有状态文件）
  local rep_file="$1" in_res=0 line
  _V_PREV_EXISTED=0
  _V_PREV_SUMMARY=""
  _V_PREV_ITEMS=()
  [[ -f "${rep_file}" && -r "${rep_file}" ]] || return 0
  _V_PREV_EXISTED=1
  while IFS= read -r line || [[ -n "${line}" ]]; do
    line="${line%$'\r'}"
    if [[ "${line}" == "## 检查结果（"* ]]; then
      _V_PREV_SUMMARY="${line}"
      in_res=1
      continue
    fi
    if (( in_res )); then
      [[ "${line}" == "## "* ]] && break
      case "${line}" in
        "[OK] "*|"[X] "*|"[!] "*|"[-] "*) _V_PREV_ITEMS+=("${line}") ;;
      esac
    fi
  done < "${rep_file}"
}

_v_print_baseline_diff() {
  local -a cur_items=() added=() removed=()
  local line item found
  (( _V_PREV_EXISTED )) || return 0
  for line in "${V_LINES[@]}"; do
    case "${line}" in
      "[OK] "*|"[X] "*|"[!] "*|"[-] "*) cur_items+=("${line}") ;;
    esac
  done
  for item in "${cur_items[@]}"; do
    found=0
    for line in "${_V_PREV_ITEMS[@]}"; do
      if [[ "${line}" == "${item}" ]]; then found=1; break; fi
    done
    (( found )) || added+=("${item}")
  done
  for item in "${_V_PREV_ITEMS[@]}"; do
    found=0
    for line in "${cur_items[@]}"; do
      if [[ "${line}" == "${item}" ]]; then found=1; break; fi
    done
    (( found )) || removed+=("${item}")
  done
  printf '\n%s[较上次终检变化]%s\n' "${C_B}" "${C_0}"
  [[ -n "${_V_PREV_SUMMARY}" ]] && printf '  %s上次摘要：%s%s\n' "${C_D}" "${_V_PREV_SUMMARY#\#\# }" "${C_0}"
  if (( ${#added[@]} == 0 && ${#removed[@]} == 0 )); then
    printf '  与上次终检结果一致，无基线漂移\n'
    return 0
  fi
  for item in "${removed[@]}"; do
    printf '  %s- %s%s\n' "${C_D}" "${item}" "${C_0}"
  done
  for item in "${added[@]}"; do
    printf '  %s+ %s%s\n' "${C_Y}" "${item}" "${C_0}"
  done
}

_run_verify_body() {
  # 只读：全部结论来自当前系统状态，不从任何缓存推断历史端口/历史选择
  local in_init=0
  [[ "${1:-}" == "--in-init" ]] && in_init=1
  local eff actual pwd_auth kbd_key kbd_auth root_login allow_users jail_raw cc disk_usage
  local extra_uid0="" priv_summary="" pub_ports="" ua_recent="" ssh_hint_user="" cfg_snippet=""
  local fw_is_active=0 _V_PREV_EXISTED=0 _V_PREV_SUMMARY=""
  local -a _V_PREV_ITEMS=()
  V_RED=0; V_YEL=0; V_OK=0; V_INFO=0; V_LINES=(); V_FIX_MODULES=()

  log "1804 VPS Setup 终检"

  # ---- 第 1 层：安全基线检查（红灯阻塞项） ----
  printf '\n%s[安全基线检查（红灯阻塞项）]%s\n' "${C_B}" "${C_0}"
  V_LINES+=("### 安全基线检查（红灯阻塞项）")

  eff="$(ssh_eff)"
  actual="$(sshd_port "${eff}")"
  if ! command -v sshd >/dev/null 2>&1; then
    chk_bad "未找到 sshd，无法校验端口/认证策略"; _v_add_fix_module 5 "UFW 与 SSH 加固"
  elif [[ -z "${actual}" ]]; then
    chk_bad "sshd 实际端口无法读取（sshd -T 失败）"; _v_add_fix_module 5 "UFW 与 SSH 加固"
  else
    pwd_auth="$(eff_val "${eff}" passwordauthentication)"
    kbd_key="$(sshd_kbd_key "${eff}")"
    kbd_auth="$(eff_val "${eff}" "${kbd_key}")"
    root_login="$(eff_val "${eff}" permitrootlogin)"
    chk_ok "sshd 实际端口 = ${actual}"
    if [[ "${pwd_auth}" == "no" ]]; then chk_ok "passwordauthentication = no"; else chk_bad "passwordauthentication = ${pwd_auth:-未知}（须为 no）"; _v_add_fix_module 5 "UFW 与 SSH 加固"; fi
    if [[ "${kbd_auth}" == "no" ]]; then chk_ok "${kbd_key} = no"; else chk_bad "${kbd_key} = ${kbd_auth:-未知}（须为 no）"; _v_add_fix_module 5 "UFW 与 SSH 加固"; fi
    if [[ "${root_login}" == "no" ]]; then chk_ok "permitrootlogin = no"; else chk_bad "permitrootlogin = ${root_login:-未知}（须为 no）"; _v_add_fix_module 5 "UFW 与 SSH 加固"; fi
  fi

  fw_refresh
  if ! command -v ufw >/dev/null 2>&1; then
    chk_bad "ufw 未安装"; _v_add_fix_module 5 "UFW 与 SSH 加固"
  elif [[ "$(fw_state)" != "active" ]]; then
    chk_bad "ufw 未启用"; _v_add_fix_module 5 "UFW 与 SSH 加固"
  else
    fw_is_active=1
    chk_ok "ufw 已启用（规则 $(fw_rule_count) 条）"
    if [[ -n "${actual}" ]] && fw_has_rule "${actual}/tcp"; then
      chk_ok "ufw 已放行当前 SSH 端口 ${actual}/tcp"
    else
      chk_bad "ufw 未放行当前 SSH 端口 ${actual:-?}/tcp"; _v_add_fix_module 5 "UFW 与 SSH 加固"
    fi
  fi

  if ! command -v fail2ban-client >/dev/null 2>&1; then
    chk_bad "fail2ban 未安装"; _v_add_fix_module 6 "fail2ban 防护"
  elif systemctl is-active --quiet fail2ban && fail2ban-client status sshd >/dev/null 2>&1; then
    chk_ok "fail2ban sshd jail 运行中"
    local jail_conf jail_label
    jail_conf="$(f2b_active_conf_file)"
    jail_label="$(basename -- "${jail_conf:-$(f2b_dropin_path)}")"
    jail_raw="$(jail_val port)"
    jail_raw="${jail_raw//[[:space:]]/}"
    if [[ -z "${jail_conf}" || -z "${actual}" ]]; then
      chk_warn "无法确认 jail 端口与 sshd 一致（缺 ${jail_label} 或 jail.local，或读不到 sshd 端口），请人工核对 $(f2b_dropin_path) 或 ${JAIL}"
      _v_add_fix_module 6 "fail2ban 防护"
    elif [[ "${jail_raw:-22}" == "${actual}" ]]; then
      chk_ok "${jail_label} 端口与 sshd 一致（${actual}）"
    elif [[ -z "${jail_raw}" ]]; then
      chk_bad "${jail_label} 未写 port：fail2ban 盯默认端口 22，而 sshd 在 ${actual}——该端口的爆破拦不住"
      _v_add_fix_module 6 "fail2ban 防护"
    elif [[ "${jail_raw}" =~ ^[0-9]+$ ]]; then
      chk_bad "${jail_label} 端口 ${jail_raw} != sshd 实际端口 ${actual}：fail2ban 封的是 ${jail_raw} 的流量"
      _v_add_fix_module 6 "fail2ban 防护"
    else
      chk_warn "${jail_label} 的 port 写法（${jail_raw}）非纯数字，无法判定是否覆盖 ${actual}"
      _v_add_fix_module 6 "fail2ban 防护"
    fi
  else
    chk_bad "fail2ban 未运行或 sshd jail 未启用"; _v_add_fix_module 6 "fail2ban 防护"
  fi

  if ua_enabled; then chk_ok "unattended-upgrades 已启用"; else chk_bad "unattended-upgrades 未正确配置（检查 ${UA_FILE}）"; _v_add_fix_module 2 "系统更新/自动更新/needrestart/磁盘或重启"; fi
  if command -v needrestart >/dev/null 2>&1; then
    chk_ok "needrestart 已安装（升级后会提示重启受影响服务）"
  else
    chk_bad "needrestart 未安装（自动更新后服务不重启，libc/openssl 补丁不生效）"; _v_add_fix_module 2 "系统更新/自动更新/needrestart/磁盘或重启"
  fi

  # ---- 第 2 层：运维告警与安全审计（黄灯告警项） ----
  printf '\n%s[运维告警与安全审计（黄灯告警项）]%s\n' "${C_B}" "${C_0}"
  V_LINES+=("")
  V_LINES+=("### 运维告警与安全审计（黄灯告警项）")

  if ntp_active && ntp_synced; then
    chk_ok "NTP 服务运行且时钟已同步"
  elif ntp_active; then
    chk_warn "NTP 服务运行但时钟未同步"; _v_add_fix_module 3 "NTP 时间同步"
  else
    chk_warn "NTP 未激活"; _v_add_fix_module 3 "NTP 时间同步"
  fi
  disk_usage="$(df -P / 2>/dev/null | awk 'NR==2{gsub(/%/,""); print $5}' || true)"
  if [[ "${disk_usage}" =~ ^[0-9]+$ ]] && (( disk_usage < 90 )); then
    chk_ok "根分区使用率 ${disk_usage}%"
  else
    chk_warn "根分区使用率 ${disk_usage:-?}%（>=90% 或无法读取）"; _v_add_fix_module 2 "系统更新/自动更新/needrestart/磁盘或重启"
  fi
  if [[ -f /var/run/reboot-required ]]; then chk_warn "存在 reboot-required，建议重启"; _v_add_fix_module 2 "系统更新/自动更新/needrestart/磁盘或重启"; else chk_ok "无需重启"; fi

  extra_uid0="$(diag_extra_uid0_users)"
  priv_summary="$(diag_privileged_accounts)"
  if [[ -n "${extra_uid0}" ]]; then
    chk_warn "检测到除 root 外其他 UID 0 账号：${extra_uid0//$'\n'/ }（请立即核查）"
  else
    chk_ok "未发现除 root 外其他 UID 0 账号"
  fi
  _print_indented_block "${priv_summary}"

  pub_ports="$(diag_public_ports "${actual}")"
  if [[ "${pub_ports}" == *"docker-proxy"* || "${pub_ports}" == *"dockerd"* ]]; then
    chk_warn "发现 Docker 映射公网监听端口（可能绕过 UFW），请核对下方列表"
    _print_indented_block "${pub_ports}"
  elif [[ "${pub_ports}" == "无" ]]; then
    chk_ok "未发现公网非 SSH 监听端口"
  elif [[ "${pub_ports}" == 不可用* ]]; then
    chk_info "公网非 SSH 监听端口审计：${pub_ports}"
  else
    chk_info "发现公网非 SSH 监听端口（请人工核对是否必要）"
    _print_indented_block "${pub_ports}"
  fi

  ua_recent="$(diag_ua_recent_status)"
  chk_info "自动安全更新近期状态：${ua_recent}"

  # ---- 第 3 层：可选优化与人工复核参考 ----
  printf '\n%s[可选优化与人工复核参考]%s\n' "${C_B}" "${C_0}"
  V_LINES+=("")
  V_LINES+=("### 可选优化与人工复核参考")

  if swap_active; then chk_ok "Swap 已启用"; else chk_info "Swap 未启用（如内存充裕可接受）"; fi
  cc="$(bbr_cc)"
  if [[ "${cc}" == "bbr" ]]; then chk_ok "BBR 已启用"; else chk_info "BBR 未启用（当前 ${cc:-未知}，可选优化参考）"; fi
  if (( fw_is_active )); then
    chk_info "历史端口无法自动判定：请人工核对下方 UFW 规则中不再需要的历史 SSH 端口"
  fi

  # ---- 本地 SSH 客户端配置建议 ----
  allow_users="$(sshd_allowusers_raw "${eff}")"
  ssh_hint_user="${ADMIN_USER:-}"
  if [[ -z "${ssh_hint_user}" && -n "${allow_users}" ]]; then
    local tok u
    for tok in ${allow_users}; do
      u="${tok%%@*}"
      if [[ -n "${u}" && "${u}" != "root" ]]; then ssh_hint_user="${u}"; break; fi
    done
  fi
  [[ -n "${ssh_hint_user}" ]] || ssh_hint_user="<admin_user>"
  cfg_snippet="$(ssh_client_config_snippet "${actual:-<port>}" "${ssh_hint_user}")"

  printf '\n%s[本地 SSH 客户端配置建议（~/.ssh/config）]%s\n' "${C_B}" "${C_0}"
  _print_indented_block "${cfg_snippet}"

  # ---- 报告：覆写前读取旧报告基线（内存比对，零私有状态文件），同目录临时文件 chmod 600 原子替换 ----
  local hostn date_str os_name fw_rules rep_dir rep_tmp="" rep_wrote=0
  _v_read_report_baseline "${REPORT}"
  hostn="$(hostname)"
  date_str="$(date '+%Y-%m-%d %H:%M:%S')"
  os_name="$(grep PRETTY_NAME /etc/os-release 2>/dev/null | cut -d'"' -f2)" || true
  [[ "$(fw_state)" == "active" ]] && fw_rules="${FW_RAW}" || fw_rules="${FW_ADDED}"
  rep_dir="$(dirname -- "${REPORT}")"
  if mkdir -p -- "${rep_dir}" 2>/dev/null; then
    rep_tmp="$(mktemp "${REPORT}.tmp.XXXXXX" 2>/dev/null)" || rep_tmp=""
  fi
  if [[ -n "${rep_tmp}" ]]; then
    {
      cat <<EOF
# 1804 VPS Setup 终检报告

- 脚本版本： v${APP_VERSION}
- 主机： ${hostn}
- 时间： ${date_str}
- 发行版： ${os_name:-未知}

## 当前系统状态（实时读取，非缓存）

- SSH 端口（sshd -T）： ${actual:-未知}
- AllowUsers（sshd -T）： ${allow_users:-未限制}
- 管理员用户（本次进程）： ${ADMIN_USER:-未确定}
- ufw： $(fw_state)（入站默认 $(fw_default_in) / 出站默认 $(fw_default_out)，规则 $(fw_rule_count) 条）
- fail2ban： $(systemctl is-active fail2ban 2>/dev/null || true)；jail port = ${jail_raw:-未写入}
- swap： $(swap_summary)；swappiness = $(swappiness_now)
- BBR： $(bbr_cc)；qdisc = $(bbr_qdisc)
- 自动安全更新： $(ua_state)（近期状态：${ua_recent}）

## 安全审计明细（只读）

### 特权账号与 sudo 审计

\`\`\`
${priv_summary}
\`\`\`

### 公网非 SSH 监听端口

\`\`\`
${pub_ports}
\`\`\`

## ufw 规则（人工核对：不再需要的历史 SSH 端口应已移除）

\`\`\`
${fw_rules}
\`\`\`

## 检查结果（通过 ${V_OK} / 红灯 ${V_RED} / 运维告警 ${V_YEL} / 优化参考 ${V_INFO}）

EOF
      (( ${#V_LINES[@]} > 0 )) && printf '%s\n' "${V_LINES[@]}"
      cat <<EOF

## 本地 SSH 客户端配置建议（~/.ssh/config）

\`\`\`
${cfg_snippet}
\`\`\`
EOF
      true
    } > "${rep_tmp}" || true
    if [[ -s "${rep_tmp}" ]] && chmod 600 "${rep_tmp}" 2>/dev/null && mv -f -- "${rep_tmp}" "${REPORT}" 2>/dev/null; then
      rep_tmp=""
      rep_wrote=1
    else
      rm -f -- "${rep_tmp}" 2>/dev/null || true
      rep_tmp=""
    fi
  fi

  _v_print_baseline_diff

  printf '\n'
  (( rep_wrote )) && [[ -s "${REPORT}" ]] && log "报告已写入 ${REPORT}（权限 0600）" \
    || warn "报告写入失败（${REPORT}）：检查 /root 是否可写；检查结果仍在上方屏幕输出中"
  if (( V_RED > 0 )); then
    warn "存在 ${V_RED} 项红灯（通过 ${V_OK} / 红灯 ${V_RED} / 运维告警 ${V_YEL} / 优化参考 ${V_INFO}）：安全基线未达成"
    return 1
  elif (( V_YEL > 0 )); then
    if (( in_init )); then
      warn "安全基线无红灯，存在 ${V_YEL} 项运维告警（通过 ${V_OK} / 红灯 0 / 运维告警 ${V_YEL} / 优化参考 ${V_INFO}）。"
    else
      warn "安全基线无红灯，存在 ${V_YEL} 项运维告警（通过 ${V_OK} / 红灯 0 / 运维告警 ${V_YEL} / 优化参考 ${V_INFO}）。核对报告后在云平台创建最终 Snapshot。"
    fi
  else
    if (( in_init )); then
      log "安全基线全部通过，无红灯、无运维告警（通过 ${V_OK} / 红灯 0 / 运维告警 0 / 优化参考 ${V_INFO}）。"
    else
      log "安全基线全部通过，无红灯、无运维告警（通过 ${V_OK} / 红灯 0 / 运维告警 0 / 优化参考 ${V_INFO}）。核对报告后在云平台创建最终 Snapshot。"
    fi
  fi
}

run_verify() {
  if _ui_can_page; then
    local out="" rc=0
    out="$(_run_verify_body "$@" 2>&1)" || rc=$?
    _v_collect_fix_from_text "${out}"
    ui_page_text "${out}"
    return "${rc}"
  fi
  _run_verify_body "$@"
}

_v_show_fix_box() {
  local heading="$1" entry i=1
  ui_box_top "终检快捷修复引导"
  ui_box_line "${C_D}${heading}${C_0}"
  for entry in "${V_FIX_MODULES[@]}"; do
    ui_box_item "${i}" "跳转模块 [${entry%%:*}] ${entry#*:}"
    i=$((i + 1))
  done
  ui_box_item "r" "立即重新运行终检"
  ui_box_quit "返回终检菜单"
  ui_box_end
}

verify_do_run_and_remediate() {
  local choice entry mnum
  local -a mod_nums=()
  while :; do
    run_verify || true
    if (( ${#V_FIX_MODULES[@]} == 0 )); then
      return 0
    fi
    mod_nums=()
    for entry in "${V_FIX_MODULES[@]}"; do
      mod_nums+=("${entry%%:*}")
    done
    printf '\n'
    _v_show_fix_box "检测到红灯或可修复黄灯项，可直接跳转对应模块修复后按 r 复检："
    while :; do
      read -rp "选择修复项 [1-${#mod_nums[@]}/r/0]（回车=返回终检菜单）: " choice || die "输入中断"
      choice="${choice:-0}"
      case "${choice}" in
        0) return 0 ;;
        r|R) break ;;
        *)
          if [[ "${choice}" =~ ^[0-9]+$ ]] && (( 10#${choice} >= 1 && 10#${choice} <= ${#mod_nums[@]} )); then
            mnum="${mod_nums[10#${choice} - 1]}"
            case "${mnum}" in
              2) act base_menu || true ;;
              3) act timezone_menu || true ;;
              5) act fw_menu || true ;;
              6) act f2b_menu || true ;;
            esac
            printf '\n'
            _v_show_fix_box "已从模块 [${mnum}] 返回；可继续跳转修复或按 r 立即重新运行终检："
            continue
          fi
          warn "无效输入：请输入 1-${#mod_nums[@]}、r 或 0"
          ;;
      esac
    done
  done
}

_print_indented_block() {
  local line
  [[ -n "$1" ]] || return 0
  while IFS= read -r line; do
    [[ -n "${line}" ]] && printf '  %s\n' "${line}"
  done <<< "$1"
}
_diag_sec() { printf '\n%s[%s]%s\n' "${C_D}" "$1" "${C_0}"; }

_run_sysinfo_body() {
  ui_box_top "本机硬件、流量与监听端口概览（只读）"
  ui_box_end
  _diag_sec "系统与硬件"
  ui_kv "主机名"   "$(sys_hostname)"
  ui_kv "发行版"   "$(sys_os_pretty)"
  ui_kv "内核"     "$(sys_kernel)"
  ui_kv "架构"     "$(sys_arch)"
  ui_kv "CPU 型号" "$(sys_cpu_model)"
  ui_kv "CPU 核数" "$(sys_cpu_cores)"
  ui_kv "系统负载" "$(sys_loadavg)"
  ui_kv "运行时长" "$(sys_uptime)"

  _diag_sec "资源占用"
  ui_kv "物理内存" "$(sys_mem_summary)"
  ui_kv "Swap"     "$(sys_swap_mem_summary)"
  printf '  挂载点使用率：\n';           _print_indented_block "$(sys_disk_usage)"

  _diag_sec "网络与监听端口"
  printf '  网卡地址（ip -br addr）：\n';    _print_indented_block "$(sys_net_addrs)"
  printf '  网卡累计流量（/proc/net/dev）：\n'; _print_indented_block "$(sys_net_traffic)"
  printf '  当前监听端口（ss -tulnp）：\n';   _print_indented_block "$(sys_listen_ports)"
}

run_sysinfo() {
  if _ui_can_page; then
    local out=""
    out="$(_run_sysinfo_body)" || true
    ui_page_text "${out}"
    return 0
  fi
  _run_sysinfo_body
}

_run_service_audit_body() {
  ui_box_top "服务异常与登录审计排障（只读）"
  ui_box_end
  _diag_sec "失败的 systemd 单元（systemctl --failed）"; _print_indented_block "$(diag_failed_units)"
  _diag_sec "关键服务状态";                              _print_indented_block "$(diag_key_services)"
  _diag_sec "公网非 SSH 监听端口审计";                   _print_indented_block "$(diag_public_ports "$(sshd_port)")"
  _diag_sec "特权账号与 sudo 审计";                      _print_indented_block "$(diag_privileged_accounts)"
  _diag_sec "自动安全更新近期状态";                      _print_indented_block "$(diag_ua_recent_status)"
  _diag_sec "近期登录记录（last -n 10）";                _print_indented_block "$(diag_last_logins)"
  _diag_sec "近期失败登录（lastb -n 10）";               _print_indented_block "$(diag_lastb_failures)"
  _diag_sec "近期 SSH 认证失败日志（journalctl）";       _print_indented_block "$(diag_ssh_auth_journal)"
  printf '\n  %s提示：如需查看指定服务完整近期日志，可返回选「[5] 按服务名查看近期日志」。%s\n' "${C_D}" "${C_0}"
}

run_service_audit() {
  if _ui_can_page; then
    local out=""
    out="$(_run_service_audit_body)" || true
    ui_page_text "${out}"
    return 0
  fi
  _run_service_audit_body
}

run_unit_journal() {
  local unit mode tchoice since_val="" out="" rc=0 body="" cmd_label=""
  local -a jargs=()
  ui_box_top "按服务名查看近期日志（journalctl，只读）"
  ui_box_end
  if ! command -v journalctl >/dev/null 2>&1 || ! systemd_present; then
    warn "未检测到运行中的 systemd 或 journalctl，无法查看服务日志"; return 0
  fi
  printf '  常见服务：ssh、ufw、fail2ban、unattended-upgrades、cron、docker\n'
  unit="$(ask_input_opt "输入服务单元名（如 ssh、fail2ban、nginx）" v_unit_name "取消")" || { die_action "输入中断"; return 1; }
  [[ -n "${unit}" ]] || { log "已取消查看日志"; return 0; }

  ui_box_top "日志筛选模式 · ${unit}"
  ui_box_item 1 "最近 50 条（默认）"
  ui_box_item 2 "最近 200 条"
  ui_box_item 3 "仅错误及以上级别（-p err -n 100）"
  ui_box_item 4 "按时间范围筛选（--since）"
  ui_box_item 5 "实时追踪日志（-f，按 Ctrl-C 退出追踪返回 TUI）"
  ui_box_quit "取消"
  ui_box_end
  while :; do
    read -rp "选择筛选模式 [0-5]（回车=默认 1）: " mode || die "输入中断"
    mode="${mode:-1}"
    case "${mode}" in
      0) log "已取消查看日志"; return 0 ;;
      1) jargs=(-u "${unit}" -n 50 --no-pager); cmd_label="journalctl -u ${unit} -n 50 --no-pager"; break ;;
      2) jargs=(-u "${unit}" -n 200 --no-pager); cmd_label="journalctl -u ${unit} -n 200 --no-pager"; break ;;
      3) jargs=(-u "${unit}" -p err -n 100 --no-pager); cmd_label="journalctl -u ${unit} -p err -n 100 --no-pager"; break ;;
      4)
        ui_box_top "选择时间范围 · ${unit}"
        ui_box_item 1 "最近 1 小时（1 hour ago）"
        ui_box_item 2 "最近 24 小时（24 hours ago）"
        ui_box_item 3 "最近 7 天（7 days ago）"
        ui_box_item 4 "自定义 --since（如 '2026-12-01 00:00:00' 或 '2 hours ago'）"
        ui_box_quit "取消"
        ui_box_end
        ask_menu "选择时间范围" 4 "取消"
        tchoice="${UI_REPLY}"
        case "${tchoice}" in
          0) log "已取消查看日志"; return 0 ;;
          1) since_val="1 hour ago" ;;
          2) since_val="24 hours ago" ;;
          3) since_val="7 days ago" ;;
          4)
            while :; do
              read -rp "输入 --since 时间表达式（回车=取消）: " since_val || die "输入中断"
              [[ -n "${since_val}" ]] || { log "已取消查看日志"; return 0; }
              if (( ${#since_val} > 64 )) || [[ "${since_val}" == *[[:cntrl:]]* || "${since_val}" == -* ]]; then
                warn "时间表达式非法（禁止控制字符、前导 - 或超长 64 字符）"
                continue
              fi
              break
            done
            ;;
        esac
        jargs=(-u "${unit}" --since "${since_val}" --no-pager)
        cmd_label="journalctl -u ${unit} --since '${since_val}' --no-pager"
        break
        ;;
      5)
        log "开始实时追踪 ${unit} 日志（按 Ctrl-C 退出追踪并返回菜单）"
        # 父 shell 设 no-op（而非 SIG_IGN）以接住前台进程组 SIGINT，同时允许子 shell 用 trap - INT 恢复默认终止 journalctl
        trap ':' INT
        (
          trap - INT
          LC_ALL=C journalctl -u "${unit}" -f
        ) || rc=$?
        trap 'ui_abort' INT
        if (( rc == 130 )); then
          log "已退出实时日志追踪（${unit}）"
        elif (( rc != 0 )); then
          warn "journalctl 实时追踪 ${unit} 返回异常（exit ${rc}）"
        fi
        return 0
        ;;
      *) warn "无效输入：请输入 0-5" ;;
    esac
  done

  out="$(LC_ALL=C journalctl "${jargs[@]}" 2>&1)" || rc=$?
  out="${out//$'\r'/}"
  if (( rc != 0 )); then
    _diag_sec "${cmd_label}"
    warn "journalctl 查询 ${unit} 返回异常（exit ${rc}）"
    [[ -n "${out}" ]] && ui_page_text "$(_print_indented_block "${out}")"
    return 0
  fi
  body="$(
    _diag_sec "${cmd_label}"
    [[ -n "${out}" ]] && _print_indented_block "${out}" || printf '  无日志记录（%s）\n' "${unit}"
  )"
  ui_page_text "${body}"
}

run_disk_scan() {
  local target rc=0
  ui_box_top "磁盘大目录定位（ncdu / du，只读）"
  ui_box_end
  printf '  常用目录：/、/var、/home、/root、/usr\n'
  target="$(ask_input_def "扫描目录路径" v_scan_path "/")" || { die_action "输入中断"; return 1; }
  if command -v ncdu >/dev/null 2>&1; then
    log "调用 ncdu 只读扫描 ${target}（按 q 退出 ncdu）"
    ncdu -r -x "${target}" || rc=$?
    (( rc == 0 )) && return 0
    warn "ncdu 退出异常（exit ${rc}），降级使用 du 列出大目录 Top 20"
  else
    log "未安装 ncdu，降级使用 du 列出 ${target} 大目录 Top 20（同文件系统）"
  fi
  _diag_sec "du -x -h -d 1 ${target}（Top 20）"
  _print_indented_block "$(diag_du_top "${target}")"
}

run_cron_audit() {
  auto_detect_admin
  ui_box_top "定时任务总览（timers / cron，只读）"
  ui_box_end
  _diag_sec "systemd timers（systemctl list-timers --all）"; _print_indented_block "$(diag_timers)"
  _diag_sec "root crontab（crontab -u root -l）";             _print_indented_block "$(diag_user_crontab root)"
  _diag_sec "当前管理员 crontab"
  if [[ -n "${ADMIN_USER}" && "${ADMIN_USER}" != "root" ]] && user_exists "${ADMIN_USER}"; then
    printf '  管理员：%s\n' "${ADMIN_USER}"
    _print_indented_block "$(diag_user_crontab "${ADMIN_USER}")"
  else
    printf '  未确定当前管理员（仅检查 root；可在主菜单 4 指定管理员后再查看）\n'
  fi
  _diag_sec "${CRON_D_DIR} 概览"; _print_indented_block "$(diag_cron_d)"
}

run_proc_oom() {
  ui_box_top "进程资源 Top 与 OOM Killer 排查（只读）"
  ui_box_end
  _diag_sec "内存占用 Top 10 进程（ps --sort=-%mem）";        _print_indented_block "$(diag_top_mem)"
  _diag_sec "CPU 占用 Top 10 进程（ps --sort=-%cpu）";         _print_indented_block "$(diag_top_cpu)"
  _diag_sec "内核 OOM Killer 记录（journalctl -k / dmesg）";   _print_indented_block "$(diag_oom_events)"
  printf '\n  %s提示：若服务无故退出且存在 OOM 记录，可回主菜单 7 检查或扩容 Swap。%s\n' "${C_D}" "${C_0}"
}

bk_restore_hint() {
  local bak_file="$1" live_file="$2" canon
  canon="$(_bk_base_name "${bak_file}")"
  printf '\n'
  if [[ "${canon}" == "authorized_keys" ]]; then
    if [[ -n "${live_file}" ]]; then
      printf '  %s人工恢复命令（该文件仅提供只读对比，不自动写盘）：%s\n' "${C_D}" "${C_0}"
      printf '    cp -a %q %q && chmod 600 %q\n' "${bak_file}" "${live_file}" "${live_file}"
    else
      printf '  %s提示：%sauthorized_keys 属用户级文件，无法仅凭文件名确定所属账号（如 /home/<用户>/.ssh/authorized_keys 或 /root/.ssh/authorized_keys）。\n' "${C_Y}" "${C_0}"
      printf '  人工恢复参考：cp -a %q /home/<用户>/.ssh/authorized_keys && chmod 600 /home/<用户>/.ssh/authorized_keys\n' "${bak_file}"
    fi
    return 0
  fi
  if [[ -z "${live_file}" ]]; then
    printf '  %s提示：%s未匹配到固定系统路径（若为 sudoers 片段请恢复至 %s/<用户> 并执行 chmod 0440 && visudo -c）。\n' "${C_Y}" "${C_0}" "${SUDOERS_D_DIR}"
    printf '  人工恢复参考：cp -a %q <目标路径>\n' "${bak_file}"
    return 0
  fi
  if bk_is_restorable "${bak_file}"; then
    printf '  %s人工恢复命令（也可在上层菜单选 [3] 受控恢复）：%s\n' "${C_D}" "${C_0}"
  else
    printf '  %s人工恢复命令（该文件仅提供只读对比，不自动写盘）：%s\n' "${C_D}" "${C_0}"
  fi
  printf '    cp -a %q %q\n' "${bak_file}" "${live_file}"
  case "${canon}" in
    01-hardening.conf)
      printf '  后续校验：sshd -t && systemctl reload ssh（或使用主菜单 5 -> 9 恢复）\n'
      ;;
    jail.local|99-1804-sshd.local)
      printf '  后续校验：fail2ban-client -t && systemctl restart fail2ban\n'
      ;;
    fstab)
      printf '  后续校验：findmnt --verify\n'
      ;;
    99-swappiness.conf|99-bbr.conf)
      printf '  后续应用：sysctl -p %q\n' "${live_file}"
      ;;
    daemon.json)
      printf '  后续应用：systemctl reload docker（或 systemctl restart docker）\n'
      ;;
    99-limit.conf)
      printf '  后续应用：systemctl restart systemd-journald\n'
      ;;
    *)
      if [[ "${live_file}" == "${SUDOERS_D_DIR}/"* ]]; then
        printf '  后续校验：chmod 0440 %q && visudo -c\n' "${live_file}"
      fi
      ;;
  esac
}

_bk_inspect_file_body() {
  local bak_file="$1" mode="$2" live_file="$3"
  local bak_link live_link diff_out="" diff_rc=0

  printf '\n  备份文件：%s\n' "${bak_file}"
  printf '  目标路径：%s\n' "${live_file:-未知（需人工确认所属路径）}"

  if [[ -L "${bak_file}" ]]; then
    bak_link="$(readlink "${bak_file}" 2>/dev/null || printf '未知')"
    printf '  备份内容（符号链接）：-> %s\n' "${bak_link}"
    if [[ -n "${live_file}" ]]; then
      if [[ -L "${live_file}" ]]; then
        live_link="$(readlink "${live_file}" 2>/dev/null || printf '未知')"
        printf '  当前系统（符号链接）：-> %s\n' "${live_link}"
        [[ "${bak_link}" == "${live_link}" ]] && printf '  对比结果：符号链接目标一致（无差异）\n' || printf '  对比结果：符号链接目标不同\n'
      elif [[ -e "${live_file}" ]]; then printf '  当前系统：存在常规文件或目录（非符号链接）\n'
      else printf '  当前系统文件不存在（%s）\n' "${live_file}"; fi
    fi
    bk_restore_hint "${bak_file}" "${live_file}"; return 0
  fi

  if [[ "${mode}" == "full" ]]; then
    _diag_sec "备份文件完整内容"
    cat "${bak_file}" 2>/dev/null || warn "读取备份文件失败：${bak_file}"
  elif [[ -z "${live_file}" ]]; then
    _diag_sec "无法自动定位系统目标路径，以下展示备份文件内容"
    cat "${bak_file}" 2>/dev/null || warn "读取备份文件失败：${bak_file}"
  elif [[ ! -e "${live_file}" && ! -L "${live_file}" ]]; then
    _diag_sec "当前系统对应文件不存在，以下展示备份文件内容"
    cat "${bak_file}" 2>/dev/null || warn "读取备份文件失败：${bak_file}"
  elif ! command -v diff >/dev/null 2>&1; then
    warn "未安装 diff 命令，以下展示备份文件内容"
    cat "${bak_file}" 2>/dev/null || warn "读取备份文件失败：${bak_file}"
  else
    diff_out="$(LC_ALL=C diff -u "${bak_file}" "${live_file}" 2>&1)" || diff_rc=$?
    if (( diff_rc == 0 )); then
      printf '\n  对比结果：备份与当前系统文件完全一致（无差异）\n'
    elif (( diff_rc == 1 )); then
      _diag_sec "unified diff: 备份 (-) vs 当前系统 (+)"
      printf '%s\n' "${diff_out}" | ui_color_diff
    else
      warn "diff 对比返回异常（exit ${diff_rc}），以下展示输出与备份文件内容"
      [[ -n "${diff_out}" ]] && _print_indented_block "${diff_out}"
      cat "${bak_file}" 2>/dev/null || true
    fi
  fi
  bk_restore_hint "${bak_file}" "${live_file}"
}

bk_inspect_file() {
  local bak_file="$1" mode="${2:-diff}" live_file out=""
  [[ -e "${bak_file}" || -L "${bak_file}" ]] || { warn "备份文件不存在：${bak_file}"; return 1; }
  live_file="$(bk_target_path "${bak_file}")"
  if _ui_can_page; then
    out="$(_bk_inspect_file_body "${bak_file}" "${mode}" "${live_file}" 2>&1)" || true
    ui_page_text "${out}"
    return 0
  fi
  _bk_inspect_file_body "${bak_file}" "${mode}" "${live_file}"
}

_bk_validate_gai_conf() {
  awk '
    {
      sub(/\r$/, "")
      sub(/#.*$/, "")
      gsub(/^[[:space:]]+|[[:space:]]+$/, "")
      if ($0 == "") next
      if ($1 != "label" && $1 != "precedence" && $1 != "scopev4" && $1 != "reload") { bad = 1; exit 1 }
    }
    END { exit (bad ? 1 : 0) }
  ' "$1" 2>/dev/null
}

_bk_validate_swappiness_conf() {
  awk '
    {
      sub(/\r$/, "")
      sub(/#.*$/, "")
      gsub(/^[[:space:]]+|[[:space:]]+$/, "")
      if ($0 == "") next
      if ($0 ~ /^vm\.swappiness[[:space:]]*=[[:space:]]*[0-9]+$/) {
        val = $0; sub(/^vm\.swappiness[[:space:]]*=[[:space:]]*/, "", val)
        if (val ~ /^(0|[1-9][0-9]*)$/ && val + 0 >= 0 && val + 0 <= 100) { ok = 1; next }
      }
      bad = 1; exit 1
    }
    END { exit (ok && !bad ? 0 : 1) }
  ' "$1" 2>/dev/null
}

_bk_validate_journald_limit() {
  local f="$1" lim=""
  grep -qE '^[[:space:]]*\[Journal\][[:space:]]*$' "${f}" 2>/dev/null || return 1
  lim="$(_ini_val "${f}" "[Journal]" "SystemMaxUse")"
  [[ -n "${lim}" ]] || return 1
  v_journal_size "${lim}" >/dev/null 2>&1
}

_bk_validate_hosts() {
  local f="$1"
  [[ -s "${f}" ]] || return 1
  if LC_ALL=C grep -qP '[\x00-\x08\x0b\x0c\x0e-\x1f\x7f]' "${f}" 2>/dev/null; then
    return 1
  fi
  if ! LC_ALL=C awk '
    {
      if ($0 ~ /[\001-\010\013\014\016-\037\177]/) { bad = 1; exit 1 }
      sub(/\r$/, "")
      sub(/#.*$/, "")
      if ($0 ~ /^[[:space:]]*$/) next
      if (($1 == "127.0.0.1" || $1 == "::1") && NF >= 2) loop_ok = 1
    }
    END { exit (loop_ok && !bad ? 0 : 1) }
  ' "${f}" 2>/dev/null; then
    return 1
  fi
  return 0
}

_bk_validate_apt_conf() {
  local f="$1"
  [[ -s "${f}" ]] || return 1
  awk '
    {
      sub(/\r$/, "")
      gsub(/^[[:space:]]+|[[:space:]]+$/, "")
      if ($0 == "" || $0 ~ /^#/ || $0 ~ /^\/\//) next
      if ($0 ~ /^(APT|Unattended-Upgrade)::.+;[[:space:]]*$/) { ok = 1; next }
      bad = 1; exit 1
    }
    END { exit (ok && !bad ? 0 : 1) }
  ' "${f}" 2>/dev/null
}

_bk_validate_bbr_conf() {
  local f="$1"
  [[ -s "${f}" ]] || return 1
  awk '
    {
      sub(/\r$/, "")
      sub(/#.*$/, "")
      gsub(/^[[:space:]]+|[[:space:]]+$/, "")
      if ($0 == "") next
      if ($0 ~ /^net\.core\.default_qdisc[[:space:]]*=[[:space:]]*[A-Za-z0-9_-]+$/ ||
          $0 ~ /^net\.ipv4\.tcp_congestion_control[[:space:]]*=[[:space:]]*[A-Za-z0-9_-]+$/) {
        ok = 1; next
      }
      bad = 1; exit 1
    }
    END { exit (ok && !bad ? 0 : 1) }
  ' "${f}" 2>/dev/null
}

_bk_write_restored() {
  local bak_file="$1" live_file="$2" dir tmp=""
  dir="$(dirname "${live_file}")"
  mkdir -p "${dir}" || { die_action "创建目录 ${dir} 失败"; return 1; }
  tmp="$(mktemp "${live_file}.tmp.XXXXXX")" || { die_action "创建临时恢复文件失败"; return 1; }
  if ! cat "${bak_file}" > "${tmp}" || ! chmod 644 "${tmp}" || ! mv -f -- "${tmp}" "${live_file}"; then
    rm -f -- "${tmp}"
    die_action "写入 ${live_file} 失败"
    return 1
  fi
  return 0
}

_bk_rollback_live() {
  local live_file="$1" existed="$2" snap_tmp="$3" rb_tmp=""
  if (( existed )) && [[ -n "${snap_tmp}" && -f "${snap_tmp}" ]]; then
    rb_tmp="$(mktemp "${live_file}.rb.XXXXXX")" || { cp -a "${snap_tmp}" "${live_file}" 2>/dev/null || true; return 0; }
    if cp -a "${snap_tmp}" "${rb_tmp}" && mv -f -- "${rb_tmp}" "${live_file}"; then
      return 0
    fi
    rm -f -- "${rb_tmp}"
    cp -a "${snap_tmp}" "${live_file}" 2>/dev/null || true
  elif (( ! existed )); then
    rm -f -- "${live_file}"
  fi
}

bk_restore_file() {   # bk_restore_file <bak_file>：白名单受控恢复（前置校验 + 备份 + 原子写 + 校验失败自动回滚）
  local bak_file="$1" base canon live_file expected_lim="" existed=0 snap_tmp="" ok=0 i cur_ssh="" newport="" docker_running=0
  if ! bk_is_restorable "${bak_file}"; then
    die_action "该文件不在受控恢复白名单内或非有效常规文件：${bak_file}"
    return 1
  fi
  base="$(basename "${bak_file}")"
  canon="$(_bk_base_name "${bak_file}")"
  live_file="$(bk_target_path "${bak_file}")"

  # ---- 前置检查与静态校验（未写盘、未弹窗确认前拦截） ----
  case "${canon}" in
    01-hardening.conf)
      command -v sshd >/dev/null 2>&1 || { die_action "未检测到 sshd，无法受控恢复 ${base}"; return 1; }
      [[ -s "${bak_file}" ]] || { die_action "备份文件 ${base} 为空，拒绝恢复"; return 1; }
      cur_ssh="$(sshd_port)"
      ;;
    jail.local|99-1804-sshd.local)
      f2b_installed || { die_action "未检测到 fail2ban-client，无法受控恢复 ${base}"; return 1; }
      ;;
    99-limit.conf)
      systemd_present && command -v systemctl >/dev/null 2>&1 \
        || { die_action "未检测到运行中的 systemd，无法受控恢复 ${base}"; return 1; }
      _bk_validate_journald_limit "${bak_file}" \
        || { die_action "备份文件 ${base} 静态校验失败（须含 [Journal] 与合法 SystemMaxUse=）"; return 1; }
      expected_lim="$(_ini_val "${bak_file}" "[Journal]" "SystemMaxUse")"
      ;;
    99-swappiness.conf)
      command -v sysctl >/dev/null 2>&1 || { die_action "未检测到 sysctl，无法受控恢复 ${base}"; return 1; }
      _bk_validate_swappiness_conf "${bak_file}" \
        || { die_action "备份文件 ${base} 静态校验失败（须含合法 vm.swappiness=0..100）"; return 1; }
      ;;
    gai.conf)
      _bk_validate_gai_conf "${bak_file}" \
        || { die_action "备份文件 ${base} 静态校验失败（含非法指令）"; return 1; }
      ;;
    hosts)
      _bk_validate_hosts "${bak_file}" \
        || { die_action "备份文件 ${base} 静态校验失败（须非空、无控制字符且含有效 127.0.0.1/::1 回环条目）"; return 1; }
      ;;
    20auto-upgrades|51unattended-upgrades-1804)
      _bk_validate_apt_conf "${bak_file}" \
        || { die_action "备份文件 ${base} 静态校验失败（须为以分号结尾的合法 APT:: / Unattended-Upgrade:: 语句）"; return 1; }
      ;;
    99-bbr.conf)
      command -v sysctl >/dev/null 2>&1 || { die_action "未检测到 sysctl，无法受控恢复 ${base}"; return 1; }
      _bk_validate_bbr_conf "${bak_file}" \
        || { die_action "备份文件 ${base} 静态校验失败（仅允许标准 default_qdisc / tcp_congestion_control 行）"; return 1; }
      ;;
    daemon.json)
      [[ -s "${bak_file}" ]] && _docker_validate_json_file "${bak_file}" \
        || { die_action "备份文件 ${base} 静态校验失败（须为非空合法 JSON 对象）"; return 1; }
      ;;
  esac

  printf '  备份文件：%s\n  目标路径：%s\n' "${bak_file}" "${live_file}"
  ask_yesno "确认将 ${base} 受控恢复至 ${live_file}（自动备份，校验失败自动回滚）？" n \
    || { log "已取消受控恢复 ${base}"; return 0; }

  # 临时快照用于本次失败即时回滚（避免同秒时间戳碰撞或内容相同复用），同时留档到 BK_ROOT
  if [[ -f "${live_file}" ]]; then
    existed=1
    snap_tmp="$(mktemp)" || { die_action "创建回滚临时快照失败"; return 1; }
    if ! cp -a "${live_file}" "${snap_tmp}"; then
      rm -f -- "${snap_tmp}"
      die_action "保存 ${live_file} 回滚快照失败"
      return 1
    fi
    if ! backup_file "${live_file}" >/dev/null; then
      rm -f -- "${snap_tmp}"
      die_action "恢复前归档备份 ${live_file} 失败，已中止"
      return 1
    fi
  fi

  if ! _bk_write_restored "${bak_file}" "${live_file}"; then
    audit_log "bk_restore" "${live_file}" "fail" "write_failed"
    [[ -n "${snap_tmp}" ]] && rm -f -- "${snap_tmp}"
    return 1
  fi

  # ---- 应用与后置复查，失败自动回滚 ----
  case "${canon}" in
    01-hardening.conf)
      if ! sshd -t >/dev/null 2>&1; then
        _bk_rollback_live "${live_file}" "${existed}" "${snap_tmp}"
        [[ -n "${snap_tmp}" ]] && rm -f -- "${snap_tmp}"
        audit_log "bk_restore" "${live_file}" "rollback" "sshd_t_failed"
        die_action "恢复后的 ${live_file} 语法校验（sshd -t）失败，已自动回滚"
        return 1
      fi
      [[ -n "${snap_tmp}" ]] && rm -f -- "${snap_tmp}"
      audit_log "bk_restore" "${live_file}" "ok" "from=${bak_file}"
      log "已受控恢复 ${live_file} 并通过 sshd -t 校验"

      newport="$(awk '/^[Pp]ort[[:space:]]/ {p=$2} END{print p}' "${live_file}" | tr -d '\r')" || true
      if [[ -n "${newport}" ]]; then
        [[ "${newport}" != "${cur_ssh}" ]] && log "备份文件指定端口 ${newport}（原 sshd 生效端口 ${cur_ssh:-未知}）"
        if command -v ufw >/dev/null 2>&1; then
          fw_refresh
          if [[ "$(fw_state)" == "active" ]] && ! fw_has_rule "${newport}/tcp"; then
            warn "ufw 未放行 ${newport}/tcp，现在重启 sshd 会锁死"
            if ask_yesno "先放行 ${newport}/tcp 再继续？" y; then
              fw_ensure_port "${newport}" "端口" || { warn "未重启 sshd"; return 0; }
            else
              warn "已中止，未重启 sshd；该文件将在下次 sshd 重启时生效（届时务必先放行端口）"; return 0
            fi
          elif [[ "$(fw_state)" != "active" ]]; then
            warn "ufw 未启用：若现在重启 sshd，请确保云安全组或其他防火墙已放行 ${newport}/tcp"
          fi
        else
          warn "未安装 ufw：若现在重启 sshd，请确保云安全组或其他防火墙已放行 ${newport}/tcp"
        fi
      fi
      if ask_yesno "现在重启 ssh 让恢复的配置生效？" n; then
        systemctl restart ssh || { die_action "ssh 重启失败；备份在 ${BK_ROOT}/"; return 1; }
        warn "本会话不要断开：立刻新开终端验证登录，通过前别关旧窗口"
      else
        log "未重启，恢复的配置将在下次 sshd 重启时生效"
      fi
      return 0
      ;;
    jail.local|99-1804-sshd.local)
      if fail2ban-client -t >/dev/null 2>&1 && systemctl restart fail2ban >/dev/null 2>&1; then
        for i in $(seq 1 10); do
          if fail2ban-client status sshd >/dev/null 2>&1; then ok=1; break; fi
          sleep 0.5
        done
      fi
      if (( ! ok )); then
        _bk_rollback_live "${live_file}" "${existed}" "${snap_tmp}"
        systemctl restart fail2ban >/dev/null 2>&1 || true
        [[ -n "${snap_tmp}" ]] && rm -f -- "${snap_tmp}"
        audit_log "bk_restore" "${live_file}" "rollback" "fail2ban_check_failed"
        die_action "fail2ban 校验/重启或 sshd jail 复查失败，已自动回滚 ${live_file}"
        return 1
      fi
      ;;
    99-limit.conf)
      if systemctl restart systemd-journald >/dev/null 2>&1 && [[ "$(journald_limit_val)" == "${expected_lim}" ]]; then
        ok=1
      fi
      if (( ! ok )); then
        _bk_rollback_live "${live_file}" "${existed}" "${snap_tmp}"
        systemctl restart systemd-journald >/dev/null 2>&1 || true
        [[ -n "${snap_tmp}" ]] && rm -f -- "${snap_tmp}"
        audit_log "bk_restore" "${live_file}" "rollback" "journald_check_failed"
        die_action "systemd-journald 重启或 SystemMaxUse 复查失败，已自动回滚 ${live_file}"
        return 1
      fi
      ;;
    99-swappiness.conf)
      if sysctl -p "${live_file}" >/dev/null 2>&1; then
        ok=1
      fi
      if (( ! ok )); then
        _bk_rollback_live "${live_file}" "${existed}" "${snap_tmp}"
        (( existed )) && { sysctl -p "${live_file}" >/dev/null 2>&1 || true; }
        [[ -n "${snap_tmp}" ]] && rm -f -- "${snap_tmp}"
        audit_log "bk_restore" "${live_file}" "rollback" "sysctl_failed"
        die_action "sysctl -p ${live_file} 应用失败，已自动回滚 ${live_file}"
        return 1
      fi
      ;;
    gai.conf)
      if [[ -r "${live_file}" ]] && _bk_validate_gai_conf "${live_file}"; then
        ok=1
      fi
      if (( ! ok )); then
        _bk_rollback_live "${live_file}" "${existed}" "${snap_tmp}"
        [[ -n "${snap_tmp}" ]] && rm -f -- "${snap_tmp}"
        audit_log "bk_restore" "${live_file}" "rollback" "gai_check_failed"
        die_action "gai.conf 复查校验失败，已自动回滚 ${live_file}"
        return 1
      fi
      ;;
    hosts)
      if [[ -r "${live_file}" ]] && _bk_validate_hosts "${live_file}"; then
        ok=1
      fi
      if (( ! ok )); then
        _bk_rollback_live "${live_file}" "${existed}" "${snap_tmp}"
        [[ -n "${snap_tmp}" ]] && rm -f -- "${snap_tmp}"
        audit_log "bk_restore" "${live_file}" "rollback" "hosts_check_failed"
        die_action "hosts 复查校验失败，已自动回滚 ${live_file}"
        return 1
      fi
      ;;
    20auto-upgrades|51unattended-upgrades-1804)
      if [[ -r "${live_file}" ]] && _bk_validate_apt_conf "${live_file}"; then
        ok=1
      fi
      if (( ! ok )); then
        _bk_rollback_live "${live_file}" "${existed}" "${snap_tmp}"
        [[ -n "${snap_tmp}" ]] && rm -f -- "${snap_tmp}"
        audit_log "bk_restore" "${live_file}" "rollback" "apt_conf_check_failed"
        die_action "${canon} 复查校验失败，已自动回滚 ${live_file}"
        return 1
      fi
      ;;
    99-bbr.conf)
      if sysctl -p "${live_file}" >/dev/null 2>&1; then
        ok=1
      fi
      if (( ! ok )); then
        _bk_rollback_live "${live_file}" "${existed}" "${snap_tmp}"
        (( existed )) && { sysctl -p "${live_file}" >/dev/null 2>&1 || true; }
        [[ -n "${snap_tmp}" ]] && rm -f -- "${snap_tmp}"
        audit_log "bk_restore" "${live_file}" "rollback" "bbr_sysctl_failed"
        die_action "sysctl -p ${live_file} 应用失败，已自动回滚 ${live_file}"
        return 1
      fi
      ;;
    daemon.json)
      if _docker_validate_json_file "${live_file}"; then
        ok=1
        if command -v systemctl >/dev/null 2>&1 && systemd_present && systemctl is-active --quiet docker 2>/dev/null; then
          docker_running=1
        fi
        if (( docker_running )); then
          if ! systemctl reload docker >/dev/null 2>&1; then
            warn "systemctl reload docker 失败，尝试回退 systemctl restart docker"
            if ! systemctl restart docker >/dev/null 2>&1; then
              ok=0
            fi
          fi
        fi
      fi
      if (( ! ok )); then
        _bk_rollback_live "${live_file}" "${existed}" "${snap_tmp}"
        [[ -n "${snap_tmp}" ]] && rm -f -- "${snap_tmp}"
        audit_log "bk_restore" "${live_file}" "rollback" "docker_daemon_json_failed"
        die_action "daemon.json 校验或 Docker 重载/重启失败，已自动回滚 ${live_file}"
        return 1
      fi
      ;;
  esac

  [[ -n "${snap_tmp}" ]] && rm -f -- "${snap_tmp}"
  audit_log "bk_restore" "${live_file}" "ok" "from=${bak_file}"
  log "已受控恢复 ${live_file} 并通过校验/复查"
  return 0
}

run_backup_browser() {
  local -a dirs=() files=()
  local d f fname fnames dir file i can_restore max_opt
  ui_box_top "备份浏览与受控恢复中心"
  ui_box_end
  mapfile -t dirs < <(bk_list_dirs)
  (( ${#dirs[@]} > 0 )) || { log "暂无有效备份快照（目录 ${BK_ROOT} 不存在或无 YYYYmmdd-HHMMSS 备份）"; return 0; }

  while :; do
    ui_box_top "可用备份快照（新 -> 旧）"
    ui_box_line "${C_D}目录：${BK_ROOT}${C_0}"
    i=1
    for d in "${dirs[@]}"; do
      fnames=""
      while IFS= read -r fname; do [[ -n "${fname}" ]] && fnames+="${fnames:+, }$(basename "${fname}")"; done < <(bk_list_files "${d}")
      ui_box_item "${i}" "$(basename "${d}")  [${fnames:-空目录}]"
      i=$((i + 1))
    done
    ui_box_quit "返回"
    ui_box_end
    ask_menu "选择备份时间戳" "${#dirs[@]}" "返回"
    [[ "${UI_REPLY}" == "0" ]] && return 0
    dir="${dirs[$((UI_REPLY - 1))]}"

    while :; do
      mapfile -t files < <(bk_list_files "${dir}")
      (( ${#files[@]} > 0 )) || { warn "该备份目录为空：$(basename "${dir}")"; break; }
      ui_box_top "备份目录：$(basename "${dir}")"
      i=1
      for f in "${files[@]}"; do ui_box_item "${i}" "$(basename "${f}") -> $(bk_target_path "${f}" || printf '需人工确认目标路径')"; i=$((i + 1)); done
      ui_box_quit "返回快照列表"
      ui_box_end
      ask_menu "选择文件" "${#files[@]}" "返回快照列表"
      [[ "${UI_REPLY}" == "0" ]] && break
      file="${files[$((UI_REPLY - 1))]}"

      while :; do
        can_restore=0
        bk_is_restorable "${file}" && can_restore=1
        ui_box_top "已选文件：$(basename "${file}")"
        ui_box_line "${C_D}${file}${C_0}"
        ui_box_item 1 "与当前系统配置对比（diff -u + 人工恢复命令）"
        ui_box_item 2 "查看备份文件完整内容（+ 人工恢复命令）"
        if (( can_restore )); then
          ui_box_item 3 "受控恢复此配置（自动备份 + 校验失败自动回滚）"
          max_opt=3
        else
          max_opt=2
        fi
        ui_box_quit "返回文件列表"
        ui_box_end
        ask_menu "选择操作" "${max_opt}" "返回文件列表"
        case "${UI_REPLY}" in
          0) break ;;
          1) bk_inspect_file "${file}" "diff" ;;
          2) bk_inspect_file "${file}" "full" ;;
          3) bk_restore_file "${file}" || true ;;
        esac
      done
    done
  done
}

verify_menu() {
  local r_state sshp fw_s st_ssh st_bk
  local -a bk_dirs=()
  while :; do
    fw_refresh; fw_s="$(fw_state)"; sshp="$(sshd_port)"
    mapfile -t bk_dirs < <(bk_list_dirs)
    if [[ -f "${REPORT}" ]]; then r_state="$(ui_badge ok "已存在（$(date -r "${REPORT}" '+%Y-%m-%d %H:%M:%S' 2>/dev/null || printf '时间未知')）")"
    else r_state="$(ui_badge none "尚未生成")"; fi
    [[ -n "${sshp}" ]] && st_ssh="$(ui_badge ok "${sshp}")" || st_ssh="$(ui_badge err "未知")"
    (( ${#bk_dirs[@]} > 0 )) && st_bk="$(ui_badge ok "${#bk_dirs[@]} 份")" || st_bk="$(ui_badge none "0 份")"

    scr_clear
    ui_box_top "终检与报告 / 排障"
    ui_box_sec "当前状态"
    ui_box_kv "报告路径" "${REPORT}"
    ui_box_kv "报告状态" "${r_state}"
    ui_box_kv "SSH 端口" "${st_ssh}"
    ui_box_kv "UFW"      "$(ui_badge_fw "${fw_s}")"
    ui_box_kv "备份快照" "${st_bk}"
    ui_box_sec "操作"
    ui_box_item 1 "运行终检并生成报告（只读检查）"
    ui_box_item 2 "查看当前报告"
    ui_box_item 3 "本机硬件、流量与监听端口概览（只读）"
    ui_box_item 4 "服务异常与登录审计排障（只读）"
    ui_box_item 5 "按服务名查看近期日志（journalctl，只读）"
    ui_box_item 6 "磁盘大目录定位（ncdu / du，只读）"
    ui_box_item 7 "定时任务总览（timers / cron，只读）"
    ui_box_item 8 "进程资源 Top 与 OOM 排查（只读）"
    ui_box_item 9 "备份浏览与受控恢复中心"
    ui_box_quit
    ui_box_end
    ask_menu "选择操作" 9
    case "${UI_REPLY}" in
      0) return 0 ;;
      1) act verify_do_run_and_remediate || true ;;
      2) act _verify_show_report || true ;;
      3) act run_sysinfo || true ;;
      4) act run_service_audit || true ;;
      5) act run_unit_journal || true ;;
      6) act run_disk_scan || true ;;
      7) act run_cron_audit || true ;;
      8) act run_proc_oom || true ;;
      9) act run_backup_browser || true ;;
    esac
    page_wait "按回车返回终检菜单…"
  done
}
apt_backup_sources() {
  local f count=0
  while IFS= read -r f; do
    [[ -n "${f}" && -f "${f}" ]] || continue
    if backup_file "${f}" >/dev/null; then
      audit_log "apt_source_backup" "${f}" "ok"
      count=$((count + 1))
    else
      audit_log "apt_source_backup" "${f}" "fail"
      warn "备份 APT 源失败：${f}"
    fi
  done < <(apt_source_files)
  (( count > 0 )) && log "已自动备份 ${count} 个 APT 源配置文件至 ${BK_ROOT}/"
  return 0
}

_verify_show_report() {
  [[ -f "${REPORT}" ]] || { warn "报告尚未生成"; return 0; }
  ui_pager < "${REPORT}"
}

mirror_info_menu() {
  local line src_list="" conn_st
  src_list="$(apt_active_sources_summary)"
  conn_st="$(apt_sources_connectivity_summary)"
  scr_clear
  ui_box_top "系统换源（LinuxMirrors 第三方脚本）"
  ui_box_sec "当前软件源与连通性"
  if [[ -n "${src_list}" ]]; then
    while IFS= read -r line; do
      [[ -n "${line}" ]] && ui_box_line "${line}"
    done <<< "${src_list}"
  else
    ui_box_line "${C_D}未检测到生效的软件源条目${C_0}"
  fi
  ui_box_kv "连通状态" "${conn_st}"
  ui_box_sec "来源与免责声明"
  while IFS= read -r line; do
    ui_box_line "${line#  }"
  done < <(mirror_instructions)
  ui_box_end
  if ask_yesno "已阅读以上免责声明并自愿承担风险，是否立即执行换源命令？" n; then
    mirror_execute_linuxmirrors || true
  else
    log "未自动执行；如需手动运行可复制上方命令"
  fi
  page_wait "按回车返回主菜单…"
}

timezone_do_set() {
  local current tz backup_dir i label bak_path
  local -a zones=("Asia/Shanghai" "UTC" "Asia/Tokyo" "Asia/Singapore" "Europe/London" "America/New_York")
  current="$(cur_tz)"
  ui_box_top "修改时区"
  ui_box_kv "当前时区" "${current}"
  ui_box_sec "常用时区"
  for i in "${!zones[@]}"; do
    label="${zones[i]}"; (( i == 0 )) && label+="（推荐）"
    ui_box_item "$((i + 1))" "${label}"
  done
  ui_box_item 7 "自定义时区（输入 IANA 名称，如 America/Los_Angeles）"
  ui_box_quit "取消"
  ui_box_end
  ask_menu "选择时区" 7 "取消"
  [[ "${UI_REPLY}" == "0" ]] && { log "已取消时区修改"; return 0; }
  if [[ "${UI_REPLY}" == "7" ]]; then
    tz="$(ask_input_opt "输入 IANA 时区名称（如 America/Los_Angeles）" v_timezone_opt "取消")" \
      || { die_action "输入中断"; return 1; }
    [[ -n "${tz}" ]] || { log "已取消时区修改"; return 0; }
  else
    tz="${zones[$((UI_REPLY - 1))]}"
  fi
  timezone_valid "${tz}" || { die_action "系统不支持所选时区：${tz}"; return 1; }
  [[ "${tz}" != "${current}" ]] || { log "时区已是 ${tz}，未修改"; return 0; }
  ask_yesno "确认将时区从 ${current} 改为 ${tz}？" n || { log "已取消时区修改"; return 0; }
  bak_path="${LOCALTIME_FILE:-/etc/localtime}"
  backup_dir="$(backup_file "${bak_path}")" || { die_action "备份 ${bak_path} 失败，未修改时区"; return 1; }
  [[ -n "${backup_dir}" && ( -e "${backup_dir}/localtime" || -L "${backup_dir}/localtime" ) ]] \
    || { die_action "未能确认 ${bak_path} 备份，未修改时区"; return 1; }
  timedatectl set-timezone "${tz}" || { audit_log "timezone_set" "${tz}" "fail"; die_action "timedatectl 设置时区失败；原时区为 ${current}，备份位于 ${backup_dir}"; return 1; }
  local prev_tz="${current}"
  current="$(cur_tz)"
  [[ "${current}" == "${tz}" ]] || { audit_log "timezone_set" "${tz}" "fail" "postcheck=${current}"; die_action "时区设置后复查为 ${current}，预期 ${tz}；备份位于 ${backup_dir}"; return 1; }
  audit_log "timezone_set" "${tz}" "ok" "prev=${prev_tz}"
  log "时区已设置为 ${tz}（复查通过）；原值备份位于 ${backup_dir}"
}

hostname_sync_hosts() {
  local new_h="$1" short_h="${1%%.*}" entry
  [[ "${short_h}" != "${new_h}" ]] && entry="127.0.1.1 ${new_h} ${short_h}" || entry="127.0.1.1 ${new_h}"
  {
    if [[ -f "${HOSTS_FILE}" ]]; then
      awk -v entry="${entry}" '
        { sub(/\r$/,""); if (!r && $0 ~ /^[[:space:]]*127\.0\.1\.1([[:space:]]|$)/) { print entry; r=1; next }; print }
        END { if (!r) print entry }
      ' "${HOSTS_FILE}"
    else
      printf '127.0.0.1 localhost\n%s\n' "${entry}"
    fi
  } | atomic_write_file "${HOSTS_FILE}" 644 || return 1
  log "已同步 ${HOSTS_FILE}（${entry}）"
}

hostname_do_set() {
  local cur new_h after
  cur="$(sys_hostname)"
  printf '当前主机名：%s\n' "${cur}"
  new_h="$(ask_input_opt "输入新主机名（RFC 1123，如 vps-01 或 node.example.com）" v_hostname_opt "取消")" \
    || { die_action "输入中断"; return 1; }
  [[ -n "${new_h}" ]] || { log "已取消主机名修改"; return 0; }
  if [[ "${new_h}" == "${cur}" ]]; then
    hosts_has_hostname "${cur}" && { log "主机名已是 ${new_h}，未修改"; return 0; }
    if ask_yesno "主机名已是 ${cur}，但 ${HOSTS_FILE} 缺少映射；现在同步写入 ${HOSTS_FILE}？" y; then
      hostname_sync_hosts "${cur}" || return 1
    else
      log "未修改主机名与 ${HOSTS_FILE}"
    fi
    return 0
  fi
  if cloud_init_overwrites_hostname; then
    warn "检测到 cloud-init 未开启 preserve_hostname: true，重启后主机名可能被云平台重置"
    warn "持久化建议：mkdir -p ${CLOUD_CFG_DIR}/cloud.cfg.d && printf 'preserve_hostname: true\n' > ${CLOUD_CFG_DIR}/cloud.cfg.d/99-preserve-hostname.cfg"
  fi
  ask_yesno "确认将主机名从 ${cur} 改为 ${new_h}（并同步更新 ${HOSTS_FILE}）？" n || { log "已取消主机名修改"; return 0; }

  if command -v hostnamectl >/dev/null 2>&1 && systemd_present; then
    hostnamectl set-hostname "${new_h}" || { audit_log "hostname_set" "${new_h}" "fail"; die_action "hostnamectl set-hostname ${new_h} 失败"; return 1; }
  else
    warn "未检测到运行中的 systemd 或 hostnamectl，使用降级方式更新 ${HOSTNAME_FILE}"
    printf '%s\n' "${new_h}" | atomic_write_file "${HOSTNAME_FILE}" 644 || { audit_log "hostname_set" "${new_h}" "fail" "write_hostname_failed"; return 1; }
    command -v hostname >/dev/null 2>&1 && { hostname "${new_h}" 2>/dev/null || warn "当前环境无法直接调用 hostname 更新运行态（重启后生效）"; }
  fi

  hostname_sync_hosts "${new_h}" || { audit_log "hostname_set" "${new_h}" "fail" "sync_hosts_failed"; return 1; }
  audit_log "hostname_set" "${new_h}" "ok" "prev=${cur}"
  after="$(sys_hostname)"
  [[ "${after}" == "${new_h}" ]] && log "主机名已设置为 ${new_h}（复查通过）" \
    || warn "主机名配置已写入并同步 ${HOSTS_FILE}，但当前探测返回 ${after}（预期 ${new_h}；容器环境或当前会话可能需重连生效）"
  if cloud_init_overwrites_hostname; then
    warn "再次提醒：cloud-init 未开启 preserve_hostname: true，请执行上方命令避免重启后主机名被重置"
  fi
}

ntp_do_repair() {
  local svc="" st_out="" tries=0 rc=0
  if ntp_active; then
    if ntp_synced; then
      log "NTP 时间同步已是 active 且时钟已同步（已满足，未修改）"
    else
      warn "NTP 服务已运行但时钟尚未完成同步"
      st_out="$(LC_ALL=C timedatectl status 2>/dev/null || true)"
      [[ -n "${st_out}" ]] && _print_indented_block "${st_out//$'\r'/}"
      warn "排查建议：核查 UDP 123 出站与上游 NTP 服务器，或容器环境（LXC/OpenVZ）宿主机时钟状态；可等待数秒后重查 timedatectl status"
    fi
    return 0
  fi
  if ! command -v timedatectl >/dev/null 2>&1 || ! command -v systemctl >/dev/null 2>&1 || ! systemd_present; then
    warn "未检测到运行中的 systemd 或 timedatectl，无法通过 systemd 启用 NTP（容器环境通常共享宿主机时钟）"; return 0
  fi

  svc="$(ntp_detect_service)"
  if [[ -n "${svc}" ]]; then
    log "检测到现有时间同步服务：${svc}"
    ask_yesno "确认启用 ${svc} 并开启 NTP 时间同步？" y || { log "已取消 NTP 修复"; return 0; }
    systemctl enable --now "${svc}" || warn "systemctl enable --now ${svc} 返回异常，继续尝试 timedatectl set-ntp true"
    timedatectl set-ntp true 2>/dev/null || rc=$?
    (( rc != 0 )) && [[ "${svc}" == "systemd-timesyncd" ]] && { die_action "启用 NTP 时间同步失败（timedatectl set-ntp true 失败）"; return 1; }
  else
    warn "未检测到已安装的 chrony 或 systemd-timesyncd 服务"
    ask_yesno "是否安装 systemd-timesyncd 并开启 NTP 时间同步？" n || { log "已取消安装，未修改 NTP 配置"; return 0; }
    apt_install_pkgs systemd-timesyncd || { die_action "安装 systemd-timesyncd 失败"; return 1; }
    svc="systemd-timesyncd"
    systemctl enable --now systemd-timesyncd || true
    timedatectl set-ntp true || { die_action "启用 NTP 时间同步失败（timedatectl set-ntp true 失败）"; return 1; }
  fi

  while (( tries < 2 )); do
    if ntp_active; then
      if ntp_synced; then
        log "NTP 时间同步已启用（active，时钟已同步，服务：${svc}）"
      else
        log "NTP 服务已激活（active，服务：${svc}）；时钟同步中"
        warn "若持续未同步，请核查 UDP 123 出站或容器时钟（timedatectl status）"
      fi
      return 0
    fi
    (( tries == 0 )) && sleep 1
    tries=$((tries + 1))
  done

  warn "已尝试启用 NTP（${svc}），但 timedatectl 仍显示 NTP 未 active"
  st_out="$(LC_ALL=C timedatectl status 2>/dev/null || true)"
  [[ -n "${st_out}" ]] && _print_indented_block "${st_out//$'\r'/}"
  warn "可能原因：容器环境（LXC/OpenVZ）禁止修改系统时钟、UDP 123 出站被拦截，或服务尚未同步完成。"
  warn "排查建议：systemctl status ${svc} && timedatectl timesync-status"
  return 1
}

timezone_menu() {
  local current hostn now_str st_host st_tz st_ntp
  while :; do
    hostn="$(sys_hostname)"; current="$(cur_tz)"; now_str="$(sys_clock_now)"
    if [[ "${hostn}" == "不可用" || -z "${hostn}" ]]; then st_host="$(ui_badge warn "${hostn:-不可用}")"
    elif hosts_has_hostname "${hostn}"; then st_host="$(ui_badge ok "${hostn}")"
    else st_host="$(ui_badge warn "${hostn}（hosts 未映射）")"; fi
    [[ "${current}" == "未知" || -z "${current}" ]] && st_tz="$(ui_badge warn "${current:-未知}")" || st_tz="$(ui_badge ok "${current}")"
    if ntp_active && ntp_synced; then
      st_ntp="$(ui_badge ok "active（时钟已同步）")"
    elif ntp_active; then
      st_ntp="$(ui_badge warn "active（时钟尚未同步）")"
    else
      st_ntp="$(ui_badge warn "未 active")"
    fi

    scr_clear
    ui_box_top "主机名、时区与时间同步"
    ui_box_sec "当前状态"
    ui_box_kv "主机名"   "${st_host}"
    ui_box_kv "当前时区" "${st_tz}"
    ui_box_kv "当前时间" "${now_str}"
    ui_box_kv "NTP"      "${st_ntp}"
    ui_box_sec "操作"
    ui_box_item 1 "修改时区（常用预设或自定义 IANA 名称）"
    ui_box_item 2 "修改主机名（同步更新 hosts 映射）"
    ui_box_item 3 "启用 / 修复 NTP 时间同步"
    ui_box_quit
    ui_box_end
    ask_menu "选择操作" 3
    case "${UI_REPLY}" in
      0) return 0 ;;
      1) act timezone_do_set || true ;;
      2) act hostname_do_set || true ;;
      3) act ntp_do_repair || true ;;
    esac
    page_wait "按回车返回主机名与时间菜单…"
  done
}

# ============ 标准初始化（主菜单 0） ============
step_banner() { ui_step_bar "$1" 9 "$2"; }

flow_abort() {   # 中止剩余步骤（不跳过闸门、不做后续写入）
  warn "标准初始化已中止：$*"
  warn "已完成的步骤保留在系统里；重新进入主菜单 0 会按当前系统状态续接。"
  return 1
}

standard_init_preview() {   # 纯只读：零写盘、零外网，展示第 1-9 步当前状态与「达标 / 待变更 / 可选 / 待执行」徽章
  local eff os_p sshp miss j_lim b2_note b2_st tz h_name ntp_s h_ok=0 h_txt b3_st
  local adm_disp keys b4_st fw_s fw_txt pwd_a root_a kbd_k kbd_a auth_note b5_st
  local j_port b6_st b7_st cc b8_st b9_st
  eff="$(ssh_eff)"
  auto_detect_admin "${eff}"
  os_p="$(sys_os_pretty)"
  sshp="$(sshd_port "${eff}")"
  # shellcheck disable=SC2086
  miss="$(missing_pkgs ${BASE})"
  j_lim="$(journald_limit_val)"
  if [[ -z "${miss}" ]] && ua_enabled && [[ -n "${j_lim}" ]]; then
    b2_st="$(ui_badge ok "达标")"
  elif [[ -z "${miss}" ]] && ua_enabled; then
    b2_st="$(ui_badge ok "达标")（journald 未限制，可选）"
  else
    b2_note=""
    [[ -n "${miss}" ]] && b2_note+="缺必要包"
    ua_enabled || b2_note+="${b2_note:+、}自动更新未启"
    [[ -n "${j_lim}" ]] && b2_note+="${b2_note:+、}journald ${j_lim}"
    b2_st="$(ui_badge warn "待变更")（${b2_note}）"
  fi

  tz="$(cur_tz)"
  h_name="$(sys_hostname)"
  if [[ -n "${h_name}" && "${h_name}" != "不可用" ]] && hosts_has_hostname "${h_name}"; then h_ok=1; fi
  if ntp_active && ntp_synced; then
    ntp_s="已同步"
  elif ntp_active; then
    ntp_s="同步中"
  else
    ntp_s="未激活"
  fi
  h_txt="hosts 未映射"
  (( h_ok )) && h_txt="hosts 已映射"
  if [[ "${tz}" != "未知" && -n "${tz}" ]] && ntp_active && (( h_ok )); then
    b3_st="$(ui_badge ok "达标")（${tz}，NTP ${ntp_s}，${h_name}）"
  else
    b3_st="$(ui_badge warn "待变更")（${tz:-未知}，NTP ${ntp_s}，${h_txt}）"
  fi

  if [[ -n "${ADMIN_USER}" ]] && user_exists "${ADMIN_USER}"; then
    adm_disp="${ADMIN_USER}"
    keys="$(user_ak_count "${ADMIN_USER}")"
    if (( keys > 0 )); then b4_st="$(ui_badge ok "达标")（${adm_disp}，公钥 ${keys} 把）"
    else b4_st="$(ui_badge warn "待变更")（${adm_disp}，公钥 0 把）"; fi
  else
    b4_st="$(ui_badge warn "待变更")（待选管理员或配置公钥）"
  fi

  fw_refresh
  fw_s="$(fw_state)"
  pwd_a="$(eff_val "${eff}" passwordauthentication)"
  root_a="$(eff_val "${eff}" permitrootlogin)"
  kbd_k="$(sshd_kbd_key "${eff}")"
  kbd_a="$(eff_val "${eff}" "${kbd_k}")"
  if [[ "${fw_s}" == "active" && -n "${sshp}" && "${pwd_a}" == "no" && "${root_a}" == "no" && "${kbd_a}" == "no" ]] && fw_has_rule "${sshp}/tcp"; then
    b5_st="$(ui_badge ok "达标")（UFW 已启用，SSH ${sshp} 已加固）"
  else
    fw_txt="UFW ${fw_s}"
    [[ "${fw_s}" == "active" ]] && fw_txt="UFW 已启用"
    [[ "${fw_s}" == "inactive" ]] && fw_txt="UFW 未启用"
    auth_note=""
    if [[ "${pwd_a}" != "no" && "${root_a}" != "no" ]]; then
      auth_note="密码与 root 未禁"
    elif [[ "${pwd_a}" != "no" ]]; then
      auth_note="密码未禁"
    elif [[ "${root_a}" != "no" ]]; then
      auth_note="root 未禁"
    elif [[ "${kbd_a}" != "no" ]]; then
      auth_note="键盘交互未禁"
    else
      auth_note="策略已加固"
    fi
    b5_st="$(ui_badge warn "待变更")（${fw_txt}，SSH ${sshp:-未知}，${auth_note}）"
  fi

  if f2b_installed && systemctl is-active --quiet fail2ban 2>/dev/null && fail2ban-client status sshd >/dev/null 2>&1; then
    j_port="$(jail_val port)"
    j_port="${j_port//[[:space:]]/}"
    if [[ -n "${sshp}" && "${j_port:-22}" == "${sshp}" ]]; then
      b6_st="$(ui_badge ok "达标")（运行中，端口 ${sshp} 一致）"
    else
      b6_st="$(ui_badge warn "待变更")（端口不一致：jail ${j_port:-默认 22}，sshd ${sshp:-未知}）"
    fi
  else
    b6_st="$(ui_badge warn "待变更")（未安装或 sshd jail 未运行）"
  fi

  if swap_active; then
    b7_st="$(ui_badge ok "达标")（$(swap_summary)）"
  else
    b7_st="$(ui_badge none "可选")（当前未启用）"
  fi

  cc="$(bbr_cc)"
  if [[ "${cc}" == "bbr" ]]; then
    b8_st="$(ui_badge ok "达标")（bbr）"
  elif bbr_kernel_supported; then
    b8_st="$(ui_badge none "可选")（当前 ${cc:-未知}，内核支持）"
  else
    b8_st="$(ui_badge none "可选")（当前 ${cc:-未知}，内核不支持）"
  fi

  b9_st="$(ui_badge none "待执行")（Docker 可选，含终检）"

  ui_box_top "标准初始化前置预览（只读，零写入）" "按原生状态跳过已达标项；安全检查失败即中止剩余步骤。"
  ui_box_kv "1 环境确认"     "$(ui_badge none "待确认")（${os_p}，SSH ${sshp:-未知}）" 16
  ui_box_kv "2 更新与工具"   "${b2_st}" 16
  ui_box_kv "3 时区与主机名" "${b3_st}" 16
  ui_box_kv "4 用户与密钥"   "${b4_st}" 16
  ui_box_kv "5 UFW 与 SSH"   "${b5_st}" 16
  ui_box_kv "6 fail2ban"     "${b6_st}" 16
  ui_box_kv "7 Swap"         "${b7_st}" 16
  ui_box_kv "8 原生 BBR"     "${b8_st}" 16
  ui_box_kv "9 复核与终检"   "${b9_st}" 16
  ui_box_end
}

do_standard_init() {
  local cur target tz size_mb cur_host sudo_st cur_eff cur_au created_user=0
  local ak_file="" ak_line="" ak_idx=0 mirror_line=""
  scr_clear
  standard_init_preview

  # ---- 步骤 1：环境概览 + Snapshot 闸门 + 可选换源 ----
  step_banner 1 "环境概览与云平台确认"
  ui_kv "发行版" "$(grep PRETTY_NAME /etc/os-release 2>/dev/null | cut -d'"' -f2 || true)"
  ui_kv "CPU" "$(nproc 2>/dev/null || printf '未知') 核"
  ui_kv "内存" "$(LC_ALL=C free -h 2>/dev/null | awk '/^Mem:/{print $2}' || true)"
  ui_kv "磁盘" "$(df -h / 2>/dev/null | awk 'NR==2{print $2"（已用 "$5"）"}' || true)"
  cur="$(sshd_port)"
  ui_kv "SSH 端口" "${cur:-$(ui_no '未知（sshd -T 失败）')}"
  printf '\n  %s在开始前请确认：%s\n' "${C_Y}" "${C_0}"
  printf '    [1] 已在云平台创建初始 Snapshot（锁死后唯一退路）\n'
  printf '    [2] 已知晓云平台安全组当前放行的 SSH 端口\n'
  printf '    [3] 本地已准备好 SSH 密钥\n\n'
  ask_yesno "以上三项都已确认，开始系统修改？" n || return 1
  printf '\n'
  if ask_yesno "开始系统更新前，是否需要先更换软件源（默认跳过）？" n; then
    printf '\n'
    ui_box_top "可选步骤 · 系统换源"
    while IFS= read -r mirror_line; do
      ui_box_line "${mirror_line#  }"
    done < <(mirror_instructions)
    ui_box_end
    printf '\n'
    if ask_yesno "已阅读以上免责声明并自愿承担风险，是否立即执行换源命令？" n; then
      mirror_execute_linuxmirrors || { flow_abort "换源脚本未成功完成，未继续系统更新"; return 1; }
    else
      scr_pause "未自动执行；如你在另一终端手动换源，完成后按回车（Ctrl-C 中止）…"
      ask_yesno "换源已完成（且第三方脚本未升级软件包），继续系统更新？" n \
        || { flow_abort "未确认换源完成，未继续系统更新"; return 1; }
    fi
  fi
  ui_step_done 1 9 "环境概览与云平台确认"

  # ---- 步骤 2：系统更新与基础工具 ----
  step_banner 2 "系统更新与基础工具"
  ui_substep "刷新 apt 索引与系统升级"
  apt_update_index     || { flow_abort "apt 索引刷新失败，未继续后续步骤"; return 1; }
  apt_full_upgrade     || { flow_abort "系统升级失败，未继续后续步骤"; return 1; }
  ui_substep "必要包与可选工具"
  install_missing_base || { flow_abort "必要包安装失败，未继续后续步骤"; return 1; }
  base_do_extra --skip-if-default-installed || { flow_abort "可选工具安装失败，未继续后续步骤"; return 1; }
  ui_substep "自动安全更新"
  ua_enable            || { flow_abort "自动安全更新启用失败，未继续后续步骤"; return 1; }
  ui_substep "systemd-journald 日志上限"
  base_do_journald_init || warn "journald 日志上限配置未完成（可稍后回主菜单 2 项 6 重试），继续后续步骤"
  ui_substep "重启状态检查"
  maybe_reboot
  ui_step_done 2 9 "系统更新与基础工具"

  # ---- 步骤 3：时区、NTP 与主机名 ----
  step_banner 3 "时区、NTP 与主机名"
  tz="$(cur_tz)"
  ui_kv "当前时区" "${tz}"
  timezone_valid "${tz}" || { flow_abort "当前时区无效或无法读取；请回主菜单 3 设置有效时区后重跑"; return 1; }
  printf '\n'
  if ! ask_yesno "保持当前时区 ${tz}？" y; then
    timezone_do_set || { flow_abort "时区修改未成功，未继续"; return 1; }
    tz="$(cur_tz)"
    ui_kv "当前时区" "${tz}"
    timezone_valid "${tz}" || { flow_abort "当前时区无效或无法读取；请回主菜单 3 设置有效时区后重跑"; return 1; }
  fi
  if ntp_active; then
    if ntp_synced; then
      ui_ok "NTP：active（时钟已同步）"
    else
      printf '  %s\n' "$(ui_badge warn "NTP：active（时钟同步中，可稍后用 timedatectl status 复查）")"
    fi
  else
    printf '  %s\n' "$(ui_badge warn "NTP：未激活")"
    printf '\n'
    if ask_yesno "检测到 NTP 未激活，是否直接调用内置流程启用 / 修复 NTP？" y; then
      ntp_do_repair || true
      if ntp_active; then
        ui_ok "有效时区与 NTP 已达标"
      else
        warn "NTP 仍未激活；请在另一终端排查（systemctl status chrony / systemd-timesyncd && timedatectl）后重试。"
        scr_pause "完成后按回车重新检测（Ctrl-C 中止）…"
        ntp_active || { flow_abort "NTP 仍未 active，未继续后续步骤"; return 1; }
        ui_ok "有效时区与 NTP 已达标"
      fi
    else
      warn "已跳过自动修复。可在另一个终端处理并检查 timedatectl，或稍后回主菜单 3（项 3）启用修复。"
      scr_pause "完成后按回车重新检测（Ctrl-C 中止）…"
      ntp_active || { flow_abort "NTP 仍未 active，未继续后续步骤"; return 1; }
      ui_ok "有效时区与 NTP 已达标"
    fi
  fi
  cur_host="$(sys_hostname)"
  if [[ -n "${cur_host}" && "${cur_host}" != "不可用" ]]; then
    printf '\n'
    if ! ask_yesno "保持当前主机名 ${cur_host}？" y; then
      hostname_do_set || true
      cur_host="$(sys_hostname)"
    fi
  fi
  if [[ -z "${cur_host}" || "${cur_host}" == "不可用" ]]; then
    warn "无法读取当前主机名，跳过 ${HOSTS_FILE} 映射检查"
  elif hosts_has_hostname "${cur_host}"; then
    ui_ok "主机名与 hosts 映射：${cur_host}（已满足）"
  elif ! v_hostname "${cur_host}" >/dev/null 2>&1; then
    warn "当前主机名 ${cur_host} 不符合 RFC 1123，请稍后在主菜单 3 重设主机名以同步 ${HOSTS_FILE}"
  else
    warn "当前主机名 ${cur_host} 未在 ${HOSTS_FILE} 中映射（后续 sudo 可能提示 unable to resolve host）"
    if ask_yesno "现在将 ${cur_host} 同步写入 ${HOSTS_FILE}（127.0.1.1）？" y; then
      hostname_sync_hosts "${cur_host}" || warn "同步 ${HOSTS_FILE} 失败（可稍后在菜单 3 手动处理）"
    else
      warn "已跳过 ${HOSTS_FILE} 同步（可稍后在菜单 3 修改主机名并同步 hosts）"
    fi
  fi
  ui_step_done 3 9 "时区、NTP 与主机名"

  # ---- 步骤 4：管理员账号、密码、sudo、公钥 ----
  step_banner 4 "管理员账号与密钥"
  resolve_admin_user --allow-new || { flow_abort "未指定管理员账号，未继续"; return 1; }
  if user_exists "${ADMIN_USER}"; then
    ui_ok "用户 ${ADMIN_USER} 已存在"
  else
    ui_info "创建用户 ${ADMIN_USER}"
    add_nonroot_user "${ADMIN_USER}" || { flow_abort "创建用户 ${ADMIN_USER} 失败（见上方 adduser 输出），未继续"; return 1; }
    user_exists "${ADMIN_USER}"      || { flow_abort "adduser 返回成功但 ${ADMIN_USER} 仍不存在，未继续"; return 1; }
    created_user=1
  fi
  usermod -aG sudo "${ADMIN_USER}" || { flow_abort "把 ${ADMIN_USER} 加入 sudo 组失败，未继续"; return 1; }
  if (( created_user )); then
    user_do_initial_password "${ADMIN_USER}" || { flow_abort "用户 ${ADMIN_USER} 已创建，但随机密码设置失败；可回主菜单 4 项 2 重试后重跑"; return 1; }
  fi
  if [[ "$(pw_state "${ADMIN_USER}")" == "P" ]]; then
    (( created_user )) || ui_ok "登录密码已设置（已满足）"
  else
    warn "用户 ${ADMIN_USER} 尚无可用密码"
    if ask_yesno "现在设置登录密码？" y; then
      user_do_password || { flow_abort "登录密码未设置成功，未继续"; return 1; }
    else
      warn "跳过密码：仅密钥登录仍可用，但 sudo 需要密码或免密"
    fi
  fi
  sudo_st="$(sudo_state "${ADMIN_USER}")"
  if [[ "${sudo_st}" == "yes" ]]; then
    ui_ok "sudo 免密：已开启（已满足）"
  else
    ui_info "sudo 免密当前有效状态：${sudo_st}"
    if ask_yesno "开启 sudo 免密（NOPASSWD）？" n; then
      user_do_sudo --enable || { flow_abort "sudo 免密配置未成功，未继续"; return 1; }
    fi
  fi
  if [[ "$(ak_count)" -eq 0 ]]; then
    warn "authorized_keys 中没有公钥——禁用密码后你将无法登录"
    ask_yesno "现在追加公钥？" y || { flow_abort "没有公钥，继续会锁死登录"; return 1; }
    user_do_key_add               || { flow_abort "写入公钥失败，未继续"; return 1; }
    (( $(ak_count) > 0 ))         || { flow_abort "仍未写入公钥，继续会锁死登录"; return 1; }
  else
    ui_ok "authorized_keys 已有 $(ak_count) 把公钥（已满足）"
    ak_file="$(ak_path)"
    if [[ -n "${ak_file}" && -f "${ak_file}" ]]; then
      printf '  当前已配置的公钥（%s）：\n' "${ADMIN_USER}"
      ak_idx=0
      while IFS= read -r ak_line || [[ -n "${ak_line}" ]]; do
        ak_line="${ak_line%$'\r'}"
        [[ -n "${ak_line}" ]] || continue
        ak_idx=$((ak_idx + 1))
        printf '    [%d] %s\n' "${ak_idx}" "$(_ak_format_line "${ak_line}")"
      done < "${ak_file}"
    fi
  fi
  cur_eff="$(ssh_eff)"
  if ssh_root_only_allowusers; then
    flow_abort "sshd 有效 AllowUsers 仅允许 root；当前策略阻止 ${ADMIN_USER} 登录，未进行 SSH 加固" || true
    printf '  请先确保非 root 用户 %s 在现有 AllowUsers 规则中获准登录，保留当前 root 会话，验证该用户的密钥登录后再重跑。\n' "${ADMIN_USER}"
    return 1
  fi
  if [[ -n "${cur_eff}" ]] && ssh_allowusers_has_directive "${cur_eff}" && ! user_in_allowusers "${ADMIN_USER}" "${cur_eff}"; then
    cur_au="$(sshd_allowusers_raw "${cur_eff}")"
    flow_abort "sshd 有效 AllowUsers（${cur_au}）未包含 ${ADMIN_USER}；该用户无法通过第 4 步 SSH 密钥登录验证" || true
    printf '  请重跑并在第 4 步选择白名单内已有用户，或先在现有 AllowUsers 中放行 %s 并验证登录后再继续。\n' "${ADMIN_USER}"
    return 1
  fi
  cur="$(sshd_port)"
  [[ -n "${cur}" ]] || { flow_abort "无法读取当前 SSH 端口，未继续管理员登录验证"; return 1; }
  detect_connect_host
  while :; do
    ui_gate_top "验证管理员密钥登录与 sudo"
    ui_gate_line "风险后果：未验证即进入第 5 步禁密码/限 AllowUsers 可能导致锁死。"
    ui_gate_line "必做动作：保持当前 root 会话开启，在新终端执行："
    ui_gate_line "  $(ui_cmd "ssh -o PreferredAuthentications=publickey -o PasswordAuthentication=no -p ${cur} ${ADMIN_USER}@${CONNECT_HOST_DISPLAY}")"
    [[ -n "${CONNECT_HOST_NOTE}" ]] && ui_gate_line "${CONNECT_HOST_NOTE}"
    ui_gate_line "  登录成功后执行 sudo -v，返回 0 才通过（若未开启免密，需输入该用户的系统登录密码）。"
    ui_gate_end
    printf '\n'
    if ask_yesno "已用上述命令通过密钥登录，并以 sudo -v 验证 sudo？" n; then
      if (( $(ak_count) > 0 )); then
        break
      fi
      warn "当前 authorized_keys 中无公钥，无法通过密钥登录验证闸门；请先追加公钥"
      continue
    fi
    while :; do
      ui_box_top "密钥登录验证未通过 · 原地修复"
      ui_box_item 1 "追加公钥"
      ui_box_item 2 "删除公钥（按行）"
      ui_box_item 3 "查看 authorized_keys"
      ui_box_item 4 "重新测试并回到闸门确认"
      ui_box_quit "中止标准初始化"
      ui_box_end
      ask_menu "选择修复操作" 4 "中止标准初始化"
      case "${UI_REPLY}" in
        0)
          warn "若为 sudo 密码/免密或云安全组问题，可去主菜单 4 调整或排查后重跑标准初始化。"
          flow_abort "未确认密钥登录与 sudo 均可用，未继续 UFW/SSH 加固"
          return 1
          ;;
        1) user_do_key_add || true ;;
        2) user_do_key_del || true ;;
        3) user_do_show_keys || true ;;
        4)
          if (( $(ak_count) == 0 )); then
            warn "当前 authorized_keys 中无公钥，请先选 1 追加公钥后再回到闸门确认"
            continue
          fi
          break
          ;;
      esac
    done
  done
  ui_step_done 4 9 "管理员账号与密钥"

  # ---- 步骤 5：UFW 先于 sshd ----
  step_banner 5 "UFW 与 SSH 加固"
  cur="$(sshd_port)"
  [[ -n "${cur}" ]] || { flow_abort "读不到 sshd 当前端口（sshd -T 失败）"; return 1; }
  if [[ "${cur}" == "22" || "${cur}" == "2222" ]]; then
    ui_info "sshd 当前端口 ${cur}（常用端口），建议改用自定义端口"
    target="$(ask_input_def "目标 SSH 端口 1024-65535，避开 22/2222" v_ssh_port "$(rand_port)")" \
      || { flow_abort "输入中断，未取得目标 SSH 端口"; return 1; }
  else
    target="${cur}"; ui_ok "sshd 已在自定义端口 ${cur}：沿用该端口"
  fi
  fw_prepare_for_ssh "${cur}" "${target}" || return 1
  ssh_harden "${target}" --key-verified || { flow_abort "SSH 加固未通过闸门，未继续 fail2ban"; return 1; }
  ui_step_done 5 9 "UFW 与 SSH 加固"

  # ---- 步骤 6：fail2ban ----
  step_banner 6 "fail2ban"
  if f2b_installed && fail2ban-client status sshd >/dev/null 2>&1 && [[ "$(jail_val port)" == "$(sshd_port)" ]]; then
    ui_ok "fail2ban sshd jail 已就绪且端口一致（已满足）"
  else
    f2b_apply --quick || { flow_abort "fail2ban 未就绪或 jail 端口不一致，未继续后续步骤"; return 1; }
  fi
  ui_step_done 6 9 "fail2ban"

  # ---- 步骤 7：Swap ----
  step_banner 7 "Swap"
  if swap_active; then
    ui_ok "swap 已启用（$(swap_summary)），跳过创建"
  else
    size_mb="$(swap_recommend_mb)"
    ui_kv "当前内存" "$(LC_ALL=C free -h 2>/dev/null | awk '/^Mem:/{print $2}' || true)"
    ui_kv "Swap 状态" "未启用"
    ui_kv "计划创建" "/swapfile ${size_mb}M，写入 fstab，并设 vm.swappiness=10"
    printf '\n'
    if ask_yesno "按以上默认自动创建 swap？" y; then
      if ! run_swap_auto "${size_mb}"; then
        swap_active && warn "swap 已启用，但自动流程未全部完成（见上方说明）；可回菜单 7 复查 swappiness" \
          || warn "Swap 未创建成功（见上方说明），继续后续步骤；可用菜单 7 手动处理"
      fi
    else
      ui_info "跳过 Swap（内存充裕时可接受）"
    fi
  fi
  ui_step_done 7 9 "Swap"

  # ---- 步骤 8：原生 BBR ----
  step_banner 8 "原生 BBR"
  ui_kv "拥塞控制" "$(bbr_cc)（qdisc $(bbr_qdisc)）"
  if [[ "$(bbr_cc)" == "bbr" ]]; then
    ui_ok "BBR 已启用（已满足）"
  elif bbr_kernel_supported --load; then
    printf '\n'
    if ask_yesno "是否启用原生 Linux 内核 BBR（仅写入标准两行配置）？" n; then
      bbr_do_enable_core || warn "原生 BBR 启用未完成（可稍后回主菜单 8 重试），继续后续步骤"
    else
      ui_info "跳过原生 BBR（可随时回主菜单 8 开启）"
    fi
  else
    warn "当前内核不支持 BBR（可能为旧内核或受限容器宿主机），跳过并继续"
  fi
  ui_step_done 8 9 "原生 BBR"

  # ---- 步骤 9：自动更新复核 + Docker 询问 + 终检 ----
  step_banner 9 "自动更新复核、Docker 与终检"
  ua_enabled && ui_ok "自动安全更新：已启用（已满足）" || warn "自动安全更新未启用：可回主菜单 2 启用"
  if command -v docker >/dev/null 2>&1; then
    ui_ok "Docker：已安装（$(docker_state)），跳过安装询问"
  else
    printf '\n  %sDocker（可选）：%s\n' "${C_D}" "${C_0}"
    printf '    - 支持 Docker 官方 APT 仓库（海外）或 LinuxMirrors（国内，保留防火墙）\n'
    printf '    - 将普通用户加入 docker 组等价于授予 root 权限，请按需决定\n'
    printf '    - 容器 -p 端口映射默认绕过 UFW 暴露公网，仅本机访问请绑 127.0.0.1:8080:80\n\n'
    if ask_yesno "是否现在安装 / 配置 Docker（默认跳过，也可稍后在主菜单 2 项 7 操作）？" n; then
      base_do_docker || warn "Docker 安装/配置未完成或 UFW 复查异常（见上方提示），继续终检"
    else
      ui_info "跳过 Docker 安装（可随时回主菜单 2 项 7 受控安装）"
    fi
  fi
  printf '\n'
  if run_verify --in-init; then
    ui_step_done 9 9 "终检无红灯"
    ui_ok "标准初始化完成"
  else
    warn "终检存在红灯：按报告逐项修复后可在主菜单 9 重跑终检"
  fi
  printf '\n  %s收尾清单：%s\n' "${C_Y}" "${C_0}"
  printf '    - 核对终检报告：%s\n' "${REPORT}"
  printf '    - 到云平台核对安全组端口放行规则\n'
  printf '    - 创建最终 Snapshot 作为安全基线备份\n'
}

# ============ 主菜单 ============
draw_main_menu() {
  local eff sshp keys admin_ok=0 f2b_ready=0 ua_ok=0
  local todo_cnt=0 ssh_todo=0 ufw_todo=0 e_pwd e_root e_kbd kbd_key
  local st_ssh st_ufw st_adm st_key st_f2b st_swap st_bbr st_ua
  local fw_s swap_s cc init_label hint_2="" hint_4="" hint_5="" hint_6=""
  eff="$(ssh_eff)"
  auto_detect_admin "${eff}"
  sshp="$(sshd_port "${eff}")"
  keys="$(ak_count)"
  fw_s="$(fw_state_quick)"
  swap_s="$(swap_summary)"
  cc="$(bbr_cc)"

  if [[ -n "${sshp}" ]]; then st_ssh="$(ui_badge ok "${sshp}")"
  else st_ssh="$(ui_badge err "未知（sshd -T 失败）")"; fi

  st_ufw="$(ui_badge_fw "${fw_s}")"

  if [[ -n "${ADMIN_USER}" ]] && user_exists "${ADMIN_USER}"; then admin_ok=1; fi
  if (( admin_ok )); then st_adm="$(ui_badge ok "${ADMIN_USER}")"
  elif [[ -n "${ADMIN_USER}" ]]; then st_adm="$(ui_badge err "${ADMIN_USER}（不存在）")"
  else st_adm="$(ui_badge none "未确定（按需选择）")"; fi

  if (( admin_ok )) && [[ "${keys}" -gt 0 ]]; then st_key="$(ui_badge ok "${keys} 把")"
  elif (( admin_ok )); then st_key="$(ui_badge warn "0 把")"
  else st_key="$(ui_badge none "—")"; fi

  if f2b_installed; then
    if fail2ban-client status sshd >/dev/null 2>&1; then
      f2b_ready=1
      st_f2b="$(ui_badge ok "sshd jail 运行中")"
    else
      st_f2b="$(ui_badge warn "已安装，jail 未就绪")"
    fi
  else
    st_f2b="$(ui_badge none "未安装")"
  fi

  if [[ "${swap_s}" != "未启用" ]]; then st_swap="$(ui_badge ok "${swap_s}")"
  else st_swap="$(ui_badge none "未启用")"; fi

  st_bbr="$(ui_badge_bbr "${cc}")"
  if ua_enabled; then ua_ok=1; st_ua="$(ui_badge ok "已启用")"
  else st_ua="$(ui_badge none "未启用")"; fi

  e_pwd="$(eff_val "${eff}" passwordauthentication)"
  e_root="$(eff_val "${eff}" permitrootlogin)"
  kbd_key="$(sshd_kbd_key "${eff}")"
  e_kbd="$(eff_val "${eff}" "${kbd_key}")"
  if (( ! ua_ok )); then todo_cnt=$((todo_cnt + 1)); hint_2="  ${C_D}[自动更新未启]${C_0}"; fi
  if ! { (( admin_ok )) && [[ "${keys}" -gt 0 ]]; }; then
    todo_cnt=$((todo_cnt + 1)); hint_4="  ${C_D}[待配置]${C_0}"
  fi
  if [[ -z "${sshp}" || "${e_pwd}" != "no" || "${e_root}" != "no" || ( -n "${eff}" && "${e_kbd}" != "no" ) ]]; then
    todo_cnt=$((todo_cnt + 1)); ssh_todo=1
  fi
  if [[ "${fw_s}" != "active" ]]; then
    todo_cnt=$((todo_cnt + 1)); ufw_todo=1
  fi
  if (( ssh_todo && ufw_todo )); then hint_5="  ${C_D}[待加固/UFW未启]${C_0}"
  elif (( ssh_todo )); then hint_5="  ${C_D}[待加固]${C_0}"
  elif (( ufw_todo )); then hint_5="  ${C_D}[UFW未启]${C_0}"; fi
  if (( ! f2b_ready )); then todo_cnt=$((todo_cnt + 1)); hint_6="  ${C_D}[未就绪]${C_0}"; fi

  if (( todo_cnt > 0 )); then init_label="标准初始化（${todo_cnt} 项安全基线待完成）"
  else init_label="标准初始化（安全基线已就绪）"; fi

  scr_clear
  ui_banner "${APP_VERSION}" "原生状态 · 无私有配置 · Debian/Ubuntu 运维工具箱"
  ui_box_sec "系统状态"
  ui_box_kv2_grid 10 \
    "SSH 端口" "${st_ssh}"  "UFW"      "${st_ufw}" \
    "管理员"   "${st_adm}"  "公钥"     "${st_key}" \
    "fail2ban" "${st_f2b}"  "Swap"     "${st_swap}" \
    "BBR"      "${st_bbr}"  "自动更新" "${st_ua}"
  ui_box_sec "操作菜单"
  ui_box_item_primary 0 "${init_label}"
  ui_box_item 1 "系统换源（LinuxMirrors 第三方脚本）"
  ui_box_item 2 "系统更新与基础工具${hint_2}"
  ui_box_item 3 "主机名、时区与时间同步"
  ui_box_item 4 "用户、密码、sudo 和密钥${hint_4}"
  ui_box_item 5 "UFW 与 SSH${hint_5}"
  ui_box_item 6 "fail2ban${hint_6}"
  ui_box_item 7 "Swap"
  ui_box_item 8 "网络与 BBR"
  ui_box_item 9 "终检与报告 / 排障"
  ui_box_quit_q
  ui_box_end
}

print_usage() {
  cat <<EOF
${SCRIPT_NAME} v${APP_VERSION} — Debian/Ubuntu 个人 VPS 基础安全初始化与运维 TUI

用法：
  sudo -i
  bash ${SCRIPT_NAME}              进入交互式主菜单（要求 root + 交互终端，不自动改系统）
  bash ${SCRIPT_NAME} --version    输出版本号并退出（无需 root / TTY）
  bash ${SCRIPT_NAME} --help       输出本帮助并退出（无需 root / TTY）

文档：https://github.com/Pathto1804/1804-vps-setup
EOF
}

acquire_runtime_lock() {
  local lock_dir pid="" parent
  parent="$(dirname -- "${LOCK_FILE}")"
  mkdir -p -- "${parent}" || die "无法创建运行时锁目录：${parent}"
  if command -v flock >/dev/null 2>&1; then
    if ! exec {LOCK_FD}<>"${LOCK_FILE}"; then
      LOCK_FD=""
      die "无法打开运行时锁文件：${LOCK_FILE}"
    fi
    if ! flock -n "${LOCK_FD}"; then
      pid="$(tr -d '[:space:]' < "${LOCK_FILE}" 2>/dev/null || true)"
      [[ "${pid}" =~ ^[0-9]+$ ]] || pid=""
      { exec {LOCK_FD}>&-; } 2>/dev/null || true
      LOCK_FD=""
      die "已有另一个 ${SCRIPT_NAME} 实例正在运行（锁文件：${LOCK_FILE}${pid:+，PID ${pid}}），请等待其退出或关闭旧会话后再试"
    fi
    LOCK_MODE="flock"
    printf '%s\n' "$$" > "${LOCK_FILE}" 2>/dev/null || true
    return 0
  fi

  lock_dir="${LOCK_FILE}.d"
  if ! mkdir -- "${lock_dir}" 2>/dev/null; then
    if [[ -d "${lock_dir}" ]]; then
      pid="$(tr -d '[:space:]' < "${lock_dir}/pid" 2>/dev/null || true)"
      [[ "${pid}" =~ ^[0-9]+$ ]] || pid=""
      die "已有另一个 ${SCRIPT_NAME} 实例正在运行（锁文件：${LOCK_FILE}${pid:+，PID ${pid}}），请等待其退出或关闭旧会话后再试"
    fi
    die "无法创建运行时锁目录：${lock_dir}"
  fi
  LOCK_MODE="mkdir"
  LOCK_DIR_HELD="${lock_dir}"
  printf '%s\n' "$$" > "${lock_dir}/pid" 2>/dev/null || true
  return 0
}

release_runtime_lock() {
  if [[ "${LOCK_MODE:-}" == "flock" ]]; then
    if [[ -n "${LOCK_FD:-}" ]]; then
      { exec {LOCK_FD}>&-; } 2>/dev/null || true
      LOCK_FD=""
    fi
    LOCK_MODE=""
  elif [[ "${LOCK_MODE:-}" == "mkdir" ]]; then
    if [[ -n "${LOCK_DIR_HELD:-}" ]]; then
      rm -f -- "${LOCK_DIR_HELD}/pid" 2>/dev/null || true
      rmdir -- "${LOCK_DIR_HELD}" 2>/dev/null || true
      LOCK_DIR_HELD=""
    fi
    LOCK_MODE=""
  fi
  return 0
}

main() {
  if handle_cli_meta "$@"; then return 0; fi
  require_root "需要 root 运行，请先执行 sudo -i 切换到 root 后重跑"
  require_tty "需要交互终端运行，不支持无人值守（防锁死设计）"
  require_distro
  acquire_runtime_lock
  while :; do
    draw_main_menu
    ask_main
    case "${MAIN_REPLY}" in
      q) break ;;
      0)
        act do_standard_init || true
        page_wait "按回车返回主菜单…"
        ;;
      1) act mirror_info_menu || true ;;
      2) act base_menu || true ;;
      3) act timezone_menu || true ;;
      4) act user_menu || true ;;
      5) act fw_menu || true ;;
      6) act f2b_menu || true ;;
      7) scr_clear; act run_swap_menu || true ;;
      8) act bbr_menu || true ;;
      9) act verify_menu || true ;;
    esac
  done
  printf '\n%s再见。%s\n' "${C_D}" "${C_0}"
  return 0
}

main "$@"
