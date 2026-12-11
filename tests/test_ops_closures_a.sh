#!/usr/bin/env bash
set -uo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=tests/lib/mock_env.sh
source "${REPO_ROOT}/tests/lib/mock_env.sh"

setup_test_env
load_script_functions "${REPO_ROOT}/00-tui.sh"

# 1. 网络命令监视桩：确保阶段 A 只读排障与备份中心绝不触发任何外连命令
NET_LOG="${TEST_TMP}/net_calls.log"
: > "${NET_LOG}"
export NET_LOG
for net_cmd in curl wget ping ping6 dig nslookup nc; do
  make_mock_bin "${net_cmd}" "echo \"${net_cmd} \$*\" >> \"\${NET_LOG}\"; exit 1"
done

contains_str() {
  local haystack="$1" needle="$2" msg="$3"
  if [[ "${haystack}" == *"${needle}"* ]]; then
    TEST_PASS=$((TEST_PASS + 1))
  else
    TEST_FAIL=$((TEST_FAIL + 1))
    printf 'FAIL: %s (缺少 [%s])\n' "${msg}" "${needle}" >&2
  fi
}

not_contains_str() {
  local haystack="$1" needle="$2" msg="$3"
  if [[ "${haystack}" != *"${needle}"* ]]; then
    TEST_PASS=$((TEST_PASS + 1))
  else
    TEST_FAIL=$((TEST_FAIL + 1))
    printf 'FAIL: %s (不应包含 [%s])\n' "${msg}" "${needle}" >&2
  fi
}

# ============ 2. 备份浏览与差异对比中心（菜单 9 项 9） ============
BK_ROOT="${TEST_TMP}/vps-init-backups"
HARD="${TEST_TMP}/etc/ssh/sshd_config.d/01-hardening.conf"
SSHD_CFG="${TEST_TMP}/etc/ssh/sshd_config"
JAIL="${TEST_TMP}/etc/fail2ban/jail.local"
UA_FILE="${TEST_TMP}/etc/apt/apt.conf.d/20auto-upgrades"
SWAP_FSTAB="${TEST_TMP}/etc/fstab"
SWAP_SYSCTL_CONF="${TEST_TMP}/etc/sysctl.d/99-swappiness.conf"
GAI_CONF="${TEST_TMP}/etc/gai.conf"
LOCALTIME_FILE="${TEST_TMP}/etc/localtime"
HOSTS_FILE="${TEST_TMP}/etc/hosts"
JOURNALD_LIMIT_CONF="${TEST_TMP}/etc/systemd/journald.conf.d/99-limit.conf"
SUDOERS_D_DIR="${TEST_TMP}/etc/sudoers.d"
mkdir -p \
  "$(dirname "${HARD}")" \
  "$(dirname "${JAIL}")" \
  "$(dirname "${UA_FILE}")" \
  "$(dirname "${SWAP_SYSCTL_CONF}")" \
  "$(dirname "${JOURNALD_LIMIT_CONF}")" \
  "${SUDOERS_D_DIR}"

# 2a. 备份目录不存在时的空态处理
rm -rf -- "${BK_ROOT}"
assert_eq "$(bk_list_dirs)" "" "BK_ROOT 不存在时 bk_list_dirs 返回空"
rc=0
empty_bk_out="$(act run_backup_browser 2>&1)" || rc=$?
assert_eq "${rc}" "0" "无备份目录时 run_backup_browser 返回 0"
contains_str "${empty_bk_out}" "暂无有效备份快照" "无备份目录时提示空态"

# 2b. 多时间戳倒序排列 + 忽略非时间戳目录/文件
mkdir -p \
  "${BK_ROOT}/20261208-010101" \
  "${BK_ROOT}/20261210-120000" \
  "${BK_ROOT}/manual-notes" \
  "${BK_ROOT}/20261210-9999999"
printf 'not a backup dir\n' > "${BK_ROOT}/random.txt"

mapfile -t listed_dirs < <(bk_list_dirs)
assert_eq "${#listed_dirs[@]}" "2" "bk_list_dirs 仅返回 2 个合法 YYYYmmdd-HHMMSS 目录"
assert_eq "$(basename "${listed_dirs[0]}")" "20261210-120000" "bk_list_dirs 首项为最新时间戳"
assert_eq "$(basename "${listed_dirs[1]}")" "20261208-010101" "bk_list_dirs 次项为较旧时间戳"

# 2c. 映射表覆盖 & diff -u / 全文降级 / 人工恢复命令
printf 'Port 22\nPasswordAuthentication yes\n' > "${BK_ROOT}/20261210-120000/01-hardening.conf"
printf 'Port 22222\nPasswordAuthentication no\n' > "${HARD}"
printf '127.0.0.1 localhost\n' > "${BK_ROOT}/20261210-120000/hosts"
printf '127.0.0.1 localhost\n' > "${HOSTS_FILE}"
printf '[sshd]\nport = 22222\n' > "${BK_ROOT}/20261210-120000/jail.local"
# 刻意不创建 ${JAIL}，测试当前文件缺失降级展示
printf 'ssh-ed25519 AAAATestKey alice@test\n' > "${BK_ROOT}/20261210-120000/authorized_keys"
printf 'alice ALL=(ALL) NOPASSWD: ALL\n' > "${BK_ROOT}/20261210-120000/alice"
printf 'alice ALL=(ALL) NOPASSWD: ALL\n' > "${SUDOERS_D_DIR}/alice"
printf '# fstab old\n' > "${BK_ROOT}/20261208-010101/fstab.2"

assert_eq "$(bk_target_path "${BK_ROOT}/20261210-120000/01-hardening.conf")" "${HARD}" "01-hardening.conf 映射正确"
assert_eq "$(bk_target_path "${BK_ROOT}/20261210-120000/sshd_config")" "${SSHD_CFG}" "sshd_config 映射正确"
assert_eq "$(bk_target_path "${BK_ROOT}/20261210-120000/jail.local")" "${JAIL}" "jail.local 映射正确"
assert_eq "$(bk_target_path "${BK_ROOT}/20261210-120000/20auto-upgrades")" "${UA_FILE}" "20auto-upgrades 映射正确"
assert_eq "$(bk_target_path "${BK_ROOT}/20261210-120000/99-swappiness.conf")" "${SWAP_SYSCTL_CONF}" "99-swappiness.conf 映射正确"
assert_eq "$(bk_target_path "${BK_ROOT}/20261210-120000/gai.conf")" "${GAI_CONF}" "gai.conf 映射正确"
assert_eq "$(bk_target_path "${BK_ROOT}/20261210-120000/localtime")" "${LOCALTIME_FILE}" "localtime 映射正确"
assert_eq "$(bk_target_path "${BK_ROOT}/20261210-120000/99-limit.conf")" "${JOURNALD_LIMIT_CONF}" "99-limit.conf 映射正确"
assert_eq "$(bk_target_path "${BK_ROOT}/20261210-120000/hosts")" "${HOSTS_FILE}" "hosts 映射正确"
assert_eq "$(bk_target_path "${BK_ROOT}/20261208-010101/fstab.2")" "${SWAP_FSTAB}" "fstab.2 映射正确"
assert_eq "$(bk_target_path "${BK_ROOT}/20261210-120000/alice")" "${SUDOERS_D_DIR}/alice" "sudoers.d 片段映射正确"
assert_eq "$(bk_target_path "${BK_ROOT}/20261210-120000/authorized_keys")" "" "authorized_keys 返回空目标（避免误配用户）"

# unified diff 对比（存在差异）
diff_out="$(bk_inspect_file "${BK_ROOT}/20261210-120000/01-hardening.conf" "diff" 2>&1)"
contains_str "${diff_out}" "-Port 22" "unified diff 包含备份旧行"
contains_str "${diff_out}" "+Port 22222" "unified diff 包含当前新行"
contains_str "${diff_out}" "cp -a" "diff 视图展示人工恢复命令"
contains_str "${diff_out}" "sshd -t" "01-hardening.conf 展示后续校验命令"

# 一致无差异
same_out="$(bk_inspect_file "${BK_ROOT}/20261210-120000/hosts" "diff" 2>&1)"
contains_str "${same_out}" "完全一致（无差异）" "内容一致时提示无差异"

# 当前文件缺失时降级展示完整备份内容
missing_live_out="$(bk_inspect_file "${BK_ROOT}/20261210-120000/jail.local" "diff" 2>&1)"
contains_str "${missing_live_out}" "当前系统对应文件不存在" "系统文件缺失时明确提示"
contains_str "${missing_live_out}" "port = 22222" "系统文件缺失时展示备份完整内容"
contains_str "${missing_live_out}" "fail2ban-client -t" "jail.local 展示后续校验命令"

# authorized_keys 提示说明
ak_out="$(bk_inspect_file "${BK_ROOT}/20261210-120000/authorized_keys" "diff" 2>&1)"
contains_str "${ak_out}" "chmod 600" "authorized_keys 展示 600 权限人工恢复提示"
contains_str "${ak_out}" "AAAATestKey" "authorized_keys 展示备份公钥内容"

# 交互浏览：选第 1 个快照 -> 第 1 个文件(01-hardening.conf) -> 模式 1(diff) -> 模式 2(full) -> 0 -> 0 -> 0
rc=0
browser_out="$(printf '1\n1\n1\n2\n0\n0\n0\n' | act run_backup_browser 2>&1)" || rc=$?
assert_eq "${rc}" "0" "run_backup_browser 交互浏览返回 0"
contains_str "${browser_out}" "20261210-120000" "交互列表显示最新快照"
contains_str "${browser_out}" "+Port 22222" "交互模式 1 输出 unified diff"
contains_str "${browser_out}" "[备份文件完整内容]" "交互模式 2 输出备份完整内容"
assert_eq "$(cat "${BK_ROOT}/20261210-120000/01-hardening.conf")" $'Port 22\nPasswordAuthentication yes' "备份浏览中心严格只读，不改动备份文件"
assert_eq "$(cat "${HARD}")" $'Port 22222\nPasswordAuthentication no' "备份浏览中心严格只读，不改动系统文件"

# ============ 3. 进程资源 Top 与 OOM Killer 排查（菜单 9 项 8） ============
systemd_present() { return 0; }
make_mock_bin ps '
if [[ "$*" == *"--sort=-%mem"* ]]; then
  echo "  PID USER     %MEM %CPU   RSS COMMAND"
  i=1
  while (( i <= 15 )); do
    printf "%5d root     %4.1f  0.5 %5d memproc_%02d\n" "$((100+i))" "$((20-i))" "$((1000*i))" "${i}"
    i=$((i + 1))
  done
  exit 0
fi
if [[ "$*" == *"--sort=-%cpu"* ]]; then
  echo "  PID USER     %CPU %MEM     TIME COMMAND"
  i=1
  while (( i <= 15 )); do
    printf "%5d www-data %4.1f  1.0 00:01:%02d cpuproc_%02d\n" "$((200+i))" "$((30-i))" "${i}" "${i}"
    i=$((i + 1))
  done
  exit 0
fi
exit 1
'

make_mock_bin journalctl '
if [[ "$*" == *"-k"* ]]; then
  cat <<EOF
Dec 10 01:00:00 vps kernel: Linux version 6.1.0-25-amd64
Dec 10 01:05:00 vps kernel: Out of memory: Killed process 1234 (python3) total-vm:2048000kB
Dec 10 01:05:01 vps kernel: oom-killer: constraint=CONSTRAINT_NONE, task=python3, pid=1234
EOF
  exit 0
fi
exit 0
'

rc=0
proc_out="$(act run_proc_oom 2>&1)" || rc=$?
assert_eq "${rc}" "0" "正常环境下 run_proc_oom 返回 0"
contains_str "${proc_out}" "memproc_01" "输出包含内存 Top 1 进程"
contains_str "${proc_out}" "memproc_10" "输出包含内存 Top 10 进程"
not_contains_str "${proc_out}" "memproc_11" "内存 Top 应截断在 10 条以内"
contains_str "${proc_out}" "cpuproc_01" "输出包含 CPU Top 1 进程"
contains_str "${proc_out}" "cpuproc_10" "输出包含 CPU Top 10 进程"
not_contains_str "${proc_out}" "cpuproc_11" "CPU Top 应截断在 10 条以内"
contains_str "${proc_out}" "Out of memory: Killed process 1234" "输出包含 journalctl -k 的 OOM 记录"

# 3b. journalctl 不可用时降级到 dmesg
systemd_present() { return 1; }
make_mock_bin dmesg '
cat <<EOF
[    0.000000] Linux version 6.1.0
[ 1234.567890] Memory cgroup out of memory: Killed process 4567 (node)
EOF
'
oom_dmesg="$(diag_oom_events)"
contains_str "${oom_dmesg}" "Killed process 4567 (node)" "非 systemd 时 OOM 排查自动回退 dmesg"

# 3c. dmesg 有日志但无 OOM 记录
make_mock_bin dmesg 'echo "[    0.000000] Booting Linux"'
oom_none="$(diag_oom_events)"
contains_str "${oom_none}" "近期无 OOM Killer 记录" "无 OOM 记录时输出明确提示"

# 3d. diff / ps / journalctl / dmesg 全缺失时优雅降级返回 0
NARROW_BIN="${TEST_TMP}/narrow_bin"
mkdir -p "${NARROW_BIN}"
for tool in bash awk sed grep tr sort find basename cat mkdir; do
  tool_path="$(command -v "${tool}" 2>/dev/null || true)"
  if [[ -n "${tool_path}" ]]; then
    printf '#!/bin/sh\nexec "%s" "$@"\n' "${tool_path}" > "${NARROW_BIN}/${tool}"
    chmod +x "${NARROW_BIN}/${tool}"
  fi
done

SAVED_PATH="${PATH}"
export PATH="${NARROW_BIN}"

rc=0
deg_proc="$(act run_proc_oom 2>&1)" || rc=$?
assert_eq "${rc}" "0" "全降级环境下 run_proc_oom 仍返回 0"
contains_str "${deg_proc}" "缺少 ps" "缺 ps 时降级提示"
contains_str "${deg_proc}" "缺少 journalctl 与 dmesg" "缺 journalctl 与 dmesg 时降级提示"

deg_diff="$(bk_inspect_file "${BK_ROOT}/20261210-120000/01-hardening.conf" "diff" 2>&1)"
export PATH="${SAVED_PATH}"
contains_str "${deg_diff}" "未安装 diff 命令" "缺 diff 时降级提示并展示备份全文"
contains_str "${deg_diff}" "PasswordAuthentication yes" "缺 diff 时降级输出备份内容"

if [[ ! -s "${NET_LOG}" ]]; then
  TEST_PASS=$((TEST_PASS + 1))
else
  TEST_FAIL=$((TEST_FAIL + 1))
  printf 'FAIL: 阶段 A 不应触发任何网络命令，实际调用：\n%s\n' "$(cat "${NET_LOG}")" >&2
fi

finish_test_file "test_ops_closures_a"
