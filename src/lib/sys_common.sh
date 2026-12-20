# ============ 共享系统前置、审计、包管理与换源原语 ============
AUDIT_TAG="${AUDIT_TAG:-1804-vps-tui}"

audit_log() {   # audit_log <action> <target> <result> [detail]：写入原生系统日志，缺失 logger 时静默降级
  local action="${1:-unknown}" target="${2:--}" result="${3:-unknown}" detail="${4:-}"
  command -v logger >/dev/null 2>&1 || return 0
  logger -t "${AUDIT_TAG}" -- "action=${action} target=${target} result=${result}${detail:+ detail=${detail}}" 2>/dev/null || true
  return 0
}

require_root() { [[ "${EUID}" -eq 0 ]] || die "${1:-需要 root 运行，请用：sudo -i 后重跑}"; }
require_tty()  { [[ -t 0 ]] || die "${1:-需要交互终端运行，不支持无人值守}"; }

distro_id()      { awk -F= '/^ID=/{gsub(/"/,"",$2); print $2; exit}' /etc/os-release 2>/dev/null || true; }
distro_version() { awk -F= '/^VERSION_ID=/{gsub(/"/,"",$2); print $2; exit}' /etc/os-release 2>/dev/null || true; }
distro_major()   { local v; v="$(distro_version)"; printf '%s' "${v%%.*}"; }

require_distro() {
  local min_u="${1:-0}" min_d="${2:-0}" id major
  id="$(distro_id)"; major="$(distro_major)"
  [[ "${major}" =~ ^[0-9]+$ ]] || major=0
  case "${id}" in
    ubuntu) (( min_u == 0 || 10#${major} >= min_u )) || die "需要 Ubuntu ${min_u}.04+，当前：$(distro_version)" ;;
    debian) (( min_d == 0 || 10#${major} >= min_d )) || die "需要 Debian ${min_d}+，当前：$(distro_version)" ;;
    *) die "仅支持 Debian/Ubuntu，当前：${id:-未知}" ;;
  esac
}

systemd_present() {
  [[ -d /run/systemd/system ]] || [[ "$(ps -p 1 -o comm= 2>/dev/null || true)" == "systemd" ]]
}

missing_pkgs() {   # 输出未安装的包名（空格分隔，单次 dpkg-query 批量查询）
  local out pkg st p
  local -A installed=()
  (( $# > 0 )) || return 0
  out="$(dpkg-query -W -f='${Package}\t${Status}\n' "$@" 2>/dev/null || true)"
  while IFS=$'\t' read -r pkg st; do
    [[ -n "${pkg}" ]] || continue
    [[ "${st}" == *"install ok installed"* ]] && installed["${pkg}"]=1
  done <<< "${out}"
  for p in "$@"; do
    [[ -n "${installed[${p}]:-}" ]] || printf '%s ' "${p}"
  done
}

apt_run() {
  DEBIAN_FRONTEND=noninteractive apt-get -o DPkg::Lock::Timeout=60 "$@"
}

apt_update_index() {
  log "apt-get update"
  apt_run update || { die_action "apt-get update 失败（检查网络与软件源）"; return 1; }
  # shellcheck disable=SC2034
  APT_UPDATED=1
  declare -F apt_pending_invalidate >/dev/null 2>&1 && apt_pending_invalidate || true
  return 0
}

fw_added() {
  local out
  out="$(LC_ALL=C ufw show added 2>/dev/null)" || true
  printf '%s' "${out}"
}

mirror_instructions() {
  printf '  第三方来源：SuperManito 的 LinuxMirrors（%s）\n' "${LINUXMIRRORS_URL}"
  printf '  免责声明：本项目不提供或维护该脚本，也未对当前在线版本完成全量安全审计。\n'
  printf '  只有在你自行审阅并接受以 root 执行第三方代码的风险后才运行。\n'
  printf '  运行前确认已创建 Snapshot；对应命令：\n'
  printf '    bash <(curl -fsSL %s)\n' "${LINUXMIRRORS_URL}"
  printf '  若随后继续本流程，请在第三方脚本中选择不升级软件包；本流程稍后会处理升级。\n'
}

exec_linuxmirrors_script() {   # exec_linuxmirrors_script <标签> <URL> [额外参数...]
  local label="$1" url="$2" tmp rc=0
  shift 2
  if ! command -v curl >/dev/null 2>&1; then
    warn "缺少 curl 命令，无法自动拉取${label}脚本"
    ask_yesno "现在安装 curl？" y || { die_action "已取消（请先安装 curl 或手动执行）"; return 1; }
    apt_update_index || return 1
    apt_run install -y curl || { die_action "安装 curl 失败"; return 1; }
  fi
  tmp="$(mktemp "${TMPDIR:-/tmp}/linuxmirrors.XXXXXX.sh")" || { die_action "创建临时脚本失败"; return 1; }
  log "拉取 ${url}"
  if ! curl -fsSL --connect-timeout 15 --max-time 60 -o "${tmp}" "${url}" || [[ ! -s "${tmp}" ]]; then
    rm -f -- "${tmp}"
    die_action "下载${label}脚本失败（检查网络或手动执行上方命令）"
    return 1
  fi
  bash "${tmp}" "$@" || rc=$?
  rm -f -- "${tmp}"
  (( rc == 0 )) || { die_action "${label}脚本退出异常（exit ${rc}）"; return 1; }
  log "${label}脚本执行完成"
  return 0
}

mirror_execute_linuxmirrors() {   # mirror_execute_linuxmirrors [标签]
  local label="${1:-换源}"
  if declare -F apt_backup_sources >/dev/null 2>&1; then
    apt_backup_sources
  fi
  exec_linuxmirrors_script "${label}" "${LINUXMIRRORS_URL}"
}
