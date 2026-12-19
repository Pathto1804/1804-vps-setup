# ============ 模块 8：网络与 BBR ============
# BBR 部分只读：不内置、不写入任何 TCP 调优参数集；出站优先级仅维护 /etc/gai.conf。
BBR_SITE="https://omnitt.com"

bbr_external_notes() {
  cat <<EOF
  本程序不提供 BBR/TCP 调优参数集，也不会写入任何 sysctl 调优配置。
  需要调优时按外部来源自行获取：${BBR_SITE}
  本项目不提供、不维护该站点的脚本，也未对当前在线版本完成安全审计。
  只有在你自行审阅并接受以 root 执行第三方代码的风险后才应用；应用前确认已创建 Snapshot。
EOF
}

bbr_do_show() {
  ui_box_top "网络与 BBR 只读状态"
  ui_box_sec "当前 sysctl 值"
  sysctl net.ipv4.tcp_congestion_control net.core.default_qdisc 2>/dev/null || warn "sysctl 查询失败"
  ui_box_sec "${BBR_CONF}"
  [[ -f "${BBR_CONF}" ]] && cat "${BBR_CONF}" || warn "未找到 ${BBR_CONF}（本程序不写入该文件；若已按外部说明自行应用，请确认路径）"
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

bbr_menu() {
  local cfg_state st_gai
  while :; do
    [[ -f "${BBR_CONF}" ]] && cfg_state="$(ui_badge ok "已存在（非本程序写入）")" || cfg_state="$(ui_badge none "不存在")"
    gai_ipv4_preferred && st_gai="$(ui_badge ok "IPv4 优先")" || st_gai="$(ui_badge none "IPv6 优先（系统默认）")"

    scr_clear
    ui_box_top "网络与 BBR"
    ui_box_sec "当前状态"
    ui_box_kv "拥塞控制" "$(ui_badge_bbr "$(bbr_cc)")"
    ui_box_kv "队列规则" "$(bbr_qdisc)"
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

