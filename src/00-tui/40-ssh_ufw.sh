# ============ 模块 5：UFW 与 SSH ============
do_scan_dropins() {
  local f hits
  [[ -d "${SSHD_D}" ]] || return 0
  for f in "${SSHD_D}"/*.conf; do
    [[ -f "${f}" && "${f}" != "${HARD}" ]] || continue
    hits="$(grep -oiE '^[[:space:]]*(Port|PermitRootLogin|AllowUsers|PasswordAuthentication|KbdInteractiveAuthentication|ChallengeResponseAuthentication|PermitEmptyPasswords|X11Forwarding|ClientAliveInterval|ClientAliveCountMax)[[:space:]]' "${f}" 2>/dev/null | awk '{print $1}' | sort -u | tr '\n' ' ' | sed 's/ *$//')" || true
    if [[ -n "${hits}" ]]; then
      if [[ "${f}" < "${HARD}" ]]; then
        warn "警告：${f} 排序在 01- 之前且含 ${hits}，会压过本程序的配置。"
      else
        warn "提示：${f} 含 ${hits}，但排序在 01- 之后，被 01- 压住、不会生效。"
      fi
    fi
  done
}

sshd_allowusers_tokens() {   # 从 sshd -T 提取存在的非 root AllowUsers 列表（空格分隔）
  local entries tok u
  local -a out=()
  entries="$(ssh_allowusers_entries)"
  [[ -n "${entries}" ]] || return 0
  while IFS= read -r tok; do
    [[ -n "${tok}" ]] || continue
    u="${tok%%@*}"
    [[ -n "${u}" && "${u}" != "root" ]] && user_exists "${u}" && out+=("${tok}")
  done <<< "${entries}"
  (( ${#out[@]} > 0 )) && printf '%s' "${out[*]}"
  return 0
}

sshd_allowusers_raw() {   # 从 sshd -T 提取完整 allowusers 列表（空格分隔，含顺序）
  awk 'tolower($1)=="allowusers"{for(i=2;i<=NF;i++) printf "%s%s", (n++?" ":""), $i}' <<<"$1"
}

resolve_harden_allowusers() {   # 解析加固要写入的 AllowUsers，写入 HARDEN_ALLOWUSERS
  local existing_au
  local -a au_arr=()
  HARDEN_ALLOWUSERS=""
  existing_au="$(sshd_allowusers_tokens)"
  [[ -n "${existing_au}" ]] && read -ra au_arr <<< "${existing_au}"
  if (( ${#au_arr[@]} >= 2 )) && ask_yesno "检测到当前 sshd 已配置多个非 root AllowUsers（${existing_au}），沿用该白名单？" y; then
    HARDEN_ALLOWUSERS="${existing_au}"; return 0
  fi
  if [[ -z "${ADMIN_USER}" ]] || ! user_exists "${ADMIN_USER}" || ! user_is_nonroot "${ADMIN_USER}"; then
    resolve_admin_user || true
  fi
  need_admin || return 1
  getent passwd "${ADMIN_USER}" >/dev/null 2>&1 || { die_action "系统用户 ${ADMIN_USER} 不存在。AllowUsers 写它会让所有账号（含当前会话）下次登录被拒"; return 1; }
  user_is_nonroot "${ADMIN_USER}" || { die_action "SSH 加固必须使用非 root 管理员账号（UID 0 禁止）"; return 1; }
  HARDEN_ALLOWUSERS="${ADMIN_USER}"
}

ufw_precheck() {   # ufw_precheck <当前端口> <目标端口>：UFW active 时强制检查放行；否则要求显式确认外部防火墙
  local cur="$1" target="$2" st="未安装"
  if command -v ufw >/dev/null 2>&1; then fw_refresh; st="$(fw_state)"; fi
  if [[ "${st}" == "active" ]]; then
    fw_has_rule "${target}/tcp" || { die_action "ufw 已启用但未放行 ${target}/tcp。请先用本菜单 2 放行（铁律：UFW 先于 sshd）"; return 1; }
    if [[ "${cur}" != "${target}" ]] && ! fw_has_rule "${cur}/tcp"; then
      die_action "迁移期间旧端口 ${cur}/tcp 必须保持放行（闸门二确认前不能断退路）。请先用本菜单 2 放行"
      return 1
    fi
    return 0
  fi
  warn "ufw 当前状态：${st}（本脚本不会自动放行外部防火墙 / nftables / iptables）"
  if [[ "${cur}" != "${target}" ]]; then
    warn "端口迁移期间须在云安全组或现有防火墙中同时放行新端口 ${target}/tcp，并暂留旧端口 ${cur}/tcp"
  else
    warn "须确保云安全组或现有防火墙已放行 ${target}/tcp"
  fi
  ask_yesno "确认已在云安全组或其他防火墙放行 ${target}/tcp，继续 SSH 加固？" n \
    || { warn "已取消：请先放行目标端口或启用 UFW 后再加固"; return 1; }
}

ssh_harden_restore_hard() {
  local existed="$1" bak="$2"
  if (( existed )) && [[ -n "${bak}" && -f "${bak}/01-hardening.conf" ]]; then
    cp -a "${bak}/01-hardening.conf" "${HARD}" 2>/dev/null || true
  elif (( ! existed )); then
    rm -f -- "${HARD}"
  fi
}

_ssh_harden_abort() {
  local existed="$1" bak="$2" msg="$3" hint="${4:-}"
  ssh_harden_restore_hard "${existed}" "${bak}"
  audit_log "ssh_harden" "${HARD}" "rollback" "${msg}"
  die_action "${msg}"
  [[ -n "${hint}" ]] && warn "${hint}"
  return 1
}

ssh_harden() {   # ssh_harden <目标端口> [--key-verified]：写 drop-in + 闸门；成功 0，拒绝 1
  local target="$1" key_verified=0 cur actual listening ports migration=0 HARDEN_ALLOWUSERS="" eff_now login_hint_user gate1_prompt
  [[ "${2:-}" == "--key-verified" ]] && key_verified=1
  local hard_existed=0 prev_bak="" port_listening=1 desired eff_after pwd_after kbd_after root_after empty_after x11_after cai_after cacm_after kbd_key kbd_dir
  [[ -f "${SSHD_CFG}" ]] || { die_action "未找到 ${SSHD_CFG}"; return 1; }
  grep -qiE '^[[:space:]]*Include[[:space:]]' "${SSHD_CFG}" \
    || { die_action "需先在 sshd_config 启用 Include drop-in（本流程依赖 drop-in 覆盖）"; return 1; }
  resolve_harden_allowusers || return 1

  cur="$(sshd_port)"
  [[ -n "${cur}" ]] || { die_action "无法读取 sshd 当前端口（sshd -T 失败）。手动跑 sshd -T 看报错（常见：/run/sshd 缺失，mkdir -p /run/sshd）"; return 1; }
  [[ "${cur}" != "${target}" ]] && migration=1
  if (( migration )); then log "端口迁移：sshd 当前 ${cur} → 目标 ${target}"
  else log "sshd 已在端口 ${target}：只重写加固配置，无端口迁移"; fi

  ufw_precheck "${cur}" "${target}" || return 1

  eff_now="$(ssh_eff)"
  kbd_key="$(sshd_kbd_key "${eff_now}")"
  kbd_dir="$(sshd_kbd_directive "${eff_now}")"
  printf -v desired 'Port %s\nPermitRootLogin no\nPasswordAuthentication no\n%s no\nPubkeyAuthentication yes\nPermitEmptyPasswords no\nX11Forwarding no\nClientAliveInterval 300\nClientAliveCountMax 2\nAllowUsers %s\nMaxAuthTries 3' \
    "${target}" "${kbd_dir}" "${HARDEN_ALLOWUSERS}"
  if command -v ss >/dev/null 2>&1; then
    ports="$(ss_listen_ports)"
    grep -qE "[:.]${target}$" <<<"${ports}" || port_listening=0
  fi
  if (( port_listening )) && [[ -f "${HARD}" ]] && [[ "$(cat "${HARD}")" == "${desired}" ]] \
     && grep -qx 'passwordauthentication no' <<<"${eff_now}" \
     && grep -qx "${kbd_key} no" <<<"${eff_now}" \
     && grep -qx 'permitrootlogin no' <<<"${eff_now}" \
     && grep -qx 'permitemptypasswords no' <<<"${eff_now}" \
     && grep -qx 'x11forwarding no' <<<"${eff_now}" \
     && grep -qx 'clientaliveinterval 300' <<<"${eff_now}" \
     && grep -qx 'clientalivecountmax 2' <<<"${eff_now}" \
     && grep -qx "port ${target}" <<<"${eff_now}" \
     && [[ "$(sshd_allowusers_raw "${eff_now}")" == "${HARDEN_ALLOWUSERS,,}" ]] \
     && grep -qx 'maxauthtries 3' <<<"${eff_now}"; then
    log "SSH 加固已满足：${HARD} 与 sshd -T 生效值均已达标，未重写配置、未重启 sshd"
    return 0
  fi
  do_scan_dropins

  if [[ -f "${HARD}" ]]; then hard_existed=1; prev_bak="$(backup_file "${HARD}")" || true; fi
  printf '%s\n' "${desired}" > "${HARD}" || { _ssh_harden_abort "${hard_existed}" "${prev_bak}" "写入 ${HARD} 失败"; return 1; }
  sshd -t || { _ssh_harden_abort "${hard_existed}" "${prev_bak}" "sshd -t 校验失败，已还原 ${HARD}。可用备份目录核查：${BK_ROOT}/"; return 1; }

  eff_after="$(ssh_eff)"
  actual="$(sshd_port "${eff_after}")"
  [[ "${actual}" == "${target}" ]] || {
    _ssh_harden_abort "${hard_existed}" "${prev_bak}" \
      "sshd -T 实际端口 ${actual:-未知} != 期望 ${target}（已还原 ${HARD}）" \
      "多半是 ${SSHD_D}/ 下的覆盖文件或 ${SSHD_CFG} 前置指令抢了优先权（先出现者优先）；请检查后重试"
    return 1
  }
  pwd_after="$(eff_val "${eff_after}" passwordauthentication)"
  kbd_after="$(eff_val "${eff_after}" "${kbd_key}")"
  root_after="$(eff_val "${eff_after}" permitrootlogin)"
  empty_after="$(eff_val "${eff_after}" permitemptypasswords)"
  x11_after="$(eff_val "${eff_after}" x11forwarding)"
  cai_after="$(eff_val "${eff_after}" clientaliveinterval)"
  cacm_after="$(eff_val "${eff_after}" clientalivecountmax)"
  [[ "${pwd_after}" == "no" && "${kbd_after}" == "no" && "${root_after}" == "no" \
     && "${empty_after}" == "no" && "${x11_after}" == "no" \
     && "${cai_after}" == "300" && "${cacm_after}" == "2" ]] || {
    _ssh_harden_abort "${hard_existed}" "${prev_bak}" \
      "sshd -T 生效策略未达标（PasswordAuthentication=${pwd_after}，${kbd_dir}=${kbd_after}，PermitRootLogin=${root_after}，PermitEmptyPasswords=${empty_after}，X11Forwarding=${x11_after}，ClientAliveInterval=${cai_after}，ClientAliveCountMax=${cacm_after}，已还原 ${HARD}）" \
      "多半是 ${SSHD_D}/ 中排序在 01- 之前的配置或 ${SSHD_CFG} 在 Include 之前已设置同名指令（先出现者优先）；请检查后重试"
    return 1
  }
  log "sshd -T 确认：端口 ${actual}、禁密码/禁键盘交互/禁 root/禁空密/禁 X11 及保活策略均已生效"

  # 闸门一：密钥登录验证（铁律 2；标准初始化第 4 步已验证单用户时跳过重复确认）
  if (( key_verified )) && [[ "${HARDEN_ALLOWUSERS}" != *" "* ]]; then
    log "第 4 步已验证 ${HARDEN_ALLOWUSERS%%@*} 密钥登录与 sudo，跳过重复闸门"
  else
    ui_gate_top "禁密码前确认密钥登录"
    ui_gate_line "风险后果：即将禁用 SSH 密码登录与 root 登录；若密钥不可用将被锁死。"
    if [[ "${HARDEN_ALLOWUSERS}" == *" "* ]]; then
      ui_gate_line "必做动作：确认白名单用户（${HARDEN_ALLOWUSERS}）均可密钥登录且有 sudo。"
      gate1_prompt="已确认白名单用户（${HARDEN_ALLOWUSERS}）均可通过密钥登录且具备 sudo 权限吗？"
    else
      ui_gate_line "必做动作：确认已用新终端验证 ${HARDEN_ALLOWUSERS%%@*} 密钥登录成功。"
      gate1_prompt="已用新终端验证过 ${HARDEN_ALLOWUSERS%%@*} 的密钥登录吗？"
    fi
    ui_gate_line "恢复退路：若取消，脚本会还原 ${HARD} 且不重启 sshd。"
    ui_gate_end
    if ! ask_yesno "${gate1_prompt}" n; then
      ssh_harden_restore_hard "${hard_existed}" "${prev_bak}"
      audit_log "ssh_harden" "${HARD}" "rollback" "gate1_rejected"
      warn "先验证密钥登录再加固。已还原 ${HARD} 且未 reload ssh，当前 ssh 配置未变，可安全返回"
      return 1
    fi
  fi

  # Ubuntu 22.10+ ssh.socket 会覆盖 sshd_config Port；统一转回标准 ssh.service
  if systemctl is-enabled ssh.socket >/dev/null 2>&1 || systemctl is-active ssh.socket >/dev/null 2>&1; then
    log "检测到 ssh.socket 套接字激活，切换回标准 ssh.service 模式（否则新端口不生效）"
    { systemctl disable --now ssh.socket && systemctl enable ssh.service; } \
      || { audit_log "ssh_harden" "${HARD}" "fail" "ssh_socket_switch_failed"; die_action "切换 ssh.socket → ssh.service 失败，未重启 sshd（配置已写但未生效）"; return 1; }
  fi
  systemctl restart ssh || { audit_log "ssh_harden" "${HARD}" "fail" "ssh_restart_failed"; die_action "ssh 启动失败（sshd -t 已过，多为权限/服务名问题）；备份在 ${BK_ROOT}/"; return 1; }
  log "sshd 已生效：新端口 ${target}"

  if command -v ss >/dev/null 2>&1; then
    listening=0
    for _ in $(seq 1 10); do
      ports="$(ss_listen_ports)"
      grep -qE "[:.]${target}$" <<<"${ports}" && { listening=1; break; }
      sleep 0.3
    done
    (( listening )) || warn "3 秒内未见端口 ${target} 监听，请手动检查：ss -tlnp | grep ${target}"
  fi

  login_hint_user="${ADMIN_USER:-${HARDEN_ALLOWUSERS%% *}}"
  login_hint_user="${login_hint_user%%@*}"
  detect_connect_host
  ui_gate_top "切端口后新终端验证"
  ui_gate_line "风险后果：未确认前关闭旧会话或错配安全组会导致无法连接 VPS。"
  ui_gate_line "必做动作：保持本会话不断开！立即新开终端执行："
  ui_gate_line "  ssh -p ${target} ${login_hint_user}@${CONNECT_HOST_DISPLAY}"
  [[ -n "${CONNECT_HOST_NOTE}" ]] && ui_gate_line "${CONNECT_HOST_NOTE}"
  ui_gate_line "  确认密钥登录成功且 root 被拒。"
  if (( migration )); then
    ui_gate_line "安全组：同步云平台安全组，放行 ${target}、暂留 ${cur} 直至确认。"
  else
    ui_gate_line "安全组：确认云平台安全组已放行 ${target}（本机 UFW 已放行）。"
  fi
  ui_gate_end
  printf '\n'

  # 闸门二：新终端验证（铁律 3）
  if ! ask_yesno "新终端已用新端口成功登录？" n; then
    audit_log "ssh_harden" "${HARD}" "warn" "gate2_unconfirmed port=${target} old=${cur}"
    warn "未确认新端口可用。当前 ${cur}/tcp 放行规则保持不动以保旧会话可回退。"
    if ask_yesno "当前会话仍存活，是否立即就地回滚 ${HARD} 并重启 ssh 服务恢复原端口 ${cur}？" y; then
      local rb_ok=1 rb_listen=0 rb_ports=""
      ssh_harden_restore_hard "${hard_existed}" "${prev_bak}"
      if ! sshd -t; then
        rb_ok=0
        warn "就地回滚后 sshd -t 校验失败"
      elif ! systemctl restart ssh; then
        rb_ok=0
        warn "就地回滚后 systemctl restart ssh 失败"
      elif command -v ss >/dev/null 2>&1; then
        for _ in $(seq 1 10); do
          rb_ports="$(ss_listen_ports)"
          grep -qE "[:.]${cur}$" <<<"${rb_ports}" && { rb_listen=1; break; }
          sleep 0.3
        done
        (( rb_listen )) || warn "3 秒内未见原端口 ${cur} 恢复监听，请手动检查：ss -tlnp | grep ${cur}"
      fi
      if (( rb_ok )); then
        audit_log "ssh_harden" "${HARD}" "rollback" "gate2_inplace_rollback restored_port=${cur}"
        log "已完成就地回滚：已还原 ${HARD} 并重启 ssh 恢复原端口 ${cur}（${cur}/tcp 放行规则保持不动）"
      else
        audit_log "ssh_harden" "${HARD}" "fail" "gate2_inplace_rollback_failed restored_port=${cur}"
        warn "就地回滚未完全成功！恢复指引：保持当前会话勿关，或用云控制台/VNC 登录后还原 ${BK_ROOT}/ 下备份，再 systemctl restart ssh"
      fi
    else
      warn "未执行就地回滚。恢复指引：若已锁死，用云控制台/VNC 登录后还原 ${BK_ROOT}/ 下备份，再 systemctl reload ssh"
    fi
    return 1
  fi
  if (( migration )) && command -v ufw >/dev/null 2>&1; then
    fw_refresh
    if [[ "$(fw_state)" == "active" ]] && fw_has_rule "${cur}/tcp"; then
      if ufw delete allow "${cur}/tcp"; then
        audit_log "ufw_delete" "${cur}/tcp" "ok" "migration_cleanup"
        log "已移除 ${cur}/tcp 临时放行规则（ufw）"
      else
        audit_log "ufw_delete" "${cur}/tcp" "fail" "migration_cleanup"
        warn "删除 ${cur}/tcp 规则失败，请手动执行：ufw delete allow ${cur}/tcp"
      fi
    fi
  fi
  audit_log "ssh_harden" "${HARD}" "ok" "port=${target} allowusers=${HARDEN_ALLOWUSERS}"
  printf '\n'
  log "SSH 加固完成。可粘贴到本地 ~/.ssh/config 的配置片段："
  printf '\n'
  ssh_client_config_snippet "${target}" "${login_hint_user}"
  printf '\n'
  log "提醒：云安全组（或外部防火墙）若仍放行 ${cur}，请手动关闭。"
  log "云厂商预置用户（如 ubuntu/admin）若不在 AllowUsers 内已被屏蔽；确认不用可手动删除。"
}

fw_ensure_port() {   # fw_ensure_port <端口> <日志前缀>：已放行跳过，未放行则 allow 并刷新
  local p="$1" label="${2:-端口}"
  if ! fw_has_rule "${p}/tcp"; then
    ufw allow "${p}/tcp" || { audit_log "ufw_allow" "${p}/tcp" "fail"; die_action "放行${label} ${p}/tcp 失败"; return 1; }
    audit_log "ufw_allow" "${p}/tcp" "ok"
    fw_refresh
    log "已放行${label} ${p}/tcp"
  fi
}

fw_allow_business_port() {   # fw_allow_business_port <端口>：放行 tcp；已存在则不重复添加
  local p="$1"
  fw_refresh
  fw_has_rule "${p}/tcp" && { log "已存在 ${p}/tcp 放行规则（未重复添加）"; return 0; }
  fw_ensure_port "${p}" "业务端口"
}

fw_prepare_for_ssh() {   # fw_prepare_for_ssh <当前端口> <目标端口>
  local cur="$1" target="$2" p ports fresh=0
  command -v ufw >/dev/null 2>&1 || { die_action "未找到 ufw，请先安装基础工具（菜单 2）"; return 1; }
  fw_refresh
  if [[ "$(fw_state)" != "active" ]]; then
    fresh=1
    log "配置 UFW：默认拒绝入站，允许出站"
    ufw default deny incoming  || { audit_log "ufw_default" "incoming" "fail" "policy=deny"; die_action "设置 ufw 默认入站策略失败"; return 1; }
    audit_log "ufw_default" "incoming" "ok" "policy=deny"
    ufw default allow outgoing || { audit_log "ufw_default" "outgoing" "fail" "policy=allow"; die_action "设置 ufw 默认出站策略失败"; return 1; }
    audit_log "ufw_default" "outgoing" "ok" "policy=allow"
  fi
  if [[ "${cur}" != "${target}" ]] && ! fw_has_rule "${cur}/tcp"; then
    ufw allow "${cur}/tcp" || { audit_log "ufw_allow" "${cur}/tcp" "fail" "migration_temp"; die_action "放行当前 SSH 端口 ${cur}/tcp 失败"; return 1; }
    audit_log "ufw_allow" "${cur}/tcp" "ok" "migration_temp"
    fw_refresh
    log "已临时放行当前 SSH 端口 ${cur}/tcp（迁移期间保退路，闸门二确认后才删除）"
  fi
  fw_ensure_port "${target}" "目标 SSH 端口" || return 1
  if (( fresh )); then
    if ask_yesno "放行 80/443（HTTP/HTTPS，仅 tcp）？" n; then
      fw_allow_business_port 80 || return 1
      fw_allow_business_port 443 || return 1
    else
      log "不放行 80/443"
    fi
    ports="$(ask_input_opt "还需放行的端口 逗号分隔，仅 tcp，例如 8080,8443" v_ports_list "不放行")" \
      || { die_action "未取得端口列表，已停止 UFW 配置（可回菜单 5 手动添加）"; return 1; }
    for p in ${ports//,/ }; do
      [[ -n "${p}" ]] && { fw_allow_business_port "${p}" || return 1; }
    done
  else
    log "ufw 已启用：不询问业务端口，现有规则保持不变（可在菜单 5 中直接增删）"
  fi
  fw_refresh
  # 铁律：确认目标端口（及迁移期旧端口）已放行才允许启用防火墙
  fw_has_rule "${target}/tcp" || { die_action "ufw 中未见 ${target}/tcp 放行规则，拒绝启用（防锁死）。请检查 ufw 输出后重试"; return 1; }
  if [[ "${cur}" != "${target}" ]] && ! fw_has_rule "${cur}/tcp"; then
    die_action "ufw 中未见迁移期旧端口 ${cur}/tcp 放行规则，拒绝启用（防锁死）。请检查 ufw 输出后重试"; return 1
  fi
  if [[ "$(fw_state)" != "active" ]]; then
    ufw --force enable || { audit_log "ufw_enable" "ufw" "fail"; die_action "启用 ufw 失败"; return 1; }
    audit_log "ufw_enable" "ufw" "ok"
    log "UFW 已启用（默认拒绝入站：仅上述端口可达）"
  else
    log "UFW 已启用且规则就绪（已满足，未改动现有规则）"
  fi
}

fw_do_status() {
  fw_refresh
  log "ufw 状态："
  printf '%s\n\n' "${FW_VERB}"
  if [[ "$(fw_state)" == "active" ]]; then
    log "规则（编号，删除按编号）："
    printf '%s\n' "${FW_RAW}"
  else
    log "ufw 未启用：以下为已添加的规则（无编号，启用后才能按编号删除）："
    printf '%s\n' "${FW_ADDED}"
  fi
}

fw_do_allow() {
  local act_op op action="allow" action_cn="放行" ports protos src="" comment="" p proto detail
  local -a args=()
  ui_box_top "添加 UFW 规则"
  ui_box_sec "规则动作"
  ui_box_item 1 "allow（放行）"
  ui_box_item 2 "limit（限速，防爆破推荐）"
  ui_box_item 3 "deny（拒绝）"
  ui_box_quit
  ui_box_end
  ask_menu "选择动作" 3
  act_op="${UI_REPLY}"
  [[ "${act_op}" == "0" ]] && return 0
  case "${act_op}" in
    1) action="allow"; action_cn="放行" ;;
    2) action="limit"; action_cn="限速" ;;
    3) action="deny";  action_cn="拒绝" ;;
  esac
  ui_box_top "添加 UFW ${action_cn}规则"
  ui_box_item 1 "tcp"
  ui_box_item 2 "udp"
  ui_box_item 3 "tcp+udp"
  ui_box_quit
  ui_box_end
  ask_menu "选择协议" 3
  op="${UI_REPLY}"
  [[ "${op}" == "0" ]] && return 0
  ports="$(ask_input_opt "端口 1-65535，逗号分隔可多个" v_ports_list "返回")"
  [[ -n "${ports}" ]] || return 0
  if ask_yesno "限制来源 IP（如 1.2.3.4 或 10.0.0.0/8）？" n; then
    src="$(ask_input_opt "来源地址" v_ip_or_cidr_opt "返回")"
    [[ -n "${src}" ]] || return 0
  fi
  comment="$(ask_input_opt "规则备注（可选，<=64 字符，禁引号/反斜杠）" v_ufw_comment_opt "无备注")" \
    || { die_action "备注输入中断"; return 0; }
  case "${op}" in 1) protos="tcp" ;; 2) protos="udp" ;; *) protos="tcp udp" ;; esac
  for p in ${ports//,/ }; do
    [[ -n "${p}" ]] || continue
    for proto in ${protos}; do
      args=("${action}")
      if [[ -n "${src}" ]]; then
        args+=(from "${src}" to any port "${p}" proto "${proto}")
      else
        args+=("${p}/${proto}")
      fi
      [[ -n "${comment}" ]] && args+=(comment "${comment}")
      detail="${src:+from=${src}}"
      [[ -n "${comment}" ]] && detail+="${detail:+ }comment=${comment}"
      if ufw "${args[@]}"; then
        audit_log "ufw_${action}" "${p}/${proto}" "ok" "${detail}"
        log "已${action_cn} ${p}/${proto}${src:+（仅 ${src}）}${comment:+ [备注: ${comment}]}"
      else
        audit_log "ufw_${action}" "${p}/${proto}" "fail" "${detail}"
        die_action "${action_cn} ${p}/${proto} 失败"
        return 0
      fi
    done
  done
  fw_refresh
}

fw_do_delete() {
  local num count port rule sshp
  fw_refresh
  if [[ "$(fw_state)" != "active" ]]; then
    warn "ufw 未启用，拿不到规则编号，无法按编号删除"
    log "可选：先启用防火墙再回来删除；或用 'ufw show added' 查看，再执行 'ufw delete allow <规则>'"
    return 0
  fi
  count="$(fw_rule_count)"
  printf '%s\n' "${FW_RAW}"
  [[ "${count}" != "0" ]] || { log "当前没有可删除的规则"; return 0; }
  ask_menu "删除第几条？" "${count}" "返回"
  [[ "${UI_REPLY}" == "0" ]] && return 0
  num="${UI_REPLY}"
  rule="$(fw_rule_line "${num}")"
  [[ -n "${rule}" ]] || { warn "未找到编号 ${num} 的规则（列表可能已变化）"; return 0; }
  port="${rule%%[[:space:]]*}"
  sshp="$(sshd_port)"
  printf '将删除：[%s] %s\n' "${num}" "${rule}"
  if [[ -n "${sshp}" ]] && _ufw_rule_matches_ssh_port "${rule}" "${sshp}"; then
    ui_gate_top "高危删除当前 SSH 防火墙规则"
    ui_gate_line "命中规则：[${num}] ${rule}"
    ui_gate_line "风险后果：这是当前 SSH 端口（${sshp}/tcp）的放行/限速规则。"
    ui_gate_line "删除后可能立即断开连接，若无其他放行端口或 VNC 退路将被锁死。"
    ui_gate_line "必做动作：确认仍有其他可用 SSH 规则或云控制台退路后再确认。"
    ui_gate_end
  fi
  if ask_yesno "确认删除这条规则？" n; then
    if ufw --force delete "${num}"; then
      audit_log "ufw_delete" "${port:-rule#${num}}" "ok"
      log "已删除编号 ${num}"
    else
      audit_log "ufw_delete" "${port:-rule#${num}}" "fail"
      warn "删除编号 ${num} 失败（列表可能已变化），请重开菜单核对"
    fi
    fw_refresh
  fi
}

fw_do_toggle() {
  local sshp
  fw_refresh
  if [[ "$(fw_state)" == "active" ]]; then
    ui_gate_top "禁用 UFW 防火墙"
    ui_gate_line "风险后果：禁用后所有监听端口将对公网暴露（仅剩 sshd 自身策略）。"
    ui_gate_line "且系统重启后 UFW 不会自动重新启用。"
    ui_gate_line "必做动作：确认外部云安全组或替代防火墙已接管防护后再确认。"
    ui_gate_end
    if ask_yesno "确认禁用 ufw？" n; then
      ufw disable || { audit_log "ufw_disable" "ufw" "fail"; die_action "禁用 ufw 失败"; return 0; }
      audit_log "ufw_disable" "ufw" "ok"
      log "ufw 已禁用"
    else
      log "保持启用"
    fi
    return 0
  fi
  sshp="$(sshd_port)"
  [[ -n "${sshp}" ]] || { warn "无法确定 SSH 端口（sshd -T 读不到），拒绝启用（防锁死）"; return 0; }
  if ! fw_has_rule "${sshp}/tcp"; then
    log "启用前先补放行 SSH 端口 ${sshp}/tcp（铁律：UFW 先于 sshd）"
    fw_ensure_port "${sshp}" "SSH 端口" || return 0
  fi
  if ask_yesno "启用 ufw（默认拒绝入站）？" y; then
    ufw --force enable || { audit_log "ufw_enable" "ufw" "fail"; die_action "启用 ufw 失败"; return 0; }
    audit_log "ufw_enable" "ufw" "ok"
    log "ufw 已启用"
  fi
}

fw_do_default() {
  local dir="incoming" dir_cn="入站" val="deny"
  fw_refresh
  ui_box_top "修改 UFW 默认策略"
  ui_box_kv "当前策略" "入站 $(fw_default_in) / 出站 $(fw_default_out)"
  ui_box_sec "选择方向"
  ui_box_item 1 "入站 incoming"
  ui_box_item 2 "出站 outgoing"
  ui_box_quit
  ui_box_end
  ask_menu "改哪一项" 2
  [[ "${UI_REPLY}" == "0" ]] && return 0
  [[ "${UI_REPLY}" == "2" ]] && { dir="outgoing"; dir_cn="出站"; }
  ui_box_top "设置${dir_cn}默认策略"
  ui_box_item 1 "allow（放行）"
  ui_box_item 2 "deny（拒绝）"
  ui_box_quit
  ui_box_end
  ask_menu "设为" 2
  [[ "${UI_REPLY}" == "0" ]] && return 0
  [[ "${UI_REPLY}" == "1" ]] && val="allow"
  if [[ "${dir}" == "incoming" && "${val}" == "allow" ]]; then
    warn "入站默认放行 = 防火墙基本失效（只剩未放行项被挡不住），仅在调试时用"
    ask_yesno "确认把入站默认策略改为 allow？" n || return 0
  fi
  ufw default "${val}" "${dir}" || { audit_log "ufw_default" "${dir}" "fail" "policy=${val}"; die_action "修改${dir_cn}默认策略失败"; return 0; }
  audit_log "ufw_default" "${dir}" "ok" "policy=${val}"
  fw_refresh
  log "默认策略已更新：入站 $(fw_default_in) / 出站 $(fw_default_out)"
}

fw_do_show_sshd() {
  local eff
  eff="$(ssh_eff)"
  ui_box_top "sshd 生效值与加固文件"
  ui_box_sec "sshd 实际生效值（sshd -T）"
  if [[ -z "${eff}" ]]; then warn "sshd -T 失败，手动排查：sshd -T（常见：/run/sshd 缺失）"
  else printf '%s\n' "${eff}" | grep -E '^(port|permitrootlogin|passwordauthentication|pubkeyauthentication|permitemptypasswords|x11forwarding|clientaliveinterval|clientalivecountmax|maxauthtries|allowusers|kbdinteractiveauthentication|challengeresponseauthentication) ' || true; fi
  ui_box_sec "加固文件（${HARD}）"
  [[ -f "${HARD}" ]] && cat "${HARD}" || warn "未找到 ${HARD}（尚未执行加固）"
  ui_box_sec "drop-in 覆盖检查"
  do_scan_dropins
  ui_box_end
}

fw_do_change_port() {
  local cur target j_port dp
  cur="$(sshd_port)"
  [[ -n "${cur}" ]] || { warn "读不到 sshd 当前端口（sshd -T 失败），无法安全改端口"; return 0; }
  target="$(ask_input_def "新 SSH 端口 1024-65535，避开 22/2222" v_ssh_port "$(rand_port)")" \
    || { warn "输入中断，已取消改端口"; return 0; }
  [[ "${target}" != "${cur}" ]] || { log "与当前生效端口相同，无需迁移"; return 0; }
  if command -v ufw >/dev/null 2>&1; then
    fw_refresh
    if [[ "$(fw_state)" == "active" ]] && ! fw_has_rule "${target}/tcp"; then
      ask_yesno "ufw 未放行 ${target}/tcp，先放行再加固？" y || return 0
      fw_ensure_port "${target}" "目标端口" || return 0
    fi
  fi
  ssh_harden "${target}" || return 0
  # 联动检测并同步 fail2ban sshd jail 端口
  dp="$(f2b_dropin_path)"
  if f2b_installed && { systemctl is-active --quiet fail2ban 2>/dev/null || [[ -f "${dp}" || -f "${JAIL}" ]]; }; then
    j_port="$(jail_val port)"
    if [[ "${j_port}" != "${target}" ]]; then
      warn "fail2ban 当前端口（${j_port:-未配置}）与新 SSH 端口 ${target} 不一致"
      if ask_yesno "检测到 fail2ban 当前端口（${j_port:-未配置}）与新 SSH 端口 ${target} 不一致，是否立即同步更新 fail2ban 并重启服务？" y; then
        if f2b_write_jail "${target}" "$(f2b_param bantime 86400)" "$(f2b_param findtime 600)" "$(f2b_param maxretry 3)"; then
          audit_log "f2b_port_sync" "${dp}" "ok" "port=${target} prev=${j_port:-unset}"
          log "已同步更新 fail2ban sshd jail 端口为 ${target}（${dp}）并重启验证通过"
        else
          audit_log "f2b_port_sync" "${dp}" "fail" "port=${target}"
          warn "同步 fail2ban 失败，请稍后前往主菜单 6 检查并应用"
        fi
      else
        warn "已跳过 fail2ban 同步，请尽快前往主菜单 6 手动更新端口为 ${target}"
      fi
    fi
  fi
}

fw_do_restore() {
  local -a backs=()
  local d i=1 prev newport cur
  while IFS= read -r d; do
    [[ -f "${d}/01-hardening.conf" ]] && backs+=("${d}")
  done < <(bk_list_dirs)
  (( ${#backs[@]} > 0 )) || { log "没有 01-hardening.conf 的备份（备份目录：${BK_ROOT}）"; return 0; }
  ui_box_top "从备份恢复 01-hardening.conf"
  ui_box_line "${C_D}可用备份（新 -> 旧）${C_0}"
  for d in "${backs[@]}"; do ui_box_item "${i}" "${d}"; i=$((i + 1)); done
  ui_box_quit "返回"
  ui_box_end
  ask_menu "恢复第几份？" "${#backs[@]}" "返回"
  [[ "${UI_REPLY}" == "0" ]] && return 0
  d="${backs[UI_REPLY - 1]}"
  printf '将用 %s/01-hardening.conf 覆盖 %s，内容：\n' "${d}" "${HARD}"
  cat "${d}/01-hardening.conf"
  ask_yesno "确认恢复？" n || return 0
  cur="$(sshd_port)"
  prev="$(backup_file "${HARD}")" || true
  cp -a "${d}/01-hardening.conf" "${HARD}" || { audit_log "ssh_restore" "${HARD}" "fail" "copy_failed"; die_action "复制备份文件到 ${HARD} 失败"; return 0; }
  if ! sshd -t; then
    warn "恢复后的文件语法校验失败，已还原恢复前的版本"
    [[ -n "${prev}" ]] && cp -a "${prev}/01-hardening.conf" "${HARD}" || rm -f -- "${HARD}"
    audit_log "ssh_restore" "${HARD}" "rollback" "sshd_t_failed"
    return 0
  fi
  audit_log "ssh_restore" "${HARD}" "ok" "from=${d}"
  log "已恢复 ${HARD}"

  newport="$(awk '/^[Pp]ort[[:space:]]/ {p=$2} END{print p}' "${HARD}" | tr -d '\r')" || true
  if [[ -n "${newport}" ]]; then
    [[ "${newport}" != "${cur}" ]] && log "备份文件指定端口 ${newport}（原 sshd 生效端口 ${cur:-未知}）"
    if command -v ufw >/dev/null 2>&1; then
      fw_refresh
      if [[ "$(fw_state)" == "active" ]] && ! fw_has_rule "${newport}/tcp"; then
        warn "ufw 未放行 ${newport}/tcp，现在重启 sshd 会锁死"
        if ask_yesno "先放行 ${newport}/tcp 再继续？" y; then
          fw_ensure_port "${newport}" "端口" || { warn "未重启 sshd"; return 0; }
        else
          warn "已中止，未重启 sshd；该文件将在下次 sshd 重启时生效（届时务必先放行端口）"; return 0
        fi
      elif [[ "$(fw_state)" != "active" ]]; then
        warn "ufw 未启用：若现在重启 sshd，请确保云安全组或其他防火墙已放行 ${newport}/tcp"
      fi
    else
      warn "未安装 ufw：若现在重启 sshd，请确保云安全组或其他防火墙已放行 ${newport}/tcp"
    fi
  fi
  if ask_yesno "现在重启 ssh 让恢复的配置生效？" n; then
    systemctl restart ssh || { die_action "ssh 重启失败；备份在 ${BK_ROOT}/"; return 0; }
    warn "本会话不要断开：立刻新开终端验证登录，通过前别关旧窗口"
  else
    log "未重启，恢复的配置将在下次 sshd 重启时生效"
  fi
}

fw_menu() {
  local eff e_root e_pwd e_kbd kbd_key e_users e_tries hard_users sshp fw_s st_port st_root st_pwd st_kbd st_hard
  auto_detect_admin
  while :; do
    fw_refresh; fw_s="$(fw_state)"; eff="$(ssh_eff)"; sshp="$(sshd_port "${eff}")"
    e_root="$(eff_val "${eff}" permitrootlogin)"
    e_pwd="$(eff_val "${eff}" passwordauthentication)"
    kbd_key="$(sshd_kbd_key "${eff}")"
    e_kbd="$(eff_val "${eff}" "${kbd_key}")"
    e_users="$(sshd_allowusers_raw "${eff}")"; [[ -n "${e_users}" ]] || e_users="未限制"
    e_tries="$(eff_val "${eff}" maxauthtries)"
    hard_users=""; [[ -f "${HARD}" ]] && hard_users="$(sed -n 's/^AllowUsers[[:space:]]\+//p' "${HARD}" | tr -d '\r')"
    if [[ -n "${hard_users}" && -n "${ADMIN_USER:-}" && "${hard_users}" != "${ADMIN_USER}" ]]; then
      e_users="${e_users} ${C_Y}（本进程管理员为 ${ADMIN_USER}，改用单用户加固后将覆盖）${C_0}"
    fi

    if [[ -z "${sshp}" ]]; then st_port="$(ui_badge err "未知（sshd -T 失败）")"
    elif [[ "${fw_s}" != "active" ]]; then st_port="$(ui_badge warn "${sshp}（ufw ${fw_s}，依赖外部防火墙）")"
    elif fw_has_rule "${sshp}/tcp"; then st_port="$(ui_badge ok "${sshp}（ufw 已放行）")"
    else st_port="$(ui_badge err "${sshp}（ufw 未放行）")"; fi

    [[ "${e_root}" == "未知" ]] && st_root="$(ui_badge none "未知")" || st_root="$(ui_badge_eq "${e_root}" "no" "no" warn "${e_root}")"
    [[ "${e_pwd}" == "未知" ]]  && st_pwd="$(ui_badge none "未知")"  || st_pwd="$(ui_badge_eq "${e_pwd}" "no" "no" warn "${e_pwd}")"
    [[ "${e_kbd}" == "未知" ]]  && st_kbd="$(ui_badge none "未知")"  || st_kbd="$(ui_badge_eq "${e_kbd}" "no" "no" warn "${e_kbd}")"
    [[ -f "${HARD}" ]] && st_hard="$(ui_badge ok "已写入")" || st_hard="$(ui_badge none "未写入")"

    scr_clear
    ui_box_top "UFW 与 SSH · ${C_G}${ADMIN_USER:-未指定}${C_0}"
    ui_box_sec "防火墙状态"
    ui_box_kv "防火墙"   "$(ui_badge_fw "${fw_s}")"
    ui_box_kv "默认策略" "入站 $(fw_default_in) / 出站 $(fw_default_out)"
    ui_box_kv "规则数"   "$(fw_rule_count)"
    ui_box_kv "SSH 端口" "${st_port}"
    ui_box_sec "SSH 加固策略"
    ui_box_kv "root 登录"    "${st_root}"
    ui_box_kv "密码登录"     "${st_pwd}"
    ui_box_kv "键盘交互"     "${st_kbd}"
    ui_box_kv "AllowUsers"   "${e_users}"
    ui_box_kv "MaxAuthTries" "${e_tries}"
    ui_box_kv "加固文件"     "${st_hard}"
    ui_box_sec "操作"
    ui_box_item 1 "查看 UFW 状态与规则"
    ui_box_item 2 "添加防火墙规则（放行 / 限速 / 拒绝，支持备注）"
    ui_box_item 3 "删除规则（按编号）"
    ui_box_item 4 "启用 / 禁用防火墙"
    ui_box_item 5 "修改默认策略（入站 / 出站）"
    ui_box_item 6 "应用 SSH 加固（沿用当前生效端口，双闸门）"
    ui_box_item 7 "修改 SSH 端口并加固（双闸门）"
    ui_box_item 8 "查看 sshd 生效值与加固文件"
    ui_box_item 9 "从备份恢复 01-hardening.conf"
    ui_box_quit
    ui_box_end
    ask_menu "选择操作" 9
    case "${UI_REPLY}" in
      0) return 0 ;;
      1) act fw_do_status ;;
      2) act fw_do_allow ;;
      3) act fw_do_delete ;;
      4) act fw_do_toggle ;;
      5) act fw_do_default ;;
      6)
        sshp="$(sshd_port)"
        [[ -n "${sshp}" ]] && { act ssh_harden "${sshp}" || true; } || warn "读不到 sshd 当前端口，无法加固"
        ;;
      7) act fw_do_change_port ;;
      8) act fw_do_show_sshd ;;
      9) act fw_do_restore ;;
    esac
    page_wait "按回车返回 UFW 与 SSH 菜单…"
  done
}

