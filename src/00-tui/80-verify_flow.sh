# ============ 模块 9：终检与报告 ============
V_RED=0
V_YEL=0
V_OK=0
V_INFO=0
declare -a V_LINES=()
declare -a V_FIX_MODULES=()
chk_ok()    { V_OK=$((V_OK+1));     V_LINES+=("[OK] $*");  printf '  %s[OK]%s %s\n' "${C_G}" "${C_0}" "$*"; }
chk_bad()   { V_RED=$((V_RED+1));   V_LINES+=("[X] $*");   printf '  %s[X]%s %s\n' "${C_R}" "${C_0}" "$*"; }
chk_warn()  { V_YEL=$((V_YEL+1));   V_LINES+=("[!] $*");   printf '  %s[!]%s %s\n' "${C_Y}" "${C_0}" "$*"; }
chk_info()  { V_INFO=$((V_INFO+1)); V_LINES+=("[-] $*");   printf '  %s[-]%s %s\n' "${C_D}" "${C_0}" "$*"; }

_v_add_fix_module() {   # _v_add_fix_module <模块号> <说明>：按模块号去重登记建议修复模块
  local mnum="$1" label="$2" entry
  for entry in "${V_FIX_MODULES[@]}"; do
    [[ "${entry%%:*}" == "${mnum}" ]] && return 0
  done
  V_FIX_MODULES+=("${mnum}:${label}")
}

_v_collect_fix_from_text() {
  local text="$1" line
  V_FIX_MODULES=()
  while IFS= read -r line; do
    _ui_strip_ansi "${line}"
    line="${_UI_PLAIN}"
    case "${line}" in
      *"[X] "*|*"[!] "*)
        case "${line}" in
          *"unattended-upgrades"*|*"needrestart"*|*"根分区使用率"*|*"reboot-required"*)
            _v_add_fix_module 2 "系统更新/自动更新/needrestart/磁盘或重启" ;;
          *"NTP "*)
            _v_add_fix_module 3 "NTP 时间同步" ;;
          *"sshd "*|*"passwordauthentication"*|*"kbdinteractiveauthentication"*|*"challengeresponseauthentication"*|*"permitrootlogin"*|*"ufw "*)
            _v_add_fix_module 5 "UFW 与 SSH 加固" ;;
          *"fail2ban"*|*"jail "*|*"99-1804-sshd.local"*|*"jail.local"*)
            _v_add_fix_module 6 "fail2ban 防护" ;;
        esac
        ;;
    esac
  done <<< "${text}"
}

_v_read_report_baseline() {   # 读取旧报告中的检查结果摘要与 [OK]/[X]/[!]/[-] 条目至内存（零私有状态文件）
  local rep_file="$1" in_res=0 line
  _V_PREV_EXISTED=0
  _V_PREV_SUMMARY=""
  _V_PREV_ITEMS=()
  [[ -f "${rep_file}" && -r "${rep_file}" ]] || return 0
  _V_PREV_EXISTED=1
  while IFS= read -r line || [[ -n "${line}" ]]; do
    line="${line%$'\r'}"
    if [[ "${line}" == "## 检查结果（"* ]]; then
      _V_PREV_SUMMARY="${line}"
      in_res=1
      continue
    fi
    if (( in_res )); then
      [[ "${line}" == "## "* ]] && break
      case "${line}" in
        "[OK] "*|"[X] "*|"[!] "*|"[-] "*) _V_PREV_ITEMS+=("${line}") ;;
      esac
    fi
  done < "${rep_file}"
}

_v_print_baseline_diff() {
  local -a cur_items=() added=() removed=()
  local line item found
  (( _V_PREV_EXISTED )) || return 0
  for line in "${V_LINES[@]}"; do
    case "${line}" in
      "[OK] "*|"[X] "*|"[!] "*|"[-] "*) cur_items+=("${line}") ;;
    esac
  done
  for item in "${cur_items[@]}"; do
    found=0
    for line in "${_V_PREV_ITEMS[@]}"; do
      if [[ "${line}" == "${item}" ]]; then found=1; break; fi
    done
    (( found )) || added+=("${item}")
  done
  for item in "${_V_PREV_ITEMS[@]}"; do
    found=0
    for line in "${cur_items[@]}"; do
      if [[ "${line}" == "${item}" ]]; then found=1; break; fi
    done
    (( found )) || removed+=("${item}")
  done
  printf '\n%s[较上次终检变化]%s\n' "${C_B}" "${C_0}"
  [[ -n "${_V_PREV_SUMMARY}" ]] && printf '  %s上次摘要：%s%s\n' "${C_D}" "${_V_PREV_SUMMARY#\#\# }" "${C_0}"
  if (( ${#added[@]} == 0 && ${#removed[@]} == 0 )); then
    printf '  与上次终检结果一致，无基线漂移\n'
    return 0
  fi
  for item in "${removed[@]}"; do
    printf '  %s- %s%s\n' "${C_D}" "${item}" "${C_0}"
  done
  for item in "${added[@]}"; do
    printf '  %s+ %s%s\n' "${C_Y}" "${item}" "${C_0}"
  done
}

_run_verify_body() {
  # 只读：全部结论来自当前系统状态，不从任何缓存推断历史端口/历史选择
  local eff actual pwd_auth kbd_key kbd_auth root_login allow_users jail_raw cc disk_usage
  local extra_uid0="" priv_summary="" pub_ports="" ua_recent="" ssh_hint_user="" cfg_snippet=""
  local fw_is_active=0 _V_PREV_EXISTED=0 _V_PREV_SUMMARY=""
  local -a _V_PREV_ITEMS=()
  V_RED=0; V_YEL=0; V_OK=0; V_INFO=0; V_LINES=(); V_FIX_MODULES=()

  log "1804 VPS Setup 终检"

  # ---- 第 1 层：安全基线检查（红灯阻塞项） ----
  printf '\n%s[安全基线检查（红灯阻塞项）]%s\n' "${C_B}" "${C_0}"
  V_LINES+=("### 安全基线检查（红灯阻塞项）")

  eff="$(ssh_eff)"
  actual="$(sshd_port "${eff}")"
  if ! command -v sshd >/dev/null 2>&1; then
    chk_bad "未找到 sshd，无法校验端口/认证策略"; _v_add_fix_module 5 "UFW 与 SSH 加固"
  elif [[ -z "${actual}" ]]; then
    chk_bad "sshd 实际端口无法读取（sshd -T 失败）"; _v_add_fix_module 5 "UFW 与 SSH 加固"
  else
    pwd_auth="$(eff_val "${eff}" passwordauthentication)"
    kbd_key="$(sshd_kbd_key "${eff}")"
    kbd_auth="$(eff_val "${eff}" "${kbd_key}")"
    root_login="$(eff_val "${eff}" permitrootlogin)"
    chk_ok "sshd 实际端口 = ${actual}"
    if [[ "${pwd_auth}" == "no" ]]; then chk_ok "passwordauthentication = no"; else chk_bad "passwordauthentication = ${pwd_auth:-未知}（须为 no）"; _v_add_fix_module 5 "UFW 与 SSH 加固"; fi
    if [[ "${kbd_auth}" == "no" ]]; then chk_ok "${kbd_key} = no"; else chk_bad "${kbd_key} = ${kbd_auth:-未知}（须为 no）"; _v_add_fix_module 5 "UFW 与 SSH 加固"; fi
    if [[ "${root_login}" == "no" ]]; then chk_ok "permitrootlogin = no"; else chk_bad "permitrootlogin = ${root_login:-未知}（须为 no）"; _v_add_fix_module 5 "UFW 与 SSH 加固"; fi
  fi

  fw_refresh
  if ! command -v ufw >/dev/null 2>&1; then
    chk_bad "ufw 未安装"; _v_add_fix_module 5 "UFW 与 SSH 加固"
  elif [[ "$(fw_state)" != "active" ]]; then
    chk_bad "ufw 未启用"; _v_add_fix_module 5 "UFW 与 SSH 加固"
  else
    fw_is_active=1
    chk_ok "ufw 已启用（规则 $(fw_rule_count) 条）"
    if [[ -n "${actual}" ]] && fw_has_rule "${actual}/tcp"; then
      chk_ok "ufw 已放行当前 SSH 端口 ${actual}/tcp"
    else
      chk_bad "ufw 未放行当前 SSH 端口 ${actual:-?}/tcp"; _v_add_fix_module 5 "UFW 与 SSH 加固"
    fi
  fi

  if ! command -v fail2ban-client >/dev/null 2>&1; then
    chk_bad "fail2ban 未安装"; _v_add_fix_module 6 "fail2ban 防护"
  elif systemctl is-active --quiet fail2ban && fail2ban-client status sshd >/dev/null 2>&1; then
    chk_ok "fail2ban sshd jail 运行中"
    local jail_conf jail_label
    jail_conf="$(f2b_active_conf_file)"
    jail_label="$(basename -- "${jail_conf:-$(f2b_dropin_path)}")"
    jail_raw="$(jail_val port)"
    jail_raw="${jail_raw//[[:space:]]/}"
    if [[ -z "${jail_conf}" || -z "${actual}" ]]; then
      chk_warn "无法确认 jail 端口与 sshd 一致（缺 ${jail_label} 或 jail.local，或读不到 sshd 端口），请人工核对 $(f2b_dropin_path) 或 ${JAIL}"
      _v_add_fix_module 6 "fail2ban 防护"
    elif [[ "${jail_raw:-22}" == "${actual}" ]]; then
      chk_ok "${jail_label} 端口与 sshd 一致（${actual}）"
    elif [[ -z "${jail_raw}" ]]; then
      chk_bad "${jail_label} 未写 port：fail2ban 盯默认端口 22，而 sshd 在 ${actual}——该端口的爆破拦不住"
      _v_add_fix_module 6 "fail2ban 防护"
    elif [[ "${jail_raw}" =~ ^[0-9]+$ ]]; then
      chk_bad "${jail_label} 端口 ${jail_raw} != sshd 实际端口 ${actual}：fail2ban 封的是 ${jail_raw} 的流量"
      _v_add_fix_module 6 "fail2ban 防护"
    else
      chk_warn "${jail_label} 的 port 写法（${jail_raw}）非纯数字，无法判定是否覆盖 ${actual}"
      _v_add_fix_module 6 "fail2ban 防护"
    fi
  else
    chk_bad "fail2ban 未运行或 sshd jail 未启用"; _v_add_fix_module 6 "fail2ban 防护"
  fi

  if ua_enabled; then chk_ok "unattended-upgrades 已启用"; else chk_bad "unattended-upgrades 未正确配置（检查 ${UA_FILE}）"; _v_add_fix_module 2 "系统更新/自动更新/needrestart/磁盘或重启"; fi
  if command -v needrestart >/dev/null 2>&1; then
    chk_ok "needrestart 已安装（升级后会提示重启受影响服务）"
  else
    chk_bad "needrestart 未安装（自动更新后服务不重启，libc/openssl 补丁不生效）"; _v_add_fix_module 2 "系统更新/自动更新/needrestart/磁盘或重启"
  fi

  # ---- 第 2 层：运维告警与安全审计（黄灯告警项） ----
  printf '\n%s[运维告警与安全审计（黄灯告警项）]%s\n' "${C_B}" "${C_0}"
  V_LINES+=("")
  V_LINES+=("### 运维告警与安全审计（黄灯告警项）")

  if ntp_active && ntp_synced; then
    chk_ok "NTP 服务运行且时钟已同步"
  elif ntp_active; then
    chk_warn "NTP 服务运行但时钟未同步"; _v_add_fix_module 3 "NTP 时间同步"
  else
    chk_warn "NTP 未激活"; _v_add_fix_module 3 "NTP 时间同步"
  fi
  disk_usage="$(df -P / 2>/dev/null | awk 'NR==2{gsub(/%/,""); print $5}' || true)"
  if [[ "${disk_usage}" =~ ^[0-9]+$ ]] && (( disk_usage < 90 )); then
    chk_ok "根分区使用率 ${disk_usage}%"
  else
    chk_warn "根分区使用率 ${disk_usage:-?}%（>=90% 或无法读取）"; _v_add_fix_module 2 "系统更新/自动更新/needrestart/磁盘或重启"
  fi
  if [[ -f /var/run/reboot-required ]]; then chk_warn "存在 reboot-required，建议重启"; _v_add_fix_module 2 "系统更新/自动更新/needrestart/磁盘或重启"; else chk_ok "无需重启"; fi

  extra_uid0="$(diag_extra_uid0_users)"
  priv_summary="$(diag_privileged_accounts)"
  if [[ -n "${extra_uid0}" ]]; then
    chk_warn "检测到除 root 外其他 UID 0 账号：${extra_uid0//$'\n'/ }（请立即核查）"
  else
    chk_ok "未发现除 root 外其他 UID 0 账号"
  fi
  _print_indented_block "${priv_summary}"

  pub_ports="$(diag_public_ports "${actual}")"
  if [[ "${pub_ports}" == *"docker-proxy"* || "${pub_ports}" == *"dockerd"* ]]; then
    chk_warn "发现 Docker 映射公网监听端口（可能绕过 UFW），请核对下方列表"
    _print_indented_block "${pub_ports}"
  elif [[ "${pub_ports}" == "无" ]]; then
    chk_ok "未发现公网非 SSH 监听端口"
  elif [[ "${pub_ports}" == 不可用* ]]; then
    chk_info "公网非 SSH 监听端口审计：${pub_ports}"
  else
    chk_info "发现公网非 SSH 监听端口（请人工核对是否必要）"
    _print_indented_block "${pub_ports}"
  fi

  ua_recent="$(diag_ua_recent_status)"
  chk_info "自动安全更新近期状态：${ua_recent}"

  # ---- 第 3 层：可选优化与人工复核参考 ----
  printf '\n%s[可选优化与人工复核参考]%s\n' "${C_B}" "${C_0}"
  V_LINES+=("")
  V_LINES+=("### 可选优化与人工复核参考")

  if swap_active; then chk_ok "Swap 已启用"; else chk_info "Swap 未启用（如内存充裕可接受）"; fi
  cc="$(bbr_cc)"
  if [[ "${cc}" == "bbr" ]]; then chk_ok "BBR 已启用"; else chk_info "BBR 未启用（当前 ${cc:-未知}，可选优化参考）"; fi
  if (( fw_is_active )); then
    chk_info "历史端口无法自动判定：请人工核对下方 UFW 规则中不再需要的历史 SSH 端口"
  fi

  # ---- 本地 SSH 客户端配置建议 ----
  allow_users="$(sshd_allowusers_raw "${eff}")"
  ssh_hint_user="${ADMIN_USER:-}"
  if [[ -z "${ssh_hint_user}" && -n "${allow_users}" ]]; then
    local tok u
    for tok in ${allow_users}; do
      u="${tok%%@*}"
      if [[ -n "${u}" && "${u}" != "root" ]]; then ssh_hint_user="${u}"; break; fi
    done
  fi
  [[ -n "${ssh_hint_user}" ]] || ssh_hint_user="<admin_user>"
  cfg_snippet="$(ssh_client_config_snippet "${actual:-<port>}" "${ssh_hint_user}")"

  printf '\n%s[本地 SSH 客户端配置建议（~/.ssh/config）]%s\n' "${C_B}" "${C_0}"
  _print_indented_block "${cfg_snippet}"

  # ---- 报告：覆写前读取旧报告基线（内存比对，零私有状态文件），同目录临时文件 chmod 600 原子替换 ----
  local hostn date_str os_name fw_rules rep_dir rep_tmp="" rep_wrote=0
  _v_read_report_baseline "${REPORT}"
  hostn="$(hostname)"
  date_str="$(date '+%Y-%m-%d %H:%M:%S')"
  os_name="$(grep PRETTY_NAME /etc/os-release 2>/dev/null | cut -d'"' -f2)" || true
  [[ "$(fw_state)" == "active" ]] && fw_rules="${FW_RAW}" || fw_rules="${FW_ADDED}"
  rep_dir="$(dirname -- "${REPORT}")"
  if mkdir -p -- "${rep_dir}" 2>/dev/null; then
    rep_tmp="$(mktemp "${REPORT}.tmp.XXXXXX" 2>/dev/null)" || rep_tmp=""
  fi
  if [[ -n "${rep_tmp}" ]]; then
    {
      cat <<EOF
# 1804 VPS Setup 终检报告

- 脚本版本： v${APP_VERSION}
- 主机： ${hostn}
- 时间： ${date_str}
- 发行版： ${os_name:-未知}

## 当前系统状态（实时读取，非缓存）

- SSH 端口（sshd -T）： ${actual:-未知}
- AllowUsers（sshd -T）： ${allow_users:-未限制}
- 管理员用户（本次进程）： ${ADMIN_USER:-未确定}
- ufw： $(fw_state)（入站默认 $(fw_default_in) / 出站默认 $(fw_default_out)，规则 $(fw_rule_count) 条）
- fail2ban： $(systemctl is-active fail2ban 2>/dev/null || true)；jail port = ${jail_raw:-未写入}
- swap： $(swap_summary)；swappiness = $(swappiness_now)
- BBR： $(bbr_cc)；qdisc = $(bbr_qdisc)
- 自动安全更新： $(ua_state)（近期状态：${ua_recent}）

## 安全审计明细（只读）

### 特权账号与 sudo 审计

\`\`\`
${priv_summary}
\`\`\`

### 公网非 SSH 监听端口

\`\`\`
${pub_ports}
\`\`\`

## ufw 规则（人工核对：不再需要的历史 SSH 端口应已移除）

\`\`\`
${fw_rules}
\`\`\`

## 检查结果（通过 ${V_OK} / 红灯 ${V_RED} / 运维告警 ${V_YEL} / 优化参考 ${V_INFO}）

EOF
      (( ${#V_LINES[@]} > 0 )) && printf '%s\n' "${V_LINES[@]}"
      cat <<EOF

## 本地 SSH 客户端配置建议（~/.ssh/config）

\`\`\`
${cfg_snippet}
\`\`\`
EOF
      true
    } > "${rep_tmp}" || true
    if [[ -s "${rep_tmp}" ]] && chmod 600 "${rep_tmp}" 2>/dev/null && mv -f -- "${rep_tmp}" "${REPORT}" 2>/dev/null; then
      rep_tmp=""
      rep_wrote=1
    else
      rm -f -- "${rep_tmp}" 2>/dev/null || true
      rep_tmp=""
    fi
  fi

  _v_print_baseline_diff

  printf '\n'
  (( rep_wrote )) && [[ -s "${REPORT}" ]] && log "报告已写入 ${REPORT}（权限 0600）" \
    || warn "报告写入失败（${REPORT}）：检查 /root 是否可写；检查结果仍在上方屏幕输出中"
  if (( V_RED > 0 )); then
    warn "存在 ${V_RED} 项红灯（通过 ${V_OK} / 红灯 ${V_RED} / 运维告警 ${V_YEL} / 优化参考 ${V_INFO}）：安全基线未达成"
    return 1
  elif (( V_YEL > 0 )); then
    warn "安全基线无红灯，存在 ${V_YEL} 项运维告警（通过 ${V_OK} / 红灯 0 / 运维告警 ${V_YEL} / 优化参考 ${V_INFO}）。核对报告后在云平台创建最终 Snapshot。"
  else
    log "安全基线全部通过，无红灯、无运维告警（通过 ${V_OK} / 红灯 0 / 运维告警 0 / 优化参考 ${V_INFO}）。核对报告后在云平台创建最终 Snapshot。"
  fi
}

run_verify() {
  if _ui_can_page; then
    local out="" rc=0
    out="$(_run_verify_body 2>&1)" || rc=$?
    _v_collect_fix_from_text "${out}"
    ui_page_text "${out}"
    return "${rc}"
  fi
  _run_verify_body
}

_v_show_fix_box() {
  local heading="$1" entry i=1
  ui_box_top "终检快捷修复引导"
  ui_box_line "${C_D}${heading}${C_0}"
  for entry in "${V_FIX_MODULES[@]}"; do
    ui_box_item "${i}" "跳转模块 [${entry%%:*}] ${entry#*:}"
    i=$((i + 1))
  done
  ui_box_item "r" "立即重新运行终检"
  ui_box_quit "返回终检菜单"
  ui_box_end
}

verify_do_run_and_remediate() {
  local choice entry mnum
  local -a mod_nums=()
  while :; do
    run_verify || true
    if (( ${#V_FIX_MODULES[@]} == 0 )); then
      return 0
    fi
    mod_nums=()
    for entry in "${V_FIX_MODULES[@]}"; do
      mod_nums+=("${entry%%:*}")
    done
    printf '\n'
    _v_show_fix_box "检测到红灯或可修复黄灯项，可直接跳转对应模块修复后按 r 复检："
    while :; do
      read -rp "选择修复项 [1-${#mod_nums[@]}/r/0]（回车=返回终检菜单）: " choice || die "输入中断"
      choice="${choice:-0}"
      case "${choice}" in
        0) return 0 ;;
        r|R) break ;;
        *)
          if [[ "${choice}" =~ ^[0-9]+$ ]] && (( 10#${choice} >= 1 && 10#${choice} <= ${#mod_nums[@]} )); then
            mnum="${mod_nums[10#${choice} - 1]}"
            case "${mnum}" in
              2) act base_menu || true ;;
              3) act timezone_menu || true ;;
              5) act fw_menu || true ;;
              6) act f2b_menu || true ;;
            esac
            printf '\n'
            _v_show_fix_box "已从模块 [${mnum}] 返回；可继续跳转修复或按 r 立即重新运行终检："
            continue
          fi
          warn "无效输入：请输入 1-${#mod_nums[@]}、r 或 0"
          ;;
      esac
    done
  done
}

_print_indented_block() {
  local line
  [[ -n "$1" ]] || return 0
  while IFS= read -r line; do
    [[ -n "${line}" ]] && printf '  %s\n' "${line}"
  done <<< "$1"
}
_diag_sec() { printf '\n%s[%s]%s\n' "${C_D}" "$1" "${C_0}"; }

_run_sysinfo_body() {
  ui_box_top "本机硬件、流量与监听端口概览（只读）"
  ui_box_end
  _diag_sec "系统与硬件"
  ui_kv "主机名"   "$(sys_hostname)"
  ui_kv "发行版"   "$(sys_os_pretty)"
  ui_kv "内核"     "$(sys_kernel)"
  ui_kv "架构"     "$(sys_arch)"
  ui_kv "CPU 型号" "$(sys_cpu_model)"
  ui_kv "CPU 核数" "$(sys_cpu_cores)"
  ui_kv "系统负载" "$(sys_loadavg)"
  ui_kv "运行时长" "$(sys_uptime)"

  _diag_sec "资源占用"
  ui_kv "物理内存" "$(sys_mem_summary)"
  ui_kv "Swap"     "$(sys_swap_mem_summary)"
  printf '  挂载点使用率：\n';           _print_indented_block "$(sys_disk_usage)"

  _diag_sec "网络与监听端口"
  printf '  网卡地址（ip -br addr）：\n';    _print_indented_block "$(sys_net_addrs)"
  printf '  网卡累计流量（/proc/net/dev）：\n'; _print_indented_block "$(sys_net_traffic)"
  printf '  当前监听端口（ss -tulnp）：\n';   _print_indented_block "$(sys_listen_ports)"
}

run_sysinfo() {
  if _ui_can_page; then
    local out=""
    out="$(_run_sysinfo_body)" || true
    ui_page_text "${out}"
    return 0
  fi
  _run_sysinfo_body
}

_run_service_audit_body() {
  ui_box_top "服务异常与登录审计排障（只读）"
  ui_box_end
  _diag_sec "失败的 systemd 单元（systemctl --failed）"; _print_indented_block "$(diag_failed_units)"
  _diag_sec "关键服务状态";                              _print_indented_block "$(diag_key_services)"
  _diag_sec "公网非 SSH 监听端口审计";                   _print_indented_block "$(diag_public_ports "$(sshd_port)")"
  _diag_sec "特权账号与 sudo 审计";                      _print_indented_block "$(diag_privileged_accounts)"
  _diag_sec "自动安全更新近期状态";                      _print_indented_block "$(diag_ua_recent_status)"
  _diag_sec "近期登录记录（last -n 10）";                _print_indented_block "$(diag_last_logins)"
  _diag_sec "近期失败登录（lastb -n 10）";               _print_indented_block "$(diag_lastb_failures)"
  _diag_sec "近期 SSH 认证失败日志（journalctl）";       _print_indented_block "$(diag_ssh_auth_journal)"
  printf '\n  %s提示：如需查看指定服务完整近期日志，可返回选「[5] 按服务名查看近期日志」。%s\n' "${C_D}" "${C_0}"
}

run_service_audit() {
  if _ui_can_page; then
    local out=""
    out="$(_run_service_audit_body)" || true
    ui_page_text "${out}"
    return 0
  fi
  _run_service_audit_body
}

run_unit_journal() {
  local unit mode tchoice since_val="" out="" rc=0 body="" cmd_label=""
  local -a jargs=()
  ui_box_top "按服务名查看近期日志（journalctl，只读）"
  ui_box_end
  if ! command -v journalctl >/dev/null 2>&1 || ! systemd_present; then
    warn "未检测到运行中的 systemd 或 journalctl，无法查看服务日志"; return 0
  fi
  printf '  常见服务：ssh、ufw、fail2ban、unattended-upgrades、cron、docker\n'
  unit="$(ask_input_opt "输入服务单元名（如 ssh、fail2ban、nginx）" v_unit_name "取消")" || { die_action "输入中断"; return 1; }
  [[ -n "${unit}" ]] || { log "已取消查看日志"; return 0; }

  ui_box_top "日志筛选模式 · ${unit}"
  ui_box_item 1 "最近 50 条（默认）"
  ui_box_item 2 "最近 200 条"
  ui_box_item 3 "仅错误及以上级别（-p err -n 100）"
  ui_box_item 4 "按时间范围筛选（--since）"
  ui_box_item 5 "实时追踪日志（-f，按 Ctrl-C 退出追踪返回 TUI）"
  ui_box_quit "取消"
  ui_box_end
  while :; do
    read -rp "选择筛选模式 [0-5]（回车=默认 1）: " mode || die "输入中断"
    mode="${mode:-1}"
    case "${mode}" in
      0) log "已取消查看日志"; return 0 ;;
      1) jargs=(-u "${unit}" -n 50 --no-pager); cmd_label="journalctl -u ${unit} -n 50 --no-pager"; break ;;
      2) jargs=(-u "${unit}" -n 200 --no-pager); cmd_label="journalctl -u ${unit} -n 200 --no-pager"; break ;;
      3) jargs=(-u "${unit}" -p err -n 100 --no-pager); cmd_label="journalctl -u ${unit} -p err -n 100 --no-pager"; break ;;
      4)
        ui_box_top "选择时间范围 · ${unit}"
        ui_box_item 1 "最近 1 小时（1 hour ago）"
        ui_box_item 2 "最近 24 小时（24 hours ago）"
        ui_box_item 3 "最近 7 天（7 days ago）"
        ui_box_item 4 "自定义 --since（如 '2026-12-01 00:00:00' 或 '2 hours ago'）"
        ui_box_quit "取消"
        ui_box_end
        ask_menu "选择时间范围" 4 "取消"
        tchoice="${UI_REPLY}"
        case "${tchoice}" in
          0) log "已取消查看日志"; return 0 ;;
          1) since_val="1 hour ago" ;;
          2) since_val="24 hours ago" ;;
          3) since_val="7 days ago" ;;
          4)
            while :; do
              read -rp "输入 --since 时间表达式（回车=取消）: " since_val || die "输入中断"
              [[ -n "${since_val}" ]] || { log "已取消查看日志"; return 0; }
              if (( ${#since_val} > 64 )) || [[ "${since_val}" == *[[:cntrl:]]* || "${since_val}" == -* ]]; then
                warn "时间表达式非法（禁止控制字符、前导 - 或超长 64 字符）"
                continue
              fi
              break
            done
            ;;
        esac
        jargs=(-u "${unit}" --since "${since_val}" --no-pager)
        cmd_label="journalctl -u ${unit} --since '${since_val}' --no-pager"
        break
        ;;
      5)
        log "开始实时追踪 ${unit} 日志（按 Ctrl-C 退出追踪并返回菜单）"
        # 父 shell 设 no-op（而非 SIG_IGN）以接住前台进程组 SIGINT，同时允许子 shell 用 trap - INT 恢复默认终止 journalctl
        trap ':' INT
        (
          trap - INT
          LC_ALL=C journalctl -u "${unit}" -f
        ) || rc=$?
        trap 'ui_abort' INT
        if (( rc == 130 )); then
          log "已退出实时日志追踪（${unit}）"
        elif (( rc != 0 )); then
          warn "journalctl 实时追踪 ${unit} 返回异常（exit ${rc}）"
        fi
        return 0
        ;;
      *) warn "无效输入：请输入 0-5" ;;
    esac
  done

  out="$(LC_ALL=C journalctl "${jargs[@]}" 2>&1)" || rc=$?
  out="${out//$'\r'/}"
  if (( rc != 0 )); then
    _diag_sec "${cmd_label}"
    warn "journalctl 查询 ${unit} 返回异常（exit ${rc}）"
    [[ -n "${out}" ]] && ui_page_text "$(_print_indented_block "${out}")"
    return 0
  fi
  body="$(
    _diag_sec "${cmd_label}"
    [[ -n "${out}" ]] && _print_indented_block "${out}" || printf '  无日志记录（%s）\n' "${unit}"
  )"
  ui_page_text "${body}"
}

run_disk_scan() {
  local target rc=0
  ui_box_top "磁盘大目录定位（ncdu / du，只读）"
  ui_box_end
  printf '  常用目录：/、/var、/home、/root、/usr\n'
  target="$(ask_input_def "扫描目录路径" v_scan_path "/")" || { die_action "输入中断"; return 1; }
  if command -v ncdu >/dev/null 2>&1; then
    log "调用 ncdu 只读扫描 ${target}（按 q 退出 ncdu）"
    ncdu -r -x "${target}" || rc=$?
    (( rc == 0 )) && return 0
    warn "ncdu 退出异常（exit ${rc}），降级使用 du 列出大目录 Top 20"
  else
    log "未安装 ncdu，降级使用 du 列出 ${target} 大目录 Top 20（同文件系统）"
  fi
  _diag_sec "du -x -h -d 1 ${target}（Top 20）"
  _print_indented_block "$(diag_du_top "${target}")"
}

run_cron_audit() {
  auto_detect_admin
  ui_box_top "定时任务总览（timers / cron，只读）"
  ui_box_end
  _diag_sec "systemd timers（systemctl list-timers --all）"; _print_indented_block "$(diag_timers)"
  _diag_sec "root crontab（crontab -u root -l）";             _print_indented_block "$(diag_user_crontab root)"
  _diag_sec "当前管理员 crontab"
  if [[ -n "${ADMIN_USER}" && "${ADMIN_USER}" != "root" ]] && user_exists "${ADMIN_USER}"; then
    printf '  管理员：%s\n' "${ADMIN_USER}"
    _print_indented_block "$(diag_user_crontab "${ADMIN_USER}")"
  else
    printf '  未确定当前管理员（仅检查 root；可在主菜单 4 指定管理员后再查看）\n'
  fi
  _diag_sec "${CRON_D_DIR} 概览"; _print_indented_block "$(diag_cron_d)"
}

run_proc_oom() {
  ui_box_top "进程资源 Top 与 OOM Killer 排查（只读）"
  ui_box_end
  _diag_sec "内存占用 Top 10 进程（ps --sort=-%mem）";        _print_indented_block "$(diag_top_mem)"
  _diag_sec "CPU 占用 Top 10 进程（ps --sort=-%cpu）";         _print_indented_block "$(diag_top_cpu)"
  _diag_sec "内核 OOM Killer 记录（journalctl -k / dmesg）";   _print_indented_block "$(diag_oom_events)"
  printf '\n  %s提示：若服务无故退出且存在 OOM 记录，可回主菜单 7 检查或扩容 Swap。%s\n' "${C_D}" "${C_0}"
}

bk_restore_hint() {
  local bak_file="$1" live_file="$2" canon
  canon="$(_bk_base_name "${bak_file}")"
  printf '\n'
  if [[ "${canon}" == "authorized_keys" ]]; then
    if [[ -n "${live_file}" ]]; then
      printf '  %s人工恢复命令（该文件仅提供只读对比，不自动写盘）：%s\n' "${C_D}" "${C_0}"
      printf '    cp -a %q %q && chmod 600 %q\n' "${bak_file}" "${live_file}" "${live_file}"
    else
      printf '  %s提示：%sauthorized_keys 属用户级文件，无法仅凭文件名确定所属账号（如 /home/<用户>/.ssh/authorized_keys 或 /root/.ssh/authorized_keys）。\n' "${C_Y}" "${C_0}"
      printf '  人工恢复参考：cp -a %q /home/<用户>/.ssh/authorized_keys && chmod 600 /home/<用户>/.ssh/authorized_keys\n' "${bak_file}"
    fi
    return 0
  fi
  if [[ -z "${live_file}" ]]; then
    printf '  %s提示：%s未匹配到固定系统路径（若为 sudoers 片段请恢复至 %s/<用户> 并执行 chmod 0440 && visudo -c）。\n' "${C_Y}" "${C_0}" "${SUDOERS_D_DIR}"
    printf '  人工恢复参考：cp -a %q <目标路径>\n' "${bak_file}"
    return 0
  fi
  if bk_is_restorable "${bak_file}"; then
    printf '  %s人工恢复命令（也可在上层菜单选 [3] 受控恢复）：%s\n' "${C_D}" "${C_0}"
  else
    printf '  %s人工恢复命令（该文件仅提供只读对比，不自动写盘）：%s\n' "${C_D}" "${C_0}"
  fi
  printf '    cp -a %q %q\n' "${bak_file}" "${live_file}"
  case "${canon}" in
    01-hardening.conf)
      printf '  后续校验：sshd -t && systemctl reload ssh（或使用主菜单 5 -> 9 恢复）\n'
      ;;
    jail.local|99-1804-sshd.local)
      printf '  后续校验：fail2ban-client -t && systemctl restart fail2ban\n'
      ;;
    fstab)
      printf '  后续校验：findmnt --verify\n'
      ;;
    99-swappiness.conf|99-bbr.conf)
      printf '  后续应用：sysctl -p %q\n' "${live_file}"
      ;;
    daemon.json)
      printf '  后续应用：systemctl reload docker（或 systemctl restart docker）\n'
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

_bk_inspect_file_body() {
  local bak_file="$1" mode="$2" live_file="$3"
  local bak_link live_link diff_out="" diff_rc=0

  printf '\n  备份文件：%s\n' "${bak_file}"
  printf '  目标路径：%s\n' "${live_file:-未知（需人工确认所属路径）}"

  if [[ -L "${bak_file}" ]]; then
    bak_link="$(readlink "${bak_file}" 2>/dev/null || printf '未知')"
    printf '  备份内容（符号链接）：-> %s\n' "${bak_link}"
    if [[ -n "${live_file}" ]]; then
      if [[ -L "${live_file}" ]]; then
        live_link="$(readlink "${live_file}" 2>/dev/null || printf '未知')"
        printf '  当前系统（符号链接）：-> %s\n' "${live_link}"
        [[ "${bak_link}" == "${live_link}" ]] && printf '  对比结果：符号链接目标一致（无差异）\n' || printf '  对比结果：符号链接目标不同\n'
      elif [[ -e "${live_file}" ]]; then printf '  当前系统：存在常规文件或目录（非符号链接）\n'
      else printf '  当前系统文件不存在（%s）\n' "${live_file}"; fi
    fi
    bk_restore_hint "${bak_file}" "${live_file}"; return 0
  fi

  if [[ "${mode}" == "full" ]]; then
    _diag_sec "备份文件完整内容"
    cat "${bak_file}" 2>/dev/null || warn "读取备份文件失败：${bak_file}"
  elif [[ -z "${live_file}" ]]; then
    _diag_sec "无法自动定位系统目标路径，以下展示备份文件内容"
    cat "${bak_file}" 2>/dev/null || warn "读取备份文件失败：${bak_file}"
  elif [[ ! -e "${live_file}" && ! -L "${live_file}" ]]; then
    _diag_sec "当前系统对应文件不存在，以下展示备份文件内容"
    cat "${bak_file}" 2>/dev/null || warn "读取备份文件失败：${bak_file}"
  elif ! command -v diff >/dev/null 2>&1; then
    warn "未安装 diff 命令，以下展示备份文件内容"
    cat "${bak_file}" 2>/dev/null || warn "读取备份文件失败：${bak_file}"
  else
    diff_out="$(LC_ALL=C diff -u "${bak_file}" "${live_file}" 2>&1)" || diff_rc=$?
    if (( diff_rc == 0 )); then
      printf '\n  对比结果：备份与当前系统文件完全一致（无差异）\n'
    elif (( diff_rc == 1 )); then
      _diag_sec "unified diff: 备份 (-) vs 当前系统 (+)"
      printf '%s\n' "${diff_out}" | ui_color_diff
    else
      warn "diff 对比返回异常（exit ${diff_rc}），以下展示输出与备份文件内容"
      [[ -n "${diff_out}" ]] && _print_indented_block "${diff_out}"
      cat "${bak_file}" 2>/dev/null || true
    fi
  fi
  bk_restore_hint "${bak_file}" "${live_file}"
}

bk_inspect_file() {
  local bak_file="$1" mode="${2:-diff}" live_file out=""
  [[ -e "${bak_file}" || -L "${bak_file}" ]] || { warn "备份文件不存在：${bak_file}"; return 1; }
  live_file="$(bk_target_path "${bak_file}")"
  if _ui_can_page; then
    out="$(_bk_inspect_file_body "${bak_file}" "${mode}" "${live_file}" 2>&1)" || true
    ui_page_text "${out}"
    return 0
  fi
  _bk_inspect_file_body "${bak_file}" "${mode}" "${live_file}"
}

_bk_validate_gai_conf() {
  awk '
    {
      sub(/\r$/, "")
      sub(/#.*$/, "")
      gsub(/^[[:space:]]+|[[:space:]]+$/, "")
      if ($0 == "") next
      if ($1 != "label" && $1 != "precedence" && $1 != "scopev4" && $1 != "reload") { bad = 1; exit 1 }
    }
    END { exit (bad ? 1 : 0) }
  ' "$1" 2>/dev/null
}

_bk_validate_swappiness_conf() {
  awk '
    {
      sub(/\r$/, "")
      sub(/#.*$/, "")
      gsub(/^[[:space:]]+|[[:space:]]+$/, "")
      if ($0 == "") next
      if ($0 ~ /^vm\.swappiness[[:space:]]*=[[:space:]]*[0-9]+$/) {
        val = $0; sub(/^vm\.swappiness[[:space:]]*=[[:space:]]*/, "", val)
        if (val ~ /^(0|[1-9][0-9]*)$/ && val + 0 >= 0 && val + 0 <= 100) { ok = 1; next }
      }
      bad = 1; exit 1
    }
    END { exit (ok && !bad ? 0 : 1) }
  ' "$1" 2>/dev/null
}

_bk_validate_journald_limit() {
  local f="$1" lim=""
  grep -qE '^[[:space:]]*\[Journal\][[:space:]]*$' "${f}" 2>/dev/null || return 1
  lim="$(_ini_val "${f}" "[Journal]" "SystemMaxUse")"
  [[ -n "${lim}" ]] || return 1
  v_journal_size "${lim}" >/dev/null 2>&1
}

_bk_validate_hosts() {
  local f="$1"
  [[ -s "${f}" ]] || return 1
  if LC_ALL=C grep -qP '[\x00-\x08\x0b\x0c\x0e-\x1f\x7f]' "${f}" 2>/dev/null; then
    return 1
  fi
  if ! LC_ALL=C awk '
    {
      if ($0 ~ /[\001-\010\013\014\016-\037\177]/) { bad = 1; exit 1 }
      sub(/\r$/, "")
      sub(/#.*$/, "")
      if ($0 ~ /^[[:space:]]*$/) next
      if (($1 == "127.0.0.1" || $1 == "::1") && NF >= 2) loop_ok = 1
    }
    END { exit (loop_ok && !bad ? 0 : 1) }
  ' "${f}" 2>/dev/null; then
    return 1
  fi
  return 0
}

_bk_validate_apt_conf() {
  local f="$1"
  [[ -s "${f}" ]] || return 1
  awk '
    {
      sub(/\r$/, "")
      gsub(/^[[:space:]]+|[[:space:]]+$/, "")
      if ($0 == "" || $0 ~ /^#/ || $0 ~ /^\/\//) next
      if ($0 ~ /^(APT|Unattended-Upgrade)::.+;[[:space:]]*$/) { ok = 1; next }
      bad = 1; exit 1
    }
    END { exit (ok && !bad ? 0 : 1) }
  ' "${f}" 2>/dev/null
}

_bk_validate_bbr_conf() {
  local f="$1"
  [[ -s "${f}" ]] || return 1
  awk '
    {
      sub(/\r$/, "")
      sub(/#.*$/, "")
      gsub(/^[[:space:]]+|[[:space:]]+$/, "")
      if ($0 == "") next
      if ($0 ~ /^net\.core\.default_qdisc[[:space:]]*=[[:space:]]*[A-Za-z0-9_-]+$/ ||
          $0 ~ /^net\.ipv4\.tcp_congestion_control[[:space:]]*=[[:space:]]*[A-Za-z0-9_-]+$/) {
        ok = 1; next
      }
      bad = 1; exit 1
    }
    END { exit (ok && !bad ? 0 : 1) }
  ' "${f}" 2>/dev/null
}

_bk_write_restored() {
  local bak_file="$1" live_file="$2" dir tmp=""
  dir="$(dirname "${live_file}")"
  mkdir -p "${dir}" || { die_action "创建目录 ${dir} 失败"; return 1; }
  tmp="$(mktemp "${live_file}.tmp.XXXXXX")" || { die_action "创建临时恢复文件失败"; return 1; }
  if ! cat "${bak_file}" > "${tmp}" || ! chmod 644 "${tmp}" || ! mv -f -- "${tmp}" "${live_file}"; then
    rm -f -- "${tmp}"
    die_action "写入 ${live_file} 失败"
    return 1
  fi
  return 0
}

_bk_rollback_live() {
  local live_file="$1" existed="$2" snap_tmp="$3" rb_tmp=""
  if (( existed )) && [[ -n "${snap_tmp}" && -f "${snap_tmp}" ]]; then
    rb_tmp="$(mktemp "${live_file}.rb.XXXXXX")" || { cp -a "${snap_tmp}" "${live_file}" 2>/dev/null || true; return 0; }
    if cp -a "${snap_tmp}" "${rb_tmp}" && mv -f -- "${rb_tmp}" "${live_file}"; then
      return 0
    fi
    rm -f -- "${rb_tmp}"
    cp -a "${snap_tmp}" "${live_file}" 2>/dev/null || true
  elif (( ! existed )); then
    rm -f -- "${live_file}"
  fi
}

bk_restore_file() {   # bk_restore_file <bak_file>：白名单受控恢复（前置校验 + 备份 + 原子写 + 校验失败自动回滚）
  local bak_file="$1" base canon live_file expected_lim="" existed=0 snap_tmp="" ok=0 i cur_ssh="" newport="" docker_running=0
  if ! bk_is_restorable "${bak_file}"; then
    die_action "该文件不在受控恢复白名单内或非有效常规文件：${bak_file}"
    return 1
  fi
  base="$(basename "${bak_file}")"
  canon="$(_bk_base_name "${bak_file}")"
  live_file="$(bk_target_path "${bak_file}")"

  # ---- 前置检查与静态校验（未写盘、未弹窗确认前拦截） ----
  case "${canon}" in
    01-hardening.conf)
      command -v sshd >/dev/null 2>&1 || { die_action "未检测到 sshd，无法受控恢复 ${base}"; return 1; }
      [[ -s "${bak_file}" ]] || { die_action "备份文件 ${base} 为空，拒绝恢复"; return 1; }
      cur_ssh="$(sshd_port)"
      ;;
    jail.local|99-1804-sshd.local)
      f2b_installed || { die_action "未检测到 fail2ban-client，无法受控恢复 ${base}"; return 1; }
      ;;
    99-limit.conf)
      systemd_present && command -v systemctl >/dev/null 2>&1 \
        || { die_action "未检测到运行中的 systemd，无法受控恢复 ${base}"; return 1; }
      _bk_validate_journald_limit "${bak_file}" \
        || { die_action "备份文件 ${base} 静态校验失败（须含 [Journal] 与合法 SystemMaxUse=）"; return 1; }
      expected_lim="$(_ini_val "${bak_file}" "[Journal]" "SystemMaxUse")"
      ;;
    99-swappiness.conf)
      command -v sysctl >/dev/null 2>&1 || { die_action "未检测到 sysctl，无法受控恢复 ${base}"; return 1; }
      _bk_validate_swappiness_conf "${bak_file}" \
        || { die_action "备份文件 ${base} 静态校验失败（须含合法 vm.swappiness=0..100）"; return 1; }
      ;;
    gai.conf)
      _bk_validate_gai_conf "${bak_file}" \
        || { die_action "备份文件 ${base} 静态校验失败（含非法指令）"; return 1; }
      ;;
    hosts)
      _bk_validate_hosts "${bak_file}" \
        || { die_action "备份文件 ${base} 静态校验失败（须非空、无控制字符且含有效 127.0.0.1/::1 回环条目）"; return 1; }
      ;;
    20auto-upgrades|51unattended-upgrades-1804)
      _bk_validate_apt_conf "${bak_file}" \
        || { die_action "备份文件 ${base} 静态校验失败（须为以分号结尾的合法 APT:: / Unattended-Upgrade:: 语句）"; return 1; }
      ;;
    99-bbr.conf)
      command -v sysctl >/dev/null 2>&1 || { die_action "未检测到 sysctl，无法受控恢复 ${base}"; return 1; }
      _bk_validate_bbr_conf "${bak_file}" \
        || { die_action "备份文件 ${base} 静态校验失败（仅允许标准 default_qdisc / tcp_congestion_control 行）"; return 1; }
      ;;
    daemon.json)
      [[ -s "${bak_file}" ]] && _docker_validate_json_file "${bak_file}" \
        || { die_action "备份文件 ${base} 静态校验失败（须为非空合法 JSON 对象）"; return 1; }
      ;;
  esac

  printf '  备份文件：%s\n  目标路径：%s\n' "${bak_file}" "${live_file}"
  ask_yesno "确认将 ${base} 受控恢复至 ${live_file}（自动备份，校验失败自动回滚）？" n \
    || { log "已取消受控恢复 ${base}"; return 0; }

  # 临时快照用于本次失败即时回滚（避免同秒时间戳碰撞或内容相同复用），同时留档到 BK_ROOT
  if [[ -f "${live_file}" ]]; then
    existed=1
    snap_tmp="$(mktemp)" || { die_action "创建回滚临时快照失败"; return 1; }
    if ! cp -a "${live_file}" "${snap_tmp}"; then
      rm -f -- "${snap_tmp}"
      die_action "保存 ${live_file} 回滚快照失败"
      return 1
    fi
    if ! backup_file "${live_file}" >/dev/null; then
      rm -f -- "${snap_tmp}"
      die_action "恢复前归档备份 ${live_file} 失败，已中止"
      return 1
    fi
  fi

  if ! _bk_write_restored "${bak_file}" "${live_file}"; then
    audit_log "bk_restore" "${live_file}" "fail" "write_failed"
    [[ -n "${snap_tmp}" ]] && rm -f -- "${snap_tmp}"
    return 1
  fi

  # ---- 应用与后置复查，失败自动回滚 ----
  case "${canon}" in
    01-hardening.conf)
      if ! sshd -t >/dev/null 2>&1; then
        _bk_rollback_live "${live_file}" "${existed}" "${snap_tmp}"
        [[ -n "${snap_tmp}" ]] && rm -f -- "${snap_tmp}"
        audit_log "bk_restore" "${live_file}" "rollback" "sshd_t_failed"
        die_action "恢复后的 ${live_file} 语法校验（sshd -t）失败，已自动回滚"
        return 1
      fi
      [[ -n "${snap_tmp}" ]] && rm -f -- "${snap_tmp}"
      audit_log "bk_restore" "${live_file}" "ok" "from=${bak_file}"
      log "已受控恢复 ${live_file} 并通过 sshd -t 校验"

      newport="$(awk '/^[Pp]ort[[:space:]]/ {p=$2} END{print p}' "${live_file}" | tr -d '\r')" || true
      if [[ -n "${newport}" ]]; then
        [[ "${newport}" != "${cur_ssh}" ]] && log "备份文件指定端口 ${newport}（原 sshd 生效端口 ${cur_ssh:-未知}）"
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
        systemctl restart ssh || { die_action "ssh 重启失败；备份在 ${BK_ROOT}/"; return 1; }
        warn "本会话不要断开：立刻新开终端验证登录，通过前别关旧窗口"
      else
        log "未重启，恢复的配置将在下次 sshd 重启时生效"
      fi
      return 0
      ;;
    jail.local|99-1804-sshd.local)
      if fail2ban-client -t >/dev/null 2>&1 && systemctl restart fail2ban >/dev/null 2>&1; then
        for i in $(seq 1 10); do
          if fail2ban-client status sshd >/dev/null 2>&1; then ok=1; break; fi
          sleep 0.5
        done
      fi
      if (( ! ok )); then
        _bk_rollback_live "${live_file}" "${existed}" "${snap_tmp}"
        systemctl restart fail2ban >/dev/null 2>&1 || true
        [[ -n "${snap_tmp}" ]] && rm -f -- "${snap_tmp}"
        audit_log "bk_restore" "${live_file}" "rollback" "fail2ban_check_failed"
        die_action "fail2ban 校验/重启或 sshd jail 复查失败，已自动回滚 ${live_file}"
        return 1
      fi
      ;;
    99-limit.conf)
      if systemctl restart systemd-journald >/dev/null 2>&1 && [[ "$(journald_limit_val)" == "${expected_lim}" ]]; then
        ok=1
      fi
      if (( ! ok )); then
        _bk_rollback_live "${live_file}" "${existed}" "${snap_tmp}"
        systemctl restart systemd-journald >/dev/null 2>&1 || true
        [[ -n "${snap_tmp}" ]] && rm -f -- "${snap_tmp}"
        audit_log "bk_restore" "${live_file}" "rollback" "journald_check_failed"
        die_action "systemd-journald 重启或 SystemMaxUse 复查失败，已自动回滚 ${live_file}"
        return 1
      fi
      ;;
    99-swappiness.conf)
      if sysctl -p "${live_file}" >/dev/null 2>&1; then
        ok=1
      fi
      if (( ! ok )); then
        _bk_rollback_live "${live_file}" "${existed}" "${snap_tmp}"
        (( existed )) && { sysctl -p "${live_file}" >/dev/null 2>&1 || true; }
        [[ -n "${snap_tmp}" ]] && rm -f -- "${snap_tmp}"
        audit_log "bk_restore" "${live_file}" "rollback" "sysctl_failed"
        die_action "sysctl -p ${live_file} 应用失败，已自动回滚 ${live_file}"
        return 1
      fi
      ;;
    gai.conf)
      if [[ -r "${live_file}" ]] && _bk_validate_gai_conf "${live_file}"; then
        ok=1
      fi
      if (( ! ok )); then
        _bk_rollback_live "${live_file}" "${existed}" "${snap_tmp}"
        [[ -n "${snap_tmp}" ]] && rm -f -- "${snap_tmp}"
        audit_log "bk_restore" "${live_file}" "rollback" "gai_check_failed"
        die_action "gai.conf 复查校验失败，已自动回滚 ${live_file}"
        return 1
      fi
      ;;
    hosts)
      if [[ -r "${live_file}" ]] && _bk_validate_hosts "${live_file}"; then
        ok=1
      fi
      if (( ! ok )); then
        _bk_rollback_live "${live_file}" "${existed}" "${snap_tmp}"
        [[ -n "${snap_tmp}" ]] && rm -f -- "${snap_tmp}"
        audit_log "bk_restore" "${live_file}" "rollback" "hosts_check_failed"
        die_action "hosts 复查校验失败，已自动回滚 ${live_file}"
        return 1
      fi
      ;;
    20auto-upgrades|51unattended-upgrades-1804)
      if [[ -r "${live_file}" ]] && _bk_validate_apt_conf "${live_file}"; then
        ok=1
      fi
      if (( ! ok )); then
        _bk_rollback_live "${live_file}" "${existed}" "${snap_tmp}"
        [[ -n "${snap_tmp}" ]] && rm -f -- "${snap_tmp}"
        audit_log "bk_restore" "${live_file}" "rollback" "apt_conf_check_failed"
        die_action "${canon} 复查校验失败，已自动回滚 ${live_file}"
        return 1
      fi
      ;;
    99-bbr.conf)
      if sysctl -p "${live_file}" >/dev/null 2>&1; then
        ok=1
      fi
      if (( ! ok )); then
        _bk_rollback_live "${live_file}" "${existed}" "${snap_tmp}"
        (( existed )) && { sysctl -p "${live_file}" >/dev/null 2>&1 || true; }
        [[ -n "${snap_tmp}" ]] && rm -f -- "${snap_tmp}"
        audit_log "bk_restore" "${live_file}" "rollback" "bbr_sysctl_failed"
        die_action "sysctl -p ${live_file} 应用失败，已自动回滚 ${live_file}"
        return 1
      fi
      ;;
    daemon.json)
      if _docker_validate_json_file "${live_file}"; then
        ok=1
        if command -v systemctl >/dev/null 2>&1 && systemd_present && systemctl is-active --quiet docker 2>/dev/null; then
          docker_running=1
        fi
        if (( docker_running )); then
          if ! systemctl reload docker >/dev/null 2>&1; then
            warn "systemctl reload docker 失败，尝试回退 systemctl restart docker"
            if ! systemctl restart docker >/dev/null 2>&1; then
              ok=0
            fi
          fi
        fi
      fi
      if (( ! ok )); then
        _bk_rollback_live "${live_file}" "${existed}" "${snap_tmp}"
        [[ -n "${snap_tmp}" ]] && rm -f -- "${snap_tmp}"
        audit_log "bk_restore" "${live_file}" "rollback" "docker_daemon_json_failed"
        die_action "daemon.json 校验或 Docker 重载/重启失败，已自动回滚 ${live_file}"
        return 1
      fi
      ;;
  esac

  [[ -n "${snap_tmp}" ]] && rm -f -- "${snap_tmp}"
  audit_log "bk_restore" "${live_file}" "ok" "from=${bak_file}"
  log "已受控恢复 ${live_file} 并通过校验/复查"
  return 0
}

run_backup_browser() {
  local -a dirs=() files=()
  local d f fname fnames dir file i can_restore max_opt
  ui_box_top "备份浏览与受控恢复中心"
  ui_box_end
  mapfile -t dirs < <(bk_list_dirs)
  (( ${#dirs[@]} > 0 )) || { log "暂无有效备份快照（目录 ${BK_ROOT} 不存在或无 YYYYmmdd-HHMMSS 备份）"; return 0; }

  while :; do
    ui_box_top "可用备份快照（新 -> 旧）"
    ui_box_line "${C_D}目录：${BK_ROOT}${C_0}"
    i=1
    for d in "${dirs[@]}"; do
      fnames=""
      while IFS= read -r fname; do [[ -n "${fname}" ]] && fnames+="${fnames:+, }$(basename "${fname}")"; done < <(bk_list_files "${d}")
      ui_box_item "${i}" "$(basename "${d}")  [${fnames:-空目录}]"
      i=$((i + 1))
    done
    ui_box_quit "返回"
    ui_box_end
    ask_menu "选择备份时间戳" "${#dirs[@]}" "返回"
    [[ "${UI_REPLY}" == "0" ]] && return 0
    dir="${dirs[$((UI_REPLY - 1))]}"

    while :; do
      mapfile -t files < <(bk_list_files "${dir}")
      (( ${#files[@]} > 0 )) || { warn "该备份目录为空：$(basename "${dir}")"; break; }
      ui_box_top "备份目录：$(basename "${dir}")"
      i=1
      for f in "${files[@]}"; do ui_box_item "${i}" "$(basename "${f}") -> $(bk_target_path "${f}" || printf '需人工确认目标路径')"; i=$((i + 1)); done
      ui_box_quit "返回快照列表"
      ui_box_end
      ask_menu "选择文件" "${#files[@]}" "返回快照列表"
      [[ "${UI_REPLY}" == "0" ]] && break
      file="${files[$((UI_REPLY - 1))]}"

      while :; do
        can_restore=0
        bk_is_restorable "${file}" && can_restore=1
        ui_box_top "已选文件：$(basename "${file}")"
        ui_box_line "${C_D}${file}${C_0}"
        ui_box_item 1 "与当前系统配置对比（diff -u + 人工恢复命令）"
        ui_box_item 2 "查看备份文件完整内容（+ 人工恢复命令）"
        if (( can_restore )); then
          ui_box_item 3 "受控恢复此配置（自动备份 + 校验失败自动回滚）"
          max_opt=3
        else
          max_opt=2
        fi
        ui_box_quit "返回文件列表"
        ui_box_end
        ask_menu "选择操作" "${max_opt}" "返回文件列表"
        case "${UI_REPLY}" in
          0) break ;;
          1) bk_inspect_file "${file}" "diff" ;;
          2) bk_inspect_file "${file}" "full" ;;
          3) bk_restore_file "${file}" || true ;;
        esac
      done
    done
  done
}

verify_menu() {
  local r_state sshp fw_s st_ssh st_bk
  local -a bk_dirs=()
  while :; do
    fw_refresh; fw_s="$(fw_state)"; sshp="$(sshd_port)"
    mapfile -t bk_dirs < <(bk_list_dirs)
    if [[ -f "${REPORT}" ]]; then r_state="$(ui_badge ok "已存在（$(date -r "${REPORT}" '+%Y-%m-%d %H:%M:%S' 2>/dev/null || printf '时间未知')）")"
    else r_state="$(ui_badge none "尚未生成")"; fi
    [[ -n "${sshp}" ]] && st_ssh="$(ui_badge ok "${sshp}")" || st_ssh="$(ui_badge err "未知")"
    (( ${#bk_dirs[@]} > 0 )) && st_bk="$(ui_badge ok "${#bk_dirs[@]} 份")" || st_bk="$(ui_badge none "0 份")"

    scr_clear
    ui_box_top "终检与报告 / 排障"
    ui_box_sec "当前状态"
    ui_box_kv "报告路径" "${REPORT}"
    ui_box_kv "报告状态" "${r_state}"
    ui_box_kv "SSH 端口" "${st_ssh}"
    ui_box_kv "UFW"      "$(ui_badge_fw "${fw_s}")"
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
    ui_box_item 9 "备份浏览与受控恢复中心"
    ui_box_quit
    ui_box_end
    ask_menu "选择操作" 9
    case "${UI_REPLY}" in
      0) return 0 ;;
      1) act verify_do_run_and_remediate || true ;;
      2) [[ -f "${REPORT}" ]] && ui_pager < "${REPORT}" || warn "报告尚未生成" ;;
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
apt_backup_sources() {
  local f count=0
  while IFS= read -r f; do
    [[ -n "${f}" && -f "${f}" ]] || continue
    if backup_file "${f}" >/dev/null; then
      audit_log "apt_source_backup" "${f}" "ok"
      count=$((count + 1))
    else
      audit_log "apt_source_backup" "${f}" "fail"
      warn "备份 APT 源失败：${f}"
    fi
  done < <(apt_source_files)
  (( count > 0 )) && log "已自动备份 ${count} 个 APT 源配置文件至 ${BK_ROOT}/"
  return 0
}

mirror_execute_linuxmirrors() {
  apt_backup_sources
  exec_linuxmirrors_script "换源" "${LINUXMIRRORS_URL}"
}

mirror_info_menu() {
  local line src_list="" conn_st
  src_list="$(apt_active_sources_summary)"
  conn_st="$(apt_sources_connectivity_summary)"
  scr_clear
  ui_box_top "系统换源（LinuxMirrors 第三方脚本）"
  ui_box_sec "当前软件源与连通性"
  if [[ -n "${src_list}" ]]; then
    while IFS= read -r line; do
      [[ -n "${line}" ]] && ui_box_line "${line}"
    done <<< "${src_list}"
  else
    ui_box_line "${C_D}未检测到生效的软件源条目${C_0}"
  fi
  ui_box_kv "连通状态" "${conn_st}"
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
  local current tz backup_dir i label bak_path
  local -a zones=("Asia/Shanghai" "UTC" "Asia/Tokyo" "Asia/Singapore" "Europe/London" "America/New_York")
  current="$(cur_tz)"
  ui_box_top "修改时区"
  ui_box_kv "当前时区" "${current}"
  ui_box_sec "常用时区"
  for i in "${!zones[@]}"; do
    label="${zones[i]}"; (( i == 0 )) && label+="（推荐）"
    ui_box_item "$((i + 1))" "${label}"
  done
  ui_box_item 7 "自定义时区（输入 IANA 名称，如 America/Los_Angeles）"
  ui_box_quit "取消"
  ui_box_end
  ask_menu "选择时区" 7 "取消"
  [[ "${UI_REPLY}" == "0" ]] && { log "已取消时区修改"; return 0; }
  if [[ "${UI_REPLY}" == "7" ]]; then
    tz="$(ask_input_opt "输入 IANA 时区名称（如 America/Los_Angeles）" v_timezone_opt "取消")" \
      || { die_action "输入中断"; return 1; }
    [[ -n "${tz}" ]] || { log "已取消时区修改"; return 0; }
  else
    tz="${zones[$((UI_REPLY - 1))]}"
  fi
  timezone_valid "${tz}" || { die_action "系统不支持所选时区：${tz}"; return 1; }
  [[ "${tz}" != "${current}" ]] || { log "时区已是 ${tz}，未修改"; return 0; }
  ask_yesno "确认将时区从 ${current} 改为 ${tz}？" n || { log "已取消时区修改"; return 0; }
  bak_path="${LOCALTIME_FILE:-/etc/localtime}"
  backup_dir="$(backup_file "${bak_path}")" || { die_action "备份 ${bak_path} 失败，未修改时区"; return 1; }
  [[ -n "${backup_dir}" && ( -e "${backup_dir}/localtime" || -L "${backup_dir}/localtime" ) ]] \
    || { die_action "未能确认 ${bak_path} 备份，未修改时区"; return 1; }
  timedatectl set-timezone "${tz}" || { audit_log "timezone_set" "${tz}" "fail"; die_action "timedatectl 设置时区失败；原时区为 ${current}，备份位于 ${backup_dir}"; return 1; }
  local prev_tz="${current}"
  current="$(cur_tz)"
  [[ "${current}" == "${tz}" ]] || { audit_log "timezone_set" "${tz}" "fail" "postcheck=${current}"; die_action "时区设置后复查为 ${current}，预期 ${tz}；备份位于 ${backup_dir}"; return 1; }
  audit_log "timezone_set" "${tz}" "ok" "prev=${prev_tz}"
  log "时区已设置为 ${tz}（复查通过）；原值备份位于 ${backup_dir}"
}

hostname_sync_hosts() {
  local new_h="$1" short_h="${1%%.*}" entry
  [[ "${short_h}" != "${new_h}" ]] && entry="127.0.1.1 ${new_h} ${short_h}" || entry="127.0.1.1 ${new_h}"
  {
    if [[ -f "${HOSTS_FILE}" ]]; then
      awk -v entry="${entry}" '
        { sub(/\r$/,""); if (!r && $0 ~ /^[[:space:]]*127\.0\.1\.1([[:space:]]|$)/) { print entry; r=1; next }; print }
        END { if (!r) print entry }
      ' "${HOSTS_FILE}"
    else
      printf '127.0.0.1 localhost\n%s\n' "${entry}"
    fi
  } | atomic_write_file "${HOSTS_FILE}" 644 || return 1
  log "已同步 ${HOSTS_FILE}（${entry}）"
}

hostname_do_set() {
  local cur new_h after
  cur="$(sys_hostname)"
  printf '当前主机名：%s\n' "${cur}"
  new_h="$(ask_input_opt "输入新主机名（RFC 1123，如 vps-01 或 node.example.com）" v_hostname_opt "取消")" \
    || { die_action "输入中断"; return 1; }
  [[ -n "${new_h}" ]] || { log "已取消主机名修改"; return 0; }
  if [[ "${new_h}" == "${cur}" ]]; then
    hosts_has_hostname "${cur}" && { log "主机名已是 ${new_h}，未修改"; return 0; }
    if ask_yesno "主机名已是 ${cur}，但 ${HOSTS_FILE} 缺少映射；现在同步写入 ${HOSTS_FILE}？" y; then
      hostname_sync_hosts "${cur}" || return 1
    else
      log "未修改主机名与 ${HOSTS_FILE}"
    fi
    return 0
  fi
  if cloud_init_overwrites_hostname; then
    warn "检测到 cloud-init 未开启 preserve_hostname: true，重启后主机名可能被云平台重置"
    warn "持久化建议：mkdir -p ${CLOUD_CFG_DIR}/cloud.cfg.d && printf 'preserve_hostname: true\n' > ${CLOUD_CFG_DIR}/cloud.cfg.d/99-preserve-hostname.cfg"
  fi
  ask_yesno "确认将主机名从 ${cur} 改为 ${new_h}（并同步更新 ${HOSTS_FILE}）？" n || { log "已取消主机名修改"; return 0; }

  if command -v hostnamectl >/dev/null 2>&1 && systemd_present; then
    hostnamectl set-hostname "${new_h}" || { audit_log "hostname_set" "${new_h}" "fail"; die_action "hostnamectl set-hostname ${new_h} 失败"; return 1; }
  else
    warn "未检测到运行中的 systemd 或 hostnamectl，使用降级方式更新 ${HOSTNAME_FILE}"
    printf '%s\n' "${new_h}" | atomic_write_file "${HOSTNAME_FILE}" 644 || { audit_log "hostname_set" "${new_h}" "fail" "write_hostname_failed"; return 1; }
    command -v hostname >/dev/null 2>&1 && { hostname "${new_h}" 2>/dev/null || warn "当前环境无法直接调用 hostname 更新运行态（重启后生效）"; }
  fi

  hostname_sync_hosts "${new_h}" || { audit_log "hostname_set" "${new_h}" "fail" "sync_hosts_failed"; return 1; }
  audit_log "hostname_set" "${new_h}" "ok" "prev=${cur}"
  after="$(sys_hostname)"
  [[ "${after}" == "${new_h}" ]] && log "主机名已设置为 ${new_h}（复查通过）" \
    || warn "主机名配置已写入并同步 ${HOSTS_FILE}，但当前探测返回 ${after}（预期 ${new_h}；容器环境或当前会话可能需重连生效）"
  if cloud_init_overwrites_hostname; then
    warn "再次提醒：cloud-init 未开启 preserve_hostname: true，请执行上方命令避免重启后主机名被重置"
  fi
}

ntp_do_repair() {
  local svc="" st_out="" tries=0 rc=0
  if ntp_active; then
    if ntp_synced; then
      log "NTP 时间同步已是 active 且时钟已同步（已满足，未修改）"
    else
      warn "NTP 服务已运行但时钟尚未完成同步"
      st_out="$(LC_ALL=C timedatectl status 2>/dev/null || true)"
      [[ -n "${st_out}" ]] && _print_indented_block "${st_out//$'\r'/}"
      warn "排查建议：核查 UDP 123 出站与上游 NTP 服务器，或容器环境（LXC/OpenVZ）宿主机时钟状态；可等待数秒后重查 timedatectl status"
    fi
    return 0
  fi
  if ! command -v timedatectl >/dev/null 2>&1 || ! command -v systemctl >/dev/null 2>&1 || ! systemd_present; then
    warn "未检测到运行中的 systemd 或 timedatectl，无法通过 systemd 启用 NTP（容器环境通常共享宿主机时钟）"; return 0
  fi

  svc="$(ntp_detect_service)"
  if [[ -n "${svc}" ]]; then
    log "检测到现有时间同步服务：${svc}"
    ask_yesno "确认启用 ${svc} 并开启 NTP 时间同步？" y || { log "已取消 NTP 修复"; return 0; }
    systemctl enable --now "${svc}" || warn "systemctl enable --now ${svc} 返回异常，继续尝试 timedatectl set-ntp true"
    timedatectl set-ntp true 2>/dev/null || rc=$?
    (( rc != 0 )) && [[ "${svc}" == "systemd-timesyncd" ]] && { die_action "启用 NTP 时间同步失败（timedatectl set-ntp true 失败）"; return 1; }
  else
    warn "未检测到已安装的 chrony 或 systemd-timesyncd 服务"
    ask_yesno "是否安装 systemd-timesyncd 并开启 NTP 时间同步？" n || { log "已取消安装，未修改 NTP 配置"; return 0; }
    apt_install_pkgs systemd-timesyncd || { die_action "安装 systemd-timesyncd 失败"; return 1; }
    svc="systemd-timesyncd"
    systemctl enable --now systemd-timesyncd || true
    timedatectl set-ntp true || { die_action "启用 NTP 时间同步失败（timedatectl set-ntp true 失败）"; return 1; }
  fi

  while (( tries < 2 )); do
    if ntp_active; then
      if ntp_synced; then
        log "NTP 时间同步已启用（active，时钟已同步，服务：${svc}）"
      else
        log "NTP 服务已激活（active，服务：${svc}）；时钟同步中"
        warn "若持续未同步，请核查 UDP 123 出站或容器时钟（timedatectl status）"
      fi
      return 0
    fi
    (( tries == 0 )) && sleep 1
    tries=$((tries + 1))
  done

  warn "已尝试启用 NTP（${svc}），但 timedatectl 仍显示 NTP 未 active"
  st_out="$(LC_ALL=C timedatectl status 2>/dev/null || true)"
  [[ -n "${st_out}" ]] && _print_indented_block "${st_out//$'\r'/}"
  warn "可能原因：容器环境（LXC/OpenVZ）禁止修改系统时钟、UDP 123 出站被拦截，或服务尚未同步完成。"
  warn "排查建议：systemctl status ${svc} && timedatectl timesync-status"
  return 1
}

timezone_menu() {
  local current hostn now_str st_host st_tz st_ntp
  while :; do
    hostn="$(sys_hostname)"; current="$(cur_tz)"; now_str="$(sys_clock_now)"
    if [[ "${hostn}" == "不可用" || -z "${hostn}" ]]; then st_host="$(ui_badge warn "${hostn:-不可用}")"
    elif hosts_has_hostname "${hostn}"; then st_host="$(ui_badge ok "${hostn}")"
    else st_host="$(ui_badge warn "${hostn}（hosts 未映射）")"; fi
    [[ "${current}" == "未知" || -z "${current}" ]] && st_tz="$(ui_badge warn "${current:-未知}")" || st_tz="$(ui_badge ok "${current}")"
    if ntp_active && ntp_synced; then
      st_ntp="$(ui_badge ok "active（时钟已同步）")"
    elif ntp_active; then
      st_ntp="$(ui_badge warn "active（时钟尚未同步）")"
    else
      st_ntp="$(ui_badge warn "未 active")"
    fi

    scr_clear
    ui_box_top "主机名、时区与时间同步"
    ui_box_sec "当前状态"
    ui_box_kv "主机名"   "${st_host}"
    ui_box_kv "当前时区" "${st_tz}"
    ui_box_kv "当前时间" "${now_str}"
    ui_box_kv "NTP"      "${st_ntp}"
    ui_box_sec "操作"
    ui_box_item 1 "修改时区（常用预设或自定义 IANA 名称）"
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
      "$(LC_ALL=C free -h 2>/dev/null | awk '/^Mem:/{print $2}')" "${size_mb}"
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

