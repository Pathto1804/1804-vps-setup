#!/usr/bin/env bash
set -uo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=tests/lib/mock_env.sh
source "${REPO_ROOT}/tests/lib/mock_env.sh"

setup_test_env
load_script_functions "${REPO_ROOT}/00-tui.sh"

# ============ 隔离路径与控制变量 ============
SSHD_CFG="${TEST_TMP}/etc/ssh/sshd_config"
SSHD_D="${TEST_TMP}/etc/ssh/sshd_config.d"
HARD="${SSHD_D}/01-hardening.conf"
UA_FILE="${TEST_TMP}/etc/apt/apt.conf.d/20auto-upgrades"
UA_CLEAN_FILE="${TEST_TMP}/etc/apt/apt.conf.d/51unattended-upgrades-1804"
UA_STAMP_FILE="${TEST_TMP}/var/lib/apt/periodic/upgrade-stamp"
UA_LOG_FILE="${TEST_TMP}/var/log/unattended-upgrades/unattended-upgrades.log"
JAIL="${TEST_TMP}/etc/fail2ban/jail.local"
JOURNALD_LIMIT_CONF="${TEST_TMP}/etc/systemd/journald.conf.d/99-limit.conf"
HOSTS_FILE="${TEST_TMP}/etc/hosts"
BBR_CONF="${TEST_TMP}/etc/sysctl.d/99-bbr.conf"
DOCKER_DAEMON_JSON="${TEST_TMP}/etc/docker/daemon.json"
DOCKER_KEYRING="${TEST_TMP}/etc/apt/keyrings/docker.asc"
DOCKER_APT_LIST="${TEST_TMP}/etc/apt/sources.list.d/docker.list"
OS_RELEASE_FILE="${TEST_TMP}/etc/os-release"
SUDOERS_D_DIR="${TEST_TMP}/etc/sudoers.d"
REPORT="${TEST_TMP}/root/vps-init-report.md"
BK_ROOT="${TEST_TMP}/vps-init-backups"
HOME_ALICE="${TEST_TMP}/home/alice"
APT_CACHE_DIR="${TEST_TMP}/var/cache/apt/archives"
mkdir -p "$(dirname "${SSHD_CFG}")" "${SSHD_D}" "$(dirname "${UA_FILE}")" \
         "$(dirname "${UA_STAMP_FILE}")" "$(dirname "${UA_LOG_FILE}")" \
         "$(dirname "${JAIL}")" "$(dirname "${JOURNALD_LIMIT_CONF}")" \
         "$(dirname "${BBR_CONF}")" "$(dirname "${DOCKER_DAEMON_JSON}")" \
         "$(dirname "${DOCKER_KEYRING}")" "$(dirname "${DOCKER_APT_LIST}")" \
         "${SUDOERS_D_DIR}" "$(dirname "${REPORT}")" "${HOME_ALICE}/.ssh" "${APT_CACHE_DIR}"

cat > "${SSHD_CFG}" <<EOF
Include ${SSHD_D}/*.conf
EOF
cat > "${OS_RELEASE_FILE}" <<'EOF'
PRETTY_NAME="Debian GNU/Linux 12 (bookworm)"
ID=debian
VERSION_CODENAME=bookworm
EOF
printf '127.0.0.1 localhost\n127.0.1.1 vps-p5\n' > "${HOSTS_FILE}"
printf 'APT::Periodic::Update-Package-Lists "1";\nAPT::Periodic::Unattended-Upgrade "1";\n' > "${UA_FILE}"
printf '[sshd]\nport = 23456\n' > "${JAIL}"
printf 'ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAITestP5 alice@p5\n' > "${HOME_ALICE}/.ssh/authorized_keys"
cat > "${HARD}" <<'EOF'
Port 23456
PermitRootLogin no
PasswordAuthentication no
KbdInteractiveAuthentication no
PubkeyAuthentication yes
PermitEmptyPasswords no
X11Forwarding no
ClientAliveInterval 300
ClientAliveCountMax 2
AllowUsers alice
MaxAuthTries 3
EOF

SSHD_T_FAIL="${TEST_TMP}/sshd_t_fail"
printf '0\n' > "${SSHD_T_FAIL}"
SSHD_PORT_VAL="${TEST_TMP}/sshd_port_val"
printf '23456\n' > "${SSHD_PORT_VAL}"
SSHD_PWD_VAL="${TEST_TMP}/sshd_pwd_val"
printf 'no\n' > "${SSHD_PWD_VAL}"
UFW_STATE_FILE="${TEST_TMP}/ufw_state"
printf 'active\n' > "${UFW_STATE_FILE}"
UFW_RULES_FILE="${TEST_TMP}/ufw_rules"
printf '23456/tcp\n' > "${UFW_RULES_FILE}"
APT_SIM_LOG="${TEST_TMP}/apt_sim.log"
: > "${APT_SIM_LOG}"
APT_PENDING_FILE="${TEST_TMP}/apt_pending_val"
printf '2\n' > "${APT_PENDING_FILE}"
APT_LOG="${TEST_TMP}/apt_calls.log"
: > "${APT_LOG}"
SYSCTL_FAIL="${TEST_TMP}/sysctl_fail"
printf '0\n' > "${SYSCTL_FAIL}"
DOCKER_RELOAD_MODE="${TEST_TMP}/docker_reload_mode"
printf 'ok\n' > "${DOCKER_RELOAD_MODE}"
DOCKER_CTL_LOG="${TEST_TMP}/docker_ctl.log"
: > "${DOCKER_CTL_LOG}"
JRN_LOG="${TEST_TMP}/jrn.log"
: > "${JRN_LOG}"
SVC_INSTALLED_FILE="${TEST_TMP}/svc_installed"
printf 'docker\nnginx\napt-daily-upgrade.timer\nchrony\n' > "${SVC_INSTALLED_FILE}"
# shellcheck disable=SC2034
ADMIN_USER="alice"

export TEST_TMP HARD SSHD_CFG SSHD_D SSHD_T_FAIL SSHD_PORT_VAL SSHD_PWD_VAL \
       UFW_STATE_FILE UFW_RULES_FILE APT_SIM_LOG APT_PENDING_FILE APT_LOG \
       SYSCTL_FAIL DOCKER_RELOAD_MODE DOCKER_CTL_LOG JRN_LOG SVC_INSTALLED_FILE \
       HOME_ALICE OS_RELEASE_FILE

systemd_present() { return 0; }
make_mock_bin hostname 'printf "vps-p5\n"'
make_mock_bin id '
case "${1:-}" in
  -u) case "${2:-}" in root) echo 0;; alice) echo 1000;; *) exit 1;; esac ;;
  -g) echo 1000 ;;
  -nG) echo "${2:-alice} sudo" ;;
esac'
make_mock_bin getent '
case "${1:-}" in
  passwd)
    case "${2:-}" in
      alice) echo "alice:x:1000:1000::${HOME_ALICE}:/bin/bash" ;;
      root)  echo "root:x:0:0::/root:/bin/bash" ;;
      "")    printf "root:x:0:0::/root:/bin/bash\nalice:x:1000:1000::${HOME_ALICE}:/bin/bash\n" ;;
      *)     exit 2 ;;
    esac ;;
  group) [[ "${2:-}" == "sudo" ]] && echo "sudo:x:27:alice" || exit 2 ;;
  *) exit 2 ;;
esac'
make_mock_bin sudo 'echo "    (ALL : ALL) NOPASSWD: ALL"; exit 0'
make_mock_bin needrestart 'exit 0'
make_mock_bin dpkg-query '
for pkg in "$@"; do
  [[ "${pkg}" == -* ]] && continue
  printf "%s\tinstall ok installed\n" "${pkg}"
done
exit 0'
make_mock_bin dpkg '[[ "${1:-}" == "--print-architecture" ]] && echo "amd64"; exit 0'
make_mock_bin df 'printf "Filesystem 1024-blocks Used Available Capacity Mounted on\n/dev/sda1 41943040 8388608 33554432 20%% /\n"'
make_mock_bin free 'printf "               total used free shared buff/cache available\nMem: 3920 512 2200 16 1208 3100\nSwap: 2048 0 2048\n"'
make_mock_bin swapon 'echo "/swapfile file 2048M 0B -2"'
make_mock_bin timedatectl '
[[ "${1:-}" == "show" ]] && { echo "Asia/Shanghai"; exit 0; }
printf "System clock synchronized: yes\nNTP service: active\n"'
make_mock_bin sshd '
if [[ "${1:-}" == "-t" ]]; then
  [[ "$(cat "${SSHD_T_FAIL}")" == "1" ]] && exit 1
  exit 0
fi
if [[ "${1:-}" == "-T" ]]; then
  p="$(cat "${SSHD_PORT_VAL}")"
  pwd_v="$(cat "${SSHD_PWD_VAL}")"
  printf "port %s\npermitrootlogin no\npasswordauthentication %s\nkbdinteractiveauthentication no\npubkeyauthentication yes\npermitemptypasswords no\nx11forwarding no\nclientaliveinterval 300\nclientalivecountmax 2\nallowusers alice\nmaxauthtries 3\n" "${p}" "${pwd_v}"
fi'
make_mock_bin ufw '
st="$(cat "${UFW_STATE_FILE}")"
case "${1:-}" in
  allow) rule="${2:-}"; grep -qxF "${rule}" "${UFW_RULES_FILE}" 2>/dev/null || printf "%s\n" "${rule}" >> "${UFW_RULES_FILE}" ;;
  status)
    printf "Status: %s\n" "${st}"
    if [[ "${2:-}" == "verbose" && "${st}" == "active" ]]; then
      printf "Default: deny (incoming), allow (outgoing), disabled (routed)\n"
      while IFS= read -r r; do [[ -n "${r}" ]] && printf "%s ALLOW IN Anywhere\n" "${r}"; done < "${UFW_RULES_FILE}"
    elif [[ "${2:-}" == "numbered" && "${st}" == "active" ]]; then
      i=1; while IFS= read -r r; do [[ -n "${r}" ]] && { printf "[ %d] %s ALLOW IN Anywhere\n" "${i}" "${r}"; i=$((i+1)); }; done < "${UFW_RULES_FILE}"
    fi ;;
esac; exit 0'
make_mock_bin fail2ban-client '
case "${1:-}" in
  -t) exit 0 ;;
  status) echo "Status for the jail: sshd"; exit 0 ;;
esac; exit 0'
make_mock_bin systemctl '
case "${1:-}" in
  cat)
    grep -qxF "${2:-}" "${SVC_INSTALLED_FILE}" 2>/dev/null && { echo "[Unit]"; exit 0; }
    exit 1 ;;
  is-active)
    [[ "${2:-}" == "ssh.socket" ]] && exit 3
    echo "active"; exit 0 ;;
  is-enabled)
    [[ "${2:-}" == "ssh.socket" ]] && exit 3
    echo "enabled"; exit 0 ;;
  reload)
    echo "reload ${2:-}" >> "${DOCKER_CTL_LOG}"
    if [[ "${2:-}" == "docker" ]]; then
      m="$(cat "${DOCKER_RELOAD_MODE}")"
      [[ "${m}" == "reload_fail" || "${m}" == "both_fail" ]] && exit 1
    fi
    exit 0 ;;
  restart)
    echo "restart ${2:-}" >> "${DOCKER_CTL_LOG}"
    if [[ "${2:-}" == "docker" && "$(cat "${DOCKER_RELOAD_MODE}")" == "both_fail" ]]; then
      exit 1
    fi
    exit 0 ;;
  reboot) echo "REBOOT_CALLED"; exit 0 ;;
  show) printf "LastTriggerUSec=Fri 2026-12-19 06:00:00 UTC\nResult=success\n\n"; exit 0 ;;
esac; exit 0'
make_mock_bin sysctl '
if [[ "${1:-}" == "-p" ]]; then
  [[ "$(cat "${SYSCTL_FAIL}")" == "1" ]] && exit 1
  exit 0
fi
case "${2:-}" in
  net.ipv4.tcp_congestion_control) echo "bbr" ;;
  net.core.default_qdisc) echo "fq" ;;
  net.ipv4.tcp_available_congestion_control) echo "cubic reno bbr" ;;
  vm.swappiness) echo "10" ;;
esac; exit 0'
make_mock_bin ss 'printf "Netid State Recv-Q Send-Q Local Address:Port Peer Address:Port Process\ntcp LISTEN 0 128 0.0.0.0:23456 0.0.0.0:* users:((\"sshd\",pid=10,fd=3))\n"'
make_mock_bin apt-get '
echo "$*" >> "${APT_LOG}"
if [[ "${1:-}" == "-s" && "${2:-}" == "full-upgrade" ]]; then
  echo "SIM" >> "${APT_SIM_LOG}"
  n="$(cat "${APT_PENDING_FILE}")"
  i=1
  while (( i <= n )); do
    echo "Inst pkg-${i} [1.0] (1.1)"
    i=$((i + 1))
  done
  exit 0
fi
if [[ "${1:-}" == "-s" && "${2:-}" == "autoremove" ]]; then
  echo "Remv orphan-pkg [1.0]"
  exit 0
fi
exit 0'
make_mock_bin docker '[[ "${1:-}" == "--version" ]] && echo "Docker version 27.3.1, build ce"; exit 0'
make_mock_bin logger 'exit 0'

install_net_spy

# ============ 1. US-7: 标准初始化前置 9 步只读状态预览 ============
UI_TEST_TTY=0 NO_COLOR=1 ui_init_caps
prev_out="$(COLUMNS=80 standard_init_preview)"
assert_contains_all "${prev_out}" "standard_init_preview 覆盖 1-9 步" \
  "标准初始化前置预览" "1 环境确认" "2 更新与工具" "3 时区/NTP" "4 用户与密钥" \
  "5 UFW 与 SSH" "6 fail2ban" "7 Swap" "8 原生 BBR" "9 复核与终检" "[OK] 达标" "[-] 可选"
assert_no_net_calls "standard_init_preview 不得调用外网"

init_prev="$(COLUMNS=80 act do_standard_init <<< $'n\nn\n')" || true
assert_contains "${init_prev}" "标准初始化前置预览" "do_standard_init 开头展示 9 步预览"
assert_contains "${init_prev}" "1 环境确认" "do_standard_init 预览位于 Snapshot 确认前"

# ============ 2. US-8: 内核升级重启续跑指引动态适配运行方式 ============
hdr_src="$(sed -n '/^case "\${BASH_SOURCE\[0\]:-}"/,/^esac/p' "${REPO_ROOT}/00-tui.sh")"
# 2a. stdin / raw 模式
raw_mode_out="$(bash -s <<EOF
${hdr_src}
printf '%s|%s\n' "\${SCRIPT_RUN_MODE}" "\${SCRIPT_RUN_PATH}"
EOF
)"
assert_eq "${raw_mode_out}" "raw|" "stdin 运行识别为 raw 且路径为空"

# 2b. local 模式
LOCAL_SCRIPT_COPY="${TEST_TMP}/local_00_tui.sh"
cp "${REPO_ROOT}/00-tui.sh" "${LOCAL_SCRIPT_COPY}"
local_mode_out="$(bash -c 'source <(printf "%s\n" "$1"); printf "%s|%s\n" "${SCRIPT_RUN_MODE}" "${SCRIPT_RUN_PATH}"' _ "${hdr_src}" )"
assert_eq "${local_mode_out%%|*}" "raw" "process substitution 识别为 raw"

local_direct_out="$(
  {
    printf '%s\n' "${hdr_src}"
    printf 'printf "%%s|%%s\\n" "${SCRIPT_RUN_MODE}" "${SCRIPT_RUN_PATH}"\n'
  } > "${TEST_TMP}/run_local_check.sh"
  bash "${TEST_TMP}/run_local_check.sh"
)"
assert_eq "${local_direct_out%%|*}" "local" "本地脚本运行识别为 local"
assert_contains "${local_direct_out#*|}" "run_local_check.sh" "local 模式记录绝对脚本路径"

# 2c. maybe_reboot 按 SCRIPT_RUN_MODE 动态输出
REBOOT_FLAG="${TEST_TMP}/reboot-required-p5"
printf '*** System restart required ***\n' > "${REBOOT_FLAG}"
reboot_fn_src="$(sed -n '/^maybe_reboot()/,/^}/p' "${REPO_ROOT}/00-tui.sh" | sed "s|/var/run/reboot-required|${REBOOT_FLAG}|g")"
# shellcheck disable=SC1090
source <(printf '%s\n' "${reboot_fn_src}")

rb_raw="$( (SCRIPT_RUN_MODE="raw"; SCRIPT_RUN_PATH=""; maybe_reboot <<< $'y\n') 2>&1 )"
assert_contains_all "${rb_raw}" "maybe_reboot raw 模式" \
  "sudo -i" "bash <(curl -fsSL ${SCRIPT_RAW_URL})" "镜像加速" "REBOOT_CALLED"

# shellcheck disable=SC2034
rb_local="$( (SCRIPT_RUN_MODE="local"; SCRIPT_RUN_PATH="/root/my-00-tui.sh"; maybe_reboot <<< $'y\n') 2>&1 )"
assert_contains_all "${rb_local}" "maybe_reboot local 模式" \
  "sudo -i" "bash /root/my-00-tui.sh" "备用 raw 命令" "${SCRIPT_RAW_URL}" "REBOOT_CALLED"
rm -f -- "${REBOOT_FLAG}"

# ============ 3. US-9: base_menu 待升级数会话缓存与写后失效 ============
apt_pending_invalidate
: > "${APT_SIM_LOG}"
printf '3\n' > "${APT_PENDING_FILE}"
# 先在当前 shell 填充缓存，再验证命令替换与重复调用均命中缓存
apt_pending_cached >/dev/null
assert_eq "${APT_PENDING_CACHE}" "3" "apt_pending_cached 首次计算写入缓存正确"
assert_eq "$(apt_pending_cached)" "3" "命令替换调用命中缓存返回值正确"
apt_pending_cached >/dev/null
assert_eq "$(wc -l < "${APT_SIM_LOG}" | tr -d '[:space:]')" "1" "缓存命中期间不重复执行 apt-get -s full-upgrade"

# 模拟 base_menu 进入与项 8 手动刷新
: > "${APT_SIM_LOG}"
apt_pending_invalidate
printf '2\n' > "${APT_PENDING_FILE}"
bm_out="$(COLUMNS=80 act base_menu <<< $'8\n\n0\n')"
assert_contains_all "${bm_out}" "base_menu 项 8 刷新" "刷新待升级包计数" "已刷新待升级包计数：2 项"
# 首次进入模拟 1 次，按 8 失效重算 1 次，再绘菜单复用缓存 0 次 -> 共 2 次
assert_eq "$(wc -l < "${APT_SIM_LOG}" | tr -d '[:space:]')" "2" "base_menu 缓存复用与项 8 刷新精确触发 2 次模拟"

# 写操作后自动失效
apt_pending_cached >/dev/null
assert_eq "${APT_PENDING_CACHED}" "1" "调用后缓存有效"
act apt_update_index >/dev/null 2>&1
assert_eq "${APT_PENDING_CACHED}" "0" "apt_update_index 后缓存失效"

apt_pending_cached >/dev/null
act apt_full_upgrade >/dev/null 2>&1
assert_eq "${APT_PENDING_CACHED}" "0" "apt_full_upgrade 后缓存失效"

apt_pending_cached >/dev/null
act base_do_clean <<< $'y\ny\nn\n' >/dev/null 2>&1
assert_eq "${APT_PENDING_CACHED}" "0" "base_do_clean 后缓存失效"

# ============ 4. US-38: 终检红/黄项快捷修复跳转与一键复检闭环 ============
printf 'yes\n' > "${SSHD_PWD_VAL}"
# run_verify 保持只读非交互，填充 V_FIX_MODULES
run_cap run_verify
assert_eq "${CAP_RC}" "1" "密码登录未禁时 run_verify 返回 1"
assert_true "V_FIX_MODULES 登记了模块 5" test "${#V_FIX_MODULES[@]}" -ge 1
assert_contains "${V_FIX_MODULES[*]}" "5:" "V_FIX_MODULES 包含模块 5"

# 交互闭环：选 1 跳模块 5 -> 0 退出 fw_menu -> r 复检（此时已修复） -> 退出
# 用 wrapper 模拟用户在模块 5 修复了 passwordauthentication
fw_menu() {
  printf 'no\n' > "${SSHD_PWD_VAL}"
  printf 'MOCK_FW_MENU_VISITED\n'
}
rem_out="$(COLUMNS=80 act verify_do_run_and_remediate <<< $'1\nr\n')"
assert_contains_all "${rem_out}" "verify_do_run_and_remediate 闭环" \
  "终检快捷修复引导" "跳转模块 [5]" "MOCK_FW_MENU_VISITED" "已从模块 [5] 返回" "安全基线全部通过"
unset -f fw_menu

# ============ 5. US-39: 扩展受控恢复中心白名单与 fw_do_restore 收口 ============
rm -rf -- "${BK_ROOT}"
SNAP="${BK_ROOT}/20261219-100000"
mkdir -p "${SNAP}"

# 白名单 + 编号后缀兼容 + authorized_keys 保持拒绝
printf 'Port 23456\n' > "${SNAP}/01-hardening.conf"
printf 'Port 24567\n' > "${SNAP}/01-hardening.conf.2"
printf '127.0.0.1 localhost\n' > "${SNAP}/hosts"
printf '127.0.0.1 localhost\n127.0.1.1 vps-alt\n' > "${SNAP}/hosts.2"
printf 'APT::Periodic::Update-Package-Lists "1";\nAPT::Periodic::Unattended-Upgrade "1";\n' > "${SNAP}/20auto-upgrades"
printf 'Unattended-Upgrade::Remove-Unused-Kernel-Packages "true";\n' > "${SNAP}/51unattended-upgrades-1804"
printf 'net.core.default_qdisc = fq\nnet.ipv4.tcp_congestion_control = bbr\n' > "${SNAP}/99-bbr.conf"
printf '{"log-driver":"json-file","log-opts":{"max-size":"10m","max-file":"3"}}\n' > "${SNAP}/daemon.json"
printf 'ssh-ed25519 AAAATest user@host\n' > "${SNAP}/authorized_keys"

for ok_f in 01-hardening.conf 01-hardening.conf.2 hosts hosts.2 20auto-upgrades 51unattended-upgrades-1804 99-bbr.conf daemon.json; do
  assert_rc 0 bk_is_restorable "${SNAP}/${ok_f}"
done
assert_rc 1 bk_is_restorable "${SNAP}/authorized_keys"

# 5a. 01-hardening.conf 成功 + sshd -t 失败回滚
printf 'Port 23456\nPermitRootLogin no\n' > "${HARD}"
printf '0\n' > "${SSHD_T_FAIL}"
assert_rc 0 act bk_restore_file "${SNAP}/01-hardening.conf.2" <<< $'y\nn\n'
assert_eq "$(cat "${HARD}")" "Port 24567" "01-hardening.conf.2 受控恢复成功"

printf 'Port 23456\nPermitRootLogin no\n' > "${HARD}"
printf '1\n' > "${SSHD_T_FAIL}"
assert_rc 1 act bk_restore_file "${SNAP}/01-hardening.conf.2" <<< $'y\n'
assert_contains "$(cat "${HARD}")" "Port 23456" "01-hardening.conf sshd -t 失败自动回滚"
printf '0\n' > "${SSHD_T_FAIL}"

# 5b. 01-hardening.conf UFW 未放行恢复端口 -> 拒绝放行则不重启
printf '23456/tcp\n' > "${UFW_RULES_FILE}"
: > "${DOCKER_CTL_LOG}"
ufw_refuse_out="$(act bk_restore_file "${SNAP}/01-hardening.conf.2" <<< $'y\nn\n' 2>&1)"
assert_contains "${ufw_refuse_out}" "未重启 sshd" "UFW 未放行且用户拒绝时中止重启 sshd"
assert_rc 1 grep -qF "restart ssh" "${DOCKER_CTL_LOG}"

# 5c. fw_do_restore 统一委托 bk_restore_file（列出 .2 与基础文件并预览）
# 5a/5b 经 backup_file 生成了更新的备份目录，清理后确保“新->旧”第一项仍是本快照的 .2
find "${BK_ROOT}" -mindepth 1 -maxdepth 1 -type d ! -name "$(basename -- "${SNAP}")" -exec rm -rf -- {} +
fwr_out="$(COLUMNS=80 act fw_do_restore <<< $'1\nn\n' 2>&1)"
assert_contains_all "${fwr_out}" "fw_do_restore 委托收口" \
  "01-hardening.conf.2" "统一委托受控恢复中心" "内容预览" "Port 24567" "已取消受控恢复"

# 5d. hosts 成功 + 非法拦截（无回环 / 含控制字符）
printf '127.0.0.1 localhost\n' > "${HOSTS_FILE}"
assert_rc 0 act bk_restore_file "${SNAP}/hosts.2" <<< $'y\n'
assert_contains "$(cat "${HOSTS_FILE}")" "vps-alt" "hosts.2 受控恢复成功"

SNAP_BAD="${BK_ROOT}/20261219-100001"
mkdir -p "${SNAP_BAD}"
printf '10.0.0.1 foo\n' > "${SNAP_BAD}/hosts"
assert_rc 1 act bk_restore_file "${SNAP_BAD}/hosts" <<< $'y\n'
printf '127.0.0.1 local\x07host\n' > "${SNAP_BAD}/hosts"
assert_rc 1 act bk_restore_file "${SNAP_BAD}/hosts" <<< $'y\n'

# 5e. 20auto-upgrades / 51unattended-upgrades-1804 成功 + 非法拦截
printf 'APT::Periodic::Update-Package-Lists "0";\n' > "${UA_FILE}"
assert_rc 0 act bk_restore_file "${SNAP}/20auto-upgrades" <<< $'y\n'
assert_contains "$(cat "${UA_FILE}")" '"1"' "20auto-upgrades 受控恢复成功"
printf 'BAD LINE WITHOUT SEMICOLON\n' > "${SNAP_BAD}/20auto-upgrades"
assert_rc 1 act bk_restore_file "${SNAP_BAD}/20auto-upgrades" <<< $'y\n'

assert_rc 0 act bk_restore_file "${SNAP}/51unattended-upgrades-1804" <<< $'y\n'
assert_contains "$(cat "${UA_CLEAN_FILE}")" "Remove-Unused-Kernel-Packages" "51unattended-upgrades-1804 受控恢复成功"

# 5f. 99-bbr.conf 成功 + 非法指令拦截 + sysctl -p 失败回滚
printf 'net.core.default_qdisc = fq\nnet.ipv4.tcp_congestion_control = cubic\n' > "${BBR_CONF}"
assert_rc 0 act bk_restore_file "${SNAP}/99-bbr.conf" <<< $'y\n'
assert_contains "$(cat "${BBR_CONF}")" "bbr" "99-bbr.conf 受控恢复成功"

printf 'net.ipv4.ip_forward = 1\n' > "${SNAP_BAD}/99-bbr.conf"
assert_rc 1 act bk_restore_file "${SNAP_BAD}/99-bbr.conf" <<< $'y\n'

printf 'net.core.default_qdisc = fq\nnet.ipv4.tcp_congestion_control = cubic\n' > "${BBR_CONF}"
printf '1\n' > "${SYSCTL_FAIL}"
assert_rc 1 act bk_restore_file "${SNAP}/99-bbr.conf" <<< $'y\n'
assert_contains "$(cat "${BBR_CONF}")" "cubic" "99-bbr.conf sysctl -p 失败自动回滚"
printf '0\n' > "${SYSCTL_FAIL}"

# 5g. daemon.json 成功 + 非法 JSON 拦截 + reload 失败回退 restart + 双失败自动回滚
printf '{"storage-driver":"overlay2"}\n' > "${DOCKER_DAEMON_JSON}"
printf 'ok\n' > "${DOCKER_RELOAD_MODE}"
: > "${DOCKER_CTL_LOG}"
assert_rc 0 act bk_restore_file "${SNAP}/daemon.json" <<< $'y\n'
assert_contains "$(cat "${DOCKER_DAEMON_JSON}")" "max-size" "daemon.json 受控恢复成功"
assert_rc 0 grep -qF "reload docker" "${DOCKER_CTL_LOG}"

printf '{"storage-driver":"overlay2"}\n' > "${DOCKER_DAEMON_JSON}"
printf 'reload_fail\n' > "${DOCKER_RELOAD_MODE}"
: > "${DOCKER_CTL_LOG}"
assert_rc 0 act bk_restore_file "${SNAP}/daemon.json" <<< $'y\n'
assert_rc 0 grep -qF "restart docker" "${DOCKER_CTL_LOG}"

printf '{"storage-driver":"overlay2"}\n' > "${DOCKER_DAEMON_JSON}"
printf 'both_fail\n' > "${DOCKER_RELOAD_MODE}"
assert_rc 1 act bk_restore_file "${SNAP}/daemon.json" <<< $'y\n'
assert_contains "$(cat "${DOCKER_DAEMON_JSON}")" "overlay2" "daemon.json reload/restart 均失败自动回滚"
printf 'ok\n' > "${DOCKER_RELOAD_MODE}"

printf '{bad json\n' > "${SNAP_BAD}/daemon.json"
assert_rc 1 act bk_restore_file "${SNAP_BAD}/daemon.json" <<< $'y\n'

# ============ 6. US-40: 增强按服务名查看日志（5 种模式 + -f Ctrl-C 不杀主进程） ============
make_mock_bin journalctl '
echo "$*" >> "${JRN_LOG}"
case "$*" in
  *"-f"*) exit 130 ;;
  *) echo "LOG_LINE_SAMPLE" ;;
esac
exit 0'

: > "${JRN_LOG}"
assert_rc 0 act run_unit_journal <<< $'nginx\n\n'
assert_rc 0 grep -qxF -- "-u nginx -n 50 --no-pager" "${JRN_LOG}"

: > "${JRN_LOG}"
assert_rc 0 act run_unit_journal <<< $'nginx\n2\n'
assert_rc 0 grep -qxF -- "-u nginx -n 200 --no-pager" "${JRN_LOG}"

: > "${JRN_LOG}"
assert_rc 0 act run_unit_journal <<< $'nginx\n3\n'
assert_rc 0 grep -qxF -- "-u nginx -p err -n 100 --no-pager" "${JRN_LOG}"

: > "${JRN_LOG}"
assert_rc 0 act run_unit_journal <<< $'nginx\n4\n2\n'
assert_rc 0 grep -qxF -- "-u nginx --since 24 hours ago --no-pager" "${JRN_LOG}"

: > "${JRN_LOG}"
bad_since_out="$(act run_unit_journal <<< $'nginx\n4\n4\n-bad\n2 hours ago\n' 2>&1)"
assert_contains "${bad_since_out}" "时间表达式非法" "前导 - 的自定义 --since 被拦截"
assert_rc 0 grep -qxF -- "-u nginx --since 2 hours ago --no-pager" "${JRN_LOG}"

: > "${JRN_LOG}"
follow_out="$(act run_unit_journal <<< $'nginx\n5\n' 2>&1)"
assert_rc 0 grep -qxF -- "-u nginx -f" "${JRN_LOG}"
assert_contains "${follow_out}" "已退出实时日志追踪" "journalctl -f 收到 Ctrl-C(130) 优雅返回不杀主进程"

# ============ 7. US-41: 关键服务审计动态纳入已安装核心服务 ============
svc_out="$(diag_key_services)"
assert_contains_all "${svc_out}" "diag_key_services 动态探测" \
  "ssh" "ufw" "fail2ban" "unattended-upgrades" "cron" "apt-daily-upgrade.timer" "chrony" "docker" "nginx"
assert_not_contains "${svc_out}" "caddy" "未安装的 caddy 不应出现在审计输出"
assert_not_contains "${svc_out}" "redis-server" "未安装的 redis-server 不应出现在审计输出"

# ============ 8. US-42: 终检报告 0600 权限与覆写前基线差异对比 ============
rm -f -- "${REPORT}"
printf 'no\n' > "${SSHD_PWD_VAL}"
printf '23456\n' > "${SSHD_PORT_VAL}"
REAL_CHMOD="$(command -v chmod)"
export REAL_CHMOD
make_mock_bin chmod '
echo "$*" >> "${TEST_TMP}/chmod_calls.log"
"${REAL_CHMOD}" "$@"'
hash -r
: > "${TEST_TMP}/chmod_calls.log"

# 首次生成报告
run_cap run_verify
assert_true "终检报告已生成" test -s "${REPORT}"
assert_rc 0 grep -qE '^600 .*/vps-init-report\.md\.tmp\.' "${TEST_TMP}/chmod_calls.log"
if [[ "$(uname -s)" == "Linux" ]]; then
  rep_mode="$(stat -c '%a' "${REPORT}")"
  assert_eq "${rep_mode}" "600" "Linux 上报告文件权限严格为 600"
fi
rm -f -- "${MOCK_BIN}/chmod"
hash -r

# 第二次运行无变化 -> 无基线漂移
run_cap run_verify
assert_contains "${CAP_OUT}" "与上次终检结果一致，无基线漂移" "无变化时提示无基线漂移"

# 引入变化（开启密码登录） -> 报出新增 [X] 与消失 [OK]
printf 'yes\n' > "${SSHD_PWD_VAL}"
run_cap run_verify
assert_contains_all "${CAP_OUT}" "基线漂移对比" \
  "较上次终检变化" "- [OK] passwordauthentication = no" "+ [X] passwordauthentication = yes"

# 确保没有创建任何项目私有状态文件
assert_true "无私有状态文件残留" test ! -e "${TEST_TMP}/.vps-init.conf" -a ! -e "${TEST_TMP}/root/.vps-init.conf"

finish_test_file "test_day2_preview_restore_verify"
