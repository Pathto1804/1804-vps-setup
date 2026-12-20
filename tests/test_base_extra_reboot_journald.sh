#!/usr/bin/env bash
set -uo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=tests/lib/mock_env.sh
source "${REPO_ROOT}/tests/lib/mock_env.sh"

setup_test_env
load_script_functions "${REPO_ROOT}/00-tui.sh"

# ============ 隔离路径与公共打桩 ============
SSHD_CFG="${TEST_TMP}/etc/ssh/sshd_config"
SSHD_D="${TEST_TMP}/etc/ssh/sshd_config.d"
HARD="${SSHD_D}/01-hardening.conf"
UA_FILE="${TEST_TMP}/etc/apt/apt.conf.d/20auto-upgrades"
JAIL="${TEST_TMP}/etc/fail2ban/jail.local"
HOSTS_FILE="${TEST_TMP}/etc/hosts"
JOURNALD_LIMIT_CONF="${TEST_TMP}/etc/systemd/journald.conf.d/99-limit.conf"
REPORT="${TEST_TMP}/root/vps-init-report.md"
HOME_ALICE="${TEST_TMP}/home/alice"
mkdir -p "$(dirname "${SSHD_CFG}")" "${SSHD_D}" "$(dirname "${UA_FILE}")" "$(dirname "${JAIL}")" \
         "$(dirname "${REPORT}")" "${HOME_ALICE}/.ssh"

cat > "${SSHD_CFG}" <<EOF
Include ${SSHD_D}/*.conf
EOF
printf '127.0.0.1 localhost\n127.0.1.1 vps-b\n' > "${HOSTS_FILE}"
printf 'APT::Periodic::Update-Package-Lists "1";\nAPT::Periodic::Unattended-Upgrade "1";\n' > "${UA_FILE}"
printf 'ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAITestB alice@test\n' > "${HOME_ALICE}/.ssh/authorized_keys"

UFW_STATE_DIR="${TEST_TMP}/ufw_state"
mkdir -p "${UFW_STATE_DIR}"
printf 'active\n' > "${UFW_STATE_DIR}/status"
printf '22\n23456\n' > "${UFW_STATE_DIR}/rules"
sed -i 's/$/\/tcp/' "${UFW_STATE_DIR}/rules"

SS_LISTEN_FILE="${TEST_TMP}/ss_listen_port"
printf '22\n' > "${SS_LISTEN_FILE}"
SSHD_OVERRIDE_FILE="${TEST_TMP}/sshd_override"
: > "${SSHD_OVERRIDE_FILE}"
SSH_RESTART_LOG="${TEST_TMP}/ssh_restart.log"
: > "${SSH_RESTART_LOG}"
APT_LOG="${TEST_TMP}/apt_calls.log"
: > "${APT_LOG}"
SYSCTL_LOG="${TEST_TMP}/sysctl_calls.log"
: > "${SYSCTL_LOG}"
CUR_HOST_FILE="${TEST_TMP}/cur_hostname"
printf 'vps-b\n' > "${CUR_HOST_FILE}"
NTP_ACTIVE_FILE="${TEST_TMP}/ntp_active"
printf 'yes\n' > "${NTP_ACTIVE_FILE}"
NTP_REPAIR_WORKS="${TEST_TMP}/ntp_repair_works"
printf '1\n' > "${NTP_REPAIR_WORKS}"

export TEST_TMP SSHD_CFG SSHD_D HARD UFW_STATE_DIR SS_LISTEN_FILE SSHD_OVERRIDE_FILE \
       SSH_RESTART_LOG APT_LOG SYSCTL_LOG CUR_HOST_FILE NTP_ACTIVE_FILE NTP_REPAIR_WORKS HOME_ALICE

# shellcheck disable=SC2034
ADMIN_USER="alice"

make_mock_bin dpkg-query '
for pkg in "$@"; do
  [[ "${pkg}" == -* ]] && continue
  printf "%s\tinstall ok installed\n" "${pkg}"
done
exit 0'
make_mock_bin apt-get 'echo "$*" >> "${APT_LOG}"; if [[ "${1:-}" == "-s" && "${2:-}" == "full-upgrade" ]]; then echo "0 upgraded, 0 newly installed, 0 to remove and 0 not upgraded."; fi; exit 0'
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
make_mock_bin passwd '[[ "${1:-}" == "-S" ]] && printf "alice P 01/01/2026 0 99999 7 -1\n"; exit 0'
make_mock_bin sudo '[[ "${1:-}" == "-l" ]] && printf "    (ALL : ALL) NOPASSWD: ALL\n"; exit 0'
make_mock_bin usermod 'exit 0'
make_mock_bin needrestart 'exit 0'
make_mock_bin swapon 'echo "/swapfile file 2048M 0B -2"'
make_mock_bin free 'printf "               total        used        free      shared  buff/cache   available\nMem:            3920         512        2200          16        1208        3100\nSwap:           2048           0        2048\n"'
make_mock_bin df 'printf "Filesystem Size Used Avail Use%% Mounted on\n/dev/sda1 40G 8G 32G 20%% /\n"'
make_mock_bin sysctl 'case "${2:-}" in net.ipv4.tcp_congestion_control) echo bbr ;; net.core.default_qdisc) echo fq ;; *) echo 10 ;; esac'
make_mock_bin ss 'printf "State Recv-Q Send-Q Local Address:Port Peer Address:Port\nLISTEN 0 128 0.0.0.0:%s 0.0.0.0:*\n" "$(cat "${SS_LISTEN_FILE}")"'
make_mock_bin ufw '
st="$(cat "${UFW_STATE_DIR}/status")"
case "${1:-}" in
  --force) [[ "${2:-}" == "enable" ]] && printf "active\n" > "${UFW_STATE_DIR}/status" ;;
  allow)   rule="${2:-}"; grep -qxF "${rule}" "${UFW_STATE_DIR}/rules" 2>/dev/null || printf "%s\n" "${rule}" >> "${UFW_STATE_DIR}/rules" ;;
  delete)  [[ "${2:-}" == "allow" ]] && { grep -vxF "${3:-}" "${UFW_STATE_DIR}/rules" > "${UFW_STATE_DIR}/rules.tmp" || true; mv -f "${UFW_STATE_DIR}/rules.tmp" "${UFW_STATE_DIR}/rules"; } ;;
  status)
    printf "Status: %s\n" "${st}"
    if [[ "${2:-}" == "verbose" && "${st}" == "active" ]]; then
      printf "Default: deny (incoming), allow (outgoing), disabled (routed)\n"
      while IFS= read -r r; do [[ -n "${r}" ]] && printf "%s ALLOW IN Anywhere\n" "${r}"; done < "${UFW_STATE_DIR}/rules"
    elif [[ "${2:-}" == "numbered" && "${st}" == "active" ]]; then
      i=1; while IFS= read -r r; do [[ -n "${r}" ]] && { printf "[ %d] %s ALLOW IN Anywhere\n" "${i}" "${r}"; i=$((i+1)); }; done < "${UFW_STATE_DIR}/rules"
    fi ;;
  show) [[ "${2:-}" == "added" ]] && while IFS= read -r r; do [[ -n "${r}" ]] && printf "ufw allow %s\n" "${r}"; done < "${UFW_STATE_DIR}/rules" ;;
esac; exit 0'
make_mock_bin sshd '
[[ "${1:-}" == "-t" ]] && exit 0
if [[ "${1:-}" == "-T" ]]; then
  port=22 root_l=yes pwd_a=yes kbd_a=yes pub_a=yes emp_p=yes x11_f=yes cai=0 cacm=3 max_t=6 au=""
  kbd_key="kbdinteractiveauthentication"
  [[ -n "${MOCK_OLD_OPENSSH:-}" ]] && kbd_key="challengeresponseauthentication"
  if [[ -f "${HARD}" ]]; then
    while IFS= read -r line; do
      case "${line}" in
        Port\ *) port="${line#Port }" ;;
        PermitRootLogin\ *) root_l="${line#PermitRootLogin }" ;;
        PasswordAuthentication\ *) pwd_a="${line#PasswordAuthentication }" ;;
        KbdInteractiveAuthentication\ *) kbd_a="${line#KbdInteractiveAuthentication }" ;;
        ChallengeResponseAuthentication\ *) kbd_a="${line#ChallengeResponseAuthentication }" ;;
        PubkeyAuthentication\ *) pub_a="${line#PubkeyAuthentication }" ;;
        PermitEmptyPasswords\ *) emp_p="${line#PermitEmptyPasswords }" ;;
        X11Forwarding\ *) x11_f="${line#X11Forwarding }" ;;
        ClientAliveInterval\ *) cai="${line#ClientAliveInterval }" ;;
        ClientAliveCountMax\ *) cacm="${line#ClientAliveCountMax }" ;;
        AllowUsers\ *) au="${line#AllowUsers }" ;;
        MaxAuthTries\ *) max_t="${line#MaxAuthTries }" ;;
      esac
    done < "${HARD}"
  fi
  if [[ -s "${SSHD_OVERRIDE_FILE}" ]]; then
    while IFS= read -r ov; do
      case "${ov}" in
        passwordauthentication=*) pwd_a="${ov#passwordauthentication=}" ;;
        kbdinteractiveauthentication=*) kbd_a="${ov#kbdinteractiveauthentication=}" ;;
        challengeresponseauthentication=*) kbd_a="${ov#challengeresponseauthentication=}" ;;
        permitrootlogin=*) root_l="${ov#permitrootlogin=}" ;;
        permitemptypasswords=*) emp_p="${ov#permitemptypasswords=}" ;;
        x11forwarding=*) x11_f="${ov#x11forwarding=}" ;;
        clientaliveinterval=*) cai="${ov#clientaliveinterval=}" ;;
        clientalivecountmax=*) cacm="${ov#clientalivecountmax=}" ;;
      esac
    done < "${SSHD_OVERRIDE_FILE}"
  fi
  printf "port %s\npermitrootlogin %s\npasswordauthentication %s\n%s %s\npubkeyauthentication %s\npermitemptypasswords %s\nx11forwarding %s\nclientaliveinterval %s\nclientalivecountmax %s\nmaxauthtries %s\n" \
    "${port}" "${root_l}" "${pwd_a}" "${kbd_key}" "${kbd_a}" "${pub_a}" "${emp_p}" "${x11_f}" "${cai}" "${cacm}" "${max_t}"
  [[ -n "${au}" ]] && printf "allowusers %s\n" "${au}" || true
fi'
make_mock_bin systemctl '
echo "$*" >> "${SYSCTL_LOG}"
case "${1:-}" in
  is-enabled|is-active)
    [[ "${2:-}" == "ssh.socket" ]] && exit 3
    [[ "${2:-}" == "fail2ban" || "${2:-}" == "chrony" ]] && { echo "active"; exit 0; }
    exit 0 ;;
  cat) [[ "${2:-}" == "chrony" ]] && exit 0; exit 1 ;;
  restart)
    [[ "${2:-}" == "ssh" ]] && { echo "restart ssh" >> "${SSH_RESTART_LOG}"; [[ -f "${HARD}" ]] && { p="$(awk "/^Port /{print \$2}" "${HARD}")"; [[ -n "${p}" ]] && printf "%s\n" "${p}" > "${SS_LISTEN_FILE}"; }; }
    exit 0 ;;
  reboot) echo "REBOOT_CALLED"; exit 0 ;;
esac; exit 0'
make_mock_bin timedatectl '
case "${1:-}" in
  show) echo "Asia/Shanghai" ;;
  list-timezones) printf "Asia/Shanghai\nUTC\n" ;;
  set-ntp) [[ "$(cat "${NTP_REPAIR_WORKS}")" == "1" ]] && printf "yes\n" > "${NTP_ACTIVE_FILE}"; exit 0 ;;
  *) [[ "$(cat "${NTP_ACTIVE_FILE}")" == "yes" ]] && echo "NTP service: active" || echo "NTP service: inactive" ;;
esac; exit 0'
make_mock_bin hostname 'cat "${CUR_HOST_FILE}"'
make_mock_bin hostnamectl '[[ "${1:-}" == "set-hostname" && -n "${2:-}" ]] && printf "%s\n" "$2" > "${CUR_HOST_FILE}"; exit 0'
make_mock_bin journalctl '[[ "${1:-}" == "--disk-usage" ]] && echo "Archived and active journals take up 32.0M in the file system."; exit 0'
make_mock_bin fail2ban-client 'printf "Status for the jail: sshd\nCurrently banned: 0\n"; exit 0'

systemd_present() { return 0; }

# ============ 1. base_do_extra 增减修饰语法（US 4） ============
make_mock_bin dpkg-query 'exit 0'
# 1a. +pkg 在默认基础上追加且去重
: > "${APT_LOG}"
assert_rc 0 act base_do_extra <<< $'+ripgrep +jq\n'
assert_rc 0 grep -qF -- "install -y -- " "${APT_LOG}"
assert_rc 0 grep -qF -- "ripgrep" "${APT_LOG}"
assert_rc 0 grep -qF -- "git" "${APT_LOG}"
jq_cnt="$(grep -o 'jq' "${APT_LOG}" | wc -l | tr -d '[:space:]')"
assert_eq "${jq_cnt}" "1" "+jq 与默认 jq 合并后应去重仅出现 1 次"

# 1b. -pkg 剔除默认包
: > "${APT_LOG}"
assert_rc 0 act base_do_extra <<< $'-zip -vim\n'
assert_rc 0 grep -qF -- "unzip" "${APT_LOG}"
assert_rc 1 grep -qE '(^|[[:space:]])zip([[:space:]]|$)' "${APT_LOG}"
assert_rc 1 grep -qE '(^|[[:space:]])vim([[:space:]]|$)' "${APT_LOG}"

# 1c. +a -b 组合
: > "${APT_LOG}"
assert_rc 0 act base_do_extra <<< $'+bat -less\n'
assert_rc 0 grep -qF -- "bat" "${APT_LOG}"
assert_rc 1 grep -qE '(^|[[:space:]])less([[:space:]]|$)' "${APT_LOG}"

# 1d. 混用带前缀与不带前缀 token -> 拒绝
: > "${APT_LOG}"
run_cap act base_do_extra <<< $'git +bat\n'
assert_eq "${CAP_RC}" "1" "混用普通包名与 +包名 应报错拒绝"
assert_contains "${CAP_OUT}" "混用" "应提示不能混用"
assert_true "混用被拒时不应调用 apt-get" test ! -s "${APT_LOG}"

# 1e. 非法包名拒绝（修饰模式 & 普通模式）
run_cap act base_do_extra <<< $'+Bad_Pkg\n'
assert_eq "${CAP_RC}" "1" "非法 +包名 应拒绝"
assert_contains "${CAP_OUT}" "非法包名" "应提示非法包名"

run_cap act base_do_extra <<< $'-\n'
assert_eq "${CAP_RC}" "1" "空修饰包名 - 应拒绝"

# 1f. 全部剔除默认包 -> 提示跳过且不调 apt-get
: > "${APT_LOG}"
all_minus=""
for p in ${TOOLS_EXTRA_DEFAULT}; do all_minus+="-${p} "; done
run_cap act base_do_extra <<< "${all_minus}"$'\n'
assert_eq "${CAP_RC}" "0" "全部剔除默认包返回 0"
assert_contains "${CAP_OUT}" "未选择额外工具" "全部剔除默认包应提示跳过"
assert_true "全部剔除默认包不应调用 apt-get" test ! -s "${APT_LOG}"

# 恢复 dpkg-query 全部已安装 mock
make_mock_bin dpkg-query '
for pkg in "$@"; do
  [[ "${pkg}" == -* ]] && continue
  printf "%s\tinstall ok installed\n" "${pkg}"
done
exit 0'

# ============ 2. maybe_reboot 续跑命令输出（US 5） ============
REBOOT_FLAG="${TEST_TMP}/reboot-required"
printf '*** System restart required ***\n' > "${REBOOT_FLAG}"
# 提取函数体并仅把文件路径重定向到隔离区，避免触碰工作区外 /var/run
reboot_fn_src="$(sed -n '/^maybe_reboot()/,/^}/p' "${REPO_ROOT}/00-tui.sh" | sed "s|/var/run/reboot-required|${REBOOT_FLAG}|g")"
# shellcheck disable=SC1090
source <(printf '%s\n' "${reboot_fn_src}")
assert_contains "${SCRIPT_RAW_URL}" "Pathto1804/1804-vps-setup/main/00-tui.sh" "SCRIPT_RAW_URL 应指向官方 raw 入口"
CAP_RC=0
CAP_OUT="$( (maybe_reboot <<< $'y\n') 2>&1 )" || CAP_RC=$?
assert_eq "${CAP_RC}" "0" "maybe_reboot 确认重启后执行完 exit 0"
assert_contains_all "${CAP_OUT}" "maybe_reboot 续跑命令" "sudo -i" "bash <(curl -fsSL ${SCRIPT_RAW_URL})" "自动跳过已完成步骤" "REBOOT_CALLED"
rm -f -- "${REBOOT_FLAG}"

# ============ 3. base_do_journald_init（US 3） ============
# 3a. 非 systemd 跳过
systemd_present() { return 1; }
rm -f -- "${JOURNALD_LIMIT_CONF}"
run_cap act base_do_journald_init
assert_eq "${CAP_RC}" "0" "非 systemd 下 base_do_journald_init 返回 0"
assert_contains "${CAP_OUT}" "跳过 journald 日志上限配置" "非 systemd 应提示跳过"
assert_true "非 systemd 下不应创建配置" test ! -e "${JOURNALD_LIMIT_CONF}"

systemd_present() { return 0; }
# 3b. 未配置选 n 跳过
: > "${SYSCTL_LOG}"
run_cap act base_do_journald_init <<< $'n\n'
assert_eq "${CAP_RC}" "0" "选 n 跳过 journald 初始化返回 0"
assert_contains "${CAP_OUT}" "主菜单 2 项 6" "选 n 跳过应提示可回菜单 2 项 6 配置"
assert_true "选 n 不应创建配置" test ! -e "${JOURNALD_LIMIT_CONF}"

# 3c. 未配置默认回车（y）写入 100M 并重启复查
: > "${SYSCTL_LOG}"
run_cap act base_do_journald_init <<< $'\n'
assert_eq "${CAP_RC}" "0" "默认回车写入 journald 100M 返回 0"
assert_eq "$(journald_limit_val)" "100M" "journald_limit_val 读回 100M"
assert_rc 0 grep -qxF "restart systemd-journald" "${SYSCTL_LOG}"

# 3d. 幂等跳过
: > "${SYSCTL_LOG}"
run_cap act base_do_journald_init
assert_eq "${CAP_RC}" "0" "已有配置幂等跳过返回 0"
assert_contains "${CAP_OUT}" "已满足，跳过" "已有配置应提示已满足跳过"
assert_rc 1 grep -qF "restart systemd-journald" "${SYSCTL_LOG}"

# ============ 4. 纯本地连接地址探测与闸门预填（US 6） ============
# 4a. ip_is_private 边界
for priv in 10.0.0.1 127.0.0.1 169.254.1.1 172.16.0.1 172.31.255.254 192.168.1.10 100.64.0.1 100.127.255.1 0.0.0.0 ::1 :: fe80::1 fc00::1 fd12:3456::1; do
  assert_rc 0 ip_is_private "${priv}"
done
for pub in 203.0.113.10 172.15.255.255 172.32.0.1 100.63.255.255 100.128.0.1 1.1.1.1 2001:db8::1 2606:4700:4700::1111; do
  assert_rc 1 ip_is_private "${pub}"
done

# 4b. 安装网络间谍，确保 detect_connect_host 绝不调用外网工具
install_net_spy
# SSH_CONNECTION 公网 IP
SSH_CONNECTION="198.51.100.1 54321 203.0.113.10 22" detect_connect_host
assert_eq "${CONNECT_HOST_DISPLAY}" "203.0.113.10" "SSH_CONNECTION 公网 IP 直接预填"
assert_eq "${CONNECT_HOST_NOTE}" "" "公网 IP 无 NAT 提示"

# SSH_CONNECTION 私网 IP
SSH_CONNECTION="198.51.100.1 54321 10.0.1.25 22" detect_connect_host
assert_eq "${CONNECT_HOST_DISPLAY}" "<host>" "SSH_CONNECTION 私网 IP 退回 <host>"
assert_contains "${CONNECT_HOST_NOTE}" "10.0.1.25" "私网提示含探测到的内网地址"
assert_contains "${CONNECT_HOST_NOTE}" "NAT/VPC" "私网提示说明 NAT/VPC 替换"

# 无 SSH_CONNECTION，退回 ip -4 route get（公网）
unset SSH_CONNECTION
make_mock_bin ip '
if [[ "$*" == "-4 route get 1.1.1.1" ]]; then
  echo "1.1.1.1 via 203.0.113.1 dev eth0 src 203.0.113.42 uid 0"
fi
exit 0'
detect_connect_host
assert_eq "${CONNECT_HOST_DISPLAY}" "203.0.113.42" "ip -4 route get 公网 IP 预填"
assert_eq "${CONNECT_HOST_NOTE}" "" "route 公网 IP 无提示"

# 无 SSH_CONNECTION，退回 ip -4 route get（私网）
make_mock_bin ip '
if [[ "$*" == "-4 route get 1.1.1.1" ]]; then
  echo "1.1.1.1 via 172.16.0.1 dev eth0 src 172.16.0.8 uid 0"
fi
exit 0'
detect_connect_host
assert_eq "${CONNECT_HOST_DISPLAY}" "<host>" "route 私网 IP 退回 <host>"
assert_contains "${CONNECT_HOST_NOTE}" "172.16.0.8" "route 私网提示含地址"

# 全部不可得兜底 <host>
make_mock_bin ip 'exit 1'
detect_connect_host
assert_eq "${CONNECT_HOST_DISPLAY}" "<host>" "无可用地址兜底 <host>"
assert_eq "${CONNECT_HOST_NOTE}" "" "无可用地址无提示"
assert_no_net_calls "detect_connect_host 不得调用任何网络命令"

# 4c. ssh_harden 闸门二输出包含公网 IP / 私网提示
rm -f -- "${HARD}"
printf '22\n' > "${SS_LISTEN_FILE}"
SSH_CONNECTION="198.51.100.1 54321 203.0.113.77 22" run_cap act ssh_harden 23456 <<< $'y\ny\n'
assert_eq "${CAP_RC}" "0" "ssh_harden 公网预填走通"
assert_contains "${CAP_OUT}" "ssh -p 23456 alice@203.0.113.77" "闸门二预填公网 IP"

rm -f -- "${HARD}"
printf '22\n' > "${SS_LISTEN_FILE}"
printf '22/tcp\n23456/tcp\n' > "${UFW_STATE_DIR}/rules"
SSH_CONNECTION="198.51.100.1 54321 10.2.3.4 22" run_cap act ssh_harden 23456 <<< $'y\ny\n'
assert_eq "${CAP_RC}" "0" "ssh_harden 私网提示走通"
assert_contains "${CAP_OUT}" "ssh -p 23456 alice@<host>" "私网闸门二保留 <host>"
assert_contains "${CAP_OUT}" "检测到本机内网地址 10.2.3.4" "私网闸门二显示提示行"
unset SSH_CONNECTION

# ============ 5. 第 3 步 NTP 内置修复 + 主机名可选修改 + 第 4 步闸门地址预填（US 1/2/6） ============
# 5a. NTP 未激活 -> 选 y 调 ntp_do_repair（修复成功）-> 主机名选 n 改名为 new-vps -> 到第 4 步闸门验证 IP 预填 -> 选 n 中止
printf 'no\n' > "${NTP_ACTIVE_FILE}"
printf '1\n' > "${NTP_REPAIR_WORKS}"
printf 'vps-b\n' > "${CUR_HOST_FILE}"
printf '127.0.0.1 localhost\n127.0.1.1 vps-b\n' > "${HOSTS_FILE}"
rm -f -- "${HARD}"
printf '22\n' > "${SS_LISTEN_FILE}"
# 输入：换源=n | Snapshot=y | 可选工具=none | 旧内核清理=y | journald(已100M跳过) | 保持时区=y
#       修复NTP=y | ntp_do_repair确认chrony=y
#       保持主机名=n | 新主机名=new-vps | 确认改名=y
#       选用户=1(alice) | 第4步闸门确认=n（中止即可验证第4步输出）
ADMIN_USER=""
SSH_CONNECTION="198.51.100.1 54321 203.0.113.55 22" run_cap act do_standard_init <<< $'n\ny\nnone\ny\ny\ny\ny\nn\nnew-vps\ny\n1\nn\n'
assert_eq "${CAP_RC}" "1" "第 4 步拒绝闸门中止返回 1"
assert_contains "${CAP_OUT}" "服务：chrony" "第 3 步应调用内置 ntp_do_repair 启用 chrony"
assert_eq "$(cat "${CUR_HOST_FILE}")" "new-vps" "第 3 步选 n 后应修改主机名为 new-vps"
assert_rc 0 grep -qxF "127.0.1.1 new-vps" "${HOSTS_FILE}"
assert_contains "${CAP_OUT}" "alice@203.0.113.55" "第 4 步闸门命令应预填公网 IP"
unset SSH_CONNECTION

# 5b. NTP 修复失败 -> 暂停复检仍未 active -> flow_abort
printf 'no\n' > "${NTP_ACTIVE_FILE}"
printf '0\n' > "${NTP_REPAIR_WORKS}"
# 输入：换源=n | Snapshot=y | 可选工具=none | 旧内核清理=y | journald(跳过) | 保持时区=y | 修复NTP=y | 确认启用chrony=y | pause回车=""
ADMIN_USER=""
run_cap act do_standard_init <<< $'n\ny\nnone\ny\ny\ny\ny\ny\n\n'
assert_eq "${CAP_RC}" "1" "NTP 修复后仍未 active 应中止"
assert_contains "${CAP_OUT}" "NTP 仍未 active" "应输出 NTP 未 active 中止信息"
printf 'yes\n' > "${NTP_ACTIVE_FILE}"
printf '1\n' > "${NTP_REPAIR_WORKS}"

# ============ 6. fail2ban f2b_apply --quick（US 7） ============
rm -f -- "${JAIL}"
# 6a. --quick 默认回车（y）直接使用 86400 / 600 / 3
run_cap act f2b_apply --quick <<< $'\n'
assert_eq "${CAP_RC}" "0" "f2b_apply --quick 默认 y 返回 0"
assert_eq "$(jail_val bantime)" "86400" "--quick 默认 bantime=86400"
assert_eq "$(jail_val findtime)" "600" "--quick 默认 findtime=600"
assert_eq "$(jail_val maxretry)" "3" "--quick 默认 maxretry=3"

# 6b. --quick 选 n 进入自定义输入
run_cap act f2b_apply --quick <<< $'n\n7200\n300\n5\nn\n'
assert_eq "${CAP_RC}" "0" "f2b_apply --quick 选 n 自定义返回 0"
assert_eq "$(jail_val bantime)" "7200" "--quick 自定义 bantime=7200"
assert_eq "$(jail_val findtime)" "300" "--quick 自定义 findtime=300"
assert_eq "$(jail_val maxretry)" "5" "--quick 自定义 maxretry=5"

# 6c. 不传 --quick 保持原有直接逐项输入
run_cap act f2b_apply <<< $'3600\n120\n4\nn\n'
assert_eq "${CAP_RC}" "0" "f2b_apply 无参数直接逐项输入返回 0"
assert_eq "$(jail_val bantime)" "3600" "无参数 bantime=3600"
assert_eq "$(jail_val findtime)" "120" "无参数 findtime=120"
assert_eq "$(jail_val maxretry)" "4" "无参数 maxretry=4"

# ============ 7. SSH 键盘交互认证 + OpenSSH 版本自适应（US 8） ============
# 7a. 辅助函数判定
assert_eq "$(sshd_kbd_key $'port 22\nkbdinteractiveauthentication no')" "kbdinteractiveauthentication" "OpenSSH>=8.7 识别 kbdinteractiveauthentication"
assert_eq "$(sshd_kbd_directive $'port 22\nkbdinteractiveauthentication no')" "KbdInteractiveAuthentication" "OpenSSH>=8.7 指令名"
assert_eq "$(sshd_kbd_key $'port 22\nchallengeresponseauthentication yes')" "challengeresponseauthentication" "OpenSSH<8.7 识别 challengeresponseauthentication"
assert_eq "$(sshd_kbd_directive $'port 22\nchallengeresponseauthentication yes')" "ChallengeResponseAuthentication" "OpenSSH<8.7 指令名"
assert_eq "$(sshd_kbd_key '')" "kbdinteractiveauthentication" "空输出默认兜底 kbdinteractiveauthentication"

# 7b. do_scan_dropins 检出前置 KbdInteractiveAuthentication / ChallengeResponseAuthentication
printf 'KbdInteractiveAuthentication yes\n' > "${SSHD_D}/00-cloud.conf"
run_cap do_scan_dropins
assert_contains "${CAP_OUT}" "KbdInteractiveAuthentication" "do_scan_dropins 应检出 KbdInteractiveAuthentication"
assert_contains "${CAP_OUT}" "排序在 01- 之前" "do_scan_dropins 应提示前置覆盖"
rm -f -- "${SSHD_D}/00-cloud.conf"

# 7c. ssh_harden 前置覆盖导致 kbdinteractiveauthentication=yes -> 还原 HARD 并返回 1
ADMIN_USER="alice"
printf '22/tcp\n23456/tcp\n' > "${UFW_STATE_DIR}/rules"
rm -f -- "${HARD}"
printf 'kbdinteractiveauthentication=yes\n' > "${SSHD_OVERRIDE_FILE}"
: > "${SSH_RESTART_LOG}"
run_cap act ssh_harden 23456 <<< ""
assert_eq "${CAP_RC}" "1" "键盘交互未达标时 ssh_harden 返回 1"
assert_contains "${CAP_OUT}" "KbdInteractiveAuthentication=yes" "中止提示应含 KbdInteractiveAuthentication=yes"
assert_true "键盘交互未达标应还原 ${HARD} 且不重启 ssh" test ! -e "${HARD}" -a ! -s "${SSH_RESTART_LOG}"
: > "${SSHD_OVERRIDE_FILE}"

# 7d. OpenSSH < 8.7 降级写入 ChallengeResponseAuthentication no
rm -f -- "${HARD}"
printf '22\n' > "${SS_LISTEN_FILE}"
MOCK_OLD_OPENSSH=1 run_cap act ssh_harden 23456 <<< $'y\ny\n'
assert_eq "${CAP_RC}" "0" "OpenSSH<8.7 ssh_harden 返回 0"
assert_rc 0 grep -qxF "ChallengeResponseAuthentication no" "${HARD}"
assert_rc 1 grep -qxF "KbdInteractiveAuthentication no" "${HARD}"

# 7e. 正常 OpenSSH >= 8.7 写入 KbdInteractiveAuthentication no
rm -f -- "${HARD}"
printf '22\n' > "${SS_LISTEN_FILE}"
printf '22/tcp\n23456/tcp\n' > "${UFW_STATE_DIR}/rules"
run_cap act ssh_harden 23456 <<< $'y\ny\n'
assert_eq "${CAP_RC}" "0" "OpenSSH>=8.7 ssh_harden 返回 0"
assert_rc 0 grep -qxF "KbdInteractiveAuthentication no" "${HARD}"

# 7f. run_verify 终检：kbdinteractiveauthentication=yes 时标红灯返回 1
printf 'kbdinteractiveauthentication=yes\n' > "${SSHD_OVERRIDE_FILE}"
run_cap run_verify
assert_eq "${CAP_RC}" "1" "键盘交互未关闭时 run_verify 返回红灯"
assert_contains "${CAP_OUT}" "kbdinteractiveauthentication = yes" "终检应明确标出 kbdinteractiveauthentication"

# 7g. 主菜单待办联动：kbdinteractiveauthentication=yes 时提示 [待加固]
# shellcheck disable=SC2034
ADMIN_USER="alice"
UI_TEST_TTY=0 NO_COLOR=1 ui_init_caps
menu_kbd="$(COLUMNS=80 draw_main_menu)"
assert_contains "${menu_kbd}" "[待加固]" "键盘交互未关闭时主菜单应提示 [待加固]"

# 7h. fw_menu 状态区显示「键盘交互」
fw_kbd="$(COLUMNS=80 act fw_menu <<< $'0\n')"
assert_contains "${fw_kbd}" "键盘交互" "fw_menu 应展示键盘交互状态"
assert_contains "${fw_kbd}" "[!] yes" "fw_menu 键盘交互为 yes 时应标黄警告"
: > "${SSHD_OVERRIDE_FILE}"

# ============ 8. Docker 穿透 UFW 风险警示（US 9） ============
d_inst="$(docker_instructions)"
assert_contains_all "${d_inst}" "docker_instructions 穿透警示" "绕过 UFW" "127.0.0.1:8080:80"

export TMPDIR="${TEST_TMP}"
make_mock_bin curl '
out=""
while (( $# > 0 )); do
  if [[ "$1" == "-o" ]]; then out="$2"; shift 2; continue; fi
  shift
done
cat > "${out}" <<'\''INNER'\''
#!/usr/bin/env bash
exit 0
INNER
exit 0'
printf 'active\n' > "${UFW_STATE_DIR}/status"
printf '23456/tcp\n' > "${UFW_STATE_DIR}/rules"
run_cap act base_do_docker <<< $'1\ny\n'
assert_eq "${CAP_RC}" "0" "base_do_docker 成功收尾返回 0"
assert_contains_all "${CAP_OUT}" "base_do_docker 收尾警示" "绕过 UFW" "127.0.0.1:8080:80"

init_body="$(sed -n '/^do_standard_init()/,/^}/p' "${REPO_ROOT}/00-tui.sh")"
assert_contains "${init_body}" "绕过 UFW" "do_standard_init 第 9 步引导语含穿透 UFW 警示"

finish_test_file "test_base_extra_reboot_journald"
