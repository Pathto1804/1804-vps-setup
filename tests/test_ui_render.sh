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

make_mock_bin sshd '[[ "${1:-}" == "-T" ]] && printf "port 22222\npermitrootlogin no\npasswordauthentication no\npubkeyauthentication yes\nallowusers alice\nmaxauthtries 3\n"'
make_mock_bin ufw '[[ "${1:-}" == "status" ]] && printf "Status: active\nDefault: deny (incoming), allow (outgoing), disabled (routed)\n[ 1] 22222/tcp                  ALLOW IN    Anywhere\n"'
make_mock_bin id '
case "${1:-}" in
  -u) [[ "${2:-}" == "alice" || "${2:-}" == "root" ]] && { [[ "${2}" == "root" ]] && echo 0 || echo 1000; exit 0; } ;;
  -g) [[ "${2:-}" == "alice" ]] && { echo 1000; exit 0; } ;;
  -nG) [[ "${2:-}" == "alice" ]] && { echo "alice sudo"; exit 0; } ;;
esac; exit 1'
make_mock_bin getent '[[ "${1:-}" == "passwd" && "${2:-}" == "alice" ]] && echo "alice:x:1000:1000::${TEST_TMP}/alice:/bin/bash"'
mkdir -p "${TEST_TMP}/alice/.ssh"
printf 'ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAITestKey alice@test\n' > "${TEST_TMP}/alice/.ssh/authorized_keys"
make_mock_bin fail2ban-client 'printf "Status for the jail: sshd\nCurrently banned: 0\n"'
make_mock_bin systemctl '[[ "${1:-}" == "is-active" ]] && echo "active"; exit 0'
make_mock_bin free 'printf "               total        used        free      shared  buff/cache   available\nMem:            3920         512        2200          16        1208        3100\nSwap:           2048           0        2048\n"'
make_mock_bin swapon 'echo "/swapfile file 2048M 0B -2"'
make_mock_bin sysctl 'case "${2:-}" in net.ipv4.tcp_congestion_control) echo bbr ;; net.core.default_qdisc) echo fq ;; *) echo 10 ;; esac'
make_mock_bin dpkg-query 'echo "install ok installed"'
make_mock_bin apt-get 'echo "0 upgraded, 0 newly installed, 0 to remove and 0 not upgraded."'
make_mock_bin timedatectl '[[ "${1:-}" == "show" ]] && { echo "Asia/Shanghai"; exit 0; }; echo "NTP service: active"'
make_mock_bin passwd 'echo "alice P 01/01/2026 0 99999 7 -1"'
make_mock_bin sudo 'echo "    (ALL : ALL) ALL"'

printf 'APT::Periodic::Update-Package-Lists "1";\nAPT::Periodic::Unattended-Upgrade "1";\n' > "${UA_FILE}"
printf '[sshd]\nport = 22222\n' > "${JAIL}"
printf 'Port 22222\n' > "${HARD}"

# 1. 颜色探测与剥离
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
assert_not_contains "${out_nontty}" "${ESC}[" "非 TTY 输出不含 ANSI 转义序列"

# 1b. TTY + xterm-256color 启用标准 16 色（含青色 C_C）
UI_TEST_TTY=1
NO_COLOR=""
TERM="xterm-256color"
ui_init_caps
assert_eq "${UI_COLOR}" "1" "TTY + xterm-256color 时 UI_COLOR=1"
assert_eq "${C_C}" "${ESC}[36m" "C_C 为标准青色 36m"
out_tty="$(COLUMNS=80 draw_main_menu)"
assert_contains "${out_tty}" "${ESC}[36m" "TTY 彩色输出含 C_C"

# 1c. NO_COLOR=1 剥离全部颜色
UI_TEST_TTY=1
NO_COLOR="1"
TERM="xterm-256color"
ui_init_caps
assert_eq "${UI_COLOR}" "0" "NO_COLOR=1 时 UI_COLOR=0"
assert_eq "${C_G}${C_Y}${C_R}${C_B}${C_D}${C_C}${C_0}" "" "NO_COLOR=1 时剥离全部颜色变量"
out_nc="$(COLUMNS=80 draw_main_menu)"
assert_not_contains "${out_nc}" "${ESC}[" "NO_COLOR=1 输出不含 ANSI 转义序列"

# 1d. TERM=dumb 与 TERM=unknown 剥离全部颜色
NO_COLOR=""
for bad_term in dumb unknown; do
  TERM="${bad_term}"
  ui_init_caps
  assert_eq "${UI_COLOR}" "0" "TERM=${bad_term} 时 UI_COLOR=0"
  out_bad="$(COLUMNS=80 draw_main_menu)"
  assert_not_contains "${out_bad}" "${ESC}[" "TERM=${bad_term} 输出不含 ANSI 转义序列"
done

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
assert_true "ui_banner 大字行宽在 1..52 (${banner_max_w})" test "${banner_max_w}" -gt 0 -a "${banner_max_w}" -le 52
assert_contains "${banner_out}" "  v${APP_VERSION} · 测试简介" "ui_banner 包含版本号与简介"

for pair in "en_US.UTF-8:1:UTF-8" "C:0:ASCII"; do
  IFS=':' read -r loc want_u8 tag <<< "${pair}"
  LC_ALL="${loc}" LANG="en_US.UTF-8" ui_init_caps
  assert_eq "${UI_UTF8}" "${want_u8}" "LC_ALL=${loc} 时 UI_UTF8=${want_u8}"
  out_loc="$(COLUMNS=80 draw_main_menu)"
  assert_contains_all "${out_loc}" "${tag} 主菜单" "<  / ( __ )" "|--[ 系统状态 ]" "|--[ 操作菜单 ]" "[OK] 22222" "+---"
  [[ "${want_u8}" == "1" ]] && assert_contains "${out_loc}" "v${APP_VERSION} ·" "${tag} 主菜单包含版本号"
  for bad_u8 in "╭" "├" "│" "╰" "●" "▲" "○" "✕" "━" "╸"; do
    assert_not_contains "${out_loc}" "${bad_u8}" "${tag} 模式不应输出 ${bad_u8}"
  done
  assert_eq "$(ui_badge ok "ok")" "[OK] ok" "${tag} ok 徽章"
  assert_eq "$(ui_badge warn "w")" "[!] w" "${tag} warn 徽章"
  assert_eq "$(ui_badge none "n")" "[-] n" "${tag} none 徽章"
  assert_eq "$(ui_badge err "e")" "[X] e" "${tag} err 徽章"
done

LC_ALL="" LC_CTYPE="C.utf8" LANG="C" ui_init_caps
assert_eq "${UI_UTF8}" "1" "LC_CTYPE=C.utf8 时启用 UI_UTF8=1"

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
assert_true "COLUMNS=0 兜底宽度在 56..88 (${UI_W})" test "${UI_W}" -ge 56 -a "${UI_W}" -le 88

# 3a. 宽屏 >=78：4行×2列紧凑双栏 + 总行数压进一屏（<=23行）
out_78="$(COLUMNS=78 draw_main_menu)"
assert_contains "$(grep 'SSH 端口' <<<"${out_78}" || true)" "UFW" "78 列时 SSH 端口与 UFW 同行"
assert_contains "$(grep '管理员' <<<"${out_78}" || true)" "公钥" "78 列时管理员与公钥同行"
assert_contains "$(grep 'fail2ban' <<<"${out_78}" || true)" "Swap" "78 列时 fail2ban 与 Swap 同行"
assert_contains "$(grep 'BBR' <<<"${out_78}" || true)" "自动更新" "78 列时 BBR 与自动更新同行"

out_80="$(COLUMNS=80 draw_main_menu)"
total_lines="$(printf '%s\n' "${out_80}" | wc -l | tr -d '[:space:]')"
assert_true "80 列主菜单行数 <= 23 (${total_lines})" test "${total_lines}" -le 23
assert_contains_all "${out_80}" "主菜单" "[0] 标准初始化" "q) 退出"
for removed_grp in "系统准备" "安全与访问" "调优与排障"; do
  assert_not_contains "${out_80}" "${removed_grp}" "主菜单已移除独立分组标题 [${removed_grp}]"
done

# 3b. 窄屏 <78：自动回退单列
out_77="$(COLUMNS=77 draw_main_menu)"
assert_not_contains "$(grep 'SSH 端口' <<<"${out_77}" || true)" "UFW" "77 列窄屏回退单列：SSH 端口与 UFW 分行"
assert_contains "${out_77}" "UFW" "77 列窄屏保留 UFW 行"

out_60="$(COLUMNS=60 draw_main_menu)"
assert_not_contains "$(grep '管理员' <<<"${out_60}" || true)" "公钥" "60 列窄屏回退单列：管理员与公钥分行"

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
contains_str_line="$(grep '管理员' <<<"${out_long}" || true)"
assert_contains "${contains_str_line}" "${long_admin}" "左列超长时完整保留用户名不截断"
assert_not_contains "${contains_str_line}" "公钥" "左列超长时安全回退单列不挤压右列"
# shellcheck disable=SC2034
ADMIN_USER="alice"

# ============ 4. 步骤进度条 1-9（UTF-8 & ASCII 统一纯 ASCII） ============
for pair in "en_US.UTF-8:UTF-8" "C:ASCII"; do
  IFS=':' read -r loc tag <<< "${pair}"
  LC_ALL="${loc}" ui_init_caps
  for s in 1 2 3 4 5 6 7 8 9; do
    sb="$(step_banner "${s}" "测试步骤${s}")"
    assert_contains "${sb}" "+-- [${s}/9] " "${tag} 步骤 ${s}/9 格式"
    [[ "${loc}" == "en_US.UTF-8" ]] && assert_contains "${sb}" "  测试步骤${s}" "${tag} 步骤 ${s}/9 标题"
  done
  assert_contains "$(step_banner 3 "时区与 NTP")" "+-- [3/9] ###>------  时区与 NTP" "${tag} 步骤 3/9 进度条精确匹配"
  assert_contains "$(step_banner 9 "终检")" "+-- [9/9] ##########  终检" "${tag} 步骤 9/9 满格进度条"
done

# ============ 5. 10 个常规子菜单渲染回归 ============
LC_ALL="en_US.UTF-8"; ui_init_caps
for m in base_menu user_menu user_do_password_menu user_do_sudo_menu fw_menu f2b_menu bbr_menu verify_menu timezone_menu; do
  assert_rc 0 act "${m}" <<< $'0\n'
done
assert_rc 0 act mirror_info_menu <<< $'n\n\n'

m_bbr="$(COLUMNS=80 act bbr_menu <<< $'0\n')"
assert_contains_all "${m_bbr}" "bbr_menu" "+--[ 网络与 BBR ]" "[OK] bbr"
for bad_u8 in "╭" "├" "│" "╰" "●" "▲" "○" "✕" "━" "╸"; do
  assert_not_contains "${m_bbr}" "${bad_u8}" "bbr_menu 不应输出旧版符号 ${bad_u8}"
done

finish_test_file "test_ui_render"
