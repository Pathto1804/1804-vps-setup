#!/usr/bin/env bash
set -uo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=tests/lib/mock_env.sh
source "${REPO_ROOT}/tests/lib/mock_env.sh"

setup_test_env
load_script_functions "${REPO_ROOT}/00-tui.sh"

# ============ 隔离路径与公共打桩 ============
BK_ROOT="${TEST_TMP}/vps-init-backups"
SSHD_CFG="${TEST_TMP}/etc/ssh/sshd_config"
SSHD_D="${TEST_TMP}/etc/ssh/sshd_config.d"
HARD="${SSHD_D}/01-hardening.conf"
JAIL="${TEST_TMP}/etc/fail2ban/jail.local"
JAIL_DROPIN=""
UA_FILE="${TEST_TMP}/etc/apt/apt.conf.d/20auto-upgrades"
# shellcheck disable=SC2034
UA_CLEAN_FILE=""
APT_SOURCES_DIR="${TEST_TMP}/etc/apt"
APT_CACHE_DIR="${TEST_TMP}/apt_archives"
CLOUD_CFG_DIR="${TEST_TMP}/etc/cloud"
HOSTS_FILE="${TEST_TMP}/etc/hosts"
# shellcheck disable=SC2034
HOSTNAME_FILE="${TEST_TMP}/etc/hostname"
REPORT="${TEST_TMP}/root/vps-init-report.md"
HOME_ALICE="${TEST_TMP}/home/alice"
AUDIT_LOG="${TEST_TMP}/audit.log"
APT_LOG="${TEST_TMP}/apt_calls.log"
F2B_LOG="${TEST_TMP}/f2b_calls.log"
SYSCTL_LOG="${TEST_TMP}/systemctl.log"
: > "${AUDIT_LOG}"; : > "${APT_LOG}"; : > "${F2B_LOG}"; : > "${SYSCTL_LOG}"

mkdir -p "$(dirname "${SSHD_CFG}")" "${SSHD_D}" "$(dirname "${JAIL}")" \
         "$(dirname "${UA_FILE}")" "${APT_SOURCES_DIR}/sources.list.d" \
         "${APT_CACHE_DIR}" "${CLOUD_CFG_DIR}/cloud.cfg.d" \
         "$(dirname "${REPORT}")" "${HOME_ALICE}/.ssh"

cat > "${SSHD_CFG}" <<EOF
Include ${SSHD_D}/*.conf
EOF
printf '127.0.0.1 localhost\n127.0.1.1 vps-p3\n' > "${HOSTS_FILE}"
printf 'APT::Periodic::Update-Package-Lists "1";\nAPT::Periodic::Unattended-Upgrade "1";\n' > "${UA_FILE}"

SS_LISTEN_FILE="${TEST_TMP}/ss_listen"
printf '22\n' > "${SS_LISTEN_FILE}"
UFW_RULES_FILE="${TEST_TMP}/ufw_rules"
printf '22/tcp\n23456/tcp\n34567/tcp\n' > "${UFW_RULES_FILE}"
CUR_HOST_FILE="${TEST_TMP}/cur_host"
printf 'vps-p3\n' > "${CUR_HOST_FILE}"
NTP_MODE_FILE="${TEST_TMP}/ntp_mode"
printf 'synced\n' > "${NTP_MODE_FILE}"
F2B_BANNED_FILE="${TEST_TMP}/f2b_banned"
: > "${F2B_BANNED_FILE}"
F2B_ACTION_FILE="${TEST_TMP}/f2b_action"
printf 'nftables-multiport\n' > "${F2B_ACTION_FILE}"
F2B_TEST_MODE="${TEST_TMP}/f2b_test_mode"
printf 'ok\n' > "${F2B_TEST_MODE}"
# shellcheck disable=SC2034
ADMIN_USER="alice"

export TEST_TMP AUDIT_LOG APT_LOG F2B_LOG SYSCTL_LOG HARD SSHD_D SSHD_CFG \
       SS_LISTEN_FILE UFW_RULES_FILE CUR_HOST_FILE NTP_MODE_FILE \
       F2B_BANNED_FILE F2B_ACTION_FILE F2B_TEST_MODE HOME_ALICE

make_mock_bin logger 'echo "$*" >> "${AUDIT_LOG}"; exit 0'
make_mock_bin needrestart 'exit 0'
make_mock_bin id '
case "${1:-}" in
  -u) case "${2:-}" in root) echo 0;; alice) echo 1000;; *) exit 1;; esac ;;
  -g) echo 1000 ;;
  -nG) echo "${2:-alice} sudo" ;;
esac'
make_mock_bin getent '
[[ "${1:-}" == "passwd" ]] || exit 2
case "${2:-}" in
  alice) echo "alice:x:1000:1000::${HOME_ALICE}:/bin/bash" ;;
  "")    printf "root:x:0:0::/root:/bin/bash\nalice:x:1000:1000::${HOME_ALICE}:/bin/bash\n" ;;
  *)     exit 2 ;;
esac'
make_mock_bin ss 'printf "State Recv-Q Send-Q Local Address:Port Peer Address:Port\nLISTEN 0 128 0.0.0.0:%s 0.0.0.0:*\n" "$(cat "${SS_LISTEN_FILE}")"'
make_mock_bin sshd '
[[ "${1:-}" == "-t" ]] && exit 0
if [[ "${1:-}" == "-T" ]]; then
  port=22 root_l=no pwd_a=no kbd_a=no pub_a=yes emp_p=no x11_f=no cai=300 cacm=2 max_t=3 au="alice"
  if [[ -f "${HARD}" ]]; then
    while IFS= read -r line; do
      case "${line}" in
        Port\ *) port="${line#Port }" ;;
        AllowUsers\ *) au="${line#AllowUsers }" ;;
      esac
    done < "${HARD}"
  fi
  printf "port %s\npermitrootlogin %s\npasswordauthentication %s\nkbdinteractiveauthentication %s\npubkeyauthentication %s\npermitemptypasswords %s\nx11forwarding %s\nclientaliveinterval %s\nclientalivecountmax %s\nmaxauthtries %s\nallowusers %s\n" \
    "${port}" "${root_l}" "${pwd_a}" "${kbd_a}" "${pub_a}" "${emp_p}" "${x11_f}" "${cai}" "${cacm}" "${max_t}" "${au}"
fi'
make_mock_bin ufw '
case "${1:-}" in
  status)
    printf "Status: active\n"
    if [[ "${2:-}" == "verbose" ]]; then
      printf "Default: deny (incoming), allow (outgoing), disabled (routed)\n"
      while IFS= read -r r; do [[ -n "${r}" ]] && printf "%s ALLOW IN Anywhere\n" "${r}"; done < "${UFW_RULES_FILE}"
    elif [[ "${2:-}" == "numbered" ]]; then
      i=1; while IFS= read -r r; do [[ -n "${r}" ]] && { printf "[ %d] %s ALLOW IN Anywhere\n" "${i}" "${r}"; i=$((i+1)); }; done < "${UFW_RULES_FILE}"
    fi ;;
  allow) rule="${2:-}"; grep -qxF "${rule}" "${UFW_RULES_FILE}" 2>/dev/null || printf "%s\n" "${rule}" >> "${UFW_RULES_FILE}" ;;
  delete) [[ "${2:-}" == "allow" ]] && { grep -vxF "${3:-}" "${UFW_RULES_FILE}" > "${UFW_RULES_FILE}.tmp" || true; mv -f "${UFW_RULES_FILE}.tmp" "${UFW_RULES_FILE}"; } ;;
esac; exit 0'
make_mock_bin systemctl '
echo "$*" >> "${SYSCTL_LOG}"
case "${1:-}" in
  is-active)
    [[ "${2:-}" == "ssh.socket" ]] && exit 3
    [[ "${2:-}" == "fail2ban" || "${2:-}" == "chrony" ]] && { echo "active"; exit 0; }
    exit 0 ;;
  is-enabled)
    [[ "${2:-}" == "ssh.socket" ]] && exit 3
    exit 0 ;;
  cat) [[ "${2:-}" == "chrony" ]] && exit 0; exit 1 ;;
  restart)
    if [[ "${2:-}" == "ssh" && -f "${HARD}" ]]; then
      p="$(awk "/^Port /{print \$2}" "${HARD}")"
      [[ -n "${p}" ]] && printf "%s\n" "${p}" > "${SS_LISTEN_FILE}"
    fi
    exit 0 ;;
esac; exit 0'
make_mock_bin fail2ban-client '
echo "$*" >> "${F2B_LOG}"
mode="$(cat "${F2B_TEST_MODE}")"
if [[ "${1:-}" == "-t" ]]; then
  [[ "${mode}" == "syntax_fail" ]] && exit 1
  exit 0
fi
if [[ "${1:-}" == "status" && "${2:-}" == "sshd" ]]; then
  [[ "${mode}" == "status_fail" ]] && exit 1
  banned="$(cat "${F2B_BANNED_FILE}")"
  cnt=0
  for tok in ${banned}; do [[ -n "${tok}" ]] && cnt=$((cnt + 1)); done
  printf "Status for the jail: sshd\n"
  printf "|- Filter\n|  |- Currently failed: 0\n"
  printf -- "- Actions\n   |- Currently banned: %d\n   |- Banned IP list: %s\n" "${cnt}" "${banned}"
  exit 0
fi
if [[ "${1:-}" == "get" && "${2:-}" == "sshd" && "${3:-}" == "actions" ]]; then
  act_val="$(cat "${F2B_ACTION_FILE}")"
  [[ -n "${act_val}" ]] || exit 1
  printf "The jail sshd has the following actions:\n%s\n" "${act_val}"
  exit 0
fi
if [[ "${1:-}" == "get" && "${2:-}" == "sshd" && "${3:-}" == "banaction" ]]; then
  exit 1
fi
if [[ "${1:-}" == "set" && "${2:-}" == "sshd" ]]; then
  exit 0
fi
exit 0'
make_mock_bin apt-get '
echo "$*" >> "${APT_LOG}"
if [[ "${1:-}" == "-s" && "${2:-}" == "full-upgrade" ]]; then
  printf "Inst openssl [3.0.1] (3.0.2 Debian:12/stable)\n"
  exit 0
fi
if [[ "${1:-}" == "-s" && "${2:-}" == "autoremove" ]]; then
  printf "Remv old-pkg [1.0]\n"
  exit 0
fi
exit 0'
make_mock_bin dpkg-query 'exit 1'
make_mock_bin du 'echo "16M	${1:-}"'
make_mock_bin swapon 'echo "/swapfile file 2048M 0B -2"'
make_mock_bin sysctl 'case "${2:-}" in net.ipv4.tcp_congestion_control) echo bbr ;; net.core.default_qdisc) echo fq ;; *) echo 10 ;; esac'
make_mock_bin df 'printf "Filesystem Size Used Avail Use%% Mounted on\n/dev/sda1 40G 8G 32G 20%% /\n"'
make_mock_bin hostname 'cat "${CUR_HOST_FILE}"'
make_mock_bin hostnamectl '[[ "${1:-}" == "set-hostname" && -n "${2:-}" ]] && printf "%s\n" "$2" > "${CUR_HOST_FILE}"; exit 0'
make_mock_bin timedatectl '
case "${1:-}" in
  show) echo "Asia/Shanghai" ;;
  list-timezones) printf "Asia/Shanghai\nUTC\n" ;;
  set-ntp) echo "set-ntp $2" >> "${SYSCTL_LOG}"; exit 0 ;;
  *)
    case "$(cat "${NTP_MODE_FILE}")" in
      synced)   printf "System clock synchronized: yes\nNTP service: active\n" ;;
      unsynced) printf "System clock synchronized: no\nNTP service: active\n" ;;
      inactive) printf "System clock synchronized: no\nNTP service: inactive\n" ;;
    esac ;;
esac; exit 0'
systemd_present() { return 0; }

# ============ 1. US-29: fail2ban drop-in 兼容与迁移 ============
assert_eq "$(f2b_dropin_path)" "${TEST_TMP}/etc/fail2ban/jail.d/99-1804-sshd.local" "f2b_dropin_path 动态解析到 jail.d/99-1804-sshd.local"

JAIL_DROPIN="${TEST_TMP}/custom-dropin/99-1804-sshd.local"
assert_eq "$(f2b_dropin_path)" "${JAIL_DROPIN}" "JAIL_DROPIN 环境变量可覆盖 drop-in 路径"
JAIL_DROPIN=""

cat > "${JAIL}" <<'EOF'
[DEFAULT]
bantime = 3600

[nginx-http-auth]
enabled = true
port = http,https

[sshd]
enabled = true
port = 22222
bantime = 43200
findtime = 300
maxretry = 5
ignoreip = 127.0.0.1/8 ::1 198.51.100.1
bantime.increment = true
bantime.factor = 2
bantime.maxtime = 172800
banaction = iptables-multiport
EOF
LEGACY_BEFORE="$(cat "${JAIL}")"

assert_rc 0 f2b_has_legacy_sshd
assert_eq "$(f2b_active_conf_file)" "${JAIL}" "drop-in 不存在时 f2b_active_conf_file 回退 jail.local"
assert_eq "$(jail_val port)" "22222" "jail_val 回退读取老机器 jail.local port"
assert_eq "$(jail_val maxretry)" "5" "jail_val 回退读取老机器 jail.local maxretry"

# 状态页与菜单显示老机器迁移提示
menu_legacy="$(COLUMNS=80 act f2b_menu <<< $'0\n' 2>&1)"
assert_contains_all "${menu_legacy}" "老机器提示" "99-1804-sshd.local" "保留 jail.local 内其他规则" "封禁后端" "nftables-multiport" "累进封禁"

# f2b_apply --quick 写入 drop-in，继承原参数/ignoreip/累进封禁，且绝不改动老机器 jail.local
printf '22222\n' > "${SS_LISTEN_FILE}"
printf 'Port 22222\nAllowUsers alice\n' > "${HARD}"
: > "${AUDIT_LOG}"
run_cap act f2b_apply --quick <<< $'\n'
assert_eq "${CAP_RC}" "0" "f2b_apply --quick 迁移返回 0"
assert_contains "${CAP_OUT}" "99-1804-sshd.local" "f2b_apply 输出老机器迁移提示"
assert_eq "$(cat "${JAIL}")" "${LEGACY_BEFORE}" "老机器 jail.local（含 nginx-http-auth）必须完好无损"
dp="$(f2b_dropin_path)"
assert_true "应创建独立 drop-in" test -f "${dp}"
assert_eq "$(f2b_active_conf_file)" "${dp}" "drop-in 创建后 f2b_active_conf_file 优先返回 drop-in"
assert_rc 0 grep -qxF "port = 22222" "${dp}"
assert_rc 0 grep -qxF "ignoreip = 127.0.0.1/8 ::1 198.51.100.1" "${dp}"
assert_rc 0 grep -qxF "bantime.increment = true" "${dp}"
assert_rc 0 grep -qxF "bantime.factor = 2" "${dp}"
assert_rc 0 grep -qxF "bantime.maxtime = 172800" "${dp}"
assert_rc 0 grep -qF "action=write_file target=${dp} result=ok" "${AUDIT_LOG}"
assert_rc 1 f2b_has_legacy_sshd

# 读优先级：drop-in 覆盖 jail.local
f2b_write_jail 23456 7200 600 4 >/dev/null
assert_eq "$(jail_val port)" "23456" "jail_val 优先读取 drop-in port"
assert_eq "$(_ini_val "${JAIL}" "[sshd]" "port")" "22222" "jail.local 原 port 未被覆盖"
assert_eq "$(jail_val ignoreip)" "127.0.0.1/8 ::1 198.51.100.1" "f2b_write_jail 4 参数模式自动保留 ignoreip"
assert_eq "$(jail_val bantime.increment)" "true" "f2b_write_jail 自动保留 bantime.increment"
assert_eq "$(jail_val bantime.factor)" "2" "f2b_write_jail 自动保留 bantime.factor"
assert_eq "$(jail_val bantime.maxtime)" "172800" "f2b_write_jail 自动保留 bantime.maxtime"

# 终检：无 jail.local 仅有 drop-in 时不误报警告
rm -f -- "${JAIL}"
printf 'Port 23456\nAllowUsers alice\n' > "${HARD}"
printf '23456\n' > "${SS_LISTEN_FILE}"
printf '23456/tcp\n' > "${UFW_RULES_FILE}"
run_cap run_verify
assert_eq "${CAP_RC}" "0" "仅存在 99-1804-sshd.local 时终检通过无红灯"
assert_contains "${CAP_OUT}" "99-1804-sshd.local 端口与 sshd 一致（23456）" "终检应识别 99-1804-sshd.local 且不因缺 jail.local 误报"

# 备份中心识别并受控恢复 99-1804-sshd.local
SNAP="${BK_ROOT}/20261219-090000"
mkdir -p "${SNAP}"
printf '[sshd]\nport = 23456\nmaxretry = 7\n' > "${SNAP}/99-1804-sshd.local"
assert_eq "$(bk_target_path "${SNAP}/99-1804-sshd.local")" "${dp}" "bk_target_path 映射 99-1804-sshd.local"
assert_rc 0 bk_is_restorable "${SNAP}/99-1804-sshd.local"
assert_rc 0 act bk_restore_file "${SNAP}/99-1804-sshd.local" <<< $'y\n'
assert_rc 0 grep -qxF "maxretry = 7" "${dp}"
printf 'status_fail\n' > "${F2B_TEST_MODE}"
printf '[sshd]\nport = 23456\nmaxretry = 3\n' > "${dp}"
assert_rc 1 act bk_restore_file "${SNAP}/99-1804-sshd.local" <<< $'y\n'
assert_rc 0 grep -qxF "maxretry = 3" "${dp}"
printf 'ok\n' > "${F2B_TEST_MODE}"

# ============ 2. US-24: 模块 5 改端口联动同步 fail2ban ============
printf '22\n' > "${SS_LISTEN_FILE}"
printf '22/tcp\n23456/tcp\n34567/tcp\n' > "${UFW_RULES_FILE}"
rm -f -- "${HARD}"
f2b_write_jail 22222 86400 600 3 "127.0.0.1/8 ::1 203.0.113.5" "true" "3" "864000" >/dev/null
: > "${AUDIT_LOG}"
# 改端口到 34567：闸门一 y | 闸门二 y | 同步 fail2ban y
run_cap act fw_do_change_port <<< $'34567\ny\ny\ny\n'
assert_eq "${CAP_RC}" "0" "改端口联动同步 fail2ban 返回 0"
assert_eq "$(jail_val port)" "34567" "fail2ban drop-in 端口已同步为 34567"
assert_eq "$(jail_val ignoreip)" "127.0.0.1/8 ::1 203.0.113.5" "联动同步保留 ignoreip"
assert_eq "$(jail_val bantime.increment)" "true" "联动同步保留 bantime.increment"
assert_eq "$(jail_val bantime.factor)" "3" "联动同步保留 bantime.factor"
assert_eq "$(jail_val bantime.maxtime)" "864000" "联动同步保留 bantime.maxtime"
assert_rc 0 grep -qF "action=f2b_port_sync" "${AUDIT_LOG}"

# 选 n 跳过联动仅提醒
printf '22\n' > "${SS_LISTEN_FILE}"
printf '22/tcp\n23456/tcp\n34567/tcp\n' > "${UFW_RULES_FILE}"
rm -f -- "${HARD}"
run_cap act fw_do_change_port <<< $'23456\ny\ny\nn\n'
assert_eq "${CAP_RC}" "0" "改端口拒绝联动返回 0"
assert_eq "$(jail_val port)" "34567" "选 n 时不改动 fail2ban 端口"
assert_contains "${CAP_OUT}" "主菜单 6" "选 n 时提醒前往主菜单 6 手动同步"

# ============ 3. US-30: 解封 IP 先列封禁列表支持选号或手输 ============
printf '203.0.113.10 2001:db8::42\n' > "${F2B_BANNED_FILE}"
mapfile -t bips < <(f2b_banned_ips)
assert_eq "${#bips[@]}" "2" "f2b_banned_ips 解析出 2 个 IP"
assert_eq "${bips[0]}" "203.0.113.10" "第 1 个被封禁 IP 正确"
assert_eq "${bips[1]}" "2001:db8::42" "第 2 个被封禁 IP 正确"

: > "${F2B_LOG}"
run_cap act f2b_do_ban <<< $'2\n2\n'
assert_eq "${CAP_RC}" "0" "解封选号返回 0"
assert_contains_all "${CAP_OUT}" "解封列表" "203.0.113.10" "2001:db8::42" "手动输入 IP"
assert_rc 0 grep -qxF "set sshd unbanip 2001:db8::42" "${F2B_LOG}"

: > "${F2B_LOG}"
run_cap act f2b_do_ban <<< $'2\n3\n198.51.100.77\n'
assert_eq "${CAP_RC}" "0" "解封选择手动输入返回 0"
assert_rc 0 grep -qxF "set sshd unbanip 198.51.100.77" "${F2B_LOG}"

: > "${F2B_BANNED_FILE}"
: > "${F2B_LOG}"
run_cap act f2b_do_ban <<< $'2\n\n'
assert_eq "${CAP_RC}" "0" "无封禁 IP 空回车返回 0"
assert_contains "${CAP_OUT}" "当前无被封禁 IP" "无封禁 IP 时给出明确提示"
assert_rc 1 grep -qF "unbanip" "${F2B_LOG}"

# ============ 4. US-31: 封禁后端回退与累进封禁开关 ============
printf '\n' > "${F2B_ACTION_FILE}"
printf '[sshd]\nport = 23456\nbanaction = iptables-allports\n' > "${dp}"
assert_eq "$(f2b_banaction)" "iptables-allports" "运行态无输出时 f2b_banaction 回退配置 banaction"
printf '[sshd]\nport = 23456\n' > "${dp}"
assert_eq "$(f2b_banaction)" "默认（未显式指定）" "配置亦无 banaction 时兜底默认提示"
printf 'nftables-multiport\n' > "${F2B_ACTION_FILE}"
assert_eq "$(f2b_banaction)" "nftables-multiport" "运行态有输出时优先展示运行态 actions"

# 开启累进封禁 -> 再关闭累进封禁
printf '23456\n' > "${SS_LISTEN_FILE}"
printf 'Port 23456\nAllowUsers alice\n' > "${HARD}"
assert_rc 0 act f2b_do_params <<< $'86400\n600\n3\ny\n2\n300000\ny\n'
assert_eq "$(jail_val bantime.increment)" "true" "f2b_do_params 开启累进封禁"
assert_eq "$(jail_val bantime.factor)" "2" "f2b_do_params 写入 factor"
assert_eq "$(jail_val bantime.maxtime)" "300000" "f2b_do_params 写入 maxtime"

assert_rc 0 act f2b_do_params <<< $'86400\n600\n3\nn\ny\n'
assert_eq "$(jail_val bantime.increment)" "false" "f2b_do_params 可关闭累进封禁并显式写 false"

# ============ 5. US-10 & US-11: APT 源解析（传统+DEB822）、连通性、换源前备份 ============
cat > "${APT_SOURCES_DIR}/sources.list" <<'EOF'
# 注释应忽略
deb http://deb.debian.org/debian bookworm main
deb [signed-by=/usr/share/keyrings/foo.gpg arch=amd64] https://security.debian.org/debian-security bookworm-security main
deb-src http://deb.debian.org/debian bookworm main
EOF
cat > "${APT_SOURCES_DIR}/sources.list.d/extra.list" <<'EOF'
deb https://mirrors.example.org/extra bookworm main
EOF
cat > "${APT_SOURCES_DIR}/sources.list.d/debian.sources" <<'EOF'
Types: deb
URIs: https://deb822.example.org/debian https://deb822-b.example.org/debian
Suites: bookworm
Enabled: yes

Types: deb
URIs: https://disabled.example.org/debian
Suites: bookworm
Enabled: no
EOF

mapfile -t srcs < <(apt_active_sources_summary)
assert_eq "${#srcs[@]}" "5" "APT 源摘要应去重提取 5 个启用源（含 DEB822，排除 Enabled: no）"
assert_eq "${srcs[0]}" "http://deb.debian.org/debian" "解析传统 sources.list"
assert_eq "${srcs[1]}" "https://security.debian.org/debian-security" "解析带方括号选项 deb 行"
assert_eq "${srcs[2]}" "https://mirrors.example.org/extra" "解析 sources.list.d/*.list"
assert_eq "${srcs[3]}" "https://deb822.example.org/debian" "解析 DEB822 URIs 首项"
assert_eq "${srcs[4]}" "https://deb822-b.example.org/debian" "解析 DEB822 URIs 次项"

make_mock_bin curl '
if [[ "${1:-}" == "-fsSI" ]]; then
  exit 0
fi
out=""
while (( $# > 0 )); do
  if [[ "$1" == "-o" ]]; then out="$2"; shift 2; continue; fi
  shift
done
printf "#!/usr/bin/env bash\nexit 0\n" > "${out}"
exit 0'
assert_contains "$(apt_sources_connectivity_summary)" "可访问（http://deb.debian.org/debian）" "curl 成功时报告可访问"
mirror_out="$(act mirror_info_menu <<< $'n\n\n' 2>&1)"
assert_contains_all "${mirror_out}" "mirror_info_menu" "当前软件源与连通性" "deb822.example.org" "可访问"

rm -rf -- "${BK_ROOT}"
: > "${AUDIT_LOG}"
assert_rc 0 act mirror_execute_linuxmirrors
assert_backup_has "${BK_ROOT}" sources.list "deb http://deb.debian.org/debian bookworm main" "换源前自动备份 sources.list"
assert_backup_has "${BK_ROOT}" extra.list "deb https://mirrors.example.org/extra bookworm main" "换源前自动备份 extra.list"
assert_backup_has "${BK_ROOT}" debian.sources "URIs: https://deb822.example.org/debian https://deb822-b.example.org/debian" "换源前自动备份 debian.sources"
assert_rc 0 grep -qF "action=apt_source_backup" "${AUDIT_LOG}"

make_mock_bin curl 'exit 28'
assert_contains "$(apt_sources_connectivity_summary)" "超时或不可达" "curl 超时报告超时或不可达且不中断"

# ============ 6. US-12: 全部 APT 写操作带 DPkg::Lock::Timeout=60 ============
: > "${APT_LOG}"
# shellcheck disable=SC2034
APT_UPDATED=1
assert_rc 0 act apt_install_pkgs htop
assert_rc 0 act apt_full_upgrade
assert_rc 0 act base_do_clean <<< $'y\ny\nn\n'
assert_rc 0 grep -qxF -- "-o DPkg::Lock::Timeout=60 install -y -- htop" "${APT_LOG}"
assert_rc 0 grep -qxF -- "-o DPkg::Lock::Timeout=60 full-upgrade -y" "${APT_LOG}"
assert_rc 0 grep -qxF -- "-o DPkg::Lock::Timeout=60 autoremove -y" "${APT_LOG}"
assert_rc 0 grep -qxF -- "-o DPkg::Lock::Timeout=60 clean" "${APT_LOG}"

# ============ 7. US-13: 自动更新旧内核与无用依赖清理片段 ============
clean_cf="$(ua_clean_file_path)"
assert_eq "${clean_cf}" "${TEST_TMP}/etc/apt/apt.conf.d/51unattended-upgrades-1804" "ua_clean_file_path 默认落点正确"
assert_rc 1 ua_cleanup_enabled
assert_rc 0 act ua_enable <<< $'y\n'
assert_rc 0 ua_cleanup_enabled
assert_rc 0 grep -qxF 'Unattended-Upgrade::Remove-Unused-Kernel-Packages "true";' "${clean_cf}"
assert_rc 0 grep -qxF 'Unattended-Upgrade::Remove-Unused-Dependencies "true";' "${clean_cf}"
base_out="$(COLUMNS=80 act base_menu <<< $'0\n' 2>&1)"
assert_contains "${base_out}" "含旧内核清理" "base_menu 状态栏展示已开启旧内核清理"

# 回退识别发行版 50unattended-upgrades
rm -f -- "${clean_cf}"
printf 'Unattended-Upgrade::Remove-Unused-Kernel-Packages "true";\nUnattended-Upgrade::Remove-Unused-Dependencies "true";\n' \
  > "${TEST_TMP}/etc/apt/apt.conf.d/50unattended-upgrades"
assert_rc 0 ua_cleanup_enabled
rm -f -- "${TEST_TMP}/etc/apt/apt.conf.d/50unattended-upgrades"

# ============ 8. US-16: cloud-init 覆盖主机名预警 ============
assert_rc 1 cloud_init_overwrites_hostname
printf '# cloud-init config\n' > "${CLOUD_CFG_DIR}/cloud.cfg"
assert_rc 0 cloud_init_overwrites_hostname
printf 'preserve_hostname: true\n' > "${CLOUD_CFG_DIR}/cloud.cfg"
assert_rc 1 cloud_init_overwrites_hostname
printf 'preserve_hostname: false\n' > "${CLOUD_CFG_DIR}/cloud.cfg.d/10-reset.cfg"
assert_rc 0 cloud_init_overwrites_hostname
printf 'preserve_hostname: true\n' > "${CLOUD_CFG_DIR}/cloud.cfg.d/99-preserve-hostname.cfg"
assert_rc 1 cloud_init_overwrites_hostname

# 注释掉的 true 不生效
rm -f -- "${CLOUD_CFG_DIR}/cloud.cfg.d"/*.cfg
printf '# preserve_hostname: true\n' > "${CLOUD_CFG_DIR}/cloud.cfg"
assert_rc 0 cloud_init_overwrites_hostname
ci_warn_out="$(act hostname_do_set <<< $'vps-cloud-new\ny\n' 2>&1)"
assert_contains_all "${ci_warn_out}" "hostname_do_set cloud-init 预警" "preserve_hostname: true" "99-preserve-hostname.cfg" "可能被云平台重置"

# ============ 9. US-17: NTP 三态区分与当前系统时间展示 ============
printf '23456\n' > "${SS_LISTEN_FILE}"
printf 'Port 23456\nAllowUsers alice\n' > "${HARD}"
printf '23456/tcp\n' > "${UFW_RULES_FILE}"
f2b_write_jail 23456 86400 600 3 >/dev/null

# 三态 1：active + synced
printf 'synced\n' > "${NTP_MODE_FILE}"
assert_rc 0 ntp_active
assert_rc 0 ntp_synced
tz_s1="$(COLUMNS=80 act timezone_menu <<< $'0\n' 2>&1)"
assert_contains_all "${tz_s1}" "timezone_menu synced" "当前时间" "active（时钟已同步）"
run_cap run_verify
assert_contains "${CAP_OUT}" "[OK] NTP 服务运行且时钟已同步" "终检区分已同步"

# 三态 2：active + unsynced
printf 'unsynced\n' > "${NTP_MODE_FILE}"
assert_rc 0 ntp_active
assert_rc 1 ntp_synced
tz_s2="$(COLUMNS=80 act timezone_menu <<< $'0\n' 2>&1)"
assert_contains "${tz_s2}" "active（时钟尚未同步）" "菜单 3 显示运行未同步"
rep_s2="$(act ntp_do_repair 2>&1)"
assert_eq "$?" "0" "active 但未同步时 ntp_do_repair 返回 0"
assert_contains_all "${rep_s2}" "ntp_do_repair unsynced" "尚未完成同步" "UDP 123"
run_cap run_verify
assert_contains "${CAP_OUT}" "[!] NTP 服务运行但时钟未同步" "终检对运行未同步判黄灯"

# 三态 3：inactive
printf 'inactive\n' > "${NTP_MODE_FILE}"
assert_rc 1 ntp_active
assert_rc 1 ntp_synced
tz_s3="$(COLUMNS=80 act timezone_menu <<< $'0\n' 2>&1)"
assert_contains "${tz_s3}" "未 active" "菜单 3 显示未 active"
run_cap run_verify
assert_contains "${CAP_OUT}" "[!] NTP 未激活" "终检对未激活判黄灯"

# 网络命令零意外调用（复测只读探针 cloud_init / ntp / jail）
install_net_spy
cloud_init_overwrites_hostname >/dev/null || true
ntp_synced >/dev/null || true
f2b_banaction >/dev/null || true
assert_no_net_calls "Phase 3 只读探针不得触发外网命令"

finish_test_file "test_compat_fail2ban_apt_ntp"
