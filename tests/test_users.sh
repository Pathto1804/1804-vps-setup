#!/usr/bin/env bash
set -uo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=tests/lib/mock_env.sh
source "${REPO_ROOT}/tests/lib/mock_env.sh"

setup_test_env
load_script_functions "${REPO_ROOT}/00-tui.sh"

# 隔离系统目录与操作日志
FAKE_ETC="${TEST_TMP}/etc"
FAKE_HOME="${TEST_TMP}/home"
SUDOERS_D_DIR="${FAKE_ETC}/sudoers.d"
mkdir -p "${SUDOERS_D_DIR}" "${FAKE_HOME}/alice/.ssh" "${FAKE_HOME}/bob/.ssh" "${FAKE_HOME}/root_home/.ssh"
export FAKE_ETC FAKE_HOME SUDOERS_D_DIR

STATE_DIR="${TEST_TMP}/state"
mkdir -p "${STATE_DIR}"
export STATE_DIR

# 初始用户库：root(0), www-data(33), nobody(65534), alice(1000), bob(1001)
cat > "${STATE_DIR}/passwd" <<EOF
root:x:0:0:root:${FAKE_HOME}/root_home:/bin/bash
www-data:x:33:33:www-data:/var/www:/usr/sbin/nologin
nobody:x:65534:65534:nobody:/nonexistent:/usr/sbin/nologin
alice:x:1000:1000::${FAKE_HOME}/alice:/bin/bash
bob:x:1001:1001::${FAKE_HOME}/bob:/bin/bash
EOF

cat > "${STATE_DIR}/groups" <<'EOF'
root:root
alice:alice sudo
bob:bob sudoers
EOF

cat > "${STATE_DIR}/pw_state" <<'EOF'
root:P
alice:P
bob:L
EOF

cat > "${STATE_DIR}/sudo_nopw" <<'EOF'
alice:yes
bob:no
EOF

printf 'ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIAliceKey1 alice@pc\nssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIAliceKey2 alice@lap\n' \
  > "${FAKE_HOME}/alice/.ssh/authorized_keys"

SSHD_OUT_FILE="${STATE_DIR}/sshd_t.txt"
cat > "${SSHD_OUT_FILE}" <<'EOF'
port 22222
permitrootlogin no
passwordauthentication no
pubkeyauthentication yes
allowusers alice bob@10.0.0.1
EOF

WHO_FILE="${STATE_DIR}/who.txt"
printf 'root     pts/0        2026-12-04 07:00 (1.2.3.4)\nalice    pts/1        2026-12-04 07:05 (1.2.3.5)\n' > "${WHO_FILE}"
LOGNAME_FILE="${STATE_DIR}/logname.txt"
printf 'root\n' > "${LOGNAME_FILE}"
PGREP_FILE="${STATE_DIR}/pgrep.txt"
printf 'alice:101\nalice:102\n' > "${PGREP_FILE}"

CALLS_LOG="${TEST_TMP}/calls.log"
: > "${CALLS_LOG}"
export SSHD_OUT_FILE WHO_FILE LOGNAME_FILE PGREP_FILE CALLS_LOG

# 打桩常用命令
make_mock_bin getent '[[ "${1:-}" == "passwd" ]] && { [[ -n "${2:-}" ]] && awk -F: -v u="$2" '\''$1==u{print}'\'' "${STATE_DIR}/passwd" || cat "${STATE_DIR}/passwd"; }'
make_mock_bin id '
case "${1:-}" in
  -u|-g) c="$([[ "$1" == "-u" ]] && echo 3 || echo 4)"; row="$(awk -F: -v u="${2:-}" -v c="$c" '\''$1==u{print $c}'\'' "${STATE_DIR}/passwd")"; [[ -n "${row}" ]] && { echo "${row}"; exit 0; } ;;
  -nG) row="$(awk -F: -v u="${2:-}" '\''$1==u{print $2}'\'' "${STATE_DIR}/groups")"; [[ -n "${row}" ]] && { echo "${row}"; exit 0; } ;;
esac; exit 1'
make_mock_bin passwd '
echo "passwd $*" >> "${CALLS_LOG}"
set_pw() { awk -F: -v u="$1" -v s="$2" '\''BEGIN{OFS=":"} $1==u{$2=s} {print}'\'' "${STATE_DIR}/pw_state" > "${STATE_DIR}/pw_state.tmp" && mv "${STATE_DIR}/pw_state.tmp" "${STATE_DIR}/pw_state"; }
case "${1:-}" in
  -S) st="$(awk -F: -v u="${2:-}" '\''$1==u{print $2}'\'' "${STATE_DIR}/pw_state")"; echo "${2:-} ${st:-NP} 01/01/2026 0 99999 7 -1" ;;
  -l) set_pw "${2:-}" L ;;
  -u) set_pw "${2:-}" P ;;
  *)  set_pw "${1:-}" P ;;
esac'
make_mock_bin chpasswd '
line="$(cat)"; u="${line%%:*}"; pw="${line#*:}"
echo "chpasswd ${u}:len=${#pw}" >> "${CALLS_LOG}"
if grep -q "^${u}:" "${STATE_DIR}/pw_state"; then
  awk -F: -v u="${u}" '\''BEGIN{OFS=":"} $1==u{$2="P"} {print}'\'' "${STATE_DIR}/pw_state" > "${STATE_DIR}/pw_state.tmp" && mv "${STATE_DIR}/pw_state.tmp" "${STATE_DIR}/pw_state"
else printf "%s:P\n" "${u}" >> "${STATE_DIR}/pw_state"; fi'
make_mock_bin sudo '
if [[ "${1:-}" == "-l" && "${2:-}" == "-U" ]]; then
  u="${3:-}"
  [[ -f "${SUDOERS_D_DIR}/${u}" ]] && { echo "    (ALL) NOPASSWD: ALL"; exit 0; }
  st="$(awk -F: -v u="${u}" '\''$1==u{print $2}'\'' "${STATE_DIR}/sudo_nopw")"
  [[ "${st}" == "yes" ]] && { echo "    (ALL) NOPASSWD: ALL"; exit 0; }
  [[ "${st}" == "no" ]] && { echo "    (ALL : ALL) ALL"; exit 0; }
  echo "User ${u} is not allowed to run sudo."; exit 1
fi'
make_mock_bin chown 'echo "chown $*" >> "${CALLS_LOG}"'
make_mock_bin visudo 'echo "visudo $*" >> "${CALLS_LOG}"'
make_mock_bin adduser '
[[ "${1:-}" == "--help" ]] && { echo "Usage: adduser [--comment COMMENT]"; exit 0; }
echo "adduser $*" >> "${CALLS_LOG}"; u="${@: -1}"
mkdir -p "${FAKE_HOME}/${u}"
printf "%s:x:1002:1002::%s/%s:/bin/bash\n" "${u}" "${FAKE_HOME}" "${u}" >> "${STATE_DIR}/passwd"
printf "%s:%s\n" "${u}" "${u}" >> "${STATE_DIR}/groups"
printf "%s:NP\n" "${u}" >> "${STATE_DIR}/pw_state"
printf "%s:no\n" "${u}" >> "${STATE_DIR}/sudo_nopw"'
make_mock_bin usermod '
echo "usermod $*" >> "${CALLS_LOG}"
[[ "${1:-}" == "-aG" && "${2:-}" == "sudo" ]] && { awk -F: -v u="${3:-}" '\''BEGIN{OFS=":"} $1==u && $2 !~ /(^| )sudo( |$)/ {$2=$2" sudo"} {print}'\'' "${STATE_DIR}/groups" > "${STATE_DIR}/groups.tmp" && mv "${STATE_DIR}/groups.tmp" "${STATE_DIR}/groups"; } || true'
make_mock_bin gpasswd '
echo "gpasswd $*" >> "${CALLS_LOG}"
[[ "${1:-}" == "-d" && "${3:-}" == "sudo" ]] && { awk -F: -v u="${2:-}" '\''BEGIN{OFS=":"} $1==u{gsub(/(^| )sudo( |$)/, " ", $2); gsub(/  +/, " ", $2); sub(/^ | $/, "", $2)} {print}'\'' "${STATE_DIR}/groups" > "${STATE_DIR}/groups.tmp" && mv "${STATE_DIR}/groups.tmp" "${STATE_DIR}/groups"; } || true'
for dcmd in deluser userdel; do
  make_mock_bin "${dcmd}" "echo \"${dcmd} \$*\" >> \"\${CALLS_LOG}\"; u=\"\${@: -1}\"; awk -F: -v u=\"\${u}\" '\$1!=u{print}' \"\${STATE_DIR}/passwd\" > \"\${STATE_DIR}/passwd.tmp\" && mv \"\${STATE_DIR}/passwd.tmp\" \"\${STATE_DIR}/passwd\""
done
make_mock_bin sshd '[[ "${1:-}" == "-T" ]] && { [[ -s "${SSHD_OUT_FILE}" ]] || exit 1; cat "${SSHD_OUT_FILE}"; }'
make_mock_bin who '[[ "${1:-}" == "-m" ]] && { ln="$(cat "${LOGNAME_FILE}" 2>/dev/null || true)"; [[ -n "${ln}" ]] && echo "${ln} pts/0 2026-12-04 07:00"; exit 0; }; cat "${WHO_FILE}"'
make_mock_bin logname 'ln="$(cat "${LOGNAME_FILE}" 2>/dev/null || true)"; [[ -n "${ln}" ]] && echo "${ln}"'
make_mock_bin pgrep 'out="$(awk -F: -v u="${2:-}" '\''$1==u{print $2}'\'' "${PGREP_FILE}")"; [[ -n "${out}" ]] && printf "%s\n" "${out}"'
make_mock_bin ps 'awk -F: -v u="${2:-}" '\''$1==u{printf "%s bash -bash\n", $2}'\'' "${PGREP_FILE}"'

# ============ 1. 探测函数测试 ============
assert_rc 0 user_in_sudo_group "alice"
assert_rc 1 user_in_sudo_group "bob"   # bob 仅在 sudoers 组，不得误判为 sudo 组

assert_rc 0 user_in_allowusers "alice"
assert_rc 0 user_in_allowusers "bob"
assert_rc 1 user_in_allowusers "charlie"
assert_eq "$(user_allowusers_matched_tokens "bob")" "bob@10.0.0.1" "matched_tokens 保留 @host 细节"

# 多用户 AllowUsers 中均非唯一
assert_rc 1 is_sole_allowusers_nonroot "alice"
assert_rc 1 is_sole_allowusers_nonroot "bob"

# AllowUsers root alice ghost（ghost 不存在）-> alice 是唯一存在的非 root 用户
printf 'allowusers root alice ghost\n' > "${SSHD_OUT_FILE}"
assert_rc 0 is_sole_allowusers_nonroot "alice"

# 恢复多用户 AllowUsers
cat > "${SSHD_OUT_FILE}" <<'EOF'
port 22222
permitrootlogin no
passwordauthentication no
pubkeyauthentication yes
allowusers alice bob@10.0.0.1
EOF

# 当前操作用户探测
# shellcheck disable=SC2034
SUDO_USER="alice"
assert_rc 0 is_current_operator_user "alice"
unset SUDO_USER
printf 'bob\n' > "${LOGNAME_FILE}"
assert_rc 0 is_current_operator_user "bob"
printf '\n' > "${LOGNAME_FILE}"
assert_rc 0 is_current_operator_user "alice"   # 由 who 命中 alice
assert_rc 1 is_current_operator_user "charlie"
printf 'root\n' > "${LOGNAME_FILE}"

# ============ 2. 菜单 4 项 7：系统用户总览（只读） ============
run_cap act user_do_overview
assert_eq "${CAP_RC}" "0" "user_do_overview 返回 0"
assert_contains_all "${CAP_OUT}" "user_do_overview" "root" "alice" "bob" "UID0" "已设(P)" "锁定(L)" "2把" "允许(bob@10.0.0.1)" "1会话/2进程" "/etc/shadow"
assert_not_contains "${CAP_OUT}" "www-data" "user_do_overview 不应列出 www-data"
assert_not_contains "${CAP_OUT}" "nobody" "user_do_overview 不应列出 nobody"

# ============ 3. 菜单 4 项 1：新建用户（可选是否加入 sudo 组） ============
: > "${CALLS_LOG}"
ADMIN_USER=""
# 选 0(创建新用户) -> 用户名 charlie -> 确认创建 y -> 加入 sudo 组 y -> 生成随机密码 y
assert_rc 0 act user_do_switch <<< $'0\ncharlie\ny\ny\ny\n'
assert_eq "${ADMIN_USER}" "charlie" "新建 charlie 后 ADMIN_USER 切换为 charlie"
assert_rc 0 grep -qxF "usermod -aG sudo charlie" "${CALLS_LOG}"
assert_contains "$(cat "${CALLS_LOG}")" "adduser --disabled-password" "新建用户禁用 adduser 交互式 passwd"
assert_rc 0 grep -qF "chpasswd charlie:len=22" "${CALLS_LOG}"
assert_eq "$(pw_state charlie)" "P" "新建 charlie 默认设置随机密码"

: > "${CALLS_LOG}"
# 选 0 -> dave -> 确认创建 y -> 不加入 sudo 组 n -> 不生成随机密码 n
assert_rc 0 act user_do_switch <<< $'0\ndave\ny\nn\nn\n'
assert_eq "${ADMIN_USER}" "dave" "新建 dave 后 ADMIN_USER 切换为 dave"
assert_rc 1 grep -qF "usermod -aG sudo dave" "${CALLS_LOG}"
assert_rc 1 grep -qF "chpasswd dave" "${CALLS_LOG}"

# 清理测试新建的 charlie/dave 保持后续场景可控
awk -F: '$1!="charlie" && $1!="dave"{print}' "${STATE_DIR}/passwd" > "${STATE_DIR}/passwd.tmp"
mv "${STATE_DIR}/passwd.tmp" "${STATE_DIR}/passwd"

# ============ 4. 菜单 4 项 2：root / 普通用户改密、随机密码、锁定与解锁 ============
ADMIN_USER="alice"
: > "${CALLS_LOG}"
# 4a. 为 root 生成 22 位随机密码（选 2=root，再选 2=随机密码）
rc=0
pw_root_out="$(act user_do_password_menu <<< $'2\n2\n' 2>&1)" || rc=$?
assert_eq "${rc}" "0" "root 生成随机密码返回 0"
assert_rc 0 grep -qF "chpasswd root:len=22" "${CALLS_LOG}"
assert_rc 0 grep -qF "/etc/shadow" <<<"${pw_root_out}"
assert_contains_all "${pw_root_out}" "随机密码盒框" "+--[ 一次性随机密码 · root ]" "目标账号" "登录密码" "[OK] 密码已生效（passwd -S 已确认）" "[!] 仅显示这一次"

# 4b. 为 root 手动改密（选 2=root，再选 1=手动 passwd）
: > "${CALLS_LOG}"
assert_rc 0 act user_do_password_menu <<< $'2\n1\n'
assert_rc 0 grep -qxF "passwd root" "${CALLS_LOG}"

# 4c. 锁定 alice 密码（选 1=alice，再选 3=锁定，确认 y）
: > "${CALLS_LOG}"
assert_rc 0 act user_do_password_menu <<< $'1\n3\ny\n'
assert_rc 0 grep -qxF "passwd -l alice" "${CALLS_LOG}"
assert_eq "$(pw_state alice)" "L" "锁定后 alice passwd -S 为 L"

# 4d. 解锁 alice 密码（选 1=alice，再选 4=解锁，确认 y）
: > "${CALLS_LOG}"
assert_rc 0 act user_do_password_menu <<< $'1\n4\ny\n'
assert_rc 0 grep -qxF "passwd -u alice" "${CALLS_LOG}"
assert_eq "$(pw_state alice)" "P" "解锁后 alice passwd -S 恢复 P"

# 4e. 标准初始化兼容：user_do_password 直接对 ADMIN_USER 设 22 位随机密码
: > "${CALLS_LOG}"
assert_rc 0 act user_do_password <<< $'2\n'
assert_rc 0 grep -qF "chpasswd alice:len=22" "${CALLS_LOG}"

# ============ 5. 菜单 4 项 3：sudo 组与 NOPASSWD 管理及硬拦截 ============
# 5a. 硬拦截：AllowUsers 仅含 alice（非 root）时，禁止将 alice 移出 sudo 组
printf 'allowusers root alice\n' > "${SSHD_OUT_FILE}"
ADMIN_USER="alice"; : > "${CALLS_LOG}"
run_cap act user_do_sudo_menu <<< $'1\n'
assert_eq "${CAP_RC}" "1" "AllowUsers 唯一非 root 移出 sudo 组返回 1"
assert_contains "${CAP_OUT}" "硬拦截" "AllowUsers 唯一非 root 移出 sudo 组提示硬拦截"
assert_rc 1 grep -qF "gpasswd -d alice sudo" "${CALLS_LOG}"

# 5b. 正常路径：AllowUsers 含 alice bob，将 bob 加入再移出 sudo 组
cat > "${SSHD_OUT_FILE}" <<'EOF'
port 22222
permitrootlogin no
passwordauthentication no
pubkeyauthentication yes
allowusers alice bob@10.0.0.1
EOF
ADMIN_USER="bob"
: > "${CALLS_LOG}"
assert_rc 0 act user_do_sudo_menu <<< $'1\ny\n'
assert_rc 0 grep -qxF "usermod -aG sudo bob" "${CALLS_LOG}"
assert_rc 0 user_in_sudo_group "bob"

assert_rc 0 act user_do_sudo_menu <<< $'1\ny\n'
assert_rc 0 grep -qxF "gpasswd -d bob sudo" "${CALLS_LOG}"
assert_rc 1 user_in_sudo_group "bob"

# 5c. NOPASSWD 开关：开启写 sudoers.d/bob + visudo -c；关闭备份并删除
: > "${CALLS_LOG}"
assert_rc 0 act user_do_sudo_menu <<< $'2\ny\n'
assert_rc 0 test -f "${SUDOERS_D_DIR}/bob"
assert_rc 0 grep -qF "visudo -c" "${CALLS_LOG}"

sleep 1
assert_rc 0 act user_do_sudo_menu <<< $'2\ny\n'
assert_rc 1 test -f "${SUDOERS_D_DIR}/bob"

# 5d. user_do_sudo --enable：免二次确认单向开启、已开启幂等、unknown 拒写与非法参数拦截
: > "${CALLS_LOG}"
run_cap act user_do_sudo --enable < /dev/null
assert_eq "${CAP_RC}" "0" "user_do_sudo --enable 在空标准输入下直接开启成功"
assert_rc 0 test -f "${SUDOERS_D_DIR}/bob"
assert_rc 0 grep -qF "visudo -c" "${CALLS_LOG}"
assert_not_contains "${CAP_OUT}" "把 sudo 免密从" "单向开启不触发切换确认"

: > "${CALLS_LOG}"
run_cap act user_do_sudo --enable < /dev/null
assert_eq "${CAP_RC}" "0" "user_do_sudo --enable 在已开启时幂等返回 0"
assert_contains "${CAP_OUT}" "已满足" "已开启时提示已满足"
assert_rc 1 grep -qF "visudo -c" "${CALLS_LOG}"

rm -f -- "${SUDOERS_D_DIR}/bob"
cp "${STATE_DIR}/sudo_nopw" "${STATE_DIR}/sudo_nopw.bak"
printf 'alice:yes\n' > "${STATE_DIR}/sudo_nopw"
: > "${CALLS_LOG}"
run_cap act user_do_sudo --enable < /dev/null
mv "${STATE_DIR}/sudo_nopw.bak" "${STATE_DIR}/sudo_nopw"
assert_eq "${CAP_RC}" "1" "user_do_sudo --enable 在 sudo_state=unknown 时拒绝写入并返回 1"
assert_contains "${CAP_OUT}" "拒绝开启" "sudo_state=unknown 时输出拒绝开启"
assert_rc 1 test -f "${SUDOERS_D_DIR}/bob"

run_cap act user_do_sudo --bogus < /dev/null
assert_eq "${CAP_RC}" "1" "user_do_sudo 未知参数返回 1"
assert_contains "${CAP_OUT}" "未知参数" "未知参数提示"

# ============ 6. 菜单 4 项 8：删除普通用户（硬拦截 + 正常路径） ============
# 此时可登录普通用户排序为：1) alice, 2) bob
# 6a. 硬拦截 ①：SUDO_USER 命中
: > "${CALLS_LOG}"
# shellcheck disable=SC2034
SUDO_USER="alice"
run_cap act user_do_delete <<< $'1\n'
unset SUDO_USER
assert_eq "${CAP_RC}" "1" "SUDO_USER 命中时拒绝删除"
assert_contains "${CAP_OUT}" "硬拦截" "SUDO_USER 命中硬拦截"
assert_rc 1 grep -qF "deluser" "${CALLS_LOG}"

# 6b. 硬拦截 ①：logname 命中
: > "${CALLS_LOG}"
printf 'alice\n' > "${LOGNAME_FILE}"
run_cap act user_do_delete <<< $'1\n'
printf 'root\n' > "${LOGNAME_FILE}"
assert_eq "${CAP_RC}" "1" "logname 命中时拒绝删除"
assert_contains "${CAP_OUT}" "硬拦截" "logname 命中硬拦截"
assert_rc 1 grep -qF "deluser" "${CALLS_LOG}"

# 6c. 硬拦截 ①：who 命中（logname 不可用时）
: > "${CALLS_LOG}"
printf '\n' > "${LOGNAME_FILE}"
run_cap act user_do_delete <<< $'1\n'
printf 'root\n' > "${LOGNAME_FILE}"
assert_eq "${CAP_RC}" "1" "who 命中时拒绝删除"
assert_contains "${CAP_OUT}" "硬拦截" "who 命中硬拦截"
assert_rc 1 grep -qF "deluser" "${CALLS_LOG}"

# 6d. 硬拦截 ②：AllowUsers 唯一非 root 用户（先清掉 who 中的 alice 避免被拦截 ① 提前截住）
printf 'root     pts/0        2026-12-04 07:00 (1.2.3.4)\n' > "${WHO_FILE}"
printf 'allowusers root alice\n' > "${SSHD_OUT_FILE}"
: > "${CALLS_LOG}"
run_cap act user_do_delete <<< $'1\n'
assert_eq "${CAP_RC}" "1" "AllowUsers 唯一非 root 时拒绝删除"
assert_contains "${CAP_OUT}" "唯一的非 root 用户" "AllowUsers 唯一非 root 拒绝提示"
assert_rc 1 grep -qF "deluser" "${CALLS_LOG}"

# 6e. pgrep 活跃进程提示：答 n 取消，不删
cat > "${SSHD_OUT_FILE}" <<'EOF'
port 22222
permitrootlogin no
passwordauthentication no
pubkeyauthentication yes
allowusers alice bob@10.0.0.1
EOF
printf 'bob:202\n' >> "${PGREP_FILE}"
: > "${CALLS_LOG}"
run_cap act user_do_delete <<< $'2\nn\n'
assert_eq "${CAP_RC}" "0" "pgrep 发现进程且答 n 时安全取消返回 0"
assert_contains "${CAP_OUT}" "202" "pgrep 展示活跃 PID 202"
assert_rc 1 grep -qF "deluser" "${CALLS_LOG}"

# 6f. 用户名拼写不匹配：取消删除
printf 'alice:101\n' > "${PGREP_FILE}"
: > "${CALLS_LOG}"
assert_rc 0 act user_do_delete <<< $'2\nwrongname\n'
assert_rc 1 grep -qF "deluser" "${CALLS_LOG}"

# 6g. 正常删除 bob（保留主目录 + 清理 sudoers.d/bob + 重置 ADMIN_USER + AllowUsers 提示后选 n 暂不重跑加固）
printf 'bob ALL=(ALL) NOPASSWD: ALL\n' > "${SUDOERS_D_DIR}/bob"
rm -rf -- "${BK_ROOT}"
ADMIN_USER="bob"
: > "${CALLS_LOG}"
run_cap act user_do_delete <<< $'2\nbob\nn\nn\n'
assert_eq "${CAP_RC}" "0" "正常删除 bob 返回 0"
assert_rc 1 test -f "${SUDOERS_D_DIR}/bob"
assert_rc 0 grep -qxF "deluser bob" "${CALLS_LOG}"
assert_rc 0 grep -qF "visudo -c" "${CALLS_LOG}"
assert_contains "${CAP_OUT}" "菜单 5" "正常删除后提示更新 AllowUsers"
assert_eq "${ADMIN_USER}" "" "删除当前 ADMIN_USER 后在多 AllowUsers 下清空"
assert_backup_has "${BK_ROOT}" bob "" "删除用户前应先备份 ${SUDOERS_D_DIR}/bob"

# 6h. 硬拦截 ③：sshd -T 失败且全机仅剩 1 个可登录普通用户（此时只剩 alice）
: > "${SSHD_OUT_FILE}"
: > "${CALLS_LOG}"
run_cap act user_do_delete <<< $'1\n'
assert_eq "${CAP_RC}" "1" "sshd -T 失败且仅剩 1 个普通用户时拒绝删除"
assert_contains "${CAP_OUT}" "硬拦截" "唯一普通用户硬拦截"
assert_rc 1 grep -qF "deluser" "${CALLS_LOG}"

# 6i. 允许删除主目录（--remove-home）及无 deluser 时退化 userdel -r
cat > "${SSHD_OUT_FILE}" <<'EOF'
port 22222
permitrootlogin no
passwordauthentication no
pubkeyauthentication yes
allowusers alice
EOF
printf 'charlie:x:1002:1002::%s/charlie:/bin/bash\n' "${FAKE_HOME}" >> "${STATE_DIR}/passwd"
printf 'dave:x:1003:1003::%s/dave:/bin/bash\n' "${FAKE_HOME}" >> "${STATE_DIR}/passwd"
: > "${CALLS_LOG}"
# 排序后：1) alice, 2) charlie, 3) dave；删除 charlie 并同时删主目录 y（删除当前 ADMIN_USER 时自动回填唯一 AllowUsers 用户 alice）
ADMIN_USER="charlie"
assert_rc 0 act user_do_delete <<< $'2\ncharlie\ny\n'
assert_rc 0 grep -qxF "deluser --remove-home charlie" "${CALLS_LOG}"
assert_eq "${ADMIN_USER}" "alice" "删除 charlie 后 auto_detect_admin 回填为 alice"

# 缺 deluser 时退化 userdel -r
rm -f -- "${MOCK_BIN}/deluser"
NARROW_BIN="${TEST_TMP}/narrow_userdel"
make_narrow_bin "${NARROW_BIN}" bash awk sed grep tr cat mkdir mv rm chmod cp cmp find sort tail head wc basename dirname mktemp
SAVED_PATH="${PATH}"
export PATH="${MOCK_BIN}:${NARROW_BIN}"
: > "${CALLS_LOG}"
# 此时剩 1) alice, 2) dave
assert_rc 0 act user_do_delete <<< $'2\ndave\ny\n'
export PATH="${SAVED_PATH}"
assert_rc 0 grep -qxF "userdel -r dave" "${CALLS_LOG}"

# ============ 7. 菜单 4 顶部状态区与 8 项菜单渲染 ============
ADMIN_USER="alice"
run_cap act user_menu <<< $'0\n'
assert_eq "${CAP_RC}" "0" "user_menu 绘制与退出返回 0"
assert_contains_all "${CAP_OUT}" "user_menu" "sudo 组" "在 sudo 组" "AllowUsers" "命中" "查看系统用户总览" "删除普通用户"

finish_test_file "test_users"
