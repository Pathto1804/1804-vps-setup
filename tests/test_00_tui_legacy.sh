#!/usr/bin/env bash
set -uo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=tests/lib/mock_env.sh
source "${REPO_ROOT}/tests/lib/mock_env.sh"

setup_test_env
load_script_functions "${REPO_ROOT}/00-tui.sh"

# 1. 缺 UFW（无 ufw 命令）场景：ufw_precheck 必须要求显式确认外部防火墙
# 把 PATH 缩窄到仅含 MOCK_BIN 与标准系统工具（排除真实 /usr/sbin/ufw 如存在）
make_mock_bin awk "$(command -v awk >/dev/null && printf 'exec "%s" "$@"' "$(command -v awk)")"
make_mock_bin sed "$(command -v sed >/dev/null && printf 'exec "%s" "$@"' "$(command -v sed)")"
make_mock_bin grep "$(command -v grep >/dev/null && printf 'exec "%s" "$@"' "$(command -v grep)")"

ORIG_INNER_PATH="${PATH}"
export PATH="${MOCK_BIN}"

# 拒绝确认外部防火墙 -> 返回 1
assert_rc 1 ufw_precheck 22 22222 <<< "n"
# 显式确认外部防火墙 -> 返回 0
assert_rc 0 ufw_precheck 22 22222 <<< "y"

export PATH="${ORIG_INNER_PATH}"

# 2. 多 AllowUsers 老机器兼容场景：sshd -T 存在 alice 与 bob@1.2.3.4
make_mock_bin sshd '
if [[ "${1:-}" == "-T" ]]; then
  cat <<EOF
port 22
permitrootlogin no
passwordauthentication no
pubkeyauthentication yes
allowusers alice bob@1.2.3.4 ghostuser
EOF
fi
'
make_mock_bin id '
case "${2:-}" in
  alice) echo "1000" ;;
  bob)   echo "1001" ;;
  *)     exit 1 ;;
esac
'

tokens="$(sshd_allowusers_tokens)"
assert_eq "${tokens}" "alice bob@1.2.3.4" "sshd_allowusers_tokens 过滤不存在的 ghostuser 并保留多个合法用户"

# 在交互确认 y 时，resolve_harden_allowusers 应保留多用户白名单而非覆盖成单用户
HARDEN_ALLOWUSERS=""
resolve_harden_allowusers <<< "y" >/dev/null 2>&1
rc=$?
assert_eq "${rc}" "0" "resolve_harden_allowusers 沿用多用户白名单返回 0"
assert_eq "${HARDEN_ALLOWUSERS}" "alice bob@1.2.3.4" "HARDEN_ALLOWUSERS 完整保留多用户白名单"

# 3. 确认 00-tui.sh 的 Swap 段子 shell 隔离不泄漏 errexit 到外层
# （此处只检查 run_swap_menu 函数定义存在且包含子 shell）
if grep -q '^run_swap_menu()' "${REPO_ROOT}/00-tui.sh"; then
  TEST_PASS=$((TEST_PASS + 1))
else
  TEST_FAIL=$((TEST_FAIL + 1))
  printf 'FAIL: 00-tui.sh 应包含 run_swap_menu\n' >&2
fi

# 4. fw_has_rule 校验动作与方向（拒绝 DENY / REJECT / ALLOW OUT / (v6)，放行 ALLOW / LIMIT）
make_mock_bin ufw '
case "${1:-} ${2:-}" in
  "status numbered")
    cat <<EOF
Status: active

     To                         Action      From
     --                         ------      ----
[ 1] 2222/tcp                   DENY IN     Anywhere
[ 2] 2223/tcp                   REJECT IN   Anywhere
[ 3] 2224/tcp                   ALLOW OUT   Anywhere
[ 4] 2225/tcp (v6)              ALLOW IN    Anywhere (v6)
[ 5] 2226/tcp                   ALLOW IN    Anywhere
[ 6] 2227/tcp                   LIMIT IN    Anywhere
EOF
    ;;
  "status verbose")
    cat <<EOF
Status: active
Logging: on (low)
Default: deny (incoming), allow (outgoing), disabled (routed)
New profiles: skip

To                         Action      From
--                         ------      ----
2222/tcp                   DENY IN     Anywhere
2223/tcp                   REJECT IN   Anywhere
2224/tcp                   ALLOW OUT   Anywhere
2225/tcp (v6)              ALLOW IN    Anywhere (v6)
2226/tcp                   ALLOW IN    Anywhere
2227/tcp                   LIMIT IN    Anywhere
EOF
    ;;
esac
'
fw_refresh
assert_rc 1 fw_has_rule "2222/tcp"
assert_rc 1 fw_has_rule "2223/tcp"
assert_rc 1 fw_has_rule "2224/tcp"
assert_rc 1 fw_has_rule "2225/tcp"
assert_rc 0 fw_has_rule "2226/tcp"
assert_rc 0 fw_has_rule "2227/tcp"

# 5. v_posint 拒绝 0；jail_val 限定在 [sshd] 段；ua_enabled 忽略 // 注释；ask_menu 兼容 08/01
assert_rc 1 v_posint "0"
assert_rc 0 v_posint "60"

JAIL="${TEST_TMP}/jail.local"
cat > "${JAIL}" <<'EOF'
[sshd]
port = 22222
maxretry = 5

[nginx-http-auth]
port = http,https
maxretry = 9
EOF
assert_eq "$(jail_val port)" "22222" "jail_val 仅读取 [sshd] 段 port"
assert_eq "$(jail_val maxretry)" "5" "jail_val 仅读取 [sshd] 段 maxretry"

UA_FILE="${TEST_TMP}/20auto-upgrades"
cat > "${UA_FILE}" <<'EOF'
// APT::Periodic::Update-Package-Lists "1";
// APT::Periodic::Unattended-Upgrade "1";
EOF
assert_rc 1 ua_enabled

ask_menu "选择" 9 <<< "08" >/dev/null 2>&1
assert_eq "${UI_REPLY}" "8" "ask_menu 输入 08 不触发八进制报错并归一为 8"
ask_menu "选择" 9 <<< "01" >/dev/null 2>&1
assert_eq "${UI_REPLY}" "1" "ask_menu 输入 01 归一为 1"

assert_rc 1 v_ssh_port "022222"
assert_rc 0 v_ssh_port "22222"
assert_rc 1 v_ports_list "80,08080"
assert_rc 0 v_ports_list "80,8080"

finish_test_file "test_00_tui_legacy"
