#!/usr/bin/env bash
set -uo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=tests/lib/mock_env.sh
source "${REPO_ROOT}/tests/lib/mock_env.sh"

setup_test_env
load_script_functions "${REPO_ROOT}/00-tui.sh"

EXPECTED_VER="$(sed -n 's/^APP_VERSION="\(.*\)"$/\1/p' "${REPO_ROOT}/00-tui.sh")"

# ============ 1. US-1 & US-2：进程替换脚本名兜底与非 root 提权提示 ============
ps_ver_out="$(bash <(cat "${REPO_ROOT}/00-tui.sh") --version < /dev/null 2>&1)"
ps_ver_rc=$?
assert_eq "${ps_ver_rc}" "0" "进程替换下 --version 退出码为 0"
assert_eq "${ps_ver_out}" "00-tui.sh v${EXPECTED_VER}" "进程替换下 --version 输出 00-tui.sh 而非数字 FD"

ps_help_out="$(bash <(cat "${REPO_ROOT}/00-tui.sh") --help < /dev/null 2>&1)"
assert_contains "${ps_help_out}" "00-tui.sh v${EXPECTED_VER}" "进程替换下 --help 输出 00-tui.sh"

stdin_ver_out="$(bash -s -- --version < "${REPO_ROOT}/00-tui.sh" 2>&1)"
assert_eq "${stdin_ver_out}" "00-tui.sh v${EXPECTED_VER}" "标准输入执行（BASH_SOURCE 为空）时回退为 00-tui.sh"

# 非 root 提权提示（通过子进程 mock EUID 不可行，直接用 E2E 校验非 root 或直接检验 require_root 调用文）
if (( EUID != 0 )); then
  nonroot_out="$(bash <(cat "${REPO_ROOT}/00-tui.sh") < /dev/null 2>&1 || true)"
  assert_contains "${nonroot_out}" "sudo -i" "非 root 提示包含 sudo -i"
  assert_not_contains "${nonroot_out}" "sudo bash" "非 root 提示不包含 sudo bash"
fi
main_src="$(sed -n '/^main()/,/^}/p' "${REPO_ROOT}/00-tui.sh")"
assert_contains "${main_src}" "sudo -i" "main require_root 提示包含 sudo -i"
assert_not_contains "${main_src}" 'sudo bash ${SCRIPT_NAME}' "main require_root 不再提示 sudo bash SCRIPT_NAME"
assert_contains "${main_src}" "acquire_runtime_lock" "main 在前置检查后调用 acquire_runtime_lock"

# ============ 2. US-3：运行时并发互斥锁 ============
TEST_LOCK="${TEST_TMP}/run/1804-vps-tui.lock"
LOCK_FILE="${TEST_LOCK}"
LOCK_FD=""
LOCK_MODE=""
LOCK_DIR_HELD=""

if command -v flock >/dev/null 2>&1; then
  # 2a. 正常获取、写入 PID、释放时不 unlink 锁文件
  run_cap acquire_runtime_lock
  assert_eq "${CAP_RC}" "0" "flock 模式首次获取锁成功"
  assert_eq "${LOCK_MODE}" "flock" "优先选择 flock 模式"
  assert_true "锁文件存在" test -f "${TEST_LOCK}"
  assert_eq "$(cat "${TEST_LOCK}")" "$$" "锁文件写入当前 PID"

  # 2b. 持锁期间 --version/--help 不阻塞也不修改锁文件
  meta_out="$(LOCK_FILE="${TEST_LOCK}" bash "${REPO_ROOT}/00-tui.sh" --version < /dev/null 2>&1)"
  assert_eq "${meta_out}" "00-tui.sh v${EXPECTED_VER}" "持锁期间 --version 不阻塞"
  help_out="$(LOCK_FILE="${TEST_LOCK}" bash "${REPO_ROOT}/00-tui.sh" --help < /dev/null 2>&1)"
  assert_contains "${help_out}" "00-tui.sh v${EXPECTED_VER}" "持锁期间 --help 不阻塞"

  # 2c. 并发冲突进程被明确拒绝并报告 PID
  conflict_rc=0
  conflict_out="$(
    bash -c '
      set -euo pipefail
      source "$1"
      LOCK_FILE="$2"
      LOCK_FD=""; LOCK_MODE=""; LOCK_DIR_HELD=""
      acquire_runtime_lock
    ' _ "${TEST_TMP}/00-tui.sh.lib.sh" "${TEST_LOCK}" 2>&1
  )" || conflict_rc=$?
  assert_eq "${conflict_rc}" "1" "flock 锁冲突退出码为 1"
  assert_contains_all "${conflict_out}" "flock 锁冲突提示" "已有另一个" "${TEST_LOCK}" "PID $$"

  # 2d. 释放后锁文件仍保留（防 unlink 竞态），且新进程可重新加锁
  release_runtime_lock
  assert_true "flock 释放后不删除锁文件" test -f "${TEST_LOCK}"
  reacq_rc=0
  reacq_out="$(
    bash -c '
      set -euo pipefail
      source "$1"
      LOCK_FILE="$2"
      LOCK_FD=""; LOCK_MODE=""; LOCK_DIR_HELD=""
      acquire_runtime_lock
      release_runtime_lock
    ' _ "${TEST_TMP}/00-tui.sh.lib.sh" "${TEST_LOCK}" 2>&1
  )" || reacq_rc=$?
  assert_eq "${reacq_rc}" "0" "flock 释放后其他进程可重新获取锁"
  assert_eq "${reacq_out}" "" "flock 释放重加锁无报错输出"
else
  printf 'SKIP: 当前环境无 flock，跳过 flock 专属断言\n'
fi

# 2e. 缺 flock 优雅降级为原子 mkdir 锁
NARROW_NO_FLOCK="${TEST_TMP}/narrow_no_flock"
make_narrow_bin "${NARROW_NO_FLOCK}" dirname mkdir rm rmdir tr cat basename sed awk grep
ORIG_INNER_PATH="${PATH}"
export PATH="${NARROW_NO_FLOCK}"
MK_LOCK="${TEST_TMP}/run_mkdir/1804-vps-tui.lock"
# shellcheck disable=SC2034
LOCK_FILE="${MK_LOCK}"
# shellcheck disable=SC2034
LOCK_FD=""
LOCK_MODE=""
# shellcheck disable=SC2034
LOCK_DIR_HELD=""

run_cap acquire_runtime_lock
assert_eq "${CAP_RC}" "0" "无 flock 时降级 mkdir 锁获取成功"
assert_eq "${LOCK_MODE}" "mkdir" "无 flock 时使用 mkdir 模式"
assert_true "mkdir 锁目录存在" test -d "${MK_LOCK}.d"
assert_eq "$(cat "${MK_LOCK}.d/pid")" "$$" "mkdir 锁记录 PID"

mk_conflict_rc=0
mk_conflict_out="$(
  PATH="${NARROW_NO_FLOCK}" "${BASH}" -c '
    set -euo pipefail
    source "$1"
    LOCK_FILE="$2"
    LOCK_FD=""; LOCK_MODE=""; LOCK_DIR_HELD=""
    acquire_runtime_lock
  ' _ "${TEST_TMP}/00-tui.sh.lib.sh" "${MK_LOCK}" 2>&1
)" || mk_conflict_rc=$?
assert_eq "${mk_conflict_rc}" "1" "mkdir 锁冲突退出码为 1"
assert_contains_all "${mk_conflict_out}" "mkdir 锁冲突提示" "已有另一个" "${MK_LOCK}" "PID $$"

release_runtime_lock
assert_true "mkdir 锁释放后锁目录已清理" test ! -d "${MK_LOCK}.d"
export PATH="${ORIG_INNER_PATH}"

# ============ 3. US-4 & US-5：备份按目标文件裁剪与原路径元数据 ============
BK_ROOT="${TEST_TMP}/bk_test"
# shellcheck disable=SC2034
BK_KEEP_PER_FILE=10
rm -rf -- "${BK_ROOT}"

# 3a. 模拟早期 B 文件（hosts/fstab/localtime），再连续修改 A 文件 12 次
mkdir -p "${BK_ROOT}/20260101-000001" "${BK_ROOT}/20260101-000002"
printf '127.0.0.1 localhost\n' > "${BK_ROOT}/20260101-000001/hosts"
printf '/etc/hosts\n' > "${BK_ROOT}/20260101-000001/.hosts.path"
printf '# old fstab\n' > "${BK_ROOT}/20260101-000002/fstab"
printf '/etc/fstab\n' > "${BK_ROOT}/20260101-000002/.fstab.path"
# 孤立元文件（应被 bk_prune 清理）
printf '/etc/ghost.conf\n' > "${BK_ROOT}/20260101-000002/.ghost.conf.path"
# 无元文件旧备份（向后兼容）
printf 'legacy-content\n' > "${BK_ROOT}/20260101-000002/localtime"

for i in $(seq -w 1 12); do
  d="${BK_ROOT}/20260102-0000${i}"
  mkdir -p "${d}"
  printf 'version %s\n' "${i}" > "${d}/01-hardening.conf"
  printf '/etc/ssh/sshd_config.d/01-hardening.conf\n' > "${d}/.01-hardening.conf.path"
done

bk_prune

assert_true "高频修改 A 不挤掉早期 hosts 备份" test -f "${BK_ROOT}/20260101-000001/hosts"
assert_true "高频修改 A 不挤掉早期 fstab 备份" test -f "${BK_ROOT}/20260101-000002/fstab"
assert_true "高频修改 A 不挤掉早期 localtime 无元数据备份" test -f "${BK_ROOT}/20260101-000002/localtime"
assert_true "孤立 .path 元文件已被清理" test ! -e "${BK_ROOT}/20260101-000002/.ghost.conf.path"

a_cnt="$(find "${BK_ROOT}" -type f -name '01-hardening.conf' | wc -l | tr -d '[:space:]')"
assert_eq "${a_cnt}" "10" "A 文件（01-hardening.conf）裁剪后仅保留最新 10 份"
assert_true "最旧的 A 目录 20260102-000001 已被 rmdir 清理" test ! -d "${BK_ROOT}/20260102-000001"
assert_true "次旧的 A 目录 20260102-000002 已被 rmdir 清理" test ! -d "${BK_ROOT}/20260102-000002"
assert_true "较新的 A 目录 20260102-000003 仍保留" test -f "${BK_ROOT}/20260102-000003/01-hardening.conf"

# 3b. bk_list_files 排除 .*.path 元文件
listed_b="$(bk_list_files "${BK_ROOT}/20260101-000002")"
assert_not_contains "${listed_b}" ".path" "bk_list_files 不向用户暴露 .*.path 隐藏元文件"
assert_contains_all "${listed_b}" "bk_list_files 保留实际备份" "fstab" "localtime"

# 3c. 同秒备份两个不同用户的 authorized_keys 不覆盖，元数据精确解析
rm -rf -- "${BK_ROOT}"
# 固定 date 输出消除 3c-3e 跨秒边界竞态抖动
make_mock_bin date 'printf "20261219-115959\n"'
mkdir -p "${TEST_TMP}/home/alice/.ssh" "${TEST_TMP}/home/bob/.ssh"
AK_ALICE="${TEST_TMP}/home/alice/.ssh/authorized_keys"
AK_BOB="${TEST_TMP}/home/bob/.ssh/authorized_keys"
printf 'ssh-ed25519 AAAAAliceKey alice@host\n' > "${AK_ALICE}"
printf 'ssh-ed25519 AAAABobKey bob@host\n' > "${AK_BOB}"

bak_dir_a="$(backup_file "${AK_ALICE}" 2>/dev/null)"
bak_dir_b="$(backup_file "${AK_BOB}" 2>/dev/null)"
assert_true "alice authorized_keys 备份目录存在" test -d "${bak_dir_a}"
assert_true "bob authorized_keys 备份目录存在" test -d "${bak_dir_b}"

ak_bak_files=()
mapfile -t ak_bak_files < <(find "${BK_ROOT}" -type f \( -name 'authorized_keys' -o -name 'authorized_keys.[0-9]*' \) | LC_ALL=C sort)
assert_eq "${#ak_bak_files[@]}" "2" "两个不同用户的 authorized_keys 均独立保留未互相覆盖"

alice_meta_hit=0
bob_meta_hit=0
for bf in "${ak_bak_files[@]}"; do
  tp="$(bk_target_path "${bf}")"
  if [[ "${tp}" == "${AK_ALICE}" ]]; then alice_meta_hit=1; fi
  if [[ "${tp}" == "${AK_BOB}" ]]; then bob_meta_hit=1; fi
done
assert_eq "${alice_meta_hit}" "1" "bk_target_path 从元数据精确还原 alice authorized_keys 路径"
assert_eq "${bob_meta_hit}" "1" "bk_target_path 从元数据精确还原 bob authorized_keys 路径"

# 3d. bk_restore_hint 对有元数据的 authorized_keys 输出精确目标路径和 chmod 600
hint_with_meta="$(bk_restore_hint "${ak_bak_files[0]}" "${AK_ALICE}")"
assert_contains_all "${hint_with_meta}" "bk_restore_hint 有元数据" "${AK_ALICE}" "chmod 600"
assert_not_contains "${hint_with_meta}" "无法仅凭文件名确定所属账号" "bk_restore_hint 有元数据时不报未知账号"

hint_no_meta="$(bk_restore_hint "${BK_ROOT}/20260101-000001/authorized_keys" "")"
assert_contains "${hint_no_meta}" "无法仅凭文件名确定所属账号" "bk_restore_hint 无元数据时保留旧提示"

# 3e. 内容未变复用时保持元数据一致，不误复用不同路径的文件
bak_dir_a2="$(backup_file "${AK_ALICE}" 2>/dev/null)"
assert_eq "${bak_dir_a2}" "${bak_dir_a}" "固定时间戳下复用备份落回同一目录"
assert_true "重复备份未变内容仍保留元数据" test -f "${bak_dir_a2}/.authorized_keys.path"
assert_eq "$(cat "${bak_dir_a2}/.authorized_keys.path")" "${AK_ALICE}" "复用备份时元数据路径正确"
rm -f -- "${MOCK_BIN}/date"

# 3e2. 同秒内修改同一文件内容并连续 backup_file 两次，绝不覆盖旧份，且随后未变再备份复用最新一份
rm -rf -- "${BK_ROOT}"
SAME_SEC_FILE="${TEST_TMP}/same_sec.conf"
printf 'v1\n' > "${SAME_SEC_FILE}"
# 固定 date 输出确保测试稳定落在同一秒
make_mock_bin date 'printf "20261219-120000\n"'
ss_dir1="$(backup_file "${SAME_SEC_FILE}" 2>/dev/null)"
printf 'v2\n' > "${SAME_SEC_FILE}"
ss_dir2="$(backup_file "${SAME_SEC_FILE}" 2>/dev/null)"
assert_eq "${ss_dir1}" "${ss_dir2}" "同秒两次备份落入同一时间戳目录"
assert_true "首次备份 same_sec.conf 保留" test -f "${ss_dir1}/same_sec.conf"
assert_true "第二次备份顺延 same_sec.conf.2 保留" test -f "${ss_dir1}/same_sec.conf.2"
assert_eq "$(cat "${ss_dir1}/same_sec.conf")" "v1" "首次备份内容未被覆盖"
assert_eq "$(cat "${ss_dir1}/same_sec.conf.2")" "v2" "第二次备份内容独立保存"
assert_eq "$(cat "${ss_dir1}/.same_sec.conf.path")" "${SAME_SEC_FILE}" "首次备份元数据正确"
assert_eq "$(cat "${ss_dir1}/.same_sec.conf.2.path")" "${SAME_SEC_FILE}" "第二次备份元数据正确"
ss_reuse_msg="$(backup_file "${SAME_SEC_FILE}" 2>&1 >/dev/null)"
assert_contains "${ss_reuse_msg}" "复用备份" "内容未变再次备份触发复用"
assert_contains "${ss_reuse_msg}" "same_sec.conf.2" "复用时选中编号最大的最新份 same_sec.conf.2"
ss_cnt="$(find "${ss_dir1}" -maxdepth 1 -type f \( -name 'same_sec.conf' -o -name 'same_sec.conf.[0-9]*' \) | wc -l | tr -d '[:space:]')"
assert_eq "${ss_cnt}" "2" "复用最新份后不产生第三份冗余备份"
# 确认若改回旧内容 v1 不会误复用较旧的 same_sec.conf，而是继续新增 .3
printf 'v1\n' > "${SAME_SEC_FILE}"
backup_file "${SAME_SEC_FILE}" >/dev/null 2>&1
assert_true "回改旧内容仍基于最新份比对并顺延 same_sec.conf.3" test -f "${ss_dir1}/same_sec.conf.3"
assert_eq "$(cat "${ss_dir1}/same_sec.conf.3")" "v1" "same_sec.conf.3 保存最新快照"
rm -f -- "${MOCK_BIN}/date"

# 3f. swap_fstab_backup 写入 .fstab.path 元数据
SWAP_FSTAB="${TEST_TMP}/etc/fstab"
mkdir -p "$(dirname "${SWAP_FSTAB}")"
printf 'UUID=1234 / ext4 defaults 0 1\n' > "${SWAP_FSTAB}"
SWAP_FSTAB_BAK=""
# shellcheck disable=SC2034
SWAP_FSTAB_BAK_COUNT=0
swap_fstab_backup >/dev/null 2>&1
assert_true "swap_fstab_backup 创建了 fstab 备份" test -f "${SWAP_FSTAB_BAK}"
swap_meta="$(dirname "${SWAP_FSTAB_BAK}")/.$(basename "${SWAP_FSTAB_BAK}").path"
assert_true "swap_fstab_backup 写入了对应 .path 元文件" test -f "${swap_meta}"
assert_eq "$(cat "${swap_meta}")" "${SWAP_FSTAB}" "swap_fstab_backup .path 内容为 SWAP_FSTAB"

# 3g. 无元文件 authorized_keys 仍返回空（向后兼容）
mkdir -p "${BK_ROOT}/20260103-000001"
printf 'ssh-ed25519 AAAALegacy legacy@host\n' > "${BK_ROOT}/20260103-000001/authorized_keys"
assert_eq "$(bk_target_path "${BK_ROOT}/20260103-000001/authorized_keys")" "" "无元数据 authorized_keys 仍返回空"

# 3h. comfyui-tui.sh 共享 backup_file / bk_prune 正常（未定义 BK_KEEP_PER_FILE 时兜底 10）
sed '/^main "\$@"$/d' "${REPO_ROOT}/comfyui-tui.sh" > "${TEST_TMP}/comfyui-tui.sh.lib.sh"
comfy_bk_out="$(
  bash -c '
    set -uo pipefail
    TEST_TMP="$1"
    # shellcheck disable=SC1090
    source "$2"
    unset BK_KEEP_PER_FILE
    BK_ROOT="${TEST_TMP}/comfy_bk"
    SRC_B="${TEST_TMP}/comfy_other.conf"
    printf "keep-me\n" > "${SRC_B}"
    mkdir -p "${BK_ROOT}/20260101-000001"
    cp -a "${SRC_B}" "${BK_ROOT}/20260101-000001/comfy_other.conf"
    printf "%s\n" "${SRC_B}" > "${BK_ROOT}/20260101-000001/.comfy_other.conf.path"
    SRC_A="${TEST_TMP}/comfy.conf"
    for i in $(seq -w 1 12); do
      d="${BK_ROOT}/20260102-0000${i}"
      mkdir -p "${d}"
      printf "v%s\n" "${i}" > "${d}/comfy.conf"
      printf "%s\n" "${SRC_A}" > "${d}/.comfy.conf.path"
    done
    printf "latest\n" > "${SRC_A}"
    backup_file "${SRC_A}" >/dev/null 2>&1
    a_n="$(find "${BK_ROOT}" -type f -name "comfy.conf" | wc -l | tr -d "[:space:]")"
    b_ok=0
    [[ -f "${BK_ROOT}/20260101-000001/comfy_other.conf" ]] && b_ok=1
    m_ok=0
    [[ -n "$(find "${BK_ROOT}" -type f -name ".comfy.conf.path" | head -n 1 || true)" ]] && m_ok=1
    printf "%s:%s:%s\n" "${a_n}" "${b_ok}" "${m_ok}"
  ' _ "${TEST_TMP}" "${TEST_TMP}/comfyui-tui.sh.lib.sh" 2>&1
)"
assert_eq "${comfy_bk_out}" "10:1:1" "comfyui-tui.sh 共享 backup_file/bk_prune 兜底保留 10 份且保留元文件"

# ============ 4. US-6：原生系统日志审计原语 ============
AUDIT_LOG_FILE="${TEST_TMP}/logger.log"
: > "${AUDIT_LOG_FILE}"
export AUDIT_LOG_FILE
make_mock_bin logger 'printf "%s\n" "$*" >> "${AUDIT_LOG_FILE}"'

audit_log "test_action" "/etc/test.conf" "ok" "k=v"
log_content="$(cat "${AUDIT_LOG_FILE}")"
assert_contains_all "${log_content}" "audit_log 输出格式" "-t 1804-vps-tui" "action=test_action" "target=/etc/test.conf" "result=ok" "detail=k=v"

# atomic_write_file 触发 audit_log
: > "${AUDIT_LOG_FILE}"
printf 'hello audit\n' | atomic_write_file "${TEST_TMP}/audit_target.conf" 644
assert_contains_all "$(cat "${AUDIT_LOG_FILE}")" "atomic_write_file 写入审计" "action=write_file" "target=${TEST_TMP}/audit_target.conf" "result=ok"

# logger 缺失时静默降级返回 0
NARROW_NO_LOGGER="${TEST_TMP}/narrow_no_logger"
make_narrow_bin "${NARROW_NO_LOGGER}" basename
ORIG_AUDIT_PATH="${PATH}"
export PATH="${NARROW_NO_LOGGER}"
assert_rc 0 audit_log "degrade_test" "/etc/foo" "ok" "missing_logger"
export PATH="${ORIG_AUDIT_PATH}"

finish_test_file "test_infra_lock_backup_audit"
