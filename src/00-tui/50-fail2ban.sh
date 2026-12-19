# ============ 模块 6：fail2ban ============
f2b_write_jail() {   # <端口> <bantime> <findtime> <maxretry> [ignoreip]；jail 就绪返回 0，否则返回 1
  local port="$1" bantime="$2" findtime="$3" maxretry="$4" ignoreip="${5-}" jail_ok=0
  (( $# < 5 )) && ignoreip="$(jail_val ignoreip)"
  {
    printf '[sshd]\nenabled = true\nport = %s\nbackend = systemd\nbantime = %s\nfindtime = %s\nmaxretry = %s\n' \
      "${port}" "${bantime}" "${findtime}" "${maxretry}"
    [[ -n "${ignoreip}" ]] && printf 'ignoreip = %s\n' "${ignoreip}"
    true
  } | atomic_write_file "${JAIL}" 644 || return 1
  systemctl enable fail2ban || warn "启用 fail2ban 开机自启失败，请检查 systemctl status fail2ban"
  systemctl restart fail2ban || { die_action "重启 fail2ban 失败：systemctl status fail2ban / journalctl -u fail2ban -n 50"; return 1; }
  for _ in $(seq 1 20); do
    fail2ban-client status sshd >/dev/null 2>&1 && { jail_ok=1; break; }
    sleep 0.5
  done
  (( jail_ok )) || { warn "fail2ban sshd jail 10 秒内未就绪，请检查：systemctl status fail2ban; journalctl -u fail2ban -n 50"; return 1; }
}

_f2b_commit_jail() {   # _f2b_commit_jail <bantime> <findtime> <maxretry> [ignoreip...]
  local port
  port="$(sshd_port)"
  if [[ -z "${port}" ]]; then
    warn "读不到 sshd 实际端口（sshd -T 失败），拒绝写入 ${JAIL}"
    warn "先确认 sshd -T 能跑（常见：/run/sshd 缺失，mkdir -p /run/sshd）"
    return 1
  fi
  f2b_write_jail "${port}" "$@" || return 1
}

_f2b_prompt_params() {   # 读取 F2B_B / F2B_F / F2B_M
  local db="$1" df="$2" dm="$3"
  F2B_B="$(ask_input_def "封禁时长 单位秒" v_posint "${db}")" || return 1
  F2B_F="$(ask_input_def "统计窗口 单位秒" v_posint "${df}")" || return 1
  F2B_M="$(ask_input_def "最大重试次数" v_posint "${dm}")" || return 1
}

f2b_apply() {
  local quick=0 port db df dm F2B_B F2B_F F2B_M
  [[ "${1:-}" == "--quick" ]] && quick=1
  if ! f2b_installed; then
    log "安装 fail2ban……"
    apt_install_pkgs fail2ban || { die_action "安装 fail2ban 失败（检查网络与软件源）"; return 1; }
  fi
  port="$(sshd_port)"
  if [[ -z "${port}" ]]; then
    warn "读不到 sshd 实际端口（sshd -T 失败），拒绝写入 ${JAIL}"
    warn "先确认 sshd -T 能跑（常见：/run/sshd 缺失，mkdir -p /run/sshd）"
    return 1
  fi
  db="$(f2b_param bantime 86400)"
  df="$(f2b_param findtime 600)"
  dm="$(f2b_param maxretry 3)"
  if (( quick )); then
    printf '  推荐 fail2ban 参数：bantime=%ss / findtime=%ss / maxretry=%s 次\n' "${db}" "${df}" "${dm}"
    if ask_yesno "使用以上默认参数（封禁 ${db}s / 窗口 ${df}s / 重试 ${dm} 次）？" y; then
      F2B_B="${db}"; F2B_F="${df}"; F2B_M="${dm}"
    else
      _f2b_prompt_params "${db}" "${df}" "${dm}" \
        || { warn "输入中断，未写入 ${JAIL}"; return 1; }
    fi
  else
    _f2b_prompt_params "${db}" "${df}" "${dm}" \
      || { warn "输入中断，未写入 ${JAIL}"; return 1; }
  fi
  f2b_write_jail "${port}" "${F2B_B}" "${F2B_F}" "${F2B_M}" || return 1
  log "fail2ban sshd jail 已启用（端口 ${port} / ${F2B_M} 次 / ${F2B_B}s）"
  fail2ban-client status sshd
}

f2b_do_status() {
  local out
  ui_box_top "fail2ban 状态详情"
  ui_box_sec "jail.local（${JAIL}）"
  [[ -f "${JAIL}" ]] && cat "${JAIL}" || warn "未找到 ${JAIL}（尚未应用配置）"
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
  local cur_b cur_f cur_m F2B_B F2B_F F2B_M
  f2b_installed || { warn "fail2ban 尚未安装：请先选 1 安装并初始化"; return 0; }
  cur_b="$(f2b_param bantime 86400)"; cur_f="$(f2b_param findtime 600)"; cur_m="$(f2b_param maxretry 3)"
  log "当前参数（来自 ${JAIL}，缺失取默认）：bantime=${cur_b} / findtime=${cur_f} / maxretry=${cur_m}"
  _f2b_prompt_params "${cur_b}" "${cur_f}" "${cur_m}" || { warn "输入中断，未改动参数"; return 0; }
  [[ "${F2B_B}" == "${cur_b}" && "${F2B_F}" == "${cur_f}" && "${F2B_M}" == "${cur_m}" ]] && { log "参数未变化，未改动 ${JAIL}"; return 0; }
  if ask_yesno "立即写入 ${JAIL} 并重启 fail2ban？" y; then
    _f2b_commit_jail "${F2B_B}" "${F2B_F}" "${F2B_M}" || return 0
    log "参数已应用：bantime=${F2B_B} / findtime=${F2B_F} / maxretry=${F2B_M}"
    fail2ban-client status sshd || true
  else
    log "未应用：${JAIL} 仍是旧参数"
  fi
}

f2b_do_ban() {
  local op ip act_cmd="unbanip" verb="解封" hint="不在"
  if ! f2b_installed || ! fail2ban-client status sshd >/dev/null 2>&1; then
    warn "fail2ban 未运行或 sshd jail 未启用，先应用配置"; return 0
  fi
  ui_box_top "fail2ban 封禁 / 解封 IP"
  ui_box_item 1 "封禁 IP（IPv4 / IPv6）"
  ui_box_item 2 "解封 IP（IPv4 / IPv6）"
  ui_box_quit
  ui_box_end
  ask_menu "选择操作" 2
  op="${UI_REPLY}"
  [[ "${op}" == "0" ]] && return 0
  ip="$(ask_input "IP 地址（IPv4 或 IPv6）" v_ip)" || { warn "输入中断，已取消"; return 0; }
  if [[ "${op}" == "1" ]]; then
    ask_yesno "确认封禁 ${ip}？" n || { log "已取消"; return 0; }
    act_cmd="banip"; verb="封禁"; hint="已在"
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
  local op entry new_ignore tok pick target i=1 msg=""
  local -a tokens=() next_tokens=()
  f2b_installed || { warn "fail2ban 尚未安装：请先选 1 安装并初始化"; return 0; }

  mapfile -t tokens < <(f2b_ignoreip_tokens)
  ui_box_top "fail2ban 白名单（ignoreip）"
  ui_box_sec "当前白名单（${JAIL}）"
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
    ask_yesno "确认将 ${entry} 加入白名单并写入 ${JAIL} 重启 fail2ban？" y || { log "已取消"; return 0; }
    msg="已更新白名单：${new_ignore}"
  else
    (( ${#tokens[@]} > 0 )) || { log "当前 ${JAIL} 未配置自定义 ignoreip 条目，无需移除"; return 0; }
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
      ask_yesno "确认从白名单移除 ${target} 并更新 ${JAIL}？" n || { log "已取消"; return 0; }
    fi
    for i in "${!tokens[@]}"; do (( i != pick - 1 )) && next_tokens+=("${tokens[$i]}"); done
    new_ignore="${next_tokens[*]}"
    msg="已移除 ${target}；当前白名单：${new_ignore:-默认（未显式配置）}"
  fi

  _f2b_commit_jail "$(f2b_param bantime 86400)" "$(f2b_param findtime 600)" "$(f2b_param maxretry 3)" "${new_ignore}" || return 1
  log "${msg}"
  fail2ban-client status sshd || true
}

f2b_menu() {
  local f2b_desc jail_desc p_desc port_desc ig_desc a_port j_port j_ignore st raw jb jf jm banned
  while :; do
    if ! f2b_installed; then
      f2b_desc="$(ui_badge none "未安装")"
      jail_desc="$(ui_badge none "不可用（未安装 fail2ban）")"
    else
      st="$(systemctl is-active fail2ban 2>/dev/null)" || true
      f2b_desc="$(ui_badge_eq "${st:-未知}" "active" "active" warn "${st:-未知}")"
      raw="$(f2b_status_raw)"
      if [[ -n "${raw}" ]]; then
        banned="$(printf '%s\n' "${raw}" | awk '/Currently banned:/{c=$NF} END{print c+0}')"
        jail_desc="$(ui_badge ok "运行中（封禁 ${banned} 个）")"
      else
        jail_desc="$(ui_badge warn "未启用")"
      fi
    fi
    jb="$(jail_val bantime)"; jf="$(jail_val findtime)"; jm="$(jail_val maxretry)"
    j_port="$(jail_val port)"; j_ignore="$(jail_val ignoreip)"
    if [[ -z "${jb}" && -z "${jf}" && -z "${jm}" ]]; then p_desc="$(ui_badge none "未写入 jail.local")"
    else p_desc="bantime ${jb:-?} / findtime ${jf:-?} / maxretry ${jm:-?}"; fi
    [[ -n "${j_ignore}" ]] && ig_desc="$(ui_badge ok "${j_ignore}")" || ig_desc="$(ui_badge none "默认（127.0.0.1/8 ::1）")"
    a_port="$(sshd_port)"
    if [[ -z "${a_port}" ]]; then port_desc="$(ui_badge err "sshd 实际端口未知（jail ${j_port:-未写入}）")"
    elif [[ -z "${j_port}" ]]; then port_desc="$(ui_badge warn "jail 端口未写入（sshd 实际 ${a_port}）")"
    elif [[ "${j_port}" == "${a_port}" ]]; then port_desc="$(ui_badge ok "${j_port} = sshd 实际")"
    else port_desc="$(ui_badge err "jail ${j_port} != sshd 实际 ${a_port}")"; fi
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

