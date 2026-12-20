#!/usr/bin/env bash
set -uo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=tests/lib/mock_env.sh
source "${REPO_ROOT}/tests/lib/mock_env.sh"

setup_test_env
load_script_functions "${REPO_ROOT}/00-tui.sh"

# 隔离目录与日志
FAKE_ETC="${TEST_TMP}/etc"
FAKE_HOME="${TEST_TMP}/home"
SUDOERS_D_DIR="${FAKE_ETC}/sudoers.d"
CRON_D_DIR="${FAKE_ETC}/cron.d"
SYSTEMD_UNIT_DIR="${FAKE_ETC}/systemd/system"
SSHD_CFG="${FAKE_ETC}/ssh/sshd_config"
SSHD_D="${FAKE_ETC}/ssh/sshd_config.d"
HARD="${SSHD_D}/01-hardening.conf"
SWAP_FSTAB="${FAKE_ETC}/fstab"
SWAP_SYSCTL_CONF="${FAKE_ETC}/sysctl.d/99-swappiness.conf"
SWAP_PROC_SWAPS="${TEST_TMP}/proc_swaps"
MEMINFO_FILE="${TEST_TMP}/proc_meminfo"
STATE_DIR="${TEST_TMP}/state"
CALLS_LOG="${TEST_TMP}/calls.log"
AUDIT_LOG="${TEST_TMP}/audit.log"

mkdir -p "${SUDOERS_D_DIR}" "${CRON_D_DIR}" "${SYSTEMD_UNIT_DIR}" "${SSHD_D}" \
         "${FAKE_HOME}/alice/.ssh" "${FAKE_HOME}/bob/.ssh" "${FAKE_ETC}/sysctl.d" "${STATE_DIR}"
printf 'Include %s/*.conf\n' "${SSHD_D}" > "${SSHD_CFG}"
: > "${SWAP_FSTAB}"
: > "${CALLS_LOG}"
: > "${AUDIT_LOG}"

export FAKE_ETC FAKE_HOME SUDOERS_D_DIR CRON_D_DIR SYSTEMD_UNIT_DIR SSHD_CFG SSHD_D HARD \
       SWAP_FSTAB SWAP_SYSCTL_CONF SWAP_PROC_SWAPS MEMINFO_FILE STATE_DIR CALLS_LOG AUDIT_LOG

cat > "${STATE_DIR}/passwd" <<EOF
root:x:0:0:root:${FAKE_HOME}/root:/bin/bash
alice:x:1000:1000::${FAKE_HOME}/alice:/bin/bash
bob:x:1001:1001::${FAKE_HOME}/bob:/bin/bash
EOF
cat > "${STATE_DIR}/groups" <<'EOF'
root:root
alice:alice sudo
bob:bob sudo
EOF
cat > "${STATE_DIR}/sudo_nopw" <<'EOF'
alice:yes
bob:no
EOF
cat > "${STATE_DIR}/sshd_t.txt" <<'EOF'
port 22222
permitrootlogin no
passwordauthentication no
kbdinteractiveauthentication no
pubkeyauthentication yes
permitemptypasswords no
x11forwarding no
clientaliveinterval 300
clientalivecountmax 2
maxauthtries 3
allowusers root alice
EOF

UFW_STATE_DIR="${TEST_TMP}/ufw_state"
mkdir -p "${UFW_STATE_DIR}"
printf 'active\n' > "${UFW_STATE_DIR}/status"
: > "${UFW_STATE_DIR}/rules"
SS_LISTEN_FILE="${TEST_TMP}/ss_listen"
printf '22\n' > "${SS_LISTEN_FILE}"
SSHD_MODE="${TEST_TMP}/sshd_mode"
printf 'static\n' > "${SSHD_MODE}"
SSHD_T_FAIL="${TEST_TMP}/sshd_t_fail"
printf '0\n' > "${SSHD_T_FAIL}"
SSHD_OVERRIDE_FILE="${TEST_TMP}/sshd_override"
: > "${SSHD_OVERRIDE_FILE}"
VISUDO_MODE="${TEST_TMP}/visudo_mode"
printf 'ok\n' > "${VISUDO_MODE}"
KEYGEN_MODE="${TEST_TMP}/keygen_mode"
printf 'ok\n' > "${KEYGEN_MODE}"
CRONTAB_FILE="${TEST_TMP}/bob_crontab"
: > "${CRONTAB_FILE}"
DF_AVAIL_MB="${TEST_TMP}/df_avail_mb"
printf '1024\n' > "${DF_AVAIL_MB}"
FINDMNT_FS="${TEST_TMP}/findmnt_fs"
printf 'ext4\n' > "${FINDMNT_FS}"

export UFW_STATE_DIR SS_LISTEN_FILE SSHD_MODE SSHD_T_FAIL SSHD_OVERRIDE_FILE \
       VISUDO_MODE KEYGEN_MODE CRONTAB_FILE DF_AVAIL_MB FINDMNT_FS

# 通用 mock
make_mock_bin logger 'echo "$*" >> "${AUDIT_LOG}"'
make_mock_bin getent '[[ "${1:-}" == "passwd" ]] && { [[ -n "${2:-}" ]] && awk -F: -v u="$2" '\''$1==u{print}'\'' "${STATE_DIR}/passwd" || cat "${STATE_DIR}/passwd"; }'
make_mock_bin id '
case "${1:-}" in
  -u|-g) c="$([[ "$1" == "-u" ]] && echo 3 || echo 4)"; row="$(awk -F: -v u="${2:-}" -v c="$c" '\''$1==u{print $c}'\'' "${STATE_DIR}/passwd")"; [[ -n "${row}" ]] && { echo "${row}"; exit 0; } ;;
  -nG) row="$(awk -F: -v u="${2:-}" '\''$1==u{print $2}'\'' "${STATE_DIR}/groups")"; [[ -n "${row}" ]] && { echo "${row}"; exit 0; } ;;
esac; exit 1'
make_mock_bin chown 'echo "chown $*" >> "${CALLS_LOG}"; exit 0'
make_mock_bin install '
mode="" args=()
while (( $# > 0 )); do
  case "$1" in -m) mode="$2"; shift 2 ;; -o|-g) shift 2 ;; *) args+=("$1"); shift ;; esac
done
cp "${args[0]}" "${args[1]}"; [[ -n "${mode}" ]] && chmod "${mode}" "${args[1]}"; exit 0'
make_mock_bin ssh-keygen '
if [[ "$(cat "${KEYGEN_MODE}")" == "fail" ]]; then exit 1; fi
input="$(cat)"
case "${input}" in
  *IAliceKey1*) echo "256 SHA256:AliceFP1111111111 alice@pc (ED25519)" ;;
  *IAliceKey2*) echo "256 SHA256:AliceFP2222222222 alice@lap (ED25519)" ;;
  *) exit 1 ;;
esac'
make_mock_bin sudo '
if [[ "${1:-}" == "-l" && "${2:-}" == "-U" ]]; then
  u="${3:-}"
  [[ -f "${SUDOERS_D_DIR}/${u}" ]] && { echo "    (ALL) NOPASSWD: ALL"; exit 0; }
  st="$(awk -F: -v u="${u}" '\''$1==u{print $2}'\'' "${STATE_DIR}/sudo_nopw")"
  [[ "${st}" == "yes" ]] && { echo "    (ALL) NOPASSWD: ALL"; exit 0; }
  echo "    (ALL : ALL) ALL"; exit 0
fi'
make_mock_bin visudo '
echo "visudo $*" >> "${CALLS_LOG}"
mode="$(cat "${VISUDO_MODE}")"
if [[ "${1:-}" == "-cf" ]]; then
  [[ "${mode}" == "fail_cf" ]] && exit 1
  exit 0
elif [[ "${1:-}" == "-c" ]]; then
  [[ "${mode}" == "fail_c" ]] && exit 1
  exit 0
fi
exit 0'
make_mock_bin crontab '
if [[ "${1:-}" == "-u" && "${3:-}" == "-l" && "${2:-}" == "bob" ]]; then
  [[ -s "${CRONTAB_FILE}" ]] && { cat "${CRONTAB_FILE}"; exit 0; }
  echo "no crontab for bob" >&2; exit 1
fi
exit 1'
make_mock_bin deluser '
echo "deluser $*" >> "${CALLS_LOG}"
u="${@: -1}"
awk -F: -v u="${u}" '\''$1!=u{print}'\'' "${STATE_DIR}/passwd" > "${STATE_DIR}/passwd.tmp" && mv "${STATE_DIR}/passwd.tmp" "${STATE_DIR}/passwd"'
make_mock_bin who 'echo "root pts/0 2026-12-19 09:00 (1.2.3.4)"'
make_mock_bin logname 'echo "root"'
make_mock_bin pgrep 'exit 1'
make_mock_bin sshd '
if [[ "${1:-}" == "-t" ]]; then
  [[ "$(cat "${SSHD_T_FAIL}")" == "1" ]] && exit 1
  exit 0
fi
if [[ "${1:-}" == "-T" ]]; then
  if [[ "$(cat "${SSHD_MODE}")" == "static" ]]; then
    cat "${STATE_DIR}/sshd_t.txt"
    exit 0
  fi
  port=22 root_l=yes pwd_a=yes kbd_a=yes pub_a=yes emp_p=yes x11_f=yes cai=0 cacm=3 max_t=6 au=""
  if [[ -f "${HARD}" ]]; then
    while IFS= read -r line; do
      case "${line}" in
        Port\ *) port="${line#Port }" ;;
        PermitRootLogin\ *) root_l="${line#PermitRootLogin }" ;;
        PasswordAuthentication\ *) pwd_a="${line#PasswordAuthentication }" ;;
        KbdInteractiveAuthentication\ *) kbd_a="${line#KbdInteractiveAuthentication }" ;;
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
        x11forwarding=*) x11_f="${ov#x11forwarding=}" ;;
        clientaliveinterval=*) cai="${ov#clientaliveinterval=}" ;;
        permitemptypasswords=*) emp_p="${ov#permitemptypasswords=}" ;;
        clientalivecountmax=*) cacm="${ov#clientalivecountmax=}" ;;
      esac
    done < "${SSHD_OVERRIDE_FILE}"
  fi
  printf "port %s\npermitrootlogin %s\npasswordauthentication %s\nkbdinteractiveauthentication %s\npubkeyauthentication %s\npermitemptypasswords %s\nx11forwarding %s\nclientaliveinterval %s\nclientalivecountmax %s\nmaxauthtries %s\n" \
    "${port}" "${root_l}" "${pwd_a}" "${kbd_a}" "${pub_a}" "${emp_p}" "${x11_f}" "${cai}" "${cacm}" "${max_t}"
  [[ -n "${au}" ]] && printf "allowusers %s\n" "${au}" || true
fi'
make_mock_bin ss 'printf "State Recv-Q Send-Q Local Address:Port Peer Address:Port\nLISTEN 0 128 0.0.0.0:%s 0.0.0.0:*\n" "$(cat "${SS_LISTEN_FILE}")"'
make_mock_bin systemctl '
if [[ "${1:-}" == "is-enabled" || "${1:-}" == "is-active" ]]; then
  [[ "${2:-}" == "ssh.socket" ]] && exit 3
  exit 0
fi
if [[ "${1:-}" == "restart" && "${2:-}" == "ssh" ]]; then
  echo "restart ssh" >> "${CALLS_LOG}"
  if [[ -f "${HARD}" ]]; then
    p="$(awk "/^Port /{print \$2}" "${HARD}")"
    [[ -n "${p}" ]] && printf "%s\n" "${p}" > "${SS_LISTEN_FILE}"
  else
    printf "22\n" > "${SS_LISTEN_FILE}"
  fi
fi
exit 0'
make_mock_bin ufw '
echo "ufw $*" >> "${CALLS_LOG}"
st="$(cat "${UFW_STATE_DIR}/status")"
case "${1:-}" in
  status)
    printf "Status: %s\n" "${st}"
    if [[ "${2:-}" == "verbose" ]]; then
      printf "Default: deny (incoming), allow (outgoing), disabled (routed)\n"
      cat "${UFW_STATE_DIR}/rules"
    elif [[ "${2:-}" == "numbered" ]]; then
      i=1; while IFS= read -r r; do [[ -n "${r}" ]] && { printf "[ %d] %s\n" "${i}" "${r}"; i=$((i+1)); }; done < "${UFW_STATE_DIR}/rules"
    fi ;;
  show) [[ "${2:-}" == "added" ]] && cat "${UFW_STATE_DIR}/rules" ;;
esac
exit 0'

# ============ US-18: 公钥查看与删除展示 SHA256 指纹、类型与注释 ============
ADMIN_USER="alice"
AK_ALICE="${FAKE_HOME}/alice/.ssh/authorized_keys"
K1="ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIAliceKey1 alice@pc"
K2="ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIAliceKey2 alice@lap"
printf '%s\n# personal note\n%s\n' "${K1}" "${K2}" > "${AK_ALICE}"

assert_eq "$(_ak_format_line "${K1}")" "256 SHA256:AliceFP1111111111 alice@pc (ED25519)" "US-18 _ak_format_line 展示指纹/注释/类型"
assert_eq "$(_ak_format_line "# personal note")" "# personal note" "US-18 注释行原样保留"

run_cap act user_do_show_keys
assert_eq "${CAP_RC}" "0" "US-18 user_do_show_keys 返回 0"
assert_contains_all "${CAP_OUT}" "US-18 show_keys" "SHA256:AliceFP1111111111" "alice@pc" "(ED25519)" "# personal note"

run_cap act user_do_key_del <<< $'1\nn\n'
assert_eq "${CAP_RC}" "0" "US-18 user_do_key_del 展示指纹后取消返回 0"
assert_contains_all "${CAP_OUT}" "US-18 key_del" "SHA256:AliceFP1111111111" "将删除：256 SHA256:AliceFP1111111111 alice@pc (ED25519)"

printf 'fail\n' > "${KEYGEN_MODE}"
deg="$(_ak_format_line "${K1}")"
assert_contains_all "${deg}" "US-18 fallback" "ssh-ed25519" "..."
printf 'ok\n' > "${KEYGEN_MODE}"

# ============ US-19: 删除末把公钥防锁死硬拦截 ============
printf '%s\n# keep comment\n' "${K1}" > "${AK_ALICE}"
run_cap act user_do_key_del <<< $'1\n'
assert_eq "${CAP_RC}" "1" "US-19 删除唯一有效公钥硬拦截返回 1"
assert_contains "${CAP_OUT}" "硬拦截" "US-19 硬拦截提示"
assert_rc 0 grep -qxF "${K1}" "${AK_ALICE}"

# 允许删除注释行
run_cap act user_do_key_del <<< $'2\ny\n'
assert_eq "${CAP_RC}" "0" "US-19 仅剩 1 把有效公钥时仍允许删除注释行"
assert_rc 0 grep -qxF "${K1}" "${AK_ALICE}"
assert_rc 1 grep -qxF "# keep comment" "${AK_ALICE}"

# 两把公钥时允许删除其中一把
printf '%s\n%s\n' "${K1}" "${K2}" > "${AK_ALICE}"
run_cap act user_do_key_del <<< $'1\ny\n'
assert_eq "${CAP_RC}" "0" "US-19 存在 2 把有效公钥时允许删除 1 把"
assert_eq "$(ak_count)" "1" "US-19 删除后剩余 1 把"

# passwordauthentication=yes 时允许删除末把公钥
sed 's/passwordauthentication no/passwordauthentication yes/' "${STATE_DIR}/sshd_t.txt" > "${STATE_DIR}/sshd_t.tmp"
mv "${STATE_DIR}/sshd_t.tmp" "${STATE_DIR}/sshd_t.txt"
run_cap act user_do_key_del <<< $'1\ny\n'
assert_eq "${CAP_RC}" "0" "US-19 未禁密码时允许删除最后一把公钥"
sed 's/passwordauthentication yes/passwordauthentication no/' "${STATE_DIR}/sshd_t.txt" > "${STATE_DIR}/sshd_t.tmp"
mv "${STATE_DIR}/sshd_t.tmp" "${STATE_DIR}/sshd_t.txt"

# ============ US-20: 手动粘贴公钥自动去重 ============
printf '%s\n' "${K1}" > "${AK_ALICE}"
rm -rf -- "${BK_ROOT}"
run_cap act user_do_key_add_manual <<< "${K1}"$'\n'"${K1}"$'\n\n'
assert_eq "${CAP_RC}" "0" "US-20 全部重复返回 0"
assert_contains_all "${CAP_OUT}" "US-20 all dup" "跳过重复 2 把" "未改动文件"
assert_eq "$(ak_count)" "1" "US-20 全部重复未增加行数"

run_cap act user_do_key_add_manual <<< "${K1}"$'\n'"${K2}"$'\n'"${K2}"$'\n\n'
assert_eq "${CAP_RC}" "0" "US-20 混合新增与批内重复返回 0"
assert_contains_all "${CAP_OUT}" "US-20 mixed" "已追加 1 个公钥" "跳过重复 2 把"
assert_eq "$(ak_count)" "2" "US-20 去重后共 2 把"

# ============ US-21: sudoers 原子预检写入 ============
ADMIN_USER="bob"
rm -f -- "${SUDOERS_D_DIR}/bob"
: > "${CALLS_LOG}"
: > "${AUDIT_LOG}"
printf 'fail_cf\n' > "${VISUDO_MODE}"
run_cap act user_do_sudo --enable < /dev/null
assert_eq "${CAP_RC}" "1" "US-21 visudo -cf 失败返回 1"
assert_contains "${CAP_OUT}" "visudo -cf" "US-21 提示预检失败"
assert_true "US-21 预检失败不写目标文件" test ! -e "${SUDOERS_D_DIR}/bob"
assert_eq "$(find "${SUDOERS_D_DIR}" -name '.bob.tmp.*' | wc -l | tr -d ' ')" "0" "US-21 预检失败已清理临时文件"
assert_rc 0 grep -q "visudo -cf " "${CALLS_LOG}"
assert_rc 0 grep -q "visudo_precheck_failed" "${AUDIT_LOG}"

# 预检通过后写入并校验，若已有旧文件且 visudo -c 失败则回滚旧内容
SUDO_FORCE_NO="${TEST_TMP}/sudo_force_no"
export SUDO_FORCE_NO
make_mock_bin sudo '
if [[ "${1:-}" == "-l" && "${2:-}" == "-U" ]]; then
  u="${3:-}"
  [[ -f "${SUDO_FORCE_NO}" ]] && { echo "    (ALL : ALL) ALL"; exit 0; }
  [[ -f "${SUDOERS_D_DIR}/${u}" ]] && { echo "    (ALL) NOPASSWD: ALL"; exit 0; }
  st="$(awk -F: -v u="${u}" '\''$1==u{print $2}'\'' "${STATE_DIR}/sudo_nopw")"
  [[ "${st}" == "yes" ]] && { echo "    (ALL) NOPASSWD: ALL"; exit 0; }
  echo "    (ALL : ALL) ALL"; exit 0
fi'
printf 'bob ALL=(ALL) NOPASSWD: /usr/bin/id\n' > "${SUDOERS_D_DIR}/bob"
: > "${SUDO_FORCE_NO}"
printf 'fail_c\n' > "${VISUDO_MODE}"
: > "${AUDIT_LOG}"
run_cap act user_do_sudo --enable < /dev/null
assert_eq "${CAP_RC}" "1" "US-21 已有旧文件时 visudo -c 失败返回 1"
assert_rc 0 grep -qxF "bob ALL=(ALL) NOPASSWD: /usr/bin/id" "${SUDOERS_D_DIR}/bob"
assert_eq "$(find "${SUDOERS_D_DIR}" -name '.bob.*' | wc -l | tr -d ' ')" "0" "US-21 回滚后无临时/快照文件残留"
assert_rc 0 grep -q "visudo_postcheck_failed" "${AUDIT_LOG}"
rm -f -- "${SUDO_FORCE_NO}"

# 新建文件时 visudo -c 后置失败则删除新文件
rm -f -- "${SUDOERS_D_DIR}/bob"
: > "${AUDIT_LOG}"
run_cap act user_do_sudo --enable < /dev/null
assert_eq "${CAP_RC}" "1" "US-21 新文件 visudo -c 后置失败返回 1"
assert_true "US-21 后置失败删除新文件" test ! -e "${SUDOERS_D_DIR}/bob"
assert_rc 0 grep -q "visudo_postcheck_failed" "${AUDIT_LOG}"

printf 'ok\n' > "${VISUDO_MODE}"
: > "${CALLS_LOG}"
run_cap act user_do_sudo --enable < /dev/null
assert_eq "${CAP_RC}" "0" "US-21 正常原子写入返回 0"
assert_rc 0 test -f "${SUDOERS_D_DIR}/bob"
assert_rc 0 grep -q "visudo -cf " "${CALLS_LOG}"
assert_rc 0 grep -q "visudo -c$" "${CALLS_LOG}"

# ============ US-22: 删户前定时任务/服务检查与 AllowUsers 清理衔接 ============
printf '0 3 * * * /usr/local/bin/backup.sh\n' > "${CRONTAB_FILE}"
printf '15 4 * * * bob /usr/local/bin/job.sh\n' > "${CRON_D_DIR}/bob-job"
printf '[Service]\nUser=bob\nExecStart=/usr/bin/sleep 10\n' > "${SYSTEMD_UNIT_DIR}/bob-worker.service"
sed 's/allowusers root alice/allowusers alice bob/' "${STATE_DIR}/sshd_t.txt" > "${STATE_DIR}/sshd_t.tmp"
mv "${STATE_DIR}/sshd_t.tmp" "${STATE_DIR}/sshd_t.txt"
# 验证警告输出后拼错用户名取消
: > "${CALLS_LOG}"
run_cap act user_do_delete <<< $'2\nwrong\n'
assert_eq "${CAP_RC}" "0" "US-22 取消删除返回 0"
assert_contains_all "${CAP_OUT}" "US-22 warnings" "个人 crontab" "bob-job" "bob-worker.service"
assert_rc 1 grep -q "deluser" "${CALLS_LOG}"

# 选 y 立即重新应用 SSH 加固清理 AllowUsers（切换 sshd dynamic 模式）
printf 'dynamic\n' > "${SSHD_MODE}"
printf '22222/tcp ALLOW IN Anywhere\n' > "${UFW_STATE_DIR}/rules"
printf '22222\n' > "${SS_LISTEN_FILE}"
# shellcheck disable=SC2034
ADMIN_USER="alice"
printf 'Port 22222\nPermitRootLogin no\nPasswordAuthentication no\nKbdInteractiveAuthentication no\nPubkeyAuthentication yes\nPermitEmptyPasswords no\nX11Forwarding no\nClientAliveInterval 300\nClientAliveCountMax 2\nAllowUsers alice bob\nMaxAuthTries 3\n' > "${HARD}"
: > "${CALLS_LOG}"
# 输入：选2(bob) | 拼写 bob | 删主目录 n | 立即重跑 SSH 加固 y | 闸门一 y | 闸门二 y
run_cap act user_do_delete <<< $'2\nbob\nn\ny\ny\ny\n'
assert_eq "${CAP_RC}" "0" "US-22 删除 bob 并立即清理 AllowUsers 返回 0"
assert_rc 0 grep -qxF "deluser bob" "${CALLS_LOG}"
assert_rc 0 grep -qxF "AllowUsers alice" "${HARD}"

# ============ US-23 & US-26: 闸门二就地回滚 + 加固模板收紧保活 ============
# US-26: 覆盖 x11forwarding=yes 应拦截还原
printf 'dynamic\n' > "${SSHD_MODE}"
printf '22/tcp ALLOW IN Anywhere\n23456/tcp ALLOW IN Anywhere\n' > "${UFW_STATE_DIR}/rules"
printf '22\n' > "${SS_LISTEN_FILE}"
rm -f -- "${HARD}"
printf 'x11forwarding=yes\n' > "${SSHD_OVERRIDE_FILE}"
run_cap act ssh_harden 23456
assert_eq "${CAP_RC}" "1" "US-26 x11forwarding=yes 时 ssh_harden 拦截返回 1"
assert_contains "${CAP_OUT}" "X11Forwarding=yes" "US-26 提示 X11Forwarding=yes"
assert_true "US-26 未达标已还原 HARD" test ! -e "${HARD}"

printf 'clientaliveinterval=0\n' > "${SSHD_OVERRIDE_FILE}"
run_cap act ssh_harden 23456
assert_eq "${CAP_RC}" "1" "US-26 clientaliveinterval=0 时 ssh_harden 拦截返回 1"
assert_contains "${CAP_OUT}" "ClientAliveInterval=0" "US-26 提示 ClientAliveInterval=0"
: > "${SSHD_OVERRIDE_FILE}"

# US-23: 拒绝就地回滚 -> 输出人工恢复指引并返回 1
printf '22000/tcp ALLOW IN Anywhere\n23456/tcp ALLOW IN Anywhere\n' > "${UFW_STATE_DIR}/rules"
printf '22000\n' > "${SS_LISTEN_FILE}"
printf 'Port 22000\nPermitRootLogin no\nPasswordAuthentication no\nKbdInteractiveAuthentication no\nPubkeyAuthentication yes\nAllowUsers alice\nMaxAuthTries 3\n' > "${HARD}"
: > "${AUDIT_LOG}"
run_cap act ssh_harden 23456 <<< $'y\nn\nn\n'
assert_eq "${CAP_RC}" "1" "US-23 拒绝回滚返回 1"
assert_contains_all "${CAP_OUT}" "US-23 decline" "未执行就地回滚" "${BK_ROOT}/"
assert_rc 0 grep -qxF "Port 23456" "${HARD}"

# US-23: 已有旧 01-hardening.conf (Port 22000) -> 迁移到 23456 -> 闸门二 n -> 回滚 y
printf '22000/tcp ALLOW IN Anywhere\n23456/tcp ALLOW IN Anywhere\n' > "${UFW_STATE_DIR}/rules"
printf '22000\n' > "${SS_LISTEN_FILE}"
printf 'Port 22000\nPermitRootLogin no\nPasswordAuthentication no\nKbdInteractiveAuthentication no\nPubkeyAuthentication yes\nAllowUsers alice\nMaxAuthTries 3\n' > "${HARD}"
: > "${AUDIT_LOG}"
run_cap act ssh_harden 23456 <<< $'y\nn\ny\n'
assert_eq "${CAP_RC}" "1" "US-23 回滚后仍返回 1"
assert_contains "${CAP_OUT}" "已完成就地回滚" "US-23 输出就地回滚成功"
assert_rc 0 grep -qxF "Port 22000" "${HARD}"
assert_eq "$(cat "${SS_LISTEN_FILE}")" "22000" "US-23 ss 监听恢复原端口 22000"
assert_rc 0 grep -q "gate2_inplace_rollback" "${AUDIT_LOG}"

# US-26: 正常加固写入全部 4 项新指令 & fw_do_show_sshd 展示
printf '22\n' > "${SS_LISTEN_FILE}"
printf '22/tcp ALLOW IN Anywhere\n23456/tcp ALLOW IN Anywhere\n' > "${UFW_STATE_DIR}/rules"
rm -f -- "${HARD}"
run_cap act ssh_harden 23456 <<< $'y\ny\n'
assert_eq "${CAP_RC}" "0" "US-26 正常加固返回 0"
for dir_line in "PermitEmptyPasswords no" "X11Forwarding no" "ClientAliveInterval 300" "ClientAliveCountMax 2"; do
  assert_rc 0 grep -qxF "${dir_line}" "${HARD}"
done
run_cap act fw_do_show_sshd
assert_contains_all "${CAP_OUT}" "US-26 fw_do_show_sshd" "permitemptypasswords no" "x11forwarding no" "clientaliveinterval 300" "clientalivecountmax 2"

# ============ US-25: 扩展 drop-in 冲突扫描 ============
cat > "${SSHD_D}/00-pre.conf" <<'EOF'
# PasswordAuthentication yes
Port 2222
PermitRootLogin yes
AllowUsers root
PermitEmptyPasswords yes
X11Forwarding yes
ClientAliveInterval 0
ClientAliveCountMax 9
EOF
printf '  X11Forwarding yes\n' > "${SSHD_D}/99-post.conf"
run_cap do_scan_dropins
assert_contains_all "${CAP_OUT}" "US-25 pre" "00-pre.conf" "排序在 01- 之前" "Port" "PermitRootLogin" "AllowUsers" "PermitEmptyPasswords" "X11Forwarding" "ClientAliveInterval" "ClientAliveCountMax"
assert_not_contains "${CAP_OUT}" "PasswordAuthentication" "US-25 忽略注释行指令"
assert_contains_all "${CAP_OUT}" "US-25 post" "99-post.conf" "被 01- 压住"
rm -f -- "${SSHD_D}/00-pre.conf" "${SSHD_D}/99-post.conf"

# ============ US-27: UFW 动作选择、备注校验与 inactive 带备注匹配 ============
assert_rc 0 v_ufw_comment_opt ""
assert_rc 0 v_ufw_comment_opt "SSH rate limit 限速"
assert_rc 1 v_ufw_comment_opt "$(printf 'a%.0s' {1..65})"
assert_rc 1 v_ufw_comment_opt "bad'quote"
assert_rc 1 v_ufw_comment_opt 'bad"quote'
assert_rc 1 v_ufw_comment_opt 'bad\slash'

: > "${CALLS_LOG}"
: > "${AUDIT_LOG}"
# 动作 2(limit) | 协议 1(tcp) | 端口 22222 | 限来源 n | 备注 SSH limit
run_cap act fw_do_allow <<< $'2\n1\n22222\nn\nSSH limit\n'
assert_eq "${CAP_RC}" "0" "US-27 limit 带备注返回 0"
assert_rc 0 grep -qxF "ufw limit 22222/tcp comment SSH limit" "${CALLS_LOG}"
assert_rc 0 grep -q "action=ufw_limit" "${AUDIT_LOG}"

: > "${CALLS_LOG}"
# 动作 3(deny) | 协议 2(udp) | 端口 5353 | 限来源 y | 10.0.0.0/8 | 备注 block mdns
run_cap act fw_do_allow <<< $'3\n2\n5353\ny\n10.0.0.0/8\nblock mdns\n'
assert_eq "${CAP_RC}" "0" "US-27 deny 限来源带备注返回 0"
assert_rc 0 grep -qxF "ufw deny from 10.0.0.0/8 to any port 5353 proto udp comment block mdns" "${CALLS_LOG}"

printf 'inactive\n' > "${UFW_STATE_DIR}/status"
printf "ufw limit 22222/tcp comment 'SSH limit'\nufw allow from 1.2.3.4 to any port 23456 proto tcp comment 'office'\n" > "${UFW_STATE_DIR}/rules"
fw_refresh
assert_rc 0 fw_has_rule "22222/tcp"
assert_rc 0 fw_has_rule "23456/tcp"
assert_rc 1 fw_has_rule "9999/tcp"

# ============ US-28: _ufw_rule_matches_ssh_port 与删规则高危闸门 ============
assert_rc 0 _ufw_rule_matches_ssh_port "22/tcp                     ALLOW IN    Anywhere" "22"
assert_rc 0 _ufw_rule_matches_ssh_port "22/tcp (v6)                ALLOW IN    Anywhere (v6)" "22"
assert_rc 0 _ufw_rule_matches_ssh_port "22                         ALLOW IN    Anywhere" "22"
assert_rc 0 _ufw_rule_matches_ssh_port "22                         LIMIT IN    1.2.3.4" "22"
assert_rc 0 _ufw_rule_matches_ssh_port "22 (v6)                    LIMIT IN    Anywhere (v6)" "22"
assert_rc 0 _ufw_rule_matches_ssh_port "22/tcp                     ALLOW       Anywhere" "22"
assert_rc 1 _ufw_rule_matches_ssh_port "2222/tcp                   ALLOW IN    Anywhere" "22"
assert_rc 1 _ufw_rule_matches_ssh_port "22/udp                     ALLOW IN    Anywhere" "22"
assert_rc 1 _ufw_rule_matches_ssh_port "80/tcp                     ALLOW IN    Anywhere" "22"
assert_rc 1 _ufw_rule_matches_ssh_port "22/tcp                     ALLOW OUT   Anywhere" "22"
assert_rc 1 _ufw_rule_matches_ssh_port "22/tcp                     DENY IN     1.2.3.4" "22"

printf 'active\n' > "${UFW_STATE_DIR}/status"
printf '23456 LIMIT IN Anywhere\n' > "${UFW_STATE_DIR}/rules"
run_cap act fw_do_delete <<< $'1\nn\n'
assert_eq "${CAP_RC}" "0" "US-28 删 SSH 规则取消返回 0"
assert_contains_all "${CAP_OUT}" "US-28 gate" "高危闸门" "高危删除当前 SSH 防火墙规则"

# ============ US-32 ~ US-35: Swap 两阶段替换、防 OOM、原子 swappiness 与 zram ============
SWAP_FILE="${TEST_TMP}/swapfile"
printf 'dummy' > "${SWAP_FILE}"
cat > "${SWAP_PROC_SWAPS}" <<EOF
Filename				Type		Size	Used	Priority
${SWAP_FILE}				file		4194304	0	-2
/dev/zram0				partition	1048576	0	100
EOF
printf 'MemTotal:       4096000 kB\nMemAvailable:   2048000 kB\n' > "${MEMINFO_FILE}"

make_mock_bin free '
printf "              total        used        free      shared  buff/cache   available\n"
printf "Mem:           4.0G        1.0G        2.0G        0.0G        1.0G        2.0G\n"
printf "Swap:          4.0G        0.0G        4.0G\n"'
make_mock_bin findmnt '[[ "${1:-}" == "-n" ]] && { cat "${FINDMNT_FS}"; exit 0; }; exit 0'
make_mock_bin df '
if [[ "${1:-}" == "-BM" ]]; then
  printf "Avail\n%sM\n" "$(cat "${DF_AVAIL_MB}")"
elif [[ "${1:-}" == "-P" ]]; then
  printf "Filesystem 1024-blocks Used Available Capacity Mounted on\n/dev/vda1 10000 5000 5000 50%% /\n"
else
  printf "Filesystem Size Used Avail Use%% Mounted on\n/dev/vda1 20G 19G 1G 95%% /\n"
fi'
make_mock_bin sysctl 'echo "sysctl $*" >> "${CALLS_LOG}"; [[ "${1:-}" == "-n" ]] && echo "60"; exit 0'
make_mock_bin swapoff 'echo "swapoff $*" >> "${CALLS_LOG}"; exit 0'
make_mock_bin swapon '[[ "${1:-}" == "--show" ]] && echo "${SWAP_FILE} file 4G 0B -2"; echo "swapon $*" >> "${CALLS_LOG}"; exit 0'
make_mock_bin fallocate 'echo "fallocate $*" >> "${CALLS_LOG}"; : > "${@: -1}"; exit 0'
make_mock_bin mkswap 'echo "mkswap $*" >> "${CALLS_LOG}"; exit 0'

# US-35: zram 探测与展示
assert_eq "$(swap_zram_devices)" "/dev/zram0" "US-35 识别 /dev/zram0"
run_cap swap_do_status
assert_contains_all "${CAP_OUT}" "US-35 status" "/dev/zram0" "zram 压缩内存"
run_cap swap_menu <<< $'0\n'
assert_contains_all "${CAP_OUT}" "US-35 menu" "zram" "/dev/zram0"

# US-34: swappiness 原子写入、备份与保留其他配置
rm -rf -- "${BK_ROOT}"
printf 'net.core.somaxconn = 1024\nvm.swappiness = 60\n' > "${SWAP_SYSCTL_CONF}"
: > "${CALLS_LOG}"
: > "${AUDIT_LOG}"
run_cap _swap_subshell swap_write_swappiness 10
assert_eq "${CAP_RC}" "0" "US-34 swap_write_swappiness 返回 0"
assert_rc 0 grep -qxF "net.core.somaxconn = 1024" "${SWAP_SYSCTL_CONF}"
assert_rc 0 grep -qxF "vm.swappiness = 10" "${SWAP_SYSCTL_CONF}"
assert_backup_has "${BK_ROOT}" 99-swappiness.conf "" "US-34 写入前备份 99-swappiness.conf"
assert_rc 0 grep -q "action=write_file" "${AUDIT_LOG}"

# US-32: 两阶段替换——最终确认选 n，旧 swap 完好无损
: > "${CALLS_LOG}"
# 进替换 y | 选2(2G) | 路径 SWAP_FILE | 空间警告(5120-2048=3072>=2048不问) | 调swappiness n | 最终确认 n
run_cap _swap_subshell swap_do_create <<< $'y\n2\n'"${SWAP_FILE}"$'\nn\nn\n'
assert_eq "${CAP_RC}" "0" "US-32 最终取消返回 0"
assert_rc 1 grep -q "swapoff" "${CALLS_LOG}"
assert_true "US-32 取消后旧 swap 文件未被删除" test -f "${SWAP_FILE}"

# US-32: 目标路径已存在且不在待替换 active 列表中 -> 仍拒绝覆盖且不删旧 swap
OTHER_SWAP="${TEST_TMP}/other_swap"
printf 'keep' > "${OTHER_SWAP}"
: > "${CALLS_LOG}"
run_cap _swap_subshell swap_do_create <<< $'y\n2\n'"${OTHER_SWAP}"$'\n'"${SWAP_FILE}"$'\nn\nn\n'
assert_eq "${CAP_RC}" "0" "US-32 非 active 冲突路径重问后取消返回 0"
assert_contains "${CAP_OUT}" "文件已存在: ${OTHER_SWAP}" "US-32 拒绝覆盖非 active 已存在文件"
assert_rc 1 grep -q "swapoff" "${CALLS_LOG}"

# US-32: btrfs 拦截在第一阶段——绝不删除旧 swap
printf 'btrfs\n' > "${FINDMNT_FS}"
: > "${CALLS_LOG}"
run_cap _swap_subshell swap_do_create <<< $'y\n2\n'"${SWAP_FILE}"$'\n'
assert_eq "${CAP_RC}" "1" "US-32 btrfs 拦截返回 1"
assert_rc 1 grep -q "swapoff" "${CALLS_LOG}"
assert_true "US-32 btrfs 中止后旧 swap 文件完好无损" test -f "${SWAP_FILE}"
printf 'ext4\n' > "${FINDMNT_FS}"

# US-33: 低内存 OOM 风险预警——拒绝停用时中止且不调 swapoff
cat > "${SWAP_PROC_SWAPS}" <<EOF
Filename				Type		Size	Used	Priority
${SWAP_FILE}				file		4194304	921600	-2
EOF
printf 'MemTotal:       2048000 kB\nMemAvailable:   512000 kB\n' > "${MEMINFO_FILE}"
: > "${CALLS_LOG}"
run_cap _swap_subshell _swap_check_oom_risk "${SWAP_FILE}" <<< $'n\n'
assert_eq "${CAP_RC}" "1" "US-33 低内存 OOM 拒停返回 1"
assert_contains_all "${CAP_OUT}" "US-33 gate" "高危闸门" "OOM Killer"

# swap_do_delete 接入 OOM 拦截
run_cap _swap_subshell swap_do_delete <<< $'y\nn\n'
assert_rc 1 grep -q "swapoff" "${CALLS_LOG}"

# swap_do_create 第二阶段接入 OOM 拦截——拒停不删旧不建新
run_cap _swap_subshell swap_do_create <<< $'y\n2\n'"${SWAP_FILE}"$'\nn\ny\nn\n'
assert_eq "${CAP_RC}" "1" "US-33 替换阶段二 OOM 拒停返回 1"
assert_rc 1 grep -q "swapoff" "${CALLS_LOG}"
assert_true "US-33 OOM 拒停后旧 swap 文件仍存在" test -f "${SWAP_FILE}"

# US-32: 充足可用内存 + 剩余 1024M + 回收 4096M -> 同路径 2048M 替换成功
printf 'MemTotal:       4096000 kB\nMemAvailable:   2048000 kB\n' > "${MEMINFO_FILE}"
: > "${CALLS_LOG}"
run_cap _swap_subshell swap_do_create <<< $'y\n2\n'"${SWAP_FILE}"$'\nn\ny\n'
assert_eq "${CAP_RC}" "0" "US-32 计入同分区待释放空间后替换成功"
assert_contains "${CAP_OUT}" "有效可用 5120M" "US-32 输出有效可用空间计算"
assert_rc 0 grep -q "swapoff ${SWAP_FILE}" "${CALLS_LOG}"
assert_rc 0 grep -q "fallocate -l 2048M ${SWAP_FILE}" "${CALLS_LOG}"

# US-33: 安全余量充足不弹闸门
cat > "${SWAP_PROC_SWAPS}" <<EOF
Filename				Type		Size	Used	Priority
${SWAP_FILE}				file		4194304	102400	-2
EOF
run_cap _swap_subshell _swap_check_oom_risk "${SWAP_FILE}"
assert_eq "${CAP_RC}" "0" "US-33 充足安全余量直接放行"
assert_not_contains "${CAP_OUT}" "OOM Killer" "US-33 充足余量不弹 OOM 闸门"

finish_test_file "test_safety_ssh_ufw_swap"
