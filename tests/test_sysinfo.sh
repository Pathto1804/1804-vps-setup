#!/usr/bin/env bash
set -uo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=tests/lib/mock_env.sh
source "${REPO_ROOT}/tests/lib/mock_env.sh"

setup_test_env
load_script_functions "${REPO_ROOT}/00-tui.sh"

# 1. 网络命令监视桩：确保只读本机概览绝不触发任何外连命令
NET_LOG="${TEST_TMP}/net_calls.log"
: > "${NET_LOG}"
export NET_LOG
for net_cmd in curl wget ping ping6 dig nslookup nc; do
  make_mock_bin "${net_cmd}" "echo \"${net_cmd} \$*\" >> \"\${NET_LOG}\"; exit 1"
done

# 2. 完整本地数据打桩测试
OS_RELEASE_FILE="${TEST_TMP}/os-release"
PROC_CPUINFO="${TEST_TMP}/cpuinfo"
PROC_LOADAVG="${TEST_TMP}/loadavg"
PROC_UPTIME="${TEST_TMP}/uptime"
PROC_NET_DEV="${TEST_TMP}/net_dev"

cat > "${OS_RELEASE_FILE}" <<'EOF'
PRETTY_NAME="Debian GNU/Linux 12 (bookworm)"
ID=debian
EOF

cat > "${PROC_CPUINFO}" <<'EOF'
processor	: 0
model name	: AMD EPYC 7763 64-Core Processor
processor	: 1
model name	: AMD EPYC 7763 64-Core Processor
EOF

printf '0.25 0.18 0.12 1/120 4321\n' > "${PROC_LOADAVG}"
# 2 天 3 小时 4 分钟 = 2*86400 + 3*3600 + 4*60 = 183840
printf '183840.50 300000.00\n' > "${PROC_UPTIME}"

cat > "${PROC_NET_DEV}" <<'EOF'
Inter-|   Receive                                                |  Transmit
 face |bytes    packets errs drop fifo frame compressed multicast|bytes    packets errs drop fifo colls carrier compressed
    lo: 102400    1000    0    0    0     0          0         0   102400    1000    0    0    0     0       0          0
  eth0: 104857600 80000   0    0    0     0          0         0 52428800   40000   0    0    0     0       0          0
EOF

make_mock_bin hostname 'echo "vps-prod-01"'
make_mock_bin uname '
case "${1:-}" in
  -r) echo "6.1.0-25-amd64" ;;
  -m) echo "x86_64" ;;
  *)  echo "Linux" ;;
esac
'
make_mock_bin nproc 'echo "4"'
make_mock_bin free '
cat <<EOF
               total        used        free      shared  buff/cache   available
Mem:            3920         512        2200          16        1208        3100
Swap:           2048           0        2048
EOF
'
make_mock_bin df '
cat <<EOF
Filesystem      Size  Used Avail Use% Mounted on
udev            1.9G     0  1.9G   0% /dev
tmpfs           392M  1.2M  391M   1% /run
/dev/vda1        40G  4.8G   34G  12% /
/dev/vdb1       100G   20G   80G  20% /data
EOF
'
make_mock_bin ip '
cat <<EOF
lo               UNKNOWN        127.0.0.1/8 ::1/128
eth0             UP             192.0.2.10/24 2001:db8::10/64
EOF
'
make_mock_bin ss '
cat <<EOF
Netid State  Recv-Q Send-Q Local Address:Port Peer Address:Port Process
tcp   LISTEN 0      128          0.0.0.0:22222      0.0.0.0:*    users:(("sshd",pid=512,fd=3))
udp   UNCONN 0      0            0.0.0.0:5353       0.0.0.0:*    users:(("avahi",pid=600,fd=4))
EOF
'

rc=0
sysinfo_out="$(run_sysinfo)" || rc=$?
assert_eq "${rc}" "0" "正常打桩环境下 run_sysinfo 退出码为 0"

for expected in \
  "vps-prod-01" \
  "Debian GNU/Linux 12 (bookworm)" \
  "6.1.0-25-amd64" \
  "x86_64" \
  "AMD EPYC 7763 64-Core Processor" \
  "4" \
  "0.25, 0.18, 0.12 (1/5/15m)" \
  "2 天 3 小时 4 分钟" \
  "总计 3920 MiB / 已用 512 MiB / 可用 3100 MiB" \
  "总计 2048 MiB / 已用 0 MiB / 空闲 2048 MiB" \
  "/dev/vda1" \
  "/data" \
  "192.0.2.10/24 2001:db8::10/64" \
  "eth0" \
  "100.00 MiB" \
  "50.00 MiB" \
  "0.0.0.0:22222" \
  "sshd"; do
  if [[ "${sysinfo_out}" == *"${expected}"* ]]; then
    TEST_PASS=$((TEST_PASS + 1))
  else
    TEST_FAIL=$((TEST_FAIL + 1))
    printf 'FAIL: run_sysinfo 缺少字段 [%s]\n' "${expected}" >&2
  fi
done

if [[ ! -s "${NET_LOG}" ]]; then
  TEST_PASS=$((TEST_PASS + 1))
else
  TEST_FAIL=$((TEST_FAIL + 1))
  printf 'FAIL: run_sysinfo 不应触发任何网络命令，实际调用：\n%s\n' "$(cat "${NET_LOG}")" >&2
fi

# 3. 缺 ss / ip / proc 文件时的优雅降级测试（必须返回 0 且输出「不可用」）
DEGRADED_BIN="${TEST_TMP}/degraded_bin"
mkdir -p "${DEGRADED_BIN}"
for tool in bash awk sed grep tr; do
  tool_path="$(command -v "${tool}" 2>/dev/null || true)"
  if [[ -n "${tool_path}" ]]; then
    printf '#!/bin/sh\nexec "%s" "$@"\n' "${tool_path}" > "${DEGRADED_BIN}/${tool}"
    chmod +x "${DEGRADED_BIN}/${tool}"
  fi
done

OS_RELEASE_FILE="${TEST_TMP}/missing_os_release"
PROC_CPUINFO="${TEST_TMP}/missing_cpuinfo"
PROC_LOADAVG="${TEST_TMP}/missing_loadavg"
PROC_UPTIME="${TEST_TMP}/missing_uptime"
PROC_NET_DEV="${TEST_TMP}/missing_net_dev"

SAVED_PATH="${PATH}"
export PATH="${DEGRADED_BIN}"

assert_eq "$(sys_os_pretty)" "不可用" "缺失 os-release 时优雅降级为不可用"
assert_eq "$(sys_cpu_model)" "不可用" "缺失 cpuinfo 时优雅降级为不可用"
assert_eq "$(sys_loadavg)" "不可用" "缺失 loadavg 时优雅降级为不可用"
assert_eq "$(sys_uptime)" "不可用" "缺失 uptime 时优雅降级为不可用"
assert_eq "$(sys_net_addrs)" "不可用" "缺失 ip 命令时优雅降级为不可用"
assert_eq "$(sys_net_traffic)" "不可用" "缺失 /proc/net/dev 时优雅降级为不可用"
assert_eq "$(sys_listen_ports)" "不可用" "缺失 ss 命令时优雅降级为不可用"

rc=0
degraded_out="$(run_sysinfo)" || rc=$?
export PATH="${SAVED_PATH}"

assert_eq "${rc}" "0" "降级环境下 run_sysinfo 退出码仍为 0"
if [[ "${degraded_out}" == *"不可用"* ]]; then
  TEST_PASS=$((TEST_PASS + 1))
else
  TEST_FAIL=$((TEST_FAIL + 1))
  printf 'FAIL: 降级环境下 run_sysinfo 应输出「不可用」\n' >&2
fi

finish_test_file "test_sysinfo"
