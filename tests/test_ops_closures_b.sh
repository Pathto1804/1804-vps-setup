#!/usr/bin/env bash
set -uo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=tests/lib/mock_env.sh
source "${REPO_ROOT}/tests/lib/mock_env.sh"

setup_test_env
load_script_functions "${REPO_ROOT}/00-tui.sh"

contains_str() {
  local haystack="$1" needle="$2" msg="$3"
  if [[ "${haystack}" == *"${needle}"* ]]; then
    TEST_PASS=$((TEST_PASS + 1))
  else
    TEST_FAIL=$((TEST_FAIL + 1))
    printf 'FAIL: %s (缺少 [%s])\n' "${msg}" "${needle}" >&2
  fi
}

not_contains_str() {
  local haystack="$1" needle="$2" msg="$3"
  if [[ "${haystack}" != *"${needle}"* ]]; then
    TEST_PASS=$((TEST_PASS + 1))
  else
    TEST_FAIL=$((TEST_FAIL + 1))
    printf 'FAIL: %s (不应包含 [%s])\n' "${msg}" "${needle}" >&2
  fi
}

BK_ROOT="${TEST_TMP}/vps-init-backups"
HOSTS_FILE="${TEST_TMP}/etc/hosts"
HOSTNAME_FILE="${TEST_TMP}/etc/hostname"
JOURNALD_LIMIT_CONF="${TEST_TMP}/etc/systemd/journald.conf.d/99-limit.conf"
mkdir -p "$(dirname "${HOSTS_FILE}")"

# ============ 1. 主机名校验与修改 + hosts 原子同步 ============
assert_rc 0 v_hostname "vps-01"
assert_rc 0 v_hostname "a"
assert_rc 0 v_hostname "web1.example.com"
assert_rc 1 v_hostname ""
assert_rc 1 v_hostname "-bad"
assert_rc 1 v_hostname "bad-"
assert_rc 1 v_hostname "a.-b"
assert_rc 1 v_hostname "bad..host"
assert_rc 1 v_hostname "bad_host"
assert_rc 1 v_hostname "bad host"
# 64 个字符单标签超过 RFC 1123 单标签 63 上限
assert_rc 1 v_hostname "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
# 65 个字符 FQDN 超过 Linux 64 字节上限
assert_rc 1 v_hostname "aaaaaaaaaaaaaaa.aaaaaaaaaaaaaaa.aaaaaaaaaaaaaaa.aaaaaaaaaaaaaaa.a"

CUR_HOST_STATE="${TEST_TMP}/cur_hostname"
printf 'old-vps\n' > "${CUR_HOST_STATE}"
export CUR_HOST_STATE
HOSTCTL_LOG="${TEST_TMP}/hostnamectl.log"
: > "${HOSTCTL_LOG}"
export HOSTCTL_LOG

systemd_present() { return 0; }
make_mock_bin hostname 'cat "${CUR_HOST_STATE}"'
make_mock_bin hostnamectl '
echo "$*" >> "${HOSTCTL_LOG}"
if [[ "${1:-}" == "set-hostname" && -n "${2:-}" ]]; then
  printf "%s\n" "$2" > "${CUR_HOST_STATE}"
  exit 0
fi
exit 1
'

cat > "${HOSTS_FILE}" <<'EOF'
127.0.0.1 localhost
127.0.1.1 old-vps
# 保留注释 127.0.1.1 不应被替换
10.0.0.8 db.internal
::1 localhost ip6-localhost ip6-loopback
EOF

# 1a. 取消修改不写文件
assert_rc 0 act hostname_do_set <<< $'node1.example.com\nn\n'
assert_eq "$(cat "${CUR_HOST_STATE}")" "old-vps" "确认 n 时不改主机名"
assert_rc 0 grep -qxF "127.0.1.1 old-vps" "${HOSTS_FILE}"

# 1b. 确认修改为 FQDN：写入主机名、备份 hosts、更新 127.0.1.1 并保留其余行
rm -rf -- "${BK_ROOT}"
rc=0
h_out="$(printf 'node1.example.com\ny\n' | act hostname_do_set 2>&1)" || rc=$?
assert_eq "${rc}" "0" "修改主机名为 node1.example.com 返回 0"
assert_eq "$(cat "${CUR_HOST_STATE}")" "node1.example.com" "hostnamectl 更新主机名成功"
assert_rc 0 grep -qxF "set-hostname node1.example.com" "${HOSTCTL_LOG}"
assert_rc 0 grep -qxF "127.0.1.1 node1.example.com node1" "${HOSTS_FILE}"
assert_rc 0 grep -qxF "127.0.0.1 localhost" "${HOSTS_FILE}"
assert_rc 0 grep -qxF "# 保留注释 127.0.1.1 不应被替换" "${HOSTS_FILE}"
assert_rc 0 grep -qxF "10.0.0.8 db.internal" "${HOSTS_FILE}"
assert_rc 0 grep -qxF "::1 localhost ip6-localhost ip6-loopback" "${HOSTS_FILE}"
assert_rc 1 grep -qxF "127.0.1.1 old-vps" "${HOSTS_FILE}"
contains_str "${h_out}" "复查通过" "修改主机名后完成复查"
hosts_bak="$(find "${BK_ROOT}" -type f -name 'hosts' | head -n 1 || true)"
if [[ -n "${hosts_bak}" ]] && grep -qxF "127.0.1.1 old-vps" "${hosts_bak}"; then
  TEST_PASS=$((TEST_PASS + 1))
else
  TEST_FAIL=$((TEST_FAIL + 1))
  printf 'FAIL: 修改 hosts 前应先备份原 hosts\n' >&2
fi

# 1c. hosts 无 127.0.1.1 时追加条目，且降级模式写入 HOSTNAME_FILE
systemd_present() { return 1; }
cat > "${HOSTS_FILE}" <<'EOF'
127.0.0.1 localhost
192.168.1.50 cache.local
EOF
printf 'node1.example.com\n' > "${HOSTNAME_FILE}"
assert_rc 0 act hostname_do_set <<< $'vps-edge\ny\n'
assert_eq "$(cat "${HOSTNAME_FILE}")" "vps-edge" "非 systemd 降级写入 HOSTNAME_FILE"
assert_rc 0 grep -qxF "127.0.1.1 vps-edge" "${HOSTS_FILE}"
assert_rc 0 grep -qxF "192.168.1.50 cache.local" "${HOSTS_FILE}"

# 1d. hosts_has_hostname 精确回环探测（忽略注释、非回环 IP 与前缀子串）
cat > "${HOSTS_FILE}" <<'EOF'
127.0.0.1 localhost
127.0.1.1 vm-846e.cs1local vm-846e # cloudstack host
# 127.0.1.1 commented-host
10.0.0.8 db.internal
::1 ip6-host
EOF
assert_rc 0 hosts_has_hostname "vm-846e.cs1local"
assert_rc 0 hosts_has_hostname "vm-846e"
assert_rc 0 hosts_has_hostname "ip6-host"
assert_rc 1 hosts_has_hostname "vm-846"
assert_rc 1 hosts_has_hostname "commented-host"
assert_rc 1 hosts_has_hostname "db.internal"
assert_rc 1 hosts_has_hostname "不可用"
assert_rc 1 hosts_has_hostname ""

# 1e. 输入同名主机名且缺少 hosts 映射时，可确认直接补齐 /etc/hosts
systemd_present() { return 0; }
printf 'vm-1234.cs1local\n' > "${CUR_HOST_STATE}"
cat > "${HOSTS_FILE}" <<'EOF'
127.0.0.1 localhost
127.0.1.1 debian
EOF
assert_rc 0 act hostname_do_set <<< $'vm-1234.cs1local\ny\n'
assert_rc 0 hosts_has_hostname "vm-1234.cs1local"
assert_rc 0 grep -qxF "127.0.1.1 vm-1234.cs1local vm-1234" "${HOSTS_FILE}"

# ============ 2. 手动 NTP 修复（菜单 3 项 3）与标准初始化第 3 步只读约束 ============
systemd_present() { return 0; }
NTP_STATE="${TEST_TMP}/ntp_state"
printf 'yes\n' > "${NTP_STATE}"
export NTP_STATE
SYSCTL_LOG="${TEST_TMP}/sysctl_calls.log"
TD_LOG="${TEST_TMP}/timedatectl.log"
APT_LOG="${TEST_TMP}/apt_calls.log"
export SYSCTL_LOG TD_LOG APT_LOG

make_mock_bin timedatectl '
echo "$*" >> "${TD_LOG}"
if [[ "${1:-}" == "set-ntp" && "${2:-}" == "true" ]]; then
  if [[ "${NTP_FAIL_CONTAINER:-0}" != "1" ]]; then
    printf "yes\n" > "${NTP_STATE}"
  fi
  exit 0
fi
if [[ "$(cat "${NTP_STATE}")" == "yes" ]]; then
  echo "NTP service: active"
else
  echo "NTP service: inactive"
fi
'

CHRONY_INSTALLED=1
export CHRONY_INSTALLED
make_mock_bin systemctl '
echo "$*" >> "${SYSCTL_LOG}"
case "${1:-}" in
  is-active)
    [[ "${2:-}" == "chrony" && "${CHRONY_INSTALLED}" == "1" ]] && exit 0
    exit 3
    ;;
  is-enabled|cat)
    [[ "${2:-}" == "chrony" && "${CHRONY_INSTALLED}" == "1" ]] && exit 0
    exit 1
    ;;
  enable|restart)
    exit 0
    ;;
esac
exit 0
'
make_mock_bin apt-get 'echo "$*" >> "${APT_LOG}"; exit 0'

# 2a. NTP 已 active 时跳过修复
: > "${SYSCTL_LOG}"
: > "${TD_LOG}"
ntp_ok_out="$(act ntp_do_repair 2>&1)"
assert_eq "$?" "0" "NTP 已 active 时返回 0"
contains_str "${ntp_ok_out}" "已满足" "NTP 已 active 时提示已满足"
assert_rc 1 grep -qF "set-ntp" "${TD_LOG}"

# 2b. NTP 未 active 且存在 chrony：启用 chrony 并复检，绝不装 timesyncd
printf 'no\n' > "${NTP_STATE}"
: > "${SYSCTL_LOG}"
: > "${APT_LOG}"
ntp_chr_out="$(printf 'y\n' | act ntp_do_repair 2>&1)"
assert_eq "$?" "0" "检测到 chrony 时 ntp_do_repair 修复返回 0"
assert_rc 0 grep -qxF "enable --now chrony" "${SYSCTL_LOG}"
assert_rc 1 grep -qF "systemd-timesyncd" "${SYSCTL_LOG}"
assert_rc 1 grep -qF "systemd-timesyncd" "${APT_LOG}"
contains_str "${ntp_chr_out}" "服务：chrony" "复检输出启用 chrony 成功"

# 2c. 无时间服务且用户拒绝安装 -> 不安装不报错
printf 'no\n' > "${NTP_STATE}"
CHRONY_INSTALLED=0
: > "${APT_LOG}"
ntp_decl_out="$(printf 'n\n' | act ntp_do_repair 2>&1)"
assert_eq "$?" "0" "拒绝安装 systemd-timesyncd 时返回 0"
assert_rc 1 grep -qF "systemd-timesyncd" "${APT_LOG}"
contains_str "${ntp_decl_out}" "已取消安装" "拒绝安装提示已取消"

# 2d. 容器/UDP 123 阻断场景：set-ntp 后仍未 active，输出诊断并返回 1（TUI 不崩溃）
CHRONY_INSTALLED=1
NTP_FAIL_CONTAINER=1
export NTP_FAIL_CONTAINER
printf 'no\n' > "${NTP_STATE}"
rc=0
ntp_fail_out="$(printf 'y\n' | act ntp_do_repair 2>&1)" || rc=$?
assert_eq "${rc}" "1" "启用后仍未 active 时 ntp_do_repair 返回 1"
contains_str "${ntp_fail_out}" "仍显示 NTP 未 active" "输出未 active 警告"
contains_str "${ntp_fail_out}" "容器环境" "输出容器/防火墙诊断提示"
unset NTP_FAIL_CONTAINER

# 2e. 标准初始化第 3 步保持不自动修改 NTP/主机名语义，且包含 hosts 映射缺口检查与确认同步
init_body="$(sed -n '/^do_standard_init()/,/^}/p' "${REPO_ROOT}/00-tui.sh")"
contains_str "${init_body}" "本程序不修改 NTP" "标准初始化第 3 步保持不自动修改 NTP 语义"
not_contains_str "${init_body}" "ntp_do_repair" "标准初始化第 3 步绝不自动调用 ntp_do_repair"
not_contains_str "${init_body}" "hostname_do_set" "标准初始化第 3 步绝不自动调用 hostname_do_set"
contains_str "${init_body}" "hosts_has_hostname" "标准初始化第 3 步检查当前主机名是否在 hosts 中映射"
contains_str "${init_body}" "hostname_sync_hosts" "标准初始化第 3 步在确认后同步 hosts 映射"

# 2f. 菜单 3 主机名状态在 hosts 未映射时标黄提示，映射后恢复正常
printf 'vm-1234.cs1local\n' > "${CUR_HOST_STATE}"
cat > "${HOSTS_FILE}" <<'EOF'
127.0.0.1 localhost
EOF
tz_unmapped_out="$(act timezone_menu <<< $'0\n' 2>&1)"
contains_str "${tz_unmapped_out}" "hosts 未映射" "hosts 缺少当前主机名时菜单 3 标黄提醒"
assert_rc 0 hostname_sync_hosts "vm-1234.cs1local"
tz_mapped_out="$(act timezone_menu <<< $'0\n' 2>&1)"
not_contains_str "${tz_mapped_out}" "hosts 未映射" "hosts 已映射后菜单 3 恢复正常状态"

# ============ 3. journald 日志上限持久化（菜单 2 项 6） ============
assert_rc 0 v_journal_size "100M"
assert_rc 0 v_journal_size "200m"
assert_rc 0 v_journal_size "1G"
assert_rc 0 v_journal_size "16M"
assert_rc 1 v_journal_size "15M"
assert_rc 1 v_journal_size "0M"
assert_rc 1 v_journal_size "-100M"
assert_rc 1 v_journal_size "100K"
assert_rc 1 v_journal_size "100"
assert_rc 1 v_journal_size ""

systemd_present() { return 0; }
make_mock_bin journalctl '
if [[ "${1:-}" == "--disk-usage" ]]; then
  echo "Archived and active journals take up 128.0M in the file system."
fi
exit 0
'

# 3a. 写入 100M 预设
rm -f -- "${JOURNALD_LIMIT_CONF}"
rm -rf -- "${BK_ROOT}"
: > "${SYSCTL_LOG}"
assert_rc 0 act base_do_journald_limit <<< $'1\ny\n'
assert_eq "$(journald_limit_val)" "100M" "写入预设 100M 后可正确读回"
assert_rc 0 grep -qxF "[Journal]" "${JOURNALD_LIMIT_CONF}"
assert_rc 0 grep -qxF "SystemMaxUse=100M" "${JOURNALD_LIMIT_CONF}"
assert_rc 0 grep -qxF "restart systemd-journald" "${SYSCTL_LOG}"

# 3b. 幂等：再次设为 100M 不重写不重启
: > "${SYSCTL_LOG}"
idem_out="$(printf '1\n' | act base_do_journald_limit 2>&1)"
assert_eq "$?" "0" "重复设置相同上限返回 0"
contains_str "${idem_out}" "已满足" "重复设置相同上限提示已满足"
assert_rc 1 grep -qF "restart systemd-journald" "${SYSCTL_LOG}"

# 3c. 自定义设为 250m -> 备份原 100M 并写为 250M
rm -rf -- "${BK_ROOT}"
: > "${SYSCTL_LOG}"
assert_rc 0 act base_do_journald_limit <<< $'4\n250m\ny\n'
assert_eq "$(journald_limit_val)" "250M" "自定义 250m 归一化为 250M"
jrn_bak="$(find "${BK_ROOT}" -type f -name '99-limit.conf' | head -n 1 || true)"
if [[ -n "${jrn_bak}" ]] && grep -qxF "SystemMaxUse=100M" "${jrn_bak}"; then
  TEST_PASS=$((TEST_PASS + 1))
else
  TEST_FAIL=$((TEST_FAIL + 1))
  printf 'FAIL: 覆盖前应先备份原 99-limit.conf\n' >&2
fi

# 3d. 移除 drop-in 恢复系统默认（先备份再删除并重启）
rm -rf -- "${BK_ROOT}"
: > "${SYSCTL_LOG}"
assert_rc 0 act base_do_journald_limit <<< $'5\ny\n'
if [[ ! -e "${JOURNALD_LIMIT_CONF}" ]]; then
  TEST_PASS=$((TEST_PASS + 1))
else
  TEST_FAIL=$((TEST_FAIL + 1))
  printf 'FAIL: 移除后 %s 应被删除\n' "${JOURNALD_LIMIT_CONF}" >&2
fi
assert_eq "$(journald_limit_val)" "" "移除后 journald_limit_val 返回空"
assert_rc 0 grep -qxF "restart systemd-journald" "${SYSCTL_LOG}"

# 3e. 非 systemd 环境下优雅降级返回 0
systemd_present() { return 1; }
deg_jrn_out="$(act base_do_journald_limit 2>&1)"
assert_eq "$?" "0" "非 systemd 下 base_do_journald_limit 优雅返回 0"
contains_str "${deg_jrn_out}" "跳过 journald 日志上限配置" "非 systemd 下明确提示跳过"

finish_test_file "test_ops_closures_b"
