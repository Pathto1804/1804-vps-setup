#!/usr/bin/env bash
set -uo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=tests/lib/mock_env.sh
source "${REPO_ROOT}/tests/lib/mock_env.sh"

setup_test_env
load_script_functions "${REPO_ROOT}/00-tui.sh"

# 1. 网络命令监视桩：确保所有只读排障动作绝不触发外连命令
install_net_spy

# 2. 校验器测试：v_unit_name / v_scan_path
SCAN_DIR="${TEST_TMP}/scan_target"
mkdir -p "${SCAN_DIR}/sub"

assert_rc 0 v_unit_name ""
assert_rc 0 v_unit_name "ssh"
assert_rc 0 v_unit_name "fail2ban.service"
assert_rc 0 v_unit_name "user@1000.service"
assert_rc 1 v_unit_name "-n"
assert_rc 1 v_unit_name "ssh;rm"
assert_rc 1 v_unit_name "foo/bar"

assert_rc 0 v_scan_path "${SCAN_DIR}"
assert_rc 1 v_scan_path ""
assert_rc 1 v_scan_path "relative/path"
assert_rc 1 v_scan_path "${TEST_TMP}/no_such_dir_xyz"

# 3. P0-A：服务异常与登录审计排障（正常路径 + 无失败路径）
systemd_present() { return 0; }
SYSCTL_SCENARIO="failed"
export SYSCTL_SCENARIO
SYSCTL_LOG="${TEST_TMP}/systemctl_calls.log"
JRN_LOG="${TEST_TMP}/journal_calls.log"
NCDU_LOG="${TEST_TMP}/ncdu_calls.log"
DU_LOG="${TEST_TMP}/du_calls.log"
# shellcheck disable=SC2034
SUDOERS_D_DIR="${TEST_TMP}/etc_sudoers_d"
# shellcheck disable=SC2034
UA_STAMP_FILE="${TEST_TMP}/upgrade-stamp"
# shellcheck disable=SC2034
UA_LOG_FILE="${TEST_TMP}/unattended-upgrades.log"
mkdir -p "${SUDOERS_D_DIR}"
export TEST_TMP SYSCTL_LOG JRN_LOG NCDU_LOG DU_LOG

make_mock_bin sshd '[[ "${1:-}" == "-T" ]] && printf "port 22222\n"'
make_mock_bin ss 'printf "Netid State Recv-Q Send-Q Local Address:Port Peer Address:Port Process\ntcp LISTEN 0 128 0.0.0.0:22222 0.0.0.0:* users:((\"sshd\",pid=100,fd=3))\n"'
make_mock_bin getent '
case "${1:-}" in
  passwd) printf "root:x:0:0::/root:/bin/bash\nopsuser:x:1000:1000::%s:/bin/bash\n" "${TEST_TMP}" ;;
  group)  [[ "${2:-}" == "sudo" ]] && printf "sudo:x:27:opsuser\n" || exit 2 ;;
  *) exit 2 ;;
esac'
make_mock_bin sudo 'printf "    (ALL : ALL) ALL\n"; exit 0'
make_mock_bin systemctl '
echo "$*" >> "${SYSCTL_LOG}"
case "${1:-}" in
  --failed)
    [[ "${SYSCTL_SCENARIO}" == "failed" ]] && printf "  UNIT LOAD ACTIVE SUB DESCRIPTION\n* nginx.service loaded failed failed web\n1 loaded units listed.\n" \
      || printf "  UNIT LOAD ACTIVE SUB DESCRIPTION\n0 loaded units listed.\n" ;;
  is-active)
    case "${2:-}" in
      ssh|ufw|fail2ban|unattended-upgrades|cron) echo "active"; exit 0 ;;
      ssh.socket) [[ "${SYSCTL_SCENARIO}" == "failed" ]] && { echo "active"; exit 0; }; echo "inactive"; exit 3 ;;
      *) echo "inactive"; exit 3 ;;
    esac ;;
  is-enabled) echo "enabled" ;;
  list-timers) printf "NEXT LEFT LAST PASSED UNIT ACTIVATES\nThu 2026-12-03 apt-daily-upgrade.timer\n1 timers listed.\n" ;;
esac; exit 0'
make_mock_bin last 'printf "alice    pts/0        203.0.113.10     Thu Dec  3 05:10   still logged in\nwtmp begins Mon Nov  1 00:00:00 2026\n"'
make_mock_bin lastb 'printf "root     ssh:notty    198.51.100.77    Thu Dec  3 05:12 - 05:12  (00:00)\nbtmp begins Mon Nov  1 00:00:00 2026\n"'
make_mock_bin journalctl '
echo "$*" >> "${JRN_LOG}"
case "$*" in
  *"-u ssh -u sshd"*)
    printf "Dec 03 05:01:00 vps sshd[101]: Accepted publickey for alice from 203.0.113.10 port 51234 ssh2\nDec 03 05:02:00 vps sshd[102]: Failed password for invalid user admin from 198.51.100.77 port 44444 ssh2\nDec 03 05:03:00 vps sshd[103]: Invalid user test from 198.51.100.78 port 44445\n" ;;
  *"-u fail2ban -n 50 --no-pager"*) echo "Dec 03 05:05:00 vps fail2ban-server[200]: Ban 198.51.100.77" ;;
  *"-u broken -n 50 --no-pager"*)   echo "Failed to read journal" >&2; exit 1 ;;
esac; exit 0'

: > "${SYSCTL_LOG}"
: > "${JRN_LOG}"
run_cap act run_service_audit
assert_eq "${CAP_RC}" "0" "正常排障环境下 run_service_audit 返回 0"
assert_contains_all "${CAP_OUT}" "run_service_audit" \
  "nginx.service" "ssh.socket" "fail2ban" "alice" "198.51.100.77" \
  "Failed password for invalid user admin" "Invalid user test"
assert_not_contains "${CAP_OUT}" "Accepted publickey" "run_service_audit 应过滤 Accepted publickey"
assert_not_contains "${CAP_OUT}" "wtmp begins" "run_service_audit 应过滤 wtmp begins"

# 无失败单元 + lastb 无 btmp 场景
SYSCTL_SCENARIO="clean"
make_mock_bin lastb 'echo "lastb: /var/log/btmp: No such file or directory" >&2; exit 1'
assert_eq "$(diag_failed_units)" "无失败单元" "0 loaded units listed 时判定无失败单元"
assert_eq "$(diag_lastb_failures)" "无失败登录记录（或 /var/log/btmp 不可用）" "lastb 缺失 btmp 时优雅降级"

# 4. P0-B：按服务名查看近期日志
: > "${JRN_LOG}"
run_cap run_unit_journal <<< ""
assert_eq "${CAP_RC}" "0" "run_unit_journal 空回车取消返回 0"
assert_rc 1 grep -qF -- "-n 50" "${JRN_LOG}"
assert_contains "${CAP_OUT}" "已取消" "run_unit_journal 取消应提示已取消"

: > "${JRN_LOG}"
run_cap act run_unit_journal <<< $'fail2ban\n1\n'
assert_eq "${CAP_RC}" "0" "run_unit_journal 查询 fail2ban 返回 0"
assert_rc 0 grep -qF -- "-u fail2ban -n 50 --no-pager" "${JRN_LOG}"
assert_contains "${CAP_OUT}" "Ban 198.51.100.77" "run_unit_journal 输出 journalctl 日志内容"

run_cap act run_unit_journal <<< $'broken\n1\n'
assert_eq "${CAP_RC}" "0" "journalctl 非零退出时 run_unit_journal 仍优雅返回 0"
assert_contains "${CAP_OUT}" "返回异常" "journalctl 异常时应提示返回异常"

# 5. P1-A：磁盘大目录定位（ncdu 优先，缺失或异常时降级 du Top 20）
: > "${NCDU_LOG}"
: > "${DU_LOG}"
make_mock_bin ncdu 'echo "$*" >> "${NCDU_LOG}"; exit 0'
make_mock_bin du '
echo "$*" >> "${DU_LOG}"
i=1
while (( i <= 25 )); do
  printf "%dM\t%s/dir_%02d\n" "$((i * 10))" "${5:-/tmp}" "${i}"
  i=$((i + 1))
done
'

run_cap act run_disk_scan <<< "${SCAN_DIR}"
assert_eq "${CAP_RC}" "0" "ncdu 可用时 run_disk_scan 返回 0"
assert_rc 0 grep -qxF -- "-r -x ${SCAN_DIR}" "${NCDU_LOG}"
assert_true "ncdu 成功时不应调用 du" test ! -s "${DU_LOG}"

# ncdu 退出非零时自动降级到 du Top 20
: > "${DU_LOG}"
make_mock_bin ncdu 'exit 2'
run_cap act run_disk_scan <<< "${SCAN_DIR}"
assert_eq "${CAP_RC}" "0" "ncdu 异常退出时自动降级 du 并返回 0"
assert_rc 0 grep -qF -- "-x -h -d 1 ${SCAN_DIR}" "${DU_LOG}"
assert_contains_all "${CAP_OUT}" "du Top 20" "250M" "dir_06"
assert_not_contains "${CAP_OUT}" "dir_01" "du Top 20 应截断 20 条之外的 dir_01"

# 6. P1-B：定时任务总览（timers + root/管理员 crontab + /etc/cron.d）
CRON_D_DIR="${TEST_TMP}/etc_cron_d"
mkdir -p "${CRON_D_DIR}"
printf '# placeholder\n' > "${CRON_D_DIR}/.placeholder"
cat > "${CRON_D_DIR}/certbot" <<'EOF'
# renew cert
0 */12 * * * root test -x /usr/bin/certbot && certbot -q renew
EOF
printf '# only comments\n\n' > "${CRON_D_DIR}/empty-job"

# shellcheck disable=SC2034
ADMIN_USER="opsuser"
make_mock_bin id '
if [[ "${1:-}" == "-u" && "${2:-}" == "opsuser" ]]; then
  echo "1000"; exit 0
fi
echo "id: no such user" >&2; exit 1
'
make_mock_bin crontab '
if [[ "${1:-}" == "-u" && "${2:-}" == "root" && "${3:-}" == "-l" ]]; then
  cat <<EOF
# m h dom mon dow command
0 3 * * * /usr/local/bin/backup.sh
EOF
  exit 0
fi
if [[ "${1:-}" == "-u" && "${2:-}" == "opsuser" && "${3:-}" == "-l" ]]; then
  echo "no crontab for opsuser" >&2
  exit 1
fi
exit 1
'

run_cap act run_cron_audit
assert_eq "${CAP_RC}" "0" "正常环境下 run_cron_audit 返回 0"
assert_contains_all "${CAP_OUT}" "run_cron_audit" \
  "apt-daily-upgrade.timer" "/usr/local/bin/backup.sh" "opsuser" \
  "无 crontab 条目" "[certbot]" "certbot -q renew" "[empty-job] （无有效任务行）"
assert_not_contains "${CAP_OUT}" ".placeholder" "/etc/cron.d 概览应跳过 .placeholder"

# 7. 缺命令 / 非 systemd / 缺 cron.d 目录时的完全降级测试
NARROW_BIN="${TEST_TMP}/narrow_bin"
make_narrow_bin "${NARROW_BIN}" bash awk sed grep tr sort find basename cat mkdir

systemd_present() { return 1; }
CRON_D_DIR="${TEST_TMP}/missing_cron_d"
SAVED_PATH="${PATH}"
export PATH="${NARROW_BIN}"

run_cap act run_service_audit
assert_eq "${CAP_RC}" "0" "全降级环境下 run_service_audit 返回 0"
assert_contains "${CAP_OUT}" "不可用" "降级 run_service_audit 提示不可用"

run_cap act run_unit_journal <<< "ssh"
assert_eq "${CAP_RC}" "0" "无 journalctl 时 run_unit_journal 返回 0"
assert_contains "${CAP_OUT}" "journalctl" "降级 run_unit_journal 提示缺少 journalctl"

run_cap act run_disk_scan <<< "${SCAN_DIR}"
assert_eq "${CAP_RC}" "0" "无 ncdu 与 du 时 run_disk_scan 返回 0"
assert_contains "${CAP_OUT}" "缺少 du" "降级 run_disk_scan 提示缺少 du"

run_cap act run_cron_audit
export PATH="${SAVED_PATH}"
assert_eq "${CAP_RC}" "0" "全降级环境下 run_cron_audit 返回 0"
assert_contains_all "${CAP_OUT}" "降级 run_cron_audit" "缺少 crontab" "目录不存在"

assert_no_net_calls "排障模块不应触发任何网络命令"

finish_test_file "test_diag"
