#!/usr/bin/env bash
set -uo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=tests/lib/mock_env.sh
source "${REPO_ROOT}/tests/lib/mock_env.sh"

setup_test_env
load_script_functions "${REPO_ROOT}/tunnel-tui.sh"

SSH_BIN="/usr/bin/ssh"

# 1. 空 SSH_BASE_ARGS 在 set -u 下安全展开
SSH_BASE_ARGS=()
build_tunnel_cmd
assert_eq "${TUNNEL_CMD[0]}" "${SSH_BIN}" "空 SSH_BASE_ARGS 安全组装"

# 2. 标准 user@ip 与默认参数注入
parse_ssh_command "ssh root@117.50.215.39" 0
build_tunnel_cmd
assert_eq "${SSH_DEST}" "root@117.50.215.39" "标准目标解析"
assert_eq "${TUNNEL_CMD[*]}" "/usr/bin/ssh -N -L 8188:127.0.0.1:8188 -o ExitOnForwardFailure=yes -o ServerAliveInterval=30 -o ServerAliveCountMax=3 root@117.50.215.39" "默认隧道命令组装"

# 3. 无前缀 ssh、连写参数与组合短选项末尾带参（-4p 2222 / -vvNfp2222）
parse_ssh_command "-p 23456 -l ubuntu 117.50.215.39" 0
assert_eq "${SSH_DEST}" "117.50.215.39" "无前缀 ssh 目标解析"
assert_eq "${SSH_BASE_ARGS[*]}" "-p 23456 -l ubuntu 117.50.215.39" "无前缀参数解析"

parse_ssh_command "ssh -4p 2222 root@1.2.3.4" 0
assert_eq "${SSH_DEST}" "root@1.2.3.4" "-4p 2222 目标解析"
assert_eq "${SSH_BASE_ARGS[*]}" "-4 -p 2222 root@1.2.3.4" "-4p 2222 组合旗标拆分"

parse_ssh_command "ssh -vvNfp2222 ubuntu@1.2.3.4" 0
assert_eq "${SSH_DEST}" "ubuntu@1.2.3.4" "-vvNfp2222 目标解析"
assert_eq "${SSH_BASE_ARGS[*]}" "-vv -p 2222 ubuntu@1.2.3.4" "-vvNfp2222 剥离 Nf 并保留 vv 与 p"

# 4. 含空格与反斜杠的 Windows 私钥路径及尾部远程指令剥离
parse_ssh_command 'ssh -f -i "C:\Users\my name\.ssh\id_ed25519" -p2222 root@1.2.3.4 echo hi' 0
assert_eq "${SSH_BASE_ARGS[1]}" 'C:\Users\my name\.ssh\id_ed25519' "保留带空格引号 Windows 私钥路径"
assert_eq "${SSH_DEST}" "root@1.2.3.4" "剔除尾部远程命令后目标正确"
assert_eq "${#SSH_BASE_ARGS[@]}" "5" "剥离 -f 与尾部远程指令"

# 5. 错误重输不污染上一次合法状态
parse_ssh_command "ssh -o ServerAliveInterval=60 valid@1.2.3.4" 0
assert_eq "${HAS_ALIVE_INTERVAL}" "1" "识别已有 ServerAliveInterval"
assert_rc 1 parse_ssh_command "ssh -p" 0
assert_eq "${HAS_ALIVE_INTERVAL}" "1" "失败重解析保留原有 HAS_ALIVE_INTERVAL"
assert_eq "${SSH_DEST}" "valid@1.2.3.4" "失败重解析保留原有 SSH_DEST"

# 6. 拒绝多命令注入与未闭合引号
assert_rc 1 parse_ssh_command 'ssh root@1.2.3.4; whoami' 0
assert_rc 1 parse_ssh_command 'ssh root@1.2.3.4 && id' 0
assert_rc 1 parse_ssh_command 'ssh $(whoami)@1.2.3.4' 0
assert_rc 1 parse_ssh_command 'ssh -i "unclosed root@1.2.3.4' 0

# 7. CLI 元信息在当前 Bash（含 macOS Bash 3.2）无 TTY 下可正常返回
cli_ver="$("${BASH}" "${REPO_ROOT}/tunnel-tui.sh" --version < /dev/null 2>&1)"
cli_rc=$?
assert_eq "${cli_rc}" "0" "tunnel-tui.sh --version 返回 0"
assert_eq "${cli_ver}" "tunnel-tui.sh v${APP_VERSION}" "tunnel-tui.sh --version 输出匹配 APP_VERSION"
assert_rc 0 "${BASH}" "${REPO_ROOT}/tunnel-tui.sh" --help < /dev/null
assert_rc 2 "${BASH}" "${REPO_ROOT}/tunnel-tui.sh" --invalid-option < /dev/null

# 8. 回归测试：list_ssh_config_hosts 不展开 Host *，兼容 CRLF / HOST / Host=
ORIG_HOME="${HOME:-}"
TEST_SSH_HOME="${TEST_TMP}/ssh_home"
mkdir -p "${TEST_SSH_HOME}/.ssh"
printf 'Host *\r\n  ServerAliveInterval 60\r\nHOST foo\r\nHost=bar\r\nHost baz\r\nHost foo\r\nHost *.prod !bastion-old bastion\n' > "${TEST_SSH_HOME}/.ssh/config"
export HOME="${TEST_SSH_HOME}"
hosts_out="$(list_ssh_config_hosts | tr '\n' ' ')"
export HOME="${ORIG_HOME}"
assert_eq "${hosts_out}" "foo bar baz bastion " "list_ssh_config_hosts 过滤通配符且不展开当前目录"

# 9. 回归测试：尾随远程命令参数、Windows 反斜杠路径、空格分隔 -o、端口边界 <= 65535
assert_rc 0 parse_ssh_command "ssh root@1.2.3.4 ls -l" 0
assert_eq "${SSH_DEST}" "root@1.2.3.4" "尾随 ls -l 时正确识别目标"
assert_eq "${SSH_BASE_ARGS[*]}" "root@1.2.3.4" "尾随 ls -l 不被当作 ssh -l 参数"

assert_rc 0 parse_ssh_command "ssh root@1.2.3.4 ls -la" 0
assert_eq "${SSH_BASE_ARGS[*]}" "root@1.2.3.4" "尾随 ls -la 完整剔除"

assert_rc 0 parse_ssh_command 'C:\Windows\System32\OpenSSH\ssh.exe -p 2222 root@1.2.3.4' 0
assert_eq "${SSH_DEST}" "root@1.2.3.4" "Windows 反斜杠 ssh.exe 路径正确剥离"
assert_eq "${SSH_BASE_ARGS[*]}" "-p 2222 root@1.2.3.4" "Windows 反斜杠 ssh.exe 参数正确"

assert_rc 0 parse_ssh_command 'ssh -o "ServerAliveInterval 60" root@1.2.3.4' 0
assert_eq "${HAS_ALIVE_INTERVAL}" "1" "识别空格分隔的 ServerAliveInterval"

make_mock_bin ss 'echo "LISTEN 0 128 127.0.0.1:65535 0.0.0.0:*"'
next_p="$(find_next_free_port 65536)"
if (( next_p >= 1024 && next_p <= 65535 )); then
  TEST_PASS=$((TEST_PASS + 1))
else
  TEST_FAIL=$((TEST_FAIL + 1))
  printf 'FAIL: find_next_free_port 65536 超界: %s\n' "${next_p}" >&2
fi

finish_test_file "test_tunnel"
