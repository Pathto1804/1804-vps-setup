# ============ 模块 4：用户、密码、sudo 和密钥 ============
_admin_ready() {
  [[ -n "${ADMIN_USER}" ]] && user_exists "${ADMIN_USER}" && user_is_nonroot "${ADMIN_USER}"
}

_rm_sudoers_file() {
  local f="$1" visudo_err="$2"
  backup_file "${f}" >/dev/null || { audit_log "sudoers_remove" "${f}" "fail" "backup_failed"; die_action "备份 ${f} 失败"; return 1; }
  rm -f -- "${f}" || { audit_log "sudoers_remove" "${f}" "fail" "rm_failed"; die_action "删除 ${f} 失败"; return 1; }
  visudo -c >/dev/null 2>&1 || { audit_log "sudoers_remove" "${f}" "fail" "visudo_failed"; die_action "${visudo_err}"; return 1; }
  audit_log "sudoers_remove" "${f}" "ok"
}

_user_pw_manual() {
  local target="$1"
  passwd "${target}" || { die_action "passwd 未完成（退出码非零）：密码未改动或强度不足被拒，见上方输出"; return 1; }
  [[ "$(pw_state "${target}")" == "P" ]] || {
    warn "passwd 已返回，但 passwd -S 仍显示非可用密码（$(pw_state "${target}")），请再执行一次 passwd ${target}"
    return 1
  }
}

_user_pw_random() {
  local target="$1" pw out rc=0
  pw="$(gen_random_pw)"
  (( ${#pw} >= 20 )) || { die_action "生成随机密码失败（长度 ${#pw}），未改动账户"; return 1; }
  out="$(printf '%s:%s\n' "${target}" "${pw}" | chpasswd 2>&1)" || rc=$?
  (( rc == 0 )) || { unset pw; die_action "设置密码失败（chpasswd 退出码 ${rc}）：${out:-无输出}"; return 1; }
  [[ "$(pw_state "${target}")" == "P" ]] || { unset pw; die_action "chpasswd 返回 0，但 passwd -S 仍显示非可用密码；请手动执行 passwd ${target}"; return 1; }
  printf '\n'
  ui_box_top "一次性随机密码 · ${target}"
  ui_box_kv "目标账号" "${target}"
  ui_box_line ""
  ui_box_kv "登录密码" "${C_Y}${C_B}${pw}${C_0}"
  ui_box_line ""
  ui_box_line "$(ui_badge ok "密码已生效（passwd -S 已确认）")"
  ui_box_line "$(ui_badge warn "仅显示这一次，系统无法反查明文，请立即保存到密码管理器。")"
  ui_box_end
  printf '\n'
  unset pw
  if [[ -t 0 && -t 1 ]]; then
    scr_pause "确认已保存上述密码后按回车继续…"
    printf '\n'
  fi
}

_user_pw_lock_op() {
  local op="$1" target="$2" st out rc=0 flag="-l" verb="锁定"
  st="$(pw_state "${target}")"
  if [[ "${op}" == "lock" ]]; then
    [[ "${st}" != "L" ]] || { log "用户 ${target} 密码已处于锁定状态（passwd -S = L）"; return 0; }
    if [[ "${target}" == "root" ]]; then
      warn "锁定 root 密码后，将无法通过 root 密码登录或 su 密码验证（SSH 公钥配置不受影响）"
    else
      warn "锁定 ${target} 密码后，需要密码的 sudo 与密码登录将不可用（SSH 公钥登录不受影响）"
    fi
  else
    flag="-u"; verb="解锁"
    [[ "${st}" != "P" ]]  || { log "用户 ${target} 密码已处于可用状态（passwd -S = P），无需解锁"; return 0; }
    [[ "${st}" != "NP" ]] || { warn "用户 ${target} 当前为空密码状态（NP），请先使用手动输入或随机密码设置密码"; return 0; }
  fi
  ask_yesno "确认执行 passwd ${flag} ${target} ${verb}密码？" n || { log "已取消${verb}密码"; return 0; }
  out="$(passwd "${flag}" "${target}" 2>&1)" || rc=$?
  (( rc == 0 )) || { die_action "${verb}密码失败（passwd ${flag} 退出码 ${rc}）：${out:-无输出}"; return 1; }
  st="$(pw_state "${target}")"
  if [[ "${op}" == "lock" ]]; then
    [[ "${st}" == "L" ]] || { die_action "passwd -l 返回 0，但 passwd -S 为 ${st}（预期 L）"; return 1; }
    log "已锁定 ${target} 密码（passwd -S 已确认为 L）"
  else
    [[ "${st}" != "L" ]] || { die_action "passwd -u 返回 0，但 passwd -S 仍为 L"; return 1; }
    log "已解锁 ${target} 密码（当前 passwd -S = ${st}）"
  fi
}

user_do_password() {   # 标准初始化第 4 步直接调用：为 ADMIN_USER 设置密码
  need_admin || return 1
  ui_box_top "设置登录密码 · ${ADMIN_USER}"
  ui_box_item 1 "自己输入（转发 passwd）"
  ui_box_item 2 "生成随机密码（22 位，仅显示一次）"
  ui_box_quit "取消"
  ui_box_end
  ask_menu "选择" 2 "取消"
  [[ "${UI_REPLY}" == "0" ]] && { warn "已取消设置密码"; return 1; }
  if [[ "${UI_REPLY}" == "2" ]]; then _user_pw_random "${ADMIN_USER}"
  else _user_pw_manual "${ADMIN_USER}"; fi
}

user_do_initial_password() {   # 新建用户后：默认生成并设置 22 位随机强密码
  local u="$1"
  if ask_yesno "为新用户 ${u} 生成并设置 22 位随机强密码？" y; then
    _user_pw_random "${u}" || return 1
  else
    warn "未设置密码：可在菜单 4 项 2 手动输入或重新生成"
  fi
  return 0
}

user_do_password_menu() {   # 菜单 4 项 2：支持当前管理用户 / root，及设密 / 锁 / 解锁
  local target=""
  ui_box_top "密码与锁定管理"
  ui_box_line "${C_D}提示：Linux 仅在 /etc/shadow 保存密码单向哈希，无法反查明文密码。${C_0}"
  ui_box_sec "选择操作对象"
  if _admin_ready; then ui_box_item 1 "当前管理用户：${ADMIN_USER}（passwd -S = $(pw_state "${ADMIN_USER}")）"
  else ui_box_item 1 "先选择 / 新建普通用户"; fi
  ui_box_item 2 "root（passwd -S = $(pw_state root)）"
  ui_box_quit "取消"
  ui_box_end
  ask_menu "选择操作对象" 2
  case "${UI_REPLY}" in
    0) return 0 ;;
    1)
      if ! _admin_ready; then user_do_switch || return 0; fi
      _admin_ready && target="${ADMIN_USER}" || return 0
      ;;
    2) target="root" ;;
  esac
  user_exists "${target}" || { die_action "用户 ${target} 不存在"; return 1; }
  ui_box_top "密码操作 · ${target}"
  ui_box_kv "密码状态" "passwd -S = $(pw_state "${target}")"
  ui_box_sec "操作"
  ui_box_item 1 "手动输入设置 / 修改密码（转发 passwd）"
  ui_box_item 2 "生成 22 位随机密码（仅显示一次）"
  ui_box_item 3 "锁定密码（passwd -l）"
  ui_box_item 4 "解锁密码（passwd -u）"
  ui_box_quit "取消"
  ui_box_end
  ask_menu "选择密码操作" 4
  case "${UI_REPLY}" in
    0) return 0 ;;
    1) _user_pw_manual "${target}" ;;
    2) _user_pw_random "${target}" ;;
    3) _user_pw_lock_op lock "${target}" ;;
    4) _user_pw_lock_op unlock "${target}" ;;
  esac
}

gen_random_pw() {
  # 22 位随机密码；不用 `< /dev/urandom | head -c` 避免 SIGPIPE
  if command -v openssl >/dev/null 2>&1; then
    openssl rand -base64 24 | tr -dc 'A-Za-z0-9' | cut -c1-22
  else
    head -c 256 /dev/urandom | tr -dc 'A-Za-z0-9' | cut -c1-22
  fi
}

user_do_sudo() {
  local mode="toggle" u f st new
  case "${1:-}" in
    "")       ;;
    --enable) mode="enable" ;;
    *)        die_action "user_do_sudo 未知参数：$1"; return 1 ;;
  esac
  need_admin || return 1
  u="${ADMIN_USER}"; f="${SUDOERS_D_DIR}/${u}"; st="$(sudo_state "${u}")"
  if [[ "${st}" == "unknown" ]]; then
    [[ "${mode}" == "enable" ]] && warn "无法查询 ${u} 的 sudo 有效权限（sudo -l 失败），拒绝开启" \
      || warn "无法查询 ${u} 的 sudo 有效权限（sudo -l 失败），拒绝切换"
    return 1
  fi
  if [[ "${mode}" == "enable" ]]; then
    [[ "${st}" != "yes" ]] || { log "sudo 免密：已开启（已满足）"; return 0; }
    new="yes"
  else
    [[ "${st}" == "yes" ]] && new="no" || new="yes"
    log "sudo 免密当前有效状态：${st}（本项目管理的文件：${f}）"
    ask_yesno "把 sudo 免密从 ${st} 切换为 ${new}？" n || return 0
  fi
  if [[ "${new}" == "yes" ]]; then
    local tmp="" snap="" existed=0 chown_ok=1
    tmp="$(mktemp "${SUDOERS_D_DIR}/.${u}.tmp.XXXXXX")" \
      || { audit_log "sudoers_write" "${f}" "fail" "mktemp_failed"; die_action "创建临时 sudoers 文件失败（检查 ${SUDOERS_D_DIR} 是否可写、磁盘是否只读）"; return 1; }
    if ! printf '%s ALL=(ALL) NOPASSWD: ALL\n' "${u}" > "${tmp}" || ! chmod 0440 "${tmp}"; then
      rm -f -- "${tmp}"
      audit_log "sudoers_write" "${f}" "fail" "write_or_chmod_failed"
      die_action "写入或设置临时文件权限失败：${f}"
      return 1
    fi
    if ! chown root:root "${tmp}" 2>/dev/null; then
      (( EUID == 0 )) && chown_ok=0
    fi
    if (( ! chown_ok )); then
      rm -f -- "${tmp}"
      audit_log "sudoers_write" "${f}" "fail" "chown_failed"
      die_action "设置临时文件属主 root:root 失败：${f}"
      return 1
    fi
    if ! visudo -cf "${tmp}" >/dev/null 2>&1; then
      rm -f -- "${tmp}"
      audit_log "sudoers_write" "${f}" "fail" "visudo_precheck_failed"
      die_action "sudoers 语法预检失败（visudo -cf），未改动 ${f}"
      return 1
    fi
    if [[ -f "${f}" ]]; then
      existed=1
      backup_file "${f}" >/dev/null || { rm -f -- "${tmp}"; audit_log "sudoers_write" "${f}" "fail" "backup_failed"; die_action "备份 ${f} 失败，已中止写入"; return 1; }
      snap="$(mktemp "${SUDOERS_D_DIR}/.${u}.bak.XXXXXX")" \
        || { rm -f -- "${tmp}"; audit_log "sudoers_write" "${f}" "fail" "snapshot_failed"; die_action "创建回滚快照失败，已中止写入 ${f}"; return 1; }
      cp -a -- "${f}" "${snap}" || { rm -f -- "${tmp}" "${snap}"; audit_log "sudoers_write" "${f}" "fail" "snapshot_copy_failed"; die_action "复制回滚快照失败，已中止写入 ${f}"; return 1; }
    fi
    if ! mv -f -- "${tmp}" "${f}"; then
      rm -f -- "${tmp}"
      [[ -n "${snap}" ]] && rm -f -- "${snap}"
      audit_log "sudoers_write" "${f}" "fail" "mv_failed"
      die_action "原子替换 ${f} 失败"
      return 1
    fi
    if ! visudo -c >/dev/null 2>&1; then
      if (( existed )) && [[ -n "${snap}" && -f "${snap}" ]]; then
        mv -f -- "${snap}" "${f}" 2>/dev/null || rm -f -- "${f}"
      else
        rm -f -- "${f}"
      fi
      [[ -n "${snap}" ]] && rm -f -- "${snap}"
      audit_log "sudoers_write" "${f}" "rollback" "visudo_postcheck_failed"
      die_action "sudoers 全局校验失败（visudo -c），已回滚/删除 ${f}"
      return 1
    fi
    st="$(sudo_state "${u}")"
    if [[ "${st}" != "yes" ]]; then
      if (( existed )) && [[ -n "${snap}" && -f "${snap}" ]]; then
        mv -f -- "${snap}" "${f}" 2>/dev/null || rm -f -- "${f}"
      else
        rm -f -- "${f}"
      fi
      [[ -n "${snap}" ]] && rm -f -- "${snap}"
      audit_log "sudoers_write" "${f}" "rollback" "postcheck=${st}"
      die_action "已写入 ${f} 但 sudo -l 仍显示 NOPASSWD 未生效（${st}），已回滚/删除：确认 /etc/sudoers 里 includedir 未被注释"
      return 1
    fi
    [[ -n "${snap}" ]] && rm -f -- "${snap}"
    audit_log "sudoers_write" "${f}" "ok" "user=${u}"
    log "已开启免密并通过 sudo -l 确认：${f}"
  else
    if [[ -f "${f}" ]]; then
      _rm_sudoers_file "${f}" "删除 ${f} 后 sudoers 校验失败，请立即检查 ${SUDOERS_D_DIR}/" || return 1
      log "已删除本项目管理的 ${f}"
    else
      log "本项目未管理 ${f}（免密可能来自其他 sudoers 规则），不删除其他文件"
    fi
    st="$(sudo_state "${u}")"
    case "${st}" in
      yes)     warn "重新查询后 ${u} 的 NOPASSWD 仍然有效：其他 sudoers 规则仍在放行免密（本程序未改动它们）" ;;
      unknown) warn "重新查询 sudo 权限失败，无法确认免密是否已关闭，请手动核对 sudoers" ;;
      *)       log "重新查询确认：${u} 已无 NOPASSWD 免密" ;;
    esac
  fi
}

user_do_sudo_group() {
  local u out rc=0
  need_admin || return 1
  u="${ADMIN_USER}"
  user_is_nonroot "${u}" || { die_action "拒绝修改非普通用户 ${u} 的 sudo 组"; return 1; }
  if user_in_sudo_group "${u}"; then
    is_sole_allowusers_nonroot "${u}" && { die_action "硬拦截：${u} 是 sshd AllowUsers 中唯一的非 root 管理员，禁止移出 sudo 组（否则将失去特权管理能力）"; return 1; }
    ask_yesno "当前 ${u} 在 sudo 组中，确认移出 sudo 组？" n || return 0
    if command -v gpasswd >/dev/null 2>&1; then out="$(gpasswd -d "${u}" sudo 2>&1)" || rc=$?
    elif command -v deluser >/dev/null 2>&1; then out="$(deluser "${u}" sudo 2>&1)" || rc=$?
    else die_action "未找到 gpasswd 或 deluser 命令，无法移出 sudo 组"; return 1; fi
    (( rc == 0 )) || { die_action "将 ${u} 移出 sudo 组失败（退出码 ${rc}）：${out:-无输出}"; return 1; }
    ! user_in_sudo_group "${u}" || { die_action "移出命令返回 0，但复查 ${u} 仍在 sudo 组中"; return 1; }
    log "已将 ${u} 移出 sudo 组"
    if [[ "$(sudo_state "${u}")" == "yes" ]]; then
      warn "注意：${u} 当前仍存在有效的 NOPASSWD 免密规则（如 ${SUDOERS_D_DIR}/${u}）"
    fi
  else
    ask_yesno "当前 ${u} 不在 sudo 组中，确认加入 sudo 组？" y || return 0
    out="$(usermod -aG sudo "${u}" 2>&1)" || rc=$?
    (( rc == 0 )) || { die_action "将 ${u} 加入 sudo 组失败（退出码 ${rc}）：${out:-无输出}"; return 1; }
    user_in_sudo_group "${u}" || { die_action "usermod 返回 0，但复查 ${u} 仍不在 sudo 组中"; return 1; }
    log "已将 ${u} 加入 sudo 组"
  fi
  return 0
}

user_do_sudo_menu() {   # 菜单 4 项 3：sudo 组与 NOPASSWD 免密管理
  local u grp_badge nopw_badge
  need_admin || return 1
  u="${ADMIN_USER}"
  user_in_sudo_group "${u}" && grp_badge="$(ui_badge ok "在 sudo 组")" || grp_badge="$(ui_badge none "不在 sudo 组")"
  case "$(sudo_state "${u}")" in
    yes) nopw_badge="$(ui_badge ok "开（NOPASSWD 生效）")" ;;
    no)  nopw_badge="$(ui_badge none "关（需密码）")" ;;
    *)   nopw_badge="$(ui_badge warn "未知")" ;;
  esac
  ui_box_top "sudo 权限与免密管理 · ${u}"
  ui_box_kv "sudo 组"  "${grp_badge}"
  ui_box_kv "NOPASSWD" "${nopw_badge}"
  ui_box_sec "操作"
  ui_box_item 1 "加入 / 移出 sudo 组"
  ui_box_item 2 "sudo 免密（NOPASSWD）开 / 关"
  ui_box_quit "取消"
  ui_box_end
  ask_menu "选择 sudo 操作" 2
  case "${UI_REPLY}" in
    0) return 0 ;;
    1) user_do_sudo_group ;;
    2) user_do_sudo ;;
  esac
}

_ak_format_line() {
  local line="$1" fp="" ktype="" kprev=""
  if [[ "${line}" =~ ^(sk-)?(ssh|ecdsa)- ]] && command -v ssh-keygen >/dev/null 2>&1; then
    fp="$(printf '%s\n' "${line}" | ssh-keygen -lf - 2>/dev/null | tr -d '\r')" || true
    fp="${fp%%$'\n'*}"
    if [[ -n "${fp}" ]]; then
      printf '%s' "${fp}"
      return 0
    fi
  fi
  if [[ "${line}" =~ ^(sk-)?(ssh|ecdsa)- ]]; then
    ktype="${line%% *}"
    if (( ${#line} > 52 )); then
      kprev="${line:0:32}...${line: -16}"
    else
      kprev="${line}"
    fi
    printf '%s (%s)' "${ktype}" "${kprev}"
  elif (( ${#line} > 52 )); then
    printf '%s...%s' "${line:0:32}" "${line: -16}"
  else
    printf '%s' "${line}"
  fi
}

user_do_key_add_manual() {
  local line added=0 skipped=0 dup=0 ak k ex
  local -a newl=()
  need_admin || return 1
  printf '粘贴公钥（每行一个，输入空行结束）：\n'
  while IFS= read -r line; do
    line="${line%$'\r'}"
    [[ -z "${line}" ]] && break
    v_pubkey "${line}" >/dev/null 2>&1 || { warn "跳过非法公钥行：${line:0:40}"; continue; }
    newl+=("${line}")
  done
  (( ${#newl[@]} > 0 )) || { log "没有新增公钥（输入为空或全部非法）"; return 0; }
  ak="$(ak_path)"
  [[ -n "${ak}" ]] || { die_action "无法解析 ${ADMIN_USER} 的主目录"; return 1; }
  AK_LINES=()
  [[ -f "${ak}" ]] && mapfile -t AK_LINES < "${ak}"
  for k in "${newl[@]}"; do
    dup=0
    if (( ${#AK_LINES[@]} > 0 )); then
      for ex in "${AK_LINES[@]}"; do
        if [[ "${ex}" == "${k}" ]]; then dup=1; break; fi
      done
    fi
    if (( dup )); then
      skipped=$((skipped + 1))
    else
      AK_LINES+=("${k}")
      added=$((added + 1))
    fi
  done
  if (( added == 0 )); then
    log "以上 ${#newl[@]} 把公钥已全部存在或重复（跳过重复 ${skipped} 把，未改动文件）"
    return 0
  fi
  [[ -f "${ak}" ]] && { backup_file "${ak}" >/dev/null || true; }
  ak_write_lines || return 1
  log "已追加 ${added} 个公钥到 ${ak}（跳过重复 ${skipped} 把，当前共 $(ak_count) 把）"
}

user_do_key_add_github() {
  local gh_user="" raw="" rc=0 line tmp_k="" fp_out="" ak k ex dup=0 added=0 skipped=0 ktype kprev
  local -a newl=()
  need_admin || return 1
  gh_user="$(ask_input_opt "输入 GitHub 用户名（仅允许字母、数字、单连字符）" v_github_user_opt "取消")" \
    || { die_action "输入中断"; return 1; }
  [[ -n "${gh_user}" ]] || { log "已取消从 GitHub 拉取公钥"; return 0; }
  command -v curl >/dev/null 2>&1 || { die_action "未找到 curl 命令，无法从 GitHub 拉取公钥"; return 1; }

  log "拉取 ${GITHUB_KEYS_BASE_URL}/${gh_user}.keys"
  raw="$(curl -fsSL --connect-timeout 10 --max-time 20 --max-filesize 65536 "${GITHUB_KEYS_BASE_URL}/${gh_user}.keys" 2>/dev/null)" || rc=$?
  raw="${raw//$'\r'/}"
  if (( rc != 0 )) || [[ -z "${raw}" ]]; then
    die_action "从 GitHub 拉取公钥失败或响应为空（${gh_user}，exit ${rc}）"
    return 1
  fi

  while IFS= read -r line; do
    line="${line%$'\r'}"
    [[ -n "${line}" ]] || continue
    v_pubkey "${line}" >/dev/null 2>&1 || { warn "跳过非法公钥行：${line:0:40}"; continue; }
    newl+=("${line}")
  done <<< "${raw}"
  if (( ${#newl[@]} == 0 )); then
    die_action "未从 GitHub 响应中解析到任何合法公钥（${gh_user}）"
    return 1
  fi

  tmp_k="$(mktemp)" || { die_action "创建临时公钥校验文件失败"; return 1; }
  if ! printf '%s\n' "${newl[@]}" > "${tmp_k}"; then
    rm -f -- "${tmp_k}"
    die_action "写入临时公钥校验文件失败"
    return 1
  fi

  printf '从 GitHub (%s) 获取到 %d 把合法公钥：\n' "${gh_user}" "${#newl[@]}"
  if command -v ssh-keygen >/dev/null 2>&1; then
    fp_out="$(ssh-keygen -lf "${tmp_k}" 2>/dev/null | tr -d '\r')" || true
    if [[ -n "${fp_out}" ]]; then
      while IFS= read -r line; do
        [[ -n "${line}" ]] && printf '  %s\n' "${line}"
      done <<< "${fp_out}"
    else
      warn "ssh-keygen -lf 未返回指纹，无法校验指纹；以下仅展示公钥类型与截断文本："
      for k in "${newl[@]}"; do
        ktype="${k%% *}"
        kprev="${k:0:32}...${k: -16}"
        printf '  %s (%s)\n' "${ktype}" "${kprev}"
      done
    fi
  else
    warn "未检测到 ssh-keygen 命令，无法校验 SHA256 指纹！以下仅展示公钥类型与前后截断文本："
    for k in "${newl[@]}"; do
      ktype="${k%% *}"
      kprev="${k:0:32}...${k: -16}"
      printf '  %s (%s)\n' "${ktype}" "${kprev}"
    done
  fi
  rm -f -- "${tmp_k}"
  tmp_k=""

  ask_yesno "已核对以上 ${#newl[@]} 把公钥，确认追加到 ${ADMIN_USER} 的 authorized_keys？" n \
    || { log "已取消追加公钥"; return 0; }

  ak="$(ak_path)"
  [[ -n "${ak}" ]] || { die_action "无法解析 ${ADMIN_USER} 的主目录"; return 1; }
  AK_LINES=()
  [[ -f "${ak}" ]] && mapfile -t AK_LINES < "${ak}"
  for k in "${newl[@]}"; do
    dup=0
    if (( ${#AK_LINES[@]} > 0 )); then
      for ex in "${AK_LINES[@]}"; do
        if [[ "${ex}" == "${k}" ]]; then dup=1; break; fi
      done
    fi
    if (( dup )); then
      skipped=$((skipped + 1))
    else
      AK_LINES+=("${k}")
      added=$((added + 1))
    fi
  done
  if (( added == 0 )); then
    log "以上 ${#newl[@]} 把公钥已全部存在于 ${ak}（跳过重复 ${skipped} 把，未改动文件）"
    return 0
  fi
  [[ -f "${ak}" ]] && { backup_file "${ak}" >/dev/null || true; }
  ak_write_lines || return 1
  log "已从 GitHub (${gh_user}) 新增 ${added} 把公钥到 ${ak}（跳过重复 ${skipped} 把，当前共 $(ak_count) 把）"
}

user_do_key_add() {
  need_admin || return 1
  ui_box_top "追加 SSH 公钥 · ${ADMIN_USER}"
  ui_box_item 1 "手动粘贴公钥"
  ui_box_item 2 "从 GitHub 拉取公钥（校验指纹）"
  ui_box_quit "取消"
  ui_box_end
  ask_menu "选择公钥来源" 2 "取消"
  case "${UI_REPLY}" in
    0) log "已取消追加公钥"; return 0 ;;
    1) user_do_key_add_manual ;;
    2) user_do_key_add_github ;;
  esac
}

user_do_key_del() {
  local ak pick del i n=0 eff="" pwd_st="" valid_cnt=0
  local -a raw=() idx=()
  need_admin || return 1
  ak="$(ak_path)"
  [[ -n "${ak}" ]] || { die_action "无法解析 ${ADMIN_USER} 的主目录"; return 1; }
  [[ -f "${ak}" ]] || { log "尚无 ${ak}"; return 0; }
  mapfile -t raw < "${ak}"
  for i in "${!raw[@]}"; do
    [[ -n "${raw[i]}" ]] || continue
    idx+=("${i}")
  done
  n="${#idx[@]}"
  (( n > 0 )) || { log "文件为空，无可删除的行"; return 0; }
  ui_box_top "删除 authorized_keys 公钥"
  for i in "${!idx[@]}"; do
    ui_box_item "$((i + 1))" "$(_ak_format_line "${raw[idx[i]]}")"
  done
  ui_box_end
  while :; do
    read -rp "删除第几行？[1-${n}]（回车=取消）: " pick || die "输入中断"
    [[ -z "${pick}" ]] && return 0
    [[ "${pick}" =~ ^[0-9]+$ ]] && (( 10#${pick} >= 1 && 10#${pick} <= n )) && break
    warn "无效输入：请输入 1-${n}"
  done
  del="${idx[10#${pick} - 1]}"
  if [[ "${raw[del]}" =~ ^(sk-)?(ssh|ecdsa)- ]]; then
    eff="$(ssh_eff)"
    pwd_st="$(eff_val "${eff}" passwordauthentication)"
    for i in "${!raw[@]}"; do
      [[ "${raw[i]}" =~ ^(sk-)?(ssh|ecdsa)- ]] && valid_cnt=$((valid_cnt + 1))
    done
    if [[ -n "${eff}" && "${pwd_st,,}" == "no" ]] && is_sole_allowusers_nonroot "${ADMIN_USER}" "${eff}" && (( valid_cnt <= 1 )); then
      die_action "硬拦截：已禁用密码登录且 ${ADMIN_USER} 是 sshd AllowUsers 唯一的非 root 管理员，删除最后一把公钥将导致永久锁死；请先追加新公钥后再删除旧公钥"
      return 1
    fi
  fi
  printf '将删除：%s\n' "$(_ak_format_line "${raw[del]}")"
  ask_yesno "确认删除这一行？" n || return 0
  AK_LINES=()
  for i in "${!raw[@]}"; do [[ "${i}" == "${del}" ]] || AK_LINES+=("${raw[i]}"); done
  backup_file "${ak}" >/dev/null || true
  ak_write_lines || return 1
  log "已删除 1 行，其余行与权限保持不变（当前 $(ak_count) 把）"
}

user_do_switch() {
  local u previous="${ADMIN_USER}"
  select_admin_user --allow-new || return 0
  u="${ADMIN_USER}"
  if user_exists "${u}"; then
    log "用户 ${u} 已存在，切换为管理目标"
  else
    ask_yesno "用户 ${u} 不存在，确认创建普通用户？" y || { ADMIN_USER="${previous}"; return 0; }
    add_nonroot_user "${u}" || { ADMIN_USER="${previous}"; die_action "创建用户 ${u} 失败（见上方 adduser 输出）"; return 1; }
    user_exists "${u}" || { ADMIN_USER="${previous}"; die_action "adduser 返回成功但 ${u} 仍不存在，未切换管理目标"; return 1; }
    if ask_yesno "将 ${u} 加入 sudo 组？" y; then
      usermod -aG sudo "${u}" || { ADMIN_USER="${previous}"; die_action "用户 ${u} 已创建，但加入 sudo 组失败；请手动 usermod -aG sudo ${u}"; return 1; }
      log "已创建 ${u} 并加入 sudo 组"
    else
      log "已创建普通用户 ${u}（未加入 sudo 组）"
    fi
    user_do_initial_password "${u}" || { ADMIN_USER="${previous}"; die_action "用户 ${u} 已创建，但随机密码设置失败；可稍后在菜单 4 项 2 重试"; return 1; }
  fi
  ADMIN_USER="${u}"
}

user_do_show_keys() {
  local ak line perms i=0
  ak="$(ak_path)"
  [[ -n "${ak}" && -f "${ak}" ]] || { log "尚无 ${ak:-authorized_keys}"; return 0; }
  ui_box_top "authorized_keys · ${ak}"
  while IFS= read -r line; do
    [[ -n "${line}" ]] || continue
    i=$((i + 1)); ui_box_item "${i}" "$(_ak_format_line "${line}")"
  done < "${ak}"
  (( i > 0 )) || ui_box_line "${C_D}（文件为空）${C_0}"
  perms="$(ls -l "${ak}" 2>/dev/null || true)"
  [[ -n "${perms}" ]] && { ui_box_sec "文件权限"; ui_box_line "${C_D}${perms}${C_0}"; }
  ui_box_end
}

_pad_col() {
  local s="$1" target_w="$2" pad
  _disp_w "${s}"
  pad=$(( target_w - DW )); (( pad < 1 )) && pad=1
  printf '%s%*s' "${s}" "${pad}" ''
}

_user_allowusers_col() {
  local u="$1" eff="$2" matched
  [[ -n "${eff}" ]] || { printf '未知'; return 0; }
  ssh_allowusers_has_directive "${eff}" || { printf '未限制'; return 0; }
  matched="$(user_allowusers_matched_tokens "${u}" "${eff}")"
  if [[ -n "${matched}" ]]; then
    [[ "${matched}" == "${u}" ]] && printf '允许' || printf '允许(%s)' "${matched}"
  else
    printf '未列入'
  fi
}

_user_sess_count() {
  local u="$1" who_out="$2" n
  command -v who >/dev/null 2>&1 || { printf '?'; return 0; }
  [[ -n "${who_out}" ]] || { printf '0'; return 0; }
  n="$(awk -v u="${u}" '$1==u{c++} END{print c+0}' <<<"${who_out}")" || true
  printf '%s' "${n:-0}"
}

_user_proc_count() {
  local u="$1" out="" n
  if command -v pgrep >/dev/null 2>&1; then
    out="$(pgrep -u "${u}" 2>/dev/null | tr -d '\r')" || true
  elif command -v ps >/dev/null 2>&1; then
    out="$(ps -u "${u}" -o pid= 2>/dev/null | tr -d '\r')" || true
  else
    printf '?'; return 0
  fi
  [[ -n "${out}" ]] || { printf '0'; return 0; }
  n="$(grep -c '[^[:space:]]' <<<"${out}" || true)"
  printf '%s' "${n:-0}"
}

user_do_overview() {   # 菜单 4 项 7：只读查看系统用户总览
  local eff who_out="" u uid grp_s pw pw_s nopw_s
  local -a users=() humans=()
  eff="$(ssh_eff)"
  command -v who >/dev/null 2>&1 && who_out="$(who 2>/dev/null | tr -d '\r')" || true
  user_exists root && users+=("root")
  mapfile -t humans < <(human_users | LC_ALL=C sort)
  for u in "${humans[@]}"; do [[ -n "${u}" && "${u}" != "root" ]] && users+=("${u}"); done
  ui_box_top "系统用户总览（只读）"
  ui_box_end
  (( ${#users[@]} > 0 )) || { log "未发现 root 或可登录普通用户"; return 0; }
  printf '  %s%s%s%s%s%s%s%s\n' \
    "$(_pad_col "用户名" 14)" "$(_pad_col "UID" 7)" "$(_pad_col "sudo组" 8)" "$(_pad_col "密码" 10)" \
    "$(_pad_col "免密" 6)" "$(_pad_col "公钥" 7)" "$(_pad_col "AllowUsers" 16)" "会话/进程"
  for u in "${users[@]}"; do
    uid="$(id -u "${u}" 2>/dev/null || printf '?')"
    if [[ "${uid}" == "0" ]]; then
      grp_s="UID0"; nopw_s="UID0"
    else
      user_in_sudo_group "${u}" && grp_s="是" || grp_s="否"
      case "$(sudo_state "${u}")" in yes) nopw_s="开" ;; no) nopw_s="关" ;; *) nopw_s="未知" ;; esac
    fi
    pw="$(pw_state "${u}")"
    case "${pw}" in P) pw_s="已设(P)" ;; L) pw_s="锁定(L)" ;; NP) pw_s="空(NP)" ;; *) pw_s="${pw}" ;; esac
    printf '  %s%s%s%s%s%s%s%s\n' \
      "$(_pad_col "${u}" 14)" "$(_pad_col "${uid}" 7)" "$(_pad_col "${grp_s}" 8)" "$(_pad_col "${pw_s}" 10)" \
      "$(_pad_col "${nopw_s}" 6)" "$(_pad_col "$(user_ak_count "${u}")把" 7)" "$(_pad_col "$(_user_allowusers_col "${u}" "${eff}")" 16)" \
      "$(_user_sess_count "${u}" "${who_out}")会话/$(_user_proc_count "${u}")进程"
  done
  printf '\n  %s注：Linux 仅在 /etc/shadow 保存密码单向哈希，无法反查明文密码（P=已设密码，L=已锁定，NP=空密码）。%s\n' "${C_D}" "${C_0}"
}

user_do_delete() {   # 菜单 4 项 8：高危删除普通用户（含三道 fail-closed 硬拦截）
  local target uid eff pids proc_detail cron_out="" cf hits="" cron_d_hits="" svc_hits="" confirm_u="" rm_home=0 in_allowusers=0 sudoers_f del_out="" del_rc=0 cur_port="" i=1 c
  local -a cands=() del_cmd=()
  mapfile -t cands < <(human_users | LC_ALL=C sort)
  (( ${#cands[@]} > 0 )) || { log "当前无可删除的可登录普通用户（已排除 root 与 UID < 1000 系统账号）"; return 0; }
  ui_box_top "删除普通用户（高危）"
  ui_box_line "${C_D}已排除 root 与 UID < 1000 系统账号${C_0}"
  for c in "${cands[@]}"; do ui_box_item "${i}" "${c} (UID $(id -u "${c}" 2>/dev/null || printf '?'))"; i=$((i + 1)); done
  ui_box_quit "取消"
  ui_box_end
  ask_menu "选择要删除的普通用户" "${#cands[@]}" "取消"
  [[ "${UI_REPLY}" == "0" ]] && return 0
  target="${cands[UI_REPLY - 1]}"

  user_exists "${target}" || { die_action "用户 ${target} 不存在"; return 1; }
  uid="$(id -u "${target}" 2>/dev/null || true)"
  [[ "${uid}" =~ ^[0-9]+$ ]] && (( uid >= 1000 && uid < 60000 )) && [[ "${target}" != "root" ]] \
    || { die_action "硬拦截：仅允许删除 UID 1000-59999 的普通用户（拒绝操作 ${target}）"; return 1; }
  ! is_current_operator_user "${target}" \
    || { die_action "硬拦截：禁止删除当前登录操作用户 ${target}（SUDO_USER / logname / who 命中）"; return 1; }
  eff="$(ssh_eff)"
  ! is_sole_allowusers_nonroot "${target}" "${eff}" \
    || { die_action "硬拦截：${target} 是 sshd AllowUsers 中唯一的非 root 用户，禁止删除（请先添加并验证其他管理员）"; return 1; }
  { [[ -n "${eff}" ]] || (( ${#cands[@]} > 1 )); } \
    || { die_action "硬拦截：sshd -T 读取失败且全机仅剩 ${target} 1 个可登录普通用户，拒绝删除（防锁死）"; return 1; }

  if command -v pgrep >/dev/null 2>&1; then
    pids="$(pgrep -u "${target}" 2>/dev/null | tr -d '\r')" || true
    if [[ -n "${pids}" ]]; then
      warn "检测到用户 ${target} 当前存在活跃进程："
      proc_detail="$(ps -u "${target}" -o pid=,comm=,args= 2>/dev/null | tr -d '\r')" || true
      printf '%s\n' "${proc_detail:-${pids}}"
      ask_yesno "该用户仍有活跃进程，确认继续删除 ${target}？" n || { log "已取消删除 ${target}"; return 0; }
    fi
  fi

  if command -v crontab >/dev/null 2>&1; then
    cron_out="$(LC_ALL=C crontab -u "${target}" -l 2>/dev/null | tr -d '\r' | grep -vE '^[[:space:]]*(#|$)' || true)"
    if [[ -n "${cron_out}" ]]; then
      warn "检测到用户 ${target} 存在个人 crontab 任务："
      printf '%s\n' "${cron_out}"
    fi
  fi
  if [[ -d "${CRON_D_DIR}" ]]; then
    cron_d_hits=""
    for cf in "${CRON_D_DIR}"/*; do
      [[ -f "${cf}" ]] || continue
      [[ "$(basename "${cf}")" == .* ]] && continue
      hits="$(awk -v u="${target}" '
        { sub(/\r$/, "") }
        /^[[:space:]]*(#|$)/ { next }
        /^[[:space:]]*[A-Za-z_][A-Za-z0-9_]*[[:space:]]*=/ { next }
        $1 ~ /^@/ { if ($2 == u) print FILENAME ": " $0; next }
        NF >= 7 && $6 == u { print FILENAME ": " $0 }
      ' "${cf}" 2>/dev/null || true)"
      [[ -n "${hits}" ]] && cron_d_hits+="${hits}"$'\n'
    done
    if [[ -n "${cron_d_hits}" ]]; then
      warn "检测到 ${CRON_D_DIR} 中存在引用用户 ${target} 的定时任务："
      printf '%s' "${cron_d_hits}"
    fi
  fi
  if [[ -d "${SYSTEMD_UNIT_DIR}" ]]; then
    svc_hits="$(grep -rsnE "^[[:space:]]*User[[:space:]]*=[[:space:]]*${target}[[:space:]]*$" "${SYSTEMD_UNIT_DIR}" 2>/dev/null || true)"
    if [[ -n "${svc_hits}" ]]; then
      warn "检测到 ${SYSTEMD_UNIT_DIR} 中存在使用 User=${target} 的服务单元："
      printf '%s\n' "${svc_hits}"
    fi
  fi

  ui_gate_top "高危删除普通用户 · ${target}"
  ui_gate_line "风险后果：账号 ${target} 将被立即删除，相关 sudoers 片段将被清理。"
  ui_gate_line "若其仍在 sshd AllowUsers 中，需随后在主菜单 5 重新应用 SSH 加固。"
  ui_gate_line "必做动作：确认该用户无需保留后再输入完整用户名 ${target}。"
  ui_gate_end
  read -rp "高危操作：输入目标用户名 ${target} 全拼以确认删除（回车=取消）: " confirm_u || die "输入中断"
  [[ "${confirm_u}" == "${target}" ]] || { log "用户名不匹配，已取消删除 ${target}"; return 0; }
  ask_yesno "同时删除 ${target} 的主目录（默认保留）？" n && rm_home=1
  user_in_allowusers "${target}" "${eff}" && in_allowusers=1

  sudoers_f="${SUDOERS_D_DIR}/${target}"
  if [[ -f "${sudoers_f}" ]]; then
    _rm_sudoers_file "${sudoers_f}" "删除 ${sudoers_f} 后 visudo -c 校验失败，已中止删除用户；备份位于 ${BK_ROOT}/" || return 1
    log "已备份并清理 ${sudoers_f}（visudo -c 通过）"
  fi

  if command -v deluser >/dev/null 2>&1; then
    del_cmd=(deluser); (( rm_home )) && del_cmd+=(--remove-home)
  elif command -v userdel >/dev/null 2>&1; then
    del_cmd=(userdel); (( rm_home )) && del_cmd+=(-r)
  else
    die_action "未找到 deluser 或 userdel 命令，无法删除用户"; return 1
  fi
  del_out="$("${del_cmd[@]}" "${target}" 2>&1)" || del_rc=$?
  (( del_rc == 0 )) || { audit_log "user_delete" "${target}" "fail" "rc=${del_rc}"; die_action "删除用户 ${target} 失败（退出码 ${del_rc}）：${del_out:-无输出}"; return 1; }
  ! user_exists "${target}" || { audit_log "user_delete" "${target}" "fail" "still_exists"; die_action "删除命令返回 0，但用户 ${target} 仍存在"; return 1; }
  audit_log "user_delete" "${target}" "ok" "rm_home=${rm_home}"
  (( rm_home )) && log "已删除用户 ${target} 及其主目录" || log "已删除用户 ${target}（主目录已保留）"

  [[ "${ADMIN_USER}" == "${target}" ]] && { ADMIN_USER=""; auto_detect_admin; }
  if (( in_allowusers )); then
    warn "提示：${target} 仍在 sshd AllowUsers 白名单中（如不清理，sshd 配置将残留已删账号）。"
    if ask_yesno "是否立即重新应用 SSH 加固以从 AllowUsers 中清理 ${target}？" n; then
      cur_port="$(sshd_port)"
      if [[ -n "${cur_port}" ]]; then
        ssh_harden "${cur_port}" || warn "SSH 加固未完成，请稍后前往主菜单 5 重新应用以清理 AllowUsers。"
      else
        warn "无法读取当前 sshd 端口（sshd -T 失败），请前往主菜单 5 手动处理。"
      fi
    else
      warn "已跳过自动清理；请前往主菜单 5 重新应用 SSH 加固以从 AllowUsers 中清理 ${target}。"
    fi
  fi
  return 0
}

ensure_user_target() {
  _admin_ready && return 0
  user_do_switch || return 1
  need_admin
}

user_run_with_admin() {
  ensure_user_target || return 0
  "$1"
}

user_menu() {
  local pw sudo_st keys eff matched title_tag dash
  local st_pw st_grp st_sudo st_key st_au
  auto_detect_admin
  while :; do
    dash="$(ui_badge none "—（先选 1 指定或执行操作时选择）")"
    st_pw="${dash}"; st_grp="${dash}"; st_sudo="${dash}"; st_key="${dash}"; st_au="${dash}"
    if [[ -n "${ADMIN_USER}" ]] && user_exists "${ADMIN_USER}"; then
      pw="$(pw_state "${ADMIN_USER}")"; sudo_st="$(sudo_state "${ADMIN_USER}")"
      keys="$(ak_count)"; eff="$(ssh_eff)"
      title_tag="${C_G}${ADMIN_USER}${C_0}"
      case "${pw}" in
        P)  st_pw="$(ui_badge ok "已设置")" ;;
        L)  st_pw="$(ui_badge warn "已锁定（L）")" ;;
        NP) st_pw="$(ui_badge warn "未设置（NP）")" ;;
        *)  st_pw="$(ui_badge none "${pw}")" ;;
      esac
      user_in_sudo_group "${ADMIN_USER}" && st_grp="$(ui_badge ok "在 sudo 组")" || st_grp="$(ui_badge none "不在 sudo 组")"
      case "${sudo_st}" in
        yes) st_sudo="$(ui_badge ok "开（NOPASSWD 生效）")" ;;
        no)  st_sudo="$(ui_badge none "关（需密码）")" ;;
        *)   st_sudo="$(ui_badge warn "未知（sudo -l 查询失败）")" ;;
      esac
      [[ "${keys}" -gt 0 ]] && st_key="$(ui_badge ok "${keys} 把")" || st_key="$(ui_badge warn "0 把")"
      if [[ -z "${eff}" ]]; then
        st_au="$(ui_badge warn "未知（sshd -T 失败）")"
      elif ! ssh_allowusers_has_directive "${eff}"; then
        st_au="$(ui_badge none "未限制（未配置 AllowUsers）")"
      else
        matched="$(user_allowusers_matched_tokens "${ADMIN_USER}" "${eff}")"
        [[ -n "${matched}" ]] && st_au="$(ui_badge ok "命中（${matched}）")" || st_au="$(ui_badge warn "未命中（不在白名单）")"
      fi
    elif [[ -n "${ADMIN_USER}" ]]; then
      title_tag="${C_Y}${ADMIN_USER}（不存在）${C_0}"
    else
      title_tag="${C_Y}未指定${C_0}"
    fi

    scr_clear
    ui_box_top "用户、密码、sudo 与密钥 · ${title_tag}"
    ui_box_sec "当前目标状态"
    ui_box_kv "登录密码"   "${st_pw}"
    ui_box_kv "sudo 组"    "${st_grp}"
    ui_box_kv "sudo 免密"  "${st_sudo}"
    ui_box_kv "公钥"       "${st_key}"
    ui_box_kv "AllowUsers" "${st_au}"
    ui_box_sec "操作"
    ui_box_item 1 "切换 / 新建用户"
    ui_box_item 2 "设置或修改密码（含 root / 锁定）"
    ui_box_item 3 "sudo 权限与免密管理"
    ui_box_item 4 "追加公钥"
    ui_box_item 5 "删除公钥（按行）"
    ui_box_item 6 "查看 authorized_keys"
    ui_box_item 7 "查看系统用户总览（只读）"
    ui_box_item 8 "删除普通用户（高危）"
    ui_box_quit
    ui_box_end
    ask_menu "选择操作" 8
    case "${UI_REPLY}" in
      0) return 0 ;;
      1) act user_do_switch ;;
      2) act user_do_password_menu ;;
      3) act user_run_with_admin user_do_sudo_menu ;;
      4) act user_run_with_admin user_do_key_add ;;
      5) act user_run_with_admin user_do_key_del ;;
      6) act user_run_with_admin user_do_show_keys ;;
      7) act user_do_overview ;;
      8) act user_do_delete ;;
    esac
    page_wait "按回车返回用户菜单…"
  done
}

