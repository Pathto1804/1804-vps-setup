# ============ 模块 2：系统更新与基础工具 ============
APT_UPDATED=0

apt_list_has_index() {
  compgen -G "/var/lib/apt/lists/*_Packages*" >/dev/null 2>&1 \
    || compgen -G "/var/lib/apt/lists/*_InRelease" >/dev/null 2>&1 \
    || compgen -G "/var/lib/apt/lists/*_Release" >/dev/null 2>&1
}

apt_install_pkgs() {   # apt_install_pkgs <pkg...>: 缺索引或安装失败时自动刷新索引一次，支持单独运行
  if (( ! APT_UPDATED )) && ! apt_list_has_index; then
    log "检测到本地 apt 索引为空，先刷新索引"
    apt_update_index || return 1
  fi
  if DEBIAN_FRONTEND=noninteractive apt-get install -y -- "$@"; then
    return 0
  fi
  if (( ! APT_UPDATED )); then
    warn "安装失败，尝试先刷新 apt 索引后重试"
    apt_update_index || return 1
    DEBIAN_FRONTEND=noninteractive apt-get install -y -- "$@" && return 0
  fi
  return 1
}

install_missing_base() {
  local miss
  miss="$(missing_pkgs ${BASE})"
  if [[ -z "${miss}" ]]; then
    log "必要包已全部安装（已满足）"
    return 0
  fi
  printf '缺少必要包：%s\n' "${miss}"
  if ! ask_yesno "确认安装以上必要包？" y; then
    log "已取消安装必要包"
    return 1
  fi
  log "安装缺失包：${miss}"
  # shellcheck disable=SC2086
  if ! apt_install_pkgs ${miss}; then
    die_action "安装失败：${miss}（检查网络/源后重试）"
    return 1
  fi
  return 0
}


ua_enable() {
  if ua_enabled; then
    log "自动安全更新：已满足，跳过写入"
  else
    backup_file "${UA_FILE}" >/dev/null || true
    if ! printf 'APT::Periodic::Update-Package-Lists "1";\nAPT::Periodic::Unattended-Upgrade "1";\n' > "${UA_FILE}"; then
      die_action "写入 ${UA_FILE} 失败"
      return 1
    fi
    chmod 644 "${UA_FILE}" || warn "chmod 644 ${UA_FILE} 失败，权限可能不符合预期"
    log "自动安全更新已启用（${UA_FILE}）"
  fi
  systemctl enable --now apt-daily.timer apt-daily-upgrade.timer >/dev/null 2>&1 || \
    warn "apt-daily 定时器启用失败，请手动检查：systemctl status apt-daily.timer"
  return 0
}

maybe_reboot() {
  if [[ ! -f /var/run/reboot-required ]]; then
    log "无需重启"
    return 0
  fi
  warn "检测到需要重启（通常为内核更新）"
  if ask_yesno "现在重启吗？重启后重新登录并继续" y; then
    log "即将重启，重启后重新进入 TUI 继续"
    systemctl reboot || { die_action "重启命令失败，请手动执行 reboot"; return 0; }
    exit 0
  fi
  warn "跳过重启：后续安全基线建立在旧内核上，建议尽快手动重启"
  return 0
}

apt_update_index() {
  log "apt-get update"
  if ! DEBIAN_FRONTEND=noninteractive apt-get update; then
    die_action "apt-get update 失败（检查网络与软件源）"
    return 1
  fi
  APT_UPDATED=1
  return 0
}

apt_full_upgrade() {
  local n
  n="$(apt_pending_count)"
  if [[ "${n}" -eq 0 ]]; then
    log "无待升级/移除项（已满足）"
    return 0
  fi
  log "待处理事务 ${n} 项，执行 full-upgrade"
  if ! DEBIAN_FRONTEND=noninteractive apt-get full-upgrade -y; then
    die_action "full-upgrade 失败（检查磁盘空间与软件源）"
    return 1
  fi
  return 0
}

base_do_update() {
  apt_update_index || return 1
  apt_full_upgrade || return 1
  maybe_reboot
  return 0
}

base_do_extra() {
  local sel miss p
  local -a sel_pkgs=() valid_pkgs=() miss_arr=()
  read -rp "额外工具（空格分隔；none=不装）（回车=默认 ${TOOLS_EXTRA_DEFAULT}）: " sel || die "输入中断"
  sel="${sel:-${TOOLS_EXTRA_DEFAULT}}"
  [[ "${sel}" == "none" ]] && sel=""
  if [[ -z "${sel}" ]]; then
    log "未选择额外工具"
    return 0
  fi
  read -ra sel_pkgs <<< "${sel}"
  for p in "${sel_pkgs[@]}"; do
    [[ -n "${p}" ]] || continue
    if [[ ! "${p}" =~ ^[a-z0-9][a-z0-9+.:-]+$ ]]; then
      die_action "非法包名：${p}"
      return 1
    fi
    valid_pkgs+=("${p}")
  done
  if (( ${#valid_pkgs[@]} == 0 )); then
    log "未选择额外工具"
    return 0
  fi
  miss="$(missing_pkgs "${valid_pkgs[@]}")"
  if [[ -z "${miss}" ]]; then
    log "所选工具已全部安装（已满足）"
    return 0
  fi
  read -ra miss_arr <<< "${miss}"
  log "安装：${miss}"
  if ! apt_install_pkgs "${miss_arr[@]}"; then
    die_action "安装失败：${miss}（检查网络/源后重试）"
    return 1
  fi
  return 0
}

base_do_clean() {
  local sim_out remv_pkgs cache_size j_usage rc=0

  # 1. 孤立包清理：先模拟预览
  sim_out="$(LC_ALL=C DEBIAN_FRONTEND=noninteractive apt-get -s autoremove 2>&1)" || rc=$?
  if (( rc != 0 )); then
    warn "apt-get -s autoremove 预览失败，跳过孤立包清理"
    [[ -n "${sim_out}" ]] && printf '%s\n' "${sim_out}" >&2
  else
    remv_pkgs="$(awk '/^Remv /{print $2}' <<<"${sim_out}" | tr '\n' ' ' | sed 's/ *$//')" || true
    if [[ -z "${remv_pkgs}" ]]; then
      log "无孤立包，无需 autoremove 清理"
    else
      printf '待移除孤立包：%s\n' "${remv_pkgs}"
      if ask_yesno "确认移除以上孤立包（apt-get autoremove -y）？" n; then
        if ! DEBIAN_FRONTEND=noninteractive apt-get autoremove -y; then
          die_action "apt-get autoremove 失败"
          return 1
        fi
        log "已完成孤立包清理"
      else
        log "已跳过孤立包清理"
      fi
    fi
  fi

  # 2. 软件包缓存清理
  cache_size=""
  if [[ -d "${APT_CACHE_DIR}" ]]; then
    cache_size="$(du -sh "${APT_CACHE_DIR}" 2>/dev/null | awk '{print $1}')" || true
  fi
  printf '软件包缓存目录（%s）占用：%s\n' "${APT_CACHE_DIR}" "${cache_size:-未知}"
  if ask_yesno "确认清理 apt 软件包缓存（apt-get clean）？" y; then
    if ! DEBIAN_FRONTEND=noninteractive apt-get clean; then
      die_action "apt-get clean 失败"
      return 1
    fi
    log "已清理 apt 软件包缓存"
  else
    log "已跳过 apt 缓存清理"
  fi

  # 3. 可选 systemd 日志瘦身
  if command -v journalctl >/dev/null 2>&1 && systemd_present; then
    j_usage="$(journalctl --disk-usage 2>/dev/null || true)"
    [[ -n "${j_usage}" ]] && printf '%s\n' "${j_usage}"
    if ask_yesno "是否裁剪 systemd 日志（保留 7 天内且上限 100M）？" n; then
      if ! journalctl --vacuum-time=7d --vacuum-size=100M; then
        die_action "journalctl 日志裁剪失败"
        return 1
      fi
      log "已完成 systemd 日志裁剪"
    else
      log "已跳过 systemd 日志裁剪"
    fi
  else
    log "未检测到运行中的 systemd 或 journalctl，跳过日志裁剪"
  fi
  return 0
}

base_do_journald_limit() {
  local cur_lim cur_use choice new_lim="" conf_dir tmp
  if ! command -v journalctl >/dev/null 2>&1 || ! command -v systemctl >/dev/null 2>&1 || ! systemd_present; then
    warn "未检测到运行中的 systemd 或 journalctl，跳过 journald 日志上限配置"
    return 0
  fi

  cur_lim="$(journald_limit_val)"
  cur_use="$(journald_disk_usage)"
  printf '配置文件：%s\n' "${JOURNALD_LIMIT_CONF}"
  if [[ -n "${cur_lim}" ]]; then
    printf '当前上限：SystemMaxUse=%s（当前占用：%s）\n' "${cur_lim}" "${cur_use}"
  else
    printf '当前上限：未配置（使用系统默认；当前占用：%s）\n' "${cur_use}"
  fi

  ui_item 1 "设为 100M（小盘 VPS 推荐）"
  ui_item 2 "设为 200M"
  ui_item 3 "设为 500M"
  ui_item 4 "自定义上限（如 50M、1G，最低 16M）"
  ui_item 5 "移除上限配置（恢复系统默认）"
  ui_quit "返回系统更新菜单"
  ask_menu "选择日志上限操作" 5 "返回系统更新菜单"
  choice="${UI_REPLY}"
  case "${choice}" in
    0) return 0 ;;
    1) new_lim="100M" ;;
    2) new_lim="200M" ;;
    3) new_lim="500M" ;;
    4)
      new_lim="$(ask_input_opt "输入 SystemMaxUse（如 50M、200M、1G，最低 16M）" v_journal_size_opt "取消")" \
        || { die_action "输入中断"; return 1; }
      if [[ -z "${new_lim}" ]]; then
        log "已取消设置 journald 日志上限"
        return 0
      fi
      new_lim="${new_lim^^}"
      ;;
    5)
      if [[ ! -e "${JOURNALD_LIMIT_CONF}" ]]; then
        log "未找到 ${JOURNALD_LIMIT_CONF}，当前已是系统默认"
        return 0
      fi
      if ! ask_yesno "确认移除 ${JOURNALD_LIMIT_CONF} 并重启 systemd-journald 恢复默认？" n; then
        log "已取消移除"
        return 0
      fi
      backup_file "${JOURNALD_LIMIT_CONF}" >/dev/null || {
        die_action "备份 ${JOURNALD_LIMIT_CONF} 失败，已中止移除"
        return 1
      }
      if ! rm -f -- "${JOURNALD_LIMIT_CONF}"; then
        die_action "移除 ${JOURNALD_LIMIT_CONF} 失败"
        return 1
      fi
      if ! systemctl restart systemd-journald; then
        die_action "重启 systemd-journald 失败；请检查 systemctl status systemd-journald"
        return 1
      fi
      if [[ -n "$(journald_limit_val)" ]]; then
        die_action "移除后复查仍检测到上限配置（${JOURNALD_LIMIT_CONF}）"
        return 1
      fi
      log "已移除 ${JOURNALD_LIMIT_CONF} 并重启 systemd-journald，已恢复系统默认"
      return 0
      ;;
  esac

  if [[ "${cur_lim}" == "${new_lim}" ]]; then
    log "journald 日志上限已是 ${new_lim}（已满足，未改动）"
    return 0
  fi
  if ! ask_yesno "确认将 journald SystemMaxUse 设为 ${new_lim} 并重启 systemd-journald？" y; then
    log "已取消设置 journald 日志上限"
    return 0
  fi

  conf_dir="$(dirname "${JOURNALD_LIMIT_CONF}")"
  if ! mkdir -p "${conf_dir}"; then
    die_action "无法创建目录 ${conf_dir}"
    return 1
  fi
  if [[ -e "${JOURNALD_LIMIT_CONF}" ]]; then
    backup_file "${JOURNALD_LIMIT_CONF}" >/dev/null || {
      die_action "备份 ${JOURNALD_LIMIT_CONF} 失败，已中止写入"
      return 1
    }
  fi

  tmp="${JOURNALD_LIMIT_CONF}.tmp.$$"
  if ! printf '[Journal]\nSystemMaxUse=%s\n' "${new_lim}" > "${tmp}" \
     || ! chmod 644 "${tmp}" \
     || ! mv -f "${tmp}" "${JOURNALD_LIMIT_CONF}"; then
    rm -f -- "${tmp}"
    die_action "写入 ${JOURNALD_LIMIT_CONF} 失败"
    return 1
  fi

  if ! systemctl restart systemd-journald; then
    die_action "重启 systemd-journald 失败；请手动排查：systemctl status systemd-journald"
    return 1
  fi
  if [[ "$(journald_limit_val)" != "${new_lim}" ]]; then
    die_action "写入后复查 ${JOURNALD_LIMIT_CONF} 失败（当前值：$(journald_limit_val)）"
    return 1
  fi
  log "已将 journald SystemMaxUse 设为 ${new_lim}（${JOURNALD_LIMIT_CONF}，当前占用：$(journald_disk_usage)）"
  return 0
}

exec_linuxmirrors_script() {   # exec_linuxmirrors_script <标签> <URL> [额外参数...]
  local label="$1" url="$2"
  shift 2
  local tmp rc=0
  if ! command -v curl >/dev/null 2>&1; then
    warn "缺少 curl 命令，无法自动拉取${label}脚本"
    if ! ask_yesno "现在安装 curl？" y; then
      die_action "已取消（请先安装 curl 或手动执行）"
      return 1
    fi
    apt_update_index || return 1
    if ! DEBIAN_FRONTEND=noninteractive apt-get install -y curl; then
      die_action "安装 curl 失败"
      return 1
    fi
  fi
  tmp="$(mktemp "${TMPDIR:-/tmp}/linuxmirrors.XXXXXX.sh")" || { die_action "创建临时脚本失败"; return 1; }
  log "拉取 ${url}"
  if ! curl -fsSL -o "${tmp}" "${url}" || [[ ! -s "${tmp}" ]]; then
    rm -f -- "${tmp}"
    die_action "下载${label}脚本失败（检查网络或手动执行上方命令）"
    return 1
  fi
  bash "${tmp}" "$@" || rc=$?
  rm -f -- "${tmp}"
  if (( rc != 0 )); then
    die_action "${label}脚本退出异常（exit ${rc}）"
    return 1
  fi
  log "${label}脚本执行完成"
  return 0
}

docker_instructions() {
  printf '  第三方来源：SuperManito 的 LinuxMirrors（%s）\n' "${LINUXMIRRORS_DOCKER_URL}"
  printf '  免责声明：本项目不提供或维护该脚本，也未对当前在线版本完成全量安全审计。\n'
  printf '  只有在你自行审阅并接受以 root 执行第三方代码的风险后才运行。\n'
  printf '  安全提醒：\n'
  printf '    1) 运行前建议先在云平台创建 Snapshot。\n'
  printf '    2) 若脚本询问是否关闭防火墙，必须选否（安装模式已默认附加 --close-firewall false）。\n'
  printf '    3) 将普通用户加入 docker 组等价于授予 root 权限，知情后按需决定。\n'
  printf '  手动参考命令：\n'
  printf '    安装/升级：bash <(curl -fsSL %s) --close-firewall false\n' "${LINUXMIRRORS_DOCKER_URL}"
  printf '    仅换加速： bash <(curl -fsSL %s) --only-registry\n' "${LINUXMIRRORS_DOCKER_URL}"
}

docker_ufw_postcheck() {   # docker_ufw_postcheck <执行前UFW状态> <执行前SSH端口>
  local before_fw="$1" before_ssh="$2" after_fw=""
  [[ "${before_fw}" == "active" ]] || return 0
  fw_refresh
  after_fw="$(fw_state)"
  if [[ "${after_fw}" != "active" ]]; then
    warn "安全告警：执行前 UFW 为 active，执行后变为 ${after_fw}！SSH 端口保护可能已失效。"
    if [[ -n "${before_ssh}" ]]; then
      warn "请立即核查并恢复：ufw allow ${before_ssh}/tcp && ufw enable && ufw status numbered"
    else
      warn "请立即核查并恢复：ufw enable && ufw status numbered"
    fi
    return 1
  fi
  if [[ -n "${before_ssh}" ]] && ! fw_has_rule "${before_ssh}/tcp"; then
    warn "安全告警：UFW 仍为 active，但未检测到当前 SSH 端口 ${before_ssh}/tcp 的放行规则！"
    warn "请立即核查并恢复：ufw allow ${before_ssh}/tcp && ufw status numbered"
    return 1
  fi
  log "UFW 安全复查通过（active，SSH 端口 ${before_ssh:-未知} 规则仍在）"
  return 0
}

docker_status_badge() {
  local d_st="${1:-$(docker_state)}"
  if [[ "${d_st}" == "未安装" ]]; then
    ui_badge none "${d_st}"
  elif [[ "${d_st}" == *"运行中"* ]]; then
    ui_badge ok "${d_st}"
  else
    ui_badge warn "${d_st}"
  fi
}

base_do_docker() {
  local before_fw before_ssh st_ufw st_doc line choice mode_label=""
  local -a extra_args=()
  before_fw="$(fw_state_quick)"
  before_ssh="$(sshd_port)"
  case "${before_fw}" in
    active) st_ufw="$(ui_badge ok "active")" ;;
    未安装) st_ufw="$(ui_badge none "未安装")" ;;
    *)      st_ufw="$(ui_badge warn "${before_fw}")" ;;
  esac
  st_doc="$(docker_status_badge)"

  scr_clear
  ui_box_top "安装 / 配置 Docker（LinuxMirrors 第三方脚本）"
  ui_box_sec "当前状态"
  ui_box_kv "Docker" "${st_doc}"
  ui_box_kv "UFW"    "${st_ufw}"
  ui_box_sec "来源、免责声明与安全提醒"
  while IFS= read -r line; do
    ui_box_line "${line#  }"
  done < <(docker_instructions)
  ui_box_sec "执行方式"
  ui_box_item 1 "安装 / 升级 Docker Engine（自动附加 --close-firewall false）"
  ui_box_item 2 "仅配置 / 更换 Docker 镜像加速器（--only-registry）"
  ui_box_quit "返回系统更新菜单"
  ui_box_end
  ask_menu "选择操作" 2 "返回系统更新菜单"
  choice="${UI_REPLY}"
  case "${choice}" in
    0)
      log "已取消 Docker 操作"
      return 0
      ;;
    1)
      mode_label="Docker 安装"
      extra_args=("--close-firewall" "false")
      ;;
    2)
      mode_label="Docker 镜像加速配置"
      extra_args=("--only-registry")
      ;;
  esac

  if ! ask_yesno "已阅读以上免责声明并自愿承担风险，是否立即执行${mode_label}？" n; then
    log "未自动执行；如需手动运行可复制上方命令"
    return 0
  fi

  if ! exec_linuxmirrors_script "${mode_label}" "${LINUXMIRRORS_DOCKER_URL}" "${extra_args[@]}"; then
    warn "若因上游脚本参数变更导致失败，可手动执行：bash <(curl -fsSL ${LINUXMIRRORS_DOCKER_URL})（交互中务必选不关闭防火墙）"
    docker_ufw_postcheck "${before_fw}" "${before_ssh}" || true
    return 1
  fi

  docker_ufw_postcheck "${before_fw}" "${before_ssh}" || return 1
  log "Docker 当前状态：$(docker_state)"
  return 0
}

base_menu() {
  local n miss all_miss extra_state ok_m no_m st_pend st_miss st_ua st_reb j_lim j_use st_jrn st_doc
  while :; do
    n="$(apt_pending_count)"
    # shellcheck disable=SC2086
    all_miss=" $(missing_pkgs ${BASE} ${TOOLS_EXTRA_DEFAULT}) "
    miss=""
    extra_state=""
    if (( UI_UTF8 )); then ok_m="✓"; no_m="✗"; else ok_m="+"; no_m="-"; fi
    local p
    for p in ${BASE}; do
      [[ "${all_miss}" == *" ${p} "* ]] && miss+="${p} "
    done
    miss="${miss% }"
    for p in ${TOOLS_EXTRA_DEFAULT}; do
      if [[ "${all_miss}" == *" ${p} "* ]]; then extra_state+="${p}${no_m} "; else extra_state+="${p}${ok_m} "; fi
    done
    if [[ "${n}" -eq 0 ]]; then st_pend="$(ui_badge ok "无（已是最新）")"
    else st_pend="$(ui_badge warn "${n} 项待升级/移除")"; fi
    if [[ -z "${miss}" ]]; then st_miss="$(ui_badge ok "齐全")"
    else st_miss="$(ui_badge warn "缺：${miss}")"; fi
    if ua_enabled; then st_ua="$(ui_badge ok "已启用")"
    else st_ua="$(ui_badge none "未启用")"; fi
    if [[ -f /var/run/reboot-required ]]; then st_reb="$(ui_badge warn "需要重启")"
    else st_reb="$(ui_badge ok "无")"; fi
    if ! command -v journalctl >/dev/null 2>&1 || ! systemd_present; then
      st_jrn="$(ui_badge none "非 systemd 环境")"
    else
      j_lim="$(journald_limit_val)"
      j_use="$(journald_disk_usage)"
      if [[ -n "${j_lim}" ]]; then
        st_jrn="$(ui_badge ok "SystemMaxUse=${j_lim}（占用 ${j_use}）")"
      else
        st_jrn="$(ui_badge none "未限制（占用 ${j_use}）")"
      fi
    fi
    st_doc="$(docker_status_badge)"

    scr_clear
    ui_box_top "系统更新与基础工具"
    ui_box_sec "当前状态"
    ui_box_kv "待处理"   "${st_pend}"
    ui_box_kv "必要包"   "${st_miss}"
    ui_box_kv "可选工具" "${extra_state:-$(ui_badge none "无")}"
    ui_box_kv "自动更新" "${st_ua}"
    ui_box_kv "日志上限" "${st_jrn}"
    ui_box_kv "Docker"   "${st_doc}"
    ui_box_kv "重启标记" "${st_reb}"
    ui_box_sec "操作"
    ui_box_item 1 "刷新索引并升级系统"
    ui_box_item 2 "补齐必要包"
    ui_box_item 3 "选择并安装可选工具"
    ui_box_item 4 "启用自动安全更新"
    ui_box_item 5 "系统安全清理"
    ui_box_item 6 "配置 systemd-journald 日志上限"
    ui_box_item 7 "安装 / 配置 Docker（LinuxMirrors 第三方脚本）"
    ui_box_quit
    ui_box_end
    ask_menu "选择操作" 7
    case "${UI_REPLY}" in
      0) return 0 ;;
      1) act base_do_update ;;
      2) act install_missing_base ;;
      3) act base_do_extra ;;
      4) act ua_enable ;;
      5) act base_do_clean ;;
      6) act base_do_journald_limit || true ;;
      7) act base_do_docker || true ;;
    esac
    page_wait "按回车返回系统更新菜单…"
  done
}

