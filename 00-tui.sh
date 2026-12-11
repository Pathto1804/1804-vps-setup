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

SCRIPT_NAME="$(basename "${BASH_SOURCE[0]}")"
BK_ROOT="/root/vps-init-backups"
# 备份目录保留份数（超出删最旧；bk_prune 只匹配 YYYYmmdd-HHMMSS 目录）
BK_KEEP=20
REPORT="/root/vps-init-report.md"
UA_FILE="/etc/apt/apt.conf.d/20auto-upgrades"
SSHD_CFG="/etc/ssh/sshd_config"
SSHD_D="/etc/ssh/sshd_config.d"
HARD="${SSHD_D}/01-hardening.conf"
JAIL="/etc/fail2ban/jail.local"
BBR_CONF="/etc/sysctl.d/99-bbr.conf"
GAI_CONF="/etc/gai.conf"
APT_CACHE_DIR="/var/cache/apt/archives"

BASE="sudo ca-certificates curl wget gnupg ufw fail2ban unattended-upgrades vim nano unzip htop needrestart ncdu mtr-tiny bind9-dnsutils"
TOOLS_EXTRA_DEFAULT="jq tmux lsof rsync zip"
LINUXMIRRORS_URL="https://linuxmirrors.cn/main.sh"
LINUXMIRRORS_DOCKER_URL="https://linuxmirrors.cn/docker.sh"

# 本次进程内的管理员用户（不落盘；来源见 resolve_admin_user）
ADMIN_USER=""
# authorized_keys 原子替换的临时文件；异常退出时清掉半成品
AK_TMP=""
declare -a AK_LINES=()

trap 'if [[ -n "${AK_TMP}" ]]; then rm -f -- "${AK_TMP}"; fi' EXIT
APP_VERSION="0.1.0"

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
# 能力探测在启动时执行 1 次并缓存在进程内变量：
#   - 非 TTY、非空 NO_COLOR、或 TERM 为 dumb/unknown 时剥离全部颜色
#   - 仅使用标准 16 色（含青色 C_C）；不依赖 256 色/真彩色
#   - 依据 LC_ALL/LC_CTYPE/LANG 缓存 UI_UTF8；框线/徽章/进度条统一使用纯 7-bit ASCII
# shellcheck disable=SC2034  # 启动单次探测缓存，供测试与诊断检查
UI_COLOR=0
UI_UTF8=0
UI_W=80
C_C=""
UI_TL="+--"
UI_ML="|--"
UI_VL="|"
UI_BR="|"
UI_BL="+"
UI_HR="-"
UI_RHR="="
UI_BAR_F="#"
UI_BAR_H=">"
UI_BAR_E="-"
UI_ST_OK="[OK]"
UI_ST_WARN="[!]"
UI_ST_NONE="[-]"
UI_ST_ERR="[X]"

ui_init_caps() {
  local tty_ok=0 loc=""
  if [[ -t 1 || "${UI_TEST_TTY:-0}" == "1" ]]; then
    tty_ok=1
  fi
  if (( tty_ok )) && [[ -z "${NO_COLOR:-}" ]]; then
    case "${TERM:-}" in
      dumb|unknown) tty_ok=0 ;;
    esac
  else
    tty_ok=0
  fi

  if (( tty_ok )); then
    # shellcheck disable=SC2034
    UI_COLOR=1
    C_G=$'\e[32m'
    C_Y=$'\e[33m'
    C_R=$'\e[31m'
    C_B=$'\e[1m'
    C_D=$'\e[90m'
    C_C=$'\e[36m'
    C_0=$'\e[0m'
  else
    # shellcheck disable=SC2034
    UI_COLOR=0
    C_G=''; C_Y=''; C_R=''; C_B=''; C_D=''; C_C=''; C_0=''
  fi

  loc="${LC_ALL:-${LC_CTYPE:-${LANG:-}}}"
  case "${loc}" in
    *UTF-8*|*utf8*|*utf-8*) UI_UTF8=1 ;;
    *) UI_UTF8=0 ;;
  esac

  UI_TL="+--"; UI_ML="|--"; UI_VL="|"; UI_BR="|"; UI_BL="+"; UI_HR="-"; UI_RHR="="
  UI_BAR_F="#"; UI_BAR_H=">"; UI_BAR_E="-"
  UI_ST_OK="[OK]"; UI_ST_WARN="[!]"; UI_ST_NONE="[-]"; UI_ST_ERR="[X]"
  return 0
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
  if [[ ! "${cols}" =~ ^[0-9]+$ ]] || (( cols <= 0 )); then
    cols=80
  fi
  (( cols < 56 )) && cols=56
  (( cols > 88 )) && cols=88
  UI_W="${cols}"
  return 0
}

_ui_strip_ansi() {
  local s="$1" esc=$'\e' re
  re="${esc}\[[0-9;]*m"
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
  if (( n <= 0 )); then
    _UI_REP=""
    return 0
  fi
  printf -v out '%*s' "${n}" ''
  _UI_REP="${out// /${ch}}"
}

# 统一前置状态徽章：ok / warn / none / err
ui_badge() {
  local level="$1" text="${2:-}"
  case "${level}" in
    ok)
      if [[ -n "${text}" ]]; then printf '%s%s%s %s' "${C_G}" "${UI_ST_OK}" "${C_0}" "${text}"
      else printf '%s%s%s' "${C_G}" "${UI_ST_OK}" "${C_0}"; fi
      ;;
    warn)
      if [[ -n "${text}" ]]; then printf '%s%s%s %s' "${C_Y}" "${UI_ST_WARN}" "${C_0}" "${text}"
      else printf '%s%s%s' "${C_Y}" "${UI_ST_WARN}" "${C_0}"; fi
      ;;
    err)
      if [[ -n "${text}" ]]; then printf '%s%s%s %s' "${C_R}" "${UI_ST_ERR}" "${C_0}" "${text}"
      else printf '%s%s%s' "${C_R}" "${UI_ST_ERR}" "${C_0}"; fi
      ;;
    *)
      if [[ -n "${text}" ]]; then printf '%s%s %s%s' "${C_D}" "${UI_ST_NONE}" "${text}" "${C_0}"
      else printf '%s%s%s' "${C_D}" "${UI_ST_NONE}" "${C_0}"; fi
      ;;
  esac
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

# 开放式区块（无右边框，避免中英混排与终端字体宽度差异导致错位）
ui_box_top() {
  local title="$1" subtitle="${2:-}" prefix_w rem
  ui_refresh_width
  _disp_w "${UI_TL}"
  prefix_w="${DW}"
  _ui_vis_w "${title}"
  rem=$(( UI_W - prefix_w - DW - 4 ))
  (( rem < 3 )) && rem=3
  _ui_rep "${UI_HR}" "${rem}"
  printf '%s%s[ %s%s%s ]%s%s\n' "${C_C}" "${UI_TL}" "${C_B}" "${title}" "${C_0}${C_C}" "${_UI_REP}" "${C_0}"
  if [[ -n "${subtitle}" ]]; then
    printf '%s%s%s  %s%s%s\n' "${C_C}" "${UI_VL}" "${C_0}" "${C_D}" "${subtitle}" "${C_0}"
  fi
}

ui_box_sec() {
  local label="${1:-}" prefix_w rem
  if [[ -n "${label}" ]]; then
    _disp_w "${UI_ML}"
    prefix_w="${DW}"
    _ui_vis_w "${label}"
    rem=$(( UI_W - prefix_w - DW - 4 ))
    (( rem < 3 )) && rem=3
    _ui_rep "${UI_HR}" "${rem}"
    printf '%s%s[ %s%s%s ]%s%s\n' "${C_C}" "${UI_ML}" "${C_B}" "${label}" "${C_0}${C_C}" "${_UI_REP}" "${C_0}"
  else
    _ui_rep "${UI_HR}" "$(( UI_W - 1 ))"
    printf '%s%s%s%s%s\n' "${C_C}" "${UI_BR}" "${C_D}" "${_UI_REP}" "${C_0}"
  fi
}

ui_box_line() {
  if [[ -z "${1:-}" ]]; then
    printf '%s%s%s\n' "${C_C}" "${UI_VL}" "${C_0}"
  else
    printf '%s%s%s  %s\n' "${C_C}" "${UI_VL}" "${C_0}" "$1"
  fi
}

ui_box_kv() {
  local label="$1" val="$2" lw="${3:-10}" pad
  _ui_vis_w "${label}"
  pad=$(( lw - DW ))
  (( pad < 1 )) && pad=1
  printf '%s%s%s  %s%s%s%*s%s\n' "${C_C}" "${UI_VL}" "${C_0}" "${C_D}" "${label}" "${C_0}" "${pad}" '' "${val}"
}

ui_box_kv2_grid() {
  local lw="$1"
  shift
  local -a lk_arr=() lv_arr=() rk_arr=() rv_arr=() lcells=() rcells=() lw_arr=() rw_arr=()
  local lk lv rk rv lpad rpad lcell rcell
  local two_col=1 left_col_w gap i

  while (( $# >= 4 )); do
    lk="$1"; lv="$2"; rk="$3"; rv="$4"
    shift 4
    lk_arr+=("${lk}"); lv_arr+=("${lv}")
    rk_arr+=("${rk}"); rv_arr+=("${rv}")

    _ui_vis_w "${lk}"; lpad=$(( lw - DW )); (( lpad < 1 )) && lpad=1
    printf -v lcell '%s%s%s%*s%s' "${C_D}" "${lk}" "${C_0}" "${lpad}" '' "${lv}"
    _ui_vis_w "${lcell}"
    lw_arr+=("${DW}")
    lcells+=("${lcell}")

    _ui_vis_w "${rk}"; rpad=$(( lw - DW )); (( rpad < 1 )) && rpad=1
    printf -v rcell '%s%s%s%*s%s' "${C_D}" "${rk}" "${C_0}" "${rpad}" '' "${rv}"
    _ui_vis_w "${rcell}"
    rw_arr+=("${DW}")
    rcells+=("${rcell}")
  done

  left_col_w=$(( (UI_W - 5) / 2 ))
  if (( UI_W < 78 )); then
    two_col=0
  else
    for i in "${!lcells[@]}"; do
      if (( lw_arr[i] > left_col_w )) || (( 3 + left_col_w + 2 + rw_arr[i] > UI_W )); then
        two_col=0
        break
      fi
    done
  fi

  if (( two_col )); then
    for i in "${!lcells[@]}"; do
      gap=$(( left_col_w - lw_arr[i] + 2 ))
      printf '%s%s%s  %s%*s%s\n' "${C_C}" "${UI_VL}" "${C_0}" "${lcells[i]}" "${gap}" '' "${rcells[i]}"
    done
  else
    for i in "${!lk_arr[@]}"; do
      ui_box_kv "${lk_arr[i]}" "${lv_arr[i]}" "${lw}"
      ui_box_kv "${rk_arr[i]}" "${rv_arr[i]}" "${lw}"
    done
  fi
}

ui_box_group() {
  local rule="${UI_HR}${UI_HR}"
  printf '%s%s%s  %s%s %s%s\n' "${C_C}" "${UI_VL}" "${C_0}" "${C_D}" "${rule}" "$1" "${C_0}"
}

ui_box_item() {
  printf '%s%s%s  %s[%s]%s %s\n' "${C_C}" "${UI_VL}" "${C_0}" "${C_G}" "$1" "${C_0}" "$2"
}

ui_box_item_primary() {
  printf '%s%s%s  %s[%s]%s %s%s%s\n' "${C_C}" "${UI_VL}" "${C_0}" "${C_C}${C_B}" "$1" "${C_0}" "${C_B}" "$2" "${C_0}"
}

ui_box_quit() {
  printf '%s%s%s  %s[0]%s %s\n' "${C_C}" "${UI_VL}" "${C_0}" "${C_R}" "${C_0}" "${1:-返回主菜单}"
}

ui_box_quit_q() {
  printf '%s%s%s  %sq%s) 退出\n' "${C_C}" "${UI_VL}" "${C_0}" "${C_R}" "${C_0}"
}

ui_box_end() {
  _ui_rep "${UI_HR}" "$(( UI_W - 1 ))"
  printf '%s%s%s%s%s\n' "${C_C}" "${UI_BL}" "${C_D}" "${_UI_REP}" "${C_0}"
}

# 标准初始化步骤进度条：+-- [3/9] ###>------  时区与 NTP / +-- [9/9] ##########  终检
ui_step_bar() {
  local step="$1" total="$2" title="$3"
  local bar_w=10 fill_cnt empty_cnt fill_s="" head_s="" empty_s=""
  if (( step < 0 )); then step=0; fi
  if (( total < 1 )); then total=1; fi
  if (( step >= total )); then
    _ui_rep "${UI_BAR_F}" "${bar_w}"
    fill_s="${_UI_REP}"
  else
    fill_cnt="${step}"
    (( fill_cnt >= bar_w )) && fill_cnt=$(( bar_w - 1 ))
    empty_cnt=$(( bar_w - fill_cnt - 1 ))
    _ui_rep "${UI_BAR_F}" "${fill_cnt}"; fill_s="${_UI_REP}"
    head_s="${UI_BAR_H}"
    _ui_rep "${UI_BAR_E}" "${empty_cnt}"; empty_s="${_UI_REP}"
  fi
  printf '\n%s%s%s %s[%s/%s]%s %s%s%s%s%s%s  %s%s%s\n' \
    "${C_C}" "${UI_TL}" "${C_0}" \
    "${C_B}" "${step}" "${total}" "${C_0}" \
    "${C_G}" "${fill_s}${head_s}" "${C_0}" \
    "${C_D}" "${empty_s}" "${C_0}" \
    "${C_B}" "${title}" "${C_0}"
}

# 兼容原语（供 60-swap.sh 与局部内联选项复用，自适应宽度与字符集）
ui_sep() {
  _ui_rep "${UI_HR}" "${UI_W}"
  printf '%s%s%s\n' "${C_D}" "${_UI_REP}" "${C_0}"
}
ui_rule() {
  ui_refresh_width
  _ui_rep "${UI_RHR}" "${UI_W}"
  printf '%s%s%s\n' "${C_C}" "${_UI_REP}" "${C_0}"
}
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
v_ipv6() {
  local ip="$1" left right rest g count=0 has_v4=0
  local -a lparts=() rparts=() all_parts=()
  [[ -n "${ip}" && "${ip}" == *:* ]] || return 1
  [[ "${ip}" =~ ^[0-9A-Fa-f:.]+$ ]] || return 1
  [[ "${ip}" != *:::* ]] || return 1
  if [[ "${ip}" == :* && "${ip}" != ::* ]]; then return 1; fi
  if [[ "${ip}" == *: && "${ip}" != *:: ]]; then return 1; fi

  if [[ "${ip}" == *::* ]]; then
    left="${ip%%::*}"
    rest="${ip#*::}"
    [[ "${rest}" != *::* ]] || return 1
    right="${rest}"
    [[ "${left}" != *.* ]] || return 1
    if [[ -n "${left}" ]]; then
      IFS=: read -r -a lparts <<< "${left}"
    fi
    if [[ -n "${right}" ]]; then
      IFS=: read -r -a rparts <<< "${right}"
    fi
    if (( ${#rparts[@]} > 0 )) && [[ "${rparts[$(( ${#rparts[@]} - 1 ))]}" == *.* ]]; then
      v_ipv4 "${rparts[$(( ${#rparts[@]} - 1 ))]}" || return 1
      unset 'rparts[$(( ${#rparts[@]} - 1 ))]'
      has_v4=1
    fi
    all_parts=("${lparts[@]}" "${rparts[@]}")
    for g in "${all_parts[@]}"; do
      [[ "${g}" =~ ^[0-9A-Fa-f]{1,4}$ ]] || return 1
    done
    count=$(( ${#all_parts[@]} + (has_v4 ? 2 : 0) ))
    (( count <= 7 )) || return 1
    return 0
  fi

  IFS=: read -r -a all_parts <<< "${ip}"
  if (( ${#all_parts[@]} > 0 )) && [[ "${all_parts[$(( ${#all_parts[@]} - 1 ))]}" == *.* ]]; then
    v_ipv4 "${all_parts[$(( ${#all_parts[@]} - 1 ))]}" || return 1
    unset 'all_parts[$(( ${#all_parts[@]} - 1 ))]'
    has_v4=1
  fi
  for g in "${all_parts[@]}"; do
    [[ "${g}" =~ ^[0-9A-Fa-f]{1,4}$ ]] || return 1
  done
  count=$(( ${#all_parts[@]} + (has_v4 ? 2 : 0) ))
  (( count == 8 )) || return 1
  return 0
}
v_ip() {
  local ip="$1"
  if v_ipv4 "${ip}" || v_ipv6 "${ip}"; then
    return 0
  fi
  printf 'IP 格式不合法（须为有效 IPv4 如 1.2.3.4 或 IPv6 如 2001:db8::1）\n' >&2
  return 1
}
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
v_pubkey() {
  local line
  while IFS= read -r line; do
    [[ -n "${line}" ]] || continue
    [[ "${line}" =~ ^(ssh|ecdsa)- ]] || { printf '公钥应以 ssh- 或 ecdsa- 开头：%s\n' "${line:0:40}" >&2; return 1; }
  done <<< "$1"
  return 0
}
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

rand_port() { shuf -i 10000-65535 -n 1 2>/dev/null || printf '%s' 54321; }

ss_listen_ports() {   # 监听端口的本地地址列（如 0.0.0.0:2222）
  local out
  out="$(ss -tln 2>/dev/null | awk '{print $4}')" || true
  printf '%s' "${out}"
}

# ============ 状态探测：ufw ============
fw_status_numbered() {   # `ufw status numbered` 原始输出（含 Status 与带编号的规则；注意它不含 Default 行）
  # 不写成 `ufw status | grep -q`：grep 匹配即退出会让 ufw 收 SIGPIPE（141），
  # 在 set -o pipefail 下把「有规则」误判成「无规则」
  local out
  out="$(LC_ALL=C ufw status numbered 2>/dev/null)" || true
  printf '%s' "${out}"
}
fw_status_verbose() {   # `ufw status verbose` 原始输出（含 Default/Logging 行与规则表）
  local out
  out="$(LC_ALL=C ufw status verbose 2>/dev/null)" || true
  printf '%s' "${out}"
}
fw_added() {   # `ufw show added` 原始输出（规则行形如 "ufw allow 22/tcp"）
  # 唯一在 ufw 未启用时也列规则的来源：未启用时 `ufw status` 只回 "Status: inactive"、
  # 一条规则都不列，但规则实际已写入 /etc/ufw/user.rules。首次初始化的自检必须靠它。
  local out
  out="$(LC_ALL=C ufw show added 2>/dev/null)" || true
  printf '%s' "${out}"
}
FW_RAW=""    # 带编号规则快照（删除要按 ufw 自己的编号；仅 ufw 启用时有意义）
FW_VERB=""   # 默认策略/日志与规则快照
FW_ADDED=""  # `ufw show added` 快照（未启用时的规则来源）
fw_refresh() {
  if ! command -v ufw >/dev/null 2>&1; then
    FW_RAW=""; FW_VERB=""; FW_ADDED=""
    return 0
  fi
  FW_RAW="$(fw_status_numbered)"; FW_VERB="$(fw_status_verbose)"
  if [[ "$(fw_state)" == "active" ]]; then FW_ADDED=""; else FW_ADDED="$(fw_added)"; fi
  return 0
}
fw_first_line() { printf '%s' "${1%%$'\n'*}"; }   # 取首行：代替 `| head -n 1`（head 早退会 SIGPIPE 上游）
fw_state_quick() {   # 轻量只读状态（主菜单重绘用：只调用一次 ufw status）
  if ! command -v ufw >/dev/null 2>&1; then printf '未安装'; return 0; fi
  local out s
  out="$(LC_ALL=C ufw status 2>/dev/null)" || true
  s="$(sed -n 's/^Status: \(.*\)$/\1/p' <<<"${out}")"
  printf '%s' "$(fw_first_line "${s:-未知}")"
}
fw_state() {   # active / inactive / 未安装 / 未知
  if ! command -v ufw >/dev/null 2>&1; then printf '未安装'; return 0; fi
  local s
  s="$(sed -n 's/^Status: \(.*\)$/\1/p' <<<"${FW_RAW}")"
  printf '%s' "$(fw_first_line "${s:-未知}")"
}
fw_default_in() {
  local s
  s="$(sed -n 's/^Default: \([a-z]*\) (incoming).*/\1/p' <<<"${FW_VERB}")"
  printf '%s' "$(fw_first_line "${s:-未知}")"
}
fw_default_out() {
  local s
  s="$(sed -n 's/^Default: [a-z]* (incoming), \([a-z]*\) (outgoing).*/\1/p' <<<"${FW_VERB}")"
  printf '%s' "$(fw_first_line "${s:-未知}")"
}
fw_rule_count() {
  local n
  n="$(grep -cE '^\[[[:space:]]*[0-9]+\]' <<<"${FW_RAW}" || true)"
  printf '%s' "${n:-0}"
}
fw_has_rule() {   # fw_has_rule <端口/协议>：ufw 启用时读 verbose，未启用时读 show added（调用前需 fw_refresh）
  # 用「首字段全等 + ALLOW/LIMIT 且非 OUT/FWD」：避免端口范围 1000:2000/tcp 与 DENY/REJECT/ALLOW OUT/(v6) 误判
  [[ -n "$1" ]] || return 1
  if [[ "$(fw_state)" == "active" ]]; then
    awk -v s="$1" '
      $1 == s && ($2 == "ALLOW" || $2 == "LIMIT") && $3 != "OUT" && $3 != "FWD" { f=1 }
      END { exit !f }
    ' <<<"${FW_VERB}"
  else
    # 未启用时 status 不列规则，改查 show added：同时匹配 `ufw allow 22/tcp`
    # 与 `ufw allow from <来源> to any port 22 proto tcp` 两种形态
    local port proto
    port="${1%%/*}"; proto="${1##*/}"
    grep -qE "^ufw (allow|limit) (${1}|from .* to any port ${port} proto ${proto})\$" <<<"${FW_ADDED}"
  fi
}
fw_rule_line() {   # fw_rule_line <编号>：输出该编号规则的文本（去掉 "[ n] " 前缀），无则空
  local n="$1" s
  s="$(sed -n "s/^\[[[:space:]]*${n}\][[:space:]]*//p" <<<"${FW_RAW}")"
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
add_nonroot_user() {   # 兼容 Debian 13 (trixie) 移除 --gecos 改用 --comment
  local help_out
  help_out="$(adduser --help 2>&1)" || true
  if grep -q -- '--comment' <<<"${help_out}"; then
    adduser --comment "" "$1"
  else
    adduser --gecos "" "$1"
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

admin_from_allowusers() {   # 有效 AllowUsers 中「唯一且存在的非 root 用户」；否则输出空
  local eff raw tok
  local -a users=()
  if (( $# > 0 )); then eff="$1"; else eff="$(ssh_eff)"; fi
  [[ -n "${eff}" ]] || return 0
  raw="$(awk 'tolower($1)=="allowusers"{for(i=2;i<=NF;i++) print $i}' <<<"${eff}")"
  while IFS= read -r tok; do
    [[ -n "${tok}" ]] || continue
    tok="${tok%%@*}"          # AllowUsers 允许 user@host 形式
    [[ -n "${tok}" ]] || continue
    users+=("${tok}")
  done <<< "${raw}"
  (( ${#users[@]} == 1 )) || return 0
  user_is_nonroot "${users[0]}" || return 0
  printf '%s' "${users[0]}"
}

auto_detect_admin() {   # 仅只读探测：未指定或账号失效时尝试从 AllowUsers 回填 ADMIN_USER
  local auto_u
  if [[ -n "${ADMIN_USER}" ]] && user_exists "${ADMIN_USER}" && user_is_nonroot "${ADMIN_USER}"; then
    return 0
  fi
  if (( $# > 0 )); then
    auto_u="$(admin_from_allowusers "$1")"
  else
    auto_u="$(admin_from_allowusers)"
  fi
  [[ -n "${auto_u}" ]] && ADMIN_USER="${auto_u}"
  return 0
}

ssh_root_only_allowusers() {   # 当前有效 AllowUsers 只列 root（可带 @host）
  local eff
  eff="$(ssh_eff)"
  [[ -n "${eff}" ]] || return 1
  awk '
    tolower($1)=="allowusers" {
      found=1
      for (i=2; i<=NF; i++) {
        users++
        user=$i
        sub(/@.*/, "", user)
        if (user != "root") other=1
      }
    }
    END { exit !(found && users > 0 && !other) }
  ' <<<"${eff}"
}


select_admin_user() {
  local allow_new=0 u new_u
  [[ "${1-}" == "--allow-new" ]] && allow_new=1
  local -a cands=()
  mapfile -t cands < <(human_users | LC_ALL=C sort)
  printf '系统现有可登录用户：\n'
  printf '  0) 创建新用户\n'
  if (( ${#cands[@]} > 0 )); then
    local i=1 c
    for c in "${cands[@]}"; do
      printf '  %d) %s\n' "${i}" "${c}"
      i=$((i + 1))
    done
  else
    printf '  （无）\n'
  fi
  while :; do
    read -rp "管理员用户（输入编号）（回车=取消）: " u || die "输入中断"
    [[ -n "${u}" ]] || return 1
    if [[ "${u}" =~ ^[0-9]+$ ]]; then
      if (( 10#${u} == 0 )); then
        if (( ! allow_new )); then
          warn "当前场景不允许创建新用户"
          continue
        fi
        while :; do
          read -rp "新用户名（必填）: " new_u || die "输入中断"
          if ! v_user "${new_u}" >/dev/null 2>&1; then
            warn "用户名不合法，请重新输入"
            continue
          fi
          if user_exists "${new_u}"; then
            warn "用户 ${new_u} 已存在，请从上面的已有用户列表选择"
            break
          fi
          ADMIN_USER="${new_u}"
          log "账号 ${new_u} 尚不存在：稍后按提示创建"
          return 0
        done
        continue
      fi
      if (( ${#cands[@]} > 0 )) && (( 10#${u} >= 1 && 10#${u} <= ${#cands[@]} )); then
        ADMIN_USER="${cands[10#${u} - 1]}"
        return 0
      fi
      warn "无效编号：请输入 0-${#cands[@]}"
      continue
    fi
    warn "无效输入：请输入用户编号"
  done
}

resolve_admin_user() {
  # 无参数：只解析「已存在」的账号；空回车=暂不指定，返回 1
  # --allow-new：菜单 4 与标准初始化第 4 步允许选择一个尚不存在的合法用户名
  local allow_new=0
  [[ "${1-}" == "--allow-new" ]] && allow_new=1
  local u
  local -a cands=()
  if [[ -n "${ADMIN_USER}" ]] && user_exists "${ADMIN_USER}"; then
    if user_is_nonroot "${ADMIN_USER}"; then return 0; fi
    warn "root（UID 0）不能作为管理员账号；请选择或创建非 root 用户"
    ADMIN_USER=""
  fi
  if (( allow_new )); then
    select_admin_user --allow-new
    return $?
  fi

  u="$(admin_from_allowusers)"
  if [[ -n "${u}" ]]; then
    ADMIN_USER="${u}"
    log "从 sshd 有效 AllowUsers 取到管理员账号：${ADMIN_USER}"
    return 0
  fi
  mapfile -t cands < <(human_users | LC_ALL=C sort)
  printf '系统现有可登录用户：\n'
  if (( ${#cands[@]} > 0 )); then
    local i=1 c
    for c in "${cands[@]}"; do
      printf '  %d) %s\n' "${i}" "${c}"
      i=$((i + 1))
    done
  else
    printf '  （无）\n'
  fi
  while :; do
    read -rp "管理员用户名（输入编号或用户名）（回车=暂不指定）: " u || die "输入中断"
    if [[ -z "${u}" ]]; then
      warn "未指定管理员账号：本页面的写操作都会被拒绝"
      return 1
    fi
    if [[ "${u}" =~ ^[0-9]+$ ]]; then
      if (( ${#cands[@]} > 0 )) && (( 10#${u} >= 1 && 10#${u} <= ${#cands[@]} )); then
        ADMIN_USER="${cands[10#${u} - 1]}"
        return 0
      fi
      warn "无效编号：请输入 1-${#cands[@]}，或用户名"
      continue
    fi
    if v_user "${u}" >/dev/null 2>&1; then
      if user_exists "${u}"; then
        if ! user_is_nonroot "${u}"; then
          warn "root（UID 0）不能作为管理员账号，请选择或创建非 root 用户"
          continue
        fi
        ADMIN_USER="${u}"
        return 0
      fi
      warn "用户 ${u} 不存在：请在本菜单选 1 创建，或重新输入已有用户名"
      continue
    fi
    warn "无效输入：请输入 1-${#cands[@]} 的编号，或合法用户名（小写字母开头）"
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
  n="$(grep -cE '^(ssh|ecdsa)-' "${ak}" || true)"
  printf '%s' "${n:-0}"
}

ak_path()  { user_ak_path "${ADMIN_USER}"; }
ak_count() { user_ak_count "${ADMIN_USER}"; }

ak_write_lines() {   # 用 AK_LINES 原子替换 authorized_keys（保留属主与 700/600 权限）
  local u="${ADMIN_USER}" h gid ak tmp
  user_exists "${u}" || { die_action "用户 ${u} 不存在，无法写 authorized_keys"; return 1; }
  h="$(user_home "${u}")" || true
  [[ -n "${h}" && -d "${h}" ]] || { die_action "无法解析 ${u} 的主目录"; return 1; }
  gid="$(user_gid "${u}")"
  ak="${h}/.ssh/authorized_keys"
  if ! { mkdir -p "${h}/.ssh" && chmod 700 "${h}/.ssh"; }; then
    die_action "无法准备 ${h}/.ssh（检查目录属主与权限）"
    return 1
  fi
  tmp="${ak}.tmp.$$"
  AK_TMP="${tmp}"
  if ! install -m 600 -o "${u}" -g "${gid}" /dev/null "${tmp}"; then
    rm -f -- "${tmp}"
    AK_TMP=""
    die_action "无法在 ${h}/.ssh 创建临时文件（检查属主与权限）"
    return 1
  fi
  if (( ${#AK_LINES[@]} > 0 )); then
    if ! printf '%s\n' "${AK_LINES[@]}" > "${tmp}"; then
      rm -f -- "${tmp}"
      AK_TMP=""
      die_action "写入临时公钥文件失败"
      return 1
    fi
  fi
  if ! { chown "${u}:${gid}" "${tmp}" && chmod 600 "${tmp}" && mv -f "${tmp}" "${ak}"; }; then
    rm -f -- "${tmp}"
    AK_TMP=""
    die_action "替换 ${ak} 失败（临时文件已清理）"
    return 1
  fi
  AK_TMP=""        # 已落位，EXIT trap 不再清理
  chown "${u}:${gid}" "${h}/.ssh" "${ak}" 2>/dev/null || true
  chmod 700 "${h}/.ssh"
  chmod 600 "${ak}"
  return 0
}

# ============ 状态探测：fail2ban ============
f2b_installed() { command -v fail2ban-client >/dev/null 2>&1; }

jail_val() {   # 从 jail.local 的 [sshd] 段读键值；文件或键缺失输出空串
  # 不用 `awk ... exit` / `| head -1`：上游收 SIGPIPE（141）在 pipefail 下会让赋值失败
  local v=""
  if [[ -f "${JAIL}" ]]; then
    v="$(awk -v k="${1}" '
      /^[[:space:]]*\[/ {
        sec = $0
        gsub(/^[[:space:]]+|[[:space:]]+$/, "", sec)
        in_sec = (sec == "[sshd]")
        next
      }
      in_sec && $0 ~ /^[[:space:]]*[^#;[:space:]]+[[:space:]]*=/ {
        pos = index($0, "=")
        key = substr($0, 1, pos - 1)
        val = substr($0, pos + 1)
        gsub(/^[[:space:]]+|[[:space:]]+$/, "", key)
        gsub(/^[[:space:]]+|[[:space:]]+$/, "", val)
        if (key == k) v = val
      }
      END { print v }
    ' "${JAIL}" | tr -d '\r')" || true
  fi
  printf '%s' "${v}"
}

f2b_status_raw() {   # `fail2ban-client status sshd` 原始输出；未就绪输出空串
  local out
  out="$(fail2ban-client status sshd 2>/dev/null)" || true
  printf '%s' "${out}"
}

f2b_param() {   # f2b_param <键> <默认值>：jail.local 有值优先，否则用默认
  local v
  v="$(jail_val "$1")"
  if [[ -n "${v}" ]]; then printf '%s' "${v}"; else printf '%s' "$2"; fi
}

f2b_ignoreip_tokens() {   # 从 jail.local [sshd] 提取 ignoreip 条目（每行一个）
  local raw tok
  raw="$(jail_val ignoreip)"
  raw="${raw//,/ }"
  for tok in ${raw}; do
    [[ -n "${tok}" ]] && printf '%s\n' "${tok}"
  done
}

# ============ 状态探测：其他 ============
swap_active() { [[ -n "$(swapon --show 2>/dev/null)" ]]; }
swap_summary() {
  local s
  s="$(LC_ALL=C free -h 2>/dev/null | awk '/^Swap:/{print $2}')" || true
  if [[ -z "${s}" || "${s}" == "0B" || "${s}" == "0" ]]; then printf '未启用'; else printf '%s' "${s}"; fi
}
swappiness_now() {
  local v
  v="$(sysctl -n vm.swappiness 2>/dev/null | tr -d '\r')" || true
  printf '%s' "${v:-未知}"
}
bbr_cc() {
  local v
  v="$(sysctl -n net.ipv4.tcp_congestion_control 2>/dev/null | tr -d '\r')" || true
  printf '%s' "${v:-未知}"
}
bbr_qdisc() {
  local v
  v="$(sysctl -n net.core.default_qdisc 2>/dev/null | tr -d '\r')" || true
  printf '%s' "${v:-未知}"
}
gai_ipv4_preferred() {
  [[ -f "${GAI_CONF}" ]] || return 1
  awk '
    {
      line = $0
      sub(/#.*/, "", line)
      n = split(line, f, /[[:space:]]+/)
      idx = 1
      while (idx <= n && f[idx] == "") idx++
      if (n - idx + 1 >= 3 && f[idx] == "precedence" && f[idx+1] == "::ffff:0:0/96" && f[idx+2] == "100") {
        found = 1
      }
    }
    END { exit !found }
  ' "${GAI_CONF}" 2>/dev/null
}
gai_state() {
  if gai_ipv4_preferred; then
    printf 'IPv4 优先'
  else
    printf 'IPv6 优先（系统默认）'
  fi
}
ua_enabled() {
  [[ -f "${UA_FILE}" ]] || return 1
  grep -qE '^[[:space:]]*APT::Periodic::Update-Package-Lists "[1-9]' "${UA_FILE}" || return 1
  grep -qE '^[[:space:]]*APT::Periodic::Unattended-Upgrade "[1-9]' "${UA_FILE}" || return 1
  return 0
}
ua_state() { if ua_enabled; then printf '已启用'; else printf '未启用'; fi; }
ntp_active() {
  local out
  out="$(LC_ALL=C timedatectl 2>/dev/null)" || true
  grep -q 'NTP service: active' <<<"${out}"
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
journald_limit_val() {
  local v=""
  [[ -f "${JOURNALD_LIMIT_CONF}" ]] || { printf ''; return 0; }
  v="$(awk '
    /^[[:space:]]*\[/ {
      sec = $0
      gsub(/^[[:space:]]+|[[:space:]]+$/, "", sec)
      in_sec = (sec == "[Journal]")
      next
    }
    in_sec && $0 ~ /^[[:space:]]*[^#;[:space:]]+[[:space:]]*=/ {
      pos = index($0, "=")
      key = substr($0, 1, pos - 1)
      val = substr($0, pos + 1)
      gsub(/^[[:space:]]+|[[:space:]]+$/, "", key)
      gsub(/^[[:space:]]+|[[:space:]]+$/, "", val)
      if (key == "SystemMaxUse") v = val
    }
    END { print v }
  ' "${JOURNALD_LIMIT_CONF}" 2>/dev/null | tr -d '\r')" || true
  printf '%s' "${v}"
}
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

pkg_installed() {
  local st
  st="$(dpkg-query -W -f='${Status}' "$1" 2>/dev/null)" || true
  [[ "${st}" == *"install ok installed"* ]]
}
apt_pending_count() {
  local out n
  out="$(DEBIAN_FRONTEND=noninteractive apt-get -s full-upgrade 2>/dev/null)" || true
  n="$(grep -cE '^(Inst|Remv) ' <<<"${out}" || true)"
  printf '%s' "${n:-0}"
}

# ============ 状态探测：Docker ============
docker_state() {
  local ver="" svc=""
  if ! command -v docker >/dev/null 2>&1; then
    printf '未安装'
    return 0
  fi
  ver="$(docker --version 2>/dev/null | tr -d '\r')" || true
  ver="$(sed -n 's/^Docker version \([^,]*\).*/\1/p' <<<"${ver}" || true)"
  ver="${ver%%$'\n'*}"
  if command -v systemctl >/dev/null 2>&1 && systemd_present; then
    svc="$(systemctl is-active docker 2>/dev/null | tr -d '\r')" || true
    svc="${svc%%$'\n'*}"
    if [[ "${svc}" == "active" ]]; then
      printf '已安装（%s，运行中）' "${ver:-版本未知}"
    elif [[ -n "${svc}" ]]; then
      printf '已安装（%s，%s）' "${ver:-版本未知}" "${svc}"
    else
      printf '已安装（%s，状态未知）' "${ver:-版本未知}"
    fi
  else
    if docker info >/dev/null 2>&1; then
      printf '已安装（%s，运行中）' "${ver:-版本未知}"
    else
      printf '已安装（%s，非 systemd/未运行）' "${ver:-版本未知}"
    fi
  fi
}

# ============ 状态探测：本机只读概览 ============
OS_RELEASE_FILE="${OS_RELEASE_FILE:-/etc/os-release}"
PROC_CPUINFO="${PROC_CPUINFO:-/proc/cpuinfo}"
PROC_LOADAVG="${PROC_LOADAVG:-/proc/loadavg}"
PROC_UPTIME="${PROC_UPTIME:-/proc/uptime}"
PROC_NET_DEV="${PROC_NET_DEV:-/proc/net/dev}"

sys_hostname() {
  local h=""
  if command -v hostname >/dev/null 2>&1; then
    h="$(hostname 2>/dev/null | tr -d '\r')" || true
  elif [[ -r /proc/sys/kernel/hostname ]]; then
    read -r h < /proc/sys/kernel/hostname 2>/dev/null || true
    h="${h%$'\r'}"
  fi
  printf '%s' "${h:-不可用}"
}

sys_os_pretty() {
  local v=""
  if [[ -r "${OS_RELEASE_FILE}" ]]; then
    v="$(awk '/^PRETTY_NAME=/{sub(/^PRETTY_NAME=/,""); gsub(/^"|"$/,""); v=$0} END{print v}' "${OS_RELEASE_FILE}" 2>/dev/null | tr -d '\r')" || true
  fi
  printf '%s' "${v:-不可用}"
}

sys_kernel() {
  local v=""
  if command -v uname >/dev/null 2>&1; then
    v="$(uname -r 2>/dev/null | tr -d '\r')" || true
  fi
  printf '%s' "${v:-不可用}"
}

sys_arch() {
  local v=""
  if command -v uname >/dev/null 2>&1; then
    v="$(uname -m 2>/dev/null | tr -d '\r')" || true
  fi
  printf '%s' "${v:-不可用}"
}

sys_cpu_model() {
  local m=""
  if [[ -r "${PROC_CPUINFO}" ]]; then
    m="$(awk -F':[[:space:]]*' '/^(model name|Model|Processor)[[:space:]]*:/{if(!m) m=$2} END{print m}' "${PROC_CPUINFO}" 2>/dev/null | tr -d '\r')" || true
  fi
  printf '%s' "${m:-不可用}"
}

sys_cpu_cores() {
  local c=""
  if command -v nproc >/dev/null 2>&1; then
    c="$(nproc 2>/dev/null | tr -d '\r')" || true
  fi
  if [[ -z "${c}" && -r "${PROC_CPUINFO}" ]]; then
    c="$(grep -cE '^processor[[:space:]]*:' "${PROC_CPUINFO}" 2>/dev/null || true)"
    [[ "${c}" == "0" ]] && c=""
  fi
  printf '%s' "${c:-不可用}"
}

sys_loadavg() {
  local l=""
  if [[ -r "${PROC_LOADAVG}" ]]; then
    l="$(awk 'NF>=3 && !done {printf "%s, %s, %s (1/5/15m)", $1, $2, $3; done=1}' "${PROC_LOADAVG}" 2>/dev/null | tr -d '\r')" || true
  fi
  printf '%s' "${l:-不可用}"
}

sys_uptime() {
  local raw="" sec d h m
  [[ -r "${PROC_UPTIME}" ]] || { printf '不可用'; return 0; }
  read -r raw _ < "${PROC_UPTIME}" 2>/dev/null || true
  raw="${raw%$'\r'}"
  sec="${raw%%.*}"
  [[ "${sec}" =~ ^[0-9]+$ ]] || { printf '不可用'; return 0; }
  d=$(( sec / 86400 ))
  h=$(( (sec % 86400) / 3600 ))
  m=$(( (sec % 3600) / 60 ))
  if (( d > 0 )); then
    printf '%d 天 %d 小时 %d 分钟' "${d}" "${h}" "${m}"
  elif (( h > 0 )); then
    printf '%d 小时 %d 分钟' "${h}" "${m}"
  else
    printf '%d 分钟' "${m}"
  fi
}

sys_mem_summary() {
  local out line=""
  command -v free >/dev/null 2>&1 || { printf '不可用'; return 0; }
  out="$(LC_ALL=C free -m 2>/dev/null)" || true
  line="$(awk '/^Mem:/{
    if (NF >= 7) printf "总计 %s MiB / 已用 %s MiB / 可用 %s MiB", $2, $3, $7;
    else if (NF >= 4) printf "总计 %s MiB / 已用 %s MiB / 空闲 %s MiB", $2, $3, $4;
  }' <<<"${out}" | tr -d '\r')" || true
  printf '%s' "${line:-不可用}"
}

sys_swap_mem_summary() {
  local out line=""
  command -v free >/dev/null 2>&1 || { printf '不可用'; return 0; }
  out="$(LC_ALL=C free -m 2>/dev/null)" || true
  line="$(awk '/^Swap:/{
    if ($2+0 == 0) printf "未启用 (0 MiB)";
    else printf "总计 %s MiB / 已用 %s MiB / 空闲 %s MiB", $2, $3, $4;
  }' <<<"${out}" | tr -d '\r')" || true
  printf '%s' "${line:-不可用}"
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

diag_failed_units() {
  local out="" rc=0
  if ! command -v systemctl >/dev/null 2>&1 || ! systemd_present; then
    printf '不可用（未检测到运行中的 systemd）'
    return 0
  fi
  out="$(LC_ALL=C systemctl --failed --no-pager 2>/dev/null)" || rc=$?
  out="${out//$'\r'/}"
  if (( rc != 0 )) && [[ -z "${out}" ]]; then
    printf '不可用（systemctl --failed 查询失败）'
    return 0
  fi
  if [[ -z "${out}" || "${out}" == *"0 loaded units listed"* ]]; then
    printf '无失败单元'
    return 0
  fi
  printf '%s' "${out}"
}

diag_key_services() {
  local svc st en line lines="" sock_st
  if ! command -v systemctl >/dev/null 2>&1 || ! systemd_present; then
    printf '不可用（未检测到运行中的 systemd）'
    return 0
  fi
  local -a svcs=(ssh ufw fail2ban unattended-upgrades cron)
  sock_st="$(LC_ALL=C systemctl is-active ssh.socket 2>/dev/null)" || true
  sock_st="${sock_st//$'\r'/}"
  if [[ "${sock_st%%$'\n'*}" == "active" ]]; then
    svcs=(ssh ssh.socket ufw fail2ban unattended-upgrades cron)
  fi
  for svc in "${svcs[@]}"; do
    st="$(LC_ALL=C systemctl is-active "${svc}" 2>/dev/null)" || true
    en="$(LC_ALL=C systemctl is-enabled "${svc}" 2>/dev/null)" || true
    st="${st//$'\r'/}"; st="${st%%$'\n'*}"
    en="${en//$'\r'/}"; en="${en%%$'\n'*}"
    printf -v line '%-20s active=%-10s enabled=%s' "${svc}" "${st:-未知}" "${en:-未知}"
    lines+="${line}"$'\n'
  done
  printf '%s' "${lines%$'\n'}"
}

diag_last_logins() {
  local out="" lines=""
  if ! command -v last >/dev/null 2>&1; then
    printf '不可用（缺少 last 命令）'
    return 0
  fi
  out="$(LC_ALL=C last -n 10 2>/dev/null)" || true
  out="${out//$'\r'/}"
  lines="$(grep -vE '^(wtmp begins|[[:space:]]*$)' <<<"${out}" || true)"
  if [[ -z "${lines}" ]]; then
    printf '无近期登录记录'
    return 0
  fi
  printf '%s' "${lines}"
}

diag_lastb_failures() {
  local out="" lines=""
  if ! command -v lastb >/dev/null 2>&1; then
    printf '不可用（缺少 lastb 命令）'
    return 0
  fi
  out="$(LC_ALL=C lastb -n 10 2>/dev/null)" || true
  out="${out//$'\r'/}"
  lines="$(grep -vE '^(btmp begins|[[:space:]]*$)' <<<"${out}" || true)"
  if [[ -z "${lines}" ]]; then
    printf '无失败登录记录（或 /var/log/btmp 不可用）'
    return 0
  fi
  printf '%s' "${lines}"
}

diag_ssh_auth_journal() {
  local raw="" matched=""
  if ! command -v journalctl >/dev/null 2>&1 || ! systemd_present; then
    printf '不可用（未检测到运行中的 systemd 或 journalctl）'
    return 0
  fi
  raw="$(LC_ALL=C journalctl -u ssh -u sshd -n 200 --no-pager 2>/dev/null)" || true
  raw="${raw//$'\r'/}"
  if [[ -z "${raw}" ]]; then
    printf '无 SSH 服务日志记录'
    return 0
  fi
  matched="$(grep -iE 'Failed password|Invalid user|Connection closed by authenticating user|Disconnected from authenticating user|maximum authentication attempts|authentication failure' <<<"${raw}" | tail -n 15 || true)"
  if [[ -z "${matched}" ]]; then
    printf '近期无 SSH 认证失败日志'
    return 0
  fi
  printf '%s' "${matched}"
}

diag_du_top() {
  local target="$1" raw="" sorted="" top=""
  if ! command -v du >/dev/null 2>&1; then
    printf '不可用（缺少 du 命令）'
    return 0
  fi
  raw="$(LC_ALL=C du -x -h -d 1 "${target}" 2>/dev/null)" || true
  raw="${raw//$'\r'/}"
  if [[ -z "${raw}" ]]; then
    printf '无统计结果（%s）' "${target}"
    return 0
  fi
  sorted="$(LC_ALL=C sort -hr <<<"${raw}" 2>/dev/null)" || sorted="${raw}"
  top="$(awk 'NR <= 20 { print }' <<<"${sorted}")" || true
  printf '%s' "${top:-无统计结果}"
}

diag_timers() {
  local out=""
  if ! command -v systemctl >/dev/null 2>&1 || ! systemd_present; then
    printf '不可用（未检测到运行中的 systemd）'
    return 0
  fi
  out="$(LC_ALL=C systemctl list-timers --all --no-pager 2>/dev/null)" || true
  out="${out//$'\r'/}"
  if [[ -z "${out}" ]]; then
    printf '无 systemd timer 记录'
    return 0
  fi
  printf '%s' "${out}"
}

diag_user_crontab() {
  local u="$1" out="" rc=0 active=""
  if ! command -v crontab >/dev/null 2>&1; then
    printf '不可用（缺少 crontab 命令）'
    return 0
  fi
  out="$(LC_ALL=C crontab -u "${u}" -l 2>&1)" || rc=$?
  out="${out//$'\r'/}"
  if (( rc != 0 )); then
    if [[ "${out}" == *"no crontab for"* ]]; then
      printf '无 crontab 条目'
    else
      printf '不可用或无权限（%s）' "${out:-exit ${rc}}"
    fi
    return 0
  fi
  active="$(grep -vE '^[[:space:]]*(#|$)' <<<"${out}" || true)"
  if [[ -z "${active}" ]]; then
    printf '无有效任务条目（仅注释或空行）'
    return 0
  fi
  printf '%s' "${active}"
}

diag_cron_d() {
  local files="" f active out=""
  if [[ ! -d "${CRON_D_DIR}" ]]; then
    printf '目录不存在（%s）' "${CRON_D_DIR}"
    return 0
  fi
  files="$(find "${CRON_D_DIR}" -maxdepth 1 -type f ! -name '.*' 2>/dev/null | LC_ALL=C sort)" || true
  if [[ -z "${files}" ]]; then
    printf '无定时任务文件'
    return 0
  fi
  while IFS= read -r f; do
    [[ -n "${f}" ]] || continue
    active="$(grep -vE '^[[:space:]]*(#|$)' "${f}" 2>/dev/null || true)"
    active="${active//$'\r'/}"
    if [[ -n "${active}" ]]; then
      out+="[$(basename "${f}")]"$'\n'"${active}"$'\n'
    else
      out+="[$(basename "${f}")] （无有效任务行）"$'\n'
    fi
  done <<< "${files}"
  printf '%s' "${out%$'\n'}"
}

diag_top_mem() {
  local out=""
  command -v ps >/dev/null 2>&1 || { printf '不可用（缺少 ps 命令）'; return 0; }
  out="$(LC_ALL=C ps -eo pid,user,%mem,%cpu,rss,comm --sort=-%mem 2>/dev/null)" || true
  out="${out//$'\r'/}"
  if [[ -z "${out}" ]]; then
    out="$(LC_ALL=C ps -eo pid,user,%mem,%cpu,comm 2>/dev/null)" || true
    out="${out//$'\r'/}"
  fi
  if [[ -z "${out}" ]]; then
    out="$(LC_ALL=C ps aux 2>/dev/null)" || true
    out="${out//$'\r'/}"
  fi
  if [[ -z "${out}" ]]; then
    printf '不可用（ps 查询失败或无输出）'
    return 0
  fi
  awk 'NR <= 11 { print }' <<<"${out}"
}

diag_top_cpu() {
  local out=""
  command -v ps >/dev/null 2>&1 || { printf '不可用（缺少 ps 命令）'; return 0; }
  out="$(LC_ALL=C ps -eo pid,user,%cpu,%mem,time,comm --sort=-%cpu 2>/dev/null)" || true
  out="${out//$'\r'/}"
  if [[ -z "${out}" ]]; then
    out="$(LC_ALL=C ps -eo pid,user,%cpu,%mem,comm 2>/dev/null)" || true
    out="${out//$'\r'/}"
  fi
  if [[ -z "${out}" ]]; then
    out="$(LC_ALL=C ps aux 2>/dev/null)" || true
    out="${out//$'\r'/}"
  fi
  if [[ -z "${out}" ]]; then
    printf '不可用（ps 查询失败或无输出）'
    return 0
  fi
  awk 'NR <= 11 { print }' <<<"${out}"
}

diag_oom_events() {
  local raw="" matched="" rc=0
  if command -v journalctl >/dev/null 2>&1 && systemd_present; then
    raw="$(LC_ALL=C journalctl -k -n 500 --no-pager 2>/dev/null)" || rc=$?
    raw="${raw//$'\r'/}"
    if (( rc == 0 )) && [[ -n "${raw}" ]]; then
      matched="$(grep -iE 'Out of memory|Killed process|oom-killer|invoked oom-killer|oom_reaper' <<<"${raw}" || true)"
      if [[ -n "${matched}" ]]; then
        awk '{a[NR]=$0} END{s=NR-19; if(s<1) s=1; for(i=s;i<=NR;i++) print a[i]}' <<<"${matched}"
      else
        printf '近期无 OOM Killer 记录（来源：journalctl -k）'
      fi
      return 0
    fi
  fi
  if command -v dmesg >/dev/null 2>&1; then
    rc=0
    raw="$(LC_ALL=C dmesg -T 2>/dev/null)" || rc=$?
    if (( rc != 0 )) || [[ -z "${raw}" ]]; then
      rc=0
      raw="$(LC_ALL=C dmesg 2>/dev/null)" || rc=$?
    fi
    raw="${raw//$'\r'/}"
    if (( rc != 0 )) && [[ -z "${raw}" ]]; then
      printf '不可用（dmesg 无权限或查询失败）'
      return 0
    fi
    if [[ -z "${raw}" ]]; then
      printf '无内核环形缓冲区记录（来源：dmesg）'
      return 0
    fi
    matched="$(grep -iE 'Out of memory|Killed process|oom-killer|invoked oom-killer|oom_reaper' <<<"${raw}" || true)"
    if [[ -n "${matched}" ]]; then
      awk '{a[NR]=$0} END{s=NR-19; if(s<1) s=1; for(i=s;i<=NR;i++) print a[i]}' <<<"${matched}"
    else
      printf '近期无 OOM Killer 记录（来源：dmesg）'
    fi
    return 0
  fi
  printf '不可用（缺少 journalctl 与 dmesg）'
  return 0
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

bk_list_dirs() {
  local d name
  local -a valid=()
  [[ -d "${BK_ROOT}" ]] || return 0
  while IFS= read -r d; do
    [[ -n "${d}" ]] || continue
    name="$(basename "${d}")"
    [[ "${name}" =~ ^[0-9]{8}-[0-9]{6}$ ]] || continue
    valid+=("${d}")
  done < <(find "${BK_ROOT}" -mindepth 1 -maxdepth 1 -type d 2>/dev/null || true)
  (( ${#valid[@]} > 0 )) || return 0
  printf '%s\n' "${valid[@]}" | LC_ALL=C sort -r
}

bk_list_files() {
  local dir="$1"
  [[ -d "${dir}" ]] || return 0
  find "${dir}" -mindepth 1 -maxdepth 1 \( -type f -o -type l \) 2>/dev/null | LC_ALL=C sort || true
}

bk_target_path() {
  local bak_file="$1" base
  base="$(basename "${bak_file}")"
  case "${base}" in
    01-hardening.conf) printf '%s' "${HARD}" ;;
    sshd_config)       printf '%s' "${SSHD_CFG}" ;;
    jail.local)        printf '%s' "${JAIL}" ;;
    20auto-upgrades)   printf '%s' "${UA_FILE}" ;;
    fstab|fstab.[0-9]*) printf '%s' "${SWAP_FSTAB:-/etc/fstab}" ;;
    99-swappiness.conf) printf '%s' "${SWAP_SYSCTL_CONF:-/etc/sysctl.d/99-swappiness.conf}" ;;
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

backup_file() {
  local path="$1" stamp dir newest base
  [[ -e "${path}" ]] || { printf ''; return 0; }
  base="$(basename "${path}")"
  # 最新一份内容相同则不新建目录，只把它的时间戳刷新为当前时刻
  newest="$(_bk_dirs | tail -n 1)" || true
  stamp="$(date +%Y%m%d-%H%M%S)"
  dir="${BK_ROOT}/${stamp}"
  if [[ -n "${newest}" && -f "${newest}/${base}" ]] && cmp -s "${path}" "${newest}/${base}"; then
    if [[ "${dir}" != "${newest}" ]]; then
      mkdir -p "${dir}" || return 1
      mv "${newest}/${base}" "${dir}/${base}" || return 1
      rmdir -- "${newest}" 2>/dev/null || true
    fi
    printf '%s%s 内容未变，复用备份 %s/%s%s\n' "${C_G}" "${path}" "${BK_ROOT}" "${stamp}" "${C_0}" >&2
  else
    mkdir -p "${dir}" || return 1
    cp -a "${path}" "${dir}/" || return 1
    printf '%s已备份 %s -> %s/%s\n' "${C_G}" "${path}" "${dir}" "${C_0}" >&2
  fi
  bk_prune
  printf '%s' "${dir}"
}

# bk_prune：只保留最近 BK_KEEP 份时间戳备份目录
bk_prune() {
  local -a dirs=()
  local i
  mapfile -t dirs < <(_bk_dirs)
  (( ${#dirs[@]} > BK_KEEP )) || return 0
  for (( i = 0; i < ${#dirs[@]} - BK_KEEP; i++ )); do
    rm -rf -- "${dirs[$i]}"
  done
}

# atomic_write_file <目标路径> [权限=644]：从 stdin 原子写入（自动 mkdir/备份/chmod）
atomic_write_file() {
  local path="$1" mode="${2:-644}" dir tmp=""
  dir="$(dirname "${path}")"
  mkdir -p "${dir}" || { die_action "创建目录 ${dir} 失败"; return 1; }
  if [[ -e "${path}" ]]; then
    backup_file "${path}" >/dev/null || { die_action "备份 ${path} 失败，已中止写入"; return 1; }
  fi
  tmp="$(mktemp "${path}.tmp.XXXXXX")" || { die_action "创建临时文件失败"; return 1; }
  if ! cat > "${tmp}" || ! chmod "${mode}" "${tmp}" || ! mv -f -- "${tmp}" "${path}"; then
    rm -f -- "${tmp}"
    die_action "写入 ${path} 失败"
    return 1
  fi
  return 0
}

# ============ 共享系统前置、包管理与换源原语 ============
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
  return 0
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
# ============ 模块 2：系统更新与基础工具 ============
APT_UPDATED=0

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
  if DEBIAN_FRONTEND=noninteractive apt-get install -y -- "$@"; then
    return 0
  fi
  if (( ! APT_UPDATED )); then
    warn "安装失败，尝试先刷新 apt 索引后重试"
    apt_update_index || return 1
    DEBIAN_FRONTEND=noninteractive apt-get install -y -- "$@" && return 0
  fi
  return 1
}

install_missing_base() {
  local miss
  miss="$(missing_pkgs ${BASE})"
  if [[ -z "${miss}" ]]; then
    log "必要包已全部安装（已满足）"
    return 0
  fi
  printf '缺少必要包：%s\n' "${miss}"
  if ! ask_yesno "确认安装以上必要包？" y; then
    log "已取消安装必要包"
    return 1
  fi
  log "安装缺失包：${miss}"
  # shellcheck disable=SC2086
  if ! apt_install_pkgs ${miss}; then
    die_action "安装失败：${miss}（检查网络/源后重试）"
    return 1
  fi
  return 0
}


ua_enable() {
  if ua_enabled; then
    log "自动安全更新：已满足，跳过写入"
  else
    backup_file "${UA_FILE}" >/dev/null || true
    if ! printf 'APT::Periodic::Update-Package-Lists "1";\nAPT::Periodic::Unattended-Upgrade "1";\n' > "${UA_FILE}"; then
      die_action "写入 ${UA_FILE} 失败"
      return 1
    fi
    chmod 644 "${UA_FILE}" || warn "chmod 644 ${UA_FILE} 失败，权限可能不符合预期"
    log "自动安全更新已启用（${UA_FILE}）"
  fi
  systemctl enable --now apt-daily.timer apt-daily-upgrade.timer >/dev/null 2>&1 || \
    warn "apt-daily 定时器启用失败，请手动检查：systemctl status apt-daily.timer"
  return 0
}

maybe_reboot() {
  if [[ ! -f /var/run/reboot-required ]]; then
    log "无需重启"
    return 0
  fi
  warn "检测到需要重启（通常为内核更新）"
  if ask_yesno "现在重启吗？重启后重新登录并继续" y; then
    log "即将重启，重启后重新进入 TUI 继续"
    systemctl reboot || { die_action "重启命令失败，请手动执行 reboot"; return 0; }
    exit 0
  fi
  warn "跳过重启：后续安全基线建立在旧内核上，建议尽快手动重启"
  return 0
}

apt_full_upgrade() {
  local n
  n="$(apt_pending_count)"
  if [[ "${n}" -eq 0 ]]; then
    log "无待升级/移除项（已满足）"
    return 0
  fi
  log "待处理事务 ${n} 项，执行 full-upgrade"
  if ! DEBIAN_FRONTEND=noninteractive apt-get full-upgrade -y; then
    die_action "full-upgrade 失败（检查磁盘空间与软件源）"
    return 1
  fi
  return 0
}

base_do_update() {
  apt_update_index || return 1
  apt_full_upgrade || return 1
  maybe_reboot
  return 0
}

base_do_extra() {
  local sel miss p
  local -a sel_pkgs=() valid_pkgs=() miss_arr=()
  read -rp "额外工具（空格分隔；none=不装）（回车=默认 ${TOOLS_EXTRA_DEFAULT}）: " sel || die "输入中断"
  sel="${sel:-${TOOLS_EXTRA_DEFAULT}}"
  [[ "${sel}" == "none" ]] && sel=""
  if [[ -z "${sel}" ]]; then
    log "未选择额外工具"
    return 0
  fi
  read -ra sel_pkgs <<< "${sel}"
  for p in "${sel_pkgs[@]}"; do
    [[ -n "${p}" ]] || continue
    if [[ ! "${p}" =~ ^[a-z0-9][a-z0-9+.:-]+$ ]]; then
      die_action "非法包名：${p}"
      return 1
    fi
    valid_pkgs+=("${p}")
  done
  if (( ${#valid_pkgs[@]} == 0 )); then
    log "未选择额外工具"
    return 0
  fi
  miss="$(missing_pkgs "${valid_pkgs[@]}")"
  if [[ -z "${miss}" ]]; then
    log "所选工具已全部安装（已满足）"
    return 0
  fi
  read -ra miss_arr <<< "${miss}"
  log "安装：${miss}"
  if ! apt_install_pkgs "${miss_arr[@]}"; then
    die_action "安装失败：${miss}（检查网络/源后重试）"
    return 1
  fi
  return 0
}

base_do_clean() {
  local sim_out remv_pkgs cache_size j_usage rc=0

  # 1. 孤立包清理：先模拟预览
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
        if ! DEBIAN_FRONTEND=noninteractive apt-get autoremove -y; then
          die_action "apt-get autoremove 失败"
          return 1
        fi
        log "已完成孤立包清理"
      else
        log "已跳过孤立包清理"
      fi
    fi
  fi

  # 2. 软件包缓存清理
  cache_size=""
  if [[ -d "${APT_CACHE_DIR}" ]]; then
    cache_size="$(du -sh "${APT_CACHE_DIR}" 2>/dev/null | awk '{print $1}')" || true
  fi
  printf '软件包缓存目录（%s）占用：%s\n' "${APT_CACHE_DIR}" "${cache_size:-未知}"
  if ask_yesno "确认清理 apt 软件包缓存（apt-get clean）？" y; then
    if ! DEBIAN_FRONTEND=noninteractive apt-get clean; then
      die_action "apt-get clean 失败"
      return 1
    fi
    log "已清理 apt 软件包缓存"
  else
    log "已跳过 apt 缓存清理"
  fi

  # 3. 可选 systemd 日志瘦身
  if command -v journalctl >/dev/null 2>&1 && systemd_present; then
    j_usage="$(journalctl --disk-usage 2>/dev/null || true)"
    [[ -n "${j_usage}" ]] && printf '%s\n' "${j_usage}"
    if ask_yesno "是否裁剪 systemd 日志（保留 7 天内且上限 100M）？" n; then
      if ! journalctl --vacuum-time=7d --vacuum-size=100M; then
        die_action "journalctl 日志裁剪失败"
        return 1
      fi
      log "已完成 systemd 日志裁剪"
    else
      log "已跳过 systemd 日志裁剪"
    fi
  else
    log "未检测到运行中的 systemd 或 journalctl，跳过日志裁剪"
  fi
  return 0
}

base_do_journald_limit() {
  local cur_lim cur_use choice new_lim="" conf_dir tmp
  if ! command -v journalctl >/dev/null 2>&1 || ! command -v systemctl >/dev/null 2>&1 || ! systemd_present; then
    warn "未检测到运行中的 systemd 或 journalctl，跳过 journald 日志上限配置"
    return 0
  fi

  cur_lim="$(journald_limit_val)"
  cur_use="$(journald_disk_usage)"
  printf '配置文件：%s\n' "${JOURNALD_LIMIT_CONF}"
  if [[ -n "${cur_lim}" ]]; then
    printf '当前上限：SystemMaxUse=%s（当前占用：%s）\n' "${cur_lim}" "${cur_use}"
  else
    printf '当前上限：未配置（使用系统默认；当前占用：%s）\n' "${cur_use}"
  fi

  ui_item 1 "设为 100M（小盘 VPS 推荐）"
  ui_item 2 "设为 200M"
  ui_item 3 "设为 500M"
  ui_item 4 "自定义上限（如 50M、1G，最低 16M）"
  ui_item 5 "移除上限配置（恢复系统默认）"
  ui_quit "返回系统更新菜单"
  ask_menu "选择日志上限操作" 5 "返回系统更新菜单"
  choice="${UI_REPLY}"
  case "${choice}" in
    0) return 0 ;;
    1) new_lim="100M" ;;
    2) new_lim="200M" ;;
    3) new_lim="500M" ;;
    4)
      new_lim="$(ask_input_opt "输入 SystemMaxUse（如 50M、200M、1G，最低 16M）" v_journal_size_opt "取消")" \
        || { die_action "输入中断"; return 1; }
      if [[ -z "${new_lim}" ]]; then
        log "已取消设置 journald 日志上限"
        return 0
      fi
      new_lim="${new_lim^^}"
      ;;
    5)
      if [[ ! -e "${JOURNALD_LIMIT_CONF}" ]]; then
        log "未找到 ${JOURNALD_LIMIT_CONF}，当前已是系统默认"
        return 0
      fi
      if ! ask_yesno "确认移除 ${JOURNALD_LIMIT_CONF} 并重启 systemd-journald 恢复默认？" n; then
        log "已取消移除"
        return 0
      fi
      backup_file "${JOURNALD_LIMIT_CONF}" >/dev/null || {
        die_action "备份 ${JOURNALD_LIMIT_CONF} 失败，已中止移除"
        return 1
      }
      if ! rm -f -- "${JOURNALD_LIMIT_CONF}"; then
        die_action "移除 ${JOURNALD_LIMIT_CONF} 失败"
        return 1
      fi
      if ! systemctl restart systemd-journald; then
        die_action "重启 systemd-journald 失败；请检查 systemctl status systemd-journald"
        return 1
      fi
      if [[ -n "$(journald_limit_val)" ]]; then
        die_action "移除后复查仍检测到上限配置（${JOURNALD_LIMIT_CONF}）"
        return 1
      fi
      log "已移除 ${JOURNALD_LIMIT_CONF} 并重启 systemd-journald，已恢复系统默认"
      return 0
      ;;
  esac

  if [[ "${cur_lim}" == "${new_lim}" ]]; then
    log "journald 日志上限已是 ${new_lim}（已满足，未改动）"
    return 0
  fi
  if ! ask_yesno "确认将 journald SystemMaxUse 设为 ${new_lim} 并重启 systemd-journald？" y; then
    log "已取消设置 journald 日志上限"
    return 0
  fi

  conf_dir="$(dirname "${JOURNALD_LIMIT_CONF}")"
  if ! mkdir -p "${conf_dir}"; then
    die_action "无法创建目录 ${conf_dir}"
    return 1
  fi
  if [[ -e "${JOURNALD_LIMIT_CONF}" ]]; then
    backup_file "${JOURNALD_LIMIT_CONF}" >/dev/null || {
      die_action "备份 ${JOURNALD_LIMIT_CONF} 失败，已中止写入"
      return 1
    }
  fi

  tmp="${JOURNALD_LIMIT_CONF}.tmp.$$"
  if ! printf '[Journal]\nSystemMaxUse=%s\n' "${new_lim}" > "${tmp}" \
     || ! chmod 644 "${tmp}" \
     || ! mv -f "${tmp}" "${JOURNALD_LIMIT_CONF}"; then
    rm -f -- "${tmp}"
    die_action "写入 ${JOURNALD_LIMIT_CONF} 失败"
    return 1
  fi

  if ! systemctl restart systemd-journald; then
    die_action "重启 systemd-journald 失败；请手动排查：systemctl status systemd-journald"
    return 1
  fi
  if [[ "$(journald_limit_val)" != "${new_lim}" ]]; then
    die_action "写入后复查 ${JOURNALD_LIMIT_CONF} 失败（当前值：$(journald_limit_val)）"
    return 1
  fi
  log "已将 journald SystemMaxUse 设为 ${new_lim}（${JOURNALD_LIMIT_CONF}，当前占用：$(journald_disk_usage)）"
  return 0
}

docker_instructions() {
  printf '  第三方来源：SuperManito 的 LinuxMirrors（%s）\n' "${LINUXMIRRORS_DOCKER_URL}"
  printf '  免责声明：本项目不提供或维护该脚本，也未对当前在线版本完成全量安全审计。\n'
  printf '  只有在你自行审阅并接受以 root 执行第三方代码的风险后才运行。\n'
  printf '  安全提醒：\n'
  printf '    1) 运行前建议先在云平台创建 Snapshot。\n'
  printf '    2) 若脚本询问是否关闭防火墙，必须选否（安装模式已默认附加 --close-firewall false）。\n'
  printf '    3) 将普通用户加入 docker 组等价于授予 root 权限，知情后按需决定。\n'
  printf '  手动参考命令：\n'
  printf '    安装/升级：bash <(curl -fsSL %s) --close-firewall false\n' "${LINUXMIRRORS_DOCKER_URL}"
  printf '    仅换加速： bash <(curl -fsSL %s) --only-registry\n' "${LINUXMIRRORS_DOCKER_URL}"
}

docker_ufw_postcheck() {   # docker_ufw_postcheck <执行前UFW状态> <执行前SSH端口>
  local before_fw="$1" before_ssh="$2" after_fw=""
  [[ "${before_fw}" == "active" ]] || return 0
  fw_refresh
  after_fw="$(fw_state)"
  if [[ "${after_fw}" != "active" ]]; then
    warn "安全告警：执行前 UFW 为 active，执行后变为 ${after_fw}！SSH 端口保护可能已失效。"
    if [[ -n "${before_ssh}" ]]; then
      warn "请立即核查并恢复：ufw allow ${before_ssh}/tcp && ufw enable && ufw status numbered"
    else
      warn "请立即核查并恢复：ufw enable && ufw status numbered"
    fi
    return 1
  fi
  if [[ -n "${before_ssh}" ]] && ! fw_has_rule "${before_ssh}/tcp"; then
    warn "安全告警：UFW 仍为 active，但未检测到当前 SSH 端口 ${before_ssh}/tcp 的放行规则！"
    warn "请立即核查并恢复：ufw allow ${before_ssh}/tcp && ufw status numbered"
    return 1
  fi
  log "UFW 安全复查通过（active，SSH 端口 ${before_ssh:-未知} 规则仍在）"
  return 0
}

docker_status_badge() {
  local d_st="${1:-$(docker_state)}"
  if [[ "${d_st}" == "未安装" ]]; then
    ui_badge none "${d_st}"
  elif [[ "${d_st}" == *"运行中"* ]]; then
    ui_badge ok "${d_st}"
  else
    ui_badge warn "${d_st}"
  fi
}

base_do_docker() {
  local before_fw before_ssh st_ufw st_doc line choice mode_label=""
  local -a extra_args=()
  before_fw="$(fw_state_quick)"
  before_ssh="$(sshd_port)"
  case "${before_fw}" in
    active) st_ufw="$(ui_badge ok "active")" ;;
    未安装) st_ufw="$(ui_badge none "未安装")" ;;
    *)      st_ufw="$(ui_badge warn "${before_fw}")" ;;
  esac
  st_doc="$(docker_status_badge)"

  scr_clear
  ui_box_top "安装 / 配置 Docker（LinuxMirrors 第三方脚本）"
  ui_box_sec "当前状态"
  ui_box_kv "Docker" "${st_doc}"
  ui_box_kv "UFW"    "${st_ufw}"
  ui_box_sec "来源、免责声明与安全提醒"
  while IFS= read -r line; do
    ui_box_line "${line#  }"
  done < <(docker_instructions)
  ui_box_sec "执行方式"
  ui_box_item 1 "安装 / 升级 Docker Engine（自动附加 --close-firewall false）"
  ui_box_item 2 "仅配置 / 更换 Docker 镜像加速器（--only-registry）"
  ui_box_quit "返回系统更新菜单"
  ui_box_end
  ask_menu "选择操作" 2 "返回系统更新菜单"
  choice="${UI_REPLY}"
  case "${choice}" in
    0)
      log "已取消 Docker 操作"
      return 0
      ;;
    1)
      mode_label="Docker 安装"
      extra_args=("--close-firewall" "false")
      ;;
    2)
      mode_label="Docker 镜像加速配置"
      extra_args=("--only-registry")
      ;;
  esac

  if ! ask_yesno "已阅读以上免责声明并自愿承担风险，是否立即执行${mode_label}？" n; then
    log "未自动执行；如需手动运行可复制上方命令"
    return 0
  fi

  if ! exec_linuxmirrors_script "${mode_label}" "${LINUXMIRRORS_DOCKER_URL}" "${extra_args[@]}"; then
    warn "若因上游脚本参数变更导致失败，可手动执行：bash <(curl -fsSL ${LINUXMIRRORS_DOCKER_URL})（交互中务必选不关闭防火墙）"
    docker_ufw_postcheck "${before_fw}" "${before_ssh}" || true
    return 1
  fi

  docker_ufw_postcheck "${before_fw}" "${before_ssh}" || return 1
  log "Docker 当前状态：$(docker_state)"
  return 0
}

base_menu() {
  local n miss all_miss extra_state ok_m no_m st_pend st_miss st_ua st_reb j_lim j_use st_jrn st_doc
  while :; do
    n="$(apt_pending_count)"
    # shellcheck disable=SC2086
    all_miss=" $(missing_pkgs ${BASE} ${TOOLS_EXTRA_DEFAULT}) "
    miss=""
    extra_state=""
    if (( UI_UTF8 )); then ok_m="✓"; no_m="✗"; else ok_m="+"; no_m="-"; fi
    local p
    for p in ${BASE}; do
      [[ "${all_miss}" == *" ${p} "* ]] && miss+="${p} "
    done
    miss="${miss% }"
    for p in ${TOOLS_EXTRA_DEFAULT}; do
      if [[ "${all_miss}" == *" ${p} "* ]]; then extra_state+="${p}${no_m} "; else extra_state+="${p}${ok_m} "; fi
    done
    if [[ "${n}" -eq 0 ]]; then st_pend="$(ui_badge ok "无（已是最新）")"
    else st_pend="$(ui_badge warn "${n} 项待升级/移除")"; fi
    if [[ -z "${miss}" ]]; then st_miss="$(ui_badge ok "齐全")"
    else st_miss="$(ui_badge warn "缺：${miss}")"; fi
    if ua_enabled; then st_ua="$(ui_badge ok "已启用")"
    else st_ua="$(ui_badge none "未启用")"; fi
    if [[ -f /var/run/reboot-required ]]; then st_reb="$(ui_badge warn "需要重启")"
    else st_reb="$(ui_badge ok "无")"; fi
    if ! command -v journalctl >/dev/null 2>&1 || ! systemd_present; then
      st_jrn="$(ui_badge none "非 systemd 环境")"
    else
      j_lim="$(journald_limit_val)"
      j_use="$(journald_disk_usage)"
      if [[ -n "${j_lim}" ]]; then
        st_jrn="$(ui_badge ok "SystemMaxUse=${j_lim}（占用 ${j_use}）")"
      else
        st_jrn="$(ui_badge none "未限制（占用 ${j_use}）")"
      fi
    fi
    st_doc="$(docker_status_badge)"

    scr_clear
    ui_box_top "系统更新与基础工具"
    ui_box_sec "当前状态"
    ui_box_kv "待处理"   "${st_pend}"
    ui_box_kv "必要包"   "${st_miss}"
    ui_box_kv "可选工具" "${extra_state:-$(ui_badge none "无")}"
    ui_box_kv "自动更新" "${st_ua}"
    ui_box_kv "日志上限" "${st_jrn}"
    ui_box_kv "Docker"   "${st_doc}"
    ui_box_kv "重启标记" "${st_reb}"
    ui_box_sec "操作"
    ui_box_item 1 "刷新索引并升级系统"
    ui_box_item 2 "补齐必要包"
    ui_box_item 3 "选择并安装可选工具"
    ui_box_item 4 "启用自动安全更新"
    ui_box_item 5 "系统安全清理"
    ui_box_item 6 "配置 systemd-journald 日志上限"
    ui_box_item 7 "安装 / 配置 Docker（LinuxMirrors 第三方脚本）"
    ui_box_quit
    ui_box_end
    ask_menu "选择操作" 7
    case "${UI_REPLY}" in
      0) return 0 ;;
      1) act base_do_update ;;
      2) act install_missing_base ;;
      3) act base_do_extra ;;
      4) act ua_enable ;;
      5) act base_do_clean ;;
      6) act base_do_journald_limit || true ;;
      7) act base_do_docker || true ;;
    esac
    page_wait "按回车返回系统更新菜单…"
  done
}

# ============ 模块 4：用户、密码、sudo 和密钥 ============
_user_pw_manual() {
  local target="$1"
  if ! passwd "${target}"; then
    die_action "passwd 未完成（退出码非零）：密码未改动或强度不足被拒，见上方输出"
    return 1
  fi
  if [[ "$(pw_state "${target}")" != "P" ]]; then
    warn "passwd 已返回，但 passwd -S 仍显示非可用密码（$(pw_state "${target}")），请再执行一次 passwd ${target}"
    return 1
  fi
  return 0
}

_user_pw_random() {
  local target="$1" pw out rc=0
  pw="$(gen_random_pw)"
  if (( ${#pw} < 20 )); then
    die_action "生成随机密码失败（长度 ${#pw}），未改动账户"
    return 1
  fi
  printf '%s生成的密码（仅显示这一次，请立即保存到密码管理器）：%s%s%s\n' "${C_Y}" "${C_B}" "${pw}" "${C_0}"
  # 捕获 chpasswd 的输出：失败原因在它的 stderr（常见：PAM 拒收弱密码、rootfs 只读、用户不存在）
  out="$(printf '%s:%s\n' "${target}" "${pw}" | chpasswd 2>&1)" || rc=$?
  unset pw
  if (( rc != 0 )); then
    die_action "设置密码失败（chpasswd 退出码 ${rc}）：${out:-无输出}"
    return 1
  fi
  if [[ "$(pw_state "${target}")" != "P" ]]; then
    die_action "chpasswd 返回 0，但 passwd -S 仍显示非可用密码；请手动执行 passwd ${target}"
    return 1
  fi
  printf '%s密码已设置（passwd -S 已确认）%s\n' "${C_G}" "${C_0}"
  return 0
}

_user_pw_lock() {
  local target="$1" st out rc=0
  st="$(pw_state "${target}")"
  if [[ "${st}" == "L" ]]; then
    log "用户 ${target} 密码已处于锁定状态（passwd -S = L）"
    return 0
  fi
  if [[ "${target}" == "root" ]]; then
    warn "锁定 root 密码后，将无法通过 root 密码登录或 su 密码验证（SSH 公钥配置不受影响）"
  else
    warn "锁定 ${target} 密码后，需要密码的 sudo 与密码登录将不可用（SSH 公钥登录不受影响）"
  fi
  if ! ask_yesno "确认执行 passwd -l ${target} 锁定密码？" n; then
    log "已取消锁定密码"
    return 0
  fi
  out="$(passwd -l "${target}" 2>&1)" || rc=$?
  if (( rc != 0 )); then
    die_action "锁定密码失败（passwd -l 退出码 ${rc}）：${out:-无输出}"
    return 1
  fi
  st="$(pw_state "${target}")"
  if [[ "${st}" != "L" ]]; then
    die_action "passwd -l 返回 0，但 passwd -S 为 ${st}（预期 L）"
    return 1
  fi
  log "已锁定 ${target} 密码（passwd -S 已确认为 L）"
  return 0
}

_user_pw_unlock() {
  local target="$1" st out rc=0
  st="$(pw_state "${target}")"
  if [[ "${st}" == "P" ]]; then
    log "用户 ${target} 密码已处于可用状态（passwd -S = P），无需解锁"
    return 0
  fi
  if [[ "${st}" == "NP" ]]; then
    warn "用户 ${target} 当前为空密码状态（NP），请先使用手动输入或随机密码设置密码"
    return 0
  fi
  if ! ask_yesno "确认执行 passwd -u ${target} 解锁密码？" n; then
    log "已取消解锁密码"
    return 0
  fi
  out="$(passwd -u "${target}" 2>&1)" || rc=$?
  if (( rc != 0 )); then
    die_action "解锁密码失败（passwd -u 退出码 ${rc}）：${out:-无输出}"
    return 1
  fi
  st="$(pw_state "${target}")"
  if [[ "${st}" == "L" ]]; then
    die_action "passwd -u 返回 0，但 passwd -S 仍为 L"
    return 1
  fi
  log "已解锁 ${target} 密码（当前 passwd -S = ${st}）"
  return 0
}

user_do_password() {   # 标准初始化第 4 步直接调用：为 ADMIN_USER 设置密码
  local op
  need_admin || return 1
  ui_item 1 "自己输入（转发 passwd）"
  ui_item 2 "生成随机密码（22 位，仅显示一次）"
  ui_quit "取消"
  ask_menu "选择" 2 "取消"
  op="${UI_REPLY}"
  [[ "${op}" == "0" ]] && { warn "已取消设置密码"; return 1; }
  if [[ "${op}" == "2" ]]; then
    _user_pw_random "${ADMIN_USER}"
  else
    _user_pw_manual "${ADMIN_USER}"
  fi
}

user_do_password_menu() {   # 菜单 4 项 2：支持当前管理用户 / root，及设密 / 锁 / 解锁
  local target="" op pw_t
  ui_box_top "密码与锁定管理"
  ui_box_line "${C_D}提示：Linux 仅在 /etc/shadow 保存密码单向哈希，无法反查明文密码。${C_0}"
  ui_box_sec "选择操作对象"
  if [[ -n "${ADMIN_USER}" ]] && user_exists "${ADMIN_USER}" && user_is_nonroot "${ADMIN_USER}"; then
    ui_box_item 1 "当前管理用户：${ADMIN_USER}（passwd -S = $(pw_state "${ADMIN_USER}")）"
  else
    ui_box_item 1 "先选择 / 新建普通用户"
  fi
  ui_box_item 2 "root（passwd -S = $(pw_state root)）"
  ui_box_quit "取消"
  ui_box_end
  ask_menu "选择操作对象" 2
  case "${UI_REPLY}" in
    0) return 0 ;;
    1)
      if [[ -n "${ADMIN_USER}" ]] && user_exists "${ADMIN_USER}" && user_is_nonroot "${ADMIN_USER}"; then
        target="${ADMIN_USER}"
      else
        user_do_switch || return 0
        if [[ -n "${ADMIN_USER}" ]] && user_exists "${ADMIN_USER}" && user_is_nonroot "${ADMIN_USER}"; then
          target="${ADMIN_USER}"
        else
          return 0
        fi
      fi
      ;;
    2) target="root" ;;
  esac
  user_exists "${target}" || { die_action "用户 ${target} 不存在"; return 1; }
  pw_t="$(pw_state "${target}")"
  ui_box_top "密码操作 · ${target}"
  ui_box_kv "密码状态" "passwd -S = ${pw_t}"
  ui_box_sec "操作"
  ui_box_item 1 "手动输入设置 / 修改密码（转发 passwd）"
  ui_box_item 2 "生成 22 位随机密码（仅显示一次）"
  ui_box_item 3 "锁定密码（passwd -l）"
  ui_box_item 4 "解锁密码（passwd -u）"
  ui_box_quit "取消"
  ui_box_end
  ask_menu "选择密码操作" 4
  op="${UI_REPLY}"
  case "${op}" in
    0) return 0 ;;
    1) _user_pw_manual "${target}" ;;
    2) _user_pw_random "${target}" ;;
    3) _user_pw_lock "${target}" ;;
    4) _user_pw_unlock "${target}" ;;
  esac
}

gen_random_pw() {
  # 22 位随机密码（大小写+数字）；openssl 不可用时退回 /dev/urandom
  if command -v openssl >/dev/null 2>&1; then
    openssl rand -base64 24 | tr -dc 'A-Za-z0-9' | cut -c1-22
  else
    # 不能写 `tr -dc ... < /dev/urandom | head -c 22`：head 读够就退出，tr 收到 SIGPIPE（141），
    # 在 set -o pipefail 下 `pw="$(gen_random_pw)"` 赋值失败 → set -e 直接中止脚本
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
  u="${ADMIN_USER}"
  f="${SUDOERS_D_DIR}/${u}"
  st="$(sudo_state "${u}")"
  if [[ "${mode}" == "enable" ]]; then
    case "${st}" in
      unknown) warn "无法查询 ${u} 的 sudo 有效权限（sudo -l 失败），拒绝开启"; return 1 ;;
      yes)     log "sudo 免密：已开启（已满足）"; return 0 ;;
      *)       new="yes" ;;
    esac
  else
    case "${st}" in
      unknown) warn "无法查询 ${u} 的 sudo 有效权限（sudo -l 失败），拒绝切换"; return 1 ;;
      yes) new="no" ;;
      *)   new="yes" ;;
    esac
    log "sudo 免密当前有效状态：${st}（本项目管理的文件：${f}）"
    if ! ask_yesno "把 sudo 免密从 ${st} 切换为 ${new}？" n; then return 0; fi
  fi
  if [[ "${new}" == "yes" ]]; then
    backup_file "${f}" >/dev/null || true
    if ! printf '%s ALL=(ALL) NOPASSWD: ALL\n' "${u}" > "${f}"; then
      die_action "写入 ${f} 失败（检查 ${SUDOERS_D_DIR} 是否可写、磁盘是否只读）"
      return 1
    fi
    if ! { chmod 0440 "${f}" && chown root:root "${f}" && visudo -c >/dev/null 2>&1; }; then
      rm -f "${f}"
      die_action "sudoers 校验失败（权限或语法），已删除 ${f}；请勿破坏 sudo"
      return 1
    fi
    st="$(sudo_state "${u}")"
    if [[ "${st}" != "yes" ]]; then
      die_action "已写入 ${f} 但 sudo -l 仍显示 NOPASSWD 未生效（${st}）：确认 /etc/sudoers 里 includedir 未被注释"
      return 1
    fi
    log "已开启免密并通过 sudo -l 确认：${f}"
  else
    if [[ -f "${f}" ]]; then
      backup_file "${f}" >/dev/null || true
      rm -f "${f}"
      if ! visudo -c >/dev/null 2>&1; then
        die_action "删除 ${f} 后 sudoers 校验失败，请立即检查 ${SUDOERS_D_DIR}/"
        return 1
      fi
      log "已删除本项目管理的 ${f}"
    else
      log "本项目未管理 ${f}（免密可能来自其他 sudoers 规则），不删除其他文件"
    fi
    st="$(sudo_state "${u}")"
    if [[ "${st}" == "yes" ]]; then
      warn "重新查询后 ${u} 的 NOPASSWD 仍然有效：其他 sudoers 规则仍在放行免密（本程序未改动它们）"
    elif [[ "${st}" == "unknown" ]]; then
      warn "重新查询 sudo 权限失败，无法确认免密是否已关闭，请手动核对 sudoers"
    else
      log "重新查询确认：${u} 已无 NOPASSWD 免密"
    fi
  fi
  return 0
}

user_do_sudo_group() {
  local u out rc=0
  need_admin || return 1
  u="${ADMIN_USER}"
  user_is_nonroot "${u}" || { die_action "拒绝修改非普通用户 ${u} 的 sudo 组"; return 1; }
  if user_in_sudo_group "${u}"; then
    if is_sole_allowusers_nonroot "${u}"; then
      die_action "硬拦截：${u} 是 sshd AllowUsers 中唯一的非 root 管理员，禁止移出 sudo 组（否则将失去特权管理能力）"
      return 1
    fi
    if ! ask_yesno "当前 ${u} 在 sudo 组中，确认移出 sudo 组？" n; then
      return 0
    fi
    if command -v gpasswd >/dev/null 2>&1; then
      out="$(gpasswd -d "${u}" sudo 2>&1)" || rc=$?
    elif command -v deluser >/dev/null 2>&1; then
      out="$(deluser "${u}" sudo 2>&1)" || rc=$?
    else
      die_action "未找到 gpasswd 或 deluser 命令，无法移出 sudo 组"
      return 1
    fi
    if (( rc != 0 )); then
      die_action "将 ${u} 移出 sudo 组失败（退出码 ${rc}）：${out:-无输出}"
      return 1
    fi
    if user_in_sudo_group "${u}"; then
      die_action "移出命令返回 0，但复查 ${u} 仍在 sudo 组中"
      return 1
    fi
    log "已将 ${u} 移出 sudo 组"
    if [[ "$(sudo_state "${u}")" == "yes" ]]; then
      warn "注意：${u} 当前仍存在有效的 NOPASSWD 免密规则（如 ${SUDOERS_D_DIR}/${u}）"
    fi
  else
    if ! ask_yesno "当前 ${u} 不在 sudo 组中，确认加入 sudo 组？" y; then
      return 0
    fi
    out="$(usermod -aG sudo "${u}" 2>&1)" || rc=$?
    if (( rc != 0 )); then
      die_action "将 ${u} 加入 sudo 组失败（退出码 ${rc}）：${out:-无输出}"
      return 1
    fi
    if ! user_in_sudo_group "${u}"; then
      die_action "usermod 返回 0，但复查 ${u} 仍不在 sudo 组中"
      return 1
    fi
    log "已将 ${u} 加入 sudo 组"
  fi
  return 0
}

user_do_sudo_menu() {   # 菜单 4 项 3：sudo 组与 NOPASSWD 免密管理
  local u grp_badge nopw_st nopw_badge
  need_admin || return 1
  u="${ADMIN_USER}"
  if user_in_sudo_group "${u}"; then
    grp_badge="$(ui_badge ok "在 sudo 组")"
  else
    grp_badge="$(ui_badge none "不在 sudo 组")"
  fi
  nopw_st="$(sudo_state "${u}")"
  case "${nopw_st}" in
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

user_do_key_add() {
  local line added=0 ak
  local -a newl=()
  need_admin || return 1
  printf '粘贴公钥（每行一个，输入空行结束）：\n'
  while IFS= read -r line; do
    line="${line%$'\r'}"
    [[ -z "${line}" ]] && break
    if ! v_pubkey "${line}" >/dev/null 2>&1; then
      warn "跳过非法公钥行：${line:0:40}"
      continue
    fi
    newl+=("${line}")
  done
  if (( ${#newl[@]} == 0 )); then
    log "没有新增公钥（输入为空或全部非法）"
    return 0
  fi
  ak="$(ak_path)"
  [[ -n "${ak}" ]] || { die_action "无法解析 ${ADMIN_USER} 的主目录"; return 1; }
  AK_LINES=()
  if [[ -f "${ak}" ]]; then
    mapfile -t AK_LINES < "${ak}"
  fi
  local k
  for k in "${newl[@]}"; do
    AK_LINES+=("${k}")
    added=$((added + 1))
  done
  if [[ -f "${ak}" ]]; then
    backup_file "${ak}" >/dev/null || true
  fi
  ak_write_lines || return 1
  local now
  now="$(ak_count)"
  log "已追加 ${added} 个公钥到 ${ak}（当前共 ${now} 把）"
  return 0
}

user_do_key_del() {
  local ak pick del i n=0
  local -a raw=() idx=()
  need_admin || return 1
  ak="$(ak_path)"
  [[ -n "${ak}" ]] || { die_action "无法解析 ${ADMIN_USER} 的主目录"; return 1; }
  if [[ ! -f "${ak}" ]]; then
    log "尚无 ${ak}"
    return 0
  fi
  mapfile -t raw < "${ak}"
  printf '当前 authorized_keys 中的行：\n'
  for i in "${!raw[@]}"; do
    [[ -n "${raw[i]}" ]] || continue
    idx+=("${i}")
    n=$((n + 1))
    printf '  %d) %s...%s\n' "${n}" "${raw[i]:0:32}" "${raw[i]: -16}"
  done
  if (( n == 0 )); then
    log "文件为空，无可删除的行"
    return 0
  fi
  while :; do
    read -rp "删除第几行？[1-${n}]（回车=取消）: " pick || die "输入中断"
    [[ -z "${pick}" ]] && return 0
    if [[ "${pick}" =~ ^[0-9]+$ ]] && (( 10#${pick} >= 1 && 10#${pick} <= n )); then break; fi
    warn "无效输入：请输入 1-${n}"
  done
  del="${idx[10#${pick} - 1]}"
  printf '将删除：%s\n' "${raw[del]}"
  if ! ask_yesno "确认删除这一行？" n; then return 0; fi
  AK_LINES=()
  for i in "${!raw[@]}"; do
    [[ "${i}" == "${del}" ]] && continue
    AK_LINES+=("${raw[i]}")
  done
  backup_file "${ak}" >/dev/null || true
  ak_write_lines || return 1
  log "已删除 1 行，其余行与权限保持不变（当前 $(ak_count) 把）"
  return 0
}

user_do_switch() {
  local u previous="${ADMIN_USER}"
  select_admin_user --allow-new || return 0
  u="${ADMIN_USER}"
  if user_exists "${u}"; then
    log "用户 ${u} 已存在，切换为管理目标"
  else
    if ! ask_yesno "用户 ${u} 不存在，确认创建普通用户？" y; then
      ADMIN_USER="${previous}"
      return 0
    fi
    if ! add_nonroot_user "${u}"; then
      ADMIN_USER="${previous}"
      die_action "创建用户 ${u} 失败（见上方 adduser 输出）"
      return 1
    fi
    if ! user_exists "${u}"; then
      ADMIN_USER="${previous}"
      die_action "adduser 返回成功但 ${u} 仍不存在，未切换管理目标"
      return 1
    fi
    if ask_yesno "将 ${u} 加入 sudo 组？" y; then
      if ! usermod -aG sudo "${u}"; then
        ADMIN_USER="${previous}"
        die_action "用户 ${u} 已创建，但加入 sudo 组失败；请手动 usermod -aG sudo ${u}"
        return 1
      fi
      log "已创建 ${u} 并加入 sudo 组"
    else
      log "已创建普通用户 ${u}（未加入 sudo 组）"
    fi
  fi
  ADMIN_USER="${u}"
  return 0
}


user_do_show_keys() {
  local ak
  ak="$(ak_path)"
  if [[ -z "${ak}" || ! -f "${ak}" ]]; then
    log "尚无 ${ak:-authorized_keys}"
    return 0
  fi
  printf '%s── %s ──%s\n' "${C_D}" "${ak}" "${C_0}"
  local line i=0
  while IFS= read -r line; do
    [[ -n "${line}" ]] || continue
    i=$((i + 1))
    printf '  %d) %s\n' "${i}" "${line}"
  done < "${ak}"
  printf '%s' "${C_D}"
  ls -l "${ak}" 2>/dev/null || true
  printf '%s' "${C_0}"
  return 0
}

_pad_col() {
  local s="$1" target_w="$2" pad
  _disp_w "${s}"
  pad=$(( target_w - DW ))
  (( pad < 1 )) && pad=1
  printf '%s%*s' "${s}" "${pad}" ''
}

_user_allowusers_col() {
  local u="$1" eff="$2" matched
  if [[ -z "${eff}" ]]; then
    printf '未知'
  elif ! ssh_allowusers_has_directive "${eff}"; then
    printf '未限制'
  else
    matched="$(user_allowusers_matched_tokens "${u}" "${eff}")"
    if [[ -n "${matched}" ]]; then
      if [[ "${matched}" == "${u}" ]]; then
        printf '允许'
      else
        printf '允许(%s)' "${matched}"
      fi
    else
      printf '未列入'
    fi
  fi
}

_user_sess_count() {
  local u="$1" who_out="$2" n
  if ! command -v who >/dev/null 2>&1; then
    printf '?'
    return 0
  fi
  [[ -n "${who_out}" ]] || { printf '0'; return 0; }
  n="$(awk -v u="${u}" '$1==u{c++} END{print c+0}' <<<"${who_out}")" || true
  printf '%s' "${n:-0}"
}

_user_proc_count() {
  local u="$1" out="" n
  if command -v pgrep >/dev/null 2>&1; then
    out="$(pgrep -u "${u}" 2>/dev/null | tr -d '\r')" || true
    [[ -n "${out}" ]] || { printf '0'; return 0; }
    n="$(grep -c '[^[:space:]]' <<<"${out}" || true)"
    printf '%s' "${n:-0}"
    return 0
  fi
  if command -v ps >/dev/null 2>&1; then
    out="$(ps -u "${u}" -o pid= 2>/dev/null | tr -d '\r')" || true
    [[ -n "${out}" ]] || { printf '0'; return 0; }
    n="$(grep -c '[^[:space:]]' <<<"${out}" || true)"
    printf '%s' "${n:-0}"
    return 0
  fi
  printf '?'
}

user_do_overview() {   # 菜单 4 项 7：只读查看系统用户总览
  local eff who_out u uid grp_s pw pw_s nopw_s keys_s au_s sess_n proc_n act_s
  local -a users=() humans=()
  eff="$(ssh_eff)"
  if command -v who >/dev/null 2>&1; then
    who_out="$(who 2>/dev/null | tr -d '\r')" || true
  else
    who_out=""
  fi
  if user_exists root; then
    users+=("root")
  fi
  mapfile -t humans < <(human_users | LC_ALL=C sort)
  for u in "${humans[@]}"; do
    [[ -n "${u}" && "${u}" != "root" ]] && users+=("${u}")
  done
  printf '%s── 系统用户总览（只读） ──%s\n' "${C_B}" "${C_0}"
  if (( ${#users[@]} == 0 )); then
    log "未发现 root 或可登录普通用户"
    return 0
  fi
  printf '  %s%s%s%s%s%s%s%s\n' \
    "$(_pad_col "用户名" 14)" \
    "$(_pad_col "UID" 7)" \
    "$(_pad_col "sudo组" 8)" \
    "$(_pad_col "密码" 10)" \
    "$(_pad_col "免密" 6)" \
    "$(_pad_col "公钥" 7)" \
    "$(_pad_col "AllowUsers" 16)" \
    "会话/进程"
  for u in "${users[@]}"; do
    uid="$(id -u "${u}" 2>/dev/null || printf '?')"
    if [[ "${uid}" == "0" ]]; then
      grp_s="UID0"
      nopw_s="UID0"
    else
      if user_in_sudo_group "${u}"; then grp_s="是"; else grp_s="否"; fi
      case "$(sudo_state "${u}")" in
        yes) nopw_s="开" ;;
        no)  nopw_s="关" ;;
        *)   nopw_s="未知" ;;
      esac
    fi
    pw="$(pw_state "${u}")"
    case "${pw}" in
      P)  pw_s="已设(P)" ;;
      L)  pw_s="锁定(L)" ;;
      NP) pw_s="空(NP)" ;;
      *)  pw_s="${pw}" ;;
    esac
    keys_s="$(user_ak_count "${u}")把"
    au_s="$(_user_allowusers_col "${u}" "${eff}")"
    sess_n="$(_user_sess_count "${u}" "${who_out}")"
    proc_n="$(_user_proc_count "${u}")"
    act_s="${sess_n}会话/${proc_n}进程"
    printf '  %s%s%s%s%s%s%s%s\n' \
      "$(_pad_col "${u}" 14)" \
      "$(_pad_col "${uid}" 7)" \
      "$(_pad_col "${grp_s}" 8)" \
      "$(_pad_col "${pw_s}" 10)" \
      "$(_pad_col "${nopw_s}" 6)" \
      "$(_pad_col "${keys_s}" 7)" \
      "$(_pad_col "${au_s}" 16)" \
      "${act_s}"
  done
  printf '\n  %s注：Linux 仅在 /etc/shadow 保存密码单向哈希，无法反查明文密码（P=已设密码，L=已锁定，NP=空密码）。%s\n' "${C_D}" "${C_0}"
  return 0
}

user_do_delete() {   # 菜单 4 项 8：高危删除普通用户（含三道 fail-closed 硬拦截）
  local target uid eff pids proc_detail confirm_u="" rm_home=0 in_allowusers=0 sudoers_f del_out="" del_rc=0
  local -a cands=()
  mapfile -t cands < <(human_users | LC_ALL=C sort)
  if (( ${#cands[@]} == 0 )); then
    log "当前无可删除的可登录普通用户（已排除 root 与 UID < 1000 系统账号）"
    return 0
  fi
  printf '%s可删除的普通用户（已排除 root 与 UID < 1000 系统账号）：%s\n' "${C_B}" "${C_0}"
  local i=1 c
  for c in "${cands[@]}"; do
    printf '  %d) %s (UID %s)\n' "${i}" "${c}" "$(id -u "${c}" 2>/dev/null || printf '?')"
    i=$((i + 1))
  done
  ui_quit
  ask_menu "选择要删除的普通用户" "${#cands[@]}" "取消"
  [[ "${UI_REPLY}" == "0" ]] && return 0
  target="${cands[UI_REPLY - 1]}"

  user_exists "${target}" || { die_action "用户 ${target} 不存在"; return 1; }
  uid="$(id -u "${target}" 2>/dev/null || true)"
  if [[ ! "${uid}" =~ ^[0-9]+$ ]] || (( uid < 1000 || uid >= 60000 )) || [[ "${target}" == "root" ]]; then
    die_action "硬拦截：仅允许删除 UID 1000-59999 的普通用户（拒绝操作 ${target}）"
    return 1
  fi

  # 硬拦截 1：禁止删除当前登录操作用户
  if is_current_operator_user "${target}"; then
    die_action "硬拦截：禁止删除当前登录操作用户 ${target}（SUDO_USER / logname / who 命中）"
    return 1
  fi

  # 硬拦截 2：禁止删除 AllowUsers 中唯一的非 root 用户
  eff="$(ssh_eff)"
  if is_sole_allowusers_nonroot "${target}" "${eff}"; then
    die_action "硬拦截：${target} 是 sshd AllowUsers 中唯一的非 root 用户，禁止删除（请先添加并验证其他管理员）"
    return 1
  fi

  # 硬拦截 3：sshd -T 失败且全机仅剩这 1 个可登录普通用户
  if [[ -z "${eff}" ]] && (( ${#cands[@]} <= 1 )); then
    die_action "硬拦截：sshd -T 读取失败且全机仅剩 ${target} 1 个可登录普通用户，拒绝删除（防锁死）"
    return 1
  fi

  # 检查活跃进程
  if command -v pgrep >/dev/null 2>&1; then
    pids="$(pgrep -u "${target}" 2>/dev/null | tr -d '\r')" || true
    if [[ -n "${pids}" ]]; then
      warn "检测到用户 ${target} 当前存在活跃进程："
      proc_detail="$(ps -u "${target}" -o pid=,comm=,args= 2>/dev/null | tr -d '\r')" || true
      if [[ -n "${proc_detail}" ]]; then
        printf '%s\n' "${proc_detail}"
      else
        printf '%s\n' "${pids}"
      fi
      if ! ask_yesno "该用户仍有活跃进程，确认继续删除 ${target}？" n; then
        log "已取消删除 ${target}"
        return 0
      fi
    fi
  fi

  read -rp "高危操作：输入目标用户名 ${target} 全拼以确认删除（回车=取消）: " confirm_u || die "输入中断"
  if [[ "${confirm_u}" != "${target}" ]]; then
    log "用户名不匹配，已取消删除 ${target}"
    return 0
  fi

  if ask_yesno "同时删除 ${target} 的主目录（默认保留）？" n; then
    rm_home=1
  fi

  if user_in_allowusers "${target}" "${eff}"; then
    in_allowusers=1
  fi

  sudoers_f="${SUDOERS_D_DIR}/${target}"
  if [[ -f "${sudoers_f}" ]]; then
    backup_file "${sudoers_f}" >/dev/null || { die_action "备份 ${sudoers_f} 失败，已中止删除"; return 1; }
    if ! rm -f -- "${sudoers_f}"; then
      die_action "删除 ${sudoers_f} 失败，已中止删除用户"
      return 1
    fi
    if ! visudo -c >/dev/null 2>&1; then
      die_action "删除 ${sudoers_f} 后 visudo -c 校验失败，已中止删除用户；备份位于 ${BK_ROOT}/"
      return 1
    fi
    log "已备份并清理 ${sudoers_f}（visudo -c 通过）"
  fi

  if command -v deluser >/dev/null 2>&1; then
    if (( rm_home )); then
      del_out="$(deluser --remove-home "${target}" 2>&1)" || del_rc=$?
    else
      del_out="$(deluser "${target}" 2>&1)" || del_rc=$?
    fi
  elif command -v userdel >/dev/null 2>&1; then
    if (( rm_home )); then
      del_out="$(userdel -r "${target}" 2>&1)" || del_rc=$?
    else
      del_out="$(userdel "${target}" 2>&1)" || del_rc=$?
    fi
  else
    die_action "未找到 deluser 或 userdel 命令，无法删除用户"
    return 1
  fi
  if (( del_rc != 0 )); then
    die_action "删除用户 ${target} 失败（退出码 ${del_rc}）：${del_out:-无输出}"
    return 1
  fi
  if user_exists "${target}"; then
    die_action "删除命令返回 0，但用户 ${target} 仍存在"
    return 1
  fi
  if (( rm_home )); then
    log "已删除用户 ${target} 及其主目录"
  else
    log "已删除用户 ${target}（主目录已保留）"
  fi

  if [[ "${ADMIN_USER}" == "${target}" ]]; then
    ADMIN_USER=""
    auto_detect_admin
  fi
  if (( in_allowusers )); then
    warn "提示：${target} 仍在 sshd AllowUsers 白名单中（本菜单不自动修改 sshd 配置）；请前往主菜单 5 重新应用 SSH 加固以清理白名单。"
  fi
  return 0
}

ensure_user_target() {
  if [[ -n "${ADMIN_USER}" ]] && user_exists "${ADMIN_USER}" && user_is_nonroot "${ADMIN_USER}"; then
    return 0
  fi
  user_do_switch || return 1
  need_admin
}

user_run_with_admin() {
  local fn="$1"
  ensure_user_target || return 0
  "${fn}"
}

user_menu() {
  local pw sudo_st keys eff matched title_tag
  local st_pw st_grp st_sudo st_key st_au
  auto_detect_admin
  while :; do
    if [[ -n "${ADMIN_USER}" ]] && user_exists "${ADMIN_USER}"; then
      pw="$(pw_state "${ADMIN_USER}")"
      sudo_st="$(sudo_state "${ADMIN_USER}")"
      keys="$(ak_count)"
      eff="$(ssh_eff)"
      title_tag="${C_G}${ADMIN_USER}${C_0}"
    elif [[ -n "${ADMIN_USER}" ]]; then
      pw=""; sudo_st=""; keys=""; eff=""
      title_tag="${C_Y}${ADMIN_USER}（不存在）${C_0}"
    else
      pw=""; sudo_st=""; keys=""; eff=""
      title_tag="${C_Y}未指定${C_0}"
    fi

    scr_clear
    ui_box_top "用户、密码、sudo 与密钥 · ${title_tag}"
    ui_box_sec "当前目标状态"
    if [[ -z "${ADMIN_USER}" ]] || ! user_exists "${ADMIN_USER}"; then
      st_pw="$(ui_badge none "—（先选 1 指定或执行操作时选择）")"
      ui_box_kv "登录密码"   "${st_pw}"
      ui_box_kv "sudo 组"    "${st_pw}"
      ui_box_kv "sudo 免密"  "${st_pw}"
      ui_box_kv "公钥"       "${st_pw}"
      ui_box_kv "AllowUsers" "${st_pw}"
    else
      case "${pw}" in
        P)  st_pw="$(ui_badge ok "已设置")" ;;
        L)  st_pw="$(ui_badge warn "已锁定（L）")" ;;
        NP) st_pw="$(ui_badge warn "未设置（NP）")" ;;
        *)  st_pw="$(ui_badge none "${pw}")" ;;
      esac
      if user_in_sudo_group "${ADMIN_USER}"; then
        st_grp="$(ui_badge ok "在 sudo 组")"
      else
        st_grp="$(ui_badge none "不在 sudo 组")"
      fi
      case "${sudo_st}" in
        yes) st_sudo="$(ui_badge ok "开（NOPASSWD 生效）")" ;;
        no)  st_sudo="$(ui_badge none "关（需密码）")" ;;
        *)   st_sudo="$(ui_badge warn "未知（sudo -l 查询失败）")" ;;
      esac
      if [[ "${keys}" -gt 0 ]]; then
        st_key="$(ui_badge ok "${keys} 把")"
      else
        st_key="$(ui_badge warn "0 把")"
      fi
      if [[ -z "${eff}" ]]; then
        st_au="$(ui_badge warn "未知（sshd -T 失败）")"
      elif ! ssh_allowusers_has_directive "${eff}"; then
        st_au="$(ui_badge none "未限制（未配置 AllowUsers）")"
      else
        matched="$(user_allowusers_matched_tokens "${ADMIN_USER}" "${eff}")"
        if [[ -n "${matched}" ]]; then
          st_au="$(ui_badge ok "命中（${matched}）")"
        else
          st_au="$(ui_badge warn "未命中（不在白名单）")"
        fi
      fi
      ui_box_kv "登录密码"   "${st_pw}"
      ui_box_kv "sudo 组"    "${st_grp}"
      ui_box_kv "sudo 免密"  "${st_sudo}"
      ui_box_kv "公钥"       "${st_key}"
      ui_box_kv "AllowUsers" "${st_au}"
    fi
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
  # cloud-init 常见：drop-in 覆盖项。sshd 配置先出现者优先，01- 之前的文件会压过本项目配置
  local f
  [[ -d "${SSHD_D}" ]] || return 0
  for f in "${SSHD_D}"/*.conf; do
    [[ -f "${f}" ]] || continue
    [[ "${f}" == "${HARD}" ]] && continue
    if grep -q '^PasswordAuthentication' "${f}" 2>/dev/null; then
      if [[ "${f}" < "${HARD}" ]]; then
        warn "警告：${f} 排序在 01- 之前且含 PasswordAuthentication，会压过本程序的配置。"
      else
        warn "提示：${f} 含 PasswordAuthentication，但排序在 01- 之后，被 01- 压住、不会生效。"
      fi
    fi
  done
  return 0
}

sshd_allowusers_tokens() {   # 从 sshd -T 提取存在的非 root AllowUsers 列表（空格分隔）
  local eff raw tok u
  local -a out=()
  eff="$(ssh_eff)"
  [[ -n "${eff}" ]] || return 0
  raw="$(awk 'tolower($1)=="allowusers"{for(i=2;i<=NF;i++) print $i}' <<<"${eff}")"
  while IFS= read -r tok; do
    [[ -n "${tok}" ]] || continue
    u="${tok%%@*}"
    [[ -n "${u}" && "${u}" != "root" ]] || continue
    user_exists "${u}" || continue
    out+=("${tok}")
  done <<< "${raw}"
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
  if [[ -n "${existing_au}" ]]; then
    read -ra au_arr <<< "${existing_au}"
  fi
  if (( ${#au_arr[@]} >= 2 )); then
    if ask_yesno "检测到当前 sshd 已配置多个非 root AllowUsers（${existing_au}），沿用该白名单？" y; then
      HARDEN_ALLOWUSERS="${existing_au}"
      return 0
    fi
  fi
  if [[ -z "${ADMIN_USER}" ]] || ! user_exists "${ADMIN_USER}" || ! user_is_nonroot "${ADMIN_USER}"; then
    resolve_admin_user || true
  fi
  need_admin || return 1
  if ! getent passwd "${ADMIN_USER}" >/dev/null 2>&1; then
    die_action "系统用户 ${ADMIN_USER} 不存在。AllowUsers 写它会让所有账号（含当前会话）下次登录被拒"
    return 1
  fi
  if ! user_is_nonroot "${ADMIN_USER}"; then
    die_action "SSH 加固必须使用非 root 管理员账号（UID 0 禁止）"
    return 1
  fi
  HARDEN_ALLOWUSERS="${ADMIN_USER}"
  return 0
}

ufw_precheck() {   # ufw_precheck <当前端口> <目标端口>：UFW active 时强制检查放行；否则要求显式确认外部防火墙
  local cur="$1" target="$2" st
  if command -v ufw >/dev/null 2>&1; then
    fw_refresh
    st="$(fw_state)"
  else
    st="未安装"
  fi
  if [[ "${st}" == "active" ]]; then
    if ! fw_has_rule "${target}/tcp"; then
      die_action "ufw 已启用但未放行 ${target}/tcp。请先用本菜单 2 放行（铁律：UFW 先于 sshd）"
      return 1
    fi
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
  if ! ask_yesno "确认已在云安全组或其他防火墙放行 ${target}/tcp，继续 SSH 加固？" n; then
    warn "已取消：请先放行目标端口或启用 UFW 后再加固"
    return 1
  fi
  return 0
}

ssh_harden_restore_hard() {
  local existed="$1" bak="$2"
  if (( existed )) && [[ -n "${bak}" && -f "${bak}/01-hardening.conf" ]]; then
    cp -a "${bak}/01-hardening.conf" "${HARD}" 2>/dev/null || true
  elif (( ! existed )); then
    rm -f -- "${HARD}"
  fi
}

ssh_harden() {   # ssh_harden <目标端口>：写 drop-in + 双闸门；成功 0，拒绝 1
  local target="$1" cur actual listening ports migration=0 HARDEN_ALLOWUSERS="" eff_now login_hint_user gate1_prompt
  local hard_existed=0 prev_bak="" port_listening=1
  [[ -f "${SSHD_CFG}" ]] || { die_action "未找到 ${SSHD_CFG}"; return 1; }
  grep -qiE '^[[:space:]]*Include[[:space:]]' "${SSHD_CFG}" || \
    { die_action "需先在 sshd_config 启用 Include drop-in（本流程依赖 drop-in 覆盖）"; return 1; }
  resolve_harden_allowusers || return 1

  # 旧端口：写 drop-in 之前读到的实际监听端口，只保存在本次流程变量里
  cur="$(sshd_port)"
  if [[ -z "${cur}" ]]; then
    die_action "无法读取 sshd 当前端口（sshd -T 失败）。手动跑 sshd -T 看报错（常见：/run/sshd 缺失，mkdir -p /run/sshd）"
    return 1
  fi
  [[ "${cur}" != "${target}" ]] && migration=1
  if (( migration == 1 )); then
    log "端口迁移：sshd 当前 ${cur} → 目标 ${target}"
  else
    log "sshd 已在端口 ${target}：只重写加固配置，无端口迁移"
  fi

  ufw_precheck "${cur}" "${target}" || return 1

  # 已达标就不重写、也不过闸门：原生配置已是目标状态时，重写只会多一次无意义备份
  local desired
  printf -v desired 'Port %s\nPermitRootLogin no\nPasswordAuthentication no\nPubkeyAuthentication yes\nAllowUsers %s\nMaxAuthTries 3' \
    "${target}" "${HARDEN_ALLOWUSERS}"
  eff_now="$(ssh_eff)"
  if command -v ss >/dev/null 2>&1; then
    ports="$(ss_listen_ports)"
    grep -qE "[:.]${target}$" <<<"${ports}" || port_listening=0
  fi
  if (( port_listening )) && [[ -f "${HARD}" ]] && [[ "$(cat "${HARD}")" == "${desired}" ]] \
     && grep -qx 'passwordauthentication no' <<<"${eff_now}" \
     && grep -qx 'permitrootlogin no' <<<"${eff_now}" \
     && grep -qx "port ${target}" <<<"${eff_now}" \
     && [[ "$(sshd_allowusers_raw "${eff_now}")" == "${HARDEN_ALLOWUSERS,,}" ]] \
     && grep -qx 'maxauthtries 3' <<<"${eff_now}"; then
    log "SSH 加固已满足：${HARD} 与 sshd -T 生效值均已达标，未重写配置、未重启 sshd"
    return 0
  fi
  do_scan_dropins

  if [[ -f "${HARD}" ]]; then
    hard_existed=1
    prev_bak="$(backup_file "${HARD}")" || true
  fi
  if ! printf '%s\n' "${desired}" > "${HARD}"; then
    ssh_harden_restore_hard "${hard_existed}" "${prev_bak}"
    die_action "写入 ${HARD} 失败"
    return 1
  fi

  # sshd -t 语法校验（失败即还原并退出，防止坏配置压死 ssh）
  if ! sshd -t; then
    ssh_harden_restore_hard "${hard_existed}" "${prev_bak}"
    die_action "sshd -t 校验失败，已还原 ${HARD}。可用备份目录核查：${BK_ROOT}/"
    return 1
  fi

  # sshd -T 验证实际生效值（端口、禁密码、禁 root 登录）
  local eff_after pwd_after root_after
  eff_after="$(ssh_eff)"
  actual="$(sshd_port "${eff_after}")"
  if [[ "${actual}" != "${target}" ]]; then
    ssh_harden_restore_hard "${hard_existed}" "${prev_bak}"
    die_action "sshd -T 实际端口 ${actual:-未知} != 期望 ${target}（已还原 ${HARD}）"
    warn "多半是 ${SSHD_D}/ 下的覆盖文件或 ${SSHD_CFG} 前置指令抢了优先权（先出现者优先）；请检查后重试"
    return 1
  fi
  pwd_after="$(eff_val "${eff_after}" passwordauthentication)"
  root_after="$(eff_val "${eff_after}" permitrootlogin)"
  if [[ "${pwd_after}" != "no" || "${root_after}" != "no" ]]; then
    ssh_harden_restore_hard "${hard_existed}" "${prev_bak}"
    die_action "sshd -T 生效策略未达标（PasswordAuthentication=${pwd_after}，PermitRootLogin=${root_after}，已还原 ${HARD}）"
    warn "多半是 ${SSHD_D}/ 中排序在 01- 之前的配置或 ${SSHD_CFG} 在 Include 之前已设置同名指令（先出现者优先）；请检查后重试"
    return 1
  fi
  log "sshd -T 确认：端口 ${actual}、禁密码/禁 root 生效、debug 通过"

  # 闸门一：密钥登录验证（铁律 2）
  if [[ "${HARDEN_ALLOWUSERS}" == *" "* ]]; then
    gate1_prompt="已确认白名单用户（${HARDEN_ALLOWUSERS}）均可通过密钥登录且具备 sudo 权限吗？"
  else
    gate1_prompt="已用新终端验证过 ${HARDEN_ALLOWUSERS%%@*} 的密钥登录吗？"
  fi
  if ! ask_yesno "${gate1_prompt}" n; then
    ssh_harden_restore_hard "${hard_existed}" "${prev_bak}"
    warn "先验证密钥登录再加固。已还原 ${HARD} 且未 reload ssh，当前 ssh 配置未变，可安全返回"
    return 1
  fi

  # Ubuntu 22.10+ 等默认用 ssh.socket 套接字激活：监听端口由 socket 单元决定，
  # sshd_config 的 Port 不生效（sshd -T 只读配置文件，会"骗人"）。统一转回标准
  # ssh.service 模式，让端口、AllowUsers 等策略真正生效。
  if systemctl is-enabled ssh.socket >/dev/null 2>&1 || systemctl is-active ssh.socket >/dev/null 2>&1; then
    log "检测到 ssh.socket 套接字激活，切换回标准 ssh.service 模式（否则新端口不生效）"
    if ! { systemctl disable --now ssh.socket && systemctl enable ssh.service; }; then
      die_action "切换 ssh.socket → ssh.service 失败，未重启 sshd（配置已写但未生效）"
      return 1
    fi
  fi
  systemctl restart ssh || { die_action "ssh 启动失败（sshd -t 已过，多为权限/服务名问题）；备份在 ${BK_ROOT}/"; return 1; }
  log "sshd 已生效：新端口 ${target}"

  # 自检：端口监听（systemctl restart 返回 ≠ 端口已绑定，轮询等待 bind 完成）
  if command -v ss >/dev/null 2>&1; then
    listening=0
    for _ in $(seq 1 10); do
      # 先取全量输出再匹配：grep -q 早退会让 ss 收 SIGPIPE，pipefail 下把成功误判为失败
      ports="$(ss_listen_ports)"
      if grep -qE "[:.]${target}$" <<<"${ports}"; then listening=1; break; fi
      sleep 0.3
    done
    if [[ "${listening}" -ne 1 ]]; then
      warn "3 秒内未见端口 ${target} 监听，请手动检查：ss -tlnp | grep ${target}"
    fi
  fi

  login_hint_user="${ADMIN_USER:-${HARDEN_ALLOWUSERS%% *}}"
  login_hint_user="${login_hint_user%%@*}"
  printf '\n'
  log "保持【本会话】不断开！请操作："
  log "  1) 新开终端：ssh -p ${target} ${login_hint_user}@<host>  —— 必须密钥登录成功且 root 被拒"
  if (( migration == 1 )); then
    log "  2) 同步云平台安全组：关 ${cur}、开 ${target}（只能你手动做）"
  else
    log "  2) 确认云平台安全组已放行 ${target}（若已启用 ufw 则本机 ufw 已放行）"
  fi
  printf '\n'

  # 闸门二：新终端验证（铁律 3）
  if ! ask_yesno "新终端已用新端口成功登录？" n; then
    warn "未确认新端口可用。当前 ${cur}/tcp 放行规则保持不动以保旧会话可回退。"
    warn "恢复指引：若已锁死，用云控制台/VNC 登录后还原 ${BK_ROOT}/ 下备份，再 systemctl reload ssh"
    return 1
  fi
  if (( migration == 1 )) && command -v ufw >/dev/null 2>&1; then
    fw_refresh
    if [[ "$(fw_state)" == "active" ]] && fw_has_rule "${cur}/tcp"; then
      if ufw delete allow "${cur}/tcp"; then
        log "已移除 ${cur}/tcp 临时放行规则（ufw）"
      else
        warn "删除 ${cur}/tcp 规则失败，请手动执行：ufw delete allow ${cur}/tcp"
      fi
    fi
  fi
  printf '\n'
  log "SSH 加固完成。提醒：云安全组（或外部防火墙）若仍放行 ${cur}，请手动关闭。"
  log "云厂商预置用户（如 ubuntu/admin）若不在 AllowUsers 内已被屏蔽；确认不用可手动删除。"
  return 0
}

fw_allow_business_port() {   # fw_allow_business_port <端口>：放行 tcp；每次先刷新规则快照，已存在则不重复添加
  local p="$1"
  fw_refresh
  if fw_has_rule "${p}/tcp"; then
    log "已存在 ${p}/tcp 放行规则（未重复添加）"
    return 0
  fi
  ufw allow "${p}/tcp" || { die_action "放行业务端口 ${p}/tcp 失败"; return 1; }
  log "已放行 ${p}/tcp"
  return 0
}

fw_prepare_for_ssh() {   # fw_prepare_for_ssh <当前端口> <目标端口>
  local cur="$1" target="$2" p ports fresh=0
  command -v ufw >/dev/null 2>&1 || { die_action "未找到 ufw，请先安装基础工具（菜单 2）"; return 1; }
  fw_refresh
  if [[ "$(fw_state)" != "active" ]]; then
    fresh=1
    log "配置 UFW：默认拒绝入站，允许出站"
    ufw default deny incoming || { die_action "设置 ufw 默认入站策略失败"; return 1; }
    ufw default allow outgoing || { die_action "设置 ufw 默认出站策略失败"; return 1; }
  fi
  if [[ "${cur}" != "${target}" ]] && ! fw_has_rule "${cur}/tcp"; then
    ufw allow "${cur}/tcp" || { die_action "放行当前 SSH 端口 ${cur}/tcp 失败"; return 1; }
    fw_refresh
    log "已临时放行当前 SSH 端口 ${cur}/tcp（迁移期间保退路，闸门二确认后才删除）"
  fi
  if ! fw_has_rule "${target}/tcp"; then
    ufw allow "${target}/tcp" || { die_action "放行目标 SSH 端口 ${target}/tcp 失败"; return 1; }
    fw_refresh
    log "已放行目标 SSH 端口 ${target}/tcp"
  fi
  # 业务端口只在首次初始化（ufw 尚未启用）时询问一次；后续运行不按任何清单收敛，
  # 现存规则由「UFW 与 SSH」菜单直接查看与增删。
  if (( fresh )); then
    if ask_yesno "放行 80/443（HTTP/HTTPS，仅 tcp）？" n; then
      fw_allow_business_port 80 || return 1
      fw_allow_business_port 443 || return 1
    else
      log "不放行 80/443"
    fi
    if ! ports="$(ask_input_opt "还需放行的端口 逗号分隔，仅 tcp，例如 8080,8443" v_ports_list "不放行")"; then
      die_action "未取得端口列表，已停止 UFW 配置（可回菜单 5 手动添加）"
      return 1
    fi
    for p in ${ports//,/ }; do
      [[ -n "${p}" ]] || continue
      fw_allow_business_port "${p}" || return 1
    done
  else
    log "ufw 已启用：不询问业务端口，现有规则保持不变（可在菜单 5 中直接增删）"
  fi
  fw_refresh
  # 铁律：确认目标端口已放行才允许启用防火墙
  # 顺序不能反：若规则真缺失，先 enable 会当场切断当前 SSH 会话，报错信息都送不到用户手里
  if ! fw_has_rule "${target}/tcp"; then
    die_action "ufw 中未见 ${target}/tcp 放行规则，拒绝启用（防锁死）。请检查 ufw 输出后重试"
    return 1
  fi
  if [[ "${cur}" != "${target}" ]] && ! fw_has_rule "${cur}/tcp"; then
    die_action "ufw 中未见迁移期旧端口 ${cur}/tcp 放行规则，拒绝启用（防锁死）。请检查 ufw 输出后重试"
    return 1
  fi
  if [[ "$(fw_state)" != "active" ]]; then
    ufw --force enable || { die_action "启用 ufw 失败"; return 1; }
    log "UFW 已启用（默认拒绝入站：仅上述端口可达）"
  else
    log "UFW 已启用且规则就绪（已满足，未改动现有规则）"
  fi
  return 0
}

fw_do_status() {
  fw_refresh
  log "ufw 状态："
  printf '%s\n' "${FW_VERB}"
  printf '\n'
  if [[ "$(fw_state)" == "active" ]]; then
    log "规则（编号，删除按编号）："
    printf '%s\n' "${FW_RAW}"
  else
    # 未启用时 ufw 不给带编号的列表（status numbered 为空），但规则确实已在 user.rules 里
    log "ufw 未启用：以下为已添加的规则（无编号，启用后才能按编号删除）："
    printf '%s\n' "${FW_ADDED}"
  fi
  return 0
}

fw_do_allow() {
  local op ports protos src p proto
  ui_item 1 "tcp"
  ui_item 2 "udp"
  ui_item 3 "tcp+udp"
  ui_quit
  ask_menu "选择协议" 3
  op="${UI_REPLY}"
  [[ "${op}" == "0" ]] && return 0
  ports=""
  while :; do
    read -rp "端口（1-65535，逗号分隔可多个）（回车=返回）: " ports || die "输入中断"
    [[ -z "${ports}" ]] && return 0
    if v_ports_list "${ports}"; then break; fi
  done
  src=""
  if ask_yesno "限制来源 IP（如 1.2.3.4 或 10.0.0.0/8）？" n; then
    while :; do
      read -rp "来源地址（回车=返回）: " src || die "输入中断"
      [[ -n "${src}" ]] && break
      return 0
    done
  fi
  case "${op}" in
    1) protos="tcp" ;;
    2) protos="udp" ;;
    *) protos="tcp udp" ;;
  esac
  for p in ${ports//,/ }; do
    for proto in ${protos}; do
      if [[ -n "${src}" ]]; then
        ufw allow from "${src}" to any port "${p}" proto "${proto}" || { die_action "放行 ${p}/${proto} 失败"; return 0; }
      else
        ufw allow "${p}/${proto}" || { die_action "放行 ${p}/${proto} 失败"; return 0; }
      fi
      log "已放行 ${p}/${proto}${src:+（仅 ${src}）}"
    done
  done
  fw_refresh
  return 0
}

fw_do_delete() {
  local num count port rule sshp
  fw_refresh
  # 未启用时 ufw 不提供带编号的规则列表（status numbered 为空），而 `ufw --force delete N`
  # 是按 user.rules 顺序取第 N 条——编号无从核对，宁可不做也不删错规则
  if [[ "$(fw_state)" != "active" ]]; then
    warn "ufw 未启用，拿不到规则编号，无法按编号删除"
    log "可选：先启用防火墙再回来删除；或用 'ufw show added' 查看，再执行 'ufw delete allow <规则>'"
    return 0
  fi
  count="$(fw_rule_count)"
  printf '%s' "${FW_RAW}"
  printf '\n'
  if [[ "${count}" == "0" ]]; then log "当前没有可删除的规则"; return 0; fi
  num=""
  while :; do
    read -rp "删除第几条？[1-${count}]（回车=返回）: " num || die "输入中断"
    [[ -z "${num}" ]] && return 0
    if [[ "${num}" =~ ^[0-9]+$ ]] && (( 10#${num} >= 1 )) && (( 10#${num} <= count )); then
      num="$((10#${num}))"
      break
    fi
    warn "无效输入：请输入 1-${count}"
  done
  rule="$(fw_rule_line "${num}")"
  if [[ -z "${rule}" ]]; then warn "未找到编号 ${num} 的规则（列表可能已变化）"; return 0; fi
  port="${rule%%[[:space:]]*}"
  sshp="$(sshd_port)"
  printf '将删除：[%s] %s\n' "${num}" "${rule}"
  if [[ "${port}" == "${sshp}/tcp" ]]; then
    warn "这是当前 SSH 端口的放行规则：删除会立刻断开当前连接，若没有其他端口可用就是锁死"
  fi
  if ask_yesno "确认删除这条规则？" n; then
    if ufw --force delete "${num}"; then
      log "已删除编号 ${num}"
    else
      warn "删除编号 ${num} 失败（列表可能已变化），请重开菜单核对"
    fi
    fw_refresh
  fi
  return 0
}

fw_do_toggle() {
  local sshp
  fw_refresh
  if [[ "$(fw_state)" == "active" ]]; then
    warn "禁用 ufw 后所有端口对公网暴露（只剩 sshd 自身策略）；重启后也不会自动启用"
    if ask_yesno "确认禁用 ufw？" n; then
      ufw disable || { die_action "禁用 ufw 失败"; return 0; }
      log "ufw 已禁用"
    else
      log "保持启用"
    fi
    return 0
  fi
  sshp="$(sshd_port)"
  if [[ -z "${sshp}" ]]; then
    warn "无法确定 SSH 端口（sshd -T 读不到），拒绝启用（防锁死）"
    return 0
  fi
  if ! fw_has_rule "${sshp}/tcp"; then
    log "启用前先补放行 SSH 端口 ${sshp}/tcp（铁律：UFW 先于 sshd）"
    ufw allow "${sshp}/tcp" || { die_action "放行 ${sshp}/tcp 失败"; return 0; }
    fw_refresh
  fi
  if ask_yesno "启用 ufw（默认拒绝入站）？" y; then
    ufw --force enable || { die_action "启用 ufw 失败"; return 0; }
    log "ufw 已启用"
  fi
  return 0
}

fw_do_default() {
  local which val
  fw_refresh
  log "当前默认策略：入站 $(fw_default_in) / 出站 $(fw_default_out)"
  ui_item 1 "入站 incoming"
  ui_item 2 "出站 outgoing"
  ui_quit
  ask_menu "改哪一项" 2
  which="${UI_REPLY}"
  [[ "${which}" == "0" ]] && return 0
  ui_item 1 "allow（放行）"
  ui_item 2 "deny（拒绝）"
  ui_quit
  ask_menu "设为" 2
  val="${UI_REPLY}"
  [[ "${val}" == "0" ]] && return 0
  case "${val}" in
    1) val="allow" ;;
    *) val="deny" ;;
  esac
  if [[ "${which}" == "1" && "${val}" == "allow" ]]; then
    warn "入站默认放行 = 防火墙基本失效（只剩未放行项被挡不住），仅在调试时用"
    if ! ask_yesno "确认把入站默认策略改为 allow？" n; then return 0; fi
    ufw default allow incoming || { die_action "修改入站默认策略失败"; return 0; }
  elif [[ "${which}" == "1" ]]; then
    ufw default deny incoming || { die_action "修改入站默认策略失败"; return 0; }
  elif [[ "${val}" == "allow" ]]; then
    ufw default allow outgoing || { die_action "修改出站默认策略失败"; return 0; }
  else
    ufw default deny outgoing || { die_action "修改出站默认策略失败"; return 0; }
  fi
  fw_refresh
  log "默认策略已更新：入站 $(fw_default_in) / 出站 $(fw_default_out)"
  return 0
}

fw_do_show_sshd() {
  local eff
  eff="$(ssh_eff)"
  printf '%s── sshd 实际生效值（sshd -T）──%s\n' "${C_D}" "${C_0}"
  if [[ -z "${eff}" ]]; then
    warn "sshd -T 失败，手动排查：sshd -T（常见：/run/sshd 缺失）"
  else
    printf '%s\n' "${eff}" | grep -E '^(port|permitrootlogin|passwordauthentication|pubkeyauthentication|permitemptypasswords|maxauthtries|allowusers|kbdinteractiveauthentication|challengeresponseauthentication) ' || true
  fi
  printf '\n%s── 加固文件 ──%s\n' "${C_D}" "${C_0}"
  if [[ -f "${HARD}" ]]; then
    cat "${HARD}"
  else
    warn "未找到 ${HARD}（尚未执行加固）"
  fi
  printf '\n%s── drop-in 覆盖检查 ──%s\n' "${C_D}" "${C_0}"
  do_scan_dropins
  return 0
}

fw_do_change_port() {
  local cur target
  cur="$(sshd_port)"
  if [[ -z "${cur}" ]]; then
    warn "读不到 sshd 当前端口（sshd -T 失败），无法安全改端口"
    return 0
  fi
  target="$(ask_input_def "新 SSH 端口 1024-65535，避开 22/2222" v_ssh_port "$(rand_port)")" \
    || { warn "输入中断，已取消改端口"; return 0; }
  if [[ "${target}" == "${cur}" ]]; then
    log "与当前生效端口相同，无需迁移"
    return 0
  fi
  if command -v ufw >/dev/null 2>&1; then
    fw_refresh
    if [[ "$(fw_state)" == "active" ]] && ! fw_has_rule "${target}/tcp"; then
      if ! ask_yesno "ufw 未放行 ${target}/tcp，先放行再加固？" y; then return 0; fi
      ufw allow "${target}/tcp" || { die_action "放行 ${target}/tcp 失败"; return 0; }
      fw_refresh
      log "已放行 ${target}/tcp"
    fi
  fi
  ssh_harden "${target}" || return 0
  return 0
}

fw_do_restore() {
  # 从 /root/vps-init-backups/ 恢复 01-hardening.conf（恢复前先备份当前文件，可再回滚）
  local -a backs=()
  local d i pick prev newport cur
  if [[ -d "${BK_ROOT}" ]]; then
    while IFS= read -r d; do
      [[ -f "${d}01-hardening.conf" ]] && backs+=("${d}")
    done < <(ls -1d "${BK_ROOT}"/*/ 2>/dev/null | sort -r)
  fi
  if [[ "${#backs[@]}" -eq 0 ]]; then
    log "没有 01-hardening.conf 的备份（备份目录：${BK_ROOT}）"
    return 0
  fi
  printf '可用备份（新 → 旧）：\n'
  i=1
  for d in "${backs[@]}"; do
    printf '  %d) %s\n' "${i}" "${d%/}"
    i=$((i + 1))
  done
  pick=""
  while :; do
    read -rp "恢复第几份？[1-${#backs[@]}]（回车=返回）: " pick || die "输入中断"
    [[ -z "${pick}" ]] && return 0
    if [[ "${pick}" =~ ^[0-9]+$ ]] && (( 10#${pick} >= 1 )) && (( 10#${pick} <= ${#backs[@]} )); then break; fi
    warn "无效输入：请输入 1-${#backs[@]}"
  done
  d="${backs[$((10#${pick} - 1))]}"
  printf '将用 %s01-hardening.conf 覆盖 %s，内容：\n' "${d}" "${HARD}"
  cat "${d}01-hardening.conf"
  if ! ask_yesno "确认恢复？" n; then return 0; fi
  cur="$(sshd_port)"
  prev="$(backup_file "${HARD}")" || true
  if ! cp -a "${d}01-hardening.conf" "${HARD}"; then
    die_action "复制备份文件到 ${HARD} 失败"
    return 0
  fi
  if ! sshd -t; then
    warn "恢复后的文件语法校验失败，已还原恢复前的版本"
    if [[ -n "${prev}" ]]; then cp -a "${prev}/01-hardening.conf" "${HARD}"; else rm -f -- "${HARD}"; fi
    return 0
  fi
  log "已恢复 ${HARD}"

  # 铁律：先确保 ufw 放行目标端口，再重启 sshd
  newport="$(awk '/^[Pp]ort[[:space:]]/ {p=$2} END{print p}' "${HARD}" | tr -d '\r')" || true
  if [[ -n "${newport}" ]]; then
    if [[ "${newport}" != "${cur}" ]]; then
      log "备份文件指定端口 ${newport}（原 sshd 生效端口 ${cur:-未知}）"
    fi
    if command -v ufw >/dev/null 2>&1; then
      fw_refresh
      if [[ "$(fw_state)" == "active" ]] && ! fw_has_rule "${newport}/tcp"; then
        warn "ufw 未放行 ${newport}/tcp，现在重启 sshd 会锁死"
        if ask_yesno "先放行 ${newport}/tcp 再继续？" y; then
          ufw allow "${newport}/tcp" || { die_action "放行 ${newport}/tcp 失败，未重启 sshd"; return 0; }
          fw_refresh
          log "已放行 ${newport}/tcp"
        else
          warn "已中止，未重启 sshd；该文件将在下次 sshd 重启时生效（届时务必先放行端口）"
          return 0
        fi
      elif [[ "$(fw_state)" != "active" ]]; then
        warn "ufw 未启用：若现在重启 sshd，请确保云安全组或其他防火墙已放行 ${newport}/tcp"
      fi
    else
      warn "未安装 ufw：若现在重启 sshd，请确保云安全组或其他防火墙已放行 ${newport}/tcp"
    fi
  fi
  if ask_yesno "现在重启 ssh 让恢复的配置生效？" n; then
    systemctl restart ssh || { die_action "ssh 重启失败；备份在 ${BK_ROOT}/"; return 0; }
    warn "本会话不要断开：立刻新开终端验证登录，通过前别关旧窗口"
  else
    log "未重启，恢复的配置将在下次 sshd 重启时生效"
  fi
  return 0
}

fw_menu() {
  local eff e_root e_pwd e_users e_tries hard_users sshp fw_s
  local st_fw st_port st_root st_pwd st_hard
  auto_detect_admin
  while :; do
    fw_refresh
    fw_s="$(fw_state)"
    eff="$(ssh_eff)"
    sshp="$(sshd_port "${eff}")"
    e_root="$(eff_val "${eff}" permitrootlogin)"
    e_pwd="$(eff_val "${eff}" passwordauthentication)"
    e_users="$(sshd_allowusers_raw "${eff}")"
    [[ -n "${e_users}" ]] || e_users="未限制"
    e_tries="$(eff_val "${eff}" maxauthtries)"
    hard_users=""
    [[ -f "${HARD}" ]] && hard_users="$(sed -n 's/^AllowUsers[[:space:]]\+//p' "${HARD}" | tr -d '\r')"
    if [[ -n "${hard_users}" && -n "${ADMIN_USER:-}" && "${hard_users}" != "${ADMIN_USER}" ]]; then
      e_users="${e_users} ${C_Y}（本进程管理员为 ${ADMIN_USER}，改用单用户加固后将覆盖）${C_0}"
    fi

    case "${fw_s}" in
      active) st_fw="$(ui_badge ok "active")" ;;
      未安装) st_fw="$(ui_badge none "未安装 ufw")" ;;
      *)      st_fw="$(ui_badge warn "${fw_s}")" ;;
    esac

    if [[ -n "${sshp}" ]]; then
      if [[ "${fw_s}" == "active" ]]; then
        if fw_has_rule "${sshp}/tcp"; then
          st_port="$(ui_badge ok "${sshp}（ufw 已放行）")"
        else
          st_port="$(ui_badge err "${sshp}（ufw 未放行）")"
        fi
      else
        st_port="$(ui_badge warn "${sshp}（ufw ${fw_s}，依赖外部防火墙）")"
      fi
    else
      st_port="$(ui_badge err "未知（sshd -T 失败）")"
    fi

    if [[ "${e_root}" == "no" ]]; then st_root="$(ui_badge ok "no")"
    elif [[ "${e_root}" == "未知" ]]; then st_root="$(ui_badge none "未知")"
    else st_root="$(ui_badge warn "${e_root}")"; fi

    if [[ "${e_pwd}" == "no" ]]; then st_pwd="$(ui_badge ok "no")"
    elif [[ "${e_pwd}" == "未知" ]]; then st_pwd="$(ui_badge none "未知")"
    else st_pwd="$(ui_badge warn "${e_pwd}")"; fi

    if [[ -f "${HARD}" ]]; then st_hard="$(ui_badge ok "已写入")"
    else st_hard="$(ui_badge none "未写入")"; fi

    scr_clear
    ui_box_top "UFW 与 SSH · ${C_G}${ADMIN_USER:-未指定}${C_0}"
    ui_box_sec "防火墙状态"
    ui_box_kv "防火墙"   "${st_fw}"
    ui_box_kv "默认策略" "入站 $(fw_default_in) / 出站 $(fw_default_out)"
    ui_box_kv "规则数"   "$(fw_rule_count)"
    ui_box_kv "SSH 端口" "${st_port}"
    ui_box_sec "SSH 加固策略"
    ui_box_kv "root 登录"    "${st_root}"
    ui_box_kv "密码登录"     "${st_pwd}"
    ui_box_kv "AllowUsers"   "${e_users}"
    ui_box_kv "MaxAuthTries" "${e_tries}"
    ui_box_kv "加固文件"     "${st_hard}"
    ui_box_sec "操作"
    ui_box_item 1 "查看 UFW 状态与规则"
    ui_box_item 2 "添加放行规则"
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
        if [[ -z "${sshp}" ]]; then
          warn "读不到 sshd 当前端口，无法加固"
        else
          act ssh_harden "${sshp}" || true
        fi
        ;;
      7) act fw_do_change_port ;;
      8) act fw_do_show_sshd ;;
      9) act fw_do_restore ;;
    esac
    page_wait "按回车返回 UFW 与 SSH 菜单…"
  done
}

# ============ 模块 6：fail2ban ============
f2b_write_jail() {   # <端口> <bantime> <findtime> <maxretry> [ignoreip]；jail 就绪返回 0，否则返回 1
  local port="$1" bantime="$2" findtime="$3" maxretry="$4" ignoreip="${5-}" jail_ok=0
  local jail_dir tmp
  if (( $# < 5 )); then
    ignoreip="$(jail_val ignoreip)"
  fi
  jail_dir="$(dirname "${JAIL}")"
  if ! mkdir -p "${jail_dir}"; then
    die_action "无法创建目录 ${jail_dir}"
    return 1
  fi
  backup_file "${JAIL}" >/dev/null || {
    die_action "备份 ${JAIL} 失败，已中止写入"
    return 1
  }
  tmp="${JAIL}.tmp.$$"
  if ! {
    printf '[sshd]\nenabled = true\nport = %s\nbackend = systemd\nbantime = %s\nfindtime = %s\nmaxretry = %s\n' \
      "${port}" "${bantime}" "${findtime}" "${maxretry}"
    if [[ -n "${ignoreip}" ]]; then
      printf 'ignoreip = %s\n' "${ignoreip}"
    fi
  } > "${tmp}" || ! chmod 644 "${tmp}" || ! mv -f "${tmp}" "${JAIL}"; then
    rm -f -- "${tmp}"
    die_action "写入 ${JAIL} 失败"
    return 1
  fi
  systemctl enable fail2ban || warn "启用 fail2ban 开机自启失败，请检查 systemctl status fail2ban"
  if ! systemctl restart fail2ban; then
    die_action "重启 fail2ban 失败：systemctl status fail2ban / journalctl -u fail2ban -n 50"
    return 1
  fi
  # 验证：restart 返回 ≠ jail 就绪（fail2ban 读配置、起 systemd backend、建 socket 需 1~2s）
  # 立刻查询会误判"jail 未启动"，轮询等待
  for _ in $(seq 1 20); do
    if fail2ban-client status sshd >/dev/null 2>&1; then jail_ok=1; break; fi
    sleep 0.5
  done
  if [[ "${jail_ok}" -ne 1 ]]; then
    warn "fail2ban sshd jail 10 秒内未就绪，请检查：systemctl status fail2ban; journalctl -u fail2ban -n 50"
    return 1
  fi
  return 0
}

f2b_apply() {
  local port bantime findtime maxretry
  if ! f2b_installed; then
    log "安装 fail2ban……"
    if ! apt_install_pkgs fail2ban; then
      die_action "安装 fail2ban 失败（检查网络与软件源）"
      return 1
    fi
  fi
  # 端口闸门（fail closed）：读不到 sshd 实际端口就不写 jail——盯错端口是静默失效
  port="$(sshd_port)"
  if [[ -z "${port}" ]]; then
    warn "读不到 sshd 实际端口（sshd -T 失败），拒绝写入 ${JAIL}"
    warn "先确认 sshd -T 能跑（常见：/run/sshd 缺失，mkdir -p /run/sshd）"
    return 1
  fi
  bantime="$(ask_input_def "封禁时长 单位秒" v_posint "$(f2b_param bantime 86400)")" \
    || { warn "输入中断，未写入 ${JAIL}"; return 1; }
  findtime="$(ask_input_def "统计窗口 单位秒" v_posint "$(f2b_param findtime 600)")" \
    || { warn "输入中断，未写入 ${JAIL}"; return 1; }
  maxretry="$(ask_input_def "最大重试次数" v_posint "$(f2b_param maxretry 3)")" \
    || { warn "输入中断，未写入 ${JAIL}"; return 1; }
  if ! f2b_write_jail "${port}" "${bantime}" "${findtime}" "${maxretry}"; then
    return 1
  fi
  log "fail2ban sshd jail 已启用（端口 ${port} / ${maxretry} 次 / ${bantime}s）"
  fail2ban-client status sshd
  return 0
}

f2b_do_status() {
  local out
  printf '%s── jail.local（%s）──%s\n' "${C_D}" "${JAIL}" "${C_0}"
  if [[ -f "${JAIL}" ]]; then
    cat "${JAIL}"
  else
    warn "未找到 ${JAIL}（尚未应用配置）"
  fi
  printf '\n%s── fail2ban-client status sshd ──%s\n' "${C_D}" "${C_0}"
  if ! f2b_installed; then
    warn "未安装 fail2ban-client"
  else
    out="$(f2b_status_raw)"
    if [[ -n "${out}" ]]; then
      printf '%s\n' "${out}"
    else
      warn "查询失败：服务未运行或 sshd jail 未启用（systemctl status fail2ban）"
    fi
  fi
  printf '\n%s── 服务日志（最近 20 行）──%s\n' "${C_D}" "${C_0}"
  journalctl -u fail2ban -n 20 --no-pager 2>/dev/null || warn "无日志输出（journalctl 不可用）"
  return 0
}

f2b_do_params() {
  local cur_b cur_f cur_m v
  if ! f2b_installed; then
    warn "fail2ban 尚未安装：请先选 1 安装并初始化"
    return 0
  fi
  cur_b="$(f2b_param bantime 86400)"
  cur_f="$(f2b_param findtime 600)"
  cur_m="$(f2b_param maxretry 3)"
  log "当前参数（来自 ${JAIL}，缺失取默认）：bantime=${cur_b} / findtime=${cur_f} / maxretry=${cur_m}"
  v="$(ask_input_def "封禁时长 单位秒" v_posint "${cur_b}")" \
    || { warn "输入中断，未改动参数"; return 0; }
  local nb="$v"
  v="$(ask_input_def "统计窗口 单位秒" v_posint "${cur_f}")" \
    || { warn "输入中断，未改动参数"; return 0; }
  local nf="$v"
  v="$(ask_input_def "最大重试次数" v_posint "${cur_m}")" \
    || { warn "输入中断，未改动参数"; return 0; }
  local nm="$v"
  if [[ "${nb}" == "${cur_b}" && "${nf}" == "${cur_f}" && "${nm}" == "${cur_m}" ]]; then
    log "参数未变化，未改动 ${JAIL}"
    return 0
  fi
  if ask_yesno "立即写入 ${JAIL} 并重启 fail2ban？" y; then
    local port
    port="$(sshd_port)"
    if [[ -z "${port}" ]]; then
      warn "读不到 sshd 实际端口，拒绝写入 ${JAIL}"
      return 0
    fi
    f2b_write_jail "${port}" "${nb}" "${nf}" "${nm}" || return 0
    log "参数已应用：bantime=${nb} / findtime=${nf} / maxretry=${nm}"
    fail2ban-client status sshd || true
  else
    log "未应用：${JAIL} 仍是旧参数"
  fi
  return 0
}

f2b_do_ban() {
  local op ip
  if ! f2b_installed || ! fail2ban-client status sshd >/dev/null 2>&1; then
    warn "fail2ban 未运行或 sshd jail 未启用，先应用配置"
    return 0
  fi
  ui_item 1 "封禁 IP（IPv4 / IPv6）"
  ui_item 2 "解封 IP（IPv4 / IPv6）"
  ui_quit
  ask_menu "选择操作" 2
  op="${UI_REPLY}"
  [[ "${op}" == "0" ]] && return 0
  ip="$(ask_input "IP 地址（IPv4 或 IPv6）" v_ip)" || { warn "输入中断，已取消"; return 0; }
  if [[ "${op}" == "1" ]]; then
    if ask_yesno "确认封禁 ${ip}？" n; then
      if fail2ban-client set sshd banip "${ip}"; then
        log "已请求封禁 ${ip}"
      else
        warn "封禁失败（该 IP 可能已在封禁列表中）"
      fi
    else
      log "已取消"
    fi
  else
    if fail2ban-client set sshd unbanip "${ip}"; then
      log "已请求解封 ${ip}"
    else
      warn "解封失败（该 IP 可能不在封禁列表中）"
    fi
  fi
  printf '\n'
  fail2ban-client status sshd || true
  return 0
}

f2b_do_ignoreip() {
  local op entry port cur_b cur_f cur_m new_ignore tok pick target i
  local -a tokens=() next_tokens=()
  if ! f2b_installed; then
    warn "fail2ban 尚未安装：请先选 1 安装并初始化"
    return 0
  fi

  mapfile -t tokens < <(f2b_ignoreip_tokens)
  printf '当前白名单（%s）：\n' "${JAIL}"
  if (( ${#tokens[@]} > 0 )); then
    printf '  %s\n' "${tokens[*]}"
  else
    printf '  未显式配置（fail2ban 默认放行回环 127.0.0.1/8 ::1）\n'
  fi

  ui_item 1 "添加白名单 IP / CIDR（支持 IPv4 与 IPv6）"
  ui_item 2 "移除白名单条目"
  ui_quit "返回 fail2ban 菜单"
  ask_menu "选择白名单操作" 2 "返回 fail2ban 菜单"
  op="${UI_REPLY}"
  [[ "${op}" == "0" ]] && return 0

  if [[ "${op}" == "1" ]]; then
    entry="$(ask_input_opt "输入白名单 IP 或 CIDR（如 1.2.3.4、10.0.0.0/8、2001:db8::/32）" v_ip_or_cidr_opt "取消")" \
      || { die_action "输入中断"; return 1; }
    if [[ -z "${entry}" ]]; then
      log "已取消添加白名单"
      return 0
    fi
    if (( ${#tokens[@]} == 0 )); then
      tokens=("127.0.0.1/8" "::1")
    fi
    for tok in "${tokens[@]}"; do
      if [[ "${tok}" == "${entry}" ]]; then
        log "条目 ${entry} 已在白名单中，未修改"
        return 0
      fi
    done
    tokens+=("${entry}")
    new_ignore="${tokens[*]}"
    port="$(sshd_port)"
    if [[ -z "${port}" ]]; then
      warn "读不到 sshd 实际端口（sshd -T 失败），拒绝写入 ${JAIL}"
      return 1
    fi
    if ! ask_yesno "确认将 ${entry} 加入白名单并写入 ${JAIL} 重启 fail2ban？" y; then
      log "已取消"
      return 0
    fi
    cur_b="$(f2b_param bantime 86400)"
    cur_f="$(f2b_param findtime 600)"
    cur_m="$(f2b_param maxretry 3)"
    f2b_write_jail "${port}" "${cur_b}" "${cur_f}" "${cur_m}" "${new_ignore}" || return 1
    log "已更新白名单：${new_ignore}"
    fail2ban-client status sshd || true
    return 0
  fi

  if (( ${#tokens[@]} == 0 )); then
    log "当前 ${JAIL} 未配置自定义 ignoreip 条目，无需移除"
    return 0
  fi
  printf '当前白名单条目：\n'
  i=1
  for tok in "${tokens[@]}"; do
    printf '  %d) %s\n' "${i}" "${tok}"
    i=$((i + 1))
  done
  ask_menu "选择要移除的条目" "${#tokens[@]}" "取消"
  pick="${UI_REPLY}"
  [[ "${pick}" == "0" ]] && return 0
  target="${tokens[$((pick - 1))]}"

  if [[ "${target}" == "127.0.0.1/8" || "${target}" == "127.0.0.1" || "${target}" == "::1" ]]; then
    warn "警告：${target} 为本地回环地址，移除后本机服务可能被 fail2ban 误封"
    if ! ask_yesno "仍确认移除回环地址 ${target}？" n; then
      log "已取消移除 ${target}"
      return 0
    fi
  else
    if ! ask_yesno "确认从白名单移除 ${target} 并更新 ${JAIL}？" n; then
      log "已取消"
      return 0
    fi
  fi

  for i in "${!tokens[@]}"; do
    if (( i != pick - 1 )); then
      next_tokens+=("${tokens[$i]}")
    fi
  done
  new_ignore="${next_tokens[*]}"
  port="$(sshd_port)"
  if [[ -z "${port}" ]]; then
    warn "读不到 sshd 实际端口（sshd -T 失败），拒绝写入 ${JAIL}"
    return 1
  fi
  cur_b="$(f2b_param bantime 86400)"
  cur_f="$(f2b_param findtime 600)"
  cur_m="$(f2b_param maxretry 3)"
  f2b_write_jail "${port}" "${cur_b}" "${cur_f}" "${cur_m}" "${new_ignore}" || return 1
  log "已移除 ${target}；当前白名单：${new_ignore:-默认（未显式配置）}"
  fail2ban-client status sshd || true
  return 0
}

f2b_menu() {
  local f2b_desc jail_desc p_desc port_desc ig_desc a_port j_port j_ignore st raw jb jf jm banned
  while :; do
    if ! f2b_installed; then
      f2b_desc="$(ui_badge none "未安装")"
      jail_desc="$(ui_badge none "不可用（未安装 fail2ban）")"
    else
      st="$(systemctl is-active fail2ban 2>/dev/null)" || true
      if [[ "${st}" == "active" ]]; then f2b_desc="$(ui_badge ok "active")"
      else f2b_desc="$(ui_badge warn "${st:-未知}")"; fi
      raw="$(f2b_status_raw)"
      if [[ -n "${raw}" ]]; then
        banned="$(printf '%s\n' "${raw}" | awk '/Currently banned:/{c=$NF} END{print c+0}')"
        jail_desc="$(ui_badge ok "运行中（封禁 ${banned} 个）")"
      else
        jail_desc="$(ui_badge warn "未启用")"
      fi
    fi
    jb=""; jf=""; jm=""; j_port=""; j_ignore=""
    if [[ -f "${JAIL}" ]]; then
      IFS=$'\t' read -r jb jf jm j_port j_ignore < <(awk '
        /^[[:space:]]*\[/ {
          sec = $0; gsub(/^[[:space:]]+|[[:space:]]+$/, "", sec)
          in_sec = (sec == "[sshd]"); next
        }
        in_sec && $0 ~ /^[[:space:]]*[^#;[:space:]]+[[:space:]]*=/ {
          pos = index($0, "=")
          k = substr($0, 1, pos - 1); v = substr($0, pos + 1)
          gsub(/^[[:space:]]+|[[:space:]]+$/, "", k)
          gsub(/^[[:space:]]+|[[:space:]]+$/, "", v)
          if (k == "bantime") b = v
          else if (k == "findtime") f = v
          else if (k == "maxretry") m = v
          else if (k == "port") p = v
          else if (k == "ignoreip") ig = v
        }
        END { printf "%s\t%s\t%s\t%s\t%s\n", b, f, m, p, ig }
      ' "${JAIL}" | tr -d '\r') || true
    fi
    if [[ -z "${jb}" && -z "${jf}" && -z "${jm}" ]]; then
      p_desc="$(ui_badge none "未写入 jail.local")"
    else
      p_desc="bantime ${jb:-?} / findtime ${jf:-?} / maxretry ${jm:-?}"
    fi
    if [[ -n "${j_ignore}" ]]; then
      ig_desc="$(ui_badge ok "${j_ignore}")"
    else
      ig_desc="$(ui_badge none "默认（127.0.0.1/8 ::1）")"
    fi
    a_port="$(sshd_port)"
    if [[ -z "${a_port}" ]]; then
      port_desc="$(ui_badge err "sshd 实际端口未知（jail ${j_port:-未写入}）")"
    elif [[ -z "${j_port}" ]]; then
      port_desc="$(ui_badge warn "jail 端口未写入（sshd 实际 ${a_port}）")"
    elif [[ "${j_port}" == "${a_port}" ]]; then
      port_desc="$(ui_badge ok "${j_port} = sshd 实际")"
    else
      port_desc="$(ui_badge err "jail ${j_port} != sshd 实际 ${a_port}")"
    fi
    scr_clear
    ui_box_top "fail2ban · sshd jail"
    ui_box_sec "运行状态"
    ui_box_kv "服务"      "${f2b_desc}"
    ui_box_kv "jail 状态" "${jail_desc}"
    ui_box_kv "参数"      "${p_desc}"
    ui_box_kv "白名单"    "${ig_desc}"
    ui_box_kv "端口"      "${port_desc}"
    ui_box_sec "操作"
    ui_box_item 1 "应用 / 重新应用配置（安装 + 写 jail.local + 重启 + 验证）"
    ui_box_item 2 "查看状态详情（jail.local / 封禁列表 / 服务日志）"
    ui_box_item 3 "修改参数（封禁时长 / 统计窗口 / 重试次数）"
    ui_box_item 4 "封禁 / 解封 IP（支持 IPv4 / IPv6）"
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
# 由来：本段原为独立发布版脚本，保留其自有 helper 与 set -uo pipefail（不启用 -e）；
# 私有函数/变量统一 swap_ 前缀，由无参数 run_swap_menu 在子 shell 中调用。
SWAP_FSTAB="/etc/fstab"
SWAP_SYSCTL_CONF="/etc/sysctl.d/99-swappiness.conf"
SWAP_SWAPPINESS_RE='^([0-9]|[1-9][0-9]|100)$'
SWAP_MIN_MB=64
SWAP_WARN_FREE_MB=2048
SWAP_ANSWER=""
SWAP_PARTIAL_FILE=""
SWAP_FSTAB_BAK=""
SWAP_FSTAB_BAK_COUNT=0
SWAP_FSTAB_BASELINE=0

swap_info() { printf '%s\n' "$*"; }
swap_ok()   { printf '%s%s%s\n' "${C_G}" "$*" "${C_0}"; }
swap_warn() { printf '%s%s[警告]%s %s\n' "${C_Y}" "${C_B}" "${C_0}" "$*" >&2; }
swap_err()  { printf '%s%s[错误]%s %s\n' "${C_R}" "${C_B}" "${C_0}" "$*" >&2; }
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

# 约定: swap_ask_option / swap_ask_value 把结果写入 SWAP_ANSWER；y/n 一律用公共 ask_yesno。
swap_ask_option() {   # "提示" "选项1" "选项2" ... -> SWAP_ANSWER = 选中项；空回车 = 空串（取消）
  local prompt="$1"; shift
  local opts=("$@") i input max
  max=${#opts[@]}
  while true; do
    printf '\n%s%s%s\n' "${C_B}" "${prompt}" "${C_0}"
    for i in "${!opts[@]}"; do
      printf '  %d) %s\n' "$((i + 1))" "${opts[$i]}"
    done
    printf '请输入编号 [1-%d]（回车=取消）: ' "${max}"
    read -r input || swap_die "输入中断，退出"
    input="${input//[[:space:]]/}"
    if [[ -z "${input}" ]]; then
      SWAP_ANSWER=""
      return 0
    fi
    if [[ "${input}" =~ ^[0-9]+$ ]] && (( 10#${input} >= 1 && 10#${input} <= max )); then
      SWAP_ANSWER="${opts[10#${input} - 1]}"
      return 0
    fi
    swap_warn "无效输入: ${input}（请输入 1-${max} 的编号）"
  done
}

swap_ask_value() {   # "提示" "校验正则" "默认值"（默认值必填：留空即取它）
  local prompt="$1" regex="$2" default="$3" input
  while true; do
    printf '%s（回车=默认 %s）: ' "${prompt}" "${default}"
    read -r input || swap_die "输入中断，退出"
    input="${input:-${default}}"
    if [[ "${input}" =~ ${regex} ]]; then
      SWAP_ANSWER="${input}"
      return 0
    fi
    swap_warn "输入无效，请重新输入"
  done
}


swap_get_mem_mb()     { LC_ALL=C free -m | awk '/^Mem:/{print $2}'; }
swap_get_mem_h()      { LC_ALL=C free -h | awk '/^Mem:/{print $2}'; }
swap_get_swappiness() { sysctl -n vm.swappiness 2>/dev/null || echo '?'; }

swap_get_swappiness_default() {
  local v
  v=$(swap_get_swappiness)
  [[ "${v}" =~ ^[0-9]+$ ]] && echo "${v}" || echo 10
}

swap_active_files() { awk 'NR>1 && $2=="file"{print $1}' /proc/swaps; }
swap_is_active() { awk -v p="$1" 'NR>1 && $2=="file" && $1==p{f=1} END{exit (f?0:1)}' /proc/swaps; }
swap_show_free_h() { free -h | sed -n '1,3p' | sed 's/^/  /'; }
swap_get_fstype_of() { findmnt -n -o FSTYPE "$1" 2>/dev/null; }
swap_get_avail_mb() { df -BM --output=avail "$1" | awk 'NR==2{gsub(/M$/,"");print}'; }
swap_fstab_entries() { awk '$3=="swap"{print $1}' "${SWAP_FSTAB}" 2>/dev/null; }
swap_fstab_has() { awk -v p="$1" '$1==p{f=1} END{exit (f?0:1)}' "${SWAP_FSTAB}" 2>/dev/null; }

swap_fstab_backup() {
  SWAP_FSTAB_BAK_COUNT=$((SWAP_FSTAB_BAK_COUNT + 1))
  local stamp; stamp="$(date +%Y%m%d-%H%M%S)"
  mkdir -p -- "${BK_ROOT}/${stamp}" || swap_die "创建备份目录 ${BK_ROOT}/${stamp} 失败"
  if (( SWAP_FSTAB_BAK_COUNT > 1 )); then
    SWAP_FSTAB_BAK="${BK_ROOT}/${stamp}/fstab.${SWAP_FSTAB_BAK_COUNT}"
  else
    SWAP_FSTAB_BAK="${BK_ROOT}/${stamp}/fstab"
  fi
  # 同秒且同目录已有 fstab（上一次运行留下的）时顺延序号，绝不覆盖旧备份
  while [[ -e "${SWAP_FSTAB_BAK}" ]]; do
    SWAP_FSTAB_BAK_COUNT=$((SWAP_FSTAB_BAK_COUNT + 1))
    SWAP_FSTAB_BAK="${BK_ROOT}/${stamp}/fstab.${SWAP_FSTAB_BAK_COUNT}"
  done
  cp -a -- "${SWAP_FSTAB}" "${SWAP_FSTAB_BAK}" || swap_die "备份 ${SWAP_FSTAB} 失败"
  # 只保留最近 BK_KEEP 份时间戳目录（与主程序同一策略，本段不进公共块故本地内联）
  local -a dirs=(); local i
  mapfile -t dirs < <(find "${BK_ROOT}" -mindepth 1 -maxdepth 1 -type d \
    -regextype posix-extended -regex '.*/[0-9]{8}-[0-9]{6}' 2>/dev/null | sort)
  if (( ${#dirs[@]} > BK_KEEP )); then
    for (( i = 0; i < ${#dirs[@]} - BK_KEEP; i++ )); do rm -rf -- "${dirs[$i]}"; done
  fi
  swap_info "已备份 fstab -> ${SWAP_FSTAB_BAK}"
}

swap_fstab_prepare() {
  swap_fstab_backup
  findmnt --verify >/dev/null 2>&1
  SWAP_FSTAB_BASELINE=$?
}

swap_fstab_verify_or_restore() {
  local rc
  findmnt --verify >/dev/null 2>&1
  rc=$?
  if (( rc != 0 )); then
    if (( SWAP_FSTAB_BASELINE == 0 )); then
      swap_err "fstab 校验失败，正在从备份恢复..."
      cat "${SWAP_FSTAB_BAK}" > "${SWAP_FSTAB}" || swap_die "恢复 ${SWAP_FSTAB} 失败，请手动执行: cp -a ${SWAP_FSTAB_BAK} ${SWAP_FSTAB}"
      swap_die "fstab 已恢复原状，操作中止"
    else
      swap_warn "fstab 校验发现问题，但修改前基线同样异常（非本次修改引起），请手动检查: ${SWAP_FSTAB}"
    fi
  fi
}

swap_fstab_append() {
  swap_fstab_prepare
  printf '%s none swap sw 0 0\n' "$1" >> "${SWAP_FSTAB}" || swap_die "写入 ${SWAP_FSTAB} 失败"
  swap_fstab_verify_or_restore
}

swap_fstab_remove() {
  local tmp
  swap_fstab_prepare
  tmp=$(mktemp) || swap_die "创建临时文件失败"
  awk -v p="$1" '$1 != p' "${SWAP_FSTAB}" > "${tmp}" || { rm -f "${tmp}"; swap_die "处理 ${SWAP_FSTAB} 失败"; }
  cat "${tmp}" > "${SWAP_FSTAB}" || { rm -f "${tmp}"; swap_die "写回 ${SWAP_FSTAB} 失败，请手动检查备份: ${SWAP_FSTAB_BAK}"; }
  rm -f "${tmp}"
  swap_fstab_verify_or_restore
}

swap_size_to_mb() {
  local s="$1" n u
  if [[ "${s}" =~ ^([0-9]+)([GgMm]?)$ ]]; then
    n=$((10#${BASH_REMATCH[1]}))
    u="${BASH_REMATCH[2],,}"
    if [[ "${u}" == "g" ]]; then
      echo $((n * 1024))
    else
      echo "${n}"
    fi
    return 0
  fi
  return 1
}

swap_recommend_mb() {
  local mem
  mem=$(swap_get_mem_mb)
  [[ "${mem}" =~ ^[0-9]+$ ]] || mem=2048
  if (( mem <= 2048 )); then echo 2048; else echo 4096; fi
}

swap_write_swappiness() {
  local val="$1"
  mkdir -p /etc/sysctl.d
  if [[ -f "${SWAP_SYSCTL_CONF}" ]] && grep -q '^vm\.swappiness' "${SWAP_SYSCTL_CONF}" 2>/dev/null; then
    sed -i "s/^vm\.swappiness.*/vm.swappiness = ${val}/" "${SWAP_SYSCTL_CONF}"
  else
    printf 'vm.swappiness = %s\n' "${val}" >> "${SWAP_SYSCTL_CONF}"
  fi
  sysctl -p "${SWAP_SYSCTL_CONF}" >/dev/null || swap_die "应用 swappiness 失败"
  swap_ok "swappiness 已设置为 ${val}（写入 ${SWAP_SYSCTL_CONF}）"
}

swap_delete_file() {
  local path="$1"
  if swap_is_active "${path}"; then
    swap_info "正在停用 ${path}（若 swap 正被使用可能需要一些时间）..."
    if ! swapoff "${path}" 2>/dev/null; then
      swap_err "swapoff 失败: ${path}"
      return 1
    fi
  fi
  rm -f -- "${path}" || { swap_err "删除文件失败: ${path}"; return 1; }
  if swap_fstab_has "${path}"; then
    swap_fstab_remove "${path}"
  fi
  swap_ok "已删除 ${path}"
}

swap_status_line() {
  local mem swap
  mem=$(swap_get_mem_h)
  swap=$(LC_ALL=C free -h | awk '/^Swap:/{print $2}')
  if [[ -z "${swap}" || "${swap}" == "0B" || "${swap}" == "0" ]]; then
    swap="未启用"
  fi
  printf '内存: %s | Swap: %s | swappiness: %s' "${mem}" "${swap}" "$(swap_get_swappiness)"
}

swap_do_status() {
  local -a files entries
  printf '\n%s========== Swap 状态 ==========%s\n' "${C_B}" "${C_0}"
  swap_info "内存使用:"
  swap_show_free_h
  echo
  mapfile -t files < <(swap_active_files)
  if ((${#files[@]} > 0)); then
    swap_info "已启用的 swap:"
    # 注意: 不带 --output，默认列即 NAME TYPE SIZE USED PRIO
    swapon --show | sed 's/^/  /'
  else
    swap_info "已启用的 swap: 无"
  fi
  echo
  if [[ -f "${SWAP_SYSCTL_CONF}" ]]; then
    swap_info "swappiness 当前值: $(swap_get_swappiness)（配置文件: ${SWAP_SYSCTL_CONF}）"
  else
    swap_info "swappiness 当前值: $(swap_get_swappiness)（无独立配置文件，使用系统默认）"
  fi
  echo
  mapfile -t entries < <(swap_fstab_entries)
  if ((${#entries[@]} > 0)); then
    swap_info "fstab 中的 swap 条目:"
    printf '  %s\n' "${entries[@]}"
  else
    swap_info "fstab 中的 swap 条目: 无"
  fi
  echo
  swap_info "根分区空间:"
  df -h / | sed -n '2p' | sed 's/^/  /'
}

swap_do_create() {
  local -a active size_opts
  local f mb mark rec_mb mem_h size_label size_mb path dir fstype avail_mb
  local cur_sw new_sw=""

  mapfile -t active < <(swap_active_files)
  if ((${#active[@]} > 0)); then
    swap_warn "检测到已启用的 swap 文件:"
    printf '  %s\n' "${active[@]}"
    if ask_yesno "替换 = 先删除以上 swap 文件，再创建新的。是否继续替换？" y; then
      for f in "${active[@]}"; do
        swap_delete_file "${f}" || swap_die "替换失败: 无法删除旧 swap 文件 ${f}"
      done
    else
      swap_info "已取消。"
      return 0
    fi
  fi

  rec_mb=$(swap_recommend_mb)
  mem_h=$(swap_get_mem_h)
  for mb in 1024 2048 4096 8192; do
    mark=""
    (( mb == rec_mb )) && mark="（推荐）"
    size_opts+=("$((mb / 1024))G${mark}")
  done
  size_opts+=("自定义大小")

  swap_ask_option "请选择 Swap 大小（物理内存: ${mem_h}）" "${size_opts[@]}"
  size_label=$SWAP_ANSWER
  [[ -z "${size_label}" ]] && { swap_info "已取消。"; return 0; }
  case "${size_label}" in
    "1G"*) size_mb=1024 ;;
    "2G"*) size_mb=2048 ;;
    "4G"*) size_mb=4096 ;;
    "8G"*) size_mb=8192 ;;
    *)
      while true; do
        swap_ask_value "自定义大小 例如 2G、512M，纯数字按 MB 计算" '^[0-9]+[GgMm]?$' "1024"
        size_mb=$(swap_size_to_mb "$SWAP_ANSWER") || { swap_warn "无法解析大小"; continue; }
        if (( size_mb < SWAP_MIN_MB )); then
          swap_warn "Swap 至少需要 ${SWAP_MIN_MB}MB"
          continue
        fi
        break
      done
      ;;
  esac

  while true; do
    swap_ask_value "Swap 文件路径" '^/[A-Za-z0-9._/-]+$' '/swapfile'
    path=$SWAP_ANSWER
    if [[ "${path}" == *".."* || "${path}" == */ ]]; then
      swap_warn "路径不合法（不能包含 .. 或以 / 结尾）"
      continue
    fi
    dir=$(dirname -- "${path}")
    if [[ ! -d "${dir}" ]]; then
      swap_warn "目录不存在: ${dir}"
      continue
    fi
    if [[ -e "${path}" ]]; then
      swap_warn "文件已存在: ${path}（请换一个路径，或先用「删除」功能清理）"
      continue
    fi
    break
  done

  fstype=$(swap_get_fstype_of "${dir}")
  case "${fstype}" in
    btrfs|zfs)
      swap_die "文件系统 ${fstype} 不支持常规方式的 swap 文件（${dir} 所在分区），本程序不处理。"
      ;;
    "")
      swap_warn "无法识别 ${dir} 的文件系统类型，将继续尝试。"
      ;;
  esac

  avail_mb=$(swap_get_avail_mb "${dir}")
  [[ "${avail_mb}" =~ ^[0-9]+$ ]] || swap_die "无法获取磁盘剩余空间"
  if (( size_mb > avail_mb )); then
    swap_err "空间不足: 需要 ${size_mb}M，该分区仅剩 ${avail_mb}M"
    return 1
  fi
  if (( avail_mb - size_mb < SWAP_WARN_FREE_MB )); then
    swap_warn "创建后该分区剩余空间仅 $((avail_mb - size_mb))M（不足 ${SWAP_WARN_FREE_MB}M），系统运行可能紧张"
    ask_yesno "仍要继续？" n || { swap_info "已取消。"; return 0; }
  fi

  cur_sw=$(swap_get_swappiness_default)
  if ask_yesno "是否同时调整 swappiness（当前: ${cur_sw}）？" y; then
    swap_ask_value "swappiness 值 0-100，VPS 常用 10" "${SWAP_SWAPPINESS_RE}" "10"
    new_sw=$SWAP_ANSWER
  fi

  printf '\n%s== 即将执行 ==%s\n' "${C_B}" "${C_0}"
  printf '  Swap 文件:   %s (%sM)\n' "${path}" "${size_mb}"
  printf '  文件系统:    %s\n' "${fstype:-未知}"
  printf '  开机持久化:  写入 %s\n' "${SWAP_FSTAB}"
  if [[ -n "${new_sw}" ]]; then
    printf '  swappiness:  %s -> %s\n' "${cur_sw}" "${new_sw}"
  fi
  printf '%s=============%s\n' "${C_B}" "${C_0}"
  ask_yesno "确认执行？" y || { swap_info "已取消。"; return 0; }

  SWAP_PARTIAL_FILE="${path}"

  swap_info "1/5 创建文件（${size_mb}M）..."
  if ! fallocate -l "${size_mb}M" "${path}" 2>/dev/null; then
    swap_warn "fallocate 不可用（${fstype:-该文件系统}可能不支持），改用 dd 逐块写入，无进度显示，请耐心等待..."
    dd if=/dev/zero of="${path}" bs=1M count="${size_mb}" status=none 2>/dev/null \
      || swap_die "创建文件失败"
  fi

  swap_info "2/5 设置权限（600）..."
  chmod 600 "${path}" || swap_die "chmod 失败"

  swap_info "3/5 格式化为 swap..."
  mkswap "${path}" >/dev/null || swap_die "mkswap 失败"

  swap_info "4/5 启用 swap..."
  if ! swapon "${path}" 2>/dev/null; then
    local virt
    virt=$(systemd-detect-virt 2>/dev/null || true)
    case "${virt}" in
      openvz|lxc|lxc-libvirt|docker|podman|systemd-nspawn)
        swap_err "swapon 失败: 当前运行在 ${virt} 容器中，内核不允许自行启用 swap。"
        swap_err "此类 VPS 无法使用本流程创建 swap（如需 swap 请联系服务商）。"
        ;;
      *)
        swap_err "swapon 失败（未知原因），可运行 dmesg | tail 查看内核日志。"
        ;;
    esac
    swap_die "已清理，未对系统留下改动"
  fi
  swap_ok "  swap 已启用"

  swap_info "5/5 写入 fstab 实现开机持久化..."
  if swap_fstab_has "${path}"; then
    swap_warn "${SWAP_FSTAB} 已存在 ${path} 的条目，跳过写入"
  else
    swap_fstab_append "${path}"
  fi

  SWAP_PARTIAL_FILE=""

  if [[ -n "${new_sw}" ]]; then
    swap_write_swappiness "${new_sw}"
  fi

  printf '\n'
  swap_ok "完成！当前内存状态:"
  swap_show_free_h
  printf '\n'
  return 0
}

swap_do_swappiness() {
  local cur val
  printf '\n%s========== 调整 swappiness ==========%s\n' "${C_B}" "${C_0}"
  cur=$(swap_get_swappiness)
  swap_info "当前值: ${cur}（0 = 尽量不用 swap，100 = 积极使用；VPS 一般推荐 10）"
  if [[ -f "${SWAP_SYSCTL_CONF}" ]]; then
    swap_info "配置文件: ${SWAP_SYSCTL_CONF}"
  else
    swap_info "尚无独立配置文件，将创建: ${SWAP_SYSCTL_CONF}"
  fi
  swap_ask_value "新的 swappiness 值 0-100" "${SWAP_SWAPPINESS_RE}" "$(swap_get_swappiness_default)"
  val=$SWAP_ANSWER
  if [[ "${val}" == "$(swap_get_swappiness)" ]]; then
    swap_info "与当前值相同，未修改。"
    return 0
  fi
  swap_write_swappiness "${val}"
  swap_info "验证: 当前生效值 = $(swap_get_swappiness)"
  return 0
}

swap_do_delete() {
  local -a files
  local f prompt
  printf '\n%s========== 关闭并删除 Swap ==========%s\n' "${C_B}" "${C_0}"

  # 候选 = 已启用的 swap 文件 + fstab 有条目、文件存在但未启用的残留
  mapfile -t files < <(swap_active_files)
  while read -r f; do
    [[ -n "${f}" ]] || continue
    [[ -f "${f}" ]] || continue
    swap_is_active "${f}" || files+=("${f}")
  done < <(swap_fstab_entries)
  if ((${#files[@]} == 0)); then
    swap_info "没有可删除的 swap 文件（无已启用的，也无 fstab 残留条目）。"
    return 0
  fi

  if awk 'NR>1 && $2=="partition"{f=1} END{exit !f}' /proc/swaps; then
    swap_info "注: 检测到 swap 分区，本程序只处理 swap 文件，不会触碰分区。"
  fi

  for f in "${files[@]}"; do
    printf '\n'
    if swap_is_active "${f}"; then
      prompt="确认删除 ${f} ?（停用 + 删除文件 + 移除 fstab 条目）"
    else
      prompt="确认清理 ${f} ?（当前未启用，仅删除文件 + 移除 fstab 条目）"
    fi
    if ask_yesno "${prompt}" n; then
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
  return 0
}

swap_menu() {
  trap 'swap_cleanup' EXIT
  trap 'exit 130' INT
  trap 'exit 143' TERM
  while true; do
    scr_clear
    ui_rule
    printf '%s Swap 管理%s\n' "${C_B}" "${C_0}"
    ui_sep
    printf '  %s\n' "$(swap_status_line)"
    ui_sep
    ui_item 1 "查看 Swap 状态"
    ui_item 2 "创建 / 替换 Swap"
    ui_item 3 "调整 swappiness"
    ui_item 4 "关闭并删除 Swap"
    ui_quit
    ui_sep
    # 选项列表已在上面画过，这里只读编号（不重复列一遍）
    swap_pick=""
    while :; do
      printf '请选择操作 [0-4]（回车=返回主菜单）: '
      read -r swap_pick || swap_die "输入中断，退出"
      swap_pick="${swap_pick//[[:space:]]/}"
      [[ -z "${swap_pick}" ]] && swap_pick=0
      if [[ "${swap_pick}" =~ ^[0-9]+$ ]] && (( 10#${swap_pick} <= 4 )); then
        swap_pick="$((10#${swap_pick}))"
        break
      fi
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

run_swap_menu() {
  # 子 shell 内关闭 -e 与 ERR trap，安装原有 EXIT/INT/TERM 清理语义；选项与 trap 不外泄
  (
    set +e
    set -uo pipefail
    trap - ERR
    swap_menu
  )
}

swap_auto_swappiness() {   # 自动路径固定 vm.swappiness=10
  local cur_sw
  cur_sw="$(swap_get_swappiness)"
  if [[ "${cur_sw}" == "10" ]]; then
    swap_info "swappiness 已是 10（未改动）"
  else
    swap_write_swappiness 10
  fi
  return 0
}

swap_auto_create() {   # swap_auto_create <大小MB>：标准初始化用，全程无交互
  local size_mb="$1" path="/swapfile" fstype avail_mb virt

  fstype="$(swap_get_fstype_of /)"
  case "${fstype}" in
    btrfs|zfs)
      swap_warn "根分区文件系统为 ${fstype}，不支持常规方式的 swap 文件——跳过（菜单 7 也无法处理）"
      return 0 ;;
    "")
      swap_warn "无法识别根分区文件系统类型——跳过自动创建，可用菜单 7 手动尝试"
      return 0 ;;
  esac
  virt="$(systemd-detect-virt 2>/dev/null || true)"
  case "${virt}" in
    openvz|lxc|lxc-libvirt|docker|podman|systemd-nspawn)
      swap_warn "当前运行在 ${virt} 容器中，内核不允许自行启用 swap——跳过"
      return 0 ;;
  esac
  if [[ -e "${path}" ]]; then
    if swap_fstab_has "${path}"; then
      if ! swapon "${path}" 2>/dev/null; then
        swap_err "重新启用 ${path} 失败（dmesg | tail 查看原因）——跳过"
        return 0
      fi
      swap_ok "已重新启用现有 ${path}（fstab 条目已存在，未重建）"
      swap_auto_swappiness
      return 0
    fi
    swap_warn "${path} 已存在但 fstab 无对应条目：为避免覆盖未知文件，跳过自动创建（请用菜单 7 手动处理）"
    return 0
  fi
  avail_mb="$(swap_get_avail_mb /)"
  if ! [[ "${avail_mb}" =~ ^[0-9]+$ ]]; then
    swap_warn "无法获取根分区剩余空间——跳过自动创建"
    return 0
  fi
  if (( size_mb > avail_mb )); then
    swap_warn "根分区剩余 ${avail_mb}M 不足 ${size_mb}M——跳过自动创建"
    return 0
  fi
  if (( avail_mb - size_mb < SWAP_WARN_FREE_MB )); then
    swap_warn "创建后根分区仅剩 $((avail_mb - size_mb))M（不足 ${SWAP_WARN_FREE_MB}M）——跳过自动创建，请用菜单 7 手动确认"
    return 0
  fi

  SWAP_PARTIAL_FILE="${path}"
  swap_info "1/5 创建文件（${size_mb}M）..."
  if ! fallocate -l "${size_mb}M" "${path}" 2>/dev/null; then
    swap_warn "fallocate 不可用（${fstype} 可能不支持），改用 dd 逐块写入，无进度显示，请耐心等待..."
    dd if=/dev/zero of="${path}" bs=1M count="${size_mb}" status=none 2>/dev/null \
      || swap_die "创建文件失败"
  fi
  swap_info "2/5 设置权限（600）..."
  chmod 600 "${path}" || swap_die "chmod 失败"
  swap_info "3/5 格式化为 swap..."
  mkswap "${path}" >/dev/null || swap_die "mkswap 失败"
  swap_info "4/5 启用 swap..."
  swapon "${path}" 2>/dev/null || swap_die "swapon ${path} 失败（dmesg | tail 查看原因）"
  swap_ok "  swap 已启用"
  swap_info "5/5 写入 fstab 实现开机持久化..."
  if swap_fstab_has "${path}"; then
    swap_info "${SWAP_FSTAB} 已存在 ${path} 条目，跳过写入"
  else
    swap_fstab_append "${path}"
  fi
  SWAP_PARTIAL_FILE=""

  swap_auto_swappiness
  printf '\n'
  swap_ok "完成！当前内存状态:"
  swap_show_free_h
  return 0
}

run_swap_auto() {   # run_swap_auto <大小MB>：与 run_swap_menu 同一子 shell 契约
  (
    set +e
    set -uo pipefail
    trap - ERR
    trap 'swap_cleanup' EXIT
    trap 'exit 130' INT
    trap 'exit 143' TERM
    swap_auto_create "$1"
  )
}

# ============ 模块 8：网络与 BBR ============
# BBR 部分只读：不内置、不写入任何 TCP 调优参数集，只显示当前状态与外部来源指引。
# 出站优先级切换仅维护 /etc/gai.conf 的 precedence ::ffff:0:0/96 100，不通过 sysctl 禁用 IPv6。
BBR_SITE="https://omnitt.com"

bbr_external_notes() {
  printf '  本程序不提供 BBR/TCP 调优参数集，也不会写入任何 sysctl 调优配置。\n'
  printf '  需要调优时按外部来源自行获取：%s\n' "${BBR_SITE}"
  printf '  本项目不提供、不维护该站点的脚本，也未对当前在线版本完成安全审计。\n'
  printf '  只有在你自行审阅并接受以 root 执行第三方代码的风险后才应用；应用前确认已创建 Snapshot。\n'
}

bbr_do_show() {
  printf '%s── 当前 sysctl 值 ──%s\n' "${C_D}" "${C_0}"
  sysctl net.ipv4.tcp_congestion_control net.core.default_qdisc 2>/dev/null || warn "sysctl 查询失败"
  printf '\n%s── %s ──%s\n' "${C_D}" "${BBR_CONF}" "${C_0}"
  if [[ -f "${BBR_CONF}" ]]; then
    cat "${BBR_CONF}"
  else
    warn "未找到 ${BBR_CONF}（本程序不写入该文件；若已按外部说明自行应用，请确认路径）"
  fi
  return 0
}

gai_write_pref() {   # gai_write_pref <1=IPv4优先 | 0=恢复默认>
  local enable="$1" dir tmp existed=0
  dir="$(dirname "${GAI_CONF}")"
  if [[ ! -d "${dir}" ]]; then
    mkdir -p "${dir}" || { die_action "无法创建目录 ${dir}"; return 1; }
  fi
  if [[ -f "${GAI_CONF}" ]]; then
    existed=1
    backup_file "${GAI_CONF}" >/dev/null || {
      die_action "备份 ${GAI_CONF} 失败，未修改配置"
      return 1
    }
  fi
  tmp="$(mktemp "${GAI_CONF}.tmp.XXXXXX")" || {
    die_action "创建临时文件失败"
    return 1
  }
  if (( existed )); then
    if ! awk '
      {
        line = $0
        sub(/#.*/, "", line)
        n = split(line, f, /[[:space:]]+/)
        idx = 1
        while (idx <= n && f[idx] == "") idx++
        if (n - idx + 1 >= 3 && f[idx] == "precedence" && f[idx+1] == "::ffff:0:0/96" && f[idx+2] == "100") next
        print $0
      }
    ' "${GAI_CONF}" > "${tmp}"; then
      rm -f -- "${tmp}"
      die_action "生成 ${GAI_CONF} 临时内容失败"
      return 1
    fi
    chmod --reference="${GAI_CONF}" "${tmp}" 2>/dev/null || chmod 644 "${tmp}" || true
  else
    chmod 644 "${tmp}" || {
      rm -f -- "${tmp}"
      die_action "设置临时文件权限失败"
      return 1
    }
  fi
  if [[ "${enable}" == "1" ]]; then
    if ! printf 'precedence ::ffff:0:0/96 100\n' >> "${tmp}"; then
      rm -f -- "${tmp}"
      die_action "写入临时文件失败"
      return 1
    fi
  fi
  if ! mv -f -- "${tmp}" "${GAI_CONF}"; then
    rm -f -- "${tmp}"
    die_action "替换 ${GAI_CONF} 失败"
    return 1
  fi
  if [[ "${enable}" == "1" ]]; then
    if ! gai_ipv4_preferred; then
      die_action "写入 ${GAI_CONF} 后复查未生效"
      return 1
    fi
    log "已切换为 IPv4 优先（${GAI_CONF} 复查通过）"
  else
    if gai_ipv4_preferred; then
      die_action "移除 ${GAI_CONF} 规则后复查仍为 IPv4 优先"
      return 1
    fi
    log "已切回系统默认（IPv6 优先，${GAI_CONF} 复查通过）"
  fi
  return 0
}

net_do_toggle_gai() {
  printf '当前出站优先级：%s（配置文件：%s；仅调整 glibc 解析顺序，不禁用 IPv6）\n' "$(gai_state)" "${GAI_CONF}"
  if gai_ipv4_preferred; then
    if ! ask_yesno "当前为 IPv4 优先，是否切回系统默认（移除 precedence ::ffff:0:0/96 100）？" n; then
      log "保持 IPv4 优先，未修改 ${GAI_CONF}"
      return 0
    fi
    gai_write_pref 0
  else
    if ! ask_yesno "当前为系统默认（IPv6 优先），是否切换为 IPv4 优先（写入 precedence ::ffff:0:0/96 100）？" n; then
      log "保持系统默认，未修改 ${GAI_CONF}"
      return 0
    fi
    gai_write_pref 1
  fi
}

bbr_menu() {
  local cc qc st_cc cfg_state st_gai
  while :; do
    cc="$(bbr_cc)"
    qc="$(bbr_qdisc)"
    if [[ "${cc}" == "bbr" ]]; then st_cc="$(ui_badge ok "bbr")"
    elif [[ "${cc}" == "未知" ]]; then st_cc="$(ui_badge none "未知")"
    else st_cc="$(ui_badge warn "${cc}")"; fi
    if [[ -f "${BBR_CONF}" ]]; then cfg_state="$(ui_badge ok "已存在（非本程序写入）")"
    else cfg_state="$(ui_badge none "不存在")"; fi
    if gai_ipv4_preferred; then st_gai="$(ui_badge ok "IPv4 优先")"
    else st_gai="$(ui_badge none "IPv6 优先（系统默认）")"; fi

    scr_clear
    ui_box_top "网络与 BBR"
    ui_box_sec "当前状态"
    ui_box_kv "拥塞控制" "${st_cc}"
    ui_box_kv "队列规则" "${qc}"
    ui_box_kv "配置文件" "${cfg_state}"
    ui_box_kv "出站优先" "${st_gai}"
    ui_box_sec "操作"
    ui_box_item 1 "查看外部来源与风险说明"
    ui_box_item 2 "查看当前 sysctl 值与配置文件"
    ui_box_item 3 "切换 IPv4 / IPv6 优先级（/etc/gai.conf）"
    ui_box_quit
    ui_box_end
    ask_menu "选择操作" 3
    case "${UI_REPLY}" in
      0) return 0 ;;
      1) printf '\n'; bbr_external_notes ;;
      2) bbr_do_show ;;
      3) act net_do_toggle_gai ;;
    esac
    page_wait "按回车返回网络与 BBR 菜单…"
  done
}

# ============ 模块 9：终检与报告 ============
V_RED=0
V_YEL=0
V_OK=0
declare -a V_LINES=()
chk_ok()    { V_OK=$((V_OK+1));  V_LINES+=("✓ $*"); printf '  %s✓%s %s\n' "${C_G}" "${C_0}" "$*"; }
chk_bad()   { V_RED=$((V_RED+1)); V_LINES+=("✗ $*"); printf '  %s✗%s %s\n' "${C_R}" "${C_0}" "$*"; }
chk_warn()  { V_YEL=$((V_YEL+1)); V_LINES+=("! $*"); printf '  %s!%s %s\n' "${C_Y}" "${C_0}" "$*"; }

run_verify() {
  # 只读：全部结论来自当前系统状态，不从任何缓存推断历史端口/历史选择
  local eff actual pwd_auth root_login allow_users jail_raw j_port cc disk_usage
  V_RED=0; V_YEL=0; V_OK=0; V_LINES=()

  log "1804 VPS Setup 终检"
  printf '\n'

  # ---- sshd 实际生效值 ----
  eff="$(ssh_eff)"
  actual="$(sshd_port "${eff}")"
  if ! command -v sshd >/dev/null 2>&1; then
    chk_bad "未找到 sshd，无法校验端口/认证策略"
  elif [[ -z "${actual}" ]]; then
    chk_bad "sshd 实际端口无法读取（sshd -T 失败）"
  else
    pwd_auth="$(eff_val "${eff}" passwordauthentication)"
    root_login="$(eff_val "${eff}" permitrootlogin)"
    chk_ok "sshd 实际端口 = ${actual}"
    if [[ "${pwd_auth}" == "no" ]]; then chk_ok "passwordauthentication = no"; else chk_bad "passwordauthentication = ${pwd_auth:-未知}（须为 no）"; fi
    if [[ "${root_login}" == "no" ]]; then chk_ok "permitrootlogin = no"; else chk_bad "permitrootlogin = ${root_login:-未知}（须为 no）"; fi
  fi

  # ---- ufw ----
  fw_refresh
  if ! command -v ufw >/dev/null 2>&1; then
    chk_bad "ufw 未安装"
  elif [[ "$(fw_state)" != "active" ]]; then
    chk_bad "ufw 未启用"
  else
    chk_ok "ufw 已启用（规则 $(fw_rule_count) 条）"
    if [[ -n "${actual}" ]] && fw_has_rule "${actual}/tcp"; then
      chk_ok "ufw 已放行当前 SSH 端口 ${actual}/tcp"
    else
      chk_bad "ufw 未放行当前 SSH 端口 ${actual:-?}/tcp"
    fi
    # 不再从缓存推断历史旧端口：规则全量在报告里，由人工核对
    chk_warn "历史端口无法自动判定：请人工核对下方规则中不再需要的历史 SSH 端口已移除（本程序不保存旧端口）"
  fi

  # ---- fail2ban ----
  if ! command -v fail2ban-client >/dev/null 2>&1; then
    chk_bad "fail2ban 未安装"
  elif systemctl is-active --quiet fail2ban && fail2ban-client status sshd >/dev/null 2>&1; then
    chk_ok "fail2ban sshd jail 运行中"
    # jail 端口：未写 port 时 fail2ban 用默认端口 22
    jail_raw="$(jail_val port)"
    jail_raw="${jail_raw//[[:space:]]/}"
    if [[ ! -f "${JAIL}" || -z "${actual}" ]]; then
      chk_warn "无法确认 jail 端口与 sshd 一致（缺 jail.local 或读不到 sshd 端口），请人工核对 ${JAIL}"
    elif [[ "${jail_raw:-22}" == "${actual}" ]]; then
      chk_ok "jail.local 端口与 sshd 一致（${actual}）"
    elif [[ -z "${jail_raw}" ]]; then
      chk_bad "jail.local 未写 port：fail2ban 盯默认端口 22，而 sshd 在 ${actual}——该端口的爆破拦不住"
    elif [[ "${jail_raw}" =~ ^[0-9]+$ ]]; then
      chk_bad "jail.local 端口 ${jail_raw} != sshd 实际端口 ${actual}：fail2ban 封的是 ${jail_raw} 的流量"
    else
      chk_warn "jail.local 的 port 写法（${jail_raw}）非纯数字，无法判定是否覆盖 ${actual}"
    fi
  else
    chk_bad "fail2ban 未运行或 sshd jail 未启用"
  fi

  # ---- 自动安全更新 ----
  if ua_enabled; then chk_ok "unattended-upgrades 已启用"; else chk_bad "unattended-upgrades 未正确配置（检查 ${UA_FILE}）"; fi
  if command -v needrestart >/dev/null 2>&1; then
    chk_ok "needrestart 已安装（升级后会提示重启受影响服务）"
  else
    chk_bad "needrestart 未安装（自动更新后服务不重启，libc/openssl 补丁不生效）"
  fi

  # ---- 黄灯项 ----
  if swap_active; then chk_ok "swap 已启用"; else chk_warn "swap 未启用（如内存充裕可接受）"; fi
  cc="$(bbr_cc)"
  if [[ "${cc}" == "bbr" ]]; then chk_ok "BBR 已启用"; else chk_warn "BBR 未启用（当前 ${cc:-未知}）"; fi
  if ntp_active; then chk_ok "NTP 时间同步正常"; else chk_warn "NTP 未激活"; fi
  disk_usage="$(df -P / | awk 'NR==2{gsub(/%/,""); print $5}')"
  if [[ "${disk_usage:-100}" -lt 90 ]]; then chk_ok "根分区使用率 ${disk_usage}%"; else chk_warn "根分区使用率 ${disk_usage:-?}%（≥90%）"; fi
  if [[ -f /var/run/reboot-required ]]; then chk_warn "存在 reboot-required，建议重启"; else chk_ok "无需重启"; fi

  # ---- 报告：只由实时检查结果生成 ----
  local hostn date_str os_name
  hostn="$(hostname)"
  date_str="$(date '+%Y-%m-%d %H:%M:%S')"
  os_name="$(grep PRETTY_NAME /etc/os-release 2>/dev/null | cut -d'"' -f2)" || true
  {
    printf '# 1804 VPS Setup 终检报告\n\n'
    printf -- '- 脚本版本： v%s\n' "${APP_VERSION}"
    printf -- '- 主机： %s\n' "${hostn}"
    printf -- '- 时间： %s\n' "${date_str}"
    printf -- '- 发行版： %s\n' "${os_name:-未知}"
    echo ""
    printf '## 当前系统状态（实时读取，非缓存）\n\n'
    printf -- '- SSH 端口（sshd -T）： %s\n' "${actual:-未知}"
    allow_users="$(sshd_allowusers_raw "${eff}")"
    printf -- '- AllowUsers（sshd -T）： %s\n' "${allow_users:-未限制}"
    printf -- '- 管理员用户（本次进程）： %s\n' "${ADMIN_USER:-未确定}"
    printf -- '- ufw： %s（入站默认 %s / 出站默认 %s，规则 %s 条）\n' "$(fw_state)" "$(fw_default_in)" "$(fw_default_out)" "$(fw_rule_count)"
    printf -- '- fail2ban： %s；jail port = %s\n' "$(systemctl is-active fail2ban 2>/dev/null || true)" "${jail_raw:-未写入}"
    printf -- '- swap： %s；swappiness = %s\n' "$(swap_summary)" "$(swappiness_now)"
    printf -- '- BBR： %s；qdisc = %s\n' "$(bbr_cc)" "$(bbr_qdisc)"
    printf -- '- 自动安全更新： %s\n' "$(ua_state)"
    echo ""
    printf '## ufw 规则（人工核对：不再需要的历史 SSH 端口应已移除）\n\n'
    if [[ "$(fw_state)" == "active" ]]; then
      printf '```\n%s\n```\n' "${FW_RAW}"
    else
      printf '```\n%s\n```\n' "${FW_ADDED}"
    fi
    echo ""
    printf '## 检查结果（通过 %s / 红灯 %s / 提示 %s）\n\n' "${V_OK}" "${V_RED}" "${V_YEL}"
    if (( ${#V_LINES[@]} > 0 )); then
      printf '%s\n' "${V_LINES[@]}"
    fi
  } > "${REPORT}" || true

  printf '\n'
  if [[ -s "${REPORT}" ]]; then
    log "报告已写入 ${REPORT}"
  else
    warn "报告写入失败（${REPORT}）：检查 /root 是否可写；检查结果仍在上方屏幕输出中"
  fi
  if [[ "${V_RED}" -gt 0 ]]; then
    warn "存在 ${V_RED} 项红灯：安全基线未达成"
    return 1
  fi
  log "无红灯。核对报告后在云平台创建最终 Snapshot。"
  return 0
}

_print_indented_block() {
  local line
  [[ -n "$1" ]] || return 0
  while IFS= read -r line; do
    [[ -n "${line}" ]] && printf '  %s\n' "${line}"
  done <<< "$1"
}

run_sysinfo() {
  printf '%s── 本机硬件、流量与监听端口概览（只读） ──%s\n' "${C_B}" "${C_0}"
  printf '\n%s[系统与硬件]%s\n' "${C_D}" "${C_0}"
  ui_kv "主机名" "$(sys_hostname)"
  ui_kv "发行版" "$(sys_os_pretty)"
  ui_kv "内核" "$(sys_kernel)"
  ui_kv "架构" "$(sys_arch)"
  ui_kv "CPU 型号" "$(sys_cpu_model)"
  ui_kv "CPU 核数" "$(sys_cpu_cores)"
  ui_kv "系统负载" "$(sys_loadavg)"
  ui_kv "运行时长" "$(sys_uptime)"

  printf '\n%s[资源占用]%s\n' "${C_D}" "${C_0}"
  ui_kv "物理内存" "$(sys_mem_summary)"
  ui_kv "Swap" "$(sys_swap_mem_summary)"
  printf '  挂载点使用率：\n'
  _print_indented_block "$(sys_disk_usage)"

  printf '\n%s[网络与监听端口]%s\n' "${C_D}" "${C_0}"
  printf '  网卡地址（ip -br addr）：\n'
  _print_indented_block "$(sys_net_addrs)"
  printf '  网卡累计流量（/proc/net/dev）：\n'
  _print_indented_block "$(sys_net_traffic)"
  printf '  当前监听端口（ss -tulnp）：\n'
  _print_indented_block "$(sys_listen_ports)"
  return 0
}

run_service_audit() {
  printf '%s── 服务异常与登录审计排障（只读） ──%s\n' "${C_B}" "${C_0}"

  printf '\n%s[失败的 systemd 单元（systemctl --failed）]%s\n' "${C_D}" "${C_0}"
  _print_indented_block "$(diag_failed_units)"

  printf '\n%s[关键服务状态]%s\n' "${C_D}" "${C_0}"
  _print_indented_block "$(diag_key_services)"

  printf '\n%s[近期登录记录（last -n 10）]%s\n' "${C_D}" "${C_0}"
  _print_indented_block "$(diag_last_logins)"

  printf '\n%s[近期失败登录（lastb -n 10）]%s\n' "${C_D}" "${C_0}"
  _print_indented_block "$(diag_lastb_failures)"

  printf '\n%s[近期 SSH 认证失败日志（journalctl）]%s\n' "${C_D}" "${C_0}"
  _print_indented_block "$(diag_ssh_auth_journal)"

  printf '\n  %s提示：如需查看指定服务完整近期日志，可返回选「5) 按服务名查看近期日志」。%s\n' "${C_D}" "${C_0}"
  return 0
}

run_unit_journal() {
  local unit out="" rc=0
  printf '%s── 按服务名查看近期日志（journalctl，只读） ──%s\n' "${C_B}" "${C_0}"
  if ! command -v journalctl >/dev/null 2>&1 || ! systemd_present; then
    warn "未检测到运行中的 systemd 或 journalctl，无法查看服务日志"
    return 0
  fi
  printf '  常见服务：ssh、ufw、fail2ban、unattended-upgrades、cron\n'
  unit="$(ask_input_opt "输入服务单元名（如 ssh、fail2ban、nginx）" v_unit_name "取消")" \
    || { die_action "输入中断"; return 1; }
  if [[ -z "${unit}" ]]; then
    log "已取消查看日志"
    return 0
  fi
  printf '\n%s[journalctl -u %s -n 50 --no-pager]%s\n' "${C_D}" "${unit}" "${C_0}"
  out="$(LC_ALL=C journalctl -u "${unit}" -n 50 --no-pager 2>&1)" || rc=$?
  out="${out//$'\r'/}"
  if (( rc != 0 )); then
    warn "journalctl 查询 ${unit} 返回异常（exit ${rc}）"
    [[ -n "${out}" ]] && _print_indented_block "${out}"
    return 0
  fi
  if [[ -z "${out}" ]]; then
    printf '  无日志记录（%s）\n' "${unit}"
  else
    _print_indented_block "${out}"
  fi
  return 0
}

run_disk_scan() {
  local target rc=0
  printf '%s── 磁盘大目录定位（ncdu / du，只读） ──%s\n' "${C_B}" "${C_0}"
  printf '  常用目录：/、/var、/home、/root、/usr\n'
  target="$(ask_input_def "扫描目录路径" v_scan_path "/")" \
    || { die_action "输入中断"; return 1; }
  if command -v ncdu >/dev/null 2>&1; then
    log "调用 ncdu 只读扫描 ${target}（按 q 退出 ncdu）"
    ncdu -r -x "${target}" || rc=$?
    if (( rc == 0 )); then
      return 0
    fi
    warn "ncdu 退出异常（exit ${rc}），降级使用 du 列出大目录 Top 20"
  else
    log "未安装 ncdu，降级使用 du 列出 ${target} 大目录 Top 20（同文件系统）"
  fi
  printf '\n%s[du -x -h -d 1 %s（Top 20）]%s\n' "${C_D}" "${target}" "${C_0}"
  _print_indented_block "$(diag_du_top "${target}")"
  return 0
}

run_cron_audit() {
  auto_detect_admin
  printf '%s── 定时任务总览（timers / cron，只读） ──%s\n' "${C_B}" "${C_0}"

  printf '\n%s[systemd timers（systemctl list-timers --all）]%s\n' "${C_D}" "${C_0}"
  _print_indented_block "$(diag_timers)"

  printf '\n%s[root crontab（crontab -u root -l）]%s\n' "${C_D}" "${C_0}"
  _print_indented_block "$(diag_user_crontab root)"

  printf '\n%s[当前管理员 crontab]%s\n' "${C_D}" "${C_0}"
  if [[ -n "${ADMIN_USER}" && "${ADMIN_USER}" != "root" ]] && user_exists "${ADMIN_USER}"; then
    printf '  管理员：%s\n' "${ADMIN_USER}"
    _print_indented_block "$(diag_user_crontab "${ADMIN_USER}")"
  else
    printf '  未确定当前管理员（仅检查 root；可在主菜单 4 指定管理员后再查看）\n'
  fi

  printf '\n%s[%s 概览]%s\n' "${C_D}" "${CRON_D_DIR}" "${C_0}"
  _print_indented_block "$(diag_cron_d)"
  return 0
}

run_proc_oom() {
  printf '%s── 进程资源 Top 与 OOM Killer 排查（只读） ──%s\n' "${C_B}" "${C_0}"

  printf '\n%s[内存占用 Top 10 进程（ps --sort=-%%mem）]%s\n' "${C_D}" "${C_0}"
  _print_indented_block "$(diag_top_mem)"

  printf '\n%s[CPU 占用 Top 10 进程（ps --sort=-%%cpu）]%s\n' "${C_D}" "${C_0}"
  _print_indented_block "$(diag_top_cpu)"

  printf '\n%s[内核 OOM Killer 记录（journalctl -k / dmesg）]%s\n' "${C_D}" "${C_0}"
  _print_indented_block "$(diag_oom_events)"

  printf '\n  %s提示：若服务无故退出且存在 OOM 记录，可回主菜单 7 检查或扩容 Swap。%s\n' "${C_D}" "${C_0}"
  return 0
}

bk_restore_hint() {
  local bak_file="$1" live_file="$2" base
  base="$(basename "${bak_file}")"
  printf '\n'
  if [[ "${base}" == "authorized_keys" ]]; then
    printf '  %s提示：%sauthorized_keys 属用户级文件，无法仅凭文件名确定所属账号（如 /home/<用户>/.ssh/authorized_keys 或 /root/.ssh/authorized_keys）。\n' "${C_Y}" "${C_0}"
    printf '  人工恢复参考：cp -a %q /home/<用户>/.ssh/authorized_keys && chmod 600 /home/<用户>/.ssh/authorized_keys\n' "${bak_file}"
    return 0
  fi
  if [[ -z "${live_file}" ]]; then
    printf '  %s提示：%s未匹配到固定系统路径（若为 sudoers 片段请恢复至 %s/<用户> 并执行 chmod 0440 && visudo -c）。\n' "${C_Y}" "${C_0}" "${SUDOERS_D_DIR}"
    printf '  人工恢复参考：cp -a %q <目标路径>\n' "${bak_file}"
    return 0
  fi
  printf '  %s人工恢复命令（本中心只读，不自动写盘）：%s\n' "${C_D}" "${C_0}"
  printf '    cp -a %q %q\n' "${bak_file}" "${live_file}"
  case "${base}" in
    01-hardening.conf)
      printf '  后续校验：sshd -t && systemctl reload ssh（或使用主菜单 5 -> 9 恢复）\n'
      ;;
    jail.local)
      printf '  后续校验：fail2ban-client -t && systemctl restart fail2ban\n'
      ;;
    fstab|fstab.[0-9]*)
      printf '  后续校验：findmnt --verify\n'
      ;;
    99-swappiness.conf)
      printf '  后续应用：sysctl -p %q\n' "${live_file}"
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

bk_inspect_file() {
  local bak_file="$1" mode="${2:-diff}"
  local live_file bak_link live_link diff_out="" diff_rc=0
  [[ -e "${bak_file}" || -L "${bak_file}" ]] || { warn "备份文件不存在：${bak_file}"; return 1; }
  live_file="$(bk_target_path "${bak_file}")"

  printf '\n  备份文件：%s\n' "${bak_file}"
  printf '  目标路径：%s\n' "${live_file:-未知（需人工确认所属路径）}"

  if [[ -L "${bak_file}" ]]; then
    bak_link="$(readlink "${bak_file}" 2>/dev/null || printf '未知')"
    printf '  备份内容（符号链接）：-> %s\n' "${bak_link}"
    if [[ -n "${live_file}" ]]; then
      if [[ -L "${live_file}" ]]; then
        live_link="$(readlink "${live_file}" 2>/dev/null || printf '未知')"
        printf '  当前系统（符号链接）：-> %s\n' "${live_link}"
        if [[ "${bak_link}" == "${live_link}" ]]; then
          printf '  对比结果：符号链接目标一致（无差异）\n'
        else
          printf '  对比结果：符号链接目标不同\n'
        fi
      elif [[ -e "${live_file}" ]]; then
        printf '  当前系统：存在常规文件或目录（非符号链接）\n'
      else
        printf '  当前系统文件不存在（%s）\n' "${live_file}"
      fi
    fi
    bk_restore_hint "${bak_file}" "${live_file}"
    return 0
  fi

  if [[ "${mode}" == "full" ]]; then
    printf '\n%s[备份文件完整内容]%s\n' "${C_D}" "${C_0}"
    cat "${bak_file}" 2>/dev/null || warn "读取备份文件失败：${bak_file}"
    bk_restore_hint "${bak_file}" "${live_file}"
    return 0
  fi

  if [[ -z "${live_file}" ]]; then
    printf '\n%s[无法自动定位系统目标路径，以下展示备份文件内容]%s\n' "${C_D}" "${C_0}"
    cat "${bak_file}" 2>/dev/null || warn "读取备份文件失败：${bak_file}"
  elif [[ ! -e "${live_file}" && ! -L "${live_file}" ]]; then
    printf '\n%s[当前系统对应文件不存在，以下展示备份文件内容]%s\n' "${C_D}" "${C_0}"
    cat "${bak_file}" 2>/dev/null || warn "读取备份文件失败：${bak_file}"
  elif ! command -v diff >/dev/null 2>&1; then
    warn "未安装 diff 命令，以下展示备份文件内容"
    cat "${bak_file}" 2>/dev/null || warn "读取备份文件失败：${bak_file}"
  else
    diff_out="$(LC_ALL=C diff -u "${bak_file}" "${live_file}" 2>&1)" || diff_rc=$?
    if (( diff_rc == 0 )); then
      printf '\n  对比结果：备份与当前系统文件完全一致（无差异）\n'
    elif (( diff_rc == 1 )); then
      printf '\n%s[unified diff: 备份 (-) vs 当前系统 (+)]%s\n' "${C_D}" "${C_0}"
      printf '%s\n' "${diff_out}"
    else
      warn "diff 对比返回异常（exit ${diff_rc}），以下展示输出与备份文件内容"
      [[ -n "${diff_out}" ]] && _print_indented_block "${diff_out}"
      cat "${bak_file}" 2>/dev/null || true
    fi
  fi
  bk_restore_hint "${bak_file}" "${live_file}"
  return 0
}

run_backup_browser() {
  local -a dirs=() files=()
  local d f fname fnames tgt dir_pick dir file_pick file mode_pick i
  printf '%s── 备份浏览与差异对比中心（只读） ──%s\n' "${C_B}" "${C_0}"
  mapfile -t dirs < <(bk_list_dirs)
  if (( ${#dirs[@]} == 0 )); then
    log "暂无有效备份快照（目录 ${BK_ROOT} 不存在或无 YYYYmmdd-HHMMSS 备份）"
    return 0
  fi

  while :; do
    printf '\n可用备份快照（新 -> 旧，目录：%s）：\n' "${BK_ROOT}"
    i=1
    for d in "${dirs[@]}"; do
      fnames=""
      while IFS= read -r fname; do
        [[ -n "${fname}" ]] || continue
        fnames+="${fnames:+, }$(basename "${fname}")"
      done < <(bk_list_files "${d}")
      printf '  %d) %s  [%s]\n' "${i}" "$(basename "${d}")" "${fnames:-空目录}"
      i=$((i + 1))
    done
    ask_menu "选择备份时间戳" "${#dirs[@]}" "返回"
    dir_pick="${UI_REPLY}"
    [[ "${dir_pick}" == "0" ]] && return 0
    dir="${dirs[$((dir_pick - 1))]}"

    while :; do
      mapfile -t files < <(bk_list_files "${dir}")
      if (( ${#files[@]} == 0 )); then
        warn "该备份目录为空：$(basename "${dir}")"
        break
      fi
      printf '\n备份目录 %s 中的文件：\n' "$(basename "${dir}")"
      i=1
      for f in "${files[@]}"; do
        tgt="$(bk_target_path "${f}")"
        printf '  %d) %s -> %s\n' "${i}" "$(basename "${f}")" "${tgt:-需人工确认目标路径}"
        i=$((i + 1))
      done
      ask_menu "选择文件" "${#files[@]}" "返回快照列表"
      file_pick="${UI_REPLY}"
      [[ "${file_pick}" == "0" ]] && break
      file="${files[$((file_pick - 1))]}"

      while :; do
        printf '\n已选文件：%s\n' "${file}"
        ui_item 1 "与当前系统配置对比（diff -u + 人工恢复命令）"
        ui_item 2 "查看备份文件完整内容（+ 人工恢复命令）"
        ui_quit "返回文件列表"
        ask_menu "选择操作" 2 "返回文件列表"
        mode_pick="${UI_REPLY}"
        case "${mode_pick}" in
          0) break ;;
          1) bk_inspect_file "${file}" "diff" ;;
          2) bk_inspect_file "${file}" "full" ;;
        esac
      done
    done
  done
}

verify_menu() {
  local r_state sshp fw_s st_ssh st_fw st_bk
  local -a bk_dirs=()
  while :; do
    fw_refresh
    fw_s="$(fw_state)"
    sshp="$(sshd_port)"
    mapfile -t bk_dirs < <(bk_list_dirs)
    if [[ -f "${REPORT}" ]]; then
      r_state="$(ui_badge ok "已存在（$(date -r "${REPORT}" '+%Y-%m-%d %H:%M:%S' 2>/dev/null || printf '时间未知')）")"
    else
      r_state="$(ui_badge none "尚未生成")"
    fi
    if [[ -n "${sshp}" ]]; then st_ssh="$(ui_badge ok "${sshp}")"
    else st_ssh="$(ui_badge err "未知")"; fi
    case "${fw_s}" in
      active) st_fw="$(ui_badge ok "active")" ;;
      未安装) st_fw="$(ui_badge none "未安装")" ;;
      *)      st_fw="$(ui_badge warn "${fw_s}")" ;;
    esac
    if (( ${#bk_dirs[@]} > 0 )); then st_bk="$(ui_badge ok "${#bk_dirs[@]} 份")"
    else st_bk="$(ui_badge none "0 份")"; fi

    scr_clear
    ui_box_top "终检与报告 / 排障"
    ui_box_sec "当前状态"
    ui_box_kv "报告路径" "${REPORT}"
    ui_box_kv "报告状态" "${r_state}"
    ui_box_kv "SSH 端口" "${st_ssh}"
    ui_box_kv "UFW"      "${st_fw}"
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
    ui_box_item 9 "备份浏览与差异对比中心（只读）"
    ui_box_quit
    ui_box_end
    ask_menu "选择操作" 9
    case "${UI_REPLY}" in
      0) return 0 ;;
      1) act run_verify || true ;;
      2)
        if [[ -f "${REPORT}" ]]; then cat "${REPORT}"; else warn "报告尚未生成"; fi
        ;;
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
mirror_execute_linuxmirrors() {
  exec_linuxmirrors_script "换源" "${LINUXMIRRORS_URL}"
}

mirror_info_menu() {
  local line
  scr_clear
  ui_box_top "系统换源（LinuxMirrors 第三方脚本）"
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
  local current tz backup_dir choice label
  local -a zones=(
    "Asia/Shanghai"
    "UTC"
    "Asia/Tokyo"
    "Asia/Singapore"
    "Europe/London"
    "America/New_York"
  )
  current="$(cur_tz)"
  printf '当前时区：%s\n' "${current}"
  printf '常用时区：\n'
  local i
  for i in "${!zones[@]}"; do
    label="${zones[i]}"
    (( i == 0 )) && label+="（推荐）"
    printf '  %d) %s\n' "$((i + 1))" "${label}"
  done
  ask_menu "选择时区" "${#zones[@]}" "取消"
  choice="${UI_REPLY}"
  if [[ "${choice}" == "0" ]]; then
    log "已取消时区修改"
    return 0
  fi
  tz="${zones[$((choice - 1))]}"
  if ! timezone_valid "${tz}"; then
    die_action "系统不支持所选时区：${tz}"
    return 1
  fi
  if [[ "${tz}" == "${current}" ]]; then
    log "时区已是 ${tz}，未修改"
    return 0
  fi
  if ! ask_yesno "确认将时区从 ${current} 改为 ${tz}？" n; then
    log "已取消时区修改"
    return 0
  fi
  backup_dir="$(backup_file /etc/localtime)" || {
    die_action "备份 /etc/localtime 失败，未修改时区"
    return 1
  }
  if [[ -z "${backup_dir}" || ( ! -e "${backup_dir}/localtime" && ! -L "${backup_dir}/localtime" ) ]]; then
    die_action "未能确认 /etc/localtime 备份，未修改时区"
    return 1
  fi
  if ! timedatectl set-timezone "${tz}"; then
    die_action "timedatectl 设置时区失败；原时区为 ${current}，备份位于 ${backup_dir}"
    return 1
  fi
  current="$(cur_tz)"
  if [[ "${current}" != "${tz}" ]]; then
    die_action "时区设置后复查为 ${current}，预期 ${tz}；备份位于 ${backup_dir}"
    return 1
  fi
  log "时区已设置为 ${tz}（复查通过）；原值备份位于 ${backup_dir}"
}

hostname_sync_hosts() {
  local new_h="$1" short_h entry hosts_dir tmp backup_dir=""
  short_h="${new_h%%.*}"
  if [[ "${short_h}" != "${new_h}" ]]; then
    entry="127.0.1.1 ${new_h} ${short_h}"
  else
    entry="127.0.1.1 ${new_h}"
  fi

  hosts_dir="$(dirname "${HOSTS_FILE}")"
  if ! mkdir -p "${hosts_dir}"; then
    die_action "无法创建目录 ${hosts_dir}"
    return 1
  fi
  if [[ -e "${HOSTS_FILE}" ]]; then
    backup_dir="$(backup_file "${HOSTS_FILE}")" || {
      die_action "备份 ${HOSTS_FILE} 失败，未修改 hosts"
      return 1
    }
    if [[ -z "${backup_dir}" || ! -e "${backup_dir}/$(basename "${HOSTS_FILE}")" ]]; then
      die_action "未能确认 ${HOSTS_FILE} 备份，未修改 hosts"
      return 1
    fi
  fi

  tmp="${HOSTS_FILE}.tmp.$$"
  if [[ -f "${HOSTS_FILE}" ]]; then
    if ! awk -v entry="${entry}" '
      {
        sub(/\r$/, "")
        if (!replaced && $0 ~ /^[[:space:]]*127\.0\.1\.1([[:space:]]|$)/) {
          print entry
          replaced = 1
          next
        }
        print $0
      }
      END {
        if (!replaced) print entry
      }
    ' "${HOSTS_FILE}" > "${tmp}"; then
      rm -f -- "${tmp}"
      die_action "生成临时 hosts 文件失败"
      return 1
    fi
  else
    if ! printf '127.0.0.1 localhost\n%s\n' "${entry}" > "${tmp}"; then
      rm -f -- "${tmp}"
      die_action "生成临时 hosts 文件失败"
      return 1
    fi
  fi

  if ! chmod 644 "${tmp}" || ! mv -f "${tmp}" "${HOSTS_FILE}"; then
    rm -f -- "${tmp}"
    die_action "替换 ${HOSTS_FILE} 失败"
    return 1
  fi
  log "已同步 ${HOSTS_FILE}（${entry}）"
  return 0
}

hostname_do_set() {
  local cur new_h after h_dir tmp
  cur="$(sys_hostname)"
  printf '当前主机名：%s\n' "${cur}"
  new_h="$(ask_input_opt "输入新主机名（RFC 1123，如 vps-01 或 node.example.com）" v_hostname_opt "取消")" \
    || { die_action "输入中断"; return 1; }
  if [[ -z "${new_h}" ]]; then
    log "已取消主机名修改"
    return 0
  fi
  if [[ "${new_h}" == "${cur}" ]]; then
    if hosts_has_hostname "${cur}"; then
      log "主机名已是 ${new_h}，未修改"
      return 0
    fi
    if ask_yesno "主机名已是 ${cur}，但 ${HOSTS_FILE} 缺少映射；现在同步写入 ${HOSTS_FILE}？" y; then
      hostname_sync_hosts "${cur}" || return 1
    else
      log "未修改主机名与 ${HOSTS_FILE}"
    fi
    return 0
  fi
  if ! ask_yesno "确认将主机名从 ${cur} 改为 ${new_h}（并同步更新 ${HOSTS_FILE}）？" n; then
    log "已取消主机名修改"
    return 0
  fi

  if command -v hostnamectl >/dev/null 2>&1 && systemd_present; then
    if ! hostnamectl set-hostname "${new_h}"; then
      die_action "hostnamectl set-hostname ${new_h} 失败"
      return 1
    fi
  else
    warn "未检测到运行中的 systemd 或 hostnamectl，使用降级方式更新 ${HOSTNAME_FILE}"
    h_dir="$(dirname "${HOSTNAME_FILE}")"
    if ! mkdir -p "${h_dir}"; then
      die_action "无法创建目录 ${h_dir}"
      return 1
    fi
    if [[ -e "${HOSTNAME_FILE}" ]]; then
      backup_file "${HOSTNAME_FILE}" >/dev/null || {
        die_action "备份 ${HOSTNAME_FILE} 失败，未修改主机名"
        return 1
      }
    fi
    tmp="${HOSTNAME_FILE}.tmp.$$"
    if ! printf '%s\n' "${new_h}" > "${tmp}" || ! chmod 644 "${tmp}" || ! mv -f "${tmp}" "${HOSTNAME_FILE}"; then
      rm -f -- "${tmp}"
      die_action "写入 ${HOSTNAME_FILE} 失败"
      return 1
    fi
    if command -v hostname >/dev/null 2>&1; then
      hostname "${new_h}" 2>/dev/null || warn "当前环境无法直接调用 hostname 更新运行态（重启后生效）"
    fi
  fi

  hostname_sync_hosts "${new_h}" || return 1

  after="$(sys_hostname)"
  if [[ "${after}" == "${new_h}" ]]; then
    log "主机名已设置为 ${new_h}（复查通过）"
  else
    warn "主机名配置已写入并同步 ${HOSTS_FILE}，但当前探测返回 ${after}（预期 ${new_h}；容器环境或当前会话可能需重连生效）"
  fi
  return 0
}

ntp_do_repair() {
  local svc="" st_out="" tries=0 rc=0
  if ntp_active; then
    log "NTP 时间同步已是 active（已满足，未修改）"
    return 0
  fi
  if ! command -v timedatectl >/dev/null 2>&1 || ! command -v systemctl >/dev/null 2>&1 || ! systemd_present; then
    warn "未检测到运行中的 systemd 或 timedatectl，无法通过 systemd 启用 NTP（容器环境通常共享宿主机时钟）"
    return 0
  fi

  svc="$(ntp_detect_service)"
  if [[ -n "${svc}" ]]; then
    log "检测到现有时间同步服务：${svc}"
    if ! ask_yesno "确认启用 ${svc} 并开启 NTP 时间同步？" y; then
      log "已取消 NTP 修复"
      return 0
    fi
    if ! systemctl enable --now "${svc}"; then
      warn "systemctl enable --now ${svc} 返回异常，继续尝试 timedatectl set-ntp true"
    fi
    timedatectl set-ntp true 2>/dev/null || rc=$?
    if (( rc != 0 )) && [[ "${svc}" == "systemd-timesyncd" ]]; then
      die_action "启用 NTP 时间同步失败（timedatectl set-ntp true 失败）"
      return 1
    fi
  else
    warn "未检测到已安装的 chrony 或 systemd-timesyncd 服务"
    if ! ask_yesno "是否安装 systemd-timesyncd 并开启 NTP 时间同步？" n; then
      log "已取消安装，未修改 NTP 配置"
      return 0
    fi
    apt_install_pkgs systemd-timesyncd || { die_action "安装 systemd-timesyncd 失败"; return 1; }
    svc="systemd-timesyncd"
    systemctl enable --now systemd-timesyncd || true
    if ! timedatectl set-ntp true; then
      die_action "启用 NTP 时间同步失败（timedatectl set-ntp true 失败）"
      return 1
    fi
  fi

  while (( tries < 2 )); do
    if ntp_active; then
      log "NTP 时间同步已启用（active，服务：${svc}）"
      return 0
    fi
    (( tries == 0 )) && sleep 1
    tries=$((tries + 1))
  done

  warn "已尝试启用 NTP（${svc}），但 timedatectl 仍显示 NTP 未 active"
  st_out="$(LC_ALL=C timedatectl status 2>/dev/null || true)"
  if [[ -n "${st_out}" ]]; then
    _print_indented_block "${st_out//$'\r'/}"
  fi
  warn "可能原因：容器环境（LXC/OpenVZ）禁止修改系统时钟、UDP 123 出站被拦截，或服务尚未同步完成。"
  warn "排查建议：systemctl status ${svc} && timedatectl timesync-status"
  return 1
}


timezone_menu() {
  local current hostn st_host st_tz st_ntp
  while :; do
    hostn="$(sys_hostname)"
    current="$(cur_tz)"
    if [[ "${hostn}" == "不可用" || -z "${hostn}" ]]; then
      st_host="$(ui_badge warn "${hostn:-不可用}")"
    elif hosts_has_hostname "${hostn}"; then
      st_host="$(ui_badge ok "${hostn}")"
    else
      st_host="$(ui_badge warn "${hostn}（hosts 未映射）")"
    fi
    if [[ "${current}" == "未知" || -z "${current}" ]]; then
      st_tz="$(ui_badge warn "${current:-未知}")"
    else
      st_tz="$(ui_badge ok "${current}")"
    fi
    if ntp_active; then
      st_ntp="$(ui_badge ok "active")"
    else
      st_ntp="$(ui_badge warn "未 active")"
    fi
    scr_clear
    ui_box_top "主机名、时区与时间同步"
    ui_box_sec "当前状态"
    ui_box_kv "主机名"   "${st_host}"
    ui_box_kv "当前时区" "${st_tz}"
    ui_box_kv "NTP"      "${st_ntp}"
    ui_box_sec "操作"
    ui_box_item 1 "修改时区（从常用时区中选择）"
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

do_standard_init() {
  local cur target tz change_sources=0 size_mb
  scr_clear
  ui_box_top "标准初始化" "按步骤引导：系统更新 → 时区/NTP → 用户/密钥 → UFW/SSH → fail2ban → Swap → BBR → 终检"
  ui_box_line "${C_D}每一步只修改未达标项；任何安全检查失败都会中止剩余步骤。${C_0}"
  ui_box_end
  if ask_yesno "标准初始化开始前是否换源（将在 Snapshot 确认后展示命令并询问执行）？" n; then
    change_sources=1
  fi


  # ---- 步骤 1：环境概览 + Snapshot 闸门 ----
  step_banner 1 "环境概览与云平台确认"
  printf '  发行版： %s\n' "$(grep PRETTY_NAME /etc/os-release 2>/dev/null | cut -d'"' -f2)" || true
  printf '  CPU：    %s 核\n' "$(nproc 2>/dev/null || printf '未知')"
  printf '  内存：   %s\n' "$(LC_ALL=C free -h 2>/dev/null | awk '/^Mem:/{print $2}')" || true
  printf '  磁盘：   %s\n' "$(df -h / 2>/dev/null | awk 'NR==2{print $2"（已用 "$5"）"}')" || true
  cur="$(sshd_port)"
  printf '  SSH 端口： %s\n' "${cur:-$(ui_no '未知（sshd -T 失败）')}"
  printf '\n'
  printf '  %s在开始前请确认：%s\n' "${C_Y}" "${C_0}"
  printf '    1) 已在云平台创建初始 Snapshot（锁死后唯一退路）\n'
  printf '    2) 已知晓云平台安全组当前放行的 SSH 端口\n'
  printf '    3) 本地已准备好 SSH 密钥\n'
  if ! ask_yesno "以上三项都已确认，开始系统修改？" n; then
    return 1
  fi
  if (( change_sources )); then
    printf '\n%s== 可选准备步骤 · 系统换源 ==%s\n' "${C_B}" "${C_0}"
    mirror_instructions
    if ask_yesno "已阅读以上免责声明并自愿承担风险，是否立即执行换源命令？" n; then
      mirror_execute_linuxmirrors || { flow_abort "换源脚本未成功完成，未继续系统更新"; return 1; }
    else
      scr_pause "未自动执行；如你在另一终端手动换源，完成后按回车（Ctrl-C 中止）…"
      if ! ask_yesno "换源已完成（且第三方脚本未升级软件包），继续系统更新？" n; then
        flow_abort "未确认换源完成，未继续系统更新"
        return 1
      fi
    fi
  fi


  # ---- 步骤 2：系统更新与基础工具 ----
  step_banner 2 "系统更新与基础工具"
  apt_update_index || { flow_abort "apt 索引刷新失败，未继续后续步骤"; return 1; }
  apt_full_upgrade || { flow_abort "系统升级失败，未继续后续步骤"; return 1; }
  install_missing_base || { flow_abort "必要包安装失败，未继续后续步骤"; return 1; }
  base_do_extra || { flow_abort "可选工具安装失败，未继续后续步骤"; return 1; }
  ua_enable || { flow_abort "自动安全更新启用失败，未继续后续步骤"; return 1; }
  maybe_reboot

  # ---- 步骤 3：时区与 NTP ----
  step_banner 3 "时区与 NTP"
  tz="$(cur_tz)"
  printf '  当前时区： %s\n' "${tz}"
  if ! timezone_valid "${tz}"; then
    flow_abort "当前时区无效或无法读取；请回主菜单 3 设置有效时区后重跑"
    return 1
  fi
  if ntp_active; then
    printf '  NTP： %s\n' "$(ui_yes 'active ✓')"
    log "有效时区与 NTP 已满足"
  else
    printf '  NTP： %s\n' "$(ui_no '未激活 ⚠')"
    warn "本程序不修改 NTP。可回主菜单 3（项 3）启用修复，或在另一个终端处理并检查 timedatectl。"
    scr_pause "完成后按回车重新检测（Ctrl-C 中止）…"
    if ! ntp_active; then
      flow_abort "NTP 仍未 active，未继续后续步骤"
      return 1
    fi
    log "有效时区与 NTP 已达标"
  fi
  local cur_host
  cur_host="$(sys_hostname)"
  if [[ -z "${cur_host}" || "${cur_host}" == "不可用" ]]; then
    warn "无法读取当前主机名，跳过 ${HOSTS_FILE} 映射检查"
  elif hosts_has_hostname "${cur_host}"; then
    log "主机名与 hosts 映射：${cur_host}（已满足）"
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


  # ---- 步骤 4：管理员账号、密码、sudo、公钥 ----
  step_banner 4 "管理员账号与密钥"
  resolve_admin_user --allow-new || { flow_abort "未指定管理员账号，未继续"; return 1; }
  if user_exists "${ADMIN_USER}"; then
    log "用户 ${ADMIN_USER} 已存在"
    if ! usermod -aG sudo "${ADMIN_USER}"; then
      flow_abort "把 ${ADMIN_USER} 加入 sudo 组失败，未继续"
      return 1
    fi
  else
    log "创建用户 ${ADMIN_USER}"
    if ! add_nonroot_user "${ADMIN_USER}"; then
      flow_abort "创建用户 ${ADMIN_USER} 失败（见上方 adduser 输出），未继续"
      return 1
    fi
    if ! user_exists "${ADMIN_USER}"; then
      flow_abort "adduser 返回成功但 ${ADMIN_USER} 仍不存在，未继续"
      return 1
    fi
    if ! usermod -aG sudo "${ADMIN_USER}"; then
      flow_abort "用户 ${ADMIN_USER} 已创建，但加入 sudo 组失败，未继续"
      return 1
    fi
    log "已创建 ${ADMIN_USER} 并加入 sudo 组"
  fi
  if [[ "$(pw_state "${ADMIN_USER}")" == "P" ]]; then
    log "登录密码已设置（已满足）"
  else
    warn "用户 ${ADMIN_USER} 尚无可用密码"
    if ask_yesno "现在设置登录密码？" y; then
      if ! user_do_password; then
        flow_abort "登录密码未设置成功，未继续"
        return 1
      fi
    else
      warn "跳过密码：仅密钥登录仍可用，但 sudo 需要密码或免密"
    fi
  fi
  local sudo_st
  sudo_st="$(sudo_state "${ADMIN_USER}")"
  if [[ "${sudo_st}" == "yes" ]]; then
    log "sudo 免密：已开启（已满足）"
  else
    log "sudo 免密当前有效状态：${sudo_st}"
    if ask_yesno "开启 sudo 免密（NOPASSWD）？" n; then
      if ! user_do_sudo --enable; then
        flow_abort "sudo 免密配置未成功，未继续"
        return 1
      fi
    fi
  fi
  if [[ "$(ak_count)" -eq 0 ]]; then
    warn "authorized_keys 中没有公钥——禁用密码后你将无法登录"
    if ! ask_yesno "现在追加公钥？" y; then
      flow_abort "没有公钥，继续会锁死登录"
      return 1
    fi
    if ! user_do_key_add; then
      flow_abort "写入公钥失败，未继续"
      return 1
    fi
    if [[ "$(ak_count)" -eq 0 ]]; then
      flow_abort "仍未写入公钥，继续会锁死登录"
      return 1
    fi
  else
    log "authorized_keys 已有 $(ak_count) 把公钥（已满足）"
  fi
  local cur_eff cur_au
  cur_eff="$(ssh_eff)"
  if ssh_root_only_allowusers; then
    flow_abort "sshd 有效 AllowUsers 仅允许 root；当前策略阻止 ${ADMIN_USER} 登录，未进行 SSH 加固"
    printf '  请先确保非 root 用户 %s 在现有 AllowUsers 规则中获准登录，保留当前 root 会话，验证该用户的密钥登录后再重跑。\n' "${ADMIN_USER}"
    return 1
  fi
  if [[ -n "${cur_eff}" ]] && ssh_allowusers_has_directive "${cur_eff}" && ! user_in_allowusers "${ADMIN_USER}" "${cur_eff}"; then
    cur_au="$(sshd_allowusers_raw "${cur_eff}")"
    flow_abort "sshd 有效 AllowUsers（${cur_au}）未包含 ${ADMIN_USER}；该用户无法通过第 4 步 SSH 密钥登录验证"
    printf '  请重跑并在第 4 步选择白名单内已有用户，或先在现有 AllowUsers 中放行 %s 并验证登录后再继续。\n' "${ADMIN_USER}"
    return 1
  fi
  cur="$(sshd_port)"
  if [[ -z "${cur}" ]]; then
    flow_abort "无法读取当前 SSH 端口，未继续管理员登录验证"
    return 1
  fi
  printf '\n'
  printf '  %s闸门：%s保持当前 root 会话开启；在新终端执行：\n' "${C_Y}" "${C_0}"
  printf '    ssh -o PreferredAuthentications=publickey -o PasswordAuthentication=no -p %s %s@<host>\n' "${cur}" "${ADMIN_USER}"
  printf '  密钥认证成功后，在新终端执行 sudo -v；命令退出码为 0 才通过。密码提示属于 sudo，不是 SSH 登录密码回退。\n'
  if ! ask_yesno "已用上述命令通过密钥登录，并以 sudo -v 验证 sudo？" n; then
    flow_abort "未确认密钥登录与 sudo 均可用，未继续 UFW/SSH 加固"
    return 1
  fi

  # ---- 步骤 5：UFW 先于 sshd ----
  step_banner 5 "UFW 与 SSH 加固"
  cur="$(sshd_port)"
  if [[ -z "${cur}" ]]; then
    flow_abort "读不到 sshd 当前端口（sshd -T 失败）"
    return 1
  fi
  if [[ "${cur}" == "22" || "${cur}" == "2222" ]]; then
    log "sshd 当前端口 ${cur}（常用端口），建议改用自定义端口"
    target="$(ask_input_def "目标 SSH 端口 1024-65535，避开 22/2222" v_ssh_port "$(rand_port)")" \
      || { flow_abort "输入中断，未取得目标 SSH 端口"; return 1; }
  else
    target="${cur}"
    log "sshd 已在自定义端口 ${cur}：沿用该端口"
  fi
  fw_prepare_for_ssh "${cur}" "${target}" || return 1
  if ! ssh_harden "${target}"; then
    flow_abort "SSH 加固未通过闸门，未继续 fail2ban"
    return 1
  fi

  # ---- 步骤 6：fail2ban ----
  step_banner 6 "fail2ban"
  if f2b_installed && fail2ban-client status sshd >/dev/null 2>&1 \
     && [[ "$(jail_val port)" == "$(sshd_port)" ]]; then
    log "fail2ban sshd jail 已就绪且端口一致（已满足）"
  else
    if ! f2b_apply; then
      flow_abort "fail2ban 未就绪或 jail 端口不一致，未继续后续步骤"
      return 1
    fi
  fi

  # ---- 步骤 7：Swap（自动：按内存定档 + swappiness=10） ----
  step_banner 7 "Swap"
  if swap_active; then
    log "swap 已启用（$(swap_summary)），跳过创建"
  else
    size_mb="$(swap_recommend_mb)"
    printf '  当前内存： %s；swap 未启用\n' "$(LC_ALL=C free -h 2>/dev/null | awk '/^Mem:/{print $2}')"
    printf '  将创建：   /swapfile %sM，写入 fstab 持久化，并设 vm.swappiness=10\n' "${size_mb}"
    if ask_yesno "按以上默认自动创建 swap？" y; then
      if ! run_swap_auto "${size_mb}"; then
        if swap_active; then
          warn "swap 已启用，但自动流程未全部完成（见上方说明）；可回菜单 7 复查 swappiness"
        else
          warn "Swap 未创建成功（见上方说明），继续后续步骤；可用菜单 7 手动处理"
        fi
      fi
    else
      log "跳过 Swap（内存充裕时可接受）"
    fi
  fi

  # ---- 步骤 8：BBR（只读：参数由用户自行从外部获取） ----
  step_banner 8 "BBR 与 TCP 调优"
  printf '  当前拥塞控制： %s（qdisc %s）\n' "$(bbr_cc)" "$(bbr_qdisc)"
  bbr_external_notes
  if ask_yesno "已按外部说明自行应用完成？" n; then
    printf '  重新检测：拥塞控制 = %s（qdisc %s）\n' "$(bbr_cc)" "$(bbr_qdisc)"
    if [[ "$(bbr_cc)" == "bbr" ]]; then
      log "BBR 已启用"
    else
      warn "拥塞控制仍为 $(bbr_cc)：终检会把 BBR 标黄，可稍后回来复查"
    fi
  else
    log "跳过 BBR（本程序不写入任何 sysctl 调优参数）"
  fi

  # ---- 步骤 9：自动更新复核 + Docker 提示 + 终检 ----
  step_banner 9 "自动更新复核、Docker 提示与终检"
  if ua_enabled; then log "自动安全更新：已启用（已满足）"; else warn "自动安全更新未启用：可回主菜单 2 启用"; fi
  printf '\n'
  printf '  %sDocker（可选，标准初始化不自动安装）：%s\n' "${C_D}" "${C_0}"
  printf '    需要时可返回主菜单 2 → 项 7 受控拉起，或手动执行：\n'
  printf '      bash <(curl -fsSL %s) --close-firewall false\n' "${LINUXMIRRORS_DOCKER_URL}"
  printf '    若交互询问"是否关闭防火墙"——%s必须选否%s，否则前面配好的 ufw 会被关掉。\n' "${C_Y}" "${C_0}"
  printf '    docker 组权限等价于 root，与"禁 root 登录"的目标冲突，知情即可。\n'
  printf '\n'
  if run_verify; then
    log "标准初始化完成"
  else
    warn "终检存在红灯：按报告逐项修复后可在主菜单 9 重跑终检"
  fi
  printf '\n'
  printf '  %s最后一步：到云平台核对安全组，并创建最终 Snapshot。%s\n' "${C_Y}" "${C_0}"
  return 0
}

# ============ 主菜单 ============
draw_main_menu() {
  local eff sshp keys admin_ok=0
  local st_ssh st_ufw st_adm st_key st_f2b st_swap st_bbr st_ua
  local fw_s swap_s cc
  eff="$(ssh_eff)"
  auto_detect_admin "${eff}"
  sshp="$(sshd_port "${eff}")"
  keys="$(ak_count)"
  fw_s="$(fw_state_quick)"
  swap_s="$(swap_summary)"
  cc="$(bbr_cc)"

  if [[ -n "${sshp}" ]]; then
    st_ssh="$(ui_badge ok "${sshp}")"
  else
    st_ssh="$(ui_badge err "未知（sshd -T 失败）")"
  fi

  case "${fw_s}" in
    active) st_ufw="$(ui_badge ok "active")" ;;
    未安装) st_ufw="$(ui_badge none "未安装")" ;;
    *)      st_ufw="$(ui_badge warn "${fw_s}")" ;;
  esac

  if [[ -n "${ADMIN_USER}" ]] && user_exists "${ADMIN_USER}"; then admin_ok=1; fi
  if (( admin_ok )); then
    st_adm="$(ui_badge ok "${ADMIN_USER}")"
  elif [[ -n "${ADMIN_USER}" ]]; then
    st_adm="$(ui_badge err "${ADMIN_USER}（不存在）")"
  else
    st_adm="$(ui_badge none "未确定（按需选择）")"
  fi

  if (( admin_ok )) && [[ "${keys}" -gt 0 ]]; then
    st_key="$(ui_badge ok "${keys} 把")"
  elif (( admin_ok )); then
    st_key="$(ui_badge warn "0 把")"
  else
    st_key="$(ui_badge none "—")"
  fi

  if f2b_installed; then
    if fail2ban-client status sshd >/dev/null 2>&1; then
      st_f2b="$(ui_badge ok "sshd jail 运行中")"
    else
      st_f2b="$(ui_badge warn "已安装，jail 未就绪")"
    fi
  else
    st_f2b="$(ui_badge none "未安装")"
  fi

  if [[ "${swap_s}" != "未启用" ]]; then
    st_swap="$(ui_badge ok "${swap_s}")"
  else
    st_swap="$(ui_badge none "未启用")"
  fi

  if [[ "${cc}" == "bbr" ]]; then
    st_bbr="$(ui_badge ok "bbr")"
  elif [[ "${cc}" == "未知" ]]; then
    st_bbr="$(ui_badge none "未知")"
  else
    st_bbr="$(ui_badge warn "${cc}")"
  fi

  if ua_enabled; then
    st_ua="$(ui_badge ok "已启用")"
  else
    st_ua="$(ui_badge none "未启用")"
  fi

  scr_clear
  ui_banner "${APP_VERSION}" "原生状态 · 无私有配置 · Debian/Ubuntu 运维工具箱"
  ui_box_sec "系统状态"
  ui_box_kv2_grid 10 \
    "SSH 端口" "${st_ssh}"  "UFW"      "${st_ufw}" \
    "管理员"   "${st_adm}"  "公钥"     "${st_key}" \
    "fail2ban" "${st_f2b}"  "Swap"     "${st_swap}" \
    "BBR"      "${st_bbr}"  "自动更新" "${st_ua}"
  ui_box_sec "操作菜单"
  ui_box_item_primary 0 "标准初始化（按顺序引导全流程）"
  ui_box_item 1 "系统换源（LinuxMirrors 第三方脚本）"
  ui_box_item 2 "系统更新与基础工具"
  ui_box_item 3 "主机名、时区与时间同步"
  ui_box_item 4 "用户、密码、sudo 和密钥"
  ui_box_item 5 "UFW 与 SSH"
  ui_box_item 6 "fail2ban"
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

main() {
  if handle_cli_meta "$@"; then return 0; fi
  require_root "需要 root 运行，请用：sudo bash ${SCRIPT_NAME}"
  require_tty "需要交互终端运行，不支持无人值守（防锁死设计）"
  require_distro
  while :; do
    draw_main_menu
    ask_main
    case "${MAIN_REPLY}" in
      q) break ;;
      0)
        act do_standard_init || true
        page_wait "按回车返回主菜单…"
        ;;
      1) act mirror_info_menu ;;
      2) act base_menu ;;
      3) act timezone_menu ;;
      4) act user_menu ;;
      5) act fw_menu ;;
      6) act f2b_menu ;;
      7) scr_clear; act run_swap_menu || true ;;
      8) act bbr_menu ;;
      9) act verify_menu ;;
    esac
  done
  printf '\n%s再见。%s\n' "${C_D}" "${C_0}"
  return 0
}

main "$@"
