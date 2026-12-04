#!/usr/bin/env bash
set -uo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=tests/lib/mock_env.sh
source "${REPO_ROOT}/tests/lib/mock_env.sh"

setup_test_env
load_script_functions "${REPO_ROOT}/00-tui.sh"

# 1. 网络命令监视桩：确保所有只读排障动作绝不触发外连命令
NET_LOG="${TEST_TMP}/net_calls.log"
: > "${NET_LOG}"
export NET_LOG
for net_cmd in curl wget ping ping6 dig nslookup nc; do
  make_mock_bin "${net_cmd}" "echo \"${net_cmd} \$*\" >> \"\${NET_LOG}\"; exit 1"
done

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
export SYSCTL_LOG JRN_LOG NCDU_LOG DU_LOG

make_mock_bin systemctl '
echo "$*" >> "${SYSCTL_LOG}"
case "${1:-}" in
  --failed)
    if [[ "${SYSCTL_SCENARIO}" == "failed" ]]; then
      cat <<EOF
  UNIT          LOAD   ACTIVE SUB    DESCRIPTION
* nginx.service loaded failed failed A high performance web server
1 loaded units listed.
EOF
    else
      cat <<EOF
  UNIT LOAD ACTIVE SUB DESCRIPTION
0 loaded units listed.
EOF
    fi
    exit 0
    ;;
  is-active)
    case "${2:-}" in
      ssh|ufw|fail2ban|unattended-upgrades|cron) echo "active"; exit 0 ;;
      ssh.socket)
        if [[ "${SYSCTL_SCENARIO}" == "failed" ]]; then
          echo "active"; exit 0
        fi
        echo "inactive"; exit 3
        ;;
      *) echo "inactive"; exit 3 ;;
    esac
    ;;
  is-enabled)
    echo "enabled"; exit 0
    ;;
  list-timers)
    cat <<EOF
NEXT                        LEFT     LAST                        PASSED    UNIT                         ACTIVATES
Thu 2026-12-03 06:00:00 UTC 20min    Thu 2026-12-03 05:00:00 UTC 40min ago apt-daily-upgrade.timer      apt-daily-upgrade.service
1 timers listed.
EOF
    exit 0
    ;;
esac
exit 0
'

make_mock_bin last '
cat <<EOF
alice    pts/0        203.0.113.10     Thu Dec  3 05:10   still logged in
wtmp begins Mon Nov  1 00:00:00 2026
EOF
'
make_mock_bin lastb '
cat <<EOF
root     ssh:notty    198.51.100.77    Thu Dec  3 05:12 - 05:12  (00:00)
btmp begins Mon Nov  1 00:00:00 2026
EOF
'
make_mock_bin journalctl '
echo "$*" >> "${JRN_LOG}"
if [[ "$*" == *"-u ssh -u sshd"* ]]; then
  cat <<EOF
Dec 03 05:01:00 vps sshd[101]: Accepted publickey for alice from 203.0.113.10 port 51234 ssh2
Dec 03 05:02:00 vps sshd[102]: Failed password for invalid user admin from 198.51.100.77 port 44444 ssh2
Dec 03 05:03:00 vps sshd[103]: Invalid user test from 198.51.100.78 port 44445
EOF
  exit 0
fi
if [[ "$*" == *"-u fail2ban -n 50 --no-pager"* ]]; then
  echo "Dec 03 05:05:00 vps fail2ban-server[200]: Ban 198.51.100.77"
  exit 0
fi
if [[ "$*" == *"-u broken -n 50 --no-pager"* ]]; then
  echo "Failed to read journal" >&2
  exit 1
fi
exit 0
'

: > "${SYSCTL_LOG}"
: > "${JRN_LOG}"
rc=0
svc_out="$(act run_service_audit)" || rc=$?
assert_eq "${rc}" "0" "正常排障环境下 run_service_audit 返回 0"
for expected in \
  "nginx.service" \
  "ssh.socket" \
  "fail2ban" \
  "alice" \
  "198.51.100.77" \
  "Failed password for invalid user admin" \
  "Invalid user test"; do
  if [[ "${svc_out}" == *"${expected}"* ]]; then
    TEST_PASS=$((TEST_PASS + 1))
  else
    TEST_FAIL=$((TEST_FAIL + 1))
    printf 'FAIL: run_service_audit 缺少 [%s]\n' "${expected}" >&2
  fi
done
if [[ "${svc_out}" != *"Accepted publickey"* && "${svc_out}" != *"wtmp begins"* ]]; then
  TEST_PASS=$((TEST_PASS + 1))
else
  TEST_FAIL=$((TEST_FAIL + 1))
  printf 'FAIL: run_service_audit 应过滤 Accepted publickey 与 wtmp begins\n' >&2
fi

# 无失败单元 + lastb 无 btmp 场景
SYSCTL_SCENARIO="clean"
make_mock_bin lastb 'echo "lastb: /var/log/btmp: No such file or directory" >&2; exit 1'
assert_eq "$(diag_failed_units)" "无失败单元" "0 loaded units listed 时判定无失败单元"
assert_eq "$(diag_lastb_failures)" "无失败登录记录（或 /var/log/btmp 不可用）" "lastb 缺失 btmp 时优雅降级"

# 4. P0-B：按服务名查看近期日志
: > "${JRN_LOG}"
rc=0
j_cancel_out="$(run_unit_journal <<< "" 2>&1)" || rc=$?
assert_eq "${rc}" "0" "run_unit_journal 空回车取消返回 0"
assert_rc 1 grep -qF -- "-n 50" "${JRN_LOG}"
if [[ "${j_cancel_out}" == *"已取消"* ]]; then
  TEST_PASS=$((TEST_PASS + 1))
else
  TEST_FAIL=$((TEST_FAIL + 1))
  printf 'FAIL: run_unit_journal 取消应提示已取消\n' >&2
fi

: > "${JRN_LOG}"
rc=0
j_ok_out="$(act run_unit_journal <<< "fail2ban" 2>&1)" || rc=$?
assert_eq "${rc}" "0" "run_unit_journal 查询 fail2ban 返回 0"
assert_rc 0 grep -qF -- "-u fail2ban -n 50 --no-pager" "${JRN_LOG}"
if [[ "${j_ok_out}" == *"Ban 198.51.100.77"* ]]; then
  TEST_PASS=$((TEST_PASS + 1))
else
  TEST_FAIL=$((TEST_PASS + 1))
  printf 'FAIL: run_unit_journal 未输出 journalctl 日志内容\n' >&2
fi

rc=0
j_err_out="$(act run_unit_journal <<< "broken" 2>&1)" || rc=$?
assert_eq "${rc}" "0" "journalctl 非零退出时 run_unit_journal 仍优雅返回 0"
if [[ "${j_err_out}" == *"返回异常"* ]]; then
  TEST_PASS=$((TEST_PASS + 1))
else
  TEST_FAIL=$((TEST_FAIL + 1))
  printf 'FAIL: journalctl 异常时应提示返回异常\n' >&2
fi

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

rc=0
act run_disk_scan <<< "${SCAN_DIR}" >/dev/null 2>&1 || rc=$?
assert_eq "${rc}" "0" "ncdu 可用时 run_disk_scan 返回 0"
assert_rc 0 grep -qxF -- "-r -x ${SCAN_DIR}" "${NCDU_LOG}"
if [[ ! -s "${DU_LOG}" ]]; then
  TEST_PASS=$((TEST_PASS + 1))
else
  TEST_FAIL=$((TEST_FAIL + 1))
  printf 'FAIL: ncdu 成功时不应调用 du\n' >&2
fi

# ncdu 退出非零时自动降级到 du Top 20
: > "${DU_LOG}"
make_mock_bin ncdu 'exit 2'
rc=0
du_fallback_out="$(act run_disk_scan <<< "${SCAN_DIR}" 2>&1)" || rc=$?
assert_eq "${rc}" "0" "ncdu 异常退出时自动降级 du 并返回 0"
assert_rc 0 grep -qF -- "-x -h -d 1 ${SCAN_DIR}" "${DU_LOG}"
if [[ "${du_fallback_out}" == *"250M"* && "${du_fallback_out}" == *"dir_06"* && "${du_fallback_out}" != *"dir_01"* ]]; then
  TEST_PASS=$((TEST_PASS + 1))
else
  TEST_FAIL=$((TEST_FAIL + 1))
  printf 'FAIL: du Top 20 应保留最大项 250M/dir_06 并截断 20 条之外的 dir_01\n' >&2
fi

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

rc=0
cron_out="$(act run_cron_audit 2>&1)" || rc=$?
assert_eq "${rc}" "0" "正常环境下 run_cron_audit 返回 0"
for expected in \
  "apt-daily-upgrade.timer" \
  "/usr/local/bin/backup.sh" \
  "opsuser" \
  "无 crontab 条目" \
  "[certbot]" \
  "certbot -q renew" \
  "[empty-job] （无有效任务行）"; do
  if [[ "${cron_out}" == *"${expected}"* ]]; then
    TEST_PASS=$((TEST_PASS + 1))
  else
    TEST_FAIL=$((TEST_FAIL + 1))
    printf 'FAIL: run_cron_audit 缺少 [%s]\n' "${expected}" >&2
  fi
done
if [[ "${cron_out}" != *".placeholder"* ]]; then
  TEST_PASS=$((TEST_PASS + 1))
else
  TEST_FAIL=$((TEST_FAIL + 1))
  printf 'FAIL: /etc/cron.d 概览应跳过 .placeholder\n' >&2
fi

# 7. 缺命令 / 非 systemd / 缺 cron.d 目录时的完全降级测试
NARROW_BIN="${TEST_TMP}/narrow_bin"
mkdir -p "${NARROW_BIN}"
for tool in bash awk sed grep tr sort find basename cat mkdir; do
  tool_path="$(command -v "${tool}" 2>/dev/null || true)"
  if [[ -n "${tool_path}" ]]; then
    printf '#!/bin/sh\nexec "%s" "$@"\n' "${tool_path}" > "${NARROW_BIN}/${tool}"
    chmod +x "${NARROW_BIN}/${tool}"
  fi
done

systemd_present() { return 1; }
CRON_D_DIR="${TEST_TMP}/missing_cron_d"
SAVED_PATH="${PATH}"
export PATH="${NARROW_BIN}"

rc=0
deg_svc="$(act run_service_audit 2>&1)" || rc=$?
assert_eq "${rc}" "0" "全降级环境下 run_service_audit 返回 0"
assert_rc 0 grep -qF "不可用" <<<"${deg_svc}"

rc=0
deg_jrn="$(act run_unit_journal <<< "ssh" 2>&1)" || rc=$?
assert_eq "${rc}" "0" "无 journalctl 时 run_unit_journal 返回 0"
assert_rc 0 grep -qF "journalctl" <<<"${deg_jrn}"

rc=0
deg_du="$(act run_disk_scan <<< "${SCAN_DIR}" 2>&1)" || rc=$?
assert_eq "${rc}" "0" "无 ncdu 与 du 时 run_disk_scan 返回 0"
assert_rc 0 grep -qF "缺少 du" <<<"${deg_du}"

rc=0
deg_cron="$(act run_cron_audit 2>&1)" || rc=$?
export PATH="${SAVED_PATH}"
assert_eq "${rc}" "0" "全降级环境下 run_cron_audit 返回 0"
assert_rc 0 grep -qF "缺少 crontab" <<<"${deg_cron}"
assert_rc 0 grep -qF "目录不存在" <<<"${deg_cron}"

if [[ ! -s "${NET_LOG}" ]]; then
  TEST_PASS=$((TEST_PASS + 1))
else
  TEST_FAIL=$((TEST_FAIL + 1))
  printf 'FAIL: 排障模块不应触发任何网络命令，实际调用：\n%s\n' "$(cat "${NET_LOG}")" >&2
fi

finish_test_file "test_diag"
