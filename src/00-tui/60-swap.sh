# ============ 模块 7：Swap（子 shell 内运行，选项与 trap 不外泄） ============
SWAP_FSTAB="/etc/fstab"
SWAP_SYSCTL_CONF="/etc/sysctl.d/99-swappiness.conf"
SWAP_SWAPPINESS_RE='^([0-9]|[1-9][0-9]|100)$'
SWAP_MIN_MB=64
SWAP_WARN_FREE_MB=2048
SWAP_ANSWER=""
SWAP_PARTIAL_FILE=""
SWAP_FSTAB_BAK=""
SWAP_FSTAB_BAK_COUNT=0
SWAP_FSTAB_BASELINE=0

swap_info() { printf '%s\n' "$*"; }
swap_ok()   { printf '  %s\n' "$(ui_badge ok "$*")"; }
swap_warn() { printf '  %s\n' "$(ui_badge warn "$*")" >&2; }
swap_err()  { printf '  %s\n' "$(ui_badge err "$*")" >&2; }
swap_die()  { swap_err "$*"; exit 1; }

swap_cleanup() {
  local rc=$?
  if [[ -n "${SWAP_PARTIAL_FILE}" ]]; then
    swapoff "${SWAP_PARTIAL_FILE}" 2>/dev/null || true
    rm -f -- "${SWAP_PARTIAL_FILE}"
    swap_err "操作未完成，已清理残留文件: ${SWAP_PARTIAL_FILE}"
    if [[ -n "${SWAP_FSTAB_BAK}" && -f "${SWAP_FSTAB_BAK}" ]]; then
      swap_err "如 fstab 异常，可用备份恢复: cp -a ${SWAP_FSTAB_BAK} ${SWAP_FSTAB}"
    fi
  fi
  exit "${rc}"
}

swap_ask_value() {   # "提示" "校验正则" "默认值"（默认值必填：留空即取它）
  local prompt="$1" regex="$2" default="$3" input
  while true; do
    printf '%s（回车=默认 %s）: ' "${prompt}" "${default}"
    read -r input || swap_die "输入中断，退出"
    input="${input:-${default}}"
    [[ "${input}" =~ ${regex} ]] && { SWAP_ANSWER="${input}"; return 0; }
    swap_warn "输入无效，请重新输入"
  done
}

swap_get_mem_mb()     { LC_ALL=C free -m | awk '/^Mem:/{print $2}'; }
swap_get_mem_h()      { LC_ALL=C free -h | awk '/^Mem:/{print $2}'; }
swap_get_swappiness() { sysctl -n vm.swappiness 2>/dev/null || echo '?'; }
swap_get_swappiness_default() { local v; v=$(swap_get_swappiness); [[ "${v}" =~ ^[0-9]+$ ]] && echo "${v}" || echo 10; }
swap_active_files()   { awk 'NR>1 && $2=="file"{print $1}' /proc/swaps; }
swap_is_active()      { awk -v p="$1" 'NR>1 && $2=="file" && $1==p{f=1} END{exit (f?0:1)}' /proc/swaps; }
swap_show_free_h()    { free -h | sed -n '1,3p' | sed 's/^/  /'; }
swap_get_fstype_of()  { findmnt -n -o FSTYPE "$1" 2>/dev/null; }
swap_get_avail_mb()   { df -BM --output=avail "$1" | awk 'NR==2{gsub(/M$/,"");print}'; }
swap_fstab_entries()  { awk '$3=="swap"{print $1}' "${SWAP_FSTAB}" 2>/dev/null; }
swap_fstab_has()      { awk -v p="$1" '$1==p{f=1} END{exit (f?0:1)}' "${SWAP_FSTAB}" 2>/dev/null; }

swap_fstab_backup() {
  SWAP_FSTAB_BAK_COUNT=$((SWAP_FSTAB_BAK_COUNT + 1))
  local stamp bak_dir bak_name; stamp="$(date +%Y%m%d-%H%M%S)"
  mkdir -p -- "${BK_ROOT}/${stamp}" || swap_die "创建备份目录 ${BK_ROOT}/${stamp} 失败"
  (( SWAP_FSTAB_BAK_COUNT > 1 )) && SWAP_FSTAB_BAK="${BK_ROOT}/${stamp}/fstab.${SWAP_FSTAB_BAK_COUNT}" \
    || SWAP_FSTAB_BAK="${BK_ROOT}/${stamp}/fstab"
  while [[ -e "${SWAP_FSTAB_BAK}" ]]; do
    SWAP_FSTAB_BAK_COUNT=$((SWAP_FSTAB_BAK_COUNT + 1))
    SWAP_FSTAB_BAK="${BK_ROOT}/${stamp}/fstab.${SWAP_FSTAB_BAK_COUNT}"
  done
  cp -a -- "${SWAP_FSTAB}" "${SWAP_FSTAB_BAK}" || swap_die "备份 ${SWAP_FSTAB} 失败"
  bak_dir="$(dirname -- "${SWAP_FSTAB_BAK}")"
  bak_name="$(basename -- "${SWAP_FSTAB_BAK}")"
  _bk_write_meta_path "${bak_dir}" "${bak_name}" "${SWAP_FSTAB}" || swap_die "写入 ${SWAP_FSTAB} 备份元数据失败"
  bk_prune
  swap_info "已备份 fstab -> ${SWAP_FSTAB_BAK}"
}

swap_fstab_prepare() {
  swap_fstab_backup
  findmnt --verify >/dev/null 2>&1
  SWAP_FSTAB_BASELINE=$?
}

swap_fstab_verify_or_restore() {
  findmnt --verify >/dev/null 2>&1 && return 0
  if (( SWAP_FSTAB_BASELINE == 0 )); then
    swap_err "fstab 校验失败，正在从备份恢复..."
    cat "${SWAP_FSTAB_BAK}" > "${SWAP_FSTAB}" || { audit_log "fstab_restore" "${SWAP_FSTAB}" "fail" "restore_failed"; swap_die "恢复 ${SWAP_FSTAB} 失败，请手动执行: cp -a ${SWAP_FSTAB_BAK} ${SWAP_FSTAB}"; }
    audit_log "fstab_restore" "${SWAP_FSTAB}" "rollback" "verify_failed"
    swap_die "fstab 已恢复原状，操作中止"
  else
    swap_warn "fstab 校验发现问题，但修改前基线同样异常（非本次修改引起），请手动检查: ${SWAP_FSTAB}"
  fi
}

swap_fstab_append() {
  swap_fstab_prepare
  printf '%s none swap sw 0 0\n' "$1" >> "${SWAP_FSTAB}" || { audit_log "fstab_append" "${SWAP_FSTAB}" "fail" "entry=$1"; swap_die "写入 ${SWAP_FSTAB} 失败"; }
  swap_fstab_verify_or_restore
  audit_log "fstab_append" "${SWAP_FSTAB}" "ok" "entry=$1"
}

swap_fstab_remove() {
  local tmp
  swap_fstab_prepare
  tmp=$(mktemp) || { audit_log "fstab_remove" "${SWAP_FSTAB}" "fail" "mktemp_failed"; swap_die "创建临时文件失败"; }
  awk -v p="$1" '$1 != p' "${SWAP_FSTAB}" > "${tmp}" || { rm -f "${tmp}"; audit_log "fstab_remove" "${SWAP_FSTAB}" "fail" "awk_failed"; swap_die "处理 ${SWAP_FSTAB} 失败"; }
  cat "${tmp}" > "${SWAP_FSTAB}" || { rm -f "${tmp}"; audit_log "fstab_remove" "${SWAP_FSTAB}" "fail" "write_failed"; swap_die "写回 ${SWAP_FSTAB} 失败，请手动检查备份: ${SWAP_FSTAB_BAK}"; }
  rm -f "${tmp}"
  swap_fstab_verify_or_restore
  audit_log "fstab_remove" "${SWAP_FSTAB}" "ok" "entry=$1"
}

swap_size_to_mb() {
  local s="$1" n
  [[ "${s}" =~ ^([0-9]+)([GgMm]?)$ ]] || return 1
  n=$((10#${BASH_REMATCH[1]}))
  [[ "${BASH_REMATCH[2],,}" == "g" ]] && echo $((n * 1024)) || echo "${n}"
}

swap_recommend_mb() {
  local mem; mem=$(swap_get_mem_mb)
  [[ "${mem}" =~ ^[0-9]+$ ]] || mem=2048
  (( mem <= 2048 )) && echo 2048 || echo 4096
}

swap_write_swappiness() {
  local val="$1"
  mkdir -p /etc/sysctl.d
  if [[ -f "${SWAP_SYSCTL_CONF}" ]] && grep -q '^vm\.swappiness' "${SWAP_SYSCTL_CONF}" 2>/dev/null; then
    sed -i "s/^vm\.swappiness.*/vm.swappiness = ${val}/" "${SWAP_SYSCTL_CONF}"
  else
    printf 'vm.swappiness = %s\n' "${val}" >> "${SWAP_SYSCTL_CONF}"
  fi
  sysctl -p "${SWAP_SYSCTL_CONF}" >/dev/null || { audit_log "swappiness_set" "${SWAP_SYSCTL_CONF}" "fail" "value=${val}"; swap_die "应用 swappiness 失败"; }
  audit_log "swappiness_set" "${SWAP_SYSCTL_CONF}" "ok" "value=${val}"
  swap_ok "swappiness 已设置为 ${val}（写入 ${SWAP_SYSCTL_CONF}）"
}

swap_delete_file() {
  local path="$1"
  if swap_is_active "${path}"; then
    swap_info "正在停用 ${path}（若 swap 正被使用可能需要一些时间）..."
    swapoff "${path}" 2>/dev/null || { audit_log "swap_delete" "${path}" "fail" "swapoff_failed"; swap_err "swapoff 失败: ${path}"; return 1; }
  fi
  rm -f -- "${path}" || { audit_log "swap_delete" "${path}" "fail" "rm_failed"; swap_err "删除文件失败: ${path}"; return 1; }
  swap_fstab_has "${path}" && swap_fstab_remove "${path}"
  audit_log "swap_delete" "${path}" "ok"
  swap_ok "已删除 ${path}"
}

swap_status_line() {
  printf '内存: %s | Swap: %s | swappiness: %s' "$(swap_get_mem_h)" "$(swap_summary)" "$(swappiness_now)"
}

swap_do_status() {
  local -a files entries
  local line
  ui_box_top "Swap 状态"
  ui_box_sec "内存使用"
  while IFS= read -r line; do ui_box_line "${line#  }"; done < <(swap_show_free_h)
  mapfile -t files < <(swap_active_files)
  ui_box_sec "已启用的 swap"
  if ((${#files[@]} > 0)); then
    while IFS= read -r line; do ui_box_line "${line}"; done < <(swapon --show)
  else
    ui_box_line "${C_D}无${C_0}"
  fi
  ui_box_sec "swappiness"
  if [[ -f "${SWAP_SYSCTL_CONF}" ]]; then
    ui_box_kv "当前值" "$(swap_get_swappiness)（配置文件: ${SWAP_SYSCTL_CONF}）"
  else
    ui_box_kv "当前值" "$(swap_get_swappiness)（无独立配置文件，使用系统默认）"
  fi
  mapfile -t entries < <(swap_fstab_entries)
  ui_box_sec "fstab 中的 swap 条目"
  if ((${#entries[@]} > 0)); then
    for line in "${entries[@]}"; do ui_box_line "${line}"; done
  else
    ui_box_line "${C_D}无${C_0}"
  fi
  ui_box_sec "根分区空间"
  line="$(df -h / | sed -n '2p')"
  [[ -n "${line}" ]] && ui_box_line "${line}" || ui_box_line "${C_D}不可用${C_0}"
  ui_box_end
}

_swap_create_core() {   # _swap_create_core <路径> <MB> <文件系统类型>
  local path="$1" size_mb="$2" fstype="$3" virt
  SWAP_PARTIAL_FILE="${path}"

  swap_info "1/5 创建文件（${size_mb}M）..."
  if ! fallocate -l "${size_mb}M" "${path}" 2>/dev/null; then
    swap_warn "fallocate 不可用（${fstype:-该文件系统}可能不支持），改用 dd 逐块写入，无进度显示，请耐心等待..."
    dd if=/dev/zero of="${path}" bs=1M count="${size_mb}" status=none 2>/dev/null || swap_die "创建文件失败"
  fi
  swap_info "2/5 设置权限（600）..."; chmod 600 "${path}" || swap_die "chmod 失败"
  swap_info "3/5 格式化为 swap..."; mkswap "${path}" >/dev/null || swap_die "mkswap 失败"
  swap_info "4/5 启用 swap..."
  if ! swapon "${path}" 2>/dev/null; then
    virt=$(systemd-detect-virt 2>/dev/null || true)
    case "${virt}" in
      openvz|lxc|lxc-libvirt|docker|podman|systemd-nspawn)
        swap_err "swapon 失败: 当前运行在 ${virt} 容器中，内核不允许自行启用 swap。"
        swap_err "此类 VPS 无法使用本流程创建 swap（如需 swap 请联系服务商）。"
        ;;
      *) swap_err "swapon 失败（未知原因），可运行 dmesg | tail 查看内核日志。" ;;
    esac
    swap_die "已清理，未对系统留下改动"
  fi
  swap_ok "  swap 已启用"

  swap_info "5/5 写入 fstab 实现开机持久化..."
  if swap_fstab_has "${path}"; then swap_warn "${SWAP_FSTAB} 已存在 ${path} 的条目，跳过写入"
  else swap_fstab_append "${path}"; fi
  SWAP_PARTIAL_FILE=""
}

swap_do_create() {
  local -a active size_opts
  local f mb mark rec_mb size_label size_mb path dir fstype avail_mb cur_sw new_sw="" i input

  mapfile -t active < <(swap_active_files)
  if ((${#active[@]} > 0)); then
    swap_warn "检测到已启用的 swap 文件:"
    printf '  %s\n' "${active[@]}"
    ask_yesno "替换 = 先删除以上 swap 文件，再创建新的。是否继续替换？" y || { swap_info "已取消。"; return 0; }
    for f in "${active[@]}"; do swap_delete_file "${f}" || swap_die "替换失败: 无法删除旧 swap 文件 ${f}"; done
  fi

  rec_mb=$(swap_recommend_mb)
  for mb in 1024 2048 4096 8192; do
    mark=""; (( mb == rec_mb )) && mark="（推荐）"
    size_opts+=("$((mb / 1024))G${mark}")
  done
  size_opts+=("自定义大小")

  while true; do
    ui_box_top "选择 Swap 大小"
    ui_box_kv "物理内存" "$(swap_get_mem_h)"
    ui_box_sec "可选容量"
    for i in "${!size_opts[@]}"; do ui_box_item "$((i + 1))" "${size_opts[$i]}"; done
    ui_box_quit "取消"
    ui_box_end
    printf '请输入编号 [0-%d]（回车=取消）: ' "${#size_opts[@]}"
    read -r input || swap_die "输入中断，退出"
    input="${input//[[:space:]]/}"
    [[ -n "${input}" ]] || { swap_info "已取消。"; return 0; }
    if [[ "${input}" =~ ^[0-9]+$ ]]; then
      if (( 10#${input} == 0 )); then swap_info "已取消。"; return 0; fi
      if (( 10#${input} >= 1 && 10#${input} <= ${#size_opts[@]} )); then
        size_label="${size_opts[10#${input} - 1]}"; break
      fi
    fi
    swap_warn "无效输入: ${input}（请输入 0-${#size_opts[@]} 的编号）"
  done
  case "${size_label}" in
    "1G"*) size_mb=1024 ;; "2G"*) size_mb=2048 ;; "4G"*) size_mb=4096 ;; "8G"*) size_mb=8192 ;;
    *)
      while true; do
        swap_ask_value "自定义大小 例如 2G、512M，纯数字按 MB 计算" '^[0-9]+[GgMm]?$' "1024"
        size_mb=$(swap_size_to_mb "$SWAP_ANSWER") || { swap_warn "无法解析大小"; continue; }
        (( size_mb >= SWAP_MIN_MB )) && break
        swap_warn "Swap 至少需要 ${SWAP_MIN_MB}MB"
      done
      ;;
  esac

  while true; do
    swap_ask_value "Swap 文件路径" '^/[A-Za-z0-9._/-]+$' '/swapfile'
    path=$SWAP_ANSWER
    [[ "${path}" != *".."* && "${path}" != */ ]] || { swap_warn "路径不合法（不能包含 .. 或以 / 结尾）"; continue; }
    dir=$(dirname -- "${path}")
    [[ -d "${dir}" ]] || { swap_warn "目录不存在: ${dir}"; continue; }
    [[ ! -e "${path}" ]] || { swap_warn "文件已存在: ${path}（请换一个路径，或先用「删除」功能清理）"; continue; }
    break
  done

  fstype=$(swap_get_fstype_of "${dir}")
  case "${fstype}" in
    btrfs|zfs) swap_die "文件系统 ${fstype} 不支持常规方式的 swap 文件（${dir} 所在分区），本程序不处理。" ;;
    "")        swap_warn "无法识别 ${dir} 的文件系统类型，将继续尝试。" ;;
  esac

  avail_mb=$(swap_get_avail_mb "${dir}")
  [[ "${avail_mb}" =~ ^[0-9]+$ ]] || swap_die "无法获取磁盘剩余空间"
  (( size_mb <= avail_mb )) || { swap_err "空间不足: 需要 ${size_mb}M，该分区仅剩 ${avail_mb}M"; return 1; }
  if (( avail_mb - size_mb < SWAP_WARN_FREE_MB )); then
    swap_warn "创建后该分区剩余空间仅 $((avail_mb - size_mb))M（不足 ${SWAP_WARN_FREE_MB}M），系统运行可能紧张"
    ask_yesno "仍要继续？" n || { swap_info "已取消。"; return 0; }
  fi

  cur_sw=$(swap_get_swappiness_default)
  if ask_yesno "是否同时调整 swappiness（当前: ${cur_sw}）？" y; then
    swap_ask_value "swappiness 值 0-100，VPS 常用 10" "${SWAP_SWAPPINESS_RE}" "10"
    new_sw=$SWAP_ANSWER
  fi

  ui_box_top "即将执行"
  ui_box_kv "Swap 文件"  "${path} (${size_mb}M)" 12
  ui_box_kv "文件系统"   "${fstype:-未知}" 12
  ui_box_kv "开机持久化" "写入 ${SWAP_FSTAB}" 12
  [[ -n "${new_sw}" ]] && ui_box_kv "swappiness" "${cur_sw} -> ${new_sw}" 12
  ui_box_end
  ask_yesno "确认执行？" y || { swap_info "已取消。"; return 0; }

  _swap_create_core "${path}" "${size_mb}" "${fstype}"
  [[ -n "${new_sw}" ]] && swap_write_swappiness "${new_sw}"
  printf '\n'; swap_ok "完成！当前内存状态:"; swap_show_free_h; printf '\n'
}

swap_do_swappiness() {
  local cur val
  cur=$(swap_get_swappiness)
  ui_box_top "调整 swappiness"
  ui_box_kv "当前值" "${cur}（0 = 尽量不用 swap，100 = 积极使用；VPS 一般推荐 10）"
  if [[ -f "${SWAP_SYSCTL_CONF}" ]]; then ui_box_kv "配置文件" "${SWAP_SYSCTL_CONF}"
  else ui_box_kv "配置文件" "尚无独立配置文件，将创建: ${SWAP_SYSCTL_CONF}"; fi
  ui_box_end
  swap_ask_value "新的 swappiness 值 0-100" "${SWAP_SWAPPINESS_RE}" "$(swap_get_swappiness_default)"
  val=$SWAP_ANSWER
  [[ "${val}" != "$(swap_get_swappiness)" ]] || { swap_info "与当前值相同，未修改。"; return 0; }
  swap_write_swappiness "${val}"
  swap_info "验证: 当前生效值 = $(swap_get_swappiness)"
}

swap_do_delete() {
  local -a files
  local f prompt
  ui_box_top "关闭并删除 Swap"
  ui_box_end
  mapfile -t files < <(swap_active_files)
  while read -r f; do
    [[ -n "${f}" && -f "${f}" ]] || continue
    swap_is_active "${f}" || files+=("${f}")
  done < <(swap_fstab_entries)
  ((${#files[@]} > 0)) || { swap_info "没有可删除的 swap 文件（无已启用的，也无 fstab 残留条目）。"; return 0; }
  awk 'NR>1 && $2=="partition"{f=1} END{exit !f}' /proc/swaps && swap_info "注: 检测到 swap 分区，本程序只处理 swap 文件，不会触碰分区。"
  for f in "${files[@]}"; do
    printf '\n'
    swap_is_active "${f}" && prompt="确认删除 ${f} ?（停用 + 删除文件 + 移除 fstab 条目）" \
      || prompt="确认清理 ${f} ?（当前未启用，仅删除文件 + 移除 fstab 条目）"
    ask_yesno "${prompt}" n && { swap_delete_file "${f}" || swap_err "删除 ${f} 失败，已跳过"; }
  done
  mapfile -t files < <(swap_active_files)
  if ((${#files[@]} == 0)) && [[ -f "${SWAP_SYSCTL_CONF}" ]] \
     && ask_yesno "是否同时移除 swappiness 配置（${SWAP_SYSCTL_CONF}）？" n; then
    rm -f -- "${SWAP_SYSCTL_CONF}"
    sysctl -w vm.swappiness=60 >/dev/null
    swap_ok "已移除 ${SWAP_SYSCTL_CONF}；运行时 swappiness 已设为 60（Debian/Ubuntu 默认值），重启后同样生效"
  fi
}

swap_menu() {
  local swap_pick
  while true; do
    scr_clear
    ui_box_top "Swap 管理"
    ui_box_sec "当前状态"
    ui_box_kv "内存"       "$(swap_get_mem_h)" 11
    ui_box_kv "Swap"       "$(swap_summary)" 11
    ui_box_kv "swappiness" "$(swappiness_now)" 11
    ui_box_sec "操作"
    ui_box_item 1 "查看 Swap 状态"
    ui_box_item 2 "创建 / 替换 Swap"
    ui_box_item 3 "调整 swappiness"
    ui_box_item 4 "关闭并删除 Swap"
    ui_box_quit
    ui_box_end
    while :; do
      printf '请选择操作 [0-4]（回车=返回主菜单）: '
      read -r swap_pick || swap_die "输入中断，退出"
      swap_pick="${swap_pick//[[:space:]]/}"; swap_pick="${swap_pick:-0}"
      if [[ "${swap_pick}" =~ ^[0-9]+$ ]] && (( 10#${swap_pick} <= 4 )); then swap_pick="$((10#${swap_pick}))"; break; fi
      swap_warn "无效输入: ${swap_pick}（请输入 0-4 的编号）"
    done
    case "${swap_pick}" in
      0) return 0 ;;
      1) swap_do_status ;;
      2) swap_do_create || true ;;
      3) swap_do_swappiness || true ;;
      4) swap_do_delete || true ;;
    esac
    scr_pause "按回车返回 Swap 菜单…"
  done
}

swap_auto_swappiness() {   # 自动路径固定 vm.swappiness=10
  [[ "$(swap_get_swappiness)" == "10" ]] && swap_info "swappiness 已是 10（未改动）" || swap_write_swappiness 10
}

swap_auto_create() {   # swap_auto_create <大小MB>：标准初始化用，全程无交互
  local size_mb="$1" path="/swapfile" fstype avail_mb virt
  fstype="$(swap_get_fstype_of /)"
  case "${fstype}" in
    btrfs|zfs) swap_warn "根分区文件系统为 ${fstype}，不支持常规方式的 swap 文件——跳过（菜单 7 也无法处理）"; return 0 ;;
    "")        swap_warn "无法识别根分区文件系统类型——跳过自动创建，可用菜单 7 手动尝试"; return 0 ;;
  esac
  virt="$(systemd-detect-virt 2>/dev/null || true)"
  case "${virt}" in
    openvz|lxc|lxc-libvirt|docker|podman|systemd-nspawn)
      swap_warn "当前运行在 ${virt} 容器中，内核不允许自行启用 swap——跳过"; return 0 ;;
  esac
  if [[ -e "${path}" ]]; then
    if swap_fstab_has "${path}"; then
      swapon "${path}" 2>/dev/null || { swap_err "重新启用 ${path} 失败（dmesg | tail 查看原因）——跳过"; return 0; }
      swap_ok "已重新启用现有 ${path}（fstab 条目已存在，未重建）"
      swap_auto_swappiness; return 0
    fi
    swap_warn "${path} 已存在但 fstab 无对应条目：为避免覆盖未知文件，跳过自动创建（请用菜单 7 手动处理）"; return 0
  fi
  avail_mb="$(swap_get_avail_mb /)"
  [[ "${avail_mb}" =~ ^[0-9]+$ ]] || { swap_warn "无法获取根分区剩余空间——跳过自动创建"; return 0; }
  (( size_mb <= avail_mb )) || { swap_warn "根分区剩余 ${avail_mb}M 不足 ${size_mb}M——跳过自动创建"; return 0; }
  (( avail_mb - size_mb >= SWAP_WARN_FREE_MB )) || { swap_warn "创建后根分区仅剩 $((avail_mb - size_mb))M（不足 ${SWAP_WARN_FREE_MB}M）——跳过自动创建，请用菜单 7 手动确认"; return 0; }

  _swap_create_core "${path}" "${size_mb}" "${fstype}"
  swap_auto_swappiness
  printf '\n'; swap_ok "完成！当前内存状态:"; swap_show_free_h
}

_swap_subshell() {
  (
    set +e
    set -uo pipefail
    trap - ERR
    trap 'swap_cleanup' EXIT
    trap 'exit 130' INT
    trap 'exit 143' TERM
    "$@"
  )
}
run_swap_menu() { _swap_subshell swap_menu; }
run_swap_auto() { _swap_subshell swap_auto_create "$1"; }

