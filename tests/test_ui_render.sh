#!/usr/bin/env bash
set -uo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=tests/lib/mock_env.sh
source "${REPO_ROOT}/tests/lib/mock_env.sh"

setup_test_env
load_script_functions "${REPO_ROOT}/00-tui.sh"

# 打桩菜单依赖的系统探测命令，避免触及宿主机状态
# shellcheck disable=SC2034
ADMIN_USER="alice"
# shellcheck disable=SC2034
REPORT="${TEST_TMP}/vps-init-report.md"
HARD="${TEST_TMP}/01-hardening.conf"
JAIL="${TEST_TMP}/jail.local"
# shellcheck disable=SC2034
BBR_CONF="${TEST_TMP}/99-bbr.conf"
# shellcheck disable=SC2034
GAI_CONF="${TEST_TMP}/gai.conf"
UA_FILE="${TEST_TMP}/20auto-upgrades"

make_mock_bin sshd '
if [[ "${1:-}" == "-T" ]]; then
  cat <<EOF
port 22222
permitrootlogin no
passwordauthentication no
pubkeyauthentication yes
allowusers alice
maxauthtries 3
EOF
fi
'
make_mock_bin ufw '
case "${1:-}" in
  status)
    echo "Status: active"
    echo "Default: deny (incoming), allow (outgoing), disabled (routed)"
    echo "[ 1] 22222/tcp                  ALLOW IN    Anywhere"
    ;;
esac
'
make_mock_bin id '
case "${1:-}" in
  -u) [[ "${2:-}" == "alice" || "${2:-}" == "root" ]] && { [[ "${2}" == "root" ]] && echo 0 || echo 1000; exit 0; } ;;
  -g) [[ "${2:-}" == "alice" ]] && { echo 1000; exit 0; } ;;
  -nG) [[ "${2:-}" == "alice" ]] && { echo "alice sudo"; exit 0; } ;;
esac
exit 1
'
make_mock_bin getent '
if [[ "${1:-}" == "passwd" && "${2:-}" == "alice" ]]; then
  echo "alice:x:1000:1000::${TEST_TMP}/alice:/bin/bash"
fi
'
mkdir -p "${TEST_TMP}/alice/.ssh"
printf 'ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAITestKey alice@test\n' > "${TEST_TMP}/alice/.ssh/authorized_keys"
make_mock_bin fail2ban-client 'echo "Status for the jail: sshd"; echo "Currently banned: 0"'
make_mock_bin systemctl '
case "${1:-}" in
  is-active) echo "active"; exit 0 ;;
esac
exit 0
'
make_mock_bin free '
cat <<EOF
               total        used        free      shared  buff/cache   available
Mem:            3920         512        2200          16        1208        3100
Swap:           2048           0        2048
EOF
'
make_mock_bin swapon 'echo "/swapfile file 2048M 0B -2"'
make_mock_bin sysctl '
case "${2:-}" in
  net.ipv4.tcp_congestion_control) echo "bbr" ;;
  net.core.default_qdisc) echo "fq" ;;
  *) echo "10" ;;
esac
'
make_mock_bin dpkg-query 'echo "install ok installed"'
make_mock_bin apt-get 'echo "0 upgraded, 0 newly installed, 0 to remove and 0 not upgraded."'
make_mock_bin timedatectl '
if [[ "${1:-}" == "show" ]]; then echo "Asia/Shanghai"; exit 0; fi
echo "NTP service: active"
'
make_mock_bin passwd 'echo "alice P 01/01/2026 0 99999 7 -1"'
make_mock_bin sudo 'echo "    (ALL : ALL) ALL"'

printf 'APT::Periodic::Update-Package-Lists "1";\nAPT::Periodic::Unattended-Upgrade "1";\n' > "${UA_FILE}"
printf '[sshd]\nport = 22222\n' > "${JAIL}"
printf 'Port 22222\n' > "${HARD}"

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

# ============ 1. 颜色探测与剥离 ============
ESC=$'\e'

# 1a. 非 TTY 管道下自动剥离颜色
# shellcheck disable=SC2034
UI_TEST_TTY=0
# shellcheck disable=SC2034
NO_COLOR=""
TERM="xterm-256color"
LC_ALL="en_US.UTF-8"
ui_init_caps
assert_eq "${UI_COLOR}" "0" "非 TTY 时 UI_COLOR=0"
assert_eq "${C_C}" "" "非 TTY 时 C_C 为空"
out_nontty="$(COLUMNS=80 draw_main_menu)"
not_contains_str "${out_nontty}" "${ESC}[" "非 TTY 输出不含 ANSI 转义序列"

# 1b. TTY + xterm-256color 启用标准 16 色（含青色 C_C）
UI_TEST_TTY=1
NO_COLOR=""
TERM="xterm-256color"
ui_init_caps
assert_eq "${UI_COLOR}" "1" "TTY + xterm-256color 时 UI_COLOR=1"
assert_eq "${C_C}" "${ESC}[36m" "C_C 为标准青色 36m"
out_tty="$(COLUMNS=80 draw_main_menu)"
contains_str "${out_tty}" "${ESC}[36m" "TTY 彩色输出含 C_C"

# 1c. NO_COLOR=1 剥离全部颜色
UI_TEST_TTY=1
NO_COLOR="1"
TERM="xterm-256color"
ui_init_caps
assert_eq "${UI_COLOR}" "0" "NO_COLOR=1 时 UI_COLOR=0"
assert_eq "${C_G}${C_Y}${C_R}${C_B}${C_D}${C_C}${C_0}" "" "NO_COLOR=1 时剥离全部颜色变量"
out_nc="$(COLUMNS=80 draw_main_menu)"
not_contains_str "${out_nc}" "${ESC}[" "NO_COLOR=1 输出不含 ANSI 转义序列"

# 1d. TERM=dumb 与 TERM=unknown 剥离全部颜色
NO_COLOR=""
TERM="dumb"
ui_init_caps
assert_eq "${UI_COLOR}" "0" "TERM=dumb 时 UI_COLOR=0"
out_dumb="$(COLUMNS=80 draw_main_menu)"
not_contains_str "${out_dumb}" "${ESC}[" "TERM=dumb 输出不含 ANSI 转义序列"

TERM="unknown"
ui_init_caps
assert_eq "${UI_COLOR}" "0" "TERM=unknown 时 UI_COLOR=0"
out_unk="$(COLUMNS=80 draw_main_menu)"
not_contains_str "${out_unk}" "${ESC}[" "TERM=unknown 输出不含 ANSI 转义序列"

# ============ 2. 纯 ASCII 视觉风格与 UTF-8 / ASCII locale 兼容性 ============
# shellcheck disable=SC2034
UI_TEST_TTY=0
# shellcheck disable=SC2034
NO_COLOR=""
TERM="xterm-256color"

# Banner 独立宽度校验（4 行大字每行 <=52 列 + 1 行简介，确保 COLUMNS=56 不断行）
banner_out="$(UI_TEST_TTY=0 NO_COLOR=1 ui_banner "${APP_VERSION}" "测试简介")"
banner_art="$(head -n 4 <<<"${banner_out}")"
banner_lines="$(printf '%s\n' "${banner_art}" | wc -l | tr -d '[:space:]')"
assert_eq "${banner_lines}" "4" "ui_banner 大字占 4 行"
banner_max_w=0
while IFS= read -r bline; do
  if (( ${#bline} > banner_max_w )); then
    banner_max_w="${#bline}"
  fi
done <<< "${banner_art}"
if (( banner_max_w > 0 && banner_max_w <= 52 )); then
  TEST_PASS=$((TEST_PASS + 1))
else
  TEST_FAIL=$((TEST_FAIL + 1))
  printf 'FAIL: ui_banner 大字行宽越界 (%s, 期望 1..52)\n' "${banner_max_w}" >&2
fi
contains_str "${banner_out}" "  v${APP_VERSION} · 测试简介" "ui_banner 包含版本号与简介"

LC_ALL="en_US.UTF-8"
ui_init_caps
assert_eq "${UI_UTF8}" "1" "LC_ALL=en_US.UTF-8 启用 UI_UTF8=1"
out_u8="$(COLUMNS=80 draw_main_menu)"
contains_str "${out_u8}" "<  / ( __ )" "UTF-8 主菜单包含 1804 VPS 大字 Banner"
contains_str "${out_u8}" "v${APP_VERSION} ·" "UTF-8 主菜单包含版本号"
contains_str "${out_u8}" "|--[ 系统状态 ]" "UTF-8 系统状态区块头为纯 ASCII"
contains_str "${out_u8}" "|--[ 操作菜单 ]" "UTF-8 操作菜单区块头为纯 ASCII"
contains_str "${out_u8}" "[OK] 22222" "UTF-8 正常徽章为 [OK]"
contains_str "${out_u8}" "+---" "UTF-8 底边框为纯 ASCII"
for bad_u8 in "╭" "├" "│" "╰" "●" "▲" "○" "✕" "━" "╸"; do
  not_contains_str "${out_u8}" "${bad_u8}" "UTF-8 模式下主菜单也不应输出旧版符号 ${bad_u8}"
done

# LC_ALL=C 优先于 LANG=en_US.UTF-8 -> UI_UTF8=0 且保持纯 ASCII 渲染
LC_ALL="C"
LANG="en_US.UTF-8"
ui_init_caps
assert_eq "${UI_UTF8}" "0" "LC_ALL=C 时 UI_UTF8=0"
out_asc="$(COLUMNS=80 draw_main_menu)"
contains_str "${out_asc}" "<  / ( __ )" "ASCII 主菜单包含 1804 VPS 大字 Banner"
contains_str "${out_asc}" "|--[ 系统状态 ]" "ASCII 系统状态区块头"
contains_str "${out_asc}" "|--[ 操作菜单 ]" "ASCII 操作菜单区块头"
contains_str "${out_asc}" "[OK] 22222" "ASCII 正常徽章 [OK]"
contains_str "${out_asc}" "+---" "ASCII 底边框"
for bad_u8 in "╭" "├" "│" "╰" "●" "▲" "○" "✕" "━" "╸"; do
  not_contains_str "${out_asc}" "${bad_u8}" "ASCII 降级模式不应输出 ${bad_u8}"
done

LC_ALL=""
LC_CTYPE="C.utf8"
LANG="C"
ui_init_caps
assert_eq "${UI_UTF8}" "1" "LC_CTYPE=C.utf8 时启用 UI_UTF8=1"

# 徽章四态检查（UTF-8 & ASCII 下统一纯 ASCII 硬朗徽章）
LC_ALL="en_US.UTF-8"; ui_init_caps
assert_eq "$(ui_badge ok "ok")" "[OK] ok" "UTF-8 ok 徽章"
assert_eq "$(ui_badge warn "w")" "[!] w" "UTF-8 warn 徽章"
assert_eq "$(ui_badge none "n")" "[-] n" "UTF-8 none 徽章"
assert_eq "$(ui_badge err "e")" "[X] e" "UTF-8 err 徽章"

LC_ALL="C"; ui_init_caps
assert_eq "$(ui_badge ok "ok")" "[OK] ok" "ASCII ok 徽章"
assert_eq "$(ui_badge warn "w")" "[!] w" "ASCII warn 徽章"
assert_eq "$(ui_badge none "n")" "[-] n" "ASCII none 徽章"
assert_eq "$(ui_badge err "e")" "[X] e" "ASCII err 徽章"

# ============ 3. 宽度钳位 [56, 88] 与主菜单宽屏双栏 / 窄屏回退 ============
LC_ALL="en_US.UTF-8"
ui_init_caps

COLUMNS=40 ui_refresh_width
assert_eq "${UI_W}" "56" "COLUMNS=40 钳位到 56"
COLUMNS=120 ui_refresh_width
assert_eq "${UI_W}" "88" "COLUMNS=120 钳位到 88"
err_w="$(COLUMNS=0 ui_refresh_width 2>&1)"
assert_eq "${err_w}" "" "COLUMNS=0 且无 TTY 时 ui_refresh_width 不输出 stderr 错误"
COLUMNS=0 ui_refresh_width
# 无 TTY 或非交互环境下兜底 80（若刚好有 /dev/tty 则至少在 [56,88] 内）
if (( UI_W >= 56 && UI_W <= 88 )); then
  TEST_PASS=$((TEST_PASS + 1))
else
  TEST_FAIL=$((TEST_FAIL + 1))
  printf 'FAIL: COLUMNS=0 兜底宽度越界: %s\n' "${UI_W}" >&2
fi

# 3a. 宽屏 >=78：4行×2列紧凑双栏 + 总行数压进一屏（<=23行）
out_78="$(COLUMNS=78 draw_main_menu)"
line_ssh_ufw="$(grep 'SSH 端口' <<<"${out_78}" || true)"
contains_str "${line_ssh_ufw}" "UFW" "78 列时 SSH 端口与 UFW 同行"
line_adm_key="$(grep '管理员' <<<"${out_78}" || true)"
contains_str "${line_adm_key}" "公钥" "78 列时管理员与公钥同行"
line_f2b_swap="$(grep 'fail2ban' <<<"${out_78}" || true)"
contains_str "${line_f2b_swap}" "Swap" "78 列时 fail2ban 与 Swap 同行"
line_bbr_ua="$(grep 'BBR' <<<"${out_78}" || true)"
contains_str "${line_bbr_ua}" "自动更新" "78 列时 BBR 与自动更新同行"

out_80="$(COLUMNS=80 draw_main_menu)"
total_lines="$(printf '%s\n' "${out_80}" | wc -l | tr -d '[:space:]')"
if (( total_lines <= 23 )); then
  TEST_PASS=$((TEST_PASS + 1))
else
  TEST_FAIL=$((TEST_FAIL + 1))
  printf 'FAIL: 80 列主菜单行数过多 (%s > 23)\n' "${total_lines}" >&2
fi
for expected in "[0] 标准初始化" "q) 退出"; do
  contains_str "${out_80}" "${expected}" "主菜单包含 [${expected}]"
done
for removed_grp in "系统准备" "安全与访问" "调优与排障"; do
  not_contains_str "${out_80}" "${removed_grp}" "主菜单已移除独立分组标题 [${removed_grp}]"
done

# 3b. 窄屏 <78：自动回退单列
out_77="$(COLUMNS=77 draw_main_menu)"
line_77_ssh="$(grep 'SSH 端口' <<<"${out_77}" || true)"
not_contains_str "${line_77_ssh}" "UFW" "77 列窄屏回退单列：SSH 端口与 UFW 分行"
contains_str "${out_77}" "UFW" "77 列窄屏保留 UFW 行"

out_60="$(COLUMNS=60 draw_main_menu)"
line_60_adm="$(grep '管理员' <<<"${out_60}" || true)"
not_contains_str "${line_60_adm}" "公钥" "60 列窄屏回退单列：管理员与公钥分行"

# 3c. 宽屏下左列超长时自动回退单列且绝不截断
long_admin="super_long_administrator_account_name_40c"
ADMIN_USER="${long_admin}"
make_mock_bin id "
case \"\${1:-}\" in
  -u) [[ \"\${2:-}\" == \"${long_admin}\" || \"\${2:-}\" == \"alice\" || \"\${2:-}\" == \"root\" ]] && { echo 1000; exit 0; } ;;
  -g) echo 1000; exit 0 ;;
  -nG) echo \"${long_admin} sudo\"; exit 0 ;;
esac
exit 1
"
mkdir -p "${TEST_TMP}/${long_admin}/.ssh"
make_mock_bin getent "
if [[ \"\${1:-}\" == \"passwd\" && \"\${2:-}\" == \"${long_admin}\" ]]; then
  echo \"${long_admin}:x:1000:1000::${TEST_TMP}/${long_admin}:/bin/bash\"
fi
"
out_long="$(COLUMNS=80 draw_main_menu)"
line_long_adm="$(grep '管理员' <<<"${out_long}" || true)"
contains_str "${line_long_adm}" "${long_admin}" "左列超长时完整保留用户名不截断"
not_contains_str "${line_long_adm}" "公钥" "左列超长时安全回退单列不挤压右列"
# shellcheck disable=SC2034
ADMIN_USER="alice"

# ============ 4. 步骤进度条 1-9（UTF-8 & ASCII 统一纯 ASCII） ============
LC_ALL="en_US.UTF-8"; ui_init_caps
for s in 1 2 3 4 5 6 7 8 9; do
  sb_u8="$(step_banner "${s}" "测试步骤${s}")"
  contains_str "${sb_u8}" "+-- [${s}/9] " "UTF-8 步骤 ${s}/9 格式"
  contains_str "${sb_u8}" "  测试步骤${s}" "UTF-8 步骤 ${s}/9 标题"
done
contains_str "$(step_banner 3 "时区与 NTP")" "+-- [3/9] ###>------  时区与 NTP" "UTF-8 步骤 3/9 进度条精确匹配"
contains_str "$(step_banner 9 "终检")" "+-- [9/9] ##########  终检" "UTF-8 步骤 9/9 满格进度条"

LC_ALL="C"; ui_init_caps
for s in 1 2 3 4 5 6 7 8 9; do
  sb_asc="$(step_banner "${s}" "测试步骤${s}")"
  contains_str "${sb_asc}" "+-- [${s}/9] " "ASCII 步骤 ${s}/9 格式"
done
contains_str "$(step_banner 3 "时区与 NTP")" "+-- [3/9] ###>------  时区与 NTP" "ASCII 步骤 3/9 进度条精确匹配"
contains_str "$(step_banner 9 "终检")" "+-- [9/9] ##########  终检" "ASCII 步骤 9/9 满格进度条"

# ============ 5. 10 个常规子菜单渲染回归 ============
LC_ALL="en_US.UTF-8"; ui_init_caps
assert_rc 0 act base_menu <<< $'0\n'
assert_rc 0 act user_menu <<< $'0\n'
assert_rc 0 act user_do_password_menu <<< $'0\n'
assert_rc 0 act user_do_sudo_menu <<< $'0\n'
assert_rc 0 act fw_menu <<< $'0\n'
assert_rc 0 act f2b_menu <<< $'0\n'
assert_rc 0 act bbr_menu <<< $'0\n'
assert_rc 0 act verify_menu <<< $'0\n'
assert_rc 0 act mirror_info_menu <<< $'n\n\n'
assert_rc 0 act timezone_menu <<< $'0\n'

m_bbr="$(COLUMNS=80 act bbr_menu <<< $'0\n')"
contains_str "${m_bbr}" "+--[ 网络与 BBR ]" "bbr_menu 使用纯 ASCII 开放式区块头"
contains_str "${m_bbr}" "[OK] bbr" "bbr_menu 使用纯 ASCII 前置徽章"
for bad_u8 in "╭" "├" "│" "╰" "●" "▲" "○" "✕" "━" "╸"; do
  not_contains_str "${m_bbr}" "${bad_u8}" "bbr_menu 不应输出旧版符号 ${bad_u8}"
done

finish_test_file "test_ui_render"
