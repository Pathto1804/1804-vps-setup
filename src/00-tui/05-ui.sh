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

ui_init_caps
