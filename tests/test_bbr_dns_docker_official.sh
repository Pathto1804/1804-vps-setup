#!/usr/bin/env bash
set -uo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=tests/lib/mock_env.sh
source "${REPO_ROOT}/tests/lib/mock_env.sh"

setup_test_env
load_script_functions "${REPO_ROOT}/00-tui.sh"

# ============ 隔离路径 ============
BK_ROOT="${TEST_TMP}/vps-init-backups"
BBR_CONF="${TEST_TMP}/etc/sysctl.d/99-bbr.conf"
GAI_CONF="${TEST_TMP}/etc/gai.conf"
RESOLV_CONF="${TEST_TMP}/etc/resolv.conf"
OS_RELEASE_FILE="${TEST_TMP}/etc/os-release"
DOCKER_KEYRING="${TEST_TMP}/etc/apt/keyrings/docker.asc"
DOCKER_APT_LIST="${TEST_TMP}/etc/sources.list.d/docker.list"
DOCKER_DAEMON_JSON="${TEST_TMP}/etc/docker/daemon.json"
DOCKER_DOWNLOAD_BASE="https://download.docker.com/linux"
mkdir -p "${TEST_TMP}/etc/sysctl.d" "${TEST_TMP}/etc/apt/keyrings" "${TEST_TMP}/etc/sources.list.d" "${TEST_TMP}/etc/docker"

AUDIT_LOG_FILE="${TEST_TMP}/audit.log"
: > "${AUDIT_LOG_FILE}"
export AUDIT_LOG_FILE
make_mock_bin logger 'echo "$*" >> "${AUDIT_LOG_FILE}"; exit 0'

# ============ 1. 移除第三方 BBR 引流站点验证 ============
assert_rc 1 grep -qF "omnitt.com" "${REPO_ROOT}/00-tui.sh"
assert_rc 1 grep -qF "BBR_SITE" "${REPO_ROOT}/00-tui.sh"
assert_rc 1 grep -qF "bbr_external_notes" "${REPO_ROOT}/00-tui.sh"
assert_rc 1 grep -rnE "omnitt\.com|BBR_SITE|bbr_external_notes" "${REPO_ROOT}/src/00-tui"

# ============ 2. 原生两行 BBR 开关（开启 / 关闭 / 内核不支持 / 失败回滚） ============
SYSCTL_STATE_DIR="${TEST_TMP}/sysctl_state"
SYSCTL_LOG="${TEST_TMP}/sysctl_calls.log"
mkdir -p "${SYSCTL_STATE_DIR}"
printf 'cubic\n' > "${SYSCTL_STATE_DIR}/cc"
printf 'fq_codel\n' > "${SYSCTL_STATE_DIR}/qdisc"
printf 'reno cubic bbr\n' > "${SYSCTL_STATE_DIR}/avail"
printf '0\n' > "${SYSCTL_STATE_DIR}/fail_p"
printf '0\n' > "${SYSCTL_STATE_DIR}/ignore_p"
: > "${SYSCTL_LOG}"
export SYSCTL_STATE_DIR SYSCTL_LOG BBR_CONF

make_mock_bin sysctl '
echo "$*" >> "${SYSCTL_LOG}"
case "${1:-}" in
  -n)
    case "${2:-}" in
      net.ipv4.tcp_congestion_control) cat "${SYSCTL_STATE_DIR}/cc" ;;
      net.core.default_qdisc)          cat "${SYSCTL_STATE_DIR}/qdisc" ;;
      net.ipv4.tcp_available_congestion_control) cat "${SYSCTL_STATE_DIR}/avail" ;;
      *) exit 1 ;;
    esac
    exit 0 ;;
  -p)
    [[ "$(cat "${SYSCTL_STATE_DIR}/fail_p")" == "1" ]] && exit 1
    [[ "$(cat "${SYSCTL_STATE_DIR}/ignore_p")" == "1" ]] && exit 0
    f="${2:-}"
    if [[ -f "${f}" ]]; then
      cc="$(awk -F= "/tcp_congestion_control/{gsub(/^[[:space:]]+|[[:space:]]+$/,\"\",\$2); print \$2}" "${f}")"
      qd="$(awk -F= "/default_qdisc/{gsub(/^[[:space:]]+|[[:space:]]+$/,\"\",\$2); print \$2}" "${f}")"
      [[ -n "${cc}" ]] && printf "%s\n" "${cc}" > "${SYSCTL_STATE_DIR}/cc"
      [[ -n "${qd}" ]] && printf "%s\n" "${qd}" > "${SYSCTL_STATE_DIR}/qdisc"
    fi
    exit 0 ;;
  -w)
    kv="${2:-}"
    case "${kv}" in
      net.ipv4.tcp_congestion_control=*) printf "%s\n" "${kv#*=}" > "${SYSCTL_STATE_DIR}/cc" ;;
      net.core.default_qdisc=*)          printf "%s\n" "${kv#*=}" > "${SYSCTL_STATE_DIR}/qdisc" ;;
    esac
    exit 0 ;;
  *)
    printf "net.ipv4.tcp_congestion_control = %s\n" "$(cat "${SYSCTL_STATE_DIR}/cc")"
    printf "net.core.default_qdisc = %s\n" "$(cat "${SYSCTL_STATE_DIR}/qdisc")"
    exit 0 ;;
esac'
make_mock_bin modprobe 'exit 1'

# 2a. 开启原生 BBR：严格写入两行并生效
rm -f -- "${BBR_CONF}"
: > "${SYSCTL_LOG}"
: > "${AUDIT_LOG_FILE}"
run_cap act bbr_do_toggle <<< $'y\n'
assert_eq "${CAP_RC}" "0" "bbr_do_toggle 开启原生 BBR 返回 0"
assert_eq "$(cat "${BBR_CONF}")" $'net.core.default_qdisc = fq\nnet.ipv4.tcp_congestion_control = bbr' "99-bbr.conf 严格只写两行标准参数"
assert_eq "$(cat "${SYSCTL_STATE_DIR}/cc")" "bbr" "生效后 cc=bbr"
assert_eq "$(cat "${SYSCTL_STATE_DIR}/qdisc")" "fq" "生效后 qdisc=fq"
assert_rc 0 grep -qF -- "-p ${BBR_CONF}" "${SYSCTL_LOG}"
assert_rc 0 grep -qF -- "action=bbr_toggle" "${AUDIT_LOG_FILE}"
assert_rc 0 grep -qF -- "mode=enable" "${AUDIT_LOG_FILE}"

# 2b. bbr_menu 状态区不再显示“非本程序写入”，并展示 4 个操作项
m_bbr="$(COLUMNS=80 act bbr_menu <<< $'0\n')"
assert_contains_all "${m_bbr}" "bbr_menu 4 项" "已存在" "开启 / 关闭原生 BBR" "查看 DNS 解析配置与出站优先级验证"
assert_not_contains "${m_bbr}" "非本程序写入" "bbr_menu 不应再显示非本程序写入"
assert_not_contains "${m_bbr}" "omnitt" "bbr_menu 不应再包含 omnitt"

# 2c. 关闭原生 BBR：先备份、移除文件并切回 cubic
rm -rf -- "${BK_ROOT}"
: > "${AUDIT_LOG_FILE}"
run_cap act bbr_do_toggle <<< $'y\n'
assert_eq "${CAP_RC}" "0" "bbr_do_toggle 关闭原生 BBR 返回 0"
assert_true "关闭后 99-bbr.conf 应已移除" test ! -e "${BBR_CONF}"
assert_backup_has "${BK_ROOT}" "99-bbr.conf" "net.ipv4.tcp_congestion_control = bbr" "关闭前应先备份 99-bbr.conf"
assert_eq "$(cat "${SYSCTL_STATE_DIR}/cc")" "cubic" "关闭后切回 cubic"
assert_rc 0 grep -qF -- "mode=disable" "${AUDIT_LOG_FILE}"

# 2d. 内核不支持 BBR：拒绝写入并返回 1
printf 'reno cubic\n' > "${SYSCTL_STATE_DIR}/avail"
rm -f -- "${BBR_CONF}"
run_cap act bbr_do_toggle <<< $'y\n'
assert_eq "${CAP_RC}" "1" "内核不支持 BBR 时拒绝写入返回 1"
assert_contains "${CAP_OUT}" "不支持 BBR" "应提示内核不支持 BBR"
assert_true "内核不支持时不应创建 99-bbr.conf" test ! -e "${BBR_CONF}"

# 2e. sysctl -p 失败：新建场景自动删除回滚
printf 'reno cubic bbr\n' > "${SYSCTL_STATE_DIR}/avail"
printf '1\n' > "${SYSCTL_STATE_DIR}/fail_p"
: > "${AUDIT_LOG_FILE}"
run_cap act bbr_do_toggle <<< $'y\n'
assert_eq "${CAP_RC}" "1" "sysctl -p 失败应返回 1"
assert_contains "${CAP_OUT}" "已自动回滚" "sysctl -p 失败应提示已自动回滚"
assert_true "新建失败回滚后不应残留 99-bbr.conf" test ! -e "${BBR_CONF}"
assert_rc 0 grep -qF -- "result=rollback" "${AUDIT_LOG_FILE}"

# 2f. sysctl -p 成功但复查未变成 bbr/fq：覆盖旧文件场景恢复原内容
printf '0\n' > "${SYSCTL_STATE_DIR}/fail_p"
printf '1\n' > "${SYSCTL_STATE_DIR}/ignore_p"
printf 'cubic\n' > "${SYSCTL_STATE_DIR}/cc"
printf 'fq_codel\n' > "${SYSCTL_STATE_DIR}/qdisc"
printf '# old custom comment\n' > "${BBR_CONF}"
: > "${AUDIT_LOG_FILE}"
run_cap act bbr_do_toggle <<< $'y\n'
assert_eq "${CAP_RC}" "1" "复查未达标应返回 1"
assert_eq "$(cat "${BBR_CONF}")" "# old custom comment" "复查失败应回滚恢复原 99-bbr.conf 内容"
assert_eq "$(cat "${SYSCTL_STATE_DIR}/cc")" "cubic" "复查失败应保持/恢复原 cc"
assert_rc 0 grep -qF -- "result=rollback" "${AUDIT_LOG_FILE}"
printf '0\n' > "${SYSCTL_STATE_DIR}/ignore_p"

# ============ 3. DNS 解析配置与出站优先级验证（纯本地只读，零外网） ============
install_net_spy
cat > "${RESOLV_CONF}" <<'EOF'
# generated comment
nameserver 1.1.1.1
nameserver 8.8.8.8
search example.internal
options timeout:2
EOF
cat > "${GAI_CONF}" <<'EOF'
# comment
precedence ::ffff:0:0/96 100
EOF
systemd_present() { return 0; }
make_mock_bin resolvectl 'echo "Link 2 (eth0): 1.1.1.1 8.8.8.8"'
make_mock_bin getent '
if [[ "${1:-}" == "ahosts" && "${2:-}" == "localhost" ]]; then
  printf "127.0.0.1       STREAM localhost\n::1             STREAM localhost\n"
  exit 0
fi
exit 2'
run_cap net_do_dns_check
assert_eq "${CAP_RC}" "0" "net_do_dns_check 返回 0"
assert_contains_all "${CAP_OUT}" "net_do_dns_check 输出" \
  "nameserver 1.1.1.1" "search example.internal" "options timeout:2" \
  "Link 2 (eth0): 1.1.1.1 8.8.8.8" "IPv4 优先" "precedence ::ffff:0:0/96 100" \
  "127.0.0.1" "getent ahosts deb.debian.org"
assert_no_net_calls "net_do_dns_check 绝不能调用任何网络命令"

# 符号链接 resolv.conf 与非 systemd 降级
rm -f -- "${RESOLV_CONF}"
ln -s "${TEST_TMP}/etc/real-resolv.conf" "${RESOLV_CONF}"
printf 'nameserver 9.9.9.9\n' > "${TEST_TMP}/etc/real-resolv.conf"
systemd_present() { return 1; }
run_cap net_do_dns_check
assert_eq "${CAP_RC}" "0" "非 systemd 下 net_do_dns_check 降级返回 0"
assert_contains_all "${CAP_OUT}" "符号链接与降级" "符号链接" "nameserver 9.9.9.9" "已跳过"
assert_no_net_calls "非 systemd net_do_dns_check 也不得调用网络命令"

# ============ 4. Docker 官方 APT 仓库标准安装路径 ============
APT_CALLS="${TEST_TMP}/apt_calls.log"
CURL_CALLS="${TEST_TMP}/curl_calls.log"
SVC_CALLS="${TEST_TMP}/svc_calls.log"
UFW_STATE_FILE="${TEST_TMP}/ufw_state_flag"
: > "${APT_CALLS}"; : > "${CURL_CALLS}"; : > "${SVC_CALLS}"
printf 'active\n' > "${UFW_STATE_FILE}"
export APT_CALLS CURL_CALLS SVC_CALLS UFW_STATE_FILE

make_mock_bin dpkg '[[ "${1:-}" == "--print-architecture" ]] && { echo "amd64"; exit 0; }; exit 1'
make_mock_bin dpkg-query '
for pkg in "$@"; do
  [[ "${pkg}" == -* ]] && continue
  printf "%s\tinstall ok installed\n" "${pkg}"
done
exit 0'
make_mock_bin apt-get 'echo "$*" >> "${APT_CALLS}"; exit 0'
make_mock_bin sshd 'echo "port 23456"'
make_mock_bin ufw '
st="$(cat "${UFW_STATE_FILE}")"
if [[ "${1:-}" == "status" && "${2:-}" == "verbose" ]]; then
  if [[ "${st}" == "active" ]]; then printf "Status: active\n23456/tcp ALLOW IN Anywhere\n"; else printf "Status: %s\n" "${st}"; fi
  exit 0
fi
if [[ "${1:-}" == "status" && "${2:-}" == "numbered" ]]; then
  if [[ "${st}" == "active" ]]; then printf "Status: active\n[ 1] 23456/tcp ALLOW IN Anywhere\n"; else printf "Status: %s\n" "${st}"; fi
  exit 0
fi
printf "Status: %s\n" "${st}"; exit 0'
make_mock_bin systemctl 'echo "$*" >> "${SVC_CALLS}"; exit 0'
systemd_present() { return 0; }

# 4a. 非 Debian/Ubuntu 系统拦截
cat > "${OS_RELEASE_FILE}" <<'EOF'
ID=alpine
VERSION_CODENAME=v3.19
EOF
run_cap act base_do_docker <<< $'3\n'
assert_eq "${CAP_RC}" "1" "非 Debian/Ubuntu 应拒绝官方 Docker APT 安装"
assert_contains "${CAP_OUT}" "仅支持 Debian/Ubuntu" "应明确提示发行版不支持"
assert_true "发行版拦截时不应写 docker.list" test ! -e "${DOCKER_APT_LIST}"

# 4b. Debian 12 bookworm 完整官方仓库安装流程
cat > "${OS_RELEASE_FILE}" <<'EOF'
ID=debian
VERSION_ID="12"
VERSION_CODENAME=bookworm
EOF
make_mock_bin curl '
echo "$*" >> "${CURL_CALLS}"
out=""
while (( $# > 0 )); do
  if [[ "$1" == "-o" ]]; then out="$2"; shift 2; continue; fi
  shift
done
printf "%s\n" "-----BEGIN PGP PUBLIC KEY BLOCK-----" > "${out}"
exit 0'
: > "${AUDIT_LOG_FILE}"
rm -f -- "${DOCKER_KEYRING}" "${DOCKER_APT_LIST}"
run_cap act base_do_docker <<< $'3\ny\n'
assert_eq "${CAP_RC}" "0" "base_do_docker 选项 3 官方源安装返回 0"
assert_rc 0 grep -qF -- "${DOCKER_DOWNLOAD_BASE}/debian/gpg" "${CURL_CALLS}"
assert_true "GPG 公钥应非空落盘" test -s "${DOCKER_KEYRING}"
assert_eq "$(cat "${DOCKER_APT_LIST}")" "deb [arch=amd64 signed-by=${DOCKER_KEYRING}] ${DOCKER_DOWNLOAD_BASE}/debian bookworm stable" "docker.list 内容精确匹配"
assert_rc 0 grep -qF -- "update" "${APT_CALLS}"
assert_rc 0 grep -qF -- "install -y docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin" "${APT_CALLS}"
assert_rc 0 grep -qF -- "enable --now docker" "${SVC_CALLS}"
assert_contains "${CAP_OUT}" "绕过 UFW" "官方安装收尾仍应输出 Docker 绕过 UFW 警示"
assert_rc 0 grep -qF -- "action=docker_install_official" "${AUDIT_LOG_FILE}"

# 4c. GPG 下载内容为空 -> 拦截且不残留临时文件
make_mock_bin curl '
out=""
while (( $# > 0 )); do
  if [[ "$1" == "-o" ]]; then out="$2"; shift 2; continue; fi
  shift
done
: > "${out}"
exit 0'
rm -f -- "${DOCKER_KEYRING}" "${DOCKER_APT_LIST}"
run_cap act docker_install_official <<< $'y\n'
assert_eq "${CAP_RC}" "1" "空 GPG 下载应中止返回 1"
assert_true "空 GPG 下载不应落盘 docker.asc 或 docker.list" test ! -e "${DOCKER_KEYRING}" -a ! -e "${DOCKER_APT_LIST}"
leftover_gpg="$(find "$(dirname "${DOCKER_KEYRING}")" -maxdepth 1 -name '.docker-gpg.*' 2>/dev/null || true)"
assert_eq "${leftover_gpg}" "" "空 GPG 失败后应清理临时文件"

# ============ 5. Docker 容器日志轮转上限（/etc/docker/daemon.json） ============
SVC_RELOAD_RC="${TEST_TMP}/svc_reload_rc"
SVC_RESTART_RC="${TEST_TMP}/svc_restart_rc"
printf '0\n' > "${SVC_RELOAD_RC}"
printf '0\n' > "${SVC_RESTART_RC}"
: > "${SVC_CALLS}"
export SVC_RELOAD_RC SVC_RESTART_RC

make_mock_bin systemctl '
echo "$*" >> "${SVC_CALLS}"
case "${1:-}" in
  is-active) exit 0 ;;
  reload)    exit "$(cat "${SVC_RELOAD_RC}")" ;;
  restart)   exit "$(cat "${SVC_RESTART_RC}")" ;;
esac
exit 0'

# 5a. 新建 daemon.json（预设 1: 10m / 3）
rm -f -- "${DOCKER_DAEMON_JSON}"
assert_eq "$(docker_log_rotation_state)" "未配置（默认不限制）" "文件缺失时状态为未配置"
run_cap act base_do_docker <<< $'4\n1\ny\n'
assert_eq "${CAP_RC}" "0" "新建 daemon.json 日志轮转返回 0"
assert_contains "$(docker_log_rotation_state)" "max-size=10m, max-file=3" "状态探针读回 10m/3"
assert_rc 0 grep -qF -- '"log-driver": "json-file"' "${DOCKER_DAEMON_JSON}"
assert_rc 0 grep -qF -- '"max-size": "10m"' "${DOCKER_DAEMON_JSON}"
assert_rc 0 grep -qF -- '"max-file": "3"' "${DOCKER_DAEMON_JSON}"
assert_rc 0 grep -qxF -- "reload docker" "${SVC_CALLS}"

# 5b. 合并写入已有 JSON：保留 registry-mirrors 与其他字段
cat > "${DOCKER_DAEMON_JSON}" <<'EOF'
{
  "registry-mirrors": ["https://mirror.example.com"],
  "exec-opts": ["native.cgroupdriver=systemd"]
}
EOF
: > "${SVC_CALLS}"
run_cap act docker_do_log_rotation <<< $'2\ny\n'
assert_eq "${CAP_RC}" "0" "合并写入 daemon.json 返回 0"
assert_rc 0 grep -qF -- "https://mirror.example.com" "${DOCKER_DAEMON_JSON}"
assert_rc 0 grep -qF -- "native.cgroupdriver=systemd" "${DOCKER_DAEMON_JSON}"
assert_rc 0 grep -qF -- '"max-size": "50m"' "${DOCKER_DAEMON_JSON}"
assert_rc 0 grep -qF -- '"max-file": "3"' "${DOCKER_DAEMON_JSON}"

# 5c. 非法旧 JSON：拒绝盲改并保留原文件
printf '{ invalid json \n' > "${DOCKER_DAEMON_JSON}"
assert_eq "$(docker_log_rotation_state)" "配置文件 JSON 语法非法" "非法 JSON 探针识别"
run_cap act docker_do_log_rotation <<< $'1\ny\n'
assert_eq "${CAP_RC}" "1" "非法旧 JSON 应拒绝覆盖返回 1"
assert_contains "${CAP_OUT}" "JSON 语法非法" "应提示 JSON 语法非法"
assert_eq "$(cat "${DOCKER_DAEMON_JSON}")" "{ invalid json " "非法旧 JSON 原文必须原样保留"

# 5d. 自定义校验（max-size 大写转小写、非法值重问）
printf '{"registry-mirrors":["https://a.example"]}\n' > "${DOCKER_DAEMON_JSON}"
run_cap act docker_do_log_rotation <<< $'4\n20M\n4\ny\n'
assert_eq "${CAP_RC}" "0" "自定义 20M/4 返回 0"
assert_contains "$(docker_log_rotation_state)" "max-size=20m, max-file=4" "自定义大小应规范化为 20m/4"
assert_rc 0 grep -qF -- "https://a.example" "${DOCKER_DAEMON_JSON}"

# 5e. reload 失败回退 restart 成功
printf '1\n' > "${SVC_RELOAD_RC}"
printf '0\n' > "${SVC_RESTART_RC}"
: > "${SVC_CALLS}"
run_cap act docker_do_log_rotation <<< $'3\ny\n'
assert_eq "${CAP_RC}" "0" "reload 失败但 restart 成功应返回 0"
assert_rc 0 grep -qxF -- "reload docker" "${SVC_CALLS}"
assert_rc 0 grep -qxF -- "restart docker" "${SVC_CALLS}"

# 5f. reload 与 restart 均失败 -> 自动回滚原 daemon.json 并写审计日志
orig_json='{"registry-mirrors":["https://keep-me.example"],"log-driver":"json-file","log-opts":{"max-size":"10m","max-file":"2"}}'
printf '%s\n' "${orig_json}" > "${DOCKER_DAEMON_JSON}"
printf '1\n' > "${SVC_RELOAD_RC}"
printf '1\n' > "${SVC_RESTART_RC}"
: > "${AUDIT_LOG_FILE}"
run_cap act docker_do_log_rotation <<< $'3\ny\n'
assert_eq "${CAP_RC}" "1" "reload 和 restart 均失败应返回 1"
assert_contains "${CAP_OUT}" "已自动回滚" "失败应提示已自动回滚"
assert_eq "$(cat "${DOCKER_DAEMON_JSON}")" "${orig_json}" "回滚后应完整恢复原 daemon.json"
assert_rc 0 grep -qF -- "result=rollback" "${AUDIT_LOG_FILE}"

# 5g. 备份路径与恢复提示映射校验
assert_eq "$(bk_target_path "${TEST_TMP}/nonexistent/99-bbr.conf")" "${BBR_CONF}" "bk_target_path 支持 99-bbr.conf"
assert_eq "$(bk_target_path "${TEST_TMP}/nonexistent/daemon.json")" "${DOCKER_DAEMON_JSON}" "bk_target_path 支持 daemon.json"
assert_contains "$(bk_restore_hint "${TEST_TMP}/bak/99-bbr.conf" "${BBR_CONF}")" "sysctl -p" "99-bbr.conf 恢复提示含 sysctl -p"
assert_contains "$(bk_restore_hint "${TEST_TMP}/bak/daemon.json" "${DOCKER_DAEMON_JSON}")" "systemctl reload docker" "daemon.json 恢复提示含 reload docker"

finish_test_file "test_bbr_dns_docker_official"
