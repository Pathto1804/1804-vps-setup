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

