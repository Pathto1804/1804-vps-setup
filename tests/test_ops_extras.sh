#!/usr/bin/env bash
set -uo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=tests/lib/mock_env.sh
source "${REPO_ROOT}/tests/lib/mock_env.sh"

setup_test_env
load_script_functions "${REPO_ROOT}/00-tui.sh"

# ============ 1. 菜单 2 项 5：系统安全清理 ============
APT_CACHE_DIR="${TEST_TMP}/apt_archives"
mkdir -p "${APT_CACHE_DIR}"
printf 'dummy-deb' > "${APT_CACHE_DIR}/foo.deb"

APT_CALLS="${TEST_TMP}/apt_calls.log"
JRN_CALLS="${TEST_TMP}/journal_calls.log"
export APT_CALLS JRN_CALLS

make_mock_bin du 'echo "42M	${1:-}"'

# 1a. 无孤立包跳过 autoremove，确认 clean，无 journalctl 时跳过日志瘦身
: > "${APT_CALLS}"
make_mock_bin apt-get '
echo "$*" >> "${APT_CALLS}"
if [[ "${1:-}" == "-s" && "${2:-}" == "autoremove" ]]; then
  echo "0 upgraded, 0 newly installed, 0 to remove and 0 not upgraded."
  exit 0
fi
exit 0
'
# 缩小 PATH 排除宿主机可能存在的 journalctl，并打桩非 systemd 环境
systemd_present() { return 1; }
SAVED_PATH="${PATH}"
NARROW_BIN="${TEST_TMP}/narrow_bin"
mkdir -p "${NARROW_BIN}"
for tool in bash awk sed grep tr cat mkdir mv rm chmod cp cmp find sort tail head wc basename dirname mktemp du; do
  tool_path="$(command -v "${tool}" 2>/dev/null || true)"
  if [[ -n "${tool_path}" ]]; then
    printf '#!/bin/sh\nexec "%s" "$@"\n' "${tool_path}" > "${NARROW_BIN}/${tool}"
    chmod +x "${NARROW_BIN}/${tool}"
  fi
done
export PATH="${MOCK_BIN}:${NARROW_BIN}"

# 回车采用 clean 默认值 y
rc=0
clean_out="$(base_do_clean <<< "" 2>&1)" || rc=$?
export PATH="${SAVED_PATH}"

assert_eq "${rc}" "0" "无孤立包且无 journalctl 时 base_do_clean 返回 0"
assert_rc 0 grep -qF -- "-s autoremove" "${APT_CALLS}"
assert_rc 1 grep -qF -- "autoremove -y" "${APT_CALLS}"
assert_rc 0 grep -qF -- "clean" "${APT_CALLS}"
if [[ "${clean_out}" == *"跳过日志裁剪"* ]]; then
  TEST_PASS=$((TEST_PASS + 1))
else
  TEST_FAIL=$((TEST_FAIL + 1))
  printf 'FAIL: 无 systemd/journalctl 时应提示跳过日志裁剪\n' >&2
fi

# 1b. 有孤立包且均答 n（不删、不 clean、不裁剪日志）
: > "${APT_CALLS}"
: > "${JRN_CALLS}"
make_mock_bin apt-get '
echo "$*" >> "${APT_CALLS}"
if [[ "${1:-}" == "-s" && "${2:-}" == "autoremove" ]]; then
  cat <<EOF
Remv old-lib [1.0]
Remv unused-pkg [2.0]
EOF
  exit 0
fi
exit 0
'
systemd_present() { return 0; }
make_mock_bin journalctl '
echo "$*" >> "${JRN_CALLS}"
if [[ "${1:-}" == "--disk-usage" ]]; then
  echo "Archived and active journals take up 120.0M in the file system."
fi
exit 0
'

rc=0
clean_n_out="$(printf 'n\nn\nn\n' | base_do_clean 2>&1)" || rc=$?
assert_eq "${rc}" "0" "有孤立包但全部答 n 时 base_do_clean 返回 0"
if [[ "${clean_n_out}" == *"old-lib"* && "${clean_n_out}" == *"unused-pkg"* ]]; then
  TEST_PASS=$((TEST_PASS + 1))
else
  TEST_FAIL=$((TEST_FAIL + 1))
  printf 'FAIL: 有孤立包时应列出待移除包名\n' >&2
fi
assert_rc 1 grep -qF -- "autoremove -y" "${APT_CALLS}"
assert_rc 1 grep -qF -- "clean" "${APT_CALLS}"
assert_rc 1 grep -qF -- "--vacuum-time=7d" "${JRN_CALLS}"

# 1c. 有孤立包且全部答 y：执行 autoremove -y、clean 与 journalctl --vacuum-time=7d --vacuum-size=100M
: > "${APT_CALLS}"
: > "${JRN_CALLS}"
assert_rc 0 base_do_clean <<< $'y\ny\ny\n'
assert_rc 0 grep -qF -- "autoremove -y" "${APT_CALLS}"
assert_rc 0 grep -qF -- "clean" "${APT_CALLS}"
assert_rc 0 grep -qF -- "--vacuum-time=7d --vacuum-size=100M" "${JRN_CALLS}"

# ============ 2. 菜单 8 项 3：IPv4 / IPv6 优先级切换（/etc/gai.conf） ============
GAI_CONF="${TEST_TMP}/etc/gai.conf"
BK_ROOT="${TEST_TMP}/vps-init-backups"
SYSCTL_LOG="${TEST_TMP}/sysctl_calls.log"
: > "${SYSCTL_LOG}"
export SYSCTL_LOG
make_mock_bin sysctl 'echo "$*" >> "${SYSCTL_LOG}"; exit 0'

# 2a. /etc/gai.conf 不存在时：探测为默认，答 n 不创建，答 y 创建并生效
assert_rc 1 gai_ipv4_preferred
assert_eq "$(gai_state)" "IPv6 优先（系统默认）" "gai.conf 不存在时探测为 IPv6 优先（系统默认）"

assert_rc 0 net_do_toggle_gai <<< "n"
if [[ ! -e "${GAI_CONF}" ]]; then
  TEST_PASS=$((TEST_PASS + 1))
else
  TEST_FAIL=$((TEST_FAIL + 1))
  printf 'FAIL: 答 n 时不应创建 %s\n' "${GAI_CONF}" >&2
fi

assert_rc 0 net_do_toggle_gai <<< "y"
assert_rc 0 gai_ipv4_preferred
assert_eq "$(gai_state)" "IPv4 优先" "创建 gai.conf 后探测为 IPv4 优先"
assert_rc 0 grep -qxF "precedence ::ffff:0:0/96 100" "${GAI_CONF}"

# 2b. 已有自定义规则与注释的 gai.conf：切换为 IPv4 优先时不破坏已有规则，切回默认前先备份并移除该行
rm -f -- "${GAI_CONF}"
rm -rf -- "${BK_ROOT}"
mkdir -p "$(dirname "${GAI_CONF}")"
cat > "${GAI_CONF}" <<'EOF'
# 系统注释必须保留
#precedence ::ffff:0:0/96  100
label ::1/128       0
precedence ::1/128  50
EOF

assert_rc 1 gai_ipv4_preferred
assert_rc 0 net_do_toggle_gai <<< "y"
assert_rc 0 gai_ipv4_preferred
assert_rc 0 grep -qxF "# 系统注释必须保留" "${GAI_CONF}"
assert_rc 0 grep -qxF "label ::1/128       0" "${GAI_CONF}"
assert_rc 0 grep -qxF "precedence ::1/128  50" "${GAI_CONF}"
assert_rc 0 grep -qxF "precedence ::ffff:0:0/96 100" "${GAI_CONF}"

# 清空旧备份后测试「切回默认前先备份并移除该行」
rm -rf -- "${BK_ROOT}"
sleep 1
assert_rc 0 net_do_toggle_gai <<< "y"
assert_rc 1 gai_ipv4_preferred
assert_eq "$(gai_state)" "IPv6 优先（系统默认）" "移除行后恢复系统默认"
assert_rc 0 grep -qxF "# 系统注释必须保留" "${GAI_CONF}"
assert_rc 0 grep -qxF "#precedence ::ffff:0:0/96  100" "${GAI_CONF}"
assert_rc 0 grep -qxF "label ::1/128       0" "${GAI_CONF}"
assert_rc 0 grep -qxF "precedence ::1/128  50" "${GAI_CONF}"
assert_rc 1 grep -qE '^[[:space:]]*precedence[[:space:]]+::ffff:0:0/96[[:space:]]+100' "${GAI_CONF}"

bk_file="$(find "${BK_ROOT}" -type f -name 'gai.conf' | head -n 1 || true)"
if [[ -n "${bk_file}" ]] && grep -qxF "precedence ::ffff:0:0/96 100" "${bk_file}"; then
  TEST_PASS=$((TEST_PASS + 1))
else
  TEST_FAIL=$((TEST_FAIL + 1))
  printf 'FAIL: 切回默认前应先将原 gai.conf 备份到 %s\n' "${BK_ROOT}" >&2
fi

if [[ ! -s "${SYSCTL_LOG}" ]]; then
  TEST_PASS=$((TEST_PASS + 1))
else
  TEST_FAIL=$((TEST_FAIL + 1))
  printf 'FAIL: 切换 /etc/gai.conf 绝不应调用 sysctl，实际调用：\n%s\n' "$(cat "${SYSCTL_LOG}")" >&2
fi

# ============ 3. 菜单 2 项 7：Docker 受控第三方脚本 ============
export TMPDIR="${TEST_TMP}"
DOCKER_STUB_LOG="${TEST_TMP}/docker_stub.log"
CURL_STUB_LOG="${TEST_TMP}/curl_stub.log"
export DOCKER_STUB_LOG CURL_STUB_LOG

# 3a. docker_state 探针：未安装 / systemd 运行中 / systemd 未运行 / 非 systemd
SAVED_PATH_DOC="${PATH}"
NARROW_DOC_BIN="${TEST_TMP}/narrow_doc_bin"
mkdir -p "${NARROW_DOC_BIN}"
for tool in bash awk sed grep tr cat mkdir mv rm chmod cp cmp find sort tail head wc basename dirname mktemp; do
  tool_path="$(command -v "${tool}" 2>/dev/null || true)"
  if [[ -n "${tool_path}" ]]; then
    printf '#!/bin/sh\nexec "%s" "$@"\n' "${tool_path}" > "${NARROW_DOC_BIN}/${tool}"
    chmod +x "${NARROW_DOC_BIN}/${tool}"
  fi
done
export PATH="${MOCK_BIN}:${NARROW_DOC_BIN}"
rm -f -- "${MOCK_BIN}/docker"
assert_eq "$(docker_state)" "未安装" "未安装 docker 时 docker_state 返回未安装"
export PATH="${SAVED_PATH_DOC}"

make_mock_bin docker '
if [[ "${1:-}" == "--version" ]]; then
  echo "Docker version 28.0.1, build 123456"
  exit 0
fi
if [[ "${1:-}" == "info" ]]; then
  exit 1
fi
exit 0
'
systemd_present() { return 0; }
make_mock_bin systemctl '
if [[ "${1:-}" == "is-active" && "${2:-}" == "docker" ]]; then
  echo "active"
  exit 0
fi
exit 0
'
assert_eq "$(docker_state)" "已安装（28.0.1，运行中）" "systemd active 时 docker_state 识别版本与运行状态"

make_mock_bin systemctl '
if [[ "${1:-}" == "is-active" && "${2:-}" == "docker" ]]; then
  echo "inactive"
  exit 3
fi
exit 0
'
assert_eq "$(docker_state)" "已安装（28.0.1，inactive）" "systemd inactive 时 docker_state 识别未运行状态"

systemd_present() { return 1; }
assert_eq "$(docker_state)" "已安装（28.0.1，非 systemd/未运行）" "非 systemd 且 docker info 失败时降级提示"

# 3b. 默认取消（选 0 或选 1 后回车默认 n）均不触发 curl 下载
: > "${CURL_STUB_LOG}"
: > "${DOCKER_STUB_LOG}"
make_mock_bin sshd 'echo "port 23456"'
make_mock_bin ufw '
if [[ "${1:-}" == "status" && "${2:-}" == "verbose" ]]; then
  printf "Status: active\nDefault: deny (incoming), allow (outgoing), disabled (routed)\n23456/tcp ALLOW IN Anywhere\n"
  exit 0
fi
if [[ "${1:-}" == "status" && "${2:-}" == "numbered" ]]; then
  printf "Status: active\n[ 1] 23456/tcp ALLOW IN Anywhere\n"
  exit 0
fi
if [[ "${1:-}" == "status" ]]; then
  printf "Status: active\n"
  exit 0
fi
exit 0
'
make_mock_bin curl '
echo "$*" >> "${CURL_STUB_LOG}"
out=""
while (( $# > 0 )); do
  if [[ "$1" == "-o" ]]; then
    out="$2"
    shift 2
    continue
  fi
  shift
done
cat > "${out}" <<'\''INNER'\''
#!/usr/bin/env bash
echo "RUN_ARGS:$*" >> "${DOCKER_STUB_LOG}"
INNER
exit 0
'

assert_rc 0 act base_do_docker <<< $'0\n'
assert_rc 0 act base_do_docker <<< $'1\n\n'
if [[ ! -s "${CURL_STUB_LOG}" && ! -s "${DOCKER_STUB_LOG}" ]]; then
  TEST_PASS=$((TEST_PASS + 1))
else
  TEST_FAIL=$((TEST_FAIL + 1))
  printf 'FAIL: 选 0 或默认回车 n 不应触发下载与执行\n' >&2
fi

# 3c. 安装模式（1 + y）：透传 --close-firewall false，UFW 复查通过且无临时脚本残留
: > "${CURL_STUB_LOG}"
: > "${DOCKER_STUB_LOG}"
assert_rc 0 act base_do_docker <<< $'1\ny\n'
assert_rc 0 grep -qF -- "-fsSL" "${CURL_STUB_LOG}"
assert_rc 0 grep -qF -- "${LINUXMIRRORS_DOCKER_URL}" "${CURL_STUB_LOG}"
assert_rc 0 grep -qxF -- "RUN_ARGS:--close-firewall false" "${DOCKER_STUB_LOG}"
leftover_tmp="$(find "${TEST_TMP}" -maxdepth 1 -name 'linuxmirrors.*.sh' 2>/dev/null || true)"
assert_eq "${leftover_tmp}" "" "exec_linuxmirrors_script 执行后应清理临时脚本"

# 3d. 仅配置镜像加速器（2 + y）：透传 --only-registry
: > "${CURL_STUB_LOG}"
: > "${DOCKER_STUB_LOG}"
assert_rc 0 act base_do_docker <<< $'2\ny\n'
assert_rc 0 grep -qxF -- "RUN_ARGS:--only-registry" "${DOCKER_STUB_LOG}"

# 3e. mirror_execute_linuxmirrors 共用执行器：拉取 LINUXMIRRORS_URL 且无额外参数
: > "${CURL_STUB_LOG}"
: > "${DOCKER_STUB_LOG}"
assert_rc 0 act mirror_execute_linuxmirrors
assert_rc 0 grep -qF -- "${LINUXMIRRORS_URL}" "${CURL_STUB_LOG}"
assert_rc 0 grep -qxF -- "RUN_ARGS:" "${DOCKER_STUB_LOG}"

# 3f. curl 下载失败：返回 1 并清理临时文件
make_mock_bin curl 'exit 22'
assert_rc 1 act base_do_docker <<< $'1\ny\n'
leftover_tmp="$(find "${TEST_TMP}" -maxdepth 1 -name 'linuxmirrors.*.sh' 2>/dev/null || true)"
assert_eq "${leftover_tmp}" "" "curl 失败时应清理临时脚本"

# 3g. 事后 UFW 复查：若执行前 active 执行后被第三方脚本关闭，必须告警并返回 1
UFW_STATE_FILE="${TEST_TMP}/ufw_state_flag"
printf 'active\n' > "${UFW_STATE_FILE}"
export UFW_STATE_FILE
make_mock_bin ufw '
st="$(cat "${UFW_STATE_FILE}")"
if [[ "${1:-}" == "status" && "${2:-}" == "verbose" ]]; then
  if [[ "${st}" == "active" ]]; then
    printf "Status: active\n23456/tcp ALLOW IN Anywhere\n"
  else
    printf "Status: %s\n" "${st}"
  fi
  exit 0
fi
if [[ "${1:-}" == "status" && "${2:-}" == "numbered" ]]; then
  printf "Status: %s\n" "${st}"
  exit 0
fi
if [[ "${1:-}" == "status" ]]; then
  printf "Status: %s\n" "${st}"
  exit 0
fi
exit 0
'
make_mock_bin curl '
out=""
while (( $# > 0 )); do
  if [[ "$1" == "-o" ]]; then out="$2"; shift 2; continue; fi
  shift
done
cat > "${out}" <<'\''INNER'\''
#!/usr/bin/env bash
printf "inactive\n" > "${UFW_STATE_FILE}"
INNER
exit 0
'
rc=0
ufw_drop_out="$(act base_do_docker <<< $'1\ny\n' 2>&1)" || rc=$?
assert_eq "${rc}" "1" "第三方脚本意外关闭 UFW 时 base_do_docker 应返回 1"
if [[ "${ufw_drop_out}" == *"安全告警"* && "${ufw_drop_out}" == *"ufw allow 23456/tcp"* ]]; then
  TEST_PASS=$((TEST_PASS + 1))
else
  TEST_FAIL=$((TEST_FAIL + 1))
  printf 'FAIL: UFW 被关闭时应输出恢复告警，实际：\n%s\n' "${ufw_drop_out}" >&2
fi

finish_test_file "test_ops_extras"
