#!/usr/bin/env bash
set -uo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=tests/lib/mock_env.sh
source "${REPO_ROOT}/tests/lib/mock_env.sh"

setup_test_env
load_script_functions "${REPO_ROOT}/00-tui.sh"

# ============ 公共状态与隔离路径 ============
SSHD_CFG="${TEST_TMP}/etc/ssh/sshd_config"
SSHD_D="${TEST_TMP}/etc/ssh/sshd_config.d"
HARD="${SSHD_D}/01-hardening.conf"
UA_FILE="${TEST_TMP}/etc/apt/apt.conf.d/20auto-upgrades"
JAIL="${TEST_TMP}/etc/fail2ban/jail.local"
HOSTS_FILE="${TEST_TMP}/etc/hosts"
REPORT="${TEST_TMP}/root/vps-init-report.md"
HOME_ALICE="${TEST_TMP}/home/alice"
HOME_DEPLOY="${TEST_TMP}/home/deploy"
mkdir -p "$(dirname "${SSHD_CFG}")" "${SSHD_D}" "$(dirname "${UA_FILE}")" "$(dirname "${JAIL}")" \
         "$(dirname "${REPORT}")" "${HOME_ALICE}/.ssh" "${HOME_DEPLOY}/.ssh"

cat > "${SSHD_CFG}" <<EOF
Include ${SSHD_D}/*.conf
EOF
cat > "${HOSTS_FILE}" <<'EOF'
127.0.0.1 localhost
127.0.1.1 vps-test
EOF

UFW_STATE_DIR="${TEST_TMP}/ufw_state"
mkdir -p "${UFW_STATE_DIR}"
printf 'inactive\n' > "${UFW_STATE_DIR}/status"
: > "${UFW_STATE_DIR}/rules"
SS_LISTEN_FILE="${TEST_TMP}/ss_listen_port"
printf '22\n' > "${SS_LISTEN_FILE}"
SSHD_OVERRIDE_FILE="${TEST_TMP}/sshd_override"
: > "${SSHD_OVERRIDE_FILE}"
SSHD_EXTRA_AU_FILE="${TEST_TMP}/sshd_extra_au"
: > "${SSHD_EXTRA_AU_FILE}"
SSH_RESTART_LOG="${TEST_TMP}/ssh_restart.log"
: > "${SSH_RESTART_LOG}"
ALICE_PW_STATE="${TEST_TMP}/alice_pw_state"
printf 'P\n' > "${ALICE_PW_STATE}"
ALICE_SUDO_OUT="${TEST_TMP}/alice_sudo_out"
printf '    (ALL : ALL) NOPASSWD: ALL\n' > "${ALICE_SUDO_OUT}"

export TEST_TMP SSHD_CFG SSHD_D HARD UFW_STATE_DIR SS_LISTEN_FILE SSHD_OVERRIDE_FILE \
       SSHD_EXTRA_AU_FILE SSH_RESTART_LOG ALICE_PW_STATE ALICE_SUDO_OUT HOME_ALICE HOME_DEPLOY

make_mock_bin sshd '
if [[ "${1:-}" == "-t" ]]; then
  exit 0
fi
if [[ "${1:-}" == "-T" ]]; then
  port="22"
  root_l="yes"
  pwd_a="yes"
  pub_a="yes"
  max_t="6"
  au=""
  if [[ -f "${HARD}" ]]; then
    while IFS= read -r line; do
      case "${line}" in
        Port\ *) port="${line#Port }" ;;
        PermitRootLogin\ *) root_l="${line#PermitRootLogin }" ;;
        PasswordAuthentication\ *) pwd_a="${line#PasswordAuthentication }" ;;
        PubkeyAuthentication\ *) pub_a="${line#PubkeyAuthentication }" ;;
        AllowUsers\ *) au="${line#AllowUsers }" ;;
        MaxAuthTries\ *) max_t="${line#MaxAuthTries }" ;;
      esac
    done < "${HARD}"
  fi
  if [[ -s "${SSHD_OVERRIDE_FILE}" ]]; then
    while IFS= read -r ov; do
      case "${ov}" in
        passwordauthentication=*) pwd_a="${ov#passwordauthentication=}" ;;
        permitrootlogin=*) root_l="${ov#permitrootlogin=}" ;;
      esac
    done < "${SSHD_OVERRIDE_FILE}"
  fi
  if [[ -z "${au}" && -s "${SSHD_EXTRA_AU_FILE}" ]]; then
    au="$(cat "${SSHD_EXTRA_AU_FILE}")"
  fi
  printf "port %s\npermitrootlogin %s\npasswordauthentication %s\npubkeyauthentication %s\nmaxauthtries %s\n" \
    "${port}" "${root_l}" "${pwd_a}" "${pub_a}" "${max_t}"
  if [[ -n "${au}" ]]; then
    printf "allowusers %s\n" "${au}"
  fi
  exit 0
fi
exit 0
'

make_mock_bin ss '
p="$(cat "${SS_LISTEN_FILE}")"
printf "State Recv-Q Send-Q Local Address:Port Peer Address:Port\nLISTEN 0 128 0.0.0.0:%s 0.0.0.0:*\n" "${p}"
'

make_mock_bin ufw '
st="$(cat "${UFW_STATE_DIR}/status")"
case "${1:-}" in
  default) exit 0 ;;
  --force)
    if [[ "${2:-}" == "enable" ]]; then
      printf "active\n" > "${UFW_STATE_DIR}/status"
    fi
    exit 0
    ;;
  allow)
    rule="${2:-}"
    if ! grep -qxF "${rule}" "${UFW_STATE_DIR}/rules" 2>/dev/null; then
      printf "%s\n" "${rule}" >> "${UFW_STATE_DIR}/rules"
    fi
    exit 0
    ;;
  delete)
    if [[ "${2:-}" == "allow" ]]; then
      rule="${3:-}"
      grep -vxF "${rule}" "${UFW_STATE_DIR}/rules" > "${UFW_STATE_DIR}/rules.tmp" || true
      mv -f "${UFW_STATE_DIR}/rules.tmp" "${UFW_STATE_DIR}/rules"
    fi
    exit 0
    ;;
  status)
    printf "Status: %s\n" "${st}"
    if [[ "${2:-}" == "verbose" && "${st}" == "active" ]]; then
      printf "Default: deny (incoming), allow (outgoing), disabled (routed)\n"
      while IFS= read -r r; do
        [[ -n "${r}" ]] && printf "%s ALLOW IN Anywhere\n" "${r}"
      done < "${UFW_STATE_DIR}/rules"
    elif [[ "${2:-}" == "numbered" && "${st}" == "active" ]]; then
      i=1
      while IFS= read -r r; do
        [[ -n "${r}" ]] && { printf "[ %d] %s ALLOW IN Anywhere\n" "${i}" "${r}"; i=$((i+1)); }
      done < "${UFW_STATE_DIR}/rules"
    fi
    exit 0
    ;;
  show)
    if [[ "${2:-}" == "added" ]]; then
      while IFS= read -r r; do
        [[ -n "${r}" ]] && printf "ufw allow %s\n" "${r}"
      done < "${UFW_STATE_DIR}/rules"
    fi
    exit 0
    ;;
esac
exit 0
'

make_mock_bin systemctl '
case "${1:-}" in
  is-enabled|is-active)
    if [[ "${2:-}" == "ssh.socket" ]]; then
      exit 3
    fi
    if [[ "${2:-}" == "fail2ban" ]]; then
      echo "active"
      exit 0
    fi
    exit 0
    ;;
  restart)
    if [[ "${2:-}" == "ssh" ]]; then
      echo "restart ssh" >> "${SSH_RESTART_LOG}"
      if [[ -f "${HARD}" ]]; then
        p="$(awk "/^Port /{print \$2}" "${HARD}")"
        [[ -n "${p}" ]] && printf "%s\n" "${p}" > "${SS_LISTEN_FILE}"
      fi
    fi
    exit 0
    ;;
  enable) exit 0 ;;
esac
exit 0
'

make_mock_bin getent '
if [[ "${1:-}" == "passwd" && "${2:-}" == "alice" ]]; then
  echo "alice:x:1000:1000::${HOME_ALICE}:/bin/bash"
  exit 0
fi
if [[ "${1:-}" == "passwd" && "${2:-}" == "deploy" ]]; then
  echo "deploy:x:1001:1001::${HOME_DEPLOY}:/bin/bash"
  exit 0
fi
if [[ "${1:-}" == "passwd" && -z "${2:-}" ]]; then
  echo "root:x:0:0::/root:/bin/bash"
  echo "alice:x:1000:1000::${HOME_ALICE}:/bin/bash"
  echo "deploy:x:1001:1001::${HOME_DEPLOY}:/bin/bash"
  exit 0
fi
exit 2
'

make_mock_bin id '
if [[ "${1:-}" == "-u" ]]; then
  case "${2:-}" in
    root)   echo "0"; exit 0 ;;
    alice)  echo "1000"; exit 0 ;;
    deploy) echo "1001"; exit 0 ;;
    *)      exit 1 ;;
  esac
fi
if [[ "${1:-}" == "-g" ]]; then
  echo "1000"; exit 0
fi
if [[ "${1:-}" == "-nG" ]]; then
  echo "${2:-alice} sudo"; exit 0
fi
exit 0
'

make_mock_bin passwd '
if [[ "${1:-}" == "-S" && "${2:-}" == "alice" ]]; then
  printf "alice %s 01/01/2026 0 99999 7 -1\n" "$(cat "${ALICE_PW_STATE}")"
  exit 0
fi
exit 0
'

make_mock_bin sudo '
if [[ "${1:-}" == "-l" ]]; then
  cat "${ALICE_SUDO_OUT}"
  exit 0
fi
exit 0
'

make_mock_bin chown 'exit 0'
make_mock_bin install '
mode=""
args=()
while (( $# > 0 )); do
  case "$1" in
    -m) mode="$2"; shift 2 ;;
    -o|-g) shift 2 ;;
    *) args+=("$1"); shift ;;
  esac
done
src="${args[0]}"
dst="${args[1]}"
cp "${src}" "${dst}"
[[ -n "${mode}" ]] && chmod "${mode}" "${dst}"
exit 0
'

# ============ 1. user_do_password 选 0 返回 1 & user_do_key_add 剥离 CR ============
ADMIN_USER="alice"
assert_rc 1 act user_do_password <<< $'0\n'

key_crlf=$'ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAItest alice@host\r\n\r\n'
assert_rc 0 act user_do_key_add <<< "${key_crlf}"
assert_rc 0 grep -qxF "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAItest alice@host" "${HOME_ALICE}/.ssh/authorized_keys"
if LC_ALL=C grep -q $'\r' "${HOME_ALICE}/.ssh/authorized_keys"; then
  TEST_FAIL=$((TEST_FAIL + 1))
  printf 'FAIL: authorized_keys 不应残留 CR 字符\n' >&2
else
  TEST_PASS=$((TEST_PASS + 1))
fi

# ============ 2. fw_prepare_for_ssh 首次启用与放行顺序 ============
printf 'inactive\n' > "${UFW_STATE_DIR}/status"
: > "${UFW_STATE_DIR}/rules"
assert_rc 0 act fw_prepare_for_ssh 22 23456 <<< $'y\n8080\n'
assert_eq "$(cat "${UFW_STATE_DIR}/status")" "active" "fw_prepare_for_ssh 启用 UFW"
for expected_r in "22/tcp" "23456/tcp" "80/tcp" "443/tcp" "8080/tcp"; do
  assert_rc 0 grep -qxF "${expected_r}" "${UFW_STATE_DIR}/rules"
done

# ============ 3. ssh_harden：前置覆盖策略拦截 / 闸门一取消还原 / 迁移成功 / 幂等短路 ============
# 3a. 存在前置覆盖使 PasswordAuthentication 仍为 yes -> 必须还原 01-hardening.conf 并返回 1
printf 'passwordauthentication=yes\n' > "${SSHD_OVERRIDE_FILE}"
rm -f -- "${HARD}"
: > "${SSH_RESTART_LOG}"
rc=0
ov_out="$(act ssh_harden 23456 2>&1)" || rc=$?
assert_eq "${rc}" "1" "sshd -T 策略未达标时 ssh_harden 返回 1"
if [[ "${ov_out}" == *"策略未达标"* && ! -e "${HARD}" && ! -s "${SSH_RESTART_LOG}" ]]; then
  TEST_PASS=$((TEST_PASS + 1))
else
  TEST_FAIL=$((TEST_FAIL + 1))
  printf 'FAIL: 策略未达标时应还原 %s 且不重启 ssh\n' "${HARD}" >&2
fi
: > "${SSHD_OVERRIDE_FILE}"

# 3b. 闸门一答 n -> 还原 01-hardening.conf，不重启 ssh
assert_rc 1 act ssh_harden 23456 <<< $'n\n'
if [[ ! -e "${HARD}" && ! -s "${SSH_RESTART_LOG}" ]]; then
  TEST_PASS=$((TEST_PASS + 1))
else
  TEST_FAIL=$((TEST_FAIL + 1))
  printf 'FAIL: 闸门一拒绝后应还原 %s 且不重启 ssh\n' "${HARD}" >&2
fi

# 3c. 闸门一 y + 闸门二 n -> 保留旧端口 22/tcp 规则且返回 1
assert_rc 1 act ssh_harden 23456 <<< $'y\nn\n'
assert_rc 0 grep -qxF "22/tcp" "${UFW_STATE_DIR}/rules"

# 3d. 闸门一 y + 闸门二 y（从当前 23456? 先还原监听 22 走完整迁移）-> 清理 22/tcp 并保持 23456
rm -f -- "${HARD}"
printf '22\n' > "${SS_LISTEN_FILE}"
: > "${SSH_RESTART_LOG}"
assert_rc 0 act ssh_harden 23456 <<< $'y\ny\n'
assert_rc 1 grep -qxF "22/tcp" "${UFW_STATE_DIR}/rules"
assert_rc 0 grep -qxF "23456/tcp" "${UFW_STATE_DIR}/rules"
assert_rc 0 grep -qxF "Port 23456" "${HARD}"
assert_rc 0 grep -qxF "AllowUsers alice" "${HARD}"

# 3e. 幂等短路：再次执行 ssh_harden 23456，不再重启 ssh
: > "${SSH_RESTART_LOG}"
rc=0
idem_ssh_out="$(act ssh_harden 23456 2>&1)" || rc=$?
assert_eq "${rc}" "0" "已达标状态下重跑 ssh_harden 返回 0"
if [[ "${idem_ssh_out}" == *"已满足"* && ! -s "${SSH_RESTART_LOG}" ]]; then
  TEST_PASS=$((TEST_PASS + 1))
else
  TEST_FAIL=$((TEST_FAIL + 1))
  printf 'FAIL: 已达标重跑不应重启 ssh\n' >&2
fi

# ============ 4. do_standard_init 全流程测试 ============
# 4a. 拒绝 Snapshot 确认 -> 返回 1
assert_rc 1 act do_standard_init <<< $'n\nn\n'

# 4b. 第 4 步非 root AllowUsers（仅允许 ubuntu）不包含所选用户 alice -> 提前中止并提示
rm -f -- "${HARD}"
printf 'ubuntu\n' > "${SSHD_EXTRA_AU_FILE}"
printf '22\n' > "${SS_LISTEN_FILE}"
printf 'inactive\n' > "${UFW_STATE_DIR}/status"
: > "${UFW_STATE_DIR}/rules"

make_mock_bin apt-get '
if [[ "${1:-}" == "-s" && "${2:-}" == "full-upgrade" ]]; then
  echo "0 upgraded, 0 newly installed, 0 to remove and 0 not upgraded."
fi
exit 0
'
make_mock_bin dpkg-query '
for pkg in "$@"; do
  [[ "${pkg}" == -* ]] && continue
  printf "%s\tinstall ok installed\n" "${pkg}"
done
exit 0
'
make_mock_bin timedatectl '
if [[ "${1:-}" == "show" ]]; then echo "Asia/Shanghai"; exit 0; fi
if [[ "${1:-}" == "list-timezones" ]]; then echo "Asia/Shanghai"; exit 0; fi
echo "NTP service: active"
exit 0
'
make_mock_bin hostname 'echo "vps-test"'
make_mock_bin usermod 'exit 0'
make_mock_bin fail2ban-client 'exit 0'
make_mock_bin needrestart 'exit 0'
make_mock_bin swapon 'echo "/swapfile file 2048M 0B -2"'
make_mock_bin sysctl '
if [[ "${2:-}" == "net.ipv4.tcp_congestion_control" ]]; then echo "bbr"; exit 0; fi
if [[ "${2:-}" == "net.core.default_qdisc" ]]; then echo "fq"; exit 0; fi
if [[ "${2:-}" == "vm.swappiness" ]]; then echo "10"; exit 0; fi
exit 0
'
printf 'APT::Periodic::Update-Package-Lists "1";\nAPT::Periodic::Unattended-Upgrade "1";\n' > "${UA_FILE}"

# shellcheck disable=SC2034
ADMIN_USER=""
rc=0
au_excl_out="$(act do_standard_init <<< $'n\ny\nnone\n1\ny\n' 2>&1)" || rc=$?
assert_eq "${rc}" "1" "第 4 步现有 AllowUsers 未包含管理员时中止"
if [[ "${au_excl_out}" == *"未包含 alice"* ]]; then
  TEST_PASS=$((TEST_PASS + 1))
else
  TEST_FAIL=$((TEST_FAIL + 1))
  printf 'FAIL: 应提示 AllowUsers 未包含 alice，实际：\n%s\n' "${au_excl_out}" >&2
fi
: > "${SSHD_EXTRA_AU_FILE}"

# 4c. 全流程 happy path（步骤 1-9 走通至终检无红灯并生成报告）
cat > "${JAIL}" <<'EOF'
[sshd]
port = 23456
bantime = 86400
findtime = 600
maxretry = 3
EOF
rm -f -- "${REPORT}"
# shellcheck disable=SC2034
ADMIN_USER=""
# 输入序列：
# 换源=n | Snapshot=y | 可选工具=none | 第4步选用户=1(alice) | 第4步闸门=y
# 第5步目标端口=23456 | 80/443=n | 额外端口="" | 闸门一=y | 闸门二=y | BBR=n
rc=0
init_ok_out="$(act do_standard_init <<< $'n\ny\nnone\n1\ny\n23456\nn\n\ny\ny\nn\n' 2>&1)" || rc=$?
assert_eq "${rc}" "0" "do_standard_init 全流程打桩走通返回 0"
assert_rc 0 grep -qxF "Port 23456" "${HARD}"
assert_rc 0 grep -qxF "AllowUsers alice" "${HARD}"
assert_rc 1 grep -qxF "22/tcp" "${UFW_STATE_DIR}/rules"
assert_rc 0 grep -qxF "23456/tcp" "${UFW_STATE_DIR}/rules"
if [[ -s "${REPORT}" ]] && grep -q "红灯 0" "${REPORT}"; then
  TEST_PASS=$((TEST_PASS + 1))
else
  TEST_FAIL=$((TEST_FAIL + 1))
  printf 'FAIL: 终检报告应生成且红灯 0，输出：\n%s\n' "${init_ok_out}" >&2
fi

finish_test_file "test_standard_init"
