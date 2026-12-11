# ============ 模块 4：用户、密码、sudo 和密钥 ============
_user_pw_manual() {
  local target="$1"
  if ! passwd "${target}"; then
    die_action "passwd 未完成（退出码非零）：密码未改动或强度不足被拒，见上方输出"
    return 1
  fi
  if [[ "$(pw_state "${target}")" != "P" ]]; then
    warn "passwd 已返回，但 passwd -S 仍显示非可用密码（$(pw_state "${target}")），请再执行一次 passwd ${target}"
    return 1
  fi
  return 0
}

_user_pw_random() {
  local target="$1" pw out rc=0
  pw="$(gen_random_pw)"
  if (( ${#pw} < 20 )); then
    die_action "生成随机密码失败（长度 ${#pw}），未改动账户"
    return 1
  fi
  printf '%s生成的密码（仅显示这一次，请立即保存到密码管理器）：%s%s%s\n' "${C_Y}" "${C_B}" "${pw}" "${C_0}"
  # 捕获 chpasswd 的输出：失败原因在它的 stderr（常见：PAM 拒收弱密码、rootfs 只读、用户不存在）
  out="$(printf '%s:%s\n' "${target}" "${pw}" | chpasswd 2>&1)" || rc=$?
  unset pw
  if (( rc != 0 )); then
    die_action "设置密码失败（chpasswd 退出码 ${rc}）：${out:-无输出}"
    return 1
  fi
  if [[ "$(pw_state "${target}")" != "P" ]]; then
    die_action "chpasswd 返回 0，但 passwd -S 仍显示非可用密码；请手动执行 passwd ${target}"
    return 1
  fi
  printf '%s密码已设置（passwd -S 已确认）%s\n' "${C_G}" "${C_0}"
  return 0
}

_user_pw_lock() {
  local target="$1" st out rc=0
  st="$(pw_state "${target}")"
  if [[ "${st}" == "L" ]]; then
    log "用户 ${target} 密码已处于锁定状态（passwd -S = L）"
    return 0
  fi
  if [[ "${target}" == "root" ]]; then
    warn "锁定 root 密码后，将无法通过 root 密码登录或 su 密码验证（SSH 公钥配置不受影响）"
  else
    warn "锁定 ${target} 密码后，需要密码的 sudo 与密码登录将不可用（SSH 公钥登录不受影响）"
  fi
  if ! ask_yesno "确认执行 passwd -l ${target} 锁定密码？" n; then
    log "已取消锁定密码"
    return 0
  fi
  out="$(passwd -l "${target}" 2>&1)" || rc=$?
  if (( rc != 0 )); then
    die_action "锁定密码失败（passwd -l 退出码 ${rc}）：${out:-无输出}"
    return 1
  fi
  st="$(pw_state "${target}")"
  if [[ "${st}" != "L" ]]; then
    die_action "passwd -l 返回 0，但 passwd -S 为 ${st}（预期 L）"
    return 1
  fi
  log "已锁定 ${target} 密码（passwd -S 已确认为 L）"
  return 0
}

_user_pw_unlock() {
  local target="$1" st out rc=0
  st="$(pw_state "${target}")"
  if [[ "${st}" == "P" ]]; then
    log "用户 ${target} 密码已处于可用状态（passwd -S = P），无需解锁"
    return 0
  fi
  if [[ "${st}" == "NP" ]]; then
    warn "用户 ${target} 当前为空密码状态（NP），请先使用手动输入或随机密码设置密码"
    return 0
  fi
  if ! ask_yesno "确认执行 passwd -u ${target} 解锁密码？" n; then
    log "已取消解锁密码"
    return 0
  fi
  out="$(passwd -u "${target}" 2>&1)" || rc=$?
  if (( rc != 0 )); then
    die_action "解锁密码失败（passwd -u 退出码 ${rc}）：${out:-无输出}"
    return 1
  fi
  st="$(pw_state "${target}")"
  if [[ "${st}" == "L" ]]; then
    die_action "passwd -u 返回 0，但 passwd -S 仍为 L"
    return 1
  fi
  log "已解锁 ${target} 密码（当前 passwd -S = ${st}）"
  return 0
}

user_do_password() {   # 标准初始化第 4 步直接调用：为 ADMIN_USER 设置密码
  local op
  need_admin || return 1
  ui_item 1 "自己输入（转发 passwd）"
  ui_item 2 "生成随机密码（22 位，仅显示一次）"
  ui_quit "取消"
  ask_menu "选择" 2 "取消"
  op="${UI_REPLY}"
  [[ "${op}" == "0" ]] && { warn "已取消设置密码"; return 1; }
  if [[ "${op}" == "2" ]]; then
    _user_pw_random "${ADMIN_USER}"
  else
    _user_pw_manual "${ADMIN_USER}"
  fi
}

user_do_password_menu() {   # 菜单 4 项 2：支持当前管理用户 / root，及设密 / 锁 / 解锁
  local target="" op pw_t
  ui_box_top "密码与锁定管理"
  ui_box_line "${C_D}提示：Linux 仅在 /etc/shadow 保存密码单向哈希，无法反查明文密码。${C_0}"
  ui_box_sec "选择操作对象"
  if [[ -n "${ADMIN_USER}" ]] && user_exists "${ADMIN_USER}" && user_is_nonroot "${ADMIN_USER}"; then
    ui_box_item 1 "当前管理用户：${ADMIN_USER}（passwd -S = $(pw_state "${ADMIN_USER}")）"
  else
    ui_box_item 1 "先选择 / 新建普通用户"
  fi
  ui_box_item 2 "root（passwd -S = $(pw_state root)）"
  ui_box_quit "取消"
  ui_box_end
  ask_menu "选择操作对象" 2
  case "${UI_REPLY}" in
    0) return 0 ;;
    1)
      if [[ -n "${ADMIN_USER}" ]] && user_exists "${ADMIN_USER}" && user_is_nonroot "${ADMIN_USER}"; then
        target="${ADMIN_USER}"
      else
        user_do_switch || return 0
        if [[ -n "${ADMIN_USER}" ]] && user_exists "${ADMIN_USER}" && user_is_nonroot "${ADMIN_USER}"; then
          target="${ADMIN_USER}"
        else
          return 0
        fi
      fi
      ;;
    2) target="root" ;;
  esac
  user_exists "${target}" || { die_action "用户 ${target} 不存在"; return 1; }
  pw_t="$(pw_state "${target}")"
  ui_box_top "密码操作 · ${target}"
  ui_box_kv "密码状态" "passwd -S = ${pw_t}"
  ui_box_sec "操作"
  ui_box_item 1 "手动输入设置 / 修改密码（转发 passwd）"
  ui_box_item 2 "生成 22 位随机密码（仅显示一次）"
  ui_box_item 3 "锁定密码（passwd -l）"
  ui_box_item 4 "解锁密码（passwd -u）"
  ui_box_quit "取消"
  ui_box_end
  ask_menu "选择密码操作" 4
  op="${UI_REPLY}"
  case "${op}" in
    0) return 0 ;;
    1) _user_pw_manual "${target}" ;;
    2) _user_pw_random "${target}" ;;
    3) _user_pw_lock "${target}" ;;
    4) _user_pw_unlock "${target}" ;;
  esac
}

gen_random_pw() {
  # 22 位随机密码（大小写+数字）；openssl 不可用时退回 /dev/urandom
  if command -v openssl >/dev/null 2>&1; then
    openssl rand -base64 24 | tr -dc 'A-Za-z0-9' | cut -c1-22
  else
    # 不能写 `tr -dc ... < /dev/urandom | head -c 22`：head 读够就退出，tr 收到 SIGPIPE（141），
    # 在 set -o pipefail 下 `pw="$(gen_random_pw)"` 赋值失败 → set -e 直接中止脚本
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
  u="${ADMIN_USER}"
  f="${SUDOERS_D_DIR}/${u}"
  st="$(sudo_state "${u}")"
  if [[ "${mode}" == "enable" ]]; then
    case "${st}" in
      unknown) warn "无法查询 ${u} 的 sudo 有效权限（sudo -l 失败），拒绝开启"; return 1 ;;
      yes)     log "sudo 免密：已开启（已满足）"; return 0 ;;
      *)       new="yes" ;;
    esac
  else
    case "${st}" in
      unknown) warn "无法查询 ${u} 的 sudo 有效权限（sudo -l 失败），拒绝切换"; return 1 ;;
      yes) new="no" ;;
      *)   new="yes" ;;
    esac
    log "sudo 免密当前有效状态：${st}（本项目管理的文件：${f}）"
    if ! ask_yesno "把 sudo 免密从 ${st} 切换为 ${new}？" n; then return 0; fi
  fi
  if [[ "${new}" == "yes" ]]; then
    backup_file "${f}" >/dev/null || true
    if ! printf '%s ALL=(ALL) NOPASSWD: ALL\n' "${u}" > "${f}"; then
      die_action "写入 ${f} 失败（检查 ${SUDOERS_D_DIR} 是否可写、磁盘是否只读）"
      return 1
    fi
    if ! { chmod 0440 "${f}" && chown root:root "${f}" && visudo -c >/dev/null 2>&1; }; then
      rm -f "${f}"
      die_action "sudoers 校验失败（权限或语法），已删除 ${f}；请勿破坏 sudo"
      return 1
    fi
    st="$(sudo_state "${u}")"
    if [[ "${st}" != "yes" ]]; then
      die_action "已写入 ${f} 但 sudo -l 仍显示 NOPASSWD 未生效（${st}）：确认 /etc/sudoers 里 includedir 未被注释"
      return 1
    fi
    log "已开启免密并通过 sudo -l 确认：${f}"
  else
    if [[ -f "${f}" ]]; then
      backup_file "${f}" >/dev/null || true
      rm -f "${f}"
      if ! visudo -c >/dev/null 2>&1; then
        die_action "删除 ${f} 后 sudoers 校验失败，请立即检查 ${SUDOERS_D_DIR}/"
        return 1
      fi
      log "已删除本项目管理的 ${f}"
    else
      log "本项目未管理 ${f}（免密可能来自其他 sudoers 规则），不删除其他文件"
    fi
    st="$(sudo_state "${u}")"
    if [[ "${st}" == "yes" ]]; then
      warn "重新查询后 ${u} 的 NOPASSWD 仍然有效：其他 sudoers 规则仍在放行免密（本程序未改动它们）"
    elif [[ "${st}" == "unknown" ]]; then
      warn "重新查询 sudo 权限失败，无法确认免密是否已关闭，请手动核对 sudoers"
    else
      log "重新查询确认：${u} 已无 NOPASSWD 免密"
    fi
  fi
  return 0
}

user_do_sudo_group() {
  local u out rc=0
  need_admin || return 1
  u="${ADMIN_USER}"
  user_is_nonroot "${u}" || { die_action "拒绝修改非普通用户 ${u} 的 sudo 组"; return 1; }
  if user_in_sudo_group "${u}"; then
    if is_sole_allowusers_nonroot "${u}"; then
      die_action "硬拦截：${u} 是 sshd AllowUsers 中唯一的非 root 管理员，禁止移出 sudo 组（否则将失去特权管理能力）"
      return 1
    fi
    if ! ask_yesno "当前 ${u} 在 sudo 组中，确认移出 sudo 组？" n; then
      return 0
    fi
    if command -v gpasswd >/dev/null 2>&1; then
      out="$(gpasswd -d "${u}" sudo 2>&1)" || rc=$?
    elif command -v deluser >/dev/null 2>&1; then
      out="$(deluser "${u}" sudo 2>&1)" || rc=$?
    else
      die_action "未找到 gpasswd 或 deluser 命令，无法移出 sudo 组"
      return 1
    fi
    if (( rc != 0 )); then
      die_action "将 ${u} 移出 sudo 组失败（退出码 ${rc}）：${out:-无输出}"
      return 1
    fi
    if user_in_sudo_group "${u}"; then
      die_action "移出命令返回 0，但复查 ${u} 仍在 sudo 组中"
      return 1
    fi
    log "已将 ${u} 移出 sudo 组"
    if [[ "$(sudo_state "${u}")" == "yes" ]]; then
      warn "注意：${u} 当前仍存在有效的 NOPASSWD 免密规则（如 ${SUDOERS_D_DIR}/${u}）"
    fi
  else
    if ! ask_yesno "当前 ${u} 不在 sudo 组中，确认加入 sudo 组？" y; then
      return 0
    fi
    out="$(usermod -aG sudo "${u}" 2>&1)" || rc=$?
    if (( rc != 0 )); then
      die_action "将 ${u} 加入 sudo 组失败（退出码 ${rc}）：${out:-无输出}"
      return 1
    fi
    if ! user_in_sudo_group "${u}"; then
      die_action "usermod 返回 0，但复查 ${u} 仍不在 sudo 组中"
      return 1
    fi
    log "已将 ${u} 加入 sudo 组"
  fi
  return 0
}

user_do_sudo_menu() {   # 菜单 4 项 3：sudo 组与 NOPASSWD 免密管理
  local u grp_badge nopw_st nopw_badge
  need_admin || return 1
  u="${ADMIN_USER}"
  if user_in_sudo_group "${u}"; then
    grp_badge="$(ui_badge ok "在 sudo 组")"
  else
    grp_badge="$(ui_badge none "不在 sudo 组")"
  fi
  nopw_st="$(sudo_state "${u}")"
  case "${nopw_st}" in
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

user_do_key_add() {
  local line added=0 ak
  local -a newl=()
  need_admin || return 1
  printf '粘贴公钥（每行一个，输入空行结束）：\n'
  while IFS= read -r line; do
    line="${line%$'\r'}"
    [[ -z "${line}" ]] && break
    if ! v_pubkey "${line}" >/dev/null 2>&1; then
      warn "跳过非法公钥行：${line:0:40}"
      continue
    fi
    newl+=("${line}")
  done
  if (( ${#newl[@]} == 0 )); then
    log "没有新增公钥（输入为空或全部非法）"
    return 0
  fi
  ak="$(ak_path)"
  [[ -n "${ak}" ]] || { die_action "无法解析 ${ADMIN_USER} 的主目录"; return 1; }
  AK_LINES=()
  if [[ -f "${ak}" ]]; then
    mapfile -t AK_LINES < "${ak}"
  fi
  local k
  for k in "${newl[@]}"; do
    AK_LINES+=("${k}")
    added=$((added + 1))
  done
  if [[ -f "${ak}" ]]; then
    backup_file "${ak}" >/dev/null || true
  fi
  ak_write_lines || return 1
  local now
  now="$(ak_count)"
  log "已追加 ${added} 个公钥到 ${ak}（当前共 ${now} 把）"
  return 0
}

user_do_key_del() {
  local ak pick del i n=0
  local -a raw=() idx=()
  need_admin || return 1
  ak="$(ak_path)"
  [[ -n "${ak}" ]] || { die_action "无法解析 ${ADMIN_USER} 的主目录"; return 1; }
  if [[ ! -f "${ak}" ]]; then
    log "尚无 ${ak}"
    return 0
  fi
  mapfile -t raw < "${ak}"
  printf '当前 authorized_keys 中的行：\n'
  for i in "${!raw[@]}"; do
    [[ -n "${raw[i]}" ]] || continue
    idx+=("${i}")
    n=$((n + 1))
    printf '  %d) %s...%s\n' "${n}" "${raw[i]:0:32}" "${raw[i]: -16}"
  done
  if (( n == 0 )); then
    log "文件为空，无可删除的行"
    return 0
  fi
  while :; do
    read -rp "删除第几行？[1-${n}]（回车=取消）: " pick || die "输入中断"
    [[ -z "${pick}" ]] && return 0
    if [[ "${pick}" =~ ^[0-9]+$ ]] && (( 10#${pick} >= 1 && 10#${pick} <= n )); then break; fi
    warn "无效输入：请输入 1-${n}"
  done
  del="${idx[10#${pick} - 1]}"
  printf '将删除：%s\n' "${raw[del]}"
  if ! ask_yesno "确认删除这一行？" n; then return 0; fi
  AK_LINES=()
  for i in "${!raw[@]}"; do
    [[ "${i}" == "${del}" ]] && continue
    AK_LINES+=("${raw[i]}")
  done
  backup_file "${ak}" >/dev/null || true
  ak_write_lines || return 1
  log "已删除 1 行，其余行与权限保持不变（当前 $(ak_count) 把）"
  return 0
}

user_do_switch() {
  local u previous="${ADMIN_USER}"
  select_admin_user --allow-new || return 0
  u="${ADMIN_USER}"
  if user_exists "${u}"; then
    log "用户 ${u} 已存在，切换为管理目标"
  else
    if ! ask_yesno "用户 ${u} 不存在，确认创建普通用户？" y; then
      ADMIN_USER="${previous}"
      return 0
    fi
    if ! add_nonroot_user "${u}"; then
      ADMIN_USER="${previous}"
      die_action "创建用户 ${u} 失败（见上方 adduser 输出）"
      return 1
    fi
    if ! user_exists "${u}"; then
      ADMIN_USER="${previous}"
      die_action "adduser 返回成功但 ${u} 仍不存在，未切换管理目标"
      return 1
    fi
    if ask_yesno "将 ${u} 加入 sudo 组？" y; then
      if ! usermod -aG sudo "${u}"; then
        ADMIN_USER="${previous}"
        die_action "用户 ${u} 已创建，但加入 sudo 组失败；请手动 usermod -aG sudo ${u}"
        return 1
      fi
      log "已创建 ${u} 并加入 sudo 组"
    else
      log "已创建普通用户 ${u}（未加入 sudo 组）"
    fi
  fi
  ADMIN_USER="${u}"
  return 0
}


user_do_show_keys() {
  local ak
  ak="$(ak_path)"
  if [[ -z "${ak}" || ! -f "${ak}" ]]; then
    log "尚无 ${ak:-authorized_keys}"
    return 0
  fi
  printf '%s── %s ──%s\n' "${C_D}" "${ak}" "${C_0}"
  local line i=0
  while IFS= read -r line; do
    [[ -n "${line}" ]] || continue
    i=$((i + 1))
    printf '  %d) %s\n' "${i}" "${line}"
  done < "${ak}"
  printf '%s' "${C_D}"
  ls -l "${ak}" 2>/dev/null || true
  printf '%s' "${C_0}"
  return 0
}

_pad_col() {
  local s="$1" target_w="$2" pad
  _disp_w "${s}"
  pad=$(( target_w - DW ))
  (( pad < 1 )) && pad=1
  printf '%s%*s' "${s}" "${pad}" ''
}

_user_allowusers_col() {
  local u="$1" eff="$2" matched
  if [[ -z "${eff}" ]]; then
    printf '未知'
  elif ! ssh_allowusers_has_directive "${eff}"; then
    printf '未限制'
  else
    matched="$(user_allowusers_matched_tokens "${u}" "${eff}")"
    if [[ -n "${matched}" ]]; then
      if [[ "${matched}" == "${u}" ]]; then
        printf '允许'
      else
        printf '允许(%s)' "${matched}"
      fi
    else
      printf '未列入'
    fi
  fi
}

_user_sess_count() {
  local u="$1" who_out="$2" n
  if ! command -v who >/dev/null 2>&1; then
    printf '?'
    return 0
  fi
  [[ -n "${who_out}" ]] || { printf '0'; return 0; }
  n="$(awk -v u="${u}" '$1==u{c++} END{print c+0}' <<<"${who_out}")" || true
  printf '%s' "${n:-0}"
}

_user_proc_count() {
  local u="$1" out="" n
  if command -v pgrep >/dev/null 2>&1; then
    out="$(pgrep -u "${u}" 2>/dev/null | tr -d '\r')" || true
    [[ -n "${out}" ]] || { printf '0'; return 0; }
    n="$(grep -c '[^[:space:]]' <<<"${out}" || true)"
    printf '%s' "${n:-0}"
    return 0
  fi
  if command -v ps >/dev/null 2>&1; then
    out="$(ps -u "${u}" -o pid= 2>/dev/null | tr -d '\r')" || true
    [[ -n "${out}" ]] || { printf '0'; return 0; }
    n="$(grep -c '[^[:space:]]' <<<"${out}" || true)"
    printf '%s' "${n:-0}"
    return 0
  fi
  printf '?'
}

user_do_overview() {   # 菜单 4 项 7：只读查看系统用户总览
  local eff who_out u uid grp_s pw pw_s nopw_s keys_s au_s sess_n proc_n act_s
  local -a users=() humans=()
  eff="$(ssh_eff)"
  if command -v who >/dev/null 2>&1; then
    who_out="$(who 2>/dev/null | tr -d '\r')" || true
  else
    who_out=""
  fi
  if user_exists root; then
    users+=("root")
  fi
  mapfile -t humans < <(human_users | LC_ALL=C sort)
  for u in "${humans[@]}"; do
    [[ -n "${u}" && "${u}" != "root" ]] && users+=("${u}")
  done
  printf '%s── 系统用户总览（只读） ──%s\n' "${C_B}" "${C_0}"
  if (( ${#users[@]} == 0 )); then
    log "未发现 root 或可登录普通用户"
    return 0
  fi
  printf '  %s%s%s%s%s%s%s%s\n' \
    "$(_pad_col "用户名" 14)" \
    "$(_pad_col "UID" 7)" \
    "$(_pad_col "sudo组" 8)" \
    "$(_pad_col "密码" 10)" \
    "$(_pad_col "免密" 6)" \
    "$(_pad_col "公钥" 7)" \
    "$(_pad_col "AllowUsers" 16)" \
    "会话/进程"
  for u in "${users[@]}"; do
    uid="$(id -u "${u}" 2>/dev/null || printf '?')"
    if [[ "${uid}" == "0" ]]; then
      grp_s="UID0"
      nopw_s="UID0"
    else
      if user_in_sudo_group "${u}"; then grp_s="是"; else grp_s="否"; fi
      case "$(sudo_state "${u}")" in
        yes) nopw_s="开" ;;
        no)  nopw_s="关" ;;
        *)   nopw_s="未知" ;;
      esac
    fi
    pw="$(pw_state "${u}")"
    case "${pw}" in
      P)  pw_s="已设(P)" ;;
      L)  pw_s="锁定(L)" ;;
      NP) pw_s="空(NP)" ;;
      *)  pw_s="${pw}" ;;
    esac
    keys_s="$(user_ak_count "${u}")把"
    au_s="$(_user_allowusers_col "${u}" "${eff}")"
    sess_n="$(_user_sess_count "${u}" "${who_out}")"
    proc_n="$(_user_proc_count "${u}")"
    act_s="${sess_n}会话/${proc_n}进程"
    printf '  %s%s%s%s%s%s%s%s\n' \
      "$(_pad_col "${u}" 14)" \
      "$(_pad_col "${uid}" 7)" \
      "$(_pad_col "${grp_s}" 8)" \
      "$(_pad_col "${pw_s}" 10)" \
      "$(_pad_col "${nopw_s}" 6)" \
      "$(_pad_col "${keys_s}" 7)" \
      "$(_pad_col "${au_s}" 16)" \
      "${act_s}"
  done
  printf '\n  %s注：Linux 仅在 /etc/shadow 保存密码单向哈希，无法反查明文密码（P=已设密码，L=已锁定，NP=空密码）。%s\n' "${C_D}" "${C_0}"
  return 0
}

user_do_delete() {   # 菜单 4 项 8：高危删除普通用户（含三道 fail-closed 硬拦截）
  local target uid eff pids proc_detail confirm_u="" rm_home=0 in_allowusers=0 sudoers_f del_out="" del_rc=0
  local -a cands=()
  mapfile -t cands < <(human_users | LC_ALL=C sort)
  if (( ${#cands[@]} == 0 )); then
    log "当前无可删除的可登录普通用户（已排除 root 与 UID < 1000 系统账号）"
    return 0
  fi
  printf '%s可删除的普通用户（已排除 root 与 UID < 1000 系统账号）：%s\n' "${C_B}" "${C_0}"
  local i=1 c
  for c in "${cands[@]}"; do
    printf '  %d) %s (UID %s)\n' "${i}" "${c}" "$(id -u "${c}" 2>/dev/null || printf '?')"
    i=$((i + 1))
  done
  ui_quit
  ask_menu "选择要删除的普通用户" "${#cands[@]}" "取消"
  [[ "${UI_REPLY}" == "0" ]] && return 0
  target="${cands[UI_REPLY - 1]}"

  user_exists "${target}" || { die_action "用户 ${target} 不存在"; return 1; }
  uid="$(id -u "${target}" 2>/dev/null || true)"
  if [[ ! "${uid}" =~ ^[0-9]+$ ]] || (( uid < 1000 || uid >= 60000 )) || [[ "${target}" == "root" ]]; then
    die_action "硬拦截：仅允许删除 UID 1000-59999 的普通用户（拒绝操作 ${target}）"
    return 1
  fi

  # 硬拦截 1：禁止删除当前登录操作用户
  if is_current_operator_user "${target}"; then
    die_action "硬拦截：禁止删除当前登录操作用户 ${target}（SUDO_USER / logname / who 命中）"
    return 1
  fi

  # 硬拦截 2：禁止删除 AllowUsers 中唯一的非 root 用户
  eff="$(ssh_eff)"
  if is_sole_allowusers_nonroot "${target}" "${eff}"; then
    die_action "硬拦截：${target} 是 sshd AllowUsers 中唯一的非 root 用户，禁止删除（请先添加并验证其他管理员）"
    return 1
  fi

  # 硬拦截 3：sshd -T 失败且全机仅剩这 1 个可登录普通用户
  if [[ -z "${eff}" ]] && (( ${#cands[@]} <= 1 )); then
    die_action "硬拦截：sshd -T 读取失败且全机仅剩 ${target} 1 个可登录普通用户，拒绝删除（防锁死）"
    return 1
  fi

  # 检查活跃进程
  if command -v pgrep >/dev/null 2>&1; then
    pids="$(pgrep -u "${target}" 2>/dev/null | tr -d '\r')" || true
    if [[ -n "${pids}" ]]; then
      warn "检测到用户 ${target} 当前存在活跃进程："
      proc_detail="$(ps -u "${target}" -o pid=,comm=,args= 2>/dev/null | tr -d '\r')" || true
      if [[ -n "${proc_detail}" ]]; then
        printf '%s\n' "${proc_detail}"
      else
        printf '%s\n' "${pids}"
      fi
      if ! ask_yesno "该用户仍有活跃进程，确认继续删除 ${target}？" n; then
        log "已取消删除 ${target}"
        return 0
      fi
    fi
  fi

  read -rp "高危操作：输入目标用户名 ${target} 全拼以确认删除（回车=取消）: " confirm_u || die "输入中断"
  if [[ "${confirm_u}" != "${target}" ]]; then
    log "用户名不匹配，已取消删除 ${target}"
    return 0
  fi

  if ask_yesno "同时删除 ${target} 的主目录（默认保留）？" n; then
    rm_home=1
  fi

  if user_in_allowusers "${target}" "${eff}"; then
    in_allowusers=1
  fi

  sudoers_f="${SUDOERS_D_DIR}/${target}"
  if [[ -f "${sudoers_f}" ]]; then
    backup_file "${sudoers_f}" >/dev/null || { die_action "备份 ${sudoers_f} 失败，已中止删除"; return 1; }
    if ! rm -f -- "${sudoers_f}"; then
      die_action "删除 ${sudoers_f} 失败，已中止删除用户"
      return 1
    fi
    if ! visudo -c >/dev/null 2>&1; then
      die_action "删除 ${sudoers_f} 后 visudo -c 校验失败，已中止删除用户；备份位于 ${BK_ROOT}/"
      return 1
    fi
    log "已备份并清理 ${sudoers_f}（visudo -c 通过）"
  fi

  if command -v deluser >/dev/null 2>&1; then
    if (( rm_home )); then
      del_out="$(deluser --remove-home "${target}" 2>&1)" || del_rc=$?
    else
      del_out="$(deluser "${target}" 2>&1)" || del_rc=$?
    fi
  elif command -v userdel >/dev/null 2>&1; then
    if (( rm_home )); then
      del_out="$(userdel -r "${target}" 2>&1)" || del_rc=$?
    else
      del_out="$(userdel "${target}" 2>&1)" || del_rc=$?
    fi
  else
    die_action "未找到 deluser 或 userdel 命令，无法删除用户"
    return 1
  fi
  if (( del_rc != 0 )); then
    die_action "删除用户 ${target} 失败（退出码 ${del_rc}）：${del_out:-无输出}"
    return 1
  fi
  if user_exists "${target}"; then
    die_action "删除命令返回 0，但用户 ${target} 仍存在"
    return 1
  fi
  if (( rm_home )); then
    log "已删除用户 ${target} 及其主目录"
  else
    log "已删除用户 ${target}（主目录已保留）"
  fi

  if [[ "${ADMIN_USER}" == "${target}" ]]; then
    ADMIN_USER=""
    auto_detect_admin
  fi
  if (( in_allowusers )); then
    warn "提示：${target} 仍在 sshd AllowUsers 白名单中（本菜单不自动修改 sshd 配置）；请前往主菜单 5 重新应用 SSH 加固以清理白名单。"
  fi
  return 0
}

ensure_user_target() {
  if [[ -n "${ADMIN_USER}" ]] && user_exists "${ADMIN_USER}" && user_is_nonroot "${ADMIN_USER}"; then
    return 0
  fi
  user_do_switch || return 1
  need_admin
}

user_run_with_admin() {
  local fn="$1"
  ensure_user_target || return 0
  "${fn}"
}

user_menu() {
  local pw sudo_st keys eff matched title_tag
  local st_pw st_grp st_sudo st_key st_au
  auto_detect_admin
  while :; do
    if [[ -n "${ADMIN_USER}" ]] && user_exists "${ADMIN_USER}"; then
      pw="$(pw_state "${ADMIN_USER}")"
      sudo_st="$(sudo_state "${ADMIN_USER}")"
      keys="$(ak_count)"
      eff="$(ssh_eff)"
      title_tag="${C_G}${ADMIN_USER}${C_0}"
    elif [[ -n "${ADMIN_USER}" ]]; then
      pw=""; sudo_st=""; keys=""; eff=""
      title_tag="${C_Y}${ADMIN_USER}（不存在）${C_0}"
    else
      pw=""; sudo_st=""; keys=""; eff=""
      title_tag="${C_Y}未指定${C_0}"
    fi

    scr_clear
    ui_box_top "用户、密码、sudo 与密钥 · ${title_tag}"
    ui_box_sec "当前目标状态"
    if [[ -z "${ADMIN_USER}" ]] || ! user_exists "${ADMIN_USER}"; then
      st_pw="$(ui_badge none "—（先选 1 指定或执行操作时选择）")"
      ui_box_kv "登录密码"   "${st_pw}"
      ui_box_kv "sudo 组"    "${st_pw}"
      ui_box_kv "sudo 免密"  "${st_pw}"
      ui_box_kv "公钥"       "${st_pw}"
      ui_box_kv "AllowUsers" "${st_pw}"
    else
      case "${pw}" in
        P)  st_pw="$(ui_badge ok "已设置")" ;;
        L)  st_pw="$(ui_badge warn "已锁定（L）")" ;;
        NP) st_pw="$(ui_badge warn "未设置（NP）")" ;;
        *)  st_pw="$(ui_badge none "${pw}")" ;;
      esac
      if user_in_sudo_group "${ADMIN_USER}"; then
        st_grp="$(ui_badge ok "在 sudo 组")"
      else
        st_grp="$(ui_badge none "不在 sudo 组")"
      fi
      case "${sudo_st}" in
        yes) st_sudo="$(ui_badge ok "开（NOPASSWD 生效）")" ;;
        no)  st_sudo="$(ui_badge none "关（需密码）")" ;;
        *)   st_sudo="$(ui_badge warn "未知（sudo -l 查询失败）")" ;;
      esac
      if [[ "${keys}" -gt 0 ]]; then
        st_key="$(ui_badge ok "${keys} 把")"
      else
        st_key="$(ui_badge warn "0 把")"
      fi
      if [[ -z "${eff}" ]]; then
        st_au="$(ui_badge warn "未知（sshd -T 失败）")"
      elif ! ssh_allowusers_has_directive "${eff}"; then
        st_au="$(ui_badge none "未限制（未配置 AllowUsers）")"
      else
        matched="$(user_allowusers_matched_tokens "${ADMIN_USER}" "${eff}")"
        if [[ -n "${matched}" ]]; then
          st_au="$(ui_badge ok "命中（${matched}）")"
        else
          st_au="$(ui_badge warn "未命中（不在白名单）")"
        fi
      fi
      ui_box_kv "登录密码"   "${st_pw}"
      ui_box_kv "sudo 组"    "${st_grp}"
      ui_box_kv "sudo 免密"  "${st_sudo}"
      ui_box_kv "公钥"       "${st_key}"
      ui_box_kv "AllowUsers" "${st_au}"
    fi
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

