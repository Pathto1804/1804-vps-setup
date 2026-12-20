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
