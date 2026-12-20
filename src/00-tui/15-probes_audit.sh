# ============ 状态探测：本机只读概览 ============
OS_RELEASE_FILE="${OS_RELEASE_FILE:-/etc/os-release}"
PROC_CPUINFO="${PROC_CPUINFO:-/proc/cpuinfo}"
PROC_LOADAVG="${PROC_LOADAVG:-/proc/loadavg}"
PROC_UPTIME="${PROC_UPTIME:-/proc/uptime}"
PROC_NET_DEV="${PROC_NET_DEV:-/proc/net/dev}"

sys_hostname() {
  local h=""
  if command -v hostname >/dev/null 2>&1; then h="$(hostname 2>/dev/null | tr -d '\r')" || true
  elif [[ -r /proc/sys/kernel/hostname ]]; then read -r h < /proc/sys/kernel/hostname 2>/dev/null || true; h="${h%$'\r'}"; fi
  printf '%s' "${h:-不可用}"
}
sys_os_pretty() {
  local v=""
  [[ -r "${OS_RELEASE_FILE}" ]] && v="$(awk '/^PRETTY_NAME=/{sub(/^PRETTY_NAME=/,""); gsub(/^"|"$/,""); v=$0} END{print v}' "${OS_RELEASE_FILE}" 2>/dev/null | tr -d '\r')" || true
  printf '%s' "${v:-不可用}"
}
_sys_uname() { local v=""; command -v uname >/dev/null 2>&1 && v="$(uname "$1" 2>/dev/null | tr -d '\r')" || true; printf '%s' "${v:-不可用}"; }
sys_kernel() { _sys_uname -r; }
sys_arch()   { _sys_uname -m; }
sys_cpu_model() {
  local m="" lscpu_out="" part=""
  [[ -r "${PROC_CPUINFO}" ]] && m="$(awk -F':[[:space:]]*' '/^(model name|Model|Processor)[[:space:]]*:/{if(!m) m=$2} END{print m}' "${PROC_CPUINFO}" 2>/dev/null | tr -d '\r')" || true
  if [[ -z "${m}" ]] && command -v lscpu >/dev/null 2>&1; then
    lscpu_out="$(LC_ALL=C lscpu 2>/dev/null | tr -d '\r')" || true
    m="$(awk -F':[[:space:]]*' '/^Model name[[:space:]]*:/{sub(/^[[:space:]]+/,"",$2); sub(/[[:space:]]+$/,"",$2); if($2!="" && $2!="-" && !m) m=$2} END{print m}' <<<"${lscpu_out}")" || true
  fi
  if [[ -z "${m}" && -r "${PROC_CPUINFO}" ]]; then
    part="$(awk -F':[[:space:]]*' '/^CPU part[[:space:]]*:/{sub(/^[[:space:]]+/,"",$2); sub(/[[:space:]]+$/,"",$2); if($2!="" && !p) p=$2} END{print p}' "${PROC_CPUINFO}" 2>/dev/null | tr -d '\r')" || true
    [[ -n "${part}" ]] && m="ARM (part ${part})"
  fi
  printf '%s' "${m:-不可用}"
}
sys_cpu_cores() {
  local c=""
  command -v nproc >/dev/null 2>&1 && c="$(nproc 2>/dev/null | tr -d '\r')" || true
  if [[ -z "${c}" && -r "${PROC_CPUINFO}" ]]; then
    c="$(grep -cE '^processor[[:space:]]*:' "${PROC_CPUINFO}" 2>/dev/null || true)"
    [[ "${c}" == "0" ]] && c=""
  fi
  printf '%s' "${c:-不可用}"
}
sys_loadavg() {
  local l=""
  [[ -r "${PROC_LOADAVG}" ]] && l="$(awk 'NF>=3 && !done {printf "%s, %s, %s (1/5/15m)", $1, $2, $3; done=1}' "${PROC_LOADAVG}" 2>/dev/null | tr -d '\r')" || true
  printf '%s' "${l:-不可用}"
}
sys_uptime() {
  local raw="" sec d h m
  [[ -r "${PROC_UPTIME}" ]] || { printf '不可用'; return 0; }
  read -r raw _ < "${PROC_UPTIME}" 2>/dev/null || true
  sec="${raw%%.*}"; sec="${sec%$'\r'}"
  [[ "${sec}" =~ ^[0-9]+$ ]] || { printf '不可用'; return 0; }
  d=$(( sec / 86400 )); h=$(( (sec % 86400) / 3600 )); m=$(( (sec % 3600) / 60 ))
  if (( d > 0 )); then printf '%d 天 %d 小时 %d 分钟' "${d}" "${h}" "${m}"
  elif (( h > 0 )); then printf '%d 小时 %d 分钟' "${h}" "${m}"
  else printf '%d 分钟' "${m}"; fi
}
_sys_free_line() {
  local out line=""
  command -v free >/dev/null 2>&1 || { printf '不可用'; return 0; }
  out="$(LC_ALL=C free -m 2>/dev/null)" || true
  line="$(awk "$1" <<<"${out}" | tr -d '\r')" || true
  printf '%s' "${line:-不可用}"
}
sys_mem_summary() {
  _sys_free_line '/^Mem:/{ if (NF >= 7) printf "总计 %s MiB / 已用 %s MiB / 可用 %s MiB", $2, $3, $7; else if (NF >= 4) printf "总计 %s MiB / 已用 %s MiB / 空闲 %s MiB", $2, $3, $4; }'
}
sys_swap_mem_summary() {
  _sys_free_line '/^Swap:/{ if ($2+0 == 0) printf "未启用 (0 MiB)"; else printf "总计 %s MiB / 已用 %s MiB / 空闲 %s MiB", $2, $3, $4; }'
}

sys_disk_usage() {
  local out lines=""
  command -v df >/dev/null 2>&1 || { printf '不可用'; return 0; }
  out="$(LC_ALL=C df -h 2>/dev/null)" || true
  lines="$(awk '
    NR == 1 { next }
    NF == 1 { prev = $1; next }
    {
      if (prev != "") {
        fs = prev; sz = $1; used = $2; pct = $4; mnt = $5; prev = ""
      } else {
        fs = $1; sz = $2; used = $3; pct = $5; mnt = $6
      }
      if (mnt == "/" || (fs !~ /^(tmpfs|devtmpfs|udev|efivarfs|squashfs|cgmfs|cgroup)/ && mnt !~ /^\/(dev|proc|sys|run)(\/|$)/)) {
        if (sz != "" && pct != "" && mnt != "") {
          printf "%-20s %s / %s (%s) -> %s\n", fs, used, sz, pct, mnt
        }
      }
    }
  ' <<<"${out}" | tr -d '\r')" || true
  printf '%s' "${lines:-不可用}"
}

sys_net_addrs() {
  local out lines=""
  command -v ip >/dev/null 2>&1 || { printf '不可用'; return 0; }
  out="$(LC_ALL=C ip -br addr 2>/dev/null)" || true
  lines="$(awk '$1 != "lo" && NF >= 2 {print}' <<<"${out}" | tr -d '\r')" || true
  if [[ -n "${lines}" ]]; then
    printf '%s' "${lines}"
  elif [[ -n "${out}" ]]; then
    printf '%s' "${out}"
  else
    printf '不可用'
  fi
}

sys_net_traffic() {
  local lines=""
  [[ -r "${PROC_NET_DEV}" ]] || { printf '不可用'; return 0; }
  lines="$(awk '
    function human(b,   u, i) {
      split("B KiB MiB GiB TiB", u, " ")
      i = 1
      while (b >= 1024 && i < 5) { b /= 1024; i++ }
      if (i == 1) return sprintf("%d %s", b, u[i])
      return sprintf("%.2f %s", b, u[i])
    }
    NR > 2 {
      sub(/:/, " ", $0)
      if ($1 == "" || $1 == "lo" || NF < 10) next
      printf "%-12s 收 %s / 发 %s\n", $1, human($2+0), human($10+0)
    }
  ' "${PROC_NET_DEV}" 2>/dev/null | tr -d '\r')" || true
  printf '%s' "${lines:-不可用}"
}

sys_listen_ports() {
  local out=""
  command -v ss >/dev/null 2>&1 || { printf '不可用'; return 0; }
  out="$(LC_ALL=C ss -tulnp 2>/dev/null | tr -d '\r')" || true
  printf '%s' "${out:-不可用}"
}

# ============ 状态探测：只读排障（菜单 9） ============
CRON_D_DIR="${CRON_D_DIR:-/etc/cron.d}"
SYSTEMD_UNIT_DIR="${SYSTEMD_UNIT_DIR:-/etc/systemd/system}"

_need_systemd_msg() {
  command -v systemctl >/dev/null 2>&1 && systemd_present && return 0
  printf '不可用（未检测到运行中的 systemd）'
  return 1
}

diag_failed_units() {
  local out="" rc=0
  _need_systemd_msg || return 0
  out="$(LC_ALL=C systemctl --failed --no-pager 2>/dev/null)" || rc=$?
  out="${out//$'\r'/}"
  if (( rc != 0 )) && [[ -z "${out}" ]]; then printf '不可用（systemctl --failed 查询失败）'; return 0; fi
  if [[ -z "${out}" || "${out}" == *"0 loaded units listed"* ]]; then printf '无失败单元'; return 0; fi
  printf '%s' "${out}"
}

diag_key_services() {
  local svc st en line lines="" sock_st ntp_svc="" seen="" spec opt_svc opt_bin unit_out=""
  _need_systemd_msg || return 0
  local -a svcs=(ssh)
  sock_st="$(LC_ALL=C systemctl is-active ssh.socket 2>/dev/null | tr -d '\r')" || true
  [[ "${sock_st%%$'\n'*}" == "active" ]] && svcs+=(ssh.socket)
  unit_out="$(LC_ALL=C systemctl cat sshd 2>/dev/null | tr -d '\r')" || true
  if [[ -n "${unit_out}" ]]; then
    st="$(LC_ALL=C systemctl is-active sshd 2>/dev/null | tr -d '\r')" || true
    [[ "${st%%$'\n'*}" == "active" ]] && svcs+=(sshd)
  fi
  svcs+=(ufw fail2ban unattended-upgrades cron)
  unit_out="$(LC_ALL=C systemctl cat apt-daily-upgrade.timer 2>/dev/null | tr -d '\r')" || true
  [[ -n "${unit_out}" ]] && svcs+=(apt-daily-upgrade.timer)
  ntp_svc="$(ntp_detect_service)"
  if [[ -n "${ntp_svc}" ]]; then
    unit_out="$(LC_ALL=C systemctl cat "${ntp_svc}" 2>/dev/null | tr -d '\r')" || true
    if [[ -n "${unit_out}" ]] || systemctl is-active --quiet "${ntp_svc}" 2>/dev/null; then
      svcs+=("${ntp_svc}")
    fi
  fi
  for spec in \
    "docker:docker" \
    "containerd:containerd" \
    "nginx:nginx" \
    "caddy:caddy" \
    "postgresql:psql" \
    "mariadb:mariadbd" \
    "mysql:mysqld" \
    "redis-server:redis-server"; do
    opt_svc="${spec%%:*}"
    opt_bin="${spec#*:}"
    unit_out="$(LC_ALL=C systemctl cat "${opt_svc}" 2>/dev/null | tr -d '\r')" || true
    if [[ -n "${unit_out}" ]] || command -v "${opt_bin}" >/dev/null 2>&1; then
      svcs+=("${opt_svc}")
    fi
  done
  for svc in "${svcs[@]}"; do
    [[ " ${seen} " == *" ${svc} "* ]] && continue
    seen+=" ${svc}"
    st="$(LC_ALL=C systemctl is-active "${svc}" 2>/dev/null | tr -d '\r')" || true
    en="$(LC_ALL=C systemctl is-enabled "${svc}" 2>/dev/null | tr -d '\r')" || true
    printf -v line '%-24s active=%-10s enabled=%s' "${svc}" "${st%%$'\n'*}" "${en%%$'\n'*}"
    lines+="${line}"$'\n'
  done
  printf '%s' "${lines%$'\n'}"
}

_diag_last_cmd() {
  local cmd="$1" re="$2" empty_msg="$3" out="" lines=""
  command -v "${cmd}" >/dev/null 2>&1 || { printf '不可用（缺少 %s 命令）' "${cmd}"; return 0; }
  out="$(LC_ALL=C "${cmd}" -n 10 2>/dev/null | tr -d '\r')" || true
  lines="$(grep -vE "${re}" <<<"${out}" || true)"
  [[ -n "${lines}" ]] && printf '%s' "${lines}" || printf '%s' "${empty_msg}"
}
diag_last_logins()    { _diag_last_cmd last  '^(wtmp begins|[[:space:]]*$)' '无近期登录记录'; }
diag_lastb_failures() { _diag_last_cmd lastb '^(btmp begins|[[:space:]]*$)' '无失败登录记录（或 /var/log/btmp 不可用）'; }

diag_ssh_auth_journal() {
  local raw="" matched=""
  if ! command -v journalctl >/dev/null 2>&1 || ! systemd_present; then
    printf '不可用（未检测到运行中的 systemd 或 journalctl）'; return 0
  fi
  raw="$(LC_ALL=C journalctl -u ssh -u sshd -n 200 --no-pager 2>/dev/null | tr -d '\r')" || true
  [[ -n "${raw}" ]] || { printf '无 SSH 服务日志记录'; return 0; }
  matched="$(grep -iE 'Failed password|Invalid user|Connection closed by authenticating user|Disconnected from authenticating user|maximum authentication attempts|authentication failure' <<<"${raw}" | tail -n 15 || true)"
  [[ -n "${matched}" ]] && printf '%s' "${matched}" || printf '近期无 SSH 认证失败日志'
}

diag_du_top() {
  local target="$1" raw="" sorted="" top=""
  command -v du >/dev/null 2>&1 || { printf '不可用（缺少 du 命令）'; return 0; }
  raw="$(LC_ALL=C du -x -h -d 1 "${target}" 2>/dev/null | tr -d '\r')" || true
  [[ -n "${raw}" ]] || { printf '无统计结果（%s）' "${target}"; return 0; }
  sorted="$(LC_ALL=C sort -hr <<<"${raw}" 2>/dev/null)" || sorted="${raw}"
  top="$(awk 'NR <= 20 { print }' <<<"${sorted}")" || true
  printf '%s' "${top:-无统计结果}"
}

diag_timers() {
  local out=""
  _need_systemd_msg || return 0
  out="$(LC_ALL=C systemctl list-timers --all --no-pager 2>/dev/null | tr -d '\r')" || true
  [[ -n "${out}" ]] && printf '%s' "${out}" || printf '无 systemd timer 记录'
}

diag_user_crontab() {
  local u="$1" out="" rc=0 active=""
  command -v crontab >/dev/null 2>&1 || { printf '不可用（缺少 crontab 命令）'; return 0; }
  out="$(LC_ALL=C crontab -u "${u}" -l 2>&1)" || rc=$?
  out="${out//$'\r'/}"
  if (( rc != 0 )); then
    [[ "${out}" == *"no crontab for"* ]] && printf '无 crontab 条目' || printf '不可用或无权限（%s）' "${out:-exit ${rc}}"
    return 0
  fi
  active="$(grep -vE '^[[:space:]]*(#|$)' <<<"${out}" || true)"
  [[ -n "${active}" ]] && printf '%s' "${active}" || printf '无有效任务条目（仅注释或空行）'
}

diag_cron_d() {
  local files="" f active out=""
  [[ -d "${CRON_D_DIR}" ]] || { printf '目录不存在（%s）' "${CRON_D_DIR}"; return 0; }
  files="$(find "${CRON_D_DIR}" -maxdepth 1 -type f ! -name '.*' 2>/dev/null | LC_ALL=C sort)" || true
  [[ -n "${files}" ]] || { printf '无定时任务文件'; return 0; }
  while IFS= read -r f; do
    [[ -n "${f}" ]] || continue
    active="$(grep -vE '^[[:space:]]*(#|$)' "${f}" 2>/dev/null | tr -d '\r' || true)"
    out+="[$(basename "${f}")]${active:+$'\n'}${active:- （无有效任务行）}"$'\n'
  done <<< "${files}"
  printf '%s' "${out%$'\n'}"
}

_diag_top_ps() {
  local sort_key="$1" full_cols="$2" short_cols="$3" out=""
  command -v ps >/dev/null 2>&1 || { printf '不可用（缺少 ps 命令）'; return 0; }
  out="$(LC_ALL=C ps -eo "${full_cols}" --sort="${sort_key}" 2>/dev/null | tr -d '\r')" || true
  [[ -n "${out}" ]] || out="$(LC_ALL=C ps -eo "${short_cols}" 2>/dev/null | tr -d '\r')" || true
  [[ -n "${out}" ]] || out="$(LC_ALL=C ps aux 2>/dev/null | tr -d '\r')" || true
  [[ -n "${out}" ]] || { printf '不可用（ps 查询失败或无输出）'; return 0; }
  awk 'NR <= 11 { print }' <<<"${out}"
}
diag_top_mem() { _diag_top_ps "-%mem" "pid,user,%mem,%cpu,rss,comm" "pid,user,%mem,%cpu,comm"; }
diag_top_cpu() { _diag_top_ps "-%cpu" "pid,user,%cpu,%mem,time,comm" "pid,user,%cpu,%mem,comm"; }

_diag_oom_filter() {
  local raw="$1" src="$2" matched
  matched="$(grep -iE 'Out of memory|Killed process|oom-killer|invoked oom-killer|oom_reaper' <<<"${raw}" || true)"
  if [[ -n "${matched}" ]]; then
    awk '{a[NR]=$0} END{s=NR-19; if(s<1) s=1; for(i=s;i<=NR;i++) print a[i]}' <<<"${matched}"
  else
    printf '近期无 OOM Killer 记录（来源：%s）' "${src}"
  fi
}

diag_oom_events() {
  local raw="" rc=0
  if command -v journalctl >/dev/null 2>&1 && systemd_present; then
    raw="$(LC_ALL=C journalctl -k -n 500 --no-pager 2>/dev/null | tr -d '\r')" || rc=$?
    if (( rc == 0 )) && [[ -n "${raw}" ]]; then _diag_oom_filter "${raw}" "journalctl -k"; return 0; fi
  fi
  if command -v dmesg >/dev/null 2>&1; then
    rc=0; raw="$(LC_ALL=C dmesg -T 2>/dev/null)" || rc=$?
    if (( rc != 0 )) || [[ -z "${raw}" ]]; then rc=0; raw="$(LC_ALL=C dmesg 2>/dev/null)" || rc=$?; fi
    raw="${raw//$'\r'/}"
    if (( rc != 0 )) && [[ -z "${raw}" ]]; then printf '不可用（dmesg 无权限或查询失败）'; return 0; fi
    [[ -n "${raw}" ]] || { printf '无内核环形缓冲区记录（来源：dmesg）'; return 0; }
    _diag_oom_filter "${raw}" "dmesg"
    return 0
  fi
  printf '不可用（缺少 journalctl 与 dmesg）'
}

# ============ 状态探测：公网端口、特权账号与自动更新审计（纯本地只读） ============
UA_STAMP_FILE="${UA_STAMP_FILE:-/var/lib/apt/periodic/upgrade-stamp}"
UA_LOG_FILE="${UA_LOG_FILE:-/var/log/unattended-upgrades/unattended-upgrades.log}"

diag_public_ports() {   # diag_public_ports [ssh_port]：解析 ss -tulnp 非回环监听端口，标注 Docker 绕过风险
  local ssh_port="${1:-}" out="" lines=""
  command -v ss >/dev/null 2>&1 || { printf '不可用（缺少 ss 命令）'; return 0; }
  out="$(LC_ALL=C ss -tulnp 2>/dev/null | tr -d '\r')" || true
  [[ -n "${out}" ]] || { printf '无'; return 0; }
  lines="$(awk -v sp="${ssh_port}" '
    ($1 == "tcp" && $2 == "LISTEN") || ($1 == "udp" && $2 == "UNCONN") {
      loc = $5
      idx = 0
      for (i = length(loc); i >= 1; i--) {
        if (substr(loc, i, 1) == ":") { idx = i; break }
      }
      if (idx == 0) next
      host = substr(loc, 1, idx - 1)
      port = substr(loc, idx + 1)
      if (host ~ /^127\./ || host == "::1" || host == "[::1]" || host ~ /%lo$/) next
      if (sp != "" && $1 == "tcp" && port == sp) next
      proc = ""
      for (i = 7; i <= NF; i++) proc = (proc == "" ? $i : proc " " $i)
      tag = ""
      if (proc ~ /docker-proxy|dockerd/) tag = " [!] Docker 映射端口可能绕过 UFW"
      if (proc != "") printf "%s %s %s%s\n", $1, loc, proc, tag
      else printf "%s %s%s\n", $1, loc, tag
    }
  ' <<<"${out}")" || true
  [[ -n "${lines}" ]] && printf '%s' "${lines}" || printf '无'
}

diag_extra_uid0_users() {   # 从 getent passwd 返回除 root 外 UID 为 0 的账号列表（每行一个）
  local raw=""
  command -v getent >/dev/null 2>&1 || return 0
  raw="$(getent passwd 2>/dev/null | tr -d '\r')" || true
  [[ -n "${raw}" ]] || return 0
  awk -F: '$3 == 0 && $1 != "root" && $1 != "" { print $1 }' <<<"${raw}" || true
}

diag_privileged_accounts() {   # 汇总 UID 0、sudo 组成员与 NOPASSWD 有效账号
  local pw_raw="" grp_raw="" grp_rc=0 grp_members="" u f base seen=""
  local -a uid0_list=() sudo_list=() cands=() nopw_list=()
  if command -v getent >/dev/null 2>&1; then
    pw_raw="$(getent passwd 2>/dev/null | tr -d '\r')" || true
    if [[ -n "${pw_raw}" ]]; then
      while IFS= read -r u; do
        [[ -n "${u}" ]] && uid0_list+=("${u}")
      done < <(awk -F: '$3 == 0 && $1 != "" { print $1 }' <<<"${pw_raw}" || true)
    fi
    grp_raw="$(getent group sudo 2>/dev/null | tr -d '\r')" || grp_rc=$?
  else
    grp_rc=1
  fi
  if (( grp_rc == 0 )) && [[ -n "${grp_raw}" ]]; then
    grp_members="$(cut -d: -f4 <<<"${grp_raw}")"
    grp_members="${grp_members//,/ }"
    for u in ${grp_members}; do
      [[ -n "${u}" ]] && sudo_list+=("${u}")
    done
  else
    while IFS= read -r u; do
      [[ -n "${u}" ]] && user_in_sudo_group "${u}" && sudo_list+=("${u}")
    done < <(human_users)
  fi

  for u in "${sudo_list[@]}"; do
    [[ -n "${u}" && "${u}" != "root" ]] || continue
    if [[ " ${seen} " != *" ${u} "* ]]; then
      seen+=" ${u}"; cands+=("${u}")
    fi
  done
  if [[ -d "${SUDOERS_D_DIR}" ]]; then
    for f in "${SUDOERS_D_DIR}"/*; do
      [[ -f "${f}" ]] || continue
      base="$(basename "${f}")"
      [[ "${base}" != "README" && "${base}" != "root" ]] || continue
      v_user "${base}" >/dev/null 2>&1 || continue
      user_exists "${base}" || continue
      if [[ " ${seen} " != *" ${base} "* ]]; then
        seen+=" ${base}"; cands+=("${base}")
      fi
    done
  fi
  for u in "${cands[@]}"; do
    [[ "$(sudo_state "${u}")" == "yes" ]] && nopw_list+=("${u}")
  done

  printf 'UID 0 账号：%s\n' "${uid0_list[*]:-未知}"
  printf 'sudo 组成员：%s\n' "${sudo_list[*]:-无}"
  printf 'NOPASSWD 有效账号：%s' "${nopw_list[*]:-无}"
}

diag_ua_recent_status() {   # 只读检查自动安全更新近期执行状态（零外网调用）
  local show_out="" unit_summary="" stamp_mtime="" last_log=""
  local -a parts=()
  if command -v systemctl >/dev/null 2>&1 && systemd_present; then
    show_out="$(LC_ALL=C systemctl show -p LastTriggerUSec -p Result apt-daily-upgrade.timer apt-daily-upgrade.service 2>/dev/null | tr -d '\r')" || true
    if [[ -n "${show_out}" ]]; then
      unit_summary="$(awk '
        BEGIN { idx=1; names[1]="apt-daily-upgrade.timer"; names[2]="apt-daily-upgrade.service"; trig=""; res="" }
        function flush() {
          if (trig == "n/a" || trig == "0") trig = ""
          if (trig != "" || res != "") {
            s = names[idx] ":"
            if (trig != "") s = s " LastTrigger=" trig
            if (res != "")  s = s " Result=" res
            out = (out == "" ? s : out "; " s)
          }
          idx++; trig=""; res=""
        }
        /^$/ { flush(); next }
        /^LastTriggerUSec=/ { trig = substr($0, 17); next }
        /^Result=/ { res = substr($0, 8); next }
        END { flush(); print out }
      ' <<<"${show_out}")" || true
      [[ -n "${unit_summary}" ]] && parts+=("${unit_summary}")
    fi
  fi
  if [[ -e "${UA_STAMP_FILE}" ]]; then
    stamp_mtime="$(date -r "${UA_STAMP_FILE}" '+%Y-%m-%d %H:%M:%S' 2>/dev/null | tr -d '\r')" || true
    [[ -n "${stamp_mtime}" ]] && parts+=("upgrade-stamp: ${stamp_mtime}")
  fi
  if [[ -r "${UA_LOG_FILE}" ]]; then
    last_log="$(awk '
      { sub(/\r$/, "") }
      /^[0-9]{4}-[0-9]{2}-[0-9]{2}/ { d = $0 }
      NF { last = $0 }
      END { print (d != "" ? d : last) }
    ' "${UA_LOG_FILE}" 2>/dev/null)" || true
    [[ -n "${last_log}" ]] && parts+=("日志末条: ${last_log}")
  fi
  if (( ${#parts[@]} == 0 )); then
    printf '无近期执行记录'
  else
    local i out=""
    for i in "${!parts[@]}"; do
      out+="${out:+；}${parts[i]}"
    done
    printf '%s' "${out}"
  fi
}

# ============ 状态探测：只读备份中心（菜单 9） ============
HOSTS_FILE="${HOSTS_FILE:-/etc/hosts}"
HOSTNAME_FILE="${HOSTNAME_FILE:-/etc/hostname}"
LOCALTIME_FILE="${LOCALTIME_FILE:-/etc/localtime}"
JOURNALD_LIMIT_CONF="${JOURNALD_LIMIT_CONF:-/etc/systemd/journald.conf.d/99-limit.conf}"

hosts_has_hostname() {
  local h="${1:-}"
  [[ -n "${h}" && "${h}" != "不可用" && -r "${HOSTS_FILE}" ]] || return 1
  awk -v target="${h}" '
    {
      sub(/\r$/, "")
      sub(/#.*$/, "")
      if ($0 ~ /^[[:space:]]*$/) next
      if ($1 !~ /^(127\.[0-9]+\.[0-9]+\.[0-9]+|::1)$/) next
      for (i = 2; i <= NF; i++) {
        if ($i == target) { found = 1; exit 0 }
      }
    }
    END { exit (found ? 0 : 1) }
  ' "${HOSTS_FILE}" 2>/dev/null
}

bk_list_dirs() { _bk_dirs -r; }

bk_list_files() {
  local dir="$1"
  [[ -d "${dir}" ]] || return 0
  find "${dir}" -mindepth 1 -maxdepth 1 \( -type f -o -type l \) ! -name '.*.path' 2>/dev/null | LC_ALL=C sort || true
}

_bk_base_name() {   # _bk_base_name <bak_file>：去掉路径及末尾同秒顺延编号 .[0-9]+
  local b
  b="$(basename -- "$1")"
  if [[ "${b}" =~ ^(.+)\.[0-9]+$ ]]; then
    printf '%s' "${BASH_REMATCH[1]}"
  else
    printf '%s' "${b}"
  fi
}

bk_target_path() {
  local bak_file="$1" base canon meta_path
  meta_path="$(_bk_read_meta_path "${bak_file}")"
  if [[ -n "${meta_path}" ]]; then
    printf '%s' "${meta_path}"
    return 0
  fi
  base="$(basename "${bak_file}")"
  canon="$(_bk_base_name "${bak_file}")"
  case "${canon}" in
    01-hardening.conf) printf '%s' "${HARD}" ;;
    sshd_config)       printf '%s' "${SSHD_CFG}" ;;
    jail.local)        printf '%s' "${JAIL}" ;;
    99-1804-sshd.local) printf '%s' "$(f2b_dropin_path)" ;;
    20auto-upgrades)   printf '%s' "${UA_FILE}" ;;
    51unattended-upgrades-1804) printf '%s' "$(ua_clean_file_path)" ;;
    fstab)             printf '%s' "${SWAP_FSTAB:-/etc/fstab}" ;;
    99-swappiness.conf) printf '%s' "${SWAP_SYSCTL_CONF:-/etc/sysctl.d/99-swappiness.conf}" ;;
    99-bbr.conf)       printf '%s' "${BBR_CONF:-/etc/sysctl.d/99-bbr.conf}" ;;
    daemon.json)       printf '%s' "${DOCKER_DAEMON_JSON:-/etc/docker/daemon.json}" ;;
    gai.conf)          printf '%s' "${GAI_CONF:-/etc/gai.conf}" ;;
    localtime)         printf '%s' "${LOCALTIME_FILE:-/etc/localtime}" ;;
    hosts)             printf '%s' "${HOSTS_FILE:-/etc/hosts}" ;;
    99-limit.conf)     printf '%s' "${JOURNALD_LIMIT_CONF:-/etc/systemd/journald.conf.d/99-limit.conf}" ;;
    authorized_keys)   printf '' ;;
    *)
      if [[ -e "${SUDOERS_D_DIR}/${base}" ]] || { v_user "${base}" >/dev/null 2>&1 && grep -qE 'NOPASSWD:|ALL=\(ALL\)' "${bak_file}" 2>/dev/null; }; then
        printf '%s/%s' "${SUDOERS_D_DIR}" "${base}"
      else
        printf ''
      fi
      ;;
  esac
}

bk_is_restorable() {   # bk_is_restorable <bak_file>：仅白名单常规文件且目标路径可解析时返回 0
  local bak_file="$1" canon live_file
  [[ -f "${bak_file}" && ! -L "${bak_file}" ]] || return 1
  canon="$(_bk_base_name "${bak_file}")"
  case "${canon}" in
    01-hardening.conf|jail.local|99-1804-sshd.local|99-limit.conf|99-swappiness.conf|gai.conf|hosts|20auto-upgrades|51unattended-upgrades-1804|99-bbr.conf|daemon.json) ;;
    *) return 1 ;;
  esac
  live_file="$(bk_target_path "${bak_file}")"
  [[ -n "${live_file}" ]]
}



