# ============ 标准初始化（主菜单 0） ============
step_banner() { ui_step_bar "$1" 9 "$2"; }

flow_abort() {   # 中止剩余步骤（不跳过闸门、不做后续写入）
  warn "标准初始化已中止：$*"
  warn "已完成的步骤保留在系统里；重新进入主菜单 0 会按当前系统状态续接。"
  return 1
}

standard_init_preview() {   # 纯只读：零写盘、零外网，展示第 1-9 步当前状态与「达标 / 待变更 / 可选」徽章
  local eff os_p sshp miss ua_s j_lim b2_st tz h_name ntp_s h_ok=0 b3_st
  local adm_disp keys b4_st fw_s pwd_a root_a kbd_k kbd_a b5_st
  local j_port b6_st b7_st cc b8_st b9_st
  eff="$(ssh_eff)"
  auto_detect_admin "${eff}"
  os_p="$(sys_os_pretty)"
  sshp="$(sshd_port "${eff}")"
  # shellcheck disable=SC2086
  miss="$(missing_pkgs ${BASE})"
  ua_s="未启用"
  ua_enabled && ua_s="已启用"
  j_lim="$(journald_limit_val)"
  if [[ -z "${miss}" ]] && ua_enabled && [[ -n "${j_lim}" ]]; then
    b2_st="$(ui_badge ok "达标")"
  elif [[ -z "${miss}" ]] && ua_enabled; then
    b2_st="$(ui_badge ok "达标")（journald 未限制，可选）"
  else
    b2_st="$(ui_badge warn "待变更")（${miss:+缺必要包 }自动更新:${ua_s}${j_lim:+ journald:${j_lim}}）"
  fi

  tz="$(cur_tz)"
  h_name="$(sys_hostname)"
  if [[ -n "${h_name}" && "${h_name}" != "不可用" ]] && hosts_has_hostname "${h_name}"; then h_ok=1; fi
  if ntp_active && ntp_synced; then
    ntp_s="active/已同步"
  elif ntp_active; then
    ntp_s="active/未同步"
  else
    ntp_s="未 active"
  fi
  if [[ "${tz}" != "未知" && -n "${tz}" ]] && ntp_active && (( h_ok )); then
    b3_st="$(ui_badge ok "达标")（${tz}，NTP ${ntp_s}，${h_name}）"
  else
    b3_st="$(ui_badge warn "待变更")（${tz:-未知}，NTP ${ntp_s}，hosts:$( (( h_ok )) && printf '已映射' || printf '未映射' )）"
  fi

  if [[ -n "${ADMIN_USER}" ]] && user_exists "${ADMIN_USER}"; then
    adm_disp="${ADMIN_USER}"
    keys="$(user_ak_count "${ADMIN_USER}")"
    if (( keys > 0 )); then b4_st="$(ui_badge ok "达标")（${adm_disp}，公钥 ${keys} 把）"
    else b4_st="$(ui_badge warn "待变更")（${adm_disp}，公钥 0 把）"; fi
  else
    b4_st="$(ui_badge warn "待变更")（未确定管理员/待配置公钥）"
  fi

  fw_refresh
  fw_s="$(fw_state)"
  pwd_a="$(eff_val "${eff}" passwordauthentication)"
  root_a="$(eff_val "${eff}" permitrootlogin)"
  kbd_k="$(sshd_kbd_key "${eff}")"
  kbd_a="$(eff_val "${eff}" "${kbd_k}")"
  if [[ "${fw_s}" == "active" && -n "${sshp}" && "${pwd_a}" == "no" && "${root_a}" == "no" && "${kbd_a}" == "no" ]] && fw_has_rule "${sshp}/tcp"; then
    b5_st="$(ui_badge ok "达标")（UFW active，SSH ${sshp} 已加固）"
  else
    b5_st="$(ui_badge warn "待变更")（UFW ${fw_s}，SSH ${sshp:-未知} 密:${pwd_a} root:${root_a}）"
  fi

  if f2b_installed && systemctl is-active --quiet fail2ban 2>/dev/null && fail2ban-client status sshd >/dev/null 2>&1; then
    j_port="$(jail_val port)"
    j_port="${j_port//[[:space:]]/}"
    if [[ -n "${sshp}" && "${j_port:-22}" == "${sshp}" ]]; then
      b6_st="$(ui_badge ok "达标")（运行中，端口 ${sshp} 一致）"
    else
      b6_st="$(ui_badge warn "待变更")（运行中，jail:${j_port:-默认22} vs sshd:${sshp:-未知}）"
    fi
  else
    b6_st="$(ui_badge warn "待变更")（未安装或 sshd jail 未运行）"
  fi

  if swap_active; then
    b7_st="$(ui_badge ok "达标")（$(swap_summary)）"
  else
    b7_st="$(ui_badge none "可选")（当前未启用）"
  fi

  cc="$(bbr_cc)"
  if [[ "${cc}" == "bbr" ]]; then
    b8_st="$(ui_badge ok "达标")（bbr）"
  elif bbr_kernel_supported; then
    b8_st="$(ui_badge none "可选")（当前 ${cc:-未知}，内核支持）"
  else
    b8_st="$(ui_badge none "可选")（当前 ${cc:-未知}，内核不支持）"
  fi

  b9_st="$(ui_badge none "可选")（自动更新:${ua_s}，Docker:$(docker_state)，终检）"

  ui_box_top "标准初始化前置预览（只读，零写入）"
  ui_box_kv "1 环境确认" "$(ui_badge none "待确认")（${os_p}，SSH ${sshp:-未知}）" 14
  ui_box_kv "2 更新与工具" "${b2_st}" 14
  ui_box_kv "3 时区/NTP"   "${b3_st}" 14
  ui_box_kv "4 用户与密钥" "${b4_st}" 14
  ui_box_kv "5 UFW 与 SSH" "${b5_st}" 14
  ui_box_kv "6 fail2ban"   "${b6_st}" 14
  ui_box_kv "7 Swap"       "${b7_st}" 14
  ui_box_kv "8 原生 BBR"   "${b8_st}" 14
  ui_box_kv "9 复核与终检" "${b9_st}" 14
  ui_box_end
}

do_standard_init() {
  local cur target tz change_sources=0 size_mb cur_host sudo_st cur_eff cur_au created_user=0
  local ak_file="" ak_line="" ak_idx=0
  scr_clear
  ui_box_top "标准初始化" "按步骤引导：系统更新 → 时区/NTP → 用户/密钥 → UFW/SSH → fail2ban → Swap → BBR → 终检"
  ui_box_line "${C_D}每一步只修改未达标项；任何安全检查失败都会中止剩余步骤。${C_0}"
  ui_box_end
  standard_init_preview
  ask_yesno "标准初始化开始前是否换源（将在 Snapshot 确认后展示命令并询问执行）？" n && change_sources=1

  # ---- 步骤 1：环境概览 + Snapshot 闸门 ----
  step_banner 1 "环境概览与云平台确认"
  printf '  发行版： %s\n' "$(grep PRETTY_NAME /etc/os-release 2>/dev/null | cut -d'"' -f2)" || true
  printf '  CPU：    %s 核\n' "$(nproc 2>/dev/null || printf '未知')"
  printf '  内存：   %s\n' "$(LC_ALL=C free -h 2>/dev/null | awk '/^Mem:/{print $2}')" || true
  printf '  磁盘：   %s\n' "$(df -h / 2>/dev/null | awk 'NR==2{print $2"（已用 "$5"）"}')" || true
  cur="$(sshd_port)"
  printf '  SSH 端口： %s\n\n' "${cur:-$(ui_no '未知（sshd -T 失败）')}"
  printf '  %s在开始前请确认：%s\n' "${C_Y}" "${C_0}"
  printf '    [1] 已在云平台创建初始 Snapshot（锁死后唯一退路）\n'
  printf '    [2] 已知晓云平台安全组当前放行的 SSH 端口\n'
  printf '    [3] 本地已准备好 SSH 密钥\n'
  ask_yesno "以上三项都已确认，开始系统修改？" n || return 1
  if (( change_sources )); then
    ui_box_top "可选准备步骤 · 系统换源"
    ui_box_end
    mirror_instructions
    if ask_yesno "已阅读以上免责声明并自愿承担风险，是否立即执行换源命令？" n; then
      mirror_execute_linuxmirrors || { flow_abort "换源脚本未成功完成，未继续系统更新"; return 1; }
    else
      scr_pause "未自动执行；如你在另一终端手动换源，完成后按回车（Ctrl-C 中止）…"
      ask_yesno "换源已完成（且第三方脚本未升级软件包），继续系统更新？" n \
        || { flow_abort "未确认换源完成，未继续系统更新"; return 1; }
    fi
  fi
  ui_step_done 1 9 "环境概览与云平台确认"

  # ---- 步骤 2：系统更新与基础工具 ----
  step_banner 2 "系统更新与基础工具"
  apt_update_index     || { flow_abort "apt 索引刷新失败，未继续后续步骤"; return 1; }
  apt_full_upgrade     || { flow_abort "系统升级失败，未继续后续步骤"; return 1; }
  install_missing_base || { flow_abort "必要包安装失败，未继续后续步骤"; return 1; }
  base_do_extra --skip-if-default-installed || { flow_abort "可选工具安装失败，未继续后续步骤"; return 1; }
  ua_enable            || { flow_abort "自动安全更新启用失败，未继续后续步骤"; return 1; }
  base_do_journald_init || warn "journald 日志上限配置未完成（可稍后回主菜单 2 项 6 重试），继续后续步骤"
  maybe_reboot
  ui_step_done 2 9 "系统更新与基础工具"

  # ---- 步骤 3：时区与 NTP ----
  step_banner 3 "时区与 NTP"
  tz="$(cur_tz)"
  printf '  当前时区： %s\n' "${tz}"
  timezone_valid "${tz}" || { flow_abort "当前时区无效或无法读取；请回主菜单 3 设置有效时区后重跑"; return 1; }
  if ! ask_yesno "保持当前时区 ${tz}？" y; then
    timezone_do_set || { flow_abort "时区修改未成功，未继续"; return 1; }
    tz="$(cur_tz)"
    printf '  当前时区： %s\n' "${tz}"
    timezone_valid "${tz}" || { flow_abort "当前时区无效或无法读取；请回主菜单 3 设置有效时区后重跑"; return 1; }
  fi
  if ntp_active; then
    if ntp_synced; then
      printf '  NTP： %s\n' "$(ui_badge ok "active（时钟已同步）")"; log "有效时区与 NTP 已满足"
    else
      printf '  NTP： %s\n' "$(ui_badge warn "active（时钟尚未同步）")"; warn "NTP 服务已激活但时钟同步中（可稍后用 timedatectl status 复查）"
    fi
  else
    printf '  NTP： %s\n' "$(ui_badge warn "未激活")"
    if ask_yesno "检测到 NTP 未激活，是否直接调用内置流程启用 / 修复 NTP？" y; then
      ntp_do_repair || true
      if ntp_active; then
        log "有效时区与 NTP 已达标"
      else
        warn "NTP 仍未激活；请在另一终端排查（systemctl status chrony / systemd-timesyncd && timedatectl）后重试。"
        scr_pause "完成后按回车重新检测（Ctrl-C 中止）…"
        ntp_active || { flow_abort "NTP 仍未 active，未继续后续步骤"; return 1; }
        log "有效时区与 NTP 已达标"
      fi
    else
      warn "已跳过自动修复。可在另一个终端处理并检查 timedatectl，或稍后回主菜单 3（项 3）启用修复。"
      scr_pause "完成后按回车重新检测（Ctrl-C 中止）…"
      ntp_active || { flow_abort "NTP 仍未 active，未继续后续步骤"; return 1; }
      log "有效时区与 NTP 已达标"
    fi
  fi
  cur_host="$(sys_hostname)"
  if [[ -n "${cur_host}" && "${cur_host}" != "不可用" ]]; then
    if ! ask_yesno "保持当前主机名 ${cur_host}？" y; then
      hostname_do_set || true
      cur_host="$(sys_hostname)"
    fi
  fi
  if [[ -z "${cur_host}" || "${cur_host}" == "不可用" ]]; then
    warn "无法读取当前主机名，跳过 ${HOSTS_FILE} 映射检查"
  elif hosts_has_hostname "${cur_host}"; then
    log "主机名与 hosts 映射：${cur_host}（已满足）"
  elif ! v_hostname "${cur_host}" >/dev/null 2>&1; then
    warn "当前主机名 ${cur_host} 不符合 RFC 1123，请稍后在主菜单 3 重设主机名以同步 ${HOSTS_FILE}"
  else
    warn "当前主机名 ${cur_host} 未在 ${HOSTS_FILE} 中映射（后续 sudo 可能提示 unable to resolve host）"
    if ask_yesno "现在将 ${cur_host} 同步写入 ${HOSTS_FILE}（127.0.1.1）？" y; then
      hostname_sync_hosts "${cur_host}" || warn "同步 ${HOSTS_FILE} 失败（可稍后在菜单 3 手动处理）"
    else
      warn "已跳过 ${HOSTS_FILE} 同步（可稍后在菜单 3 修改主机名并同步 hosts）"
    fi
  fi
  ui_step_done 3 9 "时区与 NTP"

  # ---- 步骤 4：管理员账号、密码、sudo、公钥 ----
  step_banner 4 "管理员账号与密钥"
  resolve_admin_user --allow-new || { flow_abort "未指定管理员账号，未继续"; return 1; }
  if user_exists "${ADMIN_USER}"; then
    log "用户 ${ADMIN_USER} 已存在"
  else
    log "创建用户 ${ADMIN_USER}"
    add_nonroot_user "${ADMIN_USER}" || { flow_abort "创建用户 ${ADMIN_USER} 失败（见上方 adduser 输出），未继续"; return 1; }
    user_exists "${ADMIN_USER}"      || { flow_abort "adduser 返回成功但 ${ADMIN_USER} 仍不存在，未继续"; return 1; }
    created_user=1
  fi
  usermod -aG sudo "${ADMIN_USER}" || { flow_abort "把 ${ADMIN_USER} 加入 sudo 组失败，未继续"; return 1; }
  if (( created_user )); then
    user_do_initial_password "${ADMIN_USER}" || { flow_abort "用户 ${ADMIN_USER} 已创建，但随机密码设置失败；可回主菜单 4 项 2 重试后重跑"; return 1; }
  fi
  if [[ "$(pw_state "${ADMIN_USER}")" == "P" ]]; then
    (( created_user )) || log "登录密码已设置（已满足）"
  else
    warn "用户 ${ADMIN_USER} 尚无可用密码"
    if ask_yesno "现在设置登录密码？" y; then
      user_do_password || { flow_abort "登录密码未设置成功，未继续"; return 1; }
    else
      warn "跳过密码：仅密钥登录仍可用，但 sudo 需要密码或免密"
    fi
  fi
  sudo_st="$(sudo_state "${ADMIN_USER}")"
  if [[ "${sudo_st}" == "yes" ]]; then
    log "sudo 免密：已开启（已满足）"
  else
    log "sudo 免密当前有效状态：${sudo_st}"
    if ask_yesno "开启 sudo 免密（NOPASSWD）？" n; then
      user_do_sudo --enable || { flow_abort "sudo 免密配置未成功，未继续"; return 1; }
    fi
  fi
  if [[ "$(ak_count)" -eq 0 ]]; then
    warn "authorized_keys 中没有公钥——禁用密码后你将无法登录"
    ask_yesno "现在追加公钥？" y || { flow_abort "没有公钥，继续会锁死登录"; return 1; }
    user_do_key_add               || { flow_abort "写入公钥失败，未继续"; return 1; }
    (( $(ak_count) > 0 ))         || { flow_abort "仍未写入公钥，继续会锁死登录"; return 1; }
  else
    log "authorized_keys 已有 $(ak_count) 把公钥（已满足）"
    ak_file="$(ak_path)"
    if [[ -n "${ak_file}" && -f "${ak_file}" ]]; then
      ak_idx=0
      while IFS= read -r ak_line || [[ -n "${ak_line}" ]]; do
        ak_line="${ak_line%$'\r'}"
        [[ -n "${ak_line}" ]] || continue
        ak_idx=$((ak_idx + 1))
        printf '  [%d] %s\n' "${ak_idx}" "$(_ak_format_line "${ak_line}")"
      done < "${ak_file}"
    fi
  fi
  cur_eff="$(ssh_eff)"
  if ssh_root_only_allowusers; then
    flow_abort "sshd 有效 AllowUsers 仅允许 root；当前策略阻止 ${ADMIN_USER} 登录，未进行 SSH 加固" || true
    printf '  请先确保非 root 用户 %s 在现有 AllowUsers 规则中获准登录，保留当前 root 会话，验证该用户的密钥登录后再重跑。\n' "${ADMIN_USER}"
    return 1
  fi
  if [[ -n "${cur_eff}" ]] && ssh_allowusers_has_directive "${cur_eff}" && ! user_in_allowusers "${ADMIN_USER}" "${cur_eff}"; then
    cur_au="$(sshd_allowusers_raw "${cur_eff}")"
    flow_abort "sshd 有效 AllowUsers（${cur_au}）未包含 ${ADMIN_USER}；该用户无法通过第 4 步 SSH 密钥登录验证" || true
    printf '  请重跑并在第 4 步选择白名单内已有用户，或先在现有 AllowUsers 中放行 %s 并验证登录后再继续。\n' "${ADMIN_USER}"
    return 1
  fi
  cur="$(sshd_port)"
  [[ -n "${cur}" ]] || { flow_abort "无法读取当前 SSH 端口，未继续管理员登录验证"; return 1; }
  detect_connect_host
  while :; do
    ui_gate_top "验证管理员密钥登录与 sudo"
    ui_gate_line "风险后果：未验证即进入第 5 步禁密码/限 AllowUsers 可能导致锁死。"
    ui_gate_line "必做动作：保持当前 root 会话开启，在新终端执行："
    ui_gate_line "  ssh -o PreferredAuthentications=publickey -o PasswordAuthentication=no -p ${cur} ${ADMIN_USER}@${CONNECT_HOST_DISPLAY}"
    [[ -n "${CONNECT_HOST_NOTE}" ]] && ui_gate_line "${CONNECT_HOST_NOTE}"
    ui_gate_line "  登录成功后执行 sudo -v，退出码为 0 才通过（sudo 密码非 SSH 密码）。"
    ui_gate_end
    if ask_yesno "已用上述命令通过密钥登录，并以 sudo -v 验证 sudo？" n; then
      if (( $(ak_count) > 0 )); then
        break
      fi
      warn "当前 authorized_keys 中无公钥，无法通过密钥登录验证闸门；请先追加公钥"
      continue
    fi
    while :; do
      ui_box_top "密钥登录验证未通过 · 原地修复"
      ui_box_item 1 "追加公钥"
      ui_box_item 2 "删除公钥（按行）"
      ui_box_item 3 "查看 authorized_keys"
      ui_box_item 4 "重新测试并回到闸门确认"
      ui_box_quit "中止标准初始化"
      ui_box_end
      ask_menu "选择修复操作" 4 "中止标准初始化"
      case "${UI_REPLY}" in
        0)
          warn "若为 sudo 密码/免密或云安全组问题，可去主菜单 4 调整或排查后重跑标准初始化。"
          flow_abort "未确认密钥登录与 sudo 均可用，未继续 UFW/SSH 加固"
          return 1
          ;;
        1) user_do_key_add || true ;;
        2) user_do_key_del || true ;;
        3) user_do_show_keys || true ;;
        4)
          if (( $(ak_count) == 0 )); then
            warn "当前 authorized_keys 中无公钥，请先选 1 追加公钥后再回到闸门确认"
            continue
          fi
          break
          ;;
      esac
    done
  done
  ui_step_done 4 9 "管理员账号与密钥"

  # ---- 步骤 5：UFW 先于 sshd ----
  step_banner 5 "UFW 与 SSH 加固"
  cur="$(sshd_port)"
  [[ -n "${cur}" ]] || { flow_abort "读不到 sshd 当前端口（sshd -T 失败）"; return 1; }
  if [[ "${cur}" == "22" || "${cur}" == "2222" ]]; then
    log "sshd 当前端口 ${cur}（常用端口），建议改用自定义端口"
    target="$(ask_input_def "目标 SSH 端口 1024-65535，避开 22/2222" v_ssh_port "$(rand_port)")" \
      || { flow_abort "输入中断，未取得目标 SSH 端口"; return 1; }
  else
    target="${cur}"; log "sshd 已在自定义端口 ${cur}：沿用该端口"
  fi
  fw_prepare_for_ssh "${cur}" "${target}" || return 1
  ssh_harden "${target}" --key-verified || { flow_abort "SSH 加固未通过闸门，未继续 fail2ban"; return 1; }
  ui_step_done 5 9 "UFW 与 SSH 加固"

  # ---- 步骤 6：fail2ban ----
  step_banner 6 "fail2ban"
  if f2b_installed && fail2ban-client status sshd >/dev/null 2>&1 && [[ "$(jail_val port)" == "$(sshd_port)" ]]; then
    log "fail2ban sshd jail 已就绪且端口一致（已满足）"
  else
    f2b_apply --quick || { flow_abort "fail2ban 未就绪或 jail 端口不一致，未继续后续步骤"; return 1; }
  fi
  ui_step_done 6 9 "fail2ban"

  # ---- 步骤 7：Swap ----
  step_banner 7 "Swap"
  if swap_active; then
    log "swap 已启用（$(swap_summary)），跳过创建"
  else
    size_mb="$(swap_recommend_mb)"
    printf '  当前内存： %s；swap 未启用\n  将创建：   /swapfile %sM，写入 fstab 持久化，并设 vm.swappiness=10\n' \
      "$(LC_ALL=C free -h 2>/dev/null | awk '/^Mem:/{print $2}' || true)" "${size_mb}"
    if ask_yesno "按以上默认自动创建 swap？" y; then
      if ! run_swap_auto "${size_mb}"; then
        swap_active && warn "swap 已启用，但自动流程未全部完成（见上方说明）；可回菜单 7 复查 swappiness" \
          || warn "Swap 未创建成功（见上方说明），继续后续步骤；可用菜单 7 手动处理"
      fi
    else
      log "跳过 Swap（内存充裕时可接受）"
    fi
  fi
  ui_step_done 7 9 "Swap"

  # ---- 步骤 8：原生 BBR ----
  step_banner 8 "原生 BBR"
  printf '  当前拥塞控制： %s（qdisc %s）\n' "$(bbr_cc)" "$(bbr_qdisc)"
  if [[ "$(bbr_cc)" == "bbr" ]]; then
    log "BBR 已启用（已满足）"
  elif bbr_kernel_supported --load; then
    if ask_yesno "是否启用原生 Linux 内核 BBR（仅写入标准两行配置）？" n; then
      bbr_do_enable_core || warn "原生 BBR 启用未完成（可稍后回主菜单 8 重试），继续后续步骤"
    else
      log "跳过原生 BBR（可随时回主菜单 8 开启）"
    fi
  else
    warn "当前内核不支持 BBR（可能为旧内核或受限容器宿主机），跳过并继续"
  fi
  ui_step_done 8 9 "原生 BBR"

  # ---- 步骤 9：自动更新复核 + Docker 询问 + 终检 ----
  step_banner 9 "自动更新复核、Docker 与终检"
  ua_enabled && log "自动安全更新：已启用（已满足）" || warn "自动安全更新未启用：可回主菜单 2 启用"
  if command -v docker >/dev/null 2>&1; then
    log "Docker：已安装（$(docker_state)），跳过安装询问"
  else
    printf '  %sDocker（可选）：%s支持 Docker 官方 APT 仓库（海外推荐）或 LinuxMirrors 脚本（国内推荐，默认附加 --close-firewall false）；docker 组权限等价 root；容器 -p 端口映射默认绕过 UFW 暴露公网，仅本机访问务必绑 127.0.0.1（如 -p 127.0.0.1:8080:80）。\n' "${C_D}" "${C_0}"
    if ask_yesno "是否现在安装 / 配置 Docker（默认跳过，也可稍后在主菜单 2 → 项 7 操作）？" n; then
      base_do_docker || warn "Docker 安装/配置未完成或 UFW 复查异常（见上方提示），继续终检"
    else
      log "跳过 Docker 安装（可随时回主菜单 2 → 项 7 受控安装）"
    fi
  fi
  if run_verify; then
    ui_step_done 9 9 "终检无红灯"
    log "标准初始化完成"
  else
    warn "终检存在红灯：按报告逐项修复后可在主菜单 9 重跑终检"
  fi
  printf '\n  %s最后一步：到云平台核对安全组，并创建最终 Snapshot。%s\n' "${C_Y}" "${C_0}"
}

