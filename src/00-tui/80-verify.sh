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
  local in_init=0
  [[ "${1:-}" == "--in-init" ]] && in_init=1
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
    if (( in_init )); then
      warn "安全基线无红灯，存在 ${V_YEL} 项运维告警（通过 ${V_OK} / 红灯 0 / 运维告警 ${V_YEL} / 优化参考 ${V_INFO}）。"
    else
      warn "安全基线无红灯，存在 ${V_YEL} 项运维告警（通过 ${V_OK} / 红灯 0 / 运维告警 ${V_YEL} / 优化参考 ${V_INFO}）。核对报告后在云平台创建最终 Snapshot。"
    fi
  else
    if (( in_init )); then
      log "安全基线全部通过，无红灯、无运维告警（通过 ${V_OK} / 红灯 0 / 运维告警 0 / 优化参考 ${V_INFO}）。"
    else
      log "安全基线全部通过，无红灯、无运维告警（通过 ${V_OK} / 红灯 0 / 运维告警 0 / 优化参考 ${V_INFO}）。核对报告后在云平台创建最终 Snapshot。"
    fi
  fi
}

run_verify() {
  if _ui_can_page; then
    local out="" rc=0
    out="$(_run_verify_body "$@" 2>&1)" || rc=$?
    _v_collect_fix_from_text "${out}"
    ui_page_text "${out}"
    return "${rc}"
  fi
  _run_verify_body "$@"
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

