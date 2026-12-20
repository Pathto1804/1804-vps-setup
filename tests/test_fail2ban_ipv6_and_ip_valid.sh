#!/usr/bin/env bash
set -uo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=tests/lib/mock_env.sh
source "${REPO_ROOT}/tests/lib/mock_env.sh"

setup_test_env
load_script_functions "${REPO_ROOT}/00-tui.sh"

# ============ 1. IPv4 / IPv6 / CIDR 校验器正反用例 ============
assert_rc 0 v_ip "192.0.2.1"
assert_rc 0 v_ip "0.0.0.0"
assert_rc 0 v_ip "::1"
assert_rc 0 v_ip "::"
assert_rc 0 v_ip "2001:db8::1"
assert_rc 0 v_ip "2001:0db8:85a3:0000:0000:8a2e:0370:7334"
assert_rc 0 v_ip "fe80::"
assert_rc 0 v_ip "::ffff:192.0.2.1"

assert_rc 1 v_ip ""
assert_rc 1 v_ip "256.1.1.1"
assert_rc 1 v_ip "01.2.3.4"
assert_rc 1 v_ip "2001::1::2"
assert_rc 1 v_ip ":::1"
assert_rc 1 v_ip ":1:2"
assert_rc 1 v_ip "1:2:"
assert_rc 1 v_ip "2001:12345::1"
assert_rc 1 v_ip "2001:db8::g"
assert_rc 1 v_ip "1:2:3:4:5:6:7"
assert_rc 1 v_ip "1:2:3:4:5:6:7:8::"
assert_rc 1 v_ip "1:2:3::4:5:6:7:8"
assert_rc 1 v_ip "::ffff:999.0.2.1"

assert_rc 0 v_ip_or_cidr "10.0.0.0/8"
assert_rc 0 v_ip_or_cidr "192.168.1.1/32"
assert_rc 0 v_ip_or_cidr "0.0.0.0/0"
assert_rc 0 v_ip_or_cidr "2001:db8::/32"
assert_rc 0 v_ip_or_cidr "::1/128"
assert_rc 1 v_ip_or_cidr ""
assert_rc 1 v_ip_or_cidr "10.0.0.0/33"
assert_rc 1 v_ip_or_cidr "2001:db8::/129"
assert_rc 1 v_ip_or_cidr "10.0.0.0/abc"
assert_rc 1 v_ip_or_cidr "10.0.0.0/8/1"
assert_rc 1 v_ip_or_cidr "bad/24"

# ============ 2. fail2ban 打桩环境 ============
BK_ROOT="${TEST_TMP}/vps-init-backups"
JAIL="${TEST_TMP}/etc/fail2ban/jail.local"
mkdir -p "$(dirname "${JAIL}")"

SSHD_FAIL=0
export SSHD_FAIL
F2B_LOG="${TEST_TMP}/f2b_calls.log"
SYSCTL_LOG="${TEST_TMP}/sysctl_calls.log"
: > "${F2B_LOG}"
: > "${SYSCTL_LOG}"
export F2B_LOG SYSCTL_LOG

make_mock_bin sshd '
if [[ "${1:-}" == "-T" ]]; then
  if [[ "${SSHD_FAIL}" == "1" ]]; then
    exit 1
  fi
  echo "port 23456"
  exit 0
fi
exit 0
'

make_mock_bin systemctl '
echo "$*" >> "${SYSCTL_LOG}"
case "${1:-}" in
  is-active) echo "active"; exit 0 ;;
  enable|restart) exit 0 ;;
esac
exit 0
'

make_mock_bin fail2ban-client '
echo "$*" >> "${F2B_LOG}"
if [[ "${1:-}" == "status" && "${2:-}" == "sshd" ]]; then
  echo "Status for the jail: sshd"
  echo "Currently banned: 0"
  exit 0
fi
if [[ "${1:-}" == "set" && "${2:-}" == "sshd" ]]; then
  exit 0
fi
exit 0
'

# 预置未含 ignoreip 的 jail.local（自定义参数 43200 / 300 / 5）
cat > "${JAIL}" <<'EOF'
[sshd]
enabled = true
port = 23456
backend = systemd
bantime = 43200
findtime = 300
maxretry = 5
EOF

# 2a. 添加 IPv4 白名单：默认保留回环 127.0.0.1/8 ::1，写入独立 drop-in 且绝不覆盖老机器 jail.local
rm -rf -- "${BK_ROOT}"
assert_rc 0 act f2b_do_ignoreip <<< $'1\n203.0.113.10\ny\n'
assert_eq "$(jail_val ignoreip)" "127.0.0.1/8 ::1 203.0.113.10" "首次添加白名单自动保留回环并追加 IPv4"
assert_eq "$(jail_val bantime)" "43200" "更新 ignoreip 时保留原 bantime"
assert_eq "$(jail_val findtime)" "300" "更新 ignoreip 时保留原 findtime"
assert_eq "$(jail_val maxretry)" "5" "更新 ignoreip 时保留原 maxretry"
assert_true "写入 drop-in 后不应篡改老机器 jail.local" grep -qxF "bantime = 43200" "${JAIL}"
assert_rc 1 grep -qF "ignoreip" "${JAIL}"
assert_true "应生成独立 drop-in 99-1804-sshd.local" test -f "$(f2b_dropin_path)"

# 2b. 添加 IPv6 CIDR 白名单（更新前应先备份已有 99-1804-sshd.local）
assert_rc 0 act f2b_do_ignoreip <<< $'1\n2001:db8::/32\ny\n'
assert_eq "$(jail_val ignoreip)" "127.0.0.1/8 ::1 203.0.113.10 2001:db8::/32" "追加 IPv6 CIDR 后顺序与内容正确"
assert_backup_has "${BK_ROOT}" 99-1804-sshd.local "ignoreip = 127.0.0.1/8 ::1 203.0.113.10" "更新 drop-in 前应先备份原 99-1804-sshd.local"

# 2c. 重复条目幂等跳过
: > "${SYSCTL_LOG}"
dup_out="$(printf '1\n203.0.113.10\n' | act f2b_do_ignoreip 2>&1)"
assert_eq "$?" "0" "重复白名单条目返回 0"
assert_contains "${dup_out}" "已在白名单中" "重复条目提示已存在"
assert_rc 1 grep -qF "restart fail2ban" "${SYSCTL_LOG}"

# 2d. 修改 bantime/findtime/maxretry 时已有 ignoreip 不被覆盖丢失（f2b_do_params + f2b_apply）
assert_rc 0 act f2b_do_params <<< $'86400\n600\n4\nn\ny\n'
assert_eq "$(jail_val maxretry)" "4" "f2b_do_params 更新 maxretry 成功"
assert_eq "$(jail_val ignoreip)" "127.0.0.1/8 ::1 203.0.113.10 2001:db8::/32" "f2b_do_params 修改参数时不覆盖丢失 ignoreip"

assert_rc 0 act f2b_apply <<< $'7200\n600\n3\nn\n'
assert_eq "$(jail_val bantime)" "7200" "f2b_apply 更新 bantime 成功"
assert_eq "$(jail_val ignoreip)" "127.0.0.1/8 ::1 203.0.113.10 2001:db8::/32" "f2b_apply 重新应用时不覆盖丢失 ignoreip"

# 2e. 移除回环条目 ::1 时触发警告，答 n 取消保留
rm_loop_out="$(printf '2\n2\nn\n' | act f2b_do_ignoreip 2>&1)"
assert_eq "$?" "0" "取消移除回环条目返回 0"
assert_contains "${rm_loop_out}" "回环地址" "移除 ::1 前给出回环警告"
assert_eq "$(jail_val ignoreip)" "127.0.0.1/8 ::1 203.0.113.10 2001:db8::/32" "答 n 后白名单完整保留"

# 2f. 移除第 3 条 203.0.113.10
assert_rc 0 act f2b_do_ignoreip <<< $'2\n3\ny\n'
assert_eq "$(jail_val ignoreip)" "127.0.0.1/8 ::1 2001:db8::/32" "移除第 3 条后其余白名单保留"

# 2g. fail closed：sshd 端口不可读时拒绝修改 jail.local
SSHD_FAIL=1
run_cap act f2b_do_ignoreip <<< $'1\n198.51.100.5\ny\n'
assert_eq "${CAP_RC}" "1" "sshd -T 失败时 f2b_do_ignoreip 严格 fail closed 返回 1"
assert_contains "${CAP_OUT}" "拒绝写入" "fail closed 输出拒绝写入提示"
assert_eq "$(jail_val ignoreip)" "127.0.0.1/8 ::1 2001:db8::/32" "fail closed 时 jail.local 未被篡改"
SSHD_FAIL=0

# ============ 3. 手动封禁 / 解封支持 IPv6 + 非法输入拒绝 ============
: > "${F2B_LOG}"
# 非法输入先被校验拒绝，随后输入合法 IPv6 完成封禁
ban_out="$(printf '1\nnot-an-ip\n2001:db8::99\ny\n' | act f2b_do_ban 2>&1)"
assert_eq "$?" "0" "f2b_do_ban 封禁 IPv6 返回 0"
assert_contains "${ban_out}" "IP 格式不合法" "非法 IP 先被校验提示"
assert_rc 0 grep -qxF "set sshd banip 2001:db8::99" "${F2B_LOG}"
assert_rc 1 grep -qF "not-an-ip" "${F2B_LOG}"

: > "${F2B_LOG}"
assert_rc 0 act f2b_do_ban <<< $'2\n2001:db8::99\n'
assert_rc 0 grep -qxF "set sshd unbanip 2001:db8::99" "${F2B_LOG}"

# ============ 4. f2b_menu 状态头展示 ignoreip 白名单 ============
menu_out="$(COLUMNS=80 act f2b_menu <<< $'0\n' 2>&1)"
assert_contains_all "${menu_out}" "f2b_menu" "白名单" "2001:db8::/32" "管理白名单"

finish_test_file "test_fail2ban_ipv6_and_ip_valid"
