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
JOURNALD_LIMIT_CONF="${TEST_TMP}/etc/systemd/journald.conf.d/99-limit.conf"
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
[[ "${1:-}" == "-t" ]] && exit 0
if [[ "${1:-}" == "-T" ]]; then
  port=22 root_l=yes pwd_a=yes kbd_a=yes pub_a=yes emp_p=yes x11_f=yes cai=0 cacm=3 max_t=6 au=""
  kbd_key="kbdinteractiveauthentication"
  if [[ -n "${MOCK_OLD_OPENSSH:-}" ]]; then kbd_key="challengeresponseauthentication"; fi
  if [[ -f "${HARD}" ]]; then
    while IFS= read -r line; do
      case "${line}" in
        Port\ *) port="${line#Port }" ;; PermitRootLogin\ *) root_l="${line#PermitRootLogin }" ;;
        PasswordAuthentication\ *) pwd_a="${line#PasswordAuthentication }" ;;
        KbdInteractiveAuthentication\ *) kbd_a="${line#KbdInteractiveAuthentication }" ;;
        ChallengeResponseAuthentication\ *) kbd_a="${line#ChallengeResponseAuthentication }" ;;
        PubkeyAuthentication\ *) pub_a="${line#PubkeyAuthentication }" ;;
        PermitEmptyPasswords\ *) emp_p="${line#PermitEmptyPasswords }" ;;
        X11Forwarding\ *) x11_f="${line#X11Forwarding }" ;;
        ClientAliveInterval\ *) cai="${line#ClientAliveInterval }" ;;
        ClientAliveCountMax\ *) cacm="${line#ClientAliveCountMax }" ;;
        AllowUsers\ *) au="${line#AllowUsers }" ;; MaxAuthTries\ *) max_t="${line#MaxAuthTries }" ;;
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
  [[ -z "${au}" && -s "${SSHD_EXTRA_AU_FILE}" ]] && au="$(cat "${SSHD_EXTRA_AU_FILE}")"
  printf "port %s\npermitrootlogin %s\npasswordauthentication %s\n%s %s\npubkeyauthentication %s\npermitemptypasswords %s\nx11forwarding %s\nclientaliveinterval %s\nclientalivecountmax %s\nmaxauthtries %s\n" \
    "${port}" "${root_l}" "${pwd_a}" "${kbd_key}" "${kbd_a}" "${pub_a}" "${emp_p}" "${x11_f}" "${cai}" "${cacm}" "${max_t}"
  [[ -n "${au}" ]] && printf "allowusers %s\n" "${au}" || true
fi'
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
make_mock_bin systemctl '
case "${1:-}" in
  is-enabled|is-active) [[ "${2:-}" == "ssh.socket" ]] && exit 3; [[ "${2:-}" == "fail2ban" ]] && echo "active"; exit 0 ;;
  restart) [[ "${2:-}" == "ssh" ]] && { echo "restart ssh" >> "${SSH_RESTART_LOG}"; [[ -f "${HARD}" ]] && { p="$(awk "/^Port /{print \$2}" "${HARD}")"; [[ -n "${p}" ]] && printf "%s\n" "${p}" > "${SS_LISTEN_FILE}"; }; } ;;
esac; exit 0'
make_mock_bin getent '
[[ "${1:-}" == "passwd" ]] || exit 2
case "${2:-}" in
  alice)  echo "alice:x:1000:1000::${HOME_ALICE}:/bin/bash" ;;
  deploy) echo "deploy:x:1001:1001::${HOME_DEPLOY}:/bin/bash" ;;
  "")     printf "root:x:0:0::/root:/bin/bash\nalice:x:1000:1000::${HOME_ALICE}:/bin/bash\ndeploy:x:1001:1001::${HOME_DEPLOY}:/bin/bash\n" ;;
  *)      exit 2 ;;
esac'
make_mock_bin id '
case "${1:-}" in
  -u) case "${2:-}" in root) echo 0;; alice) echo 1000;; deploy) echo 1001;; *) exit 1;; esac ;;
  -g) echo 1000 ;;
  -nG) echo "${2:-alice} sudo" ;;
esac'
make_mock_bin passwd '[[ "${1:-}" == "-S" && "${2:-}" == "alice" ]] && printf "alice %s 01/01/2026 0 99999 7 -1\n" "$(cat "${ALICE_PW_STATE}")"; exit 0'
make_mock_bin sudo '[[ "${1:-}" == "-l" ]] && cat "${ALICE_SUDO_OUT}"; exit 0'
make_mock_bin chown 'exit 0'
make_mock_bin install '
mode="" args=()
while (( $# > 0 )); do
  case "$1" in -m) mode="$2"; shift 2 ;; -o|-g) shift 2 ;; *) args+=("$1"); shift ;; esac
done
cp "${args[0]}" "${args[1]}"; [[ -n "${mode}" ]] && chmod "${mode}" "${args[1]}"; exit 0'

# ============ 1. user_do_password 选 0 返回 1 & user_do_key_add 剥离 CR ============
ADMIN_USER="alice"
assert_rc 1 act user_do_password <<< $'0\n'

key_crlf=$'1\nssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAItest alice@host\r\n\r\n'
assert_rc 0 act user_do_key_add <<< "${key_crlf}"
assert_rc 0 grep -qxF "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAItest alice@host" "${HOME_ALICE}/.ssh/authorized_keys"
assert_rc 1 env LC_ALL=C grep -q $'\r' "${HOME_ALICE}/.ssh/authorized_keys"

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
run_cap act ssh_harden 23456
assert_eq "${CAP_RC}" "1" "sshd -T 策略未达标时 ssh_harden 返回 1"
assert_contains "${CAP_OUT}" "策略未达标" "策略未达标提示"
assert_true "策略未达标时应还原 ${HARD} 且不重启 ssh" test ! -e "${HARD}" -a ! -s "${SSH_RESTART_LOG}"
: > "${SSHD_OVERRIDE_FILE}"

# 3b. 闸门一答 n -> 还原 01-hardening.conf，不重启 ssh
assert_rc 1 act ssh_harden 23456 <<< $'n\n'
assert_true "闸门一拒绝后应还原 ${HARD} 且不重启 ssh" test ! -e "${HARD}" -a ! -s "${SSH_RESTART_LOG}"

# 3c. 闸门一 y + 闸门二 n + 拒绝就地回滚 n -> 保留旧端口 22/tcp 规则且返回 1
assert_rc 1 act ssh_harden 23456 <<< $'y\nn\nn\n'
assert_rc 0 grep -qxF "22/tcp" "${UFW_STATE_DIR}/rules"
assert_true "拒绝就地回滚时 ${HARD} 仍保留供人工核查" test -f "${HARD}"

# 3c-2. 闸门一 y + 闸门二 n + 确认就地回滚 y -> 恢复 01-hardening.conf、重启 ssh 恢复 22 并保留 22/tcp
rm -f -- "${HARD}"
printf '22\n' > "${SS_LISTEN_FILE}"
: > "${SSH_RESTART_LOG}"
run_cap act ssh_harden 23456 <<< $'y\nn\ny\n'
assert_eq "${CAP_RC}" "1" "闸门二就地回滚后仍返回 1"
assert_contains "${CAP_OUT}" "已完成就地回滚" "闸门二确认回滚后输出回滚结果"
assert_true "就地回滚应还原删除新建的 ${HARD}" test ! -e "${HARD}"
assert_eq "$(wc -l < "${SSH_RESTART_LOG}" | tr -d ' ')" "2" "就地回滚应重启 ssh 两次（切换+恢复）"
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
run_cap act ssh_harden 23456
assert_eq "${CAP_RC}" "0" "已达标状态下重跑 ssh_harden 返回 0"
assert_contains "${CAP_OUT}" "已满足" "已达标重跑提示已满足"
assert_true "已达标重跑不应重启 ssh" test ! -s "${SSH_RESTART_LOG}"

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
if [[ "${1:-}" == "set-timezone" ]]; then exit 0; fi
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

systemd_present() { return 0; }
make_mock_bin journalctl '[[ "${1:-}" == "--disk-usage" ]] && echo "Archived and active journals take up 24.0M in the file system."; exit 0'
rm -f -- "${JOURNALD_LIMIT_CONF}"
# shellcheck disable=SC2034
ADMIN_USER=""
# 输入序列：换源=n | Snapshot=y | 旧内核清理=y | journald=y | 保持时区=y | 保持主机名=y | 选用户=1(alice)（第2步默认额外工具已全装，自动跳过提问）
run_cap act do_standard_init <<< $'n\ny\ny\ny\ny\ny\n1\ny\n'
assert_eq "${CAP_RC}" "1" "第 4 步现有 AllowUsers 未包含管理员时中止"
assert_contains "${CAP_OUT}" "未包含 alice" "应提示 AllowUsers 未包含 alice"
: > "${SSHD_EXTRA_AU_FILE}"

# 4c. 全流程 happy path（步骤 1-9 走通至终检无红灯并生成报告）
cat > "${JAIL}" <<'EOF'
[sshd]
port = 23456
bantime = 86400
findtime = 600
maxretry = 3
EOF
rm -f -- "${REPORT}" "${JOURNALD_LIMIT_CONF}"
# shellcheck disable=SC2034
ADMIN_USER=""
# 输入序列：
# 换源=n | Snapshot=y | 旧内核清理=y | journald=y(100M) | 保持时区=y | 保持主机名=y（第2步默认额外工具已全装，自动跳过提问）
# 第4步选用户=1(alice) | 第4步闸门=y
# 第5步目标端口=23456 | 80/443=n | 额外端口="" | 闸门二=y | Docker=n（BBR 在 mock 中已启用，第 8 步自动跳过提问）
SAVED_PATH_INIT="${PATH}"
NARROW_INIT_BIN="${TEST_TMP}/narrow_init_bin"
make_narrow_bin "${NARROW_INIT_BIN}" bash awk sed grep tr cat mkdir mv rm chmod cp cmp find sort tail head wc basename dirname mktemp date nproc free df seq sleep cut id getent
export PATH="${MOCK_BIN}:${NARROW_INIT_BIN}"
run_cap act do_standard_init <<< $'n\ny\ny\ny\ny\ny\n1\ny\n23456\nn\n\ny\nn\n'
export PATH="${SAVED_PATH_INIT}"
assert_eq "${CAP_RC}" "0" "do_standard_init 全流程打桩走通返回 0"
assert_contains "${CAP_OUT}" "默认额外工具已全部安装（已满足" "第 2 步默认额外工具全装时应跳过提问并打印已满足"
assert_contains "${CAP_OUT}" "[1] " "第 4 步已有公钥时应展示编号与摘要"
assert_contains "${CAP_OUT}" "跳过重复闸门" "单用户标准初始化第 5 步应跳过重复密钥闸门"
assert_contains "${CAP_OUT}" "BBR 已启用（已满足）" "第 8 步 BBR 已启用时应打印已满足"
assert_contains "${CAP_OUT}" "跳过 Docker 安装" "第 9 步未安装 Docker 时应询问并支持跳过"
assert_rc 0 grep -qxF "SystemMaxUse=100M" "${JOURNALD_LIMIT_CONF}"
assert_rc 0 grep -qxF "Port 23456" "${HARD}"
assert_rc 0 grep -qxF "KbdInteractiveAuthentication no" "${HARD}"
assert_rc 0 grep -qxF "AllowUsers alice" "${HARD}"
assert_rc 1 grep -qxF "22/tcp" "${UFW_STATE_DIR}/rules"
assert_rc 0 grep -qxF "23456/tcp" "${UFW_STATE_DIR}/rules"
assert_true "终检报告应生成且红灯 0" test -s "${REPORT}"
assert_rc 0 grep -q "红灯 0" "${REPORT}"

# ============ 5. base_do_extra --skip-if-default-installed ============
# 5a. 默认额外工具全装 -> 无需输入直接跳过提问
run_cap act base_do_extra --skip-if-default-installed < /dev/null
assert_eq "${CAP_RC}" "0" "base_do_extra --skip-if-default-installed 全装时返回 0"
assert_contains "${CAP_OUT}" "已满足" "全装跳过时输出应含已满足"

# 5b. 存在未知参数 -> 返回 1
run_cap act base_do_extra --unknown-flag < /dev/null
assert_eq "${CAP_RC}" "1" "base_do_extra 未知参数应返回 1"

# 5c. 默认额外工具存在缺失 -> 打印待补齐提示并接受输入安装
APT_INSTALL_LOG="${TEST_TMP}/apt_install.log"
: > "${APT_INSTALL_LOG}"
export APT_INSTALL_LOG
SAVED_DPKG_MOCK="$(cat "${MOCK_BIN}/dpkg-query")"
make_mock_bin dpkg-query '
for pkg in "$@"; do
  [[ "${pkg}" == -* ]] && continue
  if [[ "${pkg}" == "curl" || "${pkg}" == "jq" ]]; then continue; fi
  printf "%s\tinstall ok installed\n" "${pkg}"
done
exit 0
'
SAVED_APT_MOCK="$(cat "${MOCK_BIN}/apt-get")"
make_mock_bin apt-get '
case " $* " in
  *" install "*) printf "%s\n" "$*" >> "${APT_INSTALL_LOG}" ;;
esac
exit 0
'
run_cap act base_do_extra --skip-if-default-installed <<< $'jq\n'
assert_eq "${CAP_RC}" "0" "base_do_extra --skip-if-default-installed 缺失时接受输入安装返回 0"
assert_contains "${CAP_OUT}" "默认额外工具待补齐：" "缺失时应打印待补齐提示"
assert_contains "${CAP_OUT}" "jq" "待补齐提示应包含缺失包 jq"
assert_rc 0 grep -q "jq" "${APT_INSTALL_LOG}"
printf '%s' "${SAVED_DPKG_MOCK}" > "${MOCK_BIN}/dpkg-query"
printf '%s' "${SAVED_APT_MOCK}" > "${MOCK_BIN}/apt-get"
chmod +x "${MOCK_BIN}/dpkg-query" "${MOCK_BIN}/apt-get"

# ============ 6. 标准初始化第 4 步高危闸门原地修复闭环 ============
# 6a. 闸门答 n -> 选 1 追加新公钥 -> 选 2 删除旧公钥 -> 选 4 回到闸门 -> 答 y 走通
printf 'ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIoldKey old@host\n' > "${HOME_ALICE}/.ssh/authorized_keys"
rm -f -- "${HARD}" "${REPORT}" "${JOURNALD_LIMIT_CONF}"
printf '22\n' > "${SS_LISTEN_FILE}"
printf 'inactive\n' > "${UFW_STATE_DIR}/status"
: > "${UFW_STATE_DIR}/rules"
# shellcheck disable=SC2034
ADMIN_USER=""
SAVED_PATH_INIT="${PATH}"
export PATH="${MOCK_BIN}:${NARROW_INIT_BIN}"
# 输入序列：
# 换源=n | Snapshot=y | 旧内核清理=y | journald=y | 保持时区=y | 保持主机名=y | 选用户=1(alice)
# 第4步闸门=n -> 修复菜单 1(追加) -> 1(手动) -> 新公钥 -> 空行
# -> 修复菜单 2(删除) -> 1(旧公钥) -> y
# -> 修复菜单 4(回到闸门) -> 闸门=y
# 第5步目标端口=23456 | 80/443=n | 额外端口="" | 闸门二=y | Docker=n
run_cap act do_standard_init <<< $'n\ny\ny\ny\ny\ny\n1\nn\n1\n1\nssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAInewKey new@host\n\n2\n1\ny\n4\ny\n23456\nn\n\ny\nn\n'
export PATH="${SAVED_PATH_INIT}"
assert_eq "${CAP_RC}" "0" "第 4 步原地修复追加+删除公钥后回到闸门通过"
assert_contains "${CAP_OUT}" "密钥登录验证未通过" "答 n 后应进入原地修复菜单"
assert_contains "${CAP_OUT}" "[1] " "修复前应展示旧公钥摘要"
assert_rc 0 grep -qxF "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAInewKey new@host" "${HOME_ALICE}/.ssh/authorized_keys"
assert_rc 1 grep -qxF "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIoldKey old@host" "${HOME_ALICE}/.ssh/authorized_keys"

# 6b. 闸门答 n -> 删空唯一公钥 -> 选 4 被拦截不放行 -> 选 0 中止返回 1
printf 'ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIonlyKey only@host\n' > "${HOME_ALICE}/.ssh/authorized_keys"
rm -f -- "${HARD}"
printf '22\n' > "${SS_LISTEN_FILE}"
printf 'inactive\n' > "${UFW_STATE_DIR}/status"
: > "${UFW_STATE_DIR}/rules"
# shellcheck disable=SC2034
ADMIN_USER=""
run_cap act do_standard_init <<< $'n\ny\ny\ny\ny\ny\n1\nn\n2\n1\ny\n4\n0\n'
assert_eq "${CAP_RC}" "1" "第 4 步闸门答 n 后选 0 中止返回 1"
assert_contains "${CAP_OUT}" "无公钥，请先选 1 追加公钥" "公钥删空后选 4 应被拦截"
assert_contains "${CAP_OUT}" "未确认密钥登录与 sudo 均可用" "选 0 应执行 flow_abort 并说明原因"

# 6c. 闸门答 n 后直接选 0 中止返回 1
printf 'ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIonlyKey only@host\n' > "${HOME_ALICE}/.ssh/authorized_keys"
# shellcheck disable=SC2034
ADMIN_USER=""
run_cap act do_standard_init <<< $'n\ny\ny\ny\ny\ny\n1\nn\n0\n'
assert_eq "${CAP_RC}" "1" "第 4 步闸门答 n 后直接选 0 中止返回 1"
assert_contains "${CAP_OUT}" "未确认密钥登录与 sudo 均可用" "直接选 0 应中止标准初始化"

finish_test_file "test_standard_init"
