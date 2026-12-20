#!/usr/bin/env bash
set -uo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=tests/lib/mock_env.sh
source "${REPO_ROOT}/tests/lib/mock_env.sh"

setup_test_env
load_script_functions "${REPO_ROOT}/00-tui.sh"

# ============ 隔离路径 ============
SSHD_CFG="${TEST_TMP}/etc/ssh/sshd_config"
SSHD_D="${TEST_TMP}/etc/ssh/sshd_config.d"
HARD="${SSHD_D}/01-hardening.conf"
UA_FILE="${TEST_TMP}/etc/apt/apt.conf.d/20auto-upgrades"
UA_STAMP_FILE="${TEST_TMP}/var/lib/apt/periodic/upgrade-stamp"
UA_LOG_FILE="${TEST_TMP}/var/log/unattended-upgrades/unattended-upgrades.log"
JAIL="${TEST_TMP}/etc/fail2ban/jail.local"
JOURNALD_LIMIT_CONF="${TEST_TMP}/etc/systemd/journald.conf.d/99-limit.conf"
SWAP_SYSCTL_CONF="${TEST_TMP}/etc/sysctl.d/99-swappiness.conf"
GAI_CONF="${TEST_TMP}/etc/gai.conf"
SUDOERS_D_DIR="${TEST_TMP}/etc/sudoers.d"
REPORT="${TEST_TMP}/root/vps-init-report.md"
BK_ROOT="${TEST_TMP}/vps-init-backups"
HOME_ALICE="${TEST_TMP}/home/alice"
GH_TMPDIR="${TEST_TMP}/gh_tmp"
mkdir -p "$(dirname "${SSHD_CFG}")" "${SSHD_D}" "$(dirname "${UA_FILE}")" \
         "$(dirname "${UA_STAMP_FILE}")" "$(dirname "${UA_LOG_FILE}")" \
         "$(dirname "${JAIL}")" "$(dirname "${JOURNALD_LIMIT_CONF}")" \
         "$(dirname "${SWAP_SYSCTL_CONF}")" "${SUDOERS_D_DIR}" \
         "$(dirname "${REPORT}")" "${HOME_ALICE}/.ssh" "${GH_TMPDIR}"

cat > "${SSHD_CFG}" <<EOF
Include ${SSHD_D}/*.conf
EOF
printf 'APT::Periodic::Update-Package-Lists "1";\nAPT::Periodic::Unattended-Upgrade "1";\n' > "${UA_FILE}"
printf '[sshd]\nport = 23456\n' > "${JAIL}"
printf '2026-12-18 06:00:00,000 INFO All upgrades installed\n' > "${UA_LOG_FILE}"
touch "${UA_STAMP_FILE}"

# 场景控制文件
EXTRA_UID0_FILE="${TEST_TMP}/extra_uid0"
: > "${EXTRA_UID0_FILE}"
SS_SCENARIO_FILE="${TEST_TMP}/ss_scenario"
printf 'clean\n' > "${SS_SCENARIO_FILE}"
F2B_FAIL_MODE="${TEST_TMP}/f2b_fail_mode"
printf 'ok\n' > "${F2B_FAIL_MODE}"
SYSCTL_FAIL_MODE="${TEST_TMP}/sysctl_fail_mode"
printf 'ok\n' > "${SYSCTL_FAIL_MODE}"
JRN_RESTART_MODE="${TEST_TMP}/jrn_restart_mode"
printf 'ok\n' > "${JRN_RESTART_MODE}"
SS_LISTEN_FILE="${TEST_TMP}/ss_listen_port"
printf '23456\n' > "${SS_LISTEN_FILE}"
HOSTNAME_VAL="${TEST_TMP}/hostname_val"
printf 'prod-vps-01\n' > "${HOSTNAME_VAL}"
PROC_CPUINFO="${TEST_TMP}/cpuinfo"
# shellcheck disable=SC2034
ADMIN_USER="alice"
# shellcheck disable=SC2034
SUDO_GROUP_MEMBERS="${TEST_TMP}/sudo_members"
printf 'alice\n' > "${SUDO_GROUP_MEMBERS}"
# shellcheck disable=SC2034
SYSCTL_CALL_LOG="${TEST_TMP}/sysctl_calls.log"
: > "${SYSCTL_CALL_LOG}"
# shellcheck disable=SC2034
F2B_RESTART_LOG="${TEST_TMP}/f2b_restart.log"
: > "${F2B_RESTART_LOG}"
# shellcheck disable=SC2034
JRN_RESTART_LOG="${TEST_TMP}/jrn_restart.log"
: > "${JRN_RESTART_LOG}"

export TEST_TMP SSHD_CFG SSHD_D HARD JAIL HOME_ALICE EXTRA_UID0_FILE SS_SCENARIO_FILE \
       F2B_FAIL_MODE SYSCTL_FAIL_MODE JRN_RESTART_MODE SS_LISTEN_FILE HOSTNAME_VAL \
       SUDO_GROUP_MEMBERS SYSCTL_CALL_LOG F2B_RESTART_LOG JRN_RESTART_LOG JOURNALD_LIMIT_CONF

# ============ 通用 mock 命令 ============
systemd_present() { return 0; }
make_mock_bin hostname 'cat "${HOSTNAME_VAL}"'
make_mock_bin sshd '
[[ "${1:-}" == "-t" ]] && exit 0
if [[ "${1:-}" == "-T" ]]; then
  port="$(cat "${SS_LISTEN_FILE}")"
  if [[ -f "${HARD}" ]]; then
    p="$(awk "/^Port /{print \$2}" "${HARD}")"
    [[ -n "${p}" ]] && port="${p}"
  fi
  printf "port %s\npermitrootlogin no\npasswordauthentication no\nkbdinteractiveauthentication no\npubkeyauthentication yes\npermitemptypasswords no\nx11forwarding no\nclientaliveinterval 300\nclientalivecountmax 2\nallowusers alice\nmaxauthtries 3\n" "${port}"
fi'
make_mock_bin ufw '
case "${1:-}" in
  status)
    printf "Status: active\nDefault: deny (incoming), allow (outgoing), disabled (routed)\n"
    if [[ "${2:-}" == "verbose" ]]; then
      printf "23456/tcp ALLOW IN Anywhere\n"
    elif [[ "${2:-}" == "numbered" ]]; then
      printf "[ 1] 23456/tcp ALLOW IN Anywhere\n"
    fi ;;
  delete|allow|--force) exit 0 ;;
esac; exit 0'
make_mock_bin ss '
sc="$(cat "${SS_SCENARIO_FILE}")"
printf "Netid State Recv-Q Send-Q Local Address:Port Peer Address:Port Process\n"
printf "tcp LISTEN 0 128 127.0.0.1:5432 0.0.0.0:* users:((\"postgres\",pid=10,fd=3))\n"
printf "tcp LISTEN 0 128 [::1]:6379 [::]:* users:((\"redis\",pid=11,fd=3))\n"
printf "udp UNCONN 0 0 127.0.0.53%%lo:53 0.0.0.0:* users:((\"systemd-resolve\",pid=12,fd=3))\n"
printf "tcp LISTEN 0 128 0.0.0.0:%s 0.0.0.0:* users:((\"sshd\",pid=13,fd=3))\n" "$(cat "${SS_LISTEN_FILE}")"
if [[ "${sc}" == "docker" ]]; then
  printf "tcp LISTEN 0 4096 0.0.0.0:8080 0.0.0.0:* users:((\"docker-proxy\",pid=200,fd=4))\n"
  printf "tcp LISTEN 0 4096 [::]:8080 [::]:* users:((\"dockerd\",pid=201,fd=4))\n"
  printf "udp UNCONN 0 0 0.0.0.0:5353 0.0.0.0:* users:((\"avahi-daemon\",pid=202,fd=5))\n"
elif [[ "${sc}" == "public" ]]; then
  printf "tcp LISTEN 0 511 0.0.0.0:443 0.0.0.0:* users:((\"nginx\",pid=300,fd=6))\n"
fi'
make_mock_bin systemctl '
case "${1:-}" in
  is-active)
    [[ "${2:-}" == "ssh.socket" ]] && exit 3
    echo "active"; exit 0 ;;
  is-enabled)
    [[ "${2:-}" == "ssh.socket" ]] && exit 3
    echo "enabled"; exit 0 ;;
  --failed) printf "0 loaded units listed.\n"; exit 0 ;;
  show)
    printf "LastTriggerUSec=Fri 2026-12-18 06:00:00 UTC\nResult=success\n\n"
    printf "LastTriggerUSec=Fri 2026-12-18 06:00:05 UTC\nResult=success\n"
    exit 0 ;;
  restart)
    case "${2:-}" in
      ssh)
        [[ -f "${HARD}" ]] && { p="$(awk "/^Port /{print \$2}" "${HARD}")"; [[ -n "${p}" ]] && printf "%s\n" "${p}" > "${SS_LISTEN_FILE}"; } ;;
      fail2ban)
        echo "restart fail2ban" >> "${F2B_RESTART_LOG}"
        [[ "$(cat "${F2B_FAIL_MODE}")" == "restart_fail" ]] && exit 1 ;;
      systemd-journald)
        echo "restart systemd-journald" >> "${JRN_RESTART_LOG}"
        [[ "$(cat "${JRN_RESTART_MODE}")" == "fail" ]] && exit 1
        if [[ "$(cat "${JRN_RESTART_MODE}")" == "corrupt" ]]; then
          printf "[Journal]\nSystemMaxUse=999M\n" > "${JOURNALD_LIMIT_CONF}"
          printf "ok\n" > "${JRN_RESTART_MODE}"
        fi ;;
    esac
    exit 0 ;;
esac; exit 0'
make_mock_bin fail2ban-client '
mode="$(cat "${F2B_FAIL_MODE}")"
case "${1:-}" in
  -t) [[ "${mode}" == "syntax_fail" ]] && exit 1; exit 0 ;;
  status)
    [[ "${mode}" == "status_fail" ]] && exit 1
    printf "Status for the jail: sshd\n"
    exit 0 ;;
esac; exit 0'
make_mock_bin getent '
case "${1:-}" in
  passwd)
    case "${2:-}" in
      alice) echo "alice:x:1000:1000::${HOME_ALICE}:/bin/bash" ;;
      root)  echo "root:x:0:0::/root:/bin/bash" ;;
      "")
        printf "root:x:0:0::/root:/bin/bash\n"
        [[ -s "${EXTRA_UID0_FILE}" ]] && printf "%s:x:0:0::/root:/bin/bash\n" "$(cat "${EXTRA_UID0_FILE}")"
        printf "alice:x:1000:1000::${HOME_ALICE}:/bin/bash\n" ;;
      *) exit 2 ;;
    esac ;;
  group)
    [[ "${2:-}" == "sudo" ]] && { printf "sudo:x:27:%s\n" "$(cat "${SUDO_GROUP_MEMBERS}")"; exit 0; }
    exit 2 ;;
  *) exit 2 ;;
esac'
make_mock_bin id '
case "${1:-}" in
  -u) case "${2:-}" in root) echo 0;; alice) echo 1000;; *) exit 1;; esac ;;
  -g) echo 1000 ;;
  -nG) echo "${2:-alice} sudo" ;;
esac'
make_mock_bin sudo '
if [[ "${1:-}" == "-l" ]]; then
  printf "    (ALL : ALL) NOPASSWD: ALL\n"
fi
exit 0'
make_mock_bin needrestart 'exit 0'
make_mock_bin timedatectl '
[[ "${1:-}" == "show" ]] && { echo "Asia/Shanghai"; exit 0; }
printf "System clock synchronized: yes\nNTP service: active\n"'
make_mock_bin df 'printf "Filesystem 1024-blocks Used Available Capacity Mounted on\n/dev/sda1 41943040 8388608 33554432 20%% /\n"'
make_mock_bin swapon 'exit 0'
make_mock_bin free 'printf "               total used free shared buff/cache available\nMem: 3920 512 2200 16 1208 3100\nSwap: 0 0 0\n"'
make_mock_bin sysctl '
if [[ "${1:-}" == "-p" ]]; then
  echo "$*" >> "${SYSCTL_CALL_LOG}"
  [[ "$(cat "${SYSCTL_FAIL_MODE}")" == "fail" ]] && exit 1
  exit 0
fi
case "${2:-}" in
  net.ipv4.tcp_congestion_control) echo "cubic" ;;
  net.core.default_qdisc) echo "pfifo_fast" ;;
  vm.swappiness) echo "60" ;;
esac; exit 0'
make_mock_bin last 'printf "wtmp begins Mon Nov 1 00:00:00 2026\n"'
make_mock_bin lastb 'printf "btmp begins Mon Nov 1 00:00:00 2026\n"'
make_mock_bin journalctl 'exit 0'
make_mock_bin chown 'exit 0'
make_mock_bin install '
mode="" args=()
while (( $# > 0 )); do
  case "$1" in -m) mode="$2"; shift 2 ;; -o|-g) shift 2 ;; *) args+=("$1"); shift ;; esac
done
cp "${args[0]}" "${args[1]}"; [[ -n "${mode}" ]] && chmod "${mode}" "${args[1]}"; exit 0'

# 安装外网 spy（仅 GitHub 测试段临时覆盖 curl）
install_net_spy

# ============ 1. 终检报告三档分层 (US 10) ============
# 1a. Swap 未启 + BBR 未启 + 无额外 UID 0 + 无公网非 SSH 端口 -> V_RED=0, V_YEL=0, V_INFO>0
# shellcheck disable=SC2034
SSH_CONNECTION="203.0.113.10 50000 198.51.100.20 23456"
run_cap run_verify
assert_eq "${CAP_RC}" "0" "未开 Swap/BBR 但基线达标时 run_verify 返回 0"
assert_eq "${V_RED}" "0" "未开 Swap/BBR 时 V_RED=0"
assert_eq "${V_YEL}" "0" "未开 Swap/BBR 时 V_YEL=0"
assert_true "未开 Swap/BBR 时 V_INFO>0 (${V_INFO})" test "${V_INFO}" -gt 0
assert_contains_all "${CAP_OUT}" "终检三档屏幕输出" \
  "安全基线检查（红灯阻塞项）" "运维告警与安全审计（黄灯告警项）" "可选优化与人工复核参考" \
  "Swap 未启用（如内存充裕可接受）" "BBR 未启用（当前 cubic，可选优化参考）" \
  "历史端口无法自动判定" "无红灯、无运维告警" "Host prod-vps-01" "HostName 198.51.100.20"
assert_rc 0 grep -q "红灯 0" "${REPORT}"
assert_rc 0 grep -q "运维告警 0" "${REPORT}"
assert_rc 0 grep -q "优化参考 ${V_INFO}" "${REPORT}"
assert_rc 0 grep -q "## 本地 SSH 客户端配置建议（~/.ssh/config）" "${REPORT}"
assert_rc 0 grep -q "HostName 198.51.100.20" "${REPORT}"

# 1b. 出现额外 UID 0 与 docker-proxy 公网端口 -> 触发黄灯告警（仍无红灯）
printf 'backdoor\n' > "${EXTRA_UID0_FILE}"
printf 'docker\n' > "${SS_SCENARIO_FILE}"
run_cap run_verify
assert_eq "${CAP_RC}" "0" "仅运维告警无红灯时 run_verify 返回 0"
assert_eq "${V_RED}" "0" "额外 UID 0 与 docker 映射不产生红灯"
assert_true "额外 UID 0 与 docker 映射应触发 V_YEL>=2 (${V_YEL})" test "${V_YEL}" -ge 2
assert_contains_all "${CAP_OUT}" "终检告警输出" "backdoor" "Docker 映射公网监听端口" "docker-proxy" "可能绕过 UFW"
: > "${EXTRA_UID0_FILE}"
printf 'clean\n' > "${SS_SCENARIO_FILE}"

# 终检零外网断言
assert_no_net_calls "终检与纯本地审计不应触发任何外网命令"

# ============ 2. ~/.ssh/config 片段生成与 ssh_harden 收口输出 (US 11) ============
# 2a. 公网 IP 直填
SSH_CONNECTION="203.0.113.10 50000 198.51.100.88 23456"
printf 'web@01 (prod)!\n' > "${HOSTNAME_VAL}"
snip_pub="$(ssh_client_config_snippet 23456 alice)"
assert_contains_all "${snip_pub}" "公网 SSH config 片段" \
  "Host web01prod" "HostName 198.51.100.88" "Port 23456" "User alice" \
  "ServerAliveInterval 60" "ServerAliveCountMax 3" "IdentitiesOnly yes"
assert_not_contains "${snip_pub}" "# 提示：" "公网 IP 不应附带 NAT 占位提示"

# 2b. NAT 私网 IP -> 占位符 + 注释提示；异常主机名 -> my-vps；空用户名 -> <admin_user>
SSH_CONNECTION="203.0.113.10 50000 10.0.0.12 23456"
printf '不可用\n' > "${HOSTNAME_VAL}"
snip_nat="$(ssh_client_config_snippet 23456 "")"
assert_contains_all "${snip_nat}" "NAT SSH config 片段" \
  "# 提示：" "10.0.0.12" "Host my-vps" "HostName <host>" "Port 23456" "User <admin_user>"

# 2c. ssh_harden 成功收口处输出配置片段
printf 'prod-vps-01\n' > "${HOSTNAME_VAL}"
# shellcheck disable=SC2034
SSH_CONNECTION="203.0.113.10 50000 198.51.100.88 23456"
rm -f -- "${HARD}"
run_cap act ssh_harden 23456 <<< $'y\ny\n'
assert_eq "${CAP_RC}" "0" "ssh_harden 收口返回 0"
# shellcheck disable=SC2088
assert_contains_all "${CAP_OUT}" "ssh_harden 配置片段" \
  "~/.ssh/config" "Host prod-vps-01" "HostName 198.51.100.88" "Port 23456" "User alice"

# ============ 3. 公钥 GitHub 拉取、指纹核对与 FIDO2 (US 12) ============
# 3a. v_pubkey 与 user_ak_count 支持 FIDO2 硬件密钥
FIDO_KEY="sk-ssh-ed25519@openssh.com AAAAGnNrLXNzaC1lZDI1NTE5QG9wZW5zc2guY29tAAAAITest alice-yubikey"
ED_KEY="ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAITestKey alice@laptop"
assert_rc 0 v_pubkey "${FIDO_KEY}"
assert_rc 0 v_pubkey "sk-ecdsa-sha2-nistp256@openssh.com AAAAInNrLWVjZHNh test@key"
assert_rc 1 v_pubkey "not-a-key AAAA"
printf '%s\n%s\n' "${FIDO_KEY}" "${ED_KEY}" > "${HOME_ALICE}/.ssh/authorized_keys"
assert_eq "$(user_ak_count alice)" "2" "user_ak_count 应计入 sk-ssh-ed25519 公钥"

# 3b. v_github_user 正反用例
for ok_u in "a" "octocat" "user-123" "a1234567890123456789012345678901234567b"; do
  assert_rc 0 v_github_user "${ok_u}"
done
for bad_u in "" "-abc" "abc-" "a--b" "a_b" "a.b" "a123456789012345678901234567890123456789"; do
  assert_rc 1 v_github_user "${bad_u}"
done

# 3c. GitHub 拉取隔离 mock（仅替换 curl / ssh-keygen，不触真实网络）
GH_CURL_MODE="${TEST_TMP}/gh_curl_mode"
GH_CURL_LOG="${TEST_TMP}/gh_curl.log"
export GH_CURL_MODE GH_CURL_LOG
# shellcheck disable=SC2034
GITHUB_KEYS_BASE_URL="https://example.invalid"

make_mock_bin curl '
echo "$*" >> "${GH_CURL_LOG}"
mode="$(cat "${GH_CURL_MODE}")"
case "${mode}" in
  ok)
    printf "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAITestKey alice@laptop\r\n"
    printf "sk-ssh-ed25519@openssh.com AAAAGnNrLXNzaC1lZDI1NTE5QG9wZW5zc2guY29tAAAAINew alice-fido2\r\n"
    printf "garbage line\n"
    exit 0 ;;
  empty) exit 0 ;;
  bad_keys) printf "not valid key\nalso invalid\n"; exit 0 ;;
  fail) exit 22 ;;
esac'
make_mock_bin ssh-keygen '
if [[ "${1:-}" == "-lf" ]]; then
  echo "256 SHA256:FakeFingerprintEd25519 alice@laptop (ED25519)"
  echo "256 SHA256:FakeFingerprintSK alice-fido2 (ED25519-SK)"
  exit 0
fi
exit 1'

# 先只留一把旧密钥测试去重
printf '%s\n' "${ED_KEY}" > "${HOME_ALICE}/.ssh/authorized_keys"
rm -rf -- "${BK_ROOT}"
find "${GH_TMPDIR}" -mindepth 1 -delete

# 拉取成功 + 指纹展示 + 去重 + 备份 + 临时文件零残留
printf 'ok\n' > "${GH_CURL_MODE}"
: > "${GH_CURL_LOG}"
run_cap env TMPDIR="${GH_TMPDIR}" bash -c '
  source "$1"
  ADMIN_USER="alice"; BK_ROOT="$2"; GITHUB_KEYS_BASE_URL="https://example.invalid"
  PATH="$3"
  act user_do_key_add
' _ "${TEST_TMP}/00-tui.sh.lib.sh" "${BK_ROOT}" "${PATH}" <<< $'2\noctocat\ny\n'
assert_eq "${CAP_RC}" "0" "GitHub 拉取公钥确认追加返回 0"
assert_contains_all "${CAP_OUT}" "GitHub 指纹与去重" \
  "FakeFingerprintEd25519" "FakeFingerprintSK" "跳过非法公钥行" "新增 1 把" "跳过重复 1 把"
assert_rc 0 grep -qF "https://example.invalid/octocat.keys" "${GH_CURL_LOG}"
assert_eq "$(grep -cF "${ED_KEY}" "${HOME_ALICE}/.ssh/authorized_keys")" "1" "重复公钥不应被再次追加"
assert_eq "$(grep -cF "alice-fido2" "${HOME_ALICE}/.ssh/authorized_keys")" "1" "新 FIDO2 公钥应已写入"
assert_backup_has "${BK_ROOT}" "authorized_keys" "${ED_KEY}" "追加前应备份原 authorized_keys"
assert_eq "$(find "${GH_TMPDIR}" -mindepth 1 | wc -l | tr -d '[:space:]')" "0" "成功后临时校验文件零残留"

# 用户取消不写入且零残留
printf '%s\n' "${ED_KEY}" > "${HOME_ALICE}/.ssh/authorized_keys"
run_cap env TMPDIR="${GH_TMPDIR}" bash -c '
  source "$1"
  ADMIN_USER="alice"; BK_ROOT="$2"; GITHUB_KEYS_BASE_URL="https://example.invalid"
  PATH="$3"
  act user_do_key_add
' _ "${TEST_TMP}/00-tui.sh.lib.sh" "${BK_ROOT}" "${PATH}" <<< $'2\noctocat\nn\n'
assert_eq "${CAP_RC}" "0" "GitHub 拉取后取消返回 0"
assert_eq "$(user_ak_count alice)" "1" "取消后不应修改 authorized_keys"
assert_eq "$(find "${GH_TMPDIR}" -mindepth 1 | wc -l | tr -d '[:space:]')" "0" "取消后临时文件零残留"

# 非法用户名拦截后回车取消（不调 curl）
: > "${GH_CURL_LOG}"
run_cap act user_do_key_add <<< $'2\nbad--user\n\n'
assert_eq "${CAP_RC}" "0" "非法用户名后空回车取消返回 0"
assert_contains "${CAP_OUT}" "GitHub 用户名不合法" "非法 GitHub 用户名应被拦截"
assert_true "非法用户名拦截后不应调用 curl" test ! -s "${GH_CURL_LOG}"

# 网络失败 / 空响应 / 零合法公钥 返回 1 且零残留
for bad_mode in fail empty bad_keys; do
  printf '%s\n' "${bad_mode}" > "${GH_CURL_MODE}"
  run_cap env TMPDIR="${GH_TMPDIR}" bash -c '
    source "$1"
    ADMIN_USER="alice"; BK_ROOT="$2"; GITHUB_KEYS_BASE_URL="https://example.invalid"
    PATH="$3"
    act user_do_key_add
  ' _ "${TEST_TMP}/00-tui.sh.lib.sh" "${BK_ROOT}" "${PATH}" <<< $'2\noctocat\n'
  assert_eq "${CAP_RC}" "1" "GitHub 拉取模式 ${bad_mode} 应返回 1"
  assert_eq "$(find "${GH_TMPDIR}" -mindepth 1 | wc -l | tr -d '[:space:]')" "0" "模式 ${bad_mode} 临时文件零残留"
done

# 缺 ssh-keygen 降级展示警告并仍可确认追加
printf 'ok\n' > "${GH_CURL_MODE}"
printf '%s\n' "${ED_KEY}" > "${HOME_ALICE}/.ssh/authorized_keys"
rm -f -- "${MOCK_BIN}/ssh-keygen"
NO_KEYGEN_BIN="${TEST_TMP}/no_keygen_bin"
make_narrow_bin "${NO_KEYGEN_BIN}" bash awk sed grep tr cat mkdir mv rm chmod cp cut id getent mktemp curl chown install date find sort tail head wc basename dirname
run_cap env TMPDIR="${GH_TMPDIR}" PATH="${MOCK_BIN}:${NO_KEYGEN_BIN}" bash -c '
  source "$1"
  ADMIN_USER="alice"; BK_ROOT="$2"; GITHUB_KEYS_BASE_URL="https://example.invalid"
  act user_do_key_add
' _ "${TEST_TMP}/00-tui.sh.lib.sh" "${BK_ROOT}" <<< $'2\noctocat\nn\n'
assert_contains_all "${CAP_OUT}" "缺 ssh-keygen 降级" "无法校验 SHA256 指纹" "ssh-ed25519" "sk-ssh-ed25519@openssh.com"
assert_eq "$(find "${GH_TMPDIR}" -mindepth 1 | wc -l | tr -d '[:space:]')" "0" "降级模式临时文件零残留"

# 恢复网络监视桩
install_net_spy

# ============ 4. 公网端口、特权账号与自动更新审计 (US 13 & US 14) ============
printf 'docker\n' > "${SS_SCENARIO_FILE}"
pub_out="$(diag_public_ports 23456)"
assert_not_contains "${pub_out}" "127.0.0.1:5432" "diag_public_ports 排除 IPv4 回环"
assert_not_contains "${pub_out}" "[::1]:6379" "diag_public_ports 排除 IPv6 回环"
assert_not_contains "${pub_out}" "127.0.0.53%lo:53" "diag_public_ports 排除 %lo 回环"
assert_not_contains "${pub_out}" "0.0.0.0:23456" "diag_public_ports 排除 SSH TCP 端口"
assert_contains_all "${pub_out}" "diag_public_ports Docker 标注" \
  "0.0.0.0:8080" "docker-proxy" "[!] Docker 映射端口可能绕过 UFW" "udp 0.0.0.0:5353"

printf 'clean\n' > "${SS_SCENARIO_FILE}"
assert_eq "$(diag_public_ports 23456)" "无" "仅回环和 SSH 时 diag_public_ports 输出无"

printf 'alice ALL=(ALL) NOPASSWD: ALL\n' > "${SUDOERS_D_DIR}/alice"
priv_out="$(diag_privileged_accounts)"
assert_contains_all "${priv_out}" "diag_privileged_accounts" \
  "UID 0 账号：root" "sudo 组成员：alice" "NOPASSWD 有效账号：alice"

ua_out="$(diag_ua_recent_status)"
assert_contains_all "${ua_out}" "diag_ua_recent_status" \
  "apt-daily-upgrade.timer" "Result=success" "upgrade-stamp:" "All upgrades installed"

# 集成到 run_service_audit（零外网）
printf 'public\n' > "${SS_SCENARIO_FILE}"
run_cap act run_service_audit
assert_eq "${CAP_RC}" "0" "run_service_audit 返回 0"
assert_contains_all "${CAP_OUT}" "run_service_audit 审计集成" \
  "公网非 SSH 监听端口审计" "0.0.0.0:443" "特权账号与 sudo 审计" "UID 0 账号：root" "自动安全更新近期状态"
assert_no_net_calls "run_service_audit 及审计探针不应触发网络请求"

# ============ 5. 备份中心白名单受控恢复闭环 (US 15) ============
rm -rf -- "${BK_ROOT}"
BK_SNAP="${BK_ROOT}/20261218-100000"
mkdir -p "${BK_SNAP}"

printf '[sshd]\nport = 23456\nmaxretry = 5\n' > "${BK_SNAP}/jail.local"
printf '[Journal]\nSystemMaxUse=200M\n' > "${BK_SNAP}/99-limit.conf"
printf 'vm.swappiness=20\n' > "${BK_SNAP}/99-swappiness.conf"
printf 'precedence ::ffff:0:0/96 100\n' > "${BK_SNAP}/gai.conf"
printf 'Port 23456\n' > "${BK_SNAP}/01-hardening.conf"
printf '%s\n' "${ED_KEY}" > "${BK_SNAP}/authorized_keys"

assert_rc 0 bk_is_restorable "${BK_SNAP}/jail.local"
assert_rc 0 bk_is_restorable "${BK_SNAP}/99-limit.conf"
assert_rc 0 bk_is_restorable "${BK_SNAP}/99-swappiness.conf"
assert_rc 0 bk_is_restorable "${BK_SNAP}/gai.conf"
assert_rc 0 bk_is_restorable "${BK_SNAP}/01-hardening.conf"
assert_rc 1 bk_is_restorable "${BK_SNAP}/authorized_keys"

# 5a. 菜单展示：白名单显示 [3] 受控恢复；非白名单仅 2 项
# LC_ALL=C sort 顺序: 1=01-hardening.conf 2=99-limit.conf 3=99-swappiness.conf 4=authorized_keys 5=gai.conf 6=jail.local
run_cap act run_backup_browser <<< $'1\n6\n0\n0\n0\n'
assert_contains "${CAP_OUT}" "备份浏览与受控恢复中心" "标题已升级"
assert_contains "${CAP_OUT}" "[3] 受控恢复此配置" "白名单 jail.local 显示项 3"

run_cap act run_backup_browser <<< $'1\n1\n0\n0\n0\n'
assert_contains "${CAP_OUT}" "[3] 受控恢复此配置" "01-hardening.conf 已纳入白名单显示项 3"

run_cap act run_backup_browser <<< $'1\n4\n0\n0\n0\n'
assert_not_contains "${CAP_OUT}" "受控恢复此配置" "authorized_keys 维持只读不显示项 3"

# 5b. jail.local 成功 + 校验失败自动回滚（原存在 & 原不存在）
printf '[sshd]\nport = 22222\n' > "${JAIL}"
printf 'ok\n' > "${F2B_FAIL_MODE}"
assert_rc 0 act bk_restore_file "${BK_SNAP}/jail.local" <<< $'y\n'
assert_contains "$(cat "${JAIL}")" "maxretry = 5" "jail.local 受控恢复成功"

printf '[sshd]\nport = 22222\n' > "${JAIL}"
printf 'status_fail\n' > "${F2B_FAIL_MODE}"
assert_rc 1 act bk_restore_file "${BK_SNAP}/jail.local" <<< $'y\n'
assert_contains "$(cat "${JAIL}")" "port = 22222" "jail.local 复查失败自动回滚原文件"

rm -f -- "${JAIL}"
printf 'syntax_fail\n' > "${F2B_FAIL_MODE}"
assert_rc 1 act bk_restore_file "${BK_SNAP}/jail.local" <<< $'y\n'
assert_true "jail.local 原不存在且校验失败后应删除" test ! -e "${JAIL}"
printf 'ok\n' > "${F2B_FAIL_MODE}"

# 5c. 99-limit.conf 成功 + 复查失败回滚（原存在 & 原不存在）
printf '[Journal]\nSystemMaxUse=100M\n' > "${JOURNALD_LIMIT_CONF}"
printf 'ok\n' > "${JRN_RESTART_MODE}"
assert_rc 0 act bk_restore_file "${BK_SNAP}/99-limit.conf" <<< $'y\n'
assert_contains "$(cat "${JOURNALD_LIMIT_CONF}")" "SystemMaxUse=200M" "99-limit.conf 受控恢复成功"

printf '[Journal]\nSystemMaxUse=100M\n' > "${JOURNALD_LIMIT_CONF}"
printf 'corrupt\n' > "${JRN_RESTART_MODE}"
assert_rc 1 act bk_restore_file "${BK_SNAP}/99-limit.conf" <<< $'y\n'
assert_contains "$(cat "${JOURNALD_LIMIT_CONF}")" "SystemMaxUse=100M" "99-limit.conf 复查不一致自动回滚原文件"

rm -f -- "${JOURNALD_LIMIT_CONF}"
printf 'fail\n' > "${JRN_RESTART_MODE}"
assert_rc 1 act bk_restore_file "${BK_SNAP}/99-limit.conf" <<< $'y\n'
assert_true "99-limit.conf 原不存在且重启失败后应删除" test ! -e "${JOURNALD_LIMIT_CONF}"
printf 'ok\n' > "${JRN_RESTART_MODE}"

# 5d. 99-swappiness.conf 成功 + sysctl 失败回滚（原存在 & 原不存在）
printf 'vm.swappiness=10\n' > "${SWAP_SYSCTL_CONF}"
printf 'ok\n' > "${SYSCTL_FAIL_MODE}"
assert_rc 0 act bk_restore_file "${BK_SNAP}/99-swappiness.conf" <<< $'y\n'
assert_eq "$(cat "${SWAP_SYSCTL_CONF}")" "vm.swappiness=20" "99-swappiness.conf 受控恢复成功"

printf 'vm.swappiness=10\n' > "${SWAP_SYSCTL_CONF}"
printf 'fail\n' > "${SYSCTL_FAIL_MODE}"
assert_rc 1 act bk_restore_file "${BK_SNAP}/99-swappiness.conf" <<< $'y\n'
assert_eq "$(cat "${SWAP_SYSCTL_CONF}")" "vm.swappiness=10" "99-swappiness.conf sysctl 失败自动回滚原文件"

rm -f -- "${SWAP_SYSCTL_CONF}"
assert_rc 1 act bk_restore_file "${BK_SNAP}/99-swappiness.conf" <<< $'y\n'
assert_true "99-swappiness.conf 原不存在且 sysctl 失败后应删除" test ! -e "${SWAP_SYSCTL_CONF}"
printf 'ok\n' > "${SYSCTL_FAIL_MODE}"

# 5e. gai.conf 成功 + 非法指令静态校验拦截
printf '# default\n' > "${GAI_CONF}"
assert_rc 0 act bk_restore_file "${BK_SNAP}/gai.conf" <<< $'y\n'
assert_eq "$(cat "${GAI_CONF}")" "precedence ::ffff:0:0/96 100" "gai.conf 受控恢复成功"

printf 'bad_directive 123\n' > "${BK_SNAP}/gai.conf"
assert_rc 1 act bk_restore_file "${BK_SNAP}/gai.conf" <<< $'y\n'
assert_eq "$(cat "${GAI_CONF}")" "precedence ::ffff:0:0/96 100" "gai.conf 非法指令被静态校验拦截，不改动线上"

# ============ 6. ARM64 (aarch64) sys_cpu_model 兼容补强 (US 16) ============
cat > "${PROC_CPUINFO}" <<'EOF'
processor	: 0
BogoMIPS	: 50.00
Features	: fp asimd evtstrm aes pmull sha1 sha2 crc32
CPU implementer	: 0x41
CPU architecture: 8
CPU variant	: 0x3
CPU part	: 0xd0c
EOF
make_mock_bin lscpu '
cat <<EOF
Architecture:        aarch64
Model name:          Neoverse-N1
CPU(s):              4
EOF'
assert_eq "$(sys_cpu_model)" "Neoverse-N1" "ARM64 无 model name 时回退 lscpu 识别 Neoverse-N1"

make_mock_bin lscpu 'printf "Architecture: aarch64\nModel name: -\n"'
assert_eq "$(sys_cpu_model)" "ARM (part 0xd0c)" "lscpu Model name 为 - 时回退 CPU part 摘要"

finish_test_file "test_verify_report_and_ssh_config"
