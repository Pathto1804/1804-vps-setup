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
      2) act _verify_show_report || true ;;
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

_verify_show_report() {
  [[ -f "${REPORT}" ]] || { warn "报告尚未生成"; return 0; }
  ui_pager < "${REPORT}"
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

