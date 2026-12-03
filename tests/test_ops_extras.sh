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

finish_test_file "test_ops_extras"
