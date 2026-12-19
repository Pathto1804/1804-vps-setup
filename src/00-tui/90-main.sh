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
