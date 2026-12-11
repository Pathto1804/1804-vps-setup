#!/usr/bin/env bash
# 本地 SSH 隧道辅助 TUI · 与 00-tui.sh / comfyui-tui.sh 并列的本地客户端入口
# 运行在用户本地电脑（Linux / macOS / WSL / Windows Git Bash），不要求 root。
# 用法：bash <(curl -fsSL https://raw.githubusercontent.com/Pathto1804/1804-vps-setup/main/tunnel-tui.sh)
#   或：下载后 bash tunnel-tui.sh
# 不保存项目私有状态：所有输入仅存在于本次进程，可选只读读取 ~/.ssh/config 中的 Host 别名。

set -euo pipefail
# 仅 Bash >= 4.4 开启 inherit_errexit；兼容 macOS 默认 Bash 3.2
if (( BASH_VERSINFO[0] > 4 || (BASH_VERSINFO[0] == 4 && BASH_VERSINFO[1] >= 4) )); then
  shopt -s inherit_errexit
fi

case "${BASH_SOURCE[0]}" in
  /dev/fd/*|/proc/*/fd/*) SCRIPT_NAME="tunnel-tui.sh" ;;
  *) SCRIPT_NAME="$(basename "${BASH_SOURCE[0]}")" ;;
esac
APP_VERSION="0.1.0"
OS_LABEL=""

# 本次进程内的状态；不落盘
SSH_BIN=""
SSH_DEST=""
LOCAL_PORT="8188"
REMOTE_HOST="127.0.0.1"
REMOTE_PORT="8188"
HAS_EXIT_ON_FAIL=0
HAS_ALIVE_INTERVAL=0
HAS_ALIVE_COUNT=0
_TMP_HAS_EXIT=0
_TMP_HAS_INT=0
_TMP_HAS_CNT=0
TUNNEL_INTERRUPTED=0
UI_REPLY=""
MAIN_REPLY=""
DW=0
TOK_OUT=()
SSH_BASE_ARGS=()
EXTRA_FORWARDS=()
TUNNEL_CMD=()

if [[ -t 1 ]]; then
  C_G=$'\e[32m'; C_Y=$'\e[33m'; C_R=$'\e[31m'; C_B=$'\e[1m'; C_D=$'\e[90m'; C_0=$'\e[0m'
else
  C_G=''; C_Y=''; C_R=''; C_B=''; C_D=''; C_0=''
fi

log()  { printf '%s[%s]%s %s\n' "${C_B}" "${SCRIPT_NAME}" "${C_0}" "$*"; }
warn() { printf '%s[%s]%s %s\n' "${C_Y}" "${SCRIPT_NAME}" "${C_0}" "$*" >&2; }
die()  { printf '%s[%s]%s %s\n' "${C_R}" "${SCRIPT_NAME}" "${C_0}" "$*" >&2; exit 1; }

err_trap() { die "行 ${1}: ${2}"; }
die_action() { warn "$*"; return 1; }

act() {
  local rc=0 had_e=0
  case "$-" in *e*) had_e=1 ;; esac
  set +e
  trap - ERR
  "$@" || rc=$?
  trap 'err_trap "${LINENO}" "${BASH_COMMAND}"' ERR
  if (( had_e )); then set -e; fi
  return "${rc}"
}
trap 'err_trap "${LINENO}" "${BASH_COMMAND}"' ERR

ui_abort() {
  printf '\n%s[退出]%s 已中止。\n' "${C_Y}" "${C_0}" >&2
  exit 130
}
trap 'ui_abort' INT

# ============ 屏幕契约 ============
SCR_CLEAR=0
if [[ -t 1 ]]; then
  case "${TERM:-}" in ''|dumb|unknown) ;; *) SCR_CLEAR=1 ;; esac
fi

scr_clear() { (( SCR_CLEAR )) && printf '\e[H\e[2J'; return 0; }
scr_pause() { local _x; printf '%s%s%s' "${C_D}" "${1:-按回车继续…}" "${C_0}"; read -r _x || true; }
page_wait() { scr_pause "${1:-按回车返回…}"; scr_clear; }

# ============ 环境探测 ============
require_tty() { [[ -t 0 ]] || die "需要交互终端运行，不支持非交互管道输入"; }

to_lower() { printf '%s' "$1" | tr '[:upper:]' '[:lower:]'; }

os_label() {
  local u
  u="$(uname -s 2>/dev/null || printf '未知')"
  case "${u}" in
    Darwin) printf 'macOS' ;;
    Linux)
      if grep -qi microsoft /proc/version 2>/dev/null; then
        printf 'Windows WSL'
      else
        printf 'Linux'
      fi
      ;;
    MINGW*|MSYS*|CYGWIN*) printf 'Windows Git Bash' ;;
    *) printf '%s' "${u}" ;;
  esac
}

detect_ssh_bin() {
  local found found_low u
  u="$(uname -s 2>/dev/null || true)"
  found="$(command -v ssh 2>/dev/null || true)"
  found_low="$(to_lower "${found}")"
  case "${u}" in
    MINGW*|MSYS*|CYGWIN*)
      if [[ -x "/usr/bin/ssh" && "${found_low}" == *"/system32/openssh/"* ]]; then
        SSH_BIN="/usr/bin/ssh"
        return 0
      fi
      ;;
  esac
  if [[ -n "${found}" && -x "${found}" ]]; then
    SSH_BIN="${found}"
    return 0
  fi
  if [[ -x "/usr/bin/ssh" ]]; then
    SSH_BIN="/usr/bin/ssh"
    return 0
  fi
  return 1
}

# ============ 交互原语 ============
ask_yesno() {
  local prompt="$1" def="${2:-n}" ans hint low
  case "${def}" in
    y|Y) def=y; hint="是" ;;
    *)   def=n; hint="否" ;;
  esac
  while :; do
    read -rp "${prompt} [y/n]（回车=${hint}） " ans || return 1
    ans="${ans:-${def}}"
    low="$(to_lower "${ans}")"
    case "${low}" in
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

ask_menu() {
  local prompt="$1" max="$2" zero="${3:-返回主菜单}" input
  while :; do
    read -rp "${prompt} [0-${max}]（回车=${zero}）: " input || die "输入中断"
    input="${input:-0}"
    if [[ "${input}" =~ ^[0-9]+$ ]] && (( 10#${input} <= max )); then
      UI_REPLY="$((10#${input}))"; return 0
    fi
    warn "无效输入：请输入 0-${max}"
  done
}

# 校验器
v_nonempty() { [[ -n "$1" ]] || { printf '不能为空\n' >&2; return 1; }; }
v_port()     { [[ "$1" =~ ^[0-9]+$ ]] && (( 10#$1 >= 1 && 10#$1 <= 65535 )) || { printf '端口必须是 1-65535 的整数\n' >&2; return 1; }; }
v_host()     { [[ -n "$1" && ! "$1" =~ [[:space:]\;\|\&\`\<\>] ]] || { printf '主机地址格式无效\n' >&2; return 1; }; }

# 显示宽度：CJK/全角按 2 列（兼容 Bash 3.2）
_disp_w() {
  local s="$1" i=0 w=0 c n
  while (( i < ${#s} )); do
    c="${s:i:1}"
    printf -v n '%d' "'${c}"
    (( n < 0 )) && n=$(( n + 256 ))
    if (( n < 128 )); then
      w=$((w+1)); i=$((i+1))
    elif (( n <= 255 )); then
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
ui_sep()  { printf '%s\n' "${C_D}───────────────────────────────────${C_0}"; }
ui_rule() { printf '%s\n' "${C_D}━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━${C_0}"; }
ui_kv() {
  local label="$1" val="$2" pad
  _disp_w "${label}"; pad=$(( 12 - DW ))
  (( pad < 1 )) && pad=1
  printf '  %s%*s%s\n' "${label}" "${pad}" '' "${val}"
}
ui_item() { printf '  %s%s%s) %s\n' "${C_G}" "$1" "${C_0}" "$2"; }
ui_quit() { printf '  %s0%s) 返回主菜单\n' "${C_R}" "${C_0}"; }
ui_yes()  { printf '%s%s%s' "${C_G}" "$1" "${C_0}"; }
ui_no()   { printf '%s%s%s' "${C_Y}" "$1" "${C_0}"; }

# ============ 安全分词与 SSH 命令解析（无 eval） ============
tokenize_ssh_cmd() {
  local raw="$1" i=0 len c next mode="none" tok="" has_tok=0
  TOK_OUT=()
  raw="${raw//$'\r'/}"
  raw="${raw#"${raw%%[![:space:]]*}"}"
  raw="${raw%"${raw##*[![:space:]]}"}"
  [[ -n "${raw}" ]] || { die_action "输入为空"; return 1; }
  len=${#raw}
  while (( i < len )); do
    c="${raw:i:1}"
    (( i + 1 < len )) && next="${raw:i+1:1}" || next=""
    case "${mode}" in
      none)
        case "${c}" in
          ' '|$'\t') (( has_tok )) && { TOK_OUT+=("${tok}"); tok=""; has_tok=0; } ;;
          "'") mode="single"; has_tok=1 ;;
          '"') mode="double"; has_tok=1 ;;
          ';'|'|'|'&'|'<'|'>'|'`')
            die_action "检测到不安全字符 '${c}'（请只输入单条 ssh 登录命令，不要带管道或分号）"; return 1 ;;
          '$')
            [[ "${next}" != "(" && "${next}" != "{" ]] || { die_action "检测到命令/变量替换 '\$${next}'，已拒绝解析"; return 1; }
            tok+="${c}"; has_tok=1 ;;
          '\')
            # 保留 Windows 路径的反斜杠，仅对空白/引号/反斜杠转义
            if [[ "${next}" == " " || "${next}" == '"' || "${next}" == "'" || "${next}" == '\' ]]; then
              tok+="${next}"; i=$((i + 1))
            else
              tok+="${c}"
            fi
            has_tok=1 ;;
          *) tok+="${c}"; has_tok=1 ;;
        esac
        ;;
      single) [[ "${c}" == "'" ]] && mode="none" || tok+="${c}" ;;
      double)
        if [[ "${c}" == '"' ]]; then
          mode="none"
        elif [[ "${c}" == '`' ]] || [[ "${c}" == '$' && "${next}" == "(" ]]; then
          die_action "双引号内不允许命令替换"; return 1
        elif [[ "${c}" == '\' ]] && [[ "${next}" == '"' || "${next}" == '\' || "${next}" == '$' || "${next}" == '`' ]]; then
          tok+="${next}"; i=$((i + 1))
        else
          tok+="${c}"
        fi
        ;;
    esac
    i=$((i + 1))
  done
  [[ "${mode}" == "none" ]] || { die_action "引号未闭合，请检查粘贴的命令"; return 1; }
  (( has_tok )) && TOK_OUT+=("${tok}")
  return 0
}

expand_tilde_arg() {
  local v="$1" tilde='~'
  [[ -n "${HOME:-}" && "${v}" == "${tilde}/"* ]] && printf '%s/%s' "${HOME%/}" "${v:2}" || printf '%s' "${v}"
}

check_ssh_opt_value() {
  local low; low="$(to_lower "$1")"
  low="${low#"${low%%[![:space:]]*}"}"
  case "${low}" in
    exitonforwardfailure=*|exitonforwardfailure\ *|exitonforwardfailure$'\t'*) _TMP_HAS_EXIT=1 ;;
    serveraliveinterval=*|serveraliveinterval\ *|serveraliveinterval$'\t'*)    _TMP_HAS_INT=1 ;;
    serveralivecountmax=*|serveralivecountmax\ *|serveralivecountmax$'\t'*)    _TMP_HAS_CNT=1 ;;
  esac
}

_push_ssh_opt_arg() {
  local opt="$1" val interactive="$3"
  val="$(expand_tilde_arg "$2")"
  if [[ "${opt}" == "L" ]]; then
    if (( interactive && _ASKED_L == 0 )); then
      warn "原命令已自带转发规则：-L ${val}"
      ask_yesno "忽略原 -L，改由本工具管理端口转发？" y && _KEEP_L=0 || _KEEP_L=1
      _ASKED_L=1
    fi
    (( _KEEP_L )) && _PARSED_ARGS+=("-L" "${val}")
  else
    [[ "${opt}" == "o" ]] && check_ssh_opt_value "${val}"
    _PARSED_ARGS+=("-${opt}" "${val}")
  fi
}

parse_ssh_command() {
  local raw="$1" interactive="${2:-1}" idx=0 count tok first_low expect_arg="" dest="" after_dd=0
  local -a _PARSED_ARGS=() dropped_cmds=()
  local _KEEP_L=0 _ASKED_L=0
  _TMP_HAS_EXIT=0; _TMP_HAS_INT=0; _TMP_HAS_CNT=0

  tokenize_ssh_cmd "${raw}" || return 1
  count=${#TOK_OUT[@]}
  (( count > 0 )) || { die_action "未解析出有效参数"; return 1; }

  first_low="$(to_lower "$(basename -- "$(printf '%s' "${TOK_OUT[0]}" | tr '\\' '/')")")"
  [[ "${first_low}" == "ssh" || "${first_low}" == "ssh.exe" ]] && idx=1
  (( idx < count )) || { die_action "只输入了 ssh，缺少服务器地址（如 root@1.2.3.4）"; return 1; }

  while (( idx < count )); do
    tok="${TOK_OUT[idx]}"
    if [[ -n "${expect_arg}" ]]; then
      _push_ssh_opt_arg "${expect_arg}" "${tok}" "${interactive}"
      expect_arg=""; idx=$((idx + 1)); continue
    fi
    if (( after_dd == 0 )) && [[ -z "${dest}" && "${tok}" == "--" ]]; then
      after_dd=1; _PARSED_ARGS+=("--"); idx=$((idx + 1)); continue
    fi
    if (( after_dd == 0 )) && [[ -z "${dest}" && "${tok}" == -* && "${tok}" != "-" ]]; then
      local rest="${tok#-}" cleaned="" j rlen ch
      rlen=${#rest}
      for (( j = 0; j < rlen; j++ )); do
        ch="${rest:j:1}"
        case "${ch}" in
          N) continue ;;
          f) warn "原命令包含 -f（后台运行）；本工具会在前台运行以便按 Ctrl+C 关闭，已移除 -f"; continue ;;
          B|b|c|D|E|e|F|I|i|J|L|l|m|O|o|p|Q|R|S|W|w)
            [[ -n "${cleaned}" ]] && { _PARSED_ARGS+=("-${cleaned}"); cleaned=""; }
            (( j + 1 < rlen )) && _push_ssh_opt_arg "${ch}" "${rest:j+1}" "${interactive}" || expect_arg="${ch}"
            break ;;
          *) cleaned+="${ch}" ;;
        esac
      done
      [[ -n "${cleaned}" ]] && _PARSED_ARGS+=("-${cleaned}")
      idx=$((idx + 1)); continue
    fi
    if [[ -z "${dest}" ]]; then dest="${tok}"; _PARSED_ARGS+=("${tok}")
    else dropped_cmds+=("${tok}"); fi
    idx=$((idx + 1))
  done

  [[ -z "${expect_arg}" ]] || { die_action "选项 -${expect_arg} 缺少参数值"; return 1; }
  [[ -n "${dest}" ]]       || { die_action "未识别到服务器地址（例如 root@1.2.3.4 或 SSH 配置别名）"; return 1; }
  (( ${#dropped_cmds[@]} > 0 )) && warn "原命令末尾附带远端指令（${dropped_cmds[*]}），与 -N 仅转发端口冲突，已自动剔除"

  HAS_EXIT_ON_FAIL="${_TMP_HAS_EXIT}"; HAS_ALIVE_INTERVAL="${_TMP_HAS_INT}"; HAS_ALIVE_COUNT="${_TMP_HAS_CNT}"
  SSH_DEST="${dest}"; SSH_BASE_ARGS=("${_PARSED_ARGS[@]}")
}

build_tunnel_cmd() {
  local fwd
  TUNNEL_CMD=("${SSH_BIN}" -N -L "${LOCAL_PORT}:${REMOTE_HOST}:${REMOTE_PORT}")
  if (( ${#EXTRA_FORWARDS[@]} > 0 )); then
    for fwd in "${EXTRA_FORWARDS[@]}"; do TUNNEL_CMD+=(-L "${fwd}"); done
  fi
  (( HAS_EXIT_ON_FAIL == 0 ))   && TUNNEL_CMD+=(-o "ExitOnForwardFailure=yes")
  (( HAS_ALIVE_INTERVAL == 0 )) && TUNNEL_CMD+=(-o "ServerAliveInterval=30")
  (( HAS_ALIVE_COUNT == 0 ))    && TUNNEL_CMD+=(-o "ServerAliveCountMax=3")
  (( ${#SSH_BASE_ARGS[@]} > 0 )) && TUNNEL_CMD+=("${SSH_BASE_ARGS[@]}")
  return 0
}

format_cmd_preview() {
  local out="" a esc
  for a in "$@"; do
    if [[ "${a}" =~ [[:space:]\"\'\\] ]]; then esc="${a//\"/\\\"}"; out+="\"${esc}\" "
    else out+="${a} "; fi
  done
  printf '%s' "${out% }"
}

# ============ 本地端口占用检测 ============
_port_match() {
  local kind="$1" p="$2" snap="$3"
  case "${kind}" in
    ss)      grep -qE ":${p}([[:space:]]|$)" <<< "${snap}" ;;
    netstat) grep -qiE "[:.]${p}[[:space:]].*LISTEN" <<< "${snap}" ;;
  esac
}

local_port_in_use() {
  local port="$1" out
  if command -v ss >/dev/null 2>&1; then
    out="$(ss -tln 2>/dev/null || true)"
    [[ -n "${out}" ]] && { _port_match ss "${port}" "${out}"; return $?; }
  fi
  if command -v lsof >/dev/null 2>&1; then
    lsof -nP -iTCP:"${port}" -sTCP:LISTEN >/dev/null 2>&1 && return 0
  fi
  if command -v netstat >/dev/null 2>&1; then
    out="$(netstat -an 2>/dev/null || true)"
    _port_match netstat "${port}" "${out}" && return 0
    return 1
  fi
  ( exec 3<>"/dev/tcp/127.0.0.1/${port}" ) 2>/dev/null
}

find_next_free_port() {
  local p="$((10#$1))" tries=0 snap="" kind="" fb used
  if command -v ss >/dev/null 2>&1; then
    snap="$(ss -tln 2>/dev/null || true)"; [[ -n "${snap}" ]] && kind="ss"
  elif command -v netstat >/dev/null 2>&1; then
    snap="$(netstat -an 2>/dev/null || true)"; [[ -n "${snap}" ]] && kind="netstat"
  fi
  while (( tries < 50 )); do
    (( p > 65535 )) && p=10000
    if [[ -n "${kind}" ]]; then _port_match "${kind}" "${p}" "${snap}" && used=1 || used=0
    else local_port_in_use "${p}" && used=1 || used=0; fi
    (( used == 0 )) && { printf '%s' "${p}"; return 0; }
    p=$((p + 1)); tries=$((tries + 1))
  done
  fb="$((10#$1 + 1))"; (( fb > 65535 )) && fb=10000
  printf '%s' "${fb}"
}

# ============ 读取 ~/.ssh/config 别名（只读） ============
list_ssh_config_hosts() {
  local cfg="${HOME:-}/.ssh/config" line rest tok seen=" "
  local -a toks=()
  [[ -f "${cfg}" ]] || return 0
  while IFS= read -r line || [[ -n "${line}" ]]; do
    line="${line//$'\r'/}"
    line="${line%%#*}"
    line="${line#"${line%%[![:space:]]*}"}"
    case "${line}" in
      [Hh][Oo][Ss][Tt][[:space:]]*|[Hh][Oo][Ss][Tt]=*)
        rest="${line#????}"
        rest="${rest#"${rest%%[![:space:]=]*}"}"
        toks=()
        IFS=$' \t' read -ra toks <<< "${rest}" || true
        if (( ${#toks[@]} > 0 )); then
          for tok in "${toks[@]}"; do
            [[ -n "${tok}" ]] || continue
            case "${tok}" in
              *'*'*|*'?'*|'!'*) continue ;;
            esac
            case "${seen}" in
              *" ${tok} "*) continue ;;
            esac
            seen+="${tok} "
            printf '%s\n' "${tok}"
          done
        fi
        ;;
    esac
  done < "${cfg}"
}

# ============ 业务动作 ============
configure_ssh_cmd() {
  local -a hosts=()
  local h idx=1 choice input
  while IFS= read -r h; do
    [[ -n "${h}" ]] && hosts+=("${h}")
  done < <(list_ssh_config_hosts || true)

  printf '\n请输入你平时用来连接这台服务器的完整 SSH 命令：\n'
  printf '  示例 1：%sssh root@1.2.3.4%s\n' "${C_D}" "${C_0}"
  printf '  示例 2：%sssh -p 23456 ubuntu@1.2.3.4%s\n' "${C_D}" "${C_0}"
  printf '  示例 3：%sssh -i ~/.ssh/id_ed25519 -p 23456 ubuntu@1.2.3.4%s\n' "${C_D}" "${C_0}"
  if (( ${#hosts[@]} > 0 )); then
    printf '\n检测到本机 ~/.ssh/config 已有别名（也可直接输入编号）：\n'
    for h in "${hosts[@]}"; do
      printf '  %d) ssh %s\n' "${idx}" "${h}"
      idx=$((idx + 1))
    done
  fi
  printf '\n'

  while :; do
    input="$(ask_input "粘贴 SSH 命令（或输入别名编号）" v_nonempty)" || return 1
    if [[ "${input}" =~ ^[0-9]+$ ]] && (( ${#hosts[@]} > 0 )) && (( 10#${input} >= 1 && 10#${input} <= ${#hosts[@]} )); then
      choice="${hosts[$((10#${input} - 1))]}"
      input="ssh ${choice}"
      log "已选择别名：${input}"
    fi
    if parse_ssh_command "${input}" 1; then
      build_tunnel_cmd
      printf '\n%s已解析成功，将使用的隧道命令：%s\n' "${C_G}" "${C_0}"
      printf '  %s\n' "$(format_cmd_preview "${TUNNEL_CMD[@]}")"
      return 0
    fi
    warn "请重新输入有效的 SSH 登录命令"
  done
}

port_menu() {
  local p lp rp rh
  while :; do
    scr_clear; ui_rule
    printf '%s 设置转发端口%s\n' "${C_B}" "${C_0}"; ui_sep
    ui_kv "主转发"   "本地 ${LOCAL_PORT} -> ${REMOTE_HOST}:${REMOTE_PORT}"
    ui_kv "额外转发" "${EXTRA_FORWARDS[*]:-无}"
    ui_sep
    ui_item 1 "修改本地端口（当前 ${LOCAL_PORT}；避免与本机端口冲突）"
    ui_item 2 "修改远端端口（当前 ${REMOTE_PORT}；ComfyUI 默认 8188）"
    ui_item 3 "修改远端主机（当前 ${REMOTE_HOST}；一般保持 127.0.0.1）"
    ui_item 4 "追加一条额外端口转发"
    ui_item 5 "清空额外转发并恢复默认 8188 -> 127.0.0.1:8188"
    ui_quit; ui_sep
    ask_menu "选择" 5
    case "${UI_REPLY}" in
      0) return 0 ;;
      1) p="$(ask_input_def "本地监听端口" v_port "${LOCAL_PORT}")" || return 1; LOCAL_PORT="$((10#${p}))"; log "本地端口已设为 ${LOCAL_PORT}"; scr_pause ;;
      2) p="$(ask_input_def "远端目标端口" v_port "${REMOTE_PORT}")" || return 1; REMOTE_PORT="$((10#${p}))"; log "远端端口已设为 ${REMOTE_PORT}"; scr_pause ;;
      3) rh="$(ask_input_def "远端目标主机" v_host "${REMOTE_HOST}")" || return 1; REMOTE_HOST="${rh}"; log "远端主机已设为 ${REMOTE_HOST}"; scr_pause ;;
      4)
        lp="$(ask_input "额外本地端口" v_port)" || return 1
        rh="$(ask_input_def "远端目标主机" v_host "127.0.0.1")" || return 1
        rp="$(ask_input "额外远端端口" v_port)" || return 1
        EXTRA_FORWARDS+=("$((10#${lp})):${rh}:$((10#${rp}))")
        log "已追加转发：$((10#${lp})):${rh}:$((10#${rp}))"; scr_pause ;;
      5) LOCAL_PORT="8188"; REMOTE_HOST="127.0.0.1"; REMOTE_PORT="8188"; EXTRA_FORWARDS=(); log "已恢复默认 8188 -> 127.0.0.1:8188"; scr_pause ;;
    esac
  done
}

preflight_check() {
  local g_out g_rc=0
  [[ -n "${SSH_BIN}" ]] || { die_action "未检测到 ssh 客户端，请先安装 OpenSSH"; return 1; }
  printf 'SSH 客户端：%s\nSSH 版本：%s\n' "${SSH_BIN}" "$("${SSH_BIN}" -V 2>&1 || true)"
  local_port_in_use "${LOCAL_PORT}" && warn "本地端口 ${LOCAL_PORT} 已被占用（可能是已有隧道或其他程序）" || log "本地端口 ${LOCAL_PORT} 空闲可用"
  [[ -n "${SSH_DEST}" ]] || { warn "尚未设置 SSH 登录命令（可去菜单 2 输入）"; return 0; }
  build_tunnel_cmd
  printf '\n即将使用的隧道命令：\n  %s\n\n[ssh -G 配置解析结果（不发起网络连接）]\n' "$(format_cmd_preview "${TUNNEL_CMD[@]}")"
  if (( ${#SSH_BASE_ARGS[@]} > 0 )); then
    g_out="$("${SSH_BIN}" -G "${SSH_BASE_ARGS[@]}" 2>&1)" || g_rc=$?
    (( g_rc != 0 )) && { warn "ssh -G 配置解析失败（exit ${g_rc}）："; printf '%s\n' "${g_out}" >&2; } \
      || awk '/^(hostname|port|user|identityfile) / {print "  " $0}' <<< "${g_out}"
  fi
  return 0
}

start_tunnel() {
  local alt rc=0 fwd fwd_lp
  [[ -n "${SSH_BIN}" ]] || { die_action "未检测到 ssh 客户端，请先安装 OpenSSH"; return 1; }
  [[ -n "${SSH_DEST}" ]] || configure_ssh_cmd || return 1

  if local_port_in_use "${LOCAL_PORT}"; then
    alt="$(find_next_free_port "$((10#${LOCAL_PORT} + 1))")"
    warn "检测到本机端口 ${LOCAL_PORT} 已被占用！"
    ask_yesno "改用空闲的本地端口 ${alt} 转发到远端 ${REMOTE_HOST}:${REMOTE_PORT}？" y && LOCAL_PORT="${alt}" \
      || warn "继续尝试使用 ${LOCAL_PORT}（若确实冲突，ExitOnForwardFailure 会立即报错退出）"
  fi
  if (( ${#EXTRA_FORWARDS[@]} > 0 )); then
    for fwd in "${EXTRA_FORWARDS[@]}"; do
      fwd_lp="${fwd%%:*}"
      local_port_in_use "${fwd_lp}" && warn "额外转发的本地端口 ${fwd_lp} 已被占用（若冲突连接会因 ExitOnForwardFailure 退出）"
    done
  fi

  build_tunnel_cmd
  printf '\n'
  ui_sep
  printf '  登录目标：%s\n  隧道映射：http://127.0.0.1:%s  --->  远端 %s:%s\n' "${SSH_DEST}" "${LOCAL_PORT}" "${REMOTE_HOST}" "${REMOTE_PORT}"
  (( ${#EXTRA_FORWARDS[@]} > 0 )) && printf '  额外映射：%s\n' "${EXTRA_FORWARDS[*]}"
  printf '  执行命令：%s\n' "$(format_cmd_preview "${TUNNEL_CMD[@]}")"
  ui_sep
  ask_yesno "立即启动隧道？" y || { log "已取消启动"; return 0; }

  printf '\n%s隧道正在建立…%s 如需确认指纹请输入 yes，如需密码/私钥口令请按提示输入。\n' "${C_G}" "${C_0}"
  printf '%s连接成功后保持本窗口开启，在浏览器打开：http://127.0.0.1:%s%s\n' "${C_B}" "${LOCAL_PORT}" "${C_0}"
  printf '%s按 Ctrl+C 可随时关闭隧道并返回菜单。%s\n\n' "${C_D}" "${C_0}"

  TUNNEL_INTERRUPTED=0
  trap 'TUNNEL_INTERRUPTED=1' INT
  "${TUNNEL_CMD[@]}" || rc=$?
  trap 'ui_abort' INT

  printf '\n'
  if (( TUNNEL_INTERRUPTED )) || (( rc == 130 )); then log "已关闭隧道，返回菜单"; return 0; fi
  (( rc == 0 )) || { die_action "隧道连接退出（exit ${rc}）。若提示 Permission denied 请到菜单 2 核对用户名/端口/私钥；若提示端口占用请到菜单 3 更换本地端口。"; return 1; }
  log "隧道已正常结束"
}

help_page() {
  scr_clear; ui_rule
  printf '%s 使用说明与常见问题%s\n' "${C_B}" "${C_0}"; ui_sep
  cat <<EOF
1. 什么是 SSH 隧道？
   把服务器本机（127.0.0.1:${REMOTE_PORT}）的网页服务，通过加密 SSH 通道映射到你电脑本机的 ${LOCAL_PORT} 端口。
   在服务器上 ComfyUI 只监听回环时，用隧道访问最安全，也能在 ComfyUI-Manager 界面装插件。

2. 该输入什么命令？
   把你平时能连上服务器的 ssh 命令完整贴进菜单 2 即可，例如：
     ssh -p 23456 -i ~/.ssh/id_ed25519 ubuntu@1.2.3.4
   本工具会自动加上 -N（只转发不进远程命令行）、-L、断线保活与失败即退出参数。

3. Windows 用户提示：
   PowerShell 不支持 bash <(...) 语法，请在 Git Bash 或 WSL 中运行本脚本。
   若遇到密码输入无响应，建议使用 Git Bash 自带的 /usr/bin/ssh。
EOF
  ui_sep; page_wait "按回车返回主菜单…"
}

# ============ 主菜单 ============
draw_main_menu() {
  local port_state
  if local_port_in_use "${LOCAL_PORT}"; then
    port_state="$(ui_no "已被占用 ⚠")"
  else
    port_state="$(ui_yes "空闲可用")"
  fi
  scr_clear
  ui_rule
  printf '%s 本地 SSH 隧道 TUI v%s%s %s（%s，不落盘配置）%s\n' \
    "${C_B}" "${APP_VERSION}" "${C_0}" "${C_D}" "${OS_LABEL:-$(os_label)}" "${C_0}"
  ui_sep
  ui_kv "SSH 客户端" "${SSH_BIN:-$(ui_no '未找到')}"
  ui_kv "登录目标" "${SSH_DEST:-$(ui_no '未设置（选 1 或 2 输入）')}"
  ui_kv "端口映射" "127.0.0.1:${LOCAL_PORT} -> ${REMOTE_HOST}:${REMOTE_PORT}"
  if (( ${#EXTRA_FORWARDS[@]} > 0 )); then
    ui_kv "额外转发" "${EXTRA_FORWARDS[*]}"
  fi
  ui_kv "本地端口" "${LOCAL_PORT} (${port_state})"
  ui_sep
  ui_item 1 "启动 SSH 隧道"
  ui_item 2 "输入 / 更换 SSH 登录命令"
  ui_item 3 "设置转发端口（默认 8188 -> 8188）"
  ui_item 4 "预检本地端口与 SSH 配置解析（ssh -G）"
  ui_item 5 "使用说明与常见问题"
  printf '  %sq%s) 退出\n' "${C_R}" "${C_0}"
  ui_sep
}

ask_main() {
  local input
  while :; do
    read -rp "选择 [1-5]（q=退出）: " input || die "输入中断"
    case "${input}" in
      q|Q) MAIN_REPLY="q"; return 0 ;;
      1|2|3|4|5) MAIN_REPLY="${input}"; return 0 ;;
      *) warn "无效输入：请输入 1-5，或 q 退出" ;;
    esac
  done
}

print_usage() {
  cat <<EOF
${SCRIPT_NAME} v${APP_VERSION} — 本地电脑 SSH 端口转发隧道辅助 TUI

用法：
  bash ${SCRIPT_NAME}              进入交互式主菜单（在本地 Linux / macOS / WSL / Git Bash 运行，无需 root）
  bash ${SCRIPT_NAME} --version    输出版本号并退出（无需 TTY）
  bash ${SCRIPT_NAME} --help       输出本帮助并退出（无需 TTY）

文档：https://github.com/Pathto1804/1804-vps-setup
EOF
}

main() {
  if (( $# > 0 )); then
    case "$1" in
      -v|--version) printf '%s v%s\n' "${SCRIPT_NAME}" "${APP_VERSION}"; return 0 ;;
      -h|--help)    print_usage; return 0 ;;
      *)
        printf '%s: 未知参数：%s（使用 --help 查看用法）\n' "${SCRIPT_NAME}" "$1" >&2
        exit 2
        ;;
    esac
  fi
  require_tty
  OS_LABEL="$(os_label)"
  detect_ssh_bin || warn "未检测到 ssh 客户端，请先安装 OpenSSH 后再启动隧道"
  while :; do
    draw_main_menu
    ask_main
    case "${MAIN_REPLY}" in
      q) break ;;
      1) act start_tunnel || true; scr_pause ;;
      2) act configure_ssh_cmd || true; scr_pause ;;
      3) act port_menu || true ;;
      4) act preflight_check || true; scr_pause ;;
      5) act help_page || true ;;
    esac
  done
  printf '\n%s再见。%s\n' "${C_D}" "${C_0}"
  return 0
}

main "$@"
