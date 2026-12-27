# ============ 模块 6：fail2ban ============
_f2b_legacy_notice_text() {
  local dp
  dp="$(f2b_dropin_path)"
  printf '检测到老机器 %s 含 [sshd] 配置；本工具将写入独立片段 %s 覆盖 [sshd] 且保留 jail.local 内其他规则' \
    "${JAIL}" "$(basename -- "${dp}")"
}

f2b_write_jail() {   # <端口> <bantime> <findtime> <maxretry> [ignoreip] [bt_inc] [bt_factor] [bt_maxtime]；写入独立 drop-in
  local port="$1" bantime="$2" findtime="$3" maxretry="$4" ignoreip="${5-}"
  local bt_inc="${6-}" bt_factor="${7-}" bt_maxtime="${8-}" jail_ok=0 dp
  (( $# < 5 )) && ignoreip="$(jail_val ignoreip)"
  (( $# < 6 )) && bt_inc="$(jail_val bantime.increment)"
  (( $# < 7 )) && bt_factor="$(jail_val bantime.factor)"
  (( $# < 8 )) && bt_maxtime="$(jail_val bantime.maxtime)"
  dp="$(f2b_dropin_path)"
  {
    printf '[sshd]\nenabled = true\nport = %s\nbackend = systemd\nbantime = %s\nfindtime = %s\nmaxretry = %s\n' \
      "${port}" "${bantime}" "${findtime}" "${maxretry}"
    [[ -n "${ignoreip}" ]] && printf 'ignoreip = %s\n' "${ignoreip}"
    if [[ "${bt_inc}" == "true" ]]; then
      printf 'bantime.increment = true\nbantime.factor = %s\nbantime.maxtime = %s\n' \
        "${bt_factor:-1}" "${bt_maxtime:-604800}"
    elif [[ "${bt_inc}" == "false" ]]; then
      printf 'bantime.increment = false\n'
    fi
    true
  } | atomic_write_file "${dp}" 644 || return 1
  systemctl enable fail2ban || warn "启用 fail2ban 开机自启失败，请检查 systemctl status fail2ban"
  systemctl restart fail2ban || { die_action "重启 fail2ban 失败：systemctl status fail2ban / journalctl -u fail2ban -n 50"; return 1; }
  for _ in $(seq 1 20); do
    fail2ban-client status sshd >/dev/null 2>&1 && { jail_ok=1; break; }
    sleep 0.5
  done
  (( jail_ok )) || { warn "fail2ban sshd jail 10 秒内未就绪，请检查：systemctl status fail2ban; journalctl -u fail2ban -n 50"; return 1; }
}

_f2b_commit_jail() {   # _f2b_commit_jail <bantime> <findtime> <maxretry> [ignoreip] [bt_inc] [bt_factor] [bt_maxtime]
  local port dp
  dp="$(f2b_dropin_path)"
  port="$(sshd_port)"
  if [[ -z "${port}" ]]; then
    warn "读不到 sshd 实际端口（sshd -T 失败），拒绝写入 ${dp}"
    warn "先确认 sshd -T 能跑（常见：/run/sshd 缺失，mkdir -p /run/sshd）"
    return 1
  fi
  f2b_write_jail "${port}" "$@" || return 1
}

_f2b_prompt_params() {   # 读取 F2B_B / F2B_F / F2B_M / F2B_INC / F2B_FACTOR / F2B_MAXTIME
  local db="$1" df="$2" dm="$3" dinc="${4:-}" dfactor="${5:-1}" dmax="${6:-604800}" inc_def="n"
  [[ "${dinc}" == "true" ]] && inc_def="y"
  F2B_B="$(ask_input_def "封禁时长 单位秒" v_posint "${db}")" || return 1
  F2B_F="$(ask_input_def "统计窗口 单位秒" v_posint "${df}")" || return 1
  F2B_M="$(ask_input_def "最大重试次数" v_posint "${dm}")" || return 1
  if ask_yesno "启用累进封禁（bantime.increment，重复爆破指数级延长封禁）？" "${inc_def}"; then
    F2B_INC="true"
    F2B_FACTOR="$(ask_input_def "累进封禁系数（bantime.factor）" v_posint "${dfactor}")" || return 1
    F2B_MAXTIME="$(ask_input_def "累进封禁上限 单位秒（bantime.maxtime）" v_posint "${dmax}")" || return 1
  else
    if [[ "${dinc}" == "true" ]]; then
      F2B_INC="false"
    else
      F2B_INC=""
    fi
    F2B_FACTOR=""
    F2B_MAXTIME=""
  fi
}

f2b_apply() {
  local quick=0 port dp db df dm dinc dfactor dmax cur_ignore
  local F2B_B F2B_F F2B_M F2B_INC F2B_FACTOR F2B_MAXTIME
  [[ "${1:-}" == "--quick" ]] && quick=1
  dp="$(f2b_dropin_path)"
  if ! f2b_installed; then
    log "安装 fail2ban……"
    apt_install_pkgs fail2ban || { die_action "安装 fail2ban 失败（检查网络与软件源）"; return 1; }
  fi
  port="$(sshd_port)"
  if [[ -z "${port}" ]]; then
    warn "读不到 sshd 实际端口（sshd -T 失败），拒绝写入 ${dp}"
    warn "先确认 sshd -T 能跑（常见：/run/sshd 缺失，mkdir -p /run/sshd）"
    return 1
  fi
  if f2b_has_legacy_sshd; then
    warn "$(_f2b_legacy_notice_text)"
  fi
  db="$(f2b_param bantime 86400)"
  df="$(f2b_param findtime 600)"
  dm="$(f2b_param maxretry 3)"
  dinc="$(jail_val bantime.increment)"
  dfactor="$(f2b_param bantime.factor 1)"
  dmax="$(f2b_param bantime.maxtime 604800)"
  cur_ignore="$(jail_val ignoreip)"
  if (( quick )); then
    printf '  推荐 fail2ban 参数：bantime=%ss / findtime=%ss / maxretry=%s 次\n' "${db}" "${df}" "${dm}"
    if ask_yesno "使用以上默认参数（封禁 ${db}s / 窗口 ${df}s / 重试 ${dm} 次）？" y; then
      F2B_B="${db}"; F2B_F="${df}"; F2B_M="${dm}"
      F2B_INC="${dinc}"; F2B_FACTOR="${dfactor}"; F2B_MAXTIME="${dmax}"
    else
      _f2b_prompt_params "${db}" "${df}" "${dm}" "${dinc}" "${dfactor}" "${dmax}" \
        || { warn "输入中断，未写入 ${dp}"; return 1; }
    fi
  else
    _f2b_prompt_params "${db}" "${df}" "${dm}" "${dinc}" "${dfactor}" "${dmax}" \
      || { warn "输入中断，未写入 ${dp}"; return 1; }
  fi
  f2b_write_jail "${port}" "${F2B_B}" "${F2B_F}" "${F2B_M}" "${cur_ignore}" "${F2B_INC}" "${F2B_FACTOR}" "${F2B_MAXTIME}" || return 1
  log "fail2ban sshd jail 已启用（${dp}，端口 ${port} / ${F2B_M} 次 / ${F2B_B}s）"
  local f2b_st="" f2b_line=""
  f2b_st="$(fail2ban-client status sshd 2>/dev/null || true)"
  if [[ -n "${f2b_st}" ]]; then
    while IFS= read -r f2b_line; do
      [[ -n "${f2b_line}" ]] && printf '  %s\n' "${f2b_line}"
    done <<< "${f2b_st}"
  fi
}

f2b_do_status() {
  local out dp
  dp="$(f2b_dropin_path)"
  ui_box_top "fail2ban 状态详情"
  if f2b_has_legacy_sshd; then
    ui_box_line "${C_Y}$(_f2b_legacy_notice_text)${C_0}"
  fi
  ui_box_sec "独立片段（${dp}）"
  if [[ -f "${dp}" ]]; then
    cat "${dp}"
  elif [[ -f "${JAIL}" ]]; then
    warn "尚未生成独立片段 ${dp}（当前读取老机器 ${JAIL}）"
  else
    warn "未找到 ${dp} 或 ${JAIL}（尚未应用配置）"
  fi
  if [[ -f "${JAIL}" ]]; then
    ui_box_sec "老机器配置（${JAIL}，只读兼容）"
    cat "${JAIL}"
  fi
  ui_box_sec "封禁后端"
  printf '%s\n' "$(f2b_banaction)"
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
  local dp active_cf cur_b cur_f cur_m cur_inc cur_factor cur_max cur_ignore
  local F2B_B F2B_F F2B_M F2B_INC F2B_FACTOR F2B_MAXTIME
  f2b_installed || { warn "fail2ban 尚未安装：请先选 1 安装并初始化"; return 0; }
  dp="$(f2b_dropin_path)"
  active_cf="$(f2b_active_conf_file)"
  cur_b="$(f2b_param bantime 86400)"; cur_f="$(f2b_param findtime 600)"; cur_m="$(f2b_param maxretry 3)"
  cur_inc="$(jail_val bantime.increment)"
  cur_factor="$(f2b_param bantime.factor 1)"
  cur_max="$(f2b_param bantime.maxtime 604800)"
  cur_ignore="$(jail_val ignoreip)"
  if f2b_has_legacy_sshd; then
    warn "$(_f2b_legacy_notice_text)"
  fi
  log "当前参数（来自 ${active_cf:-${dp}}，缺失取默认）：bantime=${cur_b} / findtime=${cur_f} / maxretry=${cur_m} / increment=${cur_inc:-未启用}"
  _f2b_prompt_params "${cur_b}" "${cur_f}" "${cur_m}" "${cur_inc}" "${cur_factor}" "${cur_max}" \
    || { warn "输入中断，未改动参数"; return 0; }
  if [[ "${F2B_B}" == "${cur_b}" && "${F2B_F}" == "${cur_f}" && "${F2B_M}" == "${cur_m}" \
     && "${F2B_INC}" == "${cur_inc}" \
     && ( "${F2B_INC}" != "true" || ( "${F2B_FACTOR}" == "${cur_factor}" && "${F2B_MAXTIME}" == "${cur_max}" ) ) ]]; then
    log "参数未变化，未改动 ${dp}"
    return 0
  fi
  if ask_yesno "立即写入 ${dp} 并重启 fail2ban？" y; then
    _f2b_commit_jail "${F2B_B}" "${F2B_F}" "${F2B_M}" "${cur_ignore}" "${F2B_INC}" "${F2B_FACTOR}" "${F2B_MAXTIME}" || return 0
    log "参数已应用（${dp}）：bantime=${F2B_B} / findtime=${F2B_F} / maxretry=${F2B_M}${F2B_INC:+ / increment=${F2B_INC}}${F2B_FACTOR:+ factor=${F2B_FACTOR}}${F2B_MAXTIME:+ maxtime=${F2B_MAXTIME}}"
    fail2ban-client status sshd || true
  else
    log "未应用：${dp} 仍是旧参数"
  fi
}

f2b_do_ban() {
  local op ip act_cmd="unbanip" verb="解封" hint="不在" b_ip bi manual_idx
  local -a banned_list=()
  if ! f2b_installed || ! fail2ban-client status sshd >/dev/null 2>&1; then
    warn "fail2ban 未运行或 sshd jail 未启用，先应用配置"; return 0
  fi
  ui_box_top "fail2ban 封禁 / 解封 IP"
  ui_box_item 1 "封禁 IP（IPv4 / IPv6）"
  ui_box_item 2 "解封 IP（选号或手输，IPv4 / IPv6）"
  ui_box_quit
  ui_box_end
  ask_menu "选择操作" 2
  op="${UI_REPLY}"
  [[ "${op}" == "0" ]] && return 0
  if [[ "${op}" == "1" ]]; then
    ip="$(ask_input "IP 地址（IPv4 或 IPv6）" v_ip)" || { warn "输入中断，已取消"; return 0; }
    ask_yesno "确认封禁 ${ip}？" n || { log "已取消"; return 0; }
    act_cmd="banip"; verb="封禁"; hint="已在"
  else
    mapfile -t banned_list < <(f2b_banned_ips)
    if (( ${#banned_list[@]} > 0 )); then
      bi=1
      manual_idx=$(( ${#banned_list[@]} + 1 ))
      ui_box_top "选择要解封的 IP"
      for b_ip in "${banned_list[@]}"; do
        ui_box_item "${bi}" "${b_ip}"
        bi=$((bi + 1))
      done
      ui_box_item "${manual_idx}" "手动输入 IP（IPv4 / IPv6）"
      ui_box_quit "取消"
      ui_box_end
      ask_menu "选择编号" "${manual_idx}" "取消"
      [[ "${UI_REPLY}" == "0" ]] && return 0
      if (( UI_REPLY <= ${#banned_list[@]} )); then
        ip="${banned_list[$((UI_REPLY - 1))]}"
      else
        ip="$(ask_input "IP 地址（IPv4 或 IPv6）" v_ip)" || { warn "输入中断，已取消"; return 0; }
      fi
    else
      log "当前无被封禁 IP"
      ip="$(ask_input_opt "手动输入要解封的 IP（IPv4 或 IPv6）" v_ip_opt "返回")" || { warn "输入中断，已取消"; return 0; }
      [[ -n "${ip}" ]] || return 0
    fi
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
  local op entry new_ignore tok pick target i=1 msg="" dp active_cf
  local -a tokens=() next_tokens=()
  f2b_installed || { warn "fail2ban 尚未安装：请先选 1 安装并初始化"; return 0; }
  dp="$(f2b_dropin_path)"
  active_cf="$(f2b_active_conf_file)"

  mapfile -t tokens < <(f2b_ignoreip_tokens)
  ui_box_top "fail2ban 白名单（ignoreip）"
  ui_box_sec "当前白名单（${active_cf:-${dp}}）"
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
    ask_yesno "确认将 ${entry} 加入白名单并写入 ${dp} 重启 fail2ban？" y || { log "已取消"; return 0; }
    msg="已更新白名单（${dp}）：${new_ignore}"
  else
    (( ${#tokens[@]} > 0 )) || { log "当前配置未含自定义 ignoreip 条目，无需移除"; return 0; }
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
      ask_yesno "确认从白名单移除 ${target} 并写入 ${dp}？" n || { log "已取消"; return 0; }
    fi
    for i in "${!tokens[@]}"; do (( i != pick - 1 )) && next_tokens+=("${tokens[$i]}"); done
    new_ignore="${next_tokens[*]}"
    msg="已移除 ${target}；当前白名单（${dp}）：${new_ignore:-默认（未显式配置）}"
  fi

  _f2b_commit_jail "$(f2b_param bantime 86400)" "$(f2b_param findtime 600)" "$(f2b_param maxretry 3)" "${new_ignore}" || return 1
  log "${msg}"
  fail2ban-client status sshd || true
}

f2b_menu() {
  local f2b_desc jail_desc p_desc port_desc ig_desc ba_desc a_port j_port j_ignore j_inc j_fac j_max st raw jb jf jm banned
  while :; do
    if ! f2b_installed; then
      f2b_desc="$(ui_badge none "未安装")"
      jail_desc="$(ui_badge none "不可用（未安装 fail2ban）")"
    else
      st="$(systemctl is-active fail2ban 2>/dev/null)" || true
      f2b_desc="$(ui_badge_eq "${st:-未知}" "active" "active" warn "${st:-未知}")"
      raw="$(f2b_status_raw)"
      if [[ -n "${raw}" ]]; then
        banned="$(printf '%s\n' "${raw}" | awk '/Currently banned:/{c=$NF} END{print c+0}' || true)"
        jail_desc="$(ui_badge ok "运行中（封禁 ${banned} 个）")"
      else
        jail_desc="$(ui_badge warn "未启用")"
      fi
    fi
    jb="$(jail_val bantime)"; jf="$(jail_val findtime)"; jm="$(jail_val maxretry)"
    j_inc="$(jail_val bantime.increment)"; j_fac="$(jail_val bantime.factor)"; j_max="$(jail_val bantime.maxtime)"
    j_port="$(jail_val port)"; j_ignore="$(jail_val ignoreip)"
    ba_desc="$(f2b_banaction)"
    if [[ -z "${jb}" && -z "${jf}" && -z "${jm}" ]]; then
      p_desc="$(ui_badge none "未写入配置")"
    else
      p_desc="bantime ${jb:-?} / findtime ${jf:-?} / maxretry ${jm:-?}"
      [[ "${j_inc}" == "true" ]] && p_desc+="（累进封禁 factor=${j_fac:-1} max=${j_max:-604800}）"
    fi
    [[ -n "${j_ignore}" ]] && ig_desc="$(ui_badge ok "${j_ignore}")" || ig_desc="$(ui_badge none "默认（127.0.0.1/8 ::1）")"
    a_port="$(sshd_port)"
    if [[ -z "${a_port}" ]]; then port_desc="$(ui_badge err "sshd 实际端口未知（jail ${j_port:-未写入}）")"
    elif [[ -z "${j_port}" ]]; then port_desc="$(ui_badge warn "jail 端口未写入（sshd 实际 ${a_port}）")"
    elif [[ "${j_port}" == "${a_port}" ]]; then port_desc="$(ui_badge ok "${j_port} = sshd 实际")"
    else port_desc="$(ui_badge err "jail ${j_port} != sshd 实际 ${a_port}")"; fi
    scr_clear
    ui_box_top "fail2ban · sshd jail"
    ui_box_sec "运行状态"
    if f2b_has_legacy_sshd; then
      ui_box_line "${C_Y}$(_f2b_legacy_notice_text)${C_0}"
    fi
    ui_box_kv "服务"      "${f2b_desc}"
    ui_box_kv "jail 状态" "${jail_desc}"
    ui_box_kv "封禁后端"  "${ba_desc}"
    ui_box_kv "参数"      "${p_desc}"
    ui_box_kv "白名单"    "${ig_desc}"
    ui_box_kv "端口"      "${port_desc}"
    ui_box_sec "操作"
    ui_box_item 1 "应用 / 重新应用配置（安装 + 写 99-1804-sshd.local + 重启 + 验证）"
    ui_box_item 2 "查看状态详情（配置片段 / 封禁后端 / 封禁列表 / 日志）"
    ui_box_item 3 "修改参数（封禁时长 / 统计窗口 / 重试次数 / 累进封禁）"
    ui_box_item 4 "封禁 / 解封 IP（解封支持选号或手输，IPv4 / IPv6）"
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

