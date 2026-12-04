# ============ 主菜单 ============
draw_main_menu() {
  local sshp keys admin_ok=0
  local st_ssh st_ufw st_adm st_key st_f2b st_swap st_bbr st_ua
  local fw_s swap_s cc
  auto_detect_admin
  sshp="$(sshd_port)"
  keys="$(ak_count)"
  fw_refresh
  fw_s="$(fw_state)"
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
  ui_box_top "1804 VPS Setup TUI v${APP_VERSION}" "原生状态 · 无私有配置 · Debian/Ubuntu 运维工具箱"
  ui_box_sec "系统状态"
  ui_box_kv2_grid 10 \
    "SSH 端口" "${st_ssh}"  "UFW"      "${st_ufw}" \
    "管理员"   "${st_adm}"  "公钥"     "${st_key}" \
    "fail2ban" "${st_f2b}"  "Swap"     "${st_swap}" \
    "BBR"      "${st_bbr}"  "自动更新" "${st_ua}"
  ui_box_sec "操作菜单"
  ui_box_item_primary 0 "标准初始化（按顺序引导全流程）"
  ui_box_group "系统准备"
  ui_box_item 1 "系统换源（LinuxMirrors 第三方脚本）"
  ui_box_item 2 "系统更新与基础工具"
  ui_box_item 3 "时区"
  ui_box_group "安全与访问"
  ui_box_item 4 "用户、密码、sudo 和密钥"
  ui_box_item 5 "UFW 与 SSH"
  ui_box_item 6 "fail2ban"
  ui_box_group "调优与排障"
  ui_box_item 7 "Swap"
  ui_box_item 8 "网络与 BBR"
  ui_box_item 9 "终检与报告 / 排障"
  ui_box_quit_q
  ui_box_end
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
  if (( $# > 0 )); then
    case "$1" in
      -v|--version) printf '%s v%s\n' "${SCRIPT_NAME}" "${APP_VERSION}"; return 0 ;;
      -h|--help)    print_usage; return 0 ;;
      *)
        printf '%s: 未知参数：%s（使用 --help 查看用法；本工具不支持无人值守参数）\n' "${SCRIPT_NAME}" "$1" >&2
        exit 2
        ;;
    esac
  fi
  require_root
  require_tty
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
