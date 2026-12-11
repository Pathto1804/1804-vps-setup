# ============ 模块 9：终检与报告 ============
V_RED=0
V_YEL=0
V_OK=0
declare -a V_LINES=()
chk_ok()    { V_OK=$((V_OK+1));  V_LINES+=("✓ $*"); printf '  %s✓%s %s\n' "${C_G}" "${C_0}" "$*"; }
chk_bad()   { V_RED=$((V_RED+1)); V_LINES+=("✗ $*"); printf '  %s✗%s %s\n' "${C_R}" "${C_0}" "$*"; }
chk_warn()  { V_YEL=$((V_YEL+1)); V_LINES+=("! $*"); printf '  %s!%s %s\n' "${C_Y}" "${C_0}" "$*"; }

run_verify() {
  # 只读：全部结论来自当前系统状态，不从任何缓存推断历史端口/历史选择
  local eff actual pwd_auth root_login allow_users jail_raw j_port cc disk_usage
  V_RED=0; V_YEL=0; V_OK=0; V_LINES=()

  log "1804 VPS Setup 终检"
  printf '\n'

  # ---- sshd 实际生效值 ----
  eff="$(ssh_eff)"
  actual="$(sshd_port "${eff}")"
  if ! command -v sshd >/dev/null 2>&1; then
    chk_bad "未找到 sshd，无法校验端口/认证策略"
  elif [[ -z "${actual}" ]]; then
    chk_bad "sshd 实际端口无法读取（sshd -T 失败）"
  else
    pwd_auth="$(eff_val "${eff}" passwordauthentication)"
    root_login="$(eff_val "${eff}" permitrootlogin)"
    chk_ok "sshd 实际端口 = ${actual}"
    if [[ "${pwd_auth}" == "no" ]]; then chk_ok "passwordauthentication = no"; else chk_bad "passwordauthentication = ${pwd_auth:-未知}（须为 no）"; fi
    if [[ "${root_login}" == "no" ]]; then chk_ok "permitrootlogin = no"; else chk_bad "permitrootlogin = ${root_login:-未知}（须为 no）"; fi
  fi

  # ---- ufw ----
  fw_refresh
  if ! command -v ufw >/dev/null 2>&1; then
    chk_bad "ufw 未安装"
  elif [[ "$(fw_state)" != "active" ]]; then
    chk_bad "ufw 未启用"
  else
    chk_ok "ufw 已启用（规则 $(fw_rule_count) 条）"
    if [[ -n "${actual}" ]] && fw_has_rule "${actual}/tcp"; then
      chk_ok "ufw 已放行当前 SSH 端口 ${actual}/tcp"
    else
      chk_bad "ufw 未放行当前 SSH 端口 ${actual:-?}/tcp"
    fi
    # 不再从缓存推断历史旧端口：规则全量在报告里，由人工核对
    chk_warn "历史端口无法自动判定：请人工核对下方规则中不再需要的历史 SSH 端口已移除（本程序不保存旧端口）"
  fi

  # ---- fail2ban ----
  if ! command -v fail2ban-client >/dev/null 2>&1; then
    chk_bad "fail2ban 未安装"
  elif systemctl is-active --quiet fail2ban && fail2ban-client status sshd >/dev/null 2>&1; then
    chk_ok "fail2ban sshd jail 运行中"
    # jail 端口：未写 port 时 fail2ban 用默认端口 22
    jail_raw="$(jail_val port)"
    jail_raw="${jail_raw//[[:space:]]/}"
    if [[ ! -f "${JAIL}" || -z "${actual}" ]]; then
      chk_warn "无法确认 jail 端口与 sshd 一致（缺 jail.local 或读不到 sshd 端口），请人工核对 ${JAIL}"
    elif [[ "${jail_raw:-22}" == "${actual}" ]]; then
      chk_ok "jail.local 端口与 sshd 一致（${actual}）"
    elif [[ -z "${jail_raw}" ]]; then
      chk_bad "jail.local 未写 port：fail2ban 盯默认端口 22，而 sshd 在 ${actual}——该端口的爆破拦不住"
    elif [[ "${jail_raw}" =~ ^[0-9]+$ ]]; then
      chk_bad "jail.local 端口 ${jail_raw} != sshd 实际端口 ${actual}：fail2ban 封的是 ${jail_raw} 的流量"
    else
      chk_warn "jail.local 的 port 写法（${jail_raw}）非纯数字，无法判定是否覆盖 ${actual}"
    fi
  else
    chk_bad "fail2ban 未运行或 sshd jail 未启用"
  fi

  # ---- 自动安全更新 ----
  if ua_enabled; then chk_ok "unattended-upgrades 已启用"; else chk_bad "unattended-upgrades 未正确配置（检查 ${UA_FILE}）"; fi
  if command -v needrestart >/dev/null 2>&1; then
    chk_ok "needrestart 已安装（升级后会提示重启受影响服务）"
  else
    chk_bad "needrestart 未安装（自动更新后服务不重启，libc/openssl 补丁不生效）"
  fi

  # ---- 黄灯项 ----
  if swap_active; then chk_ok "swap 已启用"; else chk_warn "swap 未启用（如内存充裕可接受）"; fi
  cc="$(bbr_cc)"
  if [[ "${cc}" == "bbr" ]]; then chk_ok "BBR 已启用"; else chk_warn "BBR 未启用（当前 ${cc:-未知}）"; fi
  if ntp_active; then chk_ok "NTP 时间同步正常"; else chk_warn "NTP 未激活"; fi
  disk_usage="$(df -P / | awk 'NR==2{gsub(/%/,""); print $5}')"
  if [[ "${disk_usage:-100}" -lt 90 ]]; then chk_ok "根分区使用率 ${disk_usage}%"; else chk_warn "根分区使用率 ${disk_usage:-?}%（≥90%）"; fi
  if [[ -f /var/run/reboot-required ]]; then chk_warn "存在 reboot-required，建议重启"; else chk_ok "无需重启"; fi

  # ---- 报告：只由实时检查结果生成 ----
  local hostn date_str os_name
  hostn="$(hostname)"
  date_str="$(date '+%Y-%m-%d %H:%M:%S')"
  os_name="$(grep PRETTY_NAME /etc/os-release 2>/dev/null | cut -d'"' -f2)" || true
  {
    printf '# 1804 VPS Setup 终检报告\n\n'
    printf -- '- 脚本版本： v%s\n' "${APP_VERSION}"
    printf -- '- 主机： %s\n' "${hostn}"
    printf -- '- 时间： %s\n' "${date_str}"
    printf -- '- 发行版： %s\n' "${os_name:-未知}"
    echo ""
    printf '## 当前系统状态（实时读取，非缓存）\n\n'
    printf -- '- SSH 端口（sshd -T）： %s\n' "${actual:-未知}"
    allow_users="$(sshd_allowusers_raw "${eff}")"
    printf -- '- AllowUsers（sshd -T）： %s\n' "${allow_users:-未限制}"
    printf -- '- 管理员用户（本次进程）： %s\n' "${ADMIN_USER:-未确定}"
    printf -- '- ufw： %s（入站默认 %s / 出站默认 %s，规则 %s 条）\n' "$(fw_state)" "$(fw_default_in)" "$(fw_default_out)" "$(fw_rule_count)"
    printf -- '- fail2ban： %s；jail port = %s\n' "$(systemctl is-active fail2ban 2>/dev/null || true)" "${jail_raw:-未写入}"
    printf -- '- swap： %s；swappiness = %s\n' "$(swap_summary)" "$(swappiness_now)"
    printf -- '- BBR： %s；qdisc = %s\n' "$(bbr_cc)" "$(bbr_qdisc)"
    printf -- '- 自动安全更新： %s\n' "$(ua_state)"
    echo ""
    printf '## ufw 规则（人工核对：不再需要的历史 SSH 端口应已移除）\n\n'
    if [[ "$(fw_state)" == "active" ]]; then
      printf '```\n%s\n```\n' "${FW_RAW}"
    else
      printf '```\n%s\n```\n' "${FW_ADDED}"
    fi
    echo ""
    printf '## 检查结果（通过 %s / 红灯 %s / 提示 %s）\n\n' "${V_OK}" "${V_RED}" "${V_YEL}"
    if (( ${#V_LINES[@]} > 0 )); then
      printf '%s\n' "${V_LINES[@]}"
    fi
  } > "${REPORT}" || true

  printf '\n'
  if [[ -s "${REPORT}" ]]; then
    log "报告已写入 ${REPORT}"
  else
    warn "报告写入失败（${REPORT}）：检查 /root 是否可写；检查结果仍在上方屏幕输出中"
  fi
  if [[ "${V_RED}" -gt 0 ]]; then
    warn "存在 ${V_RED} 项红灯：安全基线未达成"
    return 1
  fi
  log "无红灯。核对报告后在云平台创建最终 Snapshot。"
  return 0
}

_print_indented_block() {
  local line
  [[ -n "$1" ]] || return 0
  while IFS= read -r line; do
    [[ -n "${line}" ]] && printf '  %s\n' "${line}"
  done <<< "$1"
}

run_sysinfo() {
  printf '%s── 本机硬件、流量与监听端口概览（只读） ──%s\n' "${C_B}" "${C_0}"
  printf '\n%s[系统与硬件]%s\n' "${C_D}" "${C_0}"
  ui_kv "主机名" "$(sys_hostname)"
  ui_kv "发行版" "$(sys_os_pretty)"
  ui_kv "内核" "$(sys_kernel)"
  ui_kv "架构" "$(sys_arch)"
  ui_kv "CPU 型号" "$(sys_cpu_model)"
  ui_kv "CPU 核数" "$(sys_cpu_cores)"
  ui_kv "系统负载" "$(sys_loadavg)"
  ui_kv "运行时长" "$(sys_uptime)"

  printf '\n%s[资源占用]%s\n' "${C_D}" "${C_0}"
  ui_kv "物理内存" "$(sys_mem_summary)"
  ui_kv "Swap" "$(sys_swap_mem_summary)"
  printf '  挂载点使用率：\n'
  _print_indented_block "$(sys_disk_usage)"

  printf '\n%s[网络与监听端口]%s\n' "${C_D}" "${C_0}"
  printf '  网卡地址（ip -br addr）：\n'
  _print_indented_block "$(sys_net_addrs)"
  printf '  网卡累计流量（/proc/net/dev）：\n'
  _print_indented_block "$(sys_net_traffic)"
  printf '  当前监听端口（ss -tulnp）：\n'
  _print_indented_block "$(sys_listen_ports)"
  return 0
}

run_service_audit() {
  printf '%s── 服务异常与登录审计排障（只读） ──%s\n' "${C_B}" "${C_0}"

  printf '\n%s[失败的 systemd 单元（systemctl --failed）]%s\n' "${C_D}" "${C_0}"
  _print_indented_block "$(diag_failed_units)"

  printf '\n%s[关键服务状态]%s\n' "${C_D}" "${C_0}"
  _print_indented_block "$(diag_key_services)"

  printf '\n%s[近期登录记录（last -n 10）]%s\n' "${C_D}" "${C_0}"
  _print_indented_block "$(diag_last_logins)"

  printf '\n%s[近期失败登录（lastb -n 10）]%s\n' "${C_D}" "${C_0}"
  _print_indented_block "$(diag_lastb_failures)"

  printf '\n%s[近期 SSH 认证失败日志（journalctl）]%s\n' "${C_D}" "${C_0}"
  _print_indented_block "$(diag_ssh_auth_journal)"

  printf '\n  %s提示：如需查看指定服务完整近期日志，可返回选「5) 按服务名查看近期日志」。%s\n' "${C_D}" "${C_0}"
  return 0
}

run_unit_journal() {
  local unit out="" rc=0
  printf '%s── 按服务名查看近期日志（journalctl，只读） ──%s\n' "${C_B}" "${C_0}"
  if ! command -v journalctl >/dev/null 2>&1 || ! systemd_present; then
    warn "未检测到运行中的 systemd 或 journalctl，无法查看服务日志"
    return 0
  fi
  printf '  常见服务：ssh、ufw、fail2ban、unattended-upgrades、cron\n'
  unit="$(ask_input_opt "输入服务单元名（如 ssh、fail2ban、nginx）" v_unit_name "取消")" \
    || { die_action "输入中断"; return 1; }
  if [[ -z "${unit}" ]]; then
    log "已取消查看日志"
    return 0
  fi
  printf '\n%s[journalctl -u %s -n 50 --no-pager]%s\n' "${C_D}" "${unit}" "${C_0}"
  out="$(LC_ALL=C journalctl -u "${unit}" -n 50 --no-pager 2>&1)" || rc=$?
  out="${out//$'\r'/}"
  if (( rc != 0 )); then
    warn "journalctl 查询 ${unit} 返回异常（exit ${rc}）"
    [[ -n "${out}" ]] && _print_indented_block "${out}"
    return 0
  fi
  if [[ -z "${out}" ]]; then
    printf '  无日志记录（%s）\n' "${unit}"
  else
    _print_indented_block "${out}"
  fi
  return 0
}

run_disk_scan() {
  local target rc=0
  printf '%s── 磁盘大目录定位（ncdu / du，只读） ──%s\n' "${C_B}" "${C_0}"
  printf '  常用目录：/、/var、/home、/root、/usr\n'
  target="$(ask_input_def "扫描目录路径" v_scan_path "/")" \
    || { die_action "输入中断"; return 1; }
  if command -v ncdu >/dev/null 2>&1; then
    log "调用 ncdu 只读扫描 ${target}（按 q 退出 ncdu）"
    ncdu -r -x "${target}" || rc=$?
    if (( rc == 0 )); then
      return 0
    fi
    warn "ncdu 退出异常（exit ${rc}），降级使用 du 列出大目录 Top 20"
  else
    log "未安装 ncdu，降级使用 du 列出 ${target} 大目录 Top 20（同文件系统）"
  fi
  printf '\n%s[du -x -h -d 1 %s（Top 20）]%s\n' "${C_D}" "${target}" "${C_0}"
  _print_indented_block "$(diag_du_top "${target}")"
  return 0
}

run_cron_audit() {
  auto_detect_admin
  printf '%s── 定时任务总览（timers / cron，只读） ──%s\n' "${C_B}" "${C_0}"

  printf '\n%s[systemd timers（systemctl list-timers --all）]%s\n' "${C_D}" "${C_0}"
  _print_indented_block "$(diag_timers)"

  printf '\n%s[root crontab（crontab -u root -l）]%s\n' "${C_D}" "${C_0}"
  _print_indented_block "$(diag_user_crontab root)"

  printf '\n%s[当前管理员 crontab]%s\n' "${C_D}" "${C_0}"
  if [[ -n "${ADMIN_USER}" && "${ADMIN_USER}" != "root" ]] && user_exists "${ADMIN_USER}"; then
    printf '  管理员：%s\n' "${ADMIN_USER}"
    _print_indented_block "$(diag_user_crontab "${ADMIN_USER}")"
  else
    printf '  未确定当前管理员（仅检查 root；可在主菜单 4 指定管理员后再查看）\n'
  fi

  printf '\n%s[%s 概览]%s\n' "${C_D}" "${CRON_D_DIR}" "${C_0}"
  _print_indented_block "$(diag_cron_d)"
  return 0
}

run_proc_oom() {
  printf '%s── 进程资源 Top 与 OOM Killer 排查（只读） ──%s\n' "${C_B}" "${C_0}"

  printf '\n%s[内存占用 Top 10 进程（ps --sort=-%%mem）]%s\n' "${C_D}" "${C_0}"
  _print_indented_block "$(diag_top_mem)"

  printf '\n%s[CPU 占用 Top 10 进程（ps --sort=-%%cpu）]%s\n' "${C_D}" "${C_0}"
  _print_indented_block "$(diag_top_cpu)"

  printf '\n%s[内核 OOM Killer 记录（journalctl -k / dmesg）]%s\n' "${C_D}" "${C_0}"
  _print_indented_block "$(diag_oom_events)"

  printf '\n  %s提示：若服务无故退出且存在 OOM 记录，可回主菜单 7 检查或扩容 Swap。%s\n' "${C_D}" "${C_0}"
  return 0
}

bk_restore_hint() {
  local bak_file="$1" live_file="$2" base
  base="$(basename "${bak_file}")"
  printf '\n'
  if [[ "${base}" == "authorized_keys" ]]; then
    printf '  %s提示：%sauthorized_keys 属用户级文件，无法仅凭文件名确定所属账号（如 /home/<用户>/.ssh/authorized_keys 或 /root/.ssh/authorized_keys）。\n' "${C_Y}" "${C_0}"
    printf '  人工恢复参考：cp -a %q /home/<用户>/.ssh/authorized_keys && chmod 600 /home/<用户>/.ssh/authorized_keys\n' "${bak_file}"
    return 0
  fi
  if [[ -z "${live_file}" ]]; then
    printf '  %s提示：%s未匹配到固定系统路径（若为 sudoers 片段请恢复至 %s/<用户> 并执行 chmod 0440 && visudo -c）。\n' "${C_Y}" "${C_0}" "${SUDOERS_D_DIR}"
    printf '  人工恢复参考：cp -a %q <目标路径>\n' "${bak_file}"
    return 0
  fi
  printf '  %s人工恢复命令（本中心只读，不自动写盘）：%s\n' "${C_D}" "${C_0}"
  printf '    cp -a %q %q\n' "${bak_file}" "${live_file}"
  case "${base}" in
    01-hardening.conf)
      printf '  后续校验：sshd -t && systemctl reload ssh（或使用主菜单 5 -> 9 恢复）\n'
      ;;
    jail.local)
      printf '  后续校验：fail2ban-client -t && systemctl restart fail2ban\n'
      ;;
    fstab|fstab.[0-9]*)
      printf '  后续校验：findmnt --verify\n'
      ;;
    99-swappiness.conf)
      printf '  后续应用：sysctl -p %q\n' "${live_file}"
      ;;
    99-limit.conf)
      printf '  后续应用：systemctl restart systemd-journald\n'
      ;;
    *)
      if [[ "${live_file}" == "${SUDOERS_D_DIR}/"* ]]; then
        printf '  后续校验：chmod 0440 %q && visudo -c\n' "${live_file}"
      fi
      ;;
  esac
}

bk_inspect_file() {
  local bak_file="$1" mode="${2:-diff}"
  local live_file bak_link live_link diff_out="" diff_rc=0
  [[ -e "${bak_file}" || -L "${bak_file}" ]] || { warn "备份文件不存在：${bak_file}"; return 1; }
  live_file="$(bk_target_path "${bak_file}")"

  printf '\n  备份文件：%s\n' "${bak_file}"
  printf '  目标路径：%s\n' "${live_file:-未知（需人工确认所属路径）}"

  if [[ -L "${bak_file}" ]]; then
    bak_link="$(readlink "${bak_file}" 2>/dev/null || printf '未知')"
    printf '  备份内容（符号链接）：-> %s\n' "${bak_link}"
    if [[ -n "${live_file}" ]]; then
      if [[ -L "${live_file}" ]]; then
        live_link="$(readlink "${live_file}" 2>/dev/null || printf '未知')"
        printf '  当前系统（符号链接）：-> %s\n' "${live_link}"
        if [[ "${bak_link}" == "${live_link}" ]]; then
          printf '  对比结果：符号链接目标一致（无差异）\n'
        else
          printf '  对比结果：符号链接目标不同\n'
        fi
      elif [[ -e "${live_file}" ]]; then
        printf '  当前系统：存在常规文件或目录（非符号链接）\n'
      else
        printf '  当前系统文件不存在（%s）\n' "${live_file}"
      fi
    fi
    bk_restore_hint "${bak_file}" "${live_file}"
    return 0
  fi

  if [[ "${mode}" == "full" ]]; then
    printf '\n%s[备份文件完整内容]%s\n' "${C_D}" "${C_0}"
    cat "${bak_file}" 2>/dev/null || warn "读取备份文件失败：${bak_file}"
    bk_restore_hint "${bak_file}" "${live_file}"
    return 0
  fi

  if [[ -z "${live_file}" ]]; then
    printf '\n%s[无法自动定位系统目标路径，以下展示备份文件内容]%s\n' "${C_D}" "${C_0}"
    cat "${bak_file}" 2>/dev/null || warn "读取备份文件失败：${bak_file}"
  elif [[ ! -e "${live_file}" && ! -L "${live_file}" ]]; then
    printf '\n%s[当前系统对应文件不存在，以下展示备份文件内容]%s\n' "${C_D}" "${C_0}"
    cat "${bak_file}" 2>/dev/null || warn "读取备份文件失败：${bak_file}"
  elif ! command -v diff >/dev/null 2>&1; then
    warn "未安装 diff 命令，以下展示备份文件内容"
    cat "${bak_file}" 2>/dev/null || warn "读取备份文件失败：${bak_file}"
  else
    diff_out="$(LC_ALL=C diff -u "${bak_file}" "${live_file}" 2>&1)" || diff_rc=$?
    if (( diff_rc == 0 )); then
      printf '\n  对比结果：备份与当前系统文件完全一致（无差异）\n'
    elif (( diff_rc == 1 )); then
      printf '\n%s[unified diff: 备份 (-) vs 当前系统 (+)]%s\n' "${C_D}" "${C_0}"
      printf '%s\n' "${diff_out}"
    else
      warn "diff 对比返回异常（exit ${diff_rc}），以下展示输出与备份文件内容"
      [[ -n "${diff_out}" ]] && _print_indented_block "${diff_out}"
      cat "${bak_file}" 2>/dev/null || true
    fi
  fi
  bk_restore_hint "${bak_file}" "${live_file}"
  return 0
}

run_backup_browser() {
  local -a dirs=() files=()
  local d f fname fnames tgt dir_pick dir file_pick file mode_pick i
  printf '%s── 备份浏览与差异对比中心（只读） ──%s\n' "${C_B}" "${C_0}"
  mapfile -t dirs < <(bk_list_dirs)
  if (( ${#dirs[@]} == 0 )); then
    log "暂无有效备份快照（目录 ${BK_ROOT} 不存在或无 YYYYmmdd-HHMMSS 备份）"
    return 0
  fi

  while :; do
    printf '\n可用备份快照（新 -> 旧，目录：%s）：\n' "${BK_ROOT}"
    i=1
    for d in "${dirs[@]}"; do
      fnames=""
      while IFS= read -r fname; do
        [[ -n "${fname}" ]] || continue
        fnames+="${fnames:+, }$(basename "${fname}")"
      done < <(bk_list_files "${d}")
      printf '  %d) %s  [%s]\n' "${i}" "$(basename "${d}")" "${fnames:-空目录}"
      i=$((i + 1))
    done
    ask_menu "选择备份时间戳" "${#dirs[@]}" "返回"
    dir_pick="${UI_REPLY}"
    [[ "${dir_pick}" == "0" ]] && return 0
    dir="${dirs[$((dir_pick - 1))]}"

    while :; do
      mapfile -t files < <(bk_list_files "${dir}")
      if (( ${#files[@]} == 0 )); then
        warn "该备份目录为空：$(basename "${dir}")"
        break
      fi
      printf '\n备份目录 %s 中的文件：\n' "$(basename "${dir}")"
      i=1
      for f in "${files[@]}"; do
        tgt="$(bk_target_path "${f}")"
        printf '  %d) %s -> %s\n' "${i}" "$(basename "${f}")" "${tgt:-需人工确认目标路径}"
        i=$((i + 1))
      done
      ask_menu "选择文件" "${#files[@]}" "返回快照列表"
      file_pick="${UI_REPLY}"
      [[ "${file_pick}" == "0" ]] && break
      file="${files[$((file_pick - 1))]}"

      while :; do
        printf '\n已选文件：%s\n' "${file}"
        ui_item 1 "与当前系统配置对比（diff -u + 人工恢复命令）"
        ui_item 2 "查看备份文件完整内容（+ 人工恢复命令）"
        ui_quit "返回文件列表"
        ask_menu "选择操作" 2 "返回文件列表"
        mode_pick="${UI_REPLY}"
        case "${mode_pick}" in
          0) break ;;
          1) bk_inspect_file "${file}" "diff" ;;
          2) bk_inspect_file "${file}" "full" ;;
        esac
      done
    done
  done
}

verify_menu() {
  local r_state sshp fw_s st_ssh st_fw st_bk
  local -a bk_dirs=()
  while :; do
    fw_refresh
    fw_s="$(fw_state)"
    sshp="$(sshd_port)"
    mapfile -t bk_dirs < <(bk_list_dirs)
    if [[ -f "${REPORT}" ]]; then
      r_state="$(ui_badge ok "已存在（$(date -r "${REPORT}" '+%Y-%m-%d %H:%M:%S' 2>/dev/null || printf '时间未知')）")"
    else
      r_state="$(ui_badge none "尚未生成")"
    fi
    if [[ -n "${sshp}" ]]; then st_ssh="$(ui_badge ok "${sshp}")"
    else st_ssh="$(ui_badge err "未知")"; fi
    case "${fw_s}" in
      active) st_fw="$(ui_badge ok "active")" ;;
      未安装) st_fw="$(ui_badge none "未安装")" ;;
      *)      st_fw="$(ui_badge warn "${fw_s}")" ;;
    esac
    if (( ${#bk_dirs[@]} > 0 )); then st_bk="$(ui_badge ok "${#bk_dirs[@]} 份")"
    else st_bk="$(ui_badge none "0 份")"; fi

    scr_clear
    ui_box_top "终检与报告 / 排障"
    ui_box_sec "当前状态"
    ui_box_kv "报告路径" "${REPORT}"
    ui_box_kv "报告状态" "${r_state}"
    ui_box_kv "SSH 端口" "${st_ssh}"
    ui_box_kv "UFW"      "${st_fw}"
    ui_box_kv "备份快照" "${st_bk}"
    ui_box_sec "操作"
    ui_box_item 1 "运行终检并生成报告（只读检查）"
    ui_box_item 2 "查看当前报告"
    ui_box_item 3 "本机硬件、流量与监听端口概览（只读）"
    ui_box_item 4 "服务异常与登录审计排障（只读）"
    ui_box_item 5 "按服务名查看近期日志（journalctl，只读）"
    ui_box_item 6 "磁盘大目录定位（ncdu / du，只读）"
    ui_box_item 7 "定时任务总览（timers / cron，只读）"
    ui_box_item 8 "进程资源 Top 与 OOM 排查（只读）"
    ui_box_item 9 "备份浏览与差异对比中心（只读）"
    ui_box_quit
    ui_box_end
    ask_menu "选择操作" 9
    case "${UI_REPLY}" in
      0) return 0 ;;
      1) act run_verify || true ;;
      2)
        if [[ -f "${REPORT}" ]]; then cat "${REPORT}"; else warn "报告尚未生成"; fi
        ;;
      3) act run_sysinfo || true ;;
      4) act run_service_audit || true ;;
      5) act run_unit_journal || true ;;
      6) act run_disk_scan || true ;;
      7) act run_cron_audit || true ;;
      8) act run_proc_oom || true ;;
      9) act run_backup_browser || true ;;
    esac
    page_wait "按回车返回终检菜单…"
  done
}
mirror_instructions() {
  printf '  第三方来源：SuperManito 的 LinuxMirrors（%s）\n' "${LINUXMIRRORS_URL}"
  printf '  免责声明：本项目不提供或维护该脚本，也未对当前在线版本完成全量安全审计。\n'
  printf '  只有在你自行审阅并接受以 root 执行第三方代码的风险后才运行。\n'
  printf '  运行前确认已创建 Snapshot；对应命令：\n'
  printf '    bash <(curl -fsSL %s)\n' "${LINUXMIRRORS_URL}"
  printf '  若随后继续本流程，请在第三方脚本中选择不升级软件包；本流程稍后会处理升级。\n'
}

mirror_execute_linuxmirrors() {
  local tmp rc=0
  if ! command -v curl >/dev/null 2>&1; then
    warn "缺少 curl 命令，无法自动拉取换源脚本"
    if ! ask_yesno "现在安装 curl？" y; then
      die_action "已取消（请先安装 curl 或手动换源）"
      return 1
    fi
    apt_update_index || return 1
    if ! DEBIAN_FRONTEND=noninteractive apt-get install -y curl; then
      die_action "安装 curl 失败"
      return 1
    fi
  fi
  tmp="$(mktemp /tmp/linuxmirrors.XXXXXX.sh)" || { die_action "创建临时脚本失败"; return 1; }
  log "拉取 ${LINUXMIRRORS_URL}"
  if ! curl -fsSL -o "${tmp}" "${LINUXMIRRORS_URL}" || [[ ! -s "${tmp}" ]]; then
    rm -f -- "${tmp}"
    die_action "下载换源脚本失败（检查网络或手动执行上方命令）"
    return 1
  fi
  bash "${tmp}" || rc=$?
  rm -f -- "${tmp}"
  if (( rc != 0 )); then
    die_action "换源脚本退出异常（exit ${rc}）"
    return 1
  fi
  log "系统换源脚本执行完成"
  return 0
}

mirror_info_menu() {
  local line
  scr_clear
  ui_box_top "系统换源（LinuxMirrors 第三方脚本）"
  ui_box_sec "来源与免责声明"
  while IFS= read -r line; do
    ui_box_line "${line#  }"
  done < <(mirror_instructions)
  ui_box_end
  if ask_yesno "已阅读以上免责声明并自愿承担风险，是否立即执行换源命令？" n; then
    mirror_execute_linuxmirrors || true
  else
    log "未自动执行；如需手动运行可复制上方命令"
  fi
  page_wait "按回车返回主菜单…"
}

timezone_do_set() {
  local current tz backup_dir choice label
  local -a zones=(
    "Asia/Shanghai"
    "UTC"
    "Asia/Tokyo"
    "Asia/Singapore"
    "Europe/London"
    "America/New_York"
  )
  current="$(cur_tz)"
  printf '当前时区：%s\n' "${current}"
  printf '常用时区：\n'
  local i
  for i in "${!zones[@]}"; do
    label="${zones[i]}"
    (( i == 0 )) && label+="（推荐）"
    printf '  %d) %s\n' "$((i + 1))" "${label}"
  done
  ask_menu "选择时区" "${#zones[@]}" "取消"
  choice="${UI_REPLY}"
  if [[ "${choice}" == "0" ]]; then
    log "已取消时区修改"
    return 0
  fi
  tz="${zones[$((choice - 1))]}"
  if ! timezone_valid "${tz}"; then
    die_action "系统不支持所选时区：${tz}"
    return 1
  fi
  if [[ "${tz}" == "${current}" ]]; then
    log "时区已是 ${tz}，未修改"
    return 0
  fi
  if ! ask_yesno "确认将时区从 ${current} 改为 ${tz}？" n; then
    log "已取消时区修改"
    return 0
  fi
  backup_dir="$(backup_file /etc/localtime)" || {
    die_action "备份 /etc/localtime 失败，未修改时区"
    return 1
  }
  if [[ -z "${backup_dir}" || ( ! -e "${backup_dir}/localtime" && ! -L "${backup_dir}/localtime" ) ]]; then
    die_action "未能确认 /etc/localtime 备份，未修改时区"
    return 1
  fi
  if ! timedatectl set-timezone "${tz}"; then
    die_action "timedatectl 设置时区失败；原时区为 ${current}，备份位于 ${backup_dir}"
    return 1
  fi
  current="$(cur_tz)"
  if [[ "${current}" != "${tz}" ]]; then
    die_action "时区设置后复查为 ${current}，预期 ${tz}；备份位于 ${backup_dir}"
    return 1
  fi
  log "时区已设置为 ${tz}（复查通过）；原值备份位于 ${backup_dir}"
}

hostname_sync_hosts() {
  local new_h="$1" short_h entry hosts_dir tmp backup_dir=""
  short_h="${new_h%%.*}"
  if [[ "${short_h}" != "${new_h}" ]]; then
    entry="127.0.1.1 ${new_h} ${short_h}"
  else
    entry="127.0.1.1 ${new_h}"
  fi

  hosts_dir="$(dirname "${HOSTS_FILE}")"
  if ! mkdir -p "${hosts_dir}"; then
    die_action "无法创建目录 ${hosts_dir}"
    return 1
  fi
  if [[ -e "${HOSTS_FILE}" ]]; then
    backup_dir="$(backup_file "${HOSTS_FILE}")" || {
      die_action "备份 ${HOSTS_FILE} 失败，未修改 hosts"
      return 1
    }
    if [[ -z "${backup_dir}" || ! -e "${backup_dir}/$(basename "${HOSTS_FILE}")" ]]; then
      die_action "未能确认 ${HOSTS_FILE} 备份，未修改 hosts"
      return 1
    fi
  fi

  tmp="${HOSTS_FILE}.tmp.$$"
  if [[ -f "${HOSTS_FILE}" ]]; then
    if ! awk -v entry="${entry}" '
      {
        sub(/\r$/, "")
        if (!replaced && $0 ~ /^[[:space:]]*127\.0\.1\.1([[:space:]]|$)/) {
          print entry
          replaced = 1
          next
        }
        print $0
      }
      END {
        if (!replaced) print entry
      }
    ' "${HOSTS_FILE}" > "${tmp}"; then
      rm -f -- "${tmp}"
      die_action "生成临时 hosts 文件失败"
      return 1
    fi
  else
    if ! printf '127.0.0.1 localhost\n%s\n' "${entry}" > "${tmp}"; then
      rm -f -- "${tmp}"
      die_action "生成临时 hosts 文件失败"
      return 1
    fi
  fi

  if ! chmod 644 "${tmp}" || ! mv -f "${tmp}" "${HOSTS_FILE}"; then
    rm -f -- "${tmp}"
    die_action "替换 ${HOSTS_FILE} 失败"
    return 1
  fi
  log "已同步 ${HOSTS_FILE}（${entry}）"
  return 0
}

hostname_do_set() {
  local cur new_h after h_dir tmp
  cur="$(sys_hostname)"
  printf '当前主机名：%s\n' "${cur}"
  new_h="$(ask_input_opt "输入新主机名（RFC 1123，如 vps-01 或 node.example.com）" v_hostname_opt "取消")" \
    || { die_action "输入中断"; return 1; }
  if [[ -z "${new_h}" ]]; then
    log "已取消主机名修改"
    return 0
  fi
  if [[ "${new_h}" == "${cur}" ]]; then
    if hosts_has_hostname "${cur}"; then
      log "主机名已是 ${new_h}，未修改"
      return 0
    fi
    if ask_yesno "主机名已是 ${cur}，但 ${HOSTS_FILE} 缺少映射；现在同步写入 ${HOSTS_FILE}？" y; then
      hostname_sync_hosts "${cur}" || return 1
    else
      log "未修改主机名与 ${HOSTS_FILE}"
    fi
    return 0
  fi
  if ! ask_yesno "确认将主机名从 ${cur} 改为 ${new_h}（并同步更新 ${HOSTS_FILE}）？" n; then
    log "已取消主机名修改"
    return 0
  fi

  if command -v hostnamectl >/dev/null 2>&1 && systemd_present; then
    if ! hostnamectl set-hostname "${new_h}"; then
      die_action "hostnamectl set-hostname ${new_h} 失败"
      return 1
    fi
  else
    warn "未检测到运行中的 systemd 或 hostnamectl，使用降级方式更新 ${HOSTNAME_FILE}"
    h_dir="$(dirname "${HOSTNAME_FILE}")"
    if ! mkdir -p "${h_dir}"; then
      die_action "无法创建目录 ${h_dir}"
      return 1
    fi
    if [[ -e "${HOSTNAME_FILE}" ]]; then
      backup_file "${HOSTNAME_FILE}" >/dev/null || {
        die_action "备份 ${HOSTNAME_FILE} 失败，未修改主机名"
        return 1
      }
    fi
    tmp="${HOSTNAME_FILE}.tmp.$$"
    if ! printf '%s\n' "${new_h}" > "${tmp}" || ! chmod 644 "${tmp}" || ! mv -f "${tmp}" "${HOSTNAME_FILE}"; then
      rm -f -- "${tmp}"
      die_action "写入 ${HOSTNAME_FILE} 失败"
      return 1
    fi
    if command -v hostname >/dev/null 2>&1; then
      hostname "${new_h}" 2>/dev/null || warn "当前环境无法直接调用 hostname 更新运行态（重启后生效）"
    fi
  fi

  hostname_sync_hosts "${new_h}" || return 1

  after="$(sys_hostname)"
  if [[ "${after}" == "${new_h}" ]]; then
    log "主机名已设置为 ${new_h}（复查通过）"
  else
    warn "主机名配置已写入并同步 ${HOSTS_FILE}，但当前探测返回 ${after}（预期 ${new_h}；容器环境或当前会话可能需重连生效）"
  fi
  return 0
}

ntp_do_repair() {
  local svc="" st_out="" tries=0 rc=0
  if ntp_active; then
    log "NTP 时间同步已是 active（已满足，未修改）"
    return 0
  fi
  if ! command -v timedatectl >/dev/null 2>&1 || ! command -v systemctl >/dev/null 2>&1 || ! systemd_present; then
    warn "未检测到运行中的 systemd 或 timedatectl，无法通过 systemd 启用 NTP（容器环境通常共享宿主机时钟）"
    return 0
  fi

  svc="$(ntp_detect_service)"
  if [[ -n "${svc}" ]]; then
    log "检测到现有时间同步服务：${svc}"
    if ! ask_yesno "确认启用 ${svc} 并开启 NTP 时间同步？" y; then
      log "已取消 NTP 修复"
      return 0
    fi
    if ! systemctl enable --now "${svc}"; then
      warn "systemctl enable --now ${svc} 返回异常，继续尝试 timedatectl set-ntp true"
    fi
    timedatectl set-ntp true 2>/dev/null || rc=$?
    if (( rc != 0 )) && [[ "${svc}" == "systemd-timesyncd" ]]; then
      die_action "启用 NTP 时间同步失败（timedatectl set-ntp true 失败）"
      return 1
    fi
  else
    warn "未检测到已安装的 chrony 或 systemd-timesyncd 服务"
    if ! ask_yesno "是否安装 systemd-timesyncd 并开启 NTP 时间同步？" n; then
      log "已取消安装，未修改 NTP 配置"
      return 0
    fi
    apt_install_pkgs systemd-timesyncd || { die_action "安装 systemd-timesyncd 失败"; return 1; }
    svc="systemd-timesyncd"
    systemctl enable --now systemd-timesyncd || true
    if ! timedatectl set-ntp true; then
      die_action "启用 NTP 时间同步失败（timedatectl set-ntp true 失败）"
      return 1
    fi
  fi

  while (( tries < 2 )); do
    if ntp_active; then
      log "NTP 时间同步已启用（active，服务：${svc}）"
      return 0
    fi
    (( tries == 0 )) && sleep 1
    tries=$((tries + 1))
  done

  warn "已尝试启用 NTP（${svc}），但 timedatectl 仍显示 NTP 未 active"
  st_out="$(LC_ALL=C timedatectl status 2>/dev/null || true)"
  if [[ -n "${st_out}" ]]; then
    _print_indented_block "${st_out//$'\r'/}"
  fi
  warn "可能原因：容器环境（LXC/OpenVZ）禁止修改系统时钟、UDP 123 出站被拦截，或服务尚未同步完成。"
  warn "排查建议：systemctl status ${svc} && timedatectl timesync-status"
  return 1
}


timezone_menu() {
  local current hostn st_host st_tz st_ntp
  while :; do
    hostn="$(sys_hostname)"
    current="$(cur_tz)"
    if [[ "${hostn}" == "不可用" || -z "${hostn}" ]]; then
      st_host="$(ui_badge warn "${hostn:-不可用}")"
    elif hosts_has_hostname "${hostn}"; then
      st_host="$(ui_badge ok "${hostn}")"
    else
      st_host="$(ui_badge warn "${hostn}（hosts 未映射）")"
    fi
    if [[ "${current}" == "未知" || -z "${current}" ]]; then
      st_tz="$(ui_badge warn "${current:-未知}")"
    else
      st_tz="$(ui_badge ok "${current}")"
    fi
    if ntp_active; then
      st_ntp="$(ui_badge ok "active")"
    else
      st_ntp="$(ui_badge warn "未 active")"
    fi
    scr_clear
    ui_box_top "主机名、时区与时间同步"
    ui_box_sec "当前状态"
    ui_box_kv "主机名"   "${st_host}"
    ui_box_kv "当前时区" "${st_tz}"
    ui_box_kv "NTP"      "${st_ntp}"
    ui_box_sec "操作"
    ui_box_item 1 "修改时区（从常用时区中选择）"
    ui_box_item 2 "修改主机名（同步更新 hosts 映射）"
    ui_box_item 3 "启用 / 修复 NTP 时间同步"
    ui_box_quit
    ui_box_end
    ask_menu "选择操作" 3
    case "${UI_REPLY}" in
      0) return 0 ;;
      1) act timezone_do_set || true ;;
      2) act hostname_do_set || true ;;
      3) act ntp_do_repair || true ;;
    esac
    page_wait "按回车返回主机名与时间菜单…"
  done
}

# ============ 标准初始化（主菜单 0） ============
step_banner() { ui_step_bar "$1" 9 "$2"; }

flow_abort() {   # 中止剩余步骤（不跳过闸门、不做后续写入）
  warn "标准初始化已中止：$*"
  warn "已完成的步骤保留在系统里；重新进入主菜单 0 会按当前系统状态续接。"
  return 1
}

do_standard_init() {
  local cur target tz change_sources=0 size_mb
  scr_clear
  ui_box_top "标准初始化" "按步骤引导：系统更新 → 时区/NTP → 用户/密钥 → UFW/SSH → fail2ban → Swap → BBR → 终检"
  ui_box_line "${C_D}每一步只修改未达标项；任何安全检查失败都会中止剩余步骤。${C_0}"
  ui_box_end
  if ask_yesno "标准初始化开始前是否换源（将在 Snapshot 确认后展示命令并询问执行）？" n; then
    change_sources=1
  fi


  # ---- 步骤 1：环境概览 + Snapshot 闸门 ----
  step_banner 1 "环境概览与云平台确认"
  printf '  发行版： %s\n' "$(grep PRETTY_NAME /etc/os-release 2>/dev/null | cut -d'"' -f2)" || true
  printf '  CPU：    %s 核\n' "$(nproc 2>/dev/null || printf '未知')"
  printf '  内存：   %s\n' "$(LC_ALL=C free -h 2>/dev/null | awk '/^Mem:/{print $2}')" || true
  printf '  磁盘：   %s\n' "$(df -h / 2>/dev/null | awk 'NR==2{print $2"（已用 "$5"）"}')" || true
  cur="$(sshd_port)"
  printf '  SSH 端口： %s\n' "${cur:-$(ui_no '未知（sshd -T 失败）')}"
  printf '\n'
  printf '  %s在开始前请确认：%s\n' "${C_Y}" "${C_0}"
  printf '    1) 已在云平台创建初始 Snapshot（锁死后唯一退路）\n'
  printf '    2) 已知晓云平台安全组当前放行的 SSH 端口\n'
  printf '    3) 本地已准备好 SSH 密钥\n'
  if ! ask_yesno "以上三项都已确认，开始系统修改？" n; then
    return 1
  fi
  if (( change_sources )); then
    printf '\n%s== 可选准备步骤 · 系统换源 ==%s\n' "${C_B}" "${C_0}"
    mirror_instructions
    if ask_yesno "已阅读以上免责声明并自愿承担风险，是否立即执行换源命令？" n; then
      mirror_execute_linuxmirrors || { flow_abort "换源脚本未成功完成，未继续系统更新"; return 1; }
    else
      scr_pause "未自动执行；如你在另一终端手动换源，完成后按回车（Ctrl-C 中止）…"
      if ! ask_yesno "换源已完成（且第三方脚本未升级软件包），继续系统更新？" n; then
        flow_abort "未确认换源完成，未继续系统更新"
        return 1
      fi
    fi
  fi


  # ---- 步骤 2：系统更新与基础工具 ----
  step_banner 2 "系统更新与基础工具"
  apt_update_index || { flow_abort "apt 索引刷新失败，未继续后续步骤"; return 1; }
  apt_full_upgrade || { flow_abort "系统升级失败，未继续后续步骤"; return 1; }
  install_missing_base || { flow_abort "必要包安装失败，未继续后续步骤"; return 1; }
  base_do_extra || { flow_abort "可选工具安装失败，未继续后续步骤"; return 1; }
  ua_enable || { flow_abort "自动安全更新启用失败，未继续后续步骤"; return 1; }
  maybe_reboot

  # ---- 步骤 3：时区与 NTP ----
  step_banner 3 "时区与 NTP"
  tz="$(cur_tz)"
  printf '  当前时区： %s\n' "${tz}"
  if ! timezone_valid "${tz}"; then
    flow_abort "当前时区无效或无法读取；请回主菜单 3 设置有效时区后重跑"
    return 1
  fi
  if ntp_active; then
    printf '  NTP： %s\n' "$(ui_yes 'active ✓')"
    log "有效时区与 NTP 已满足"
  else
    printf '  NTP： %s\n' "$(ui_no '未激活 ⚠')"
    warn "本程序不修改 NTP。请在另一个终端处理并检查 timedatectl；时区菜单只修改时区。"
    scr_pause "完成后按回车重新检测（Ctrl-C 中止）…"
    if ! ntp_active; then
      flow_abort "NTP 仍未 active，未继续后续步骤"
      return 1
    fi
    log "有效时区与 NTP 已达标"
  fi
  local cur_host
  cur_host="$(sys_hostname)"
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


  # ---- 步骤 4：管理员账号、密码、sudo、公钥 ----
  step_banner 4 "管理员账号与密钥"
  resolve_admin_user --allow-new || { flow_abort "未指定管理员账号，未继续"; return 1; }
  if user_exists "${ADMIN_USER}"; then
    log "用户 ${ADMIN_USER} 已存在"
    if ! usermod -aG sudo "${ADMIN_USER}"; then
      flow_abort "把 ${ADMIN_USER} 加入 sudo 组失败，未继续"
      return 1
    fi
  else
    log "创建用户 ${ADMIN_USER}"
    if ! add_nonroot_user "${ADMIN_USER}"; then
      flow_abort "创建用户 ${ADMIN_USER} 失败（见上方 adduser 输出），未继续"
      return 1
    fi
    if ! user_exists "${ADMIN_USER}"; then
      flow_abort "adduser 返回成功但 ${ADMIN_USER} 仍不存在，未继续"
      return 1
    fi
    if ! usermod -aG sudo "${ADMIN_USER}"; then
      flow_abort "用户 ${ADMIN_USER} 已创建，但加入 sudo 组失败，未继续"
      return 1
    fi
    log "已创建 ${ADMIN_USER} 并加入 sudo 组"
  fi
  if [[ "$(pw_state "${ADMIN_USER}")" == "P" ]]; then
    log "登录密码已设置（已满足）"
  else
    warn "用户 ${ADMIN_USER} 尚无可用密码"
    if ask_yesno "现在设置登录密码？" y; then
      if ! user_do_password; then
        flow_abort "登录密码未设置成功，未继续"
        return 1
      fi
    else
      warn "跳过密码：仅密钥登录仍可用，但 sudo 需要密码或免密"
    fi
  fi
  local sudo_st
  sudo_st="$(sudo_state "${ADMIN_USER}")"
  if [[ "${sudo_st}" == "yes" ]]; then
    log "sudo 免密：已开启（已满足）"
  else
    log "sudo 免密当前有效状态：${sudo_st}"
    if ask_yesno "开启 sudo 免密（NOPASSWD）？" n; then
      if ! user_do_sudo --enable; then
        flow_abort "sudo 免密配置未成功，未继续"
        return 1
      fi
    fi
  fi
  if [[ "$(ak_count)" -eq 0 ]]; then
    warn "authorized_keys 中没有公钥——禁用密码后你将无法登录"
    if ! ask_yesno "现在追加公钥？" y; then
      flow_abort "没有公钥，继续会锁死登录"
      return 1
    fi
    if ! user_do_key_add; then
      flow_abort "写入公钥失败，未继续"
      return 1
    fi
    if [[ "$(ak_count)" -eq 0 ]]; then
      flow_abort "仍未写入公钥，继续会锁死登录"
      return 1
    fi
  else
    log "authorized_keys 已有 $(ak_count) 把公钥（已满足）"
  fi
  if ssh_root_only_allowusers; then
    flow_abort "sshd 有效 AllowUsers 仅允许 root；当前策略阻止 ${ADMIN_USER} 登录，未进行 SSH 加固"
    printf '  请先确保非 root 用户 %s 在现有 AllowUsers 规则中获准登录，保留当前 root 会话，验证该用户的密钥登录后再重跑。\n' "${ADMIN_USER}"
    return 1
  fi
  cur="$(sshd_port)"
  if [[ -z "${cur}" ]]; then
    flow_abort "无法读取当前 SSH 端口，未继续管理员登录验证"
    return 1
  fi
  printf '\n'
  printf '  %s闸门：%s保持当前 root 会话开启；在新终端执行：\n' "${C_Y}" "${C_0}"
  printf '    ssh -o PreferredAuthentications=publickey -o PasswordAuthentication=no -p %s %s@<host>\n' "${cur}" "${ADMIN_USER}"
  printf '  密钥认证成功后，在新终端执行 sudo -v；命令退出码为 0 才通过。密码提示属于 sudo，不是 SSH 登录密码回退。\n'
  if ! ask_yesno "已用上述命令通过密钥登录，并以 sudo -v 验证 sudo？" n; then
    flow_abort "未确认密钥登录与 sudo 均可用，未继续 UFW/SSH 加固"
    return 1
  fi

  # ---- 步骤 5：UFW 先于 sshd ----
  step_banner 5 "UFW 与 SSH 加固"
  cur="$(sshd_port)"
  if [[ -z "${cur}" ]]; then
    flow_abort "读不到 sshd 当前端口（sshd -T 失败）"
    return 1
  fi
  if [[ "${cur}" == "22" || "${cur}" == "2222" ]]; then
    log "sshd 当前端口 ${cur}（常用端口），建议改用自定义端口"
    target="$(ask_input_def "目标 SSH 端口 1024-65535，避开 22/2222" v_ssh_port "$(rand_port)")" \
      || { flow_abort "输入中断，未取得目标 SSH 端口"; return 1; }
  else
    target="${cur}"
    log "sshd 已在自定义端口 ${cur}：沿用该端口"
  fi
  fw_prepare_for_ssh "${cur}" "${target}" || return 1
  if ! ssh_harden "${target}"; then
    flow_abort "SSH 加固未通过闸门，未继续 fail2ban"
    return 1
  fi

  # ---- 步骤 6：fail2ban ----
  step_banner 6 "fail2ban"
  if f2b_installed && fail2ban-client status sshd >/dev/null 2>&1 \
     && [[ "$(jail_val port)" == "$(sshd_port)" ]]; then
    log "fail2ban sshd jail 已就绪且端口一致（已满足）"
  else
    if ! f2b_apply; then
      flow_abort "fail2ban 未就绪或 jail 端口不一致，未继续后续步骤"
      return 1
    fi
  fi

  # ---- 步骤 7：Swap（自动：按内存定档 + swappiness=10） ----
  step_banner 7 "Swap"
  if swap_active; then
    log "swap 已启用（$(swap_summary)），跳过创建"
  else
    size_mb="$(swap_recommend_mb)"
    printf '  当前内存： %s；swap 未启用\n' "$(LC_ALL=C free -h 2>/dev/null | awk '/^Mem:/{print $2}')"
    printf '  将创建：   /swapfile %sM，写入 fstab 持久化，并设 vm.swappiness=10\n' "${size_mb}"
    if ask_yesno "按以上默认自动创建 swap？" y; then
      if ! run_swap_auto "${size_mb}"; then
        if swap_active; then
          warn "swap 已启用，但自动流程未全部完成（见上方说明）；可回菜单 7 复查 swappiness"
        else
          warn "Swap 未创建成功（见上方说明），继续后续步骤；可用菜单 7 手动处理"
        fi
      fi
    else
      log "跳过 Swap（内存充裕时可接受）"
    fi
  fi

  # ---- 步骤 8：BBR（只读：参数由用户自行从外部获取） ----
  step_banner 8 "BBR 与 TCP 调优"
  printf '  当前拥塞控制： %s（qdisc %s）\n' "$(bbr_cc)" "$(bbr_qdisc)"
  bbr_external_notes
  if ask_yesno "已按外部说明自行应用完成？" n; then
    printf '  重新检测：拥塞控制 = %s（qdisc %s）\n' "$(bbr_cc)" "$(bbr_qdisc)"
    if [[ "$(bbr_cc)" == "bbr" ]]; then
      log "BBR 已启用"
    else
      warn "拥塞控制仍为 $(bbr_cc)：终检会把 BBR 标黄，可稍后回来复查"
    fi
  else
    log "跳过 BBR（本程序不写入任何 sysctl 调优参数）"
  fi

  # ---- 步骤 9：自动更新复核 + Docker 提示 + 终检 ----
  step_banner 9 "自动更新复核、Docker 提示与终检"
  if ua_enabled; then log "自动安全更新：已启用（已满足）"; else warn "自动安全更新未启用：可回主菜单 2 启用"; fi
  printf '\n'
  printf '  %sDocker（仅提示，本程序不安装）：%s\n' "${C_D}" "${C_0}"
  printf '    bash <(curl -fsSL https://linuxmirrors.cn/docker.sh)\n'
  printf '    该脚本会问"是否关闭防火墙"——%s必须选否%s，否则前面配好的 ufw 会被关掉。\n' "${C_Y}" "${C_0}"
  printf '    docker 组权限等价于 root，与"禁 root 登录"的目标冲突，知情即可。\n'
  printf '\n'
  if run_verify; then
    log "标准初始化完成"
  else
    warn "终检存在红灯：按报告逐项修复后可在主菜单 9 重跑终检"
  fi
  printf '\n'
  printf '  %s最后一步：到云平台核对安全组，并创建最终 Snapshot。%s\n' "${C_Y}" "${C_0}"
  return 0
}

