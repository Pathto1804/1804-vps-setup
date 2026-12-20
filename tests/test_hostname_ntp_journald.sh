#!/usr/bin/env bash
set -uo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=tests/lib/mock_env.sh
source "${REPO_ROOT}/tests/lib/mock_env.sh"

setup_test_env
load_script_functions "${REPO_ROOT}/00-tui.sh"

BK_ROOT="${TEST_TMP}/vps-init-backups"
HOSTS_FILE="${TEST_TMP}/etc/hosts"
HOSTNAME_FILE="${TEST_TMP}/etc/hostname"
JOURNALD_LIMIT_CONF="${TEST_TMP}/etc/systemd/journald.conf.d/99-limit.conf"
LOCALTIME_FILE="${TEST_TMP}/etc/localtime"
# shellcheck disable=SC2034
CLOUD_CFG_DIR="${TEST_TMP}/etc/cloud"
mkdir -p "$(dirname "${HOSTS_FILE}")"
printf 'TZif-test\n' > "${LOCALTIME_FILE}"
export LOCALTIME_FILE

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
run_cap act hostname_do_set <<< $'node1.example.com\ny\n'
assert_eq "${CAP_RC}" "0" "修改主机名为 node1.example.com 返回 0"
assert_eq "$(cat "${CUR_HOST_STATE}")" "node1.example.com" "hostnamectl 更新主机名成功"
assert_rc 0 grep -qxF "set-hostname node1.example.com" "${HOSTCTL_LOG}"
assert_rc 0 grep -qxF "127.0.1.1 node1.example.com node1" "${HOSTS_FILE}"
assert_rc 0 grep -qxF "127.0.0.1 localhost" "${HOSTS_FILE}"
assert_rc 0 grep -qxF "# 保留注释 127.0.1.1 不应被替换" "${HOSTS_FILE}"
assert_rc 0 grep -qxF "10.0.0.8 db.internal" "${HOSTS_FILE}"
assert_rc 0 grep -qxF "::1 localhost ip6-localhost ip6-loopback" "${HOSTS_FILE}"
assert_rc 1 grep -qxF "127.0.1.1 old-vps" "${HOSTS_FILE}"
assert_contains "${CAP_OUT}" "复查通过" "修改主机名后完成复查"
assert_backup_has "${BK_ROOT}" hosts "127.0.1.1 old-vps" "修改 hosts 前应先备份原 hosts"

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

TZ_STATE="${TEST_TMP}/tz_state"
printf 'Asia/Shanghai\n' > "${TZ_STATE}"
export TZ_STATE
make_mock_bin timedatectl '
echo "$*" >> "${TD_LOG}"
if [[ "${1:-}" == "show" && "${2:-}" == "-p" && "${3:-}" == "Timezone" ]]; then cat "${TZ_STATE}"; exit 0; fi
if [[ "${1:-}" == "list-timezones" ]]; then printf "Asia/Shanghai\nUTC\nAmerica/Los_Angeles\n"; exit 0; fi
if [[ "${1:-}" == "set-timezone" && -n "${2:-}" ]]; then printf "%s\n" "$2" > "${TZ_STATE}"; exit 0; fi
if [[ "${1:-}" == "set-ntp" && "${2:-}" == "true" ]]; then
  [[ "${NTP_FAIL_CONTAINER:-0}" != "1" ]] && printf "yes\n" > "${NTP_STATE}"; exit 0
fi
[[ "$(cat "${NTP_STATE}")" == "yes" ]] && printf "System clock synchronized: yes\nNTP service: active\n" || printf "System clock synchronized: no\nNTP service: inactive\n"'
CHRONY_INSTALLED=1; export CHRONY_INSTALLED
make_mock_bin systemctl '
echo "$*" >> "${SYSCTL_LOG}"
case "${1:-}" in
  is-active) [[ "${2:-}" == "chrony" && "${CHRONY_INSTALLED}" == "1" ]] && exit 0; exit 3 ;;
  is-enabled|cat) [[ "${2:-}" == "chrony" && "${CHRONY_INSTALLED}" == "1" ]] && exit 0; exit 1 ;;
esac; exit 0'
make_mock_bin apt-get 'echo "$*" >> "${APT_LOG}"; exit 0'

# 2a. NTP 已 active 时跳过修复
: > "${SYSCTL_LOG}"
: > "${TD_LOG}"
ntp_ok_out="$(act ntp_do_repair 2>&1)"
assert_eq "$?" "0" "NTP 已 active 时返回 0"
assert_contains "${ntp_ok_out}" "已满足" "NTP 已 active 时提示已满足"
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
assert_contains "${ntp_chr_out}" "服务：chrony" "复检输出启用 chrony 成功"

# 2c. 无时间服务且用户拒绝安装 -> 不安装不报错
printf 'no\n' > "${NTP_STATE}"
CHRONY_INSTALLED=0
: > "${APT_LOG}"
ntp_decl_out="$(printf 'n\n' | act ntp_do_repair 2>&1)"
assert_eq "$?" "0" "拒绝安装 systemd-timesyncd 时返回 0"
assert_rc 1 grep -qF "systemd-timesyncd" "${APT_LOG}"
assert_contains "${ntp_decl_out}" "已取消安装" "拒绝安装提示已取消"

# 2d. 容器/UDP 123 阻断场景：set-ntp 后仍未 active，输出诊断并返回 1（TUI 不崩溃）
CHRONY_INSTALLED=1
NTP_FAIL_CONTAINER=1
export NTP_FAIL_CONTAINER
printf 'no\n' > "${NTP_STATE}"
run_cap act ntp_do_repair <<< $'y\n'
assert_eq "${CAP_RC}" "1" "启用后仍未 active 时 ntp_do_repair 返回 1"
assert_contains_all "${CAP_OUT}" "ntp_do_repair 失败" "仍显示 NTP 未 active" "容器环境"
unset NTP_FAIL_CONTAINER

# 2e. 标准初始化第 3 步显式询问后可选复用 ntp_do_repair 与 hostname_do_set，且包含 hosts 映射缺口检查与确认同步
init_body="$(sed -n '/^do_standard_init()/,/^}/p' "${REPO_ROOT}/00-tui.sh")"
assert_contains_all "${init_body}" "do_standard_init" "hosts_has_hostname" "hostname_sync_hosts"
assert_contains "${init_body}" "是否直接调用内置流程启用 / 修复 NTP？" "标准初始化第 3 步显式询问是否启用/修复 NTP"
assert_contains "${init_body}" "ntp_do_repair" "标准初始化第 3 步确认后可复用 ntp_do_repair"
assert_contains "${init_body}" "保持当前主机名" "标准初始化第 3 步显式询问是否保持当前主机名"
assert_contains "${init_body}" "hostname_do_set" "标准初始化第 3 步选 n 后可复用 hostname_do_set"
assert_contains "${init_body}" "保持当前时区" "标准初始化第 3 步提供保持/修改当前时区询问"
assert_contains "${init_body}" "timezone_do_set" "标准初始化第 3 步可复用 timezone_do_set 修改时区"

# 2f. 菜单 3 主机名状态在 hosts 未映射时标黄提示，映射后恢复正常
printf 'vm-1234.cs1local\n' > "${CUR_HOST_STATE}"
cat > "${HOSTS_FILE}" <<'EOF'
127.0.0.1 localhost
EOF
tz_unmapped_out="$(act timezone_menu <<< $'0\n' 2>&1)"
assert_contains "${tz_unmapped_out}" "hosts 未映射" "hosts 缺少当前主机名时菜单 3 标黄提醒"
assert_rc 0 hostname_sync_hosts "vm-1234.cs1local"
tz_mapped_out="$(act timezone_menu <<< $'0\n' 2>&1)"
assert_not_contains "${tz_mapped_out}" "hosts 未映射" "hosts 已映射后菜单 3 恢复正常状态"

# 2g. 时区校验与自定义时区（菜单 3 项 1）
assert_rc 0 v_timezone "America/Los_Angeles"
assert_rc 1 v_timezone "Bad/Zone"
assert_rc 1 v_timezone ""
assert_rc 0 v_timezone_opt ""
assert_rc 1 v_timezone_opt "Bad/Zone"

# 2h. 自定义时区：输入合法 IANA 名称、备份并 set-timezone
printf 'Asia/Shanghai\n' > "${TZ_STATE}"
rm -rf -- "${BK_ROOT}"
: > "${TD_LOG}"
assert_rc 0 act timezone_do_set <<< $'7\nAmerica/Los_Angeles\ny\n'
assert_eq "$(cat "${TZ_STATE}")" "America/Los_Angeles" "自定义时区写入成功"
assert_rc 0 grep -qxF "set-timezone America/Los_Angeles" "${TD_LOG}"
assert_backup_has "${BK_ROOT}" localtime "" "修改时区前应备份 localtime"

# 2i. 自定义时区非法输入原地重问，直到输入合法值
printf 'Asia/Shanghai\n' > "${TZ_STATE}"
: > "${TD_LOG}"
assert_rc 0 act timezone_do_set <<< $'7\nBad/Zone\nUTC\ny\n'
assert_eq "$(cat "${TZ_STATE}")" "UTC" "非法时区被拒后重问并接受合法值"
assert_rc 0 grep -qxF "set-timezone UTC" "${TD_LOG}"

# 2j. 自定义时区空回车取消，不写时区
printf 'Asia/Shanghai\n' > "${TZ_STATE}"
: > "${TD_LOG}"
run_cap act timezone_do_set <<< $'7\n\n'
assert_eq "${CAP_RC}" "0" "自定义时区空回车取消返回 0"
assert_contains "${CAP_OUT}" "已取消时区修改" "取消提示"
assert_eq "$(cat "${TZ_STATE}")" "Asia/Shanghai" "取消后时区不变"
assert_rc 1 grep -qF "set-timezone" "${TD_LOG}"

# 2k. 选择与当前相同的预设时区：提示已满足且不写
printf 'UTC\n' > "${TZ_STATE}"
: > "${TD_LOG}"
run_cap act timezone_do_set <<< $'2\n'
assert_eq "${CAP_RC}" "0" "相同时区返回 0"
assert_contains "${CAP_OUT}" "时区已是 UTC" "相同时区提示已满足"
assert_rc 1 grep -qF "set-timezone" "${TD_LOG}"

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
assert_contains "${idem_out}" "已满足" "重复设置相同上限提示已满足"
assert_rc 1 grep -qF "restart systemd-journald" "${SYSCTL_LOG}"

# 3c. 自定义设为 250m -> 备份原 100M 并写为 250M
rm -rf -- "${BK_ROOT}"
: > "${SYSCTL_LOG}"
assert_rc 0 act base_do_journald_limit <<< $'4\n250m\ny\n'
assert_eq "$(journald_limit_val)" "250M" "自定义 250m 归一化为 250M"
assert_backup_has "${BK_ROOT}" 99-limit.conf "SystemMaxUse=100M" "覆盖前应先备份原 99-limit.conf"

# 3d. 移除 drop-in 恢复系统默认（先备份再删除并重启）
rm -rf -- "${BK_ROOT}"
: > "${SYSCTL_LOG}"
assert_rc 0 act base_do_journald_limit <<< $'5\ny\n'
assert_true "移除后 ${JOURNALD_LIMIT_CONF} 应被删除" test ! -e "${JOURNALD_LIMIT_CONF}"
assert_eq "$(journald_limit_val)" "" "移除后 journald_limit_val 返回空"
assert_rc 0 grep -qxF "restart systemd-journald" "${SYSCTL_LOG}"

# 3e. 非 systemd 环境下优雅降级返回 0
systemd_present() { return 1; }
deg_jrn_out="$(act base_do_journald_limit 2>&1)"
assert_eq "$?" "0" "非 systemd 下 base_do_journald_limit 优雅返回 0"
assert_contains "${deg_jrn_out}" "跳过 journald 日志上限配置" "非 systemd 下明确提示跳过"

finish_test_file "test_hostname_ntp_journald"
