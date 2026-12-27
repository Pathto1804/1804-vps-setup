# ============ 模块 2：系统更新与基础工具 ============
APT_UPDATED=0
# 进程内轻量缓存待升级包计数（绝不落盘；写包操作或手动刷新后失效）
APT_PENDING_CACHE=""
APT_PENDING_CACHED=0

apt_pending_invalidate() {
  APT_PENDING_CACHE=""
  APT_PENDING_CACHED=0
}

apt_pending_cached() {
  if (( ! APT_PENDING_CACHED )) || [[ ! "${APT_PENDING_CACHE}" =~ ^[0-9]+$ ]]; then
    APT_PENDING_CACHE="$(apt_pending_count)"
    APT_PENDING_CACHED=1
  fi
  printf '%s' "${APT_PENDING_CACHE}"
}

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
  if apt_run install -y -- "$@"; then
    return 0
  fi
  if (( ! APT_UPDATED )); then
    warn "安装失败，尝试先刷新 apt 索引后重试"
    apt_update_index || return 1
    apt_run install -y -- "$@" && return 0
  fi
  return 1
}

install_missing_base() {
  local miss
  miss="$(missing_pkgs ${BASE})"
  [[ -n "${miss}" ]] || { ui_ok "必要包已全部安装（已满足）"; return 0; }
  printf '  缺少必要包：%s\n\n' "${miss}"
  ask_yesno "确认安装以上必要包？" y || { log "已取消安装必要包"; return 1; }
  log "安装缺失包：${miss}"
  # shellcheck disable=SC2086
  apt_install_pkgs ${miss} || { die_action "安装失败：${miss}（检查网络/源后重试）"; return 1; }
  apt_pending_invalidate
}

ua_configure_cleanup() {
  local cf
  cf="$(ua_clean_file_path)"
  if ua_cleanup_enabled; then
    ui_ok "自动更新旧内核与无用依赖清理：已满足，跳过写入"
    return 0
  fi
  if ! ask_yesno "同时开启自动更新旧内核与无用依赖清理（写入独立片段 ${cf}）？" y; then
    ui_info "已跳过旧内核与无用依赖自动清理配置"
    return 0
  fi
  printf 'Unattended-Upgrade::Remove-Unused-Kernel-Packages "true";\nUnattended-Upgrade::Remove-Unused-Dependencies "true";\n' \
    | atomic_write_file "${cf}" 644 || return 1
  if ua_cleanup_enabled; then
    ui_ok "已启用自动更新旧内核与无用依赖清理（${cf}）"
  else
    warn "写入 ${cf} 后复查未通过，请手动检查"
    return 1
  fi
}

ua_enable() {
  if ua_enabled; then
    ui_ok "自动安全更新：已满足，跳过写入"
  else
    printf 'APT::Periodic::Update-Package-Lists "1";\nAPT::Periodic::Unattended-Upgrade "1";\n' \
      | atomic_write_file "${UA_FILE}" 644 || return 1
    ui_ok "自动安全更新已启用（${UA_FILE}）"
  fi
  systemctl enable --now apt-daily.timer apt-daily-upgrade.timer >/dev/null 2>&1 || \
    warn "apt-daily 定时器启用失败，请手动检查：systemctl status apt-daily.timer"
  ua_configure_cleanup || warn "旧内核与无用依赖清理配置未完成（可稍后在主菜单 2 项 4 重试）"
}

maybe_reboot() {
  [[ -f /var/run/reboot-required ]] || { ui_ok "无需重启"; return 0; }
  warn "检测到需要重启（通常为内核更新）"
  if ask_yesno "现在重启吗？重启后重新登录并继续" y; then
    log "即将重启。重连后请以 root 执行以下命令续跑（进入主菜单 [0] 会按原生状态自动跳过已完成步骤）："
    if [[ "${SCRIPT_RUN_MODE:-raw}" == "local" && -n "${SCRIPT_RUN_PATH:-}" ]]; then
      printf '  sudo -i\n  bash %q\n' "${SCRIPT_RUN_PATH}"
      printf '  （备用 raw 命令：bash <(curl -fsSL %s)）\n' "${SCRIPT_RAW_URL}"
    else
      printf '  sudo -i\n  bash <(curl -fsSL %s)\n' "${SCRIPT_RAW_URL}"
      printf '  （若使用镜像加速或指定 tag 版本，请沿用原拉取命令）\n'
    fi
    systemctl reboot || { die_action "重启命令失败，请手动执行 reboot"; return 0; }
    exit 0
  fi
  warn "跳过重启：后续安全基线建立在旧内核上，建议尽快手动重启"
}

apt_full_upgrade() {
  local n
  n="$(apt_pending_count)"
  [[ "${n}" -eq 0 ]] && { ui_ok "无待升级/移除项（已满足）"; return 0; }
  log "待处理事务 ${n} 项，执行 full-upgrade"
  apt_run full-upgrade -y || { die_action "full-upgrade 失败（检查磁盘空间与软件源）"; return 1; }
  apt_pending_invalidate
}

base_do_update() {
  apt_update_index || return 1
  apt_full_upgrade || return 1
  maybe_reboot
}

base_do_extra() {
  local sel miss tok op pkg existing dup has_mod=0 has_plain=0 skip_if_default_installed=0
  local -a sel_pkgs=() valid_pkgs=() next_pkgs=() miss_arr=()
  case "${1:-}" in
    "") ;;
    --skip-if-default-installed) skip_if_default_installed=1 ;;
    *) die_action "base_do_extra 未知参数：$1"; return 1 ;;
  esac
  if (( skip_if_default_installed )); then
    # shellcheck disable=SC2086
    miss="$(missing_pkgs ${TOOLS_EXTRA_DEFAULT})"
    if [[ -z "${miss}" ]]; then
      ui_ok "默认额外工具已全部安装（已满足；如需增装其他工具可在主菜单 2 项 3 操作）"
      return 0
    fi
    printf '  默认额外工具待补齐：%s\n' "${miss}"
  fi
  printf '  默认额外工具：%s\n' "${TOOLS_EXTRA_DEFAULT}"
  printf '  用法：空格分隔；支持 +包名/-包名 基于默认增减；输入 none 跳过\n'
  read -rp "选择额外工具（回车=默认清单）: " sel || die "输入中断"
  sel="${sel:-${TOOLS_EXTRA_DEFAULT}}"
  [[ "${sel}" == "none" ]] && sel=""
  [[ -n "${sel}" ]] || { log "未选择额外工具"; return 0; }
  read -ra sel_pkgs <<< "${sel}"
  for tok in "${sel_pkgs[@]}"; do
    [[ -n "${tok}" ]] || continue
    if [[ "${tok}" == +* || "${tok}" == -* ]]; then has_mod=1; else has_plain=1; fi
  done
  if (( has_mod && has_plain )); then
    die_action "增减模式（+包名/-包名）不能与普通包名混用，请统一使用前缀或提供完整列表"
    return 1
  fi
  if (( has_mod )); then
    read -ra valid_pkgs <<< "${TOOLS_EXTRA_DEFAULT}"
    for tok in "${sel_pkgs[@]}"; do
      [[ -n "${tok}" ]] || continue
      op="${tok:0:1}"
      pkg="${tok:1}"
      [[ "${pkg}" =~ ^[a-z0-9][a-z0-9+.:-]+$ ]] || { die_action "非法包名：${pkg}"; return 1; }
      if [[ "${op}" == "+" ]]; then
        dup=0
        for existing in "${valid_pkgs[@]}"; do
          if [[ "${existing}" == "${pkg}" ]]; then dup=1; break; fi
        done
        (( dup )) || valid_pkgs+=("${pkg}")
      else
        next_pkgs=()
        for existing in "${valid_pkgs[@]}"; do
          [[ "${existing}" == "${pkg}" ]] || next_pkgs+=("${existing}")
        done
        valid_pkgs=()
        if (( ${#next_pkgs[@]} > 0 )); then valid_pkgs=("${next_pkgs[@]}"); fi
      fi
    done
  else
    for tok in "${sel_pkgs[@]}"; do
      [[ -n "${tok}" ]] || continue
      [[ "${tok}" =~ ^[a-z0-9][a-z0-9+.:-]+$ ]] || { die_action "非法包名：${tok}"; return 1; }
      valid_pkgs+=("${tok}")
    done
  fi
  (( ${#valid_pkgs[@]} > 0 )) || { log "未选择额外工具，已跳过"; return 0; }
  miss="$(missing_pkgs "${valid_pkgs[@]}")"
  [[ -n "${miss}" ]] || { log "所选工具已全部安装（已满足）"; return 0; }
  read -ra miss_arr <<< "${miss}"
  log "安装：${miss}"
  apt_install_pkgs "${miss_arr[@]}" || { die_action "安装失败：${miss}（检查网络/源后重试）"; return 1; }
  apt_pending_invalidate
}

base_do_clean() {
  local sim_out remv_pkgs cache_size="" j_usage rc=0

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
        apt_run autoremove -y || { die_action "apt-get autoremove 失败"; return 1; }
        apt_pending_invalidate
        log "已完成孤立包清理"
      else
        log "已跳过孤立包清理"
      fi
    fi
  fi

  [[ -d "${APT_CACHE_DIR}" ]] && cache_size="$(du -sh "${APT_CACHE_DIR}" 2>/dev/null | awk '{print $1}')" || true
  printf '软件包缓存目录（%s）占用：%s\n' "${APT_CACHE_DIR}" "${cache_size:-未知}"
  if ask_yesno "确认清理 apt 软件包缓存（apt-get clean）？" y; then
    apt_run clean || { die_action "apt-get clean 失败"; return 1; }
    apt_pending_invalidate
    log "已清理 apt 软件包缓存"
  else
    log "已跳过 apt 缓存清理"
  fi

  if command -v journalctl >/dev/null 2>&1 && systemd_present; then
    j_usage="$(journalctl --disk-usage 2>/dev/null || true)"
    [[ -n "${j_usage}" ]] && printf '%s\n' "${j_usage}"
    if ask_yesno "是否裁剪 systemd 日志（保留 7 天内且上限 100M）？" n; then
      journalctl --vacuum-time=7d --vacuum-size=100M || { die_action "journalctl 日志裁剪失败"; return 1; }
      log "已完成 systemd 日志裁剪"
    else
      log "已跳过 systemd 日志裁剪"
    fi
  else
    log "未检测到运行中的 systemd 或 journalctl，跳过日志裁剪"
  fi
}

base_do_journald_limit() {
  local cur_lim cur_use new_lim="" want=""
  if ! command -v journalctl >/dev/null 2>&1 || ! command -v systemctl >/dev/null 2>&1 || ! systemd_present; then
    warn "未检测到运行中的 systemd 或 journalctl，跳过 journald 日志上限配置"; return 0
  fi

  cur_lim="$(journald_limit_val)"; cur_use="$(journald_disk_usage)"
  ui_box_top "systemd-journald 日志上限"
  ui_box_sec "当前状态"
  ui_box_kv "配置文件" "${JOURNALD_LIMIT_CONF}"
  if [[ -n "${cur_lim}" ]]; then
    ui_box_kv "当前上限" "SystemMaxUse=${cur_lim}（当前占用：${cur_use}）"
  else
    ui_box_kv "当前上限" "未配置（系统默认；当前占用：${cur_use}）"
  fi
  ui_box_sec "操作"
  ui_box_item 1 "设为 100M（小盘 VPS 推荐）"
  ui_box_item 2 "设为 200M"
  ui_box_item 3 "设为 500M"
  ui_box_item 4 "自定义上限（如 50M、1G，最低 16M）"
  ui_box_item 5 "移除上限配置（恢复系统默认）"
  ui_box_quit "返回系统更新菜单"
  ui_box_end
  ask_menu "选择日志上限操作" 5 "返回系统更新菜单"
  case "${UI_REPLY}" in
    0) return 0 ;;
    1) new_lim="100M" ;;
    2) new_lim="200M" ;;
    3) new_lim="500M" ;;
    4)
      new_lim="$(ask_input_opt "输入 SystemMaxUse（如 50M、200M、1G，最低 16M）" v_journal_size_opt "取消")" \
        || { die_action "输入中断"; return 1; }
      [[ -n "${new_lim}" ]] || { log "已取消设置 journald 日志上限"; return 0; }
      new_lim="${new_lim^^}"
      ;;
    5)
      [[ -e "${JOURNALD_LIMIT_CONF}" ]] || { log "未找到 ${JOURNALD_LIMIT_CONF}，当前已是系统默认"; return 0; }
      ask_yesno "确认移除 ${JOURNALD_LIMIT_CONF} 并重启 systemd-journald 恢复默认？" n || { log "已取消移除"; return 0; }
      backup_file "${JOURNALD_LIMIT_CONF}" >/dev/null || { audit_log "journald_limit_remove" "${JOURNALD_LIMIT_CONF}" "fail" "backup_failed"; die_action "备份 ${JOURNALD_LIMIT_CONF} 失败，已中止移除"; return 1; }
      rm -f -- "${JOURNALD_LIMIT_CONF}" || { audit_log "journald_limit_remove" "${JOURNALD_LIMIT_CONF}" "fail" "rm_failed"; die_action "移除 ${JOURNALD_LIMIT_CONF} 失败"; return 1; }
      ;;
  esac

  if [[ -n "${new_lim}" ]]; then
    [[ "${cur_lim}" != "${new_lim}" ]] || { log "journald 日志上限已是 ${new_lim}（已满足，未改动）"; return 0; }
    ask_yesno "确认将 journald SystemMaxUse 设为 ${new_lim} 并重启 systemd-journald？" y || { log "已取消设置 journald 日志上限"; return 0; }
    printf '[Journal]\nSystemMaxUse=%s\n' "${new_lim}" | atomic_write_file "${JOURNALD_LIMIT_CONF}" 644 || return 1
    want="${new_lim}"
  fi

  systemctl restart systemd-journald || { [[ -z "${want}" ]] && audit_log "journald_limit_remove" "${JOURNALD_LIMIT_CONF}" "fail" "restart_failed"; die_action "重启 systemd-journald 失败；请手动排查：systemctl status systemd-journald"; return 1; }
  local post_lim; post_lim="$(journald_limit_val)"
  [[ "${post_lim}" == "${want}" ]] || { [[ -z "${want}" ]] && audit_log "journald_limit_remove" "${JOURNALD_LIMIT_CONF}" "fail" "postcheck=${post_lim}"; die_action "复查 ${JOURNALD_LIMIT_CONF} 失败（当前值：${post_lim}）"; return 1; }
  if [[ -n "${want}" ]]; then
    log "已将 journald SystemMaxUse 设为 ${want}（${JOURNALD_LIMIT_CONF}，当前占用：$(journald_disk_usage)）"
  else
    audit_log "journald_limit_remove" "${JOURNALD_LIMIT_CONF}" "ok"
    log "已移除 ${JOURNALD_LIMIT_CONF} 并重启 systemd-journald，已恢复系统默认"
  fi
}

base_do_journald_init() {
  local cur_lim post_lim
  if ! command -v journalctl >/dev/null 2>&1 || ! command -v systemctl >/dev/null 2>&1 || ! systemd_present; then
    warn "未检测到运行中的 systemd 或 journalctl，跳过 journald 日志上限配置"; return 0
  fi
  cur_lim="$(journald_limit_val)"
  if [[ -n "${cur_lim}" ]]; then
    ui_ok "journald 日志上限：SystemMaxUse=${cur_lim}（已满足，跳过）"
    return 0
  fi
  if ! ask_yesno "配置 systemd-journald 日志上限为 100M（小盘 VPS 推荐）？" y; then
    ui_info "已跳过 journald 日志上限配置（可随时在主菜单 2 项 6 配置）"
    return 0
  fi
  printf '[Journal]\nSystemMaxUse=100M\n' | atomic_write_file "${JOURNALD_LIMIT_CONF}" 644 || return 1
  systemctl restart systemd-journald || { warn "重启 systemd-journald 失败；请手动排查：systemctl status systemd-journald"; return 1; }
  post_lim="$(journald_limit_val)"
  [[ "${post_lim}" == "100M" ]] || { warn "复查 ${JOURNALD_LIMIT_CONF} 失败（当前值：${post_lim:-空}）"; return 1; }
  ui_ok "已将 journald SystemMaxUse 设为 100M（${JOURNALD_LIMIT_CONF}，当前占用：$(journald_disk_usage)）"
}

docker_instructions() {
  cat <<EOF
  方式 1/2（国内推荐）：SuperManito 的 LinuxMirrors（${LINUXMIRRORS_DOCKER_URL}）
    免责声明：本项目不提供或维护该脚本，也未对当前在线版本完成全量安全审计。
    只有在你自行审阅并接受以 root 执行第三方代码的风险后才运行。
  方式 3（海外推荐）：Docker 官方 APT 仓库（${DOCKER_DOWNLOAD_BASE}/<distro>）
    零第三方脚本：下载官方 GPG 公钥 + 写入标准 APT 源 + apt-get 安装官方套件。
  方式 4：配置容器默认日志轮转上限（${DOCKER_DAEMON_JSON}），防止日志撑爆根分区。
  安全提醒：
    1) 运行前建议先在云平台创建 Snapshot。
    2) 使用 LinuxMirrors 时若询问是否关闭防火墙，必须选否（已默认附加 --close-firewall false）。
    3) 将普通用户加入 docker 组等价于授予 root 权限，知情后按需决定。
    4) Docker 默认直接操作 iptables/nftables 规则，容器 -p 8080:80 映射会绕过 UFW 直接暴露公网；仅限本机访问的服务务必绑定回环（如 -p 127.0.0.1:8080:80）。
  LinuxMirrors 手动参考命令：
    安装/升级：bash <(curl -fsSL ${LINUXMIRRORS_DOCKER_URL}) --close-firewall false
    仅换加速： bash <(curl -fsSL ${LINUXMIRRORS_DOCKER_URL}) --only-registry
EOF
}

v_docker_max_size_opt() {
  [[ -z "$1" ]] && return 0
  [[ "$1" =~ ^[1-9][0-9]*[kKmMgG]$ ]] || {
    printf 'max-size 格式须为正整数加 k/m/g（如 10m、50m、1g）\n' >&2
    return 1
  }
  return 0
}

v_docker_max_file_opt() {
  [[ -z "$1" ]] && return 0
  [[ "$1" =~ ^[1-9][0-9]*$ ]] && (( 10#$1 >= 1 && 10#$1 <= 20 )) || {
    printf 'max-file 须为 1-20 之间的正整数\n' >&2
    return 1
  }
  return 0
}

_docker_validate_json_file() {   # _docker_validate_json_file <file>：有 jq/python3 时校验合法 JSON 对象
  local f="$1"
  [[ -r "${f}" ]] || return 1
  if command -v jq >/dev/null 2>&1; then
    jq -e 'type == "object"' "${f}" >/dev/null 2>&1
    return $?
  elif command -v python3 >/dev/null 2>&1; then
    python3 -c '
import json, sys
with open(sys.argv[1], "r", encoding="utf-8") as fh:
    data = json.load(fh)
sys.exit(0 if isinstance(data, dict) else 1)
' "${f}" >/dev/null 2>&1
    return $?
  fi
  return 0
}

_docker_rollback_daemon_json() {
  local existed="$1" snap_tmp="$2" rb_tmp=""
  if (( existed )) && [[ -n "${snap_tmp}" && -f "${snap_tmp}" ]]; then
    rb_tmp="$(mktemp "${DOCKER_DAEMON_JSON}.rb.XXXXXX")" || { cp -a -- "${snap_tmp}" "${DOCKER_DAEMON_JSON}" 2>/dev/null || true; return 0; }
    if cp -a -- "${snap_tmp}" "${rb_tmp}" && mv -f -- "${rb_tmp}" "${DOCKER_DAEMON_JSON}"; then
      return 0
    fi
    rm -f -- "${rb_tmp}"
    cp -a -- "${snap_tmp}" "${DOCKER_DAEMON_JSON}" 2>/dev/null || true
  else
    rm -f -- "${DOCKER_DAEMON_JSON}"
  fi
}

docker_install_official() {
  local id="" arch="" codename="" before_fw before_ssh keyring_dir="" gpg_url="" tmp="" miss=""
  local -a pkgs=(docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin)
  local -a miss_arr=()

  id="$(_os_release_val ID)"
  id="${id,,}"
  case "${id}" in
    debian|ubuntu) ;;
    *)
      die_action "Docker 官方 APT 仓库仅支持 Debian/Ubuntu，当前识别为：${id:-未知}"
      return 1
      ;;
  esac
  if command -v dpkg >/dev/null 2>&1; then
    arch="$(dpkg --print-architecture 2>/dev/null | tr -d '[:space:]\r')" || true
  fi
  [[ -n "${arch}" ]] || { die_action "无法通过 dpkg --print-architecture 解析系统架构"; return 1; }
  codename="$(_os_release_val VERSION_CODENAME)"
  codename="${codename//[[:space:]]/}"
  [[ -n "${codename}" ]] || { die_action "无法从 ${OS_RELEASE_FILE:-/etc/os-release} 解析 VERSION_CODENAME"; return 1; }

  gpg_url="${DOCKER_DOWNLOAD_BASE}/${id}/gpg"
  printf '  官方 APT 源： %s/%s (%s %s stable)\n' "${DOCKER_DOWNLOAD_BASE}" "${id}" "${arch}" "${codename}"
  printf '  GPG 公钥落点：%s\n' "${DOCKER_KEYRING}"
  printf '  APT 源落点：  %s\n' "${DOCKER_APT_LIST}"
  printf '  将安装包：    %s\n' "${pkgs[*]}"
  warn "安全提醒：将普通用户加入 docker 组等价 root；容器 -p 映射默认绕过 UFW 暴露公网，仅本机访问请绑 127.0.0.1。"
  ask_yesno "确认添加 Docker 官方 APT 仓库并安装以上官方套件？" n || { log "已取消 Docker 官方仓库安装"; return 0; }

  before_fw="$(fw_state_quick)"; before_ssh="$(sshd_port)"

  miss="$(missing_pkgs ca-certificates curl)"
  if [[ -n "${miss}" ]]; then
    read -ra miss_arr <<< "${miss}"
    log "按需安装前置依赖：${miss}"
    apt_install_pkgs "${miss_arr[@]}" || { audit_log "docker_install_official" "${DOCKER_APT_LIST}" "fail" "prereq_install_failed"; die_action "安装前置依赖（${miss}）失败"; return 1; }
  fi

  keyring_dir="$(dirname -- "${DOCKER_KEYRING}")"
  { mkdir -p -- "${keyring_dir}" && chmod 0755 -- "${keyring_dir}"; } || {
    audit_log "docker_install_official" "${DOCKER_KEYRING}" "fail" "keyring_dir_failed"
    die_action "创建 GPG 目录 ${keyring_dir} 失败"
    return 1
  }
  tmp="$(mktemp "${keyring_dir}/.docker-gpg.XXXXXX")" || {
    audit_log "docker_install_official" "${DOCKER_KEYRING}" "fail" "mktemp_failed"
    die_action "创建临时 GPG 公钥文件失败"
    return 1
  }
  log "下载 Docker 官方 GPG 公钥：${gpg_url}"
  if ! curl -fsSL --connect-timeout 15 --max-time 60 -o "${tmp}" "${gpg_url}" || [[ ! -s "${tmp}" ]]; then
    rm -f -- "${tmp}"
    audit_log "docker_install_official" "${DOCKER_KEYRING}" "fail" "gpg_download_failed"
    die_action "下载 Docker 官方 GPG 公钥失败或内容为空（${gpg_url}）"
    return 1
  fi
  if [[ -e "${DOCKER_KEYRING}" ]]; then
    if ! backup_file "${DOCKER_KEYRING}" >/dev/null; then
      rm -f -- "${tmp}"
      audit_log "docker_install_official" "${DOCKER_KEYRING}" "fail" "keyring_backup_failed"
      die_action "备份 ${DOCKER_KEYRING} 失败，已中止"
      return 1
    fi
  fi
  if ! chmod a+r -- "${tmp}" || ! mv -f -- "${tmp}" "${DOCKER_KEYRING}"; then
    rm -f -- "${tmp}"
    audit_log "docker_install_official" "${DOCKER_KEYRING}" "fail" "keyring_write_failed"
    die_action "原子写入 ${DOCKER_KEYRING} 失败"
    return 1
  fi
  audit_log "docker_keyring_write" "${DOCKER_KEYRING}" "ok"

  printf 'deb [arch=%s signed-by=%s] %s/%s %s stable\n' \
    "${arch}" "${DOCKER_KEYRING}" "${DOCKER_DOWNLOAD_BASE}" "${id}" "${codename}" \
    | atomic_write_file "${DOCKER_APT_LIST}" 644 || {
      audit_log "docker_install_official" "${DOCKER_APT_LIST}" "fail" "list_write_failed"
      return 1
    }

  apt_update_index || { audit_log "docker_install_official" "${DOCKER_APT_LIST}" "fail" "apt_update_failed"; return 1; }
  if ! apt_run install -y "${pkgs[@]}"; then
    audit_log "docker_install_official" "${DOCKER_APT_LIST}" "fail" "apt_install_failed"
    die_action "通过 Docker 官方源安装套件失败（检查网络/仓库配置）"
    return 1
  fi
  apt_pending_invalidate

  if command -v systemctl >/dev/null 2>&1 && systemd_present; then
    systemctl enable --now docker >/dev/null 2>&1 || warn "systemctl enable --now docker 失败，请手动检查：systemctl status docker"
  fi

  if ! docker_ufw_postcheck "${before_fw}" "${before_ssh}"; then
    audit_log "docker_install_official" "${DOCKER_APT_LIST}" "fail" "ufw_postcheck_failed"
    return 1
  fi
  audit_log "docker_install_official" "${DOCKER_APT_LIST}" "ok" "distro=${id} arch=${arch} codename=${codename}"
  log "Docker 官方 APT 仓库安装完成，当前状态：$(docker_state)"
  warn "安全提醒：Docker 默认直接操作 iptables/nftables 规则，容器 -p 8080:80 会绕过 UFW 直接暴露公网；仅限本机访问的服务务必绑定回环（如 -p 127.0.0.1:8080:80）。"
}

docker_do_log_rotation() {
  local cur_st max_size="" max_file="" merged="" existed=0 snap_tmp="" trimmed="" docker_running=0
  cur_st="$(docker_log_rotation_state)"

  ui_box_top "配置 Docker 容器默认日志轮转上限"
  ui_box_sec "当前状态"
  ui_box_kv "配置文件" "${DOCKER_DAEMON_JSON}"
  ui_box_kv "当前轮转" "${cur_st}"
  ui_box_sec "选择预设或自定义"
  ui_box_item 1 "max-size=10m, max-file=3（小盘 VPS 推荐）"
  ui_box_item 2 "max-size=50m, max-file=3"
  ui_box_item 3 "max-size=100m, max-file=5"
  ui_box_item 4 "自定义（max-size 如 10m/50m/1g，max-file 为 1-20）"
  ui_box_quit "返回 Docker 菜单"
  ui_box_end
  ask_menu "选择日志轮转方案" 4 "返回 Docker 菜单"
  case "${UI_REPLY}" in
    0) log "已取消 Docker 日志轮转配置"; return 0 ;;
    1) max_size="10m"; max_file="3" ;;
    2) max_size="50m"; max_file="3" ;;
    3) max_size="100m"; max_file="5" ;;
    4)
      max_size="$(ask_input_opt "输入 max-size（如 10m、50m、1g）" v_docker_max_size_opt "取消")" \
        || { die_action "输入中断"; return 1; }
      [[ -n "${max_size}" ]] || { log "已取消 Docker 日志轮转配置"; return 0; }
      max_size="${max_size,,}"
      max_file="$(ask_input_opt "输入 max-file（1-20 的正整数）" v_docker_max_file_opt "取消")" \
        || { die_action "输入中断"; return 1; }
      [[ -n "${max_file}" ]] || { log "已取消 Docker 日志轮转配置"; return 0; }
      ;;
  esac

  if command -v jq >/dev/null 2>&1; then
    if [[ -f "${DOCKER_DAEMON_JSON}" ]]; then
      trimmed="$(tr -d '[:space:]' < "${DOCKER_DAEMON_JSON}" 2>/dev/null || true)"
      if [[ -z "${trimmed}" ]]; then
        merged="$(jq -n --arg ms "${max_size}" --arg mf "${max_file}" '{"log-driver":"json-file","log-opts":{"max-size":$ms,"max-file":$mf}}')" || {
          die_action "生成 ${DOCKER_DAEMON_JSON} 失败"
          return 1
        }
      else
        if ! jq -e 'type == "object"' "${DOCKER_DAEMON_JSON}" >/dev/null 2>&1; then
          audit_log "docker_log_rotation" "${DOCKER_DAEMON_JSON}" "fail" "invalid_existing_json"
          die_action "现有 ${DOCKER_DAEMON_JSON} JSON 语法非法或非对象，已拒绝盲改以防损坏配置"
          return 1
        fi
        merged="$(jq --arg ms "${max_size}" --arg mf "${max_file}" '.["log-driver"] = "json-file" | .["log-opts"] = ((.["log-opts"] // {}) | if type == "object" then . else {} end | .["max-size"] = $ms | .["max-file"] = $mf)' "${DOCKER_DAEMON_JSON}")" || {
          audit_log "docker_log_rotation" "${DOCKER_DAEMON_JSON}" "fail" "merge_failed"
          die_action "合并 ${DOCKER_DAEMON_JSON} 失败"
          return 1
        }
      fi
    else
      merged="$(jq -n --arg ms "${max_size}" --arg mf "${max_file}" '{"log-driver":"json-file","log-opts":{"max-size":$ms,"max-file":$mf}}')" || {
        die_action "生成 ${DOCKER_DAEMON_JSON} 失败"
        return 1
      }
    fi
  elif command -v python3 >/dev/null 2>&1; then
    if ! merged="$(python3 -c '
import json, os, sys
path, ms, mf = sys.argv[1], sys.argv[2], sys.argv[3]
data = {}
if os.path.isfile(path):
    with open(path, "r", encoding="utf-8") as fh:
        raw = fh.read().strip()
    if raw:
        try:
            data = json.loads(raw)
        except Exception:
            sys.exit(2)
        if not isinstance(data, dict):
            sys.exit(2)
data["log-driver"] = "json-file"
opts = data.get("log-opts")
if not isinstance(opts, dict):
    opts = {}
opts["max-size"] = ms
opts["max-file"] = mf
data["log-opts"] = opts
print(json.dumps(data, indent=2, ensure_ascii=False))
' "${DOCKER_DAEMON_JSON}" "${max_size}" "${max_file}" 2>/dev/null)"; then
      audit_log "docker_log_rotation" "${DOCKER_DAEMON_JSON}" "fail" "invalid_existing_json"
      die_action "现有 ${DOCKER_DAEMON_JSON} JSON 语法非法或非对象，已拒绝盲改以防损坏配置"
      return 1
    fi
  else
    if [[ -f "${DOCKER_DAEMON_JSON}" ]]; then
      trimmed="$(tr -d '[:space:]' < "${DOCKER_DAEMON_JSON}" 2>/dev/null || true)"
      if [[ -n "${trimmed}" && "${trimmed}" != "{}" ]]; then
        audit_log "docker_log_rotation" "${DOCKER_DAEMON_JSON}" "fail" "no_json_parser"
        die_action "检测到已有自定义 ${DOCKER_DAEMON_JSON} 但未安装 jq/python3，已拒绝盲覆盖（请先安装 jq）"
        return 1
      fi
    fi
    printf -v merged '{\n  "log-driver": "json-file",\n  "log-opts": {\n    "max-size": "%s",\n    "max-file": "%s"\n  }\n}' "${max_size}" "${max_file}"
  fi

  printf '将写入 %s：\n  log-driver = json-file\n  log-opts.max-size = %s\n  log-opts.max-file = %s\n' \
    "${DOCKER_DAEMON_JSON}" "${max_size}" "${max_file}"
  ask_yesno "确认合并写入以上日志轮转上限（若 Docker 运行中将执行 reload）？" y || { log "已取消 Docker 日志轮转配置"; return 0; }

  if [[ -f "${DOCKER_DAEMON_JSON}" ]]; then
    existed=1
    snap_tmp="$(mktemp)" || { die_action "创建回滚临时快照失败"; return 1; }
    if ! cp -a -- "${DOCKER_DAEMON_JSON}" "${snap_tmp}"; then
      rm -f -- "${snap_tmp}"
      die_action "保存 ${DOCKER_DAEMON_JSON} 回滚快照失败"
      return 1
    fi
  fi

  if ! printf '%s\n' "${merged}" | atomic_write_file "${DOCKER_DAEMON_JSON}" 644; then
    [[ -n "${snap_tmp}" ]] && rm -f -- "${snap_tmp}"
    return 1
  fi

  if ! _docker_validate_json_file "${DOCKER_DAEMON_JSON}"; then
    _docker_rollback_daemon_json "${existed}" "${snap_tmp}"
    [[ -n "${snap_tmp}" ]] && rm -f -- "${snap_tmp}"
    audit_log "docker_log_rotation" "${DOCKER_DAEMON_JSON}" "rollback" "invalid_json_after_write"
    die_action "写入后 JSON 语法校验失败，已自动回滚 ${DOCKER_DAEMON_JSON}"
    return 1
  fi

  if command -v systemctl >/dev/null 2>&1 && systemd_present && systemctl is-active --quiet docker 2>/dev/null; then
    docker_running=1
  fi
  if (( docker_running )); then
    if ! systemctl reload docker >/dev/null 2>&1; then
      warn "systemctl reload docker 失败，尝试回退 systemctl restart docker"
      if ! systemctl restart docker >/dev/null 2>&1; then
        _docker_rollback_daemon_json "${existed}" "${snap_tmp}"
        [[ -n "${snap_tmp}" ]] && rm -f -- "${snap_tmp}"
        audit_log "docker_log_rotation" "${DOCKER_DAEMON_JSON}" "rollback" "reload_and_restart_failed"
        die_action "Docker reload 与 restart 均失败，已自动回滚 ${DOCKER_DAEMON_JSON}"
        return 1
      fi
    fi
  fi

  [[ -n "${snap_tmp}" ]] && rm -f -- "${snap_tmp}"
  audit_log "docker_log_rotation" "${DOCKER_DAEMON_JSON}" "ok" "max-size=${max_size},max-file=${max_file}"
  log "已配置 Docker 日志轮转上限（max-size=${max_size}, max-file=${max_file}）"
  (( docker_running )) && log "注：新日志上限仅对新创建的容器生效，已有容器需重建后应用"
  return 0
}

docker_ufw_postcheck() {   # docker_ufw_postcheck <执行前UFW状态> <执行前SSH端口>
  local before_fw="$1" before_ssh="$2" after_fw=""
  [[ "${before_fw}" == "active" ]] || return 0
  fw_refresh
  after_fw="$(fw_state)"
  if [[ "${after_fw}" != "active" ]]; then
    warn "安全告警：执行前 UFW 为 active，执行后变为 ${after_fw}！SSH 端口保护可能已失效。"
    warn "请立即核查并恢复：${before_ssh:+ufw allow ${before_ssh}/tcp && }ufw enable && ufw status numbered"
    return 1
  fi
  if [[ -n "${before_ssh}" ]] && ! fw_has_rule "${before_ssh}/tcp"; then
    warn "安全告警：UFW 仍为 active，但未检测到当前 SSH 端口 ${before_ssh}/tcp 的放行规则！"
    warn "请立即核查并恢复：ufw allow ${before_ssh}/tcp && ufw status numbered"
    return 1
  fi
  log "UFW 安全复查通过（active，SSH 端口 ${before_ssh:-未知} 规则仍在）"
}

docker_status_badge() {
  local d_st="${1:-$(docker_state)}"
  if [[ "${d_st}" == "未安装" ]]; then ui_badge none "${d_st}"
  elif [[ "${d_st}" == *"运行中"* ]]; then ui_badge ok "${d_st}"
  else ui_badge warn "${d_st}"; fi
}

base_do_docker() {
  local before_fw before_ssh line mode_label=""
  local -a extra_args=()
  before_fw="$(fw_state_quick)"; before_ssh="$(sshd_port)"

  scr_clear
  ui_box_top "安装 / 配置 Docker"
  ui_box_sec "当前状态"
  ui_box_kv "Docker"   "$(docker_status_badge)"
  ui_box_kv "日志轮转" "$(docker_log_rotation_state)"
  ui_box_kv "UFW"      "$(ui_badge_fw "${before_fw}")"
  ui_box_sec "来源、免责声明与安全提醒"
  while IFS= read -r line; do ui_box_line "${line#  }"; done < <(docker_instructions)
  ui_box_sec "执行方式"
  ui_box_item 1 "通过 LinuxMirrors 安装 / 升级 Docker Engine（国内推荐，自动附加 --close-firewall false）"
  ui_box_item 2 "通过 LinuxMirrors 仅配置 / 更换镜像加速器（--only-registry）"
  ui_box_item 3 "通过 Docker 官方 APT 仓库安装 / 升级 Docker Engine（海外推荐，零第三方脚本）"
  ui_box_item 4 "配置 Docker 容器默认日志轮转上限（${DOCKER_DAEMON_JSON}）"
  ui_box_quit "返回系统更新菜单"
  ui_box_end
  ask_menu "选择操作" 4 "返回系统更新菜单"
  case "${UI_REPLY}" in
    0) log "已取消 Docker 操作"; return 0 ;;
    1) mode_label="Docker 安装"; extra_args=("--close-firewall" "false") ;;
    2) mode_label="Docker 镜像加速配置"; extra_args=("--only-registry") ;;
    3) docker_install_official; return $? ;;
    4) docker_do_log_rotation; return $? ;;
  esac

  ask_yesno "已阅读以上免责声明并自愿承担风险，是否立即执行${mode_label}？" n || { log "未自动执行；如需手动运行可复制上方命令"; return 0; }
  if ! exec_linuxmirrors_script "${mode_label}" "${LINUXMIRRORS_DOCKER_URL}" "${extra_args[@]}"; then
    warn "若因上游脚本参数变更导致失败，可手动执行：bash <(curl -fsSL ${LINUXMIRRORS_DOCKER_URL})（交互中务必选不关闭防火墙）"
    docker_ufw_postcheck "${before_fw}" "${before_ssh}" || true
    return 1
  fi
  docker_ufw_postcheck "${before_fw}" "${before_ssh}" || return 1
  log "Docker 当前状态：$(docker_state)"
  warn "安全提醒：Docker 默认直接操作 iptables/nftables 规则，容器 -p 8080:80 会绕过 UFW 直接暴露公网；仅限本机访问的服务务必绑定回环（如 -p 127.0.0.1:8080:80）。"
}

base_menu() {
  local n miss all_miss extra_state ok_m="+" no_m="-" st_pend st_miss st_ua st_reb j_lim j_use st_jrn p
  while :; do
    apt_pending_cached >/dev/null
    n="${APT_PENDING_CACHE}"
    # shellcheck disable=SC2086
    all_miss=" $(missing_pkgs ${BASE} ${TOOLS_EXTRA_DEFAULT}) "
    miss=""; extra_state=""
    for p in ${BASE}; do [[ "${all_miss}" == *" ${p} "* ]] && miss+="${p} "; done
    miss="${miss% }"
    for p in ${TOOLS_EXTRA_DEFAULT}; do
      [[ "${all_miss}" == *" ${p} "* ]] && extra_state+="${p}${no_m} " || extra_state+="${p}${ok_m} "
    done
    [[ "${n}" -eq 0 ]] && st_pend="$(ui_badge ok "无（已是最新）")" || st_pend="$(ui_badge warn "${n} 项待升级/移除")"
    [[ -z "${miss}" ]] && st_miss="$(ui_badge ok "齐全")" || st_miss="$(ui_badge warn "缺：${miss}")"
    if ua_enabled; then
      ua_cleanup_enabled && st_ua="$(ui_badge ok "已启用（含旧内核清理）")" \
        || st_ua="$(ui_badge ok "已启用（未配旧内核清理）")"
    else
      st_ua="$(ui_badge none "未启用")"
    fi
    [[ -f /var/run/reboot-required ]] && st_reb="$(ui_badge warn "需要重启")" || st_reb="$(ui_badge ok "无")"
    if ! command -v journalctl >/dev/null 2>&1 || ! systemd_present; then
      st_jrn="$(ui_badge none "非 systemd 环境")"
    else
      j_lim="$(journald_limit_val)"; j_use="$(journald_disk_usage)"
      [[ -n "${j_lim}" ]] && st_jrn="$(ui_badge ok "SystemMaxUse=${j_lim}（占用 ${j_use}）")" \
        || st_jrn="$(ui_badge none "未限制（占用 ${j_use}）")"
    fi

    scr_clear
    ui_box_top "系统更新与基础工具"
    ui_box_sec "当前状态"
    ui_box_kv "待处理"   "${st_pend}"
    ui_box_kv "必要包"   "${st_miss}"
    ui_box_kv "可选工具" "${extra_state:-$(ui_badge none "无")}"
    ui_box_kv "自动更新" "${st_ua}"
    ui_box_kv "日志上限" "${st_jrn}"
    ui_box_kv "Docker"   "$(docker_status_badge)"
    ui_box_kv "重启标记" "${st_reb}"
    ui_box_sec "操作"
    ui_box_item 1 "刷新索引并升级系统"
    ui_box_item 2 "补齐必要包"
    ui_box_item 3 "选择并安装可选工具"
    ui_box_item 4 "启用自动安全更新"
    ui_box_item 5 "系统安全清理"
    ui_box_item 6 "配置 systemd-journald 日志上限"
    ui_box_item 7 "安装 / 配置 Docker（官方源 / LinuxMirrors / 日志轮转）"
    ui_box_item 8 "刷新待升级包计数（重新模拟检测）"
    ui_box_quit
    ui_box_end
    ask_menu "选择操作" 8
    case "${UI_REPLY}" in
      0) return 0 ;;
      1) act base_do_update ;;
      2) act install_missing_base ;;
      3) act base_do_extra ;;
      4) act ua_enable ;;
      5) act base_do_clean ;;
      6) act base_do_journald_limit || true ;;
      7) act base_do_docker || true ;;
      8) act _base_refresh_pending || true ;;
    esac
    page_wait "按回车返回系统更新菜单…"
  done
}

_base_refresh_pending() {
  apt_pending_invalidate
  apt_pending_cached >/dev/null || { die_action "刷新待升级包计数失败"; return 1; }
  log "已刷新待升级包计数：${APT_PENDING_CACHE} 项"
}

