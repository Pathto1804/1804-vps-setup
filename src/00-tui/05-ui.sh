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
