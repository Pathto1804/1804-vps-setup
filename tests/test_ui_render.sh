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
APT_SOURCES_DIR="${TEST_TMP}/etc/apt"
# shellcheck disable=SC2034
CLOUD_CFG_DIR="${TEST_TMP}/etc/cloud"
mkdir -p "${APT_SOURCES_DIR}"
# shellcheck disable=SC2034
BBR_CONF="${TEST_TMP}/99-bbr.conf"
# shellcheck disable=SC2034
GAI_CONF="${TEST_TMP}/gai.conf"
UA_FILE="${TEST_TMP}/20auto-upgrades"

make_mock_bin sshd '[[ "${1:-}" == "-T" ]] && printf "port 22222\npermitrootlogin no\npasswordauthentication no\nkbdinteractiveauthentication no\npubkeyauthentication yes\nallowusers alice\nmaxauthtries 3\n"'
make_mock_bin ufw '[[ "${1:-}" == "status" ]] && printf "Status: active\nDefault: deny (incoming), allow (outgoing), disabled (routed)\n[ 1] 22222/tcp                  ALLOW IN    Anywhere\n"'
make_mock_bin id '
case "${1:-}" in
  -u) [[ "${2:-}" == "alice" || "${2:-}" == "root" ]] && { [[ "${2}" == "root" ]] && echo 0 || echo 1000; exit 0; } ;;
  -g) [[ "${2:-}" == "alice" ]] && { echo 1000; exit 0; } ;;
  -nG) [[ "${2:-}" == "alice" ]] && { echo "alice sudo"; exit 0; } ;;
esac; exit 1'
make_mock_bin getent "[[ \"\${1:-}\" == \"passwd\" && \"\${2:-}\" == \"alice\" ]] && echo \"alice:x:1000:1000::${TEST_TMP}/alice:/bin/bash\""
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
make_mock_bin id '
case "${1:-}" in
  -u) [[ "${2:-}" == "alice" || "${2:-}" == "root" ]] && { [[ "${2}" == "root" ]] && echo 0 || echo 1000; exit 0; } ;;
  -g) [[ "${2:-}" == "alice" ]] && { echo 1000; exit 0; } ;;
  -nG) [[ "${2:-}" == "alice" ]] && { echo "alice sudo"; exit 0; } ;;
esac; exit 1'
make_mock_bin getent "[[ \"\${1:-}\" == \"passwd\" && \"\${2:-}\" == \"alice\" ]] && echo \"alice:x:1000:1000::${TEST_TMP}/alice:/bin/bash\""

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
for bad_u8 in "╭" "├" "│" "╰" "●" "▲" "○" "✕" "━" "╸" "✓" "✗" "⚠" "─"; do
  assert_not_contains "${m_bbr}" "${bad_u8}" "bbr_menu 不应输出旧版符号 ${bad_u8}"
done

# ============ 6. 阶段 A 新增渲染原语：高危闸门 / diff 着色 / 自适应分页 / 步骤回执 ============
# 6a. 高危闸门框（彩色 + NO_COLOR / 非 TTY 降级）
UI_TEST_TTY=1; NO_COLOR=""; TERM="xterm-256color"; LC_ALL="en_US.UTF-8"; ui_init_caps
gate_tty="$(COLUMNS=80; ui_gate_top "测试闸门"; ui_gate_line "风险后果：可能锁死"; ui_gate_end)"
assert_contains_all "${gate_tty}" "高危闸门彩色" "+=!=[ " "高危闸门 · 测试闸门" "|!${ESC}[0m  风险后果：可能锁死" "+=!=" "${ESC}[33m" "${ESC}[31m"

UI_TEST_TTY=1; NO_COLOR="1"; TERM="xterm-256color"; ui_init_caps
gate_nc="$(COLUMNS=80; ui_gate_top "测试闸门"; ui_gate_line "风险后果：可能锁死"; ui_gate_end)"
assert_contains_all "${gate_nc}" "高危闸门 NO_COLOR" "+=!=[ 高危闸门 · 测试闸门 ]=!" "|!  风险后果：可能锁死" "+=!="
assert_not_contains "${gate_nc}" "${ESC}[" "高危闸门 NO_COLOR 不含 ANSI 转义"

UI_TEST_TTY=0; NO_COLOR=""; TERM="xterm-256color"; ui_init_caps
gate_nontty="$(COLUMNS=80; ui_gate_top "测试闸门"; ui_gate_line "风险后果：可能锁死"; ui_gate_end)"
assert_not_contains "${gate_nontty}" "${ESC}[" "高危闸门非 TTY 不含 ANSI 转义"

# 6b. Unified Diff 着色过滤器
sample_diff=$'--- a/conf\n+++ b/conf\n@@ -1,2 +1,2 @@\n keep line\n-Port 22\n+Port 22222'
UI_TEST_TTY=1; NO_COLOR=""; TERM="xterm-256color"; ui_init_caps
diff_tty="$(printf '%s\n' "${sample_diff}" | ui_color_diff)"
assert_contains "${diff_tty}" "${ESC}[1m--- a/conf${ESC}[0m" "diff --- 行加粗"
assert_contains "${diff_tty}" "${ESC}[1m+++ b/conf${ESC}[0m" "diff +++ 行加粗"
assert_contains "${diff_tty}" "${ESC}[36m@@ -1,2 +1,2 @@${ESC}[0m" "diff @@ 行青色"
assert_contains "${diff_tty}" "${ESC}[31m-Port 22${ESC}[0m" "diff - 行红色"
assert_contains "${diff_tty}" "${ESC}[32m+Port 22222${ESC}[0m" "diff + 行绿色"
assert_contains "${diff_tty}" $'\n keep line\n' "diff 上下文行保持原样"

UI_TEST_TTY=1; NO_COLOR="1"; TERM="xterm-256color"; ui_init_caps
diff_nc="$(printf '%s\n' "${sample_diff}" | ui_color_diff)"
assert_eq "${diff_nc}" "${sample_diff}" "NO_COLOR 下 ui_color_diff 原样输出"
assert_not_contains "${diff_nc}" "${ESC}[" "NO_COLOR 下 ui_color_diff 不含 ANSI 转义"

UI_TEST_TTY=0; NO_COLOR=""; TERM="xterm-256color"; ui_init_caps
diff_nontty="$(printf '%s\n' "${sample_diff}" | ui_color_diff)"
assert_eq "${diff_nontty}" "${sample_diff}" "非 TTY 下 ui_color_diff 原样输出"

# 6c. 自适应分页原语（mock less / -FRX / SIGPIPE 141 / 无 less / 非 TTY 降级）
LESS_LOG="${TEST_TMP}/less.log"
LESS_IN="${TEST_TMP}/less.in"
make_mock_bin less "
printf 'args=%s|LESS=%s\n' \"\$*\" \"\${LESS-UNSET}\" > '${LESS_LOG}'
cat > '${LESS_IN}'
exit \"\${MOCK_LESS_RC:-0}\"
"
rm -f -- "${LESS_LOG}" "${LESS_IN}"
UI_TEST_PAGER=1 TERM="xterm-256color" ui_page_text "paged line 1"
assert_eq "$(cat "${LESS_LOG}")" "args=-FRX|LESS=" "ui_page_text 调用 less -FRX 且 LESS 为空"
assert_eq "$(cat "${LESS_IN}")" "paged line 1" "ui_page_text 将内容传给 less"

rm -f -- "${LESS_LOG}" "${LESS_IN}"
printf 'stream line\n' | UI_TEST_PAGER=1 TERM="xterm-256color" ui_pager
assert_eq "$(cat "${LESS_LOG}")" "args=-FRX|LESS=" "ui_pager 调用 less -FRX 且 LESS 为空"
assert_eq "$(cat "${LESS_IN}")" "stream line" "ui_pager 将 stdin 传给 less"

# 模拟用户提前退出 less (SIGPIPE=141) 在 pipefail 下不报错
assert_rc 0 env MOCK_LESS_RC=141 bash -c '
  set -euo pipefail
  source "$1"
  UI_TEST_PAGER=1 TERM=xterm-256color ui_page_text "early quit test"
' _ "${TEST_TMP}/00-tui.sh.lib.sh"
assert_rc 0 env MOCK_LESS_RC=141 bash -c '
  set -euo pipefail
  source "$1"
  printf "early quit\n" | UI_TEST_PAGER=1 TERM=xterm-256color ui_pager
' _ "${TEST_TMP}/00-tui.sh.lib.sh"

# 默认（未设置 UI_PAGER=1 / UI_TEST_PAGER=1）直接输出且不调用 less
rm -f -- "${LESS_LOG}"
direct_out="$(UI_PAGER=0 UI_TEST_PAGER=0 TERM="xterm-256color" ui_page_text "direct text")"
assert_eq "${direct_out}" "direct text" "默认未开启 UI_PAGER 时 ui_page_text 直接输出"
assert_true "默认未开启 UI_PAGER 时不应调用 less" test ! -e "${LESS_LOG}"

# 无 less 时即使 UI_TEST_PAGER=1 也优雅降级直接输出
NARROW_PAGER_BIN="${TEST_TMP}/narrow_pager_bin"
make_narrow_bin "${NARROW_PAGER_BIN}" bash cat printf
SAVED_PATH_PAGER="${PATH}"
PATH="${NARROW_PAGER_BIN}"
nopager_out="$(UI_TEST_PAGER=1 TERM="xterm-256color" ui_page_text "fallback text")"
nopager_stream="$(printf 'fallback stream\n' | UI_TEST_PAGER=1 TERM="xterm-256color" ui_pager)"
PATH="${SAVED_PATH_PAGER}"
assert_eq "${nopager_out}" "fallback text" "无 less 时 ui_page_text 降级直接输出"
assert_eq "${nopager_stream}" "fallback stream" "无 less 时 ui_pager 降级直接输出"

# 6d. 标准初始化步骤回执与新增排版原语（彩色 + NO_COLOR 降级）
UI_TEST_TTY=0; NO_COLOR=""; TERM="xterm-256color"; ui_init_caps
assert_eq "$(ui_step_done 2 9 "系统更新")" "  [OK] 第 2/9 步完成：系统更新" "ui_step_done 纯 ASCII 格式"

UI_TEST_TTY=1; NO_COLOR=""; TERM="xterm-256color"; ui_init_caps
sub_tty="$(ui_substep "测试子阶段")"
ok_tty="$(ui_ok "已满足项")"
info_tty="$(ui_info "说明项")"
cmd_tty="$(ui_cmd "ssh -p 22222 alice@example.com")"
assert_contains_all "${sub_tty}" "ui_substep 彩色" "${ESC}[90m--${ESC}[0m" "${ESC}[1m测试子阶段${ESC}[0m"
assert_contains_all "${ok_tty}" "ui_ok 彩色" "${ESC}[32m[OK]${ESC}[0m" "已满足项"
assert_contains_all "${info_tty}" "ui_info 彩色" "${ESC}[90m[-] 说明项${ESC}[0m"
assert_contains "${cmd_tty}" "${ESC}[36m${ESC}[1mssh -p 22222 alice@example.com${ESC}[0m" "ui_cmd 彩色高亮且单行完整"

UI_TEST_TTY=1; NO_COLOR="1"; TERM="xterm-256color"; ui_init_caps
sub_nc="$(ui_substep "测试子阶段")"
ok_nc="$(ui_ok "已满足项")"
info_nc="$(ui_info "说明项")"
cmd_nc="$(ui_cmd "ssh -p 22222 alice@example.com")"
assert_eq "${sub_nc}" $'\n  -- 测试子阶段' "ui_substep NO_COLOR 纯 ASCII 格式"
assert_eq "${ok_nc}" "  [OK] 已满足项" "ui_ok NO_COLOR 纯 ASCII 格式"
assert_eq "${info_nc}" "  [-] 说明项" "ui_info NO_COLOR 纯 ASCII 格式"
assert_eq "${cmd_nc}" "ssh -p 22222 alice@example.com" "ui_cmd NO_COLOR 剥离全部转义"
for nc_out in "${sub_nc}" "${ok_nc}" "${info_nc}" "${cmd_nc}"; do
  assert_not_contains "${nc_out}" "${ESC}[" "NO_COLOR 下新增排版原语不含 ANSI 转义"
done

# ============ 7. Swap 模块盒框统一与子 shell 选项/trap 隔离 ============
UI_TEST_TTY=0; NO_COLOR=""; TERM="xterm-256color"; ui_init_caps
trap_before="$(trap -p ERR)"
flags_before="$-"
swap_out="$(COLUMNS=80 run_swap_menu <<< $'0\n')"
assert_eq "$-" "${flags_before}" "run_swap_menu 不泄漏 shell 选项至父 shell"
assert_eq "$(trap -p ERR)" "${trap_before}" "run_swap_menu 不泄漏 ERR trap 至父 shell"
assert_contains_all "${swap_out}" "run_swap_menu 盒框" "+--[ Swap 管理 ]" "|--[ 当前状态 ]" "|--[ 操作 ]" "[1] 查看 Swap 状态" "[0] 返回主菜单"
assert_not_contains "${swap_out}" "==========" "run_swap_menu 不含旧式 === 分隔线"

# 验证开启 set -e 的父 shell 调用 run_swap_menu 后 -e 仍保持开启
swap_iso_rc=0
bash -c '
  set -euo pipefail
  source "$1"
  run_swap_menu <<< $'\''0\n'\'' >/dev/null
  case "$-" in *e*) exit 0 ;; *) exit 9 ;; esac
' _ "${TEST_TMP}/00-tui.sh.lib.sh" || swap_iso_rc=$?
assert_eq "${swap_iso_rc}" "0" "开启 -e 的父 shell 调用 run_swap_menu 后仍保持 -e"

# ============ 8. 主菜单动态待办联动与 80 列高度预算 ============
# 8a. 全部达标态
UI_TEST_TTY=0; NO_COLOR=""; TERM="xterm-256color"; ui_init_caps
out_ready="$(COLUMNS=80 draw_main_menu)"
lines_ready="$(printf '%s\n' "${out_ready}" | wc -l | tr -d '[:space:]')"
assert_true "达标态 80 列主菜单行数 <= 23 (${lines_ready})" test "${lines_ready}" -le 23
assert_contains "${out_ready}" "[0] 标准初始化（安全基线已就绪）" "全部达标时主菜单显示已就绪"
for stale_hint in "[自动更新未启]" "[待配置]" "[待加固]" "[UFW未启]" "[待加固/UFW未启]" "[未就绪]"; do
  assert_not_contains "${out_ready}" "${stale_hint}" "达标态不应显示提示 ${stale_hint}"
done

# 8b. 5 项全部未达标态（彩色与无色）
SAVED_ADMIN="${ADMIN_USER}"
ADMIN_USER=""
mv "${UA_FILE}" "${UA_FILE}.bak"
make_mock_bin sshd '[[ "${1:-}" == "-T" ]] && printf "port 22\npermitrootlogin yes\npasswordauthentication yes\n"'
make_mock_bin ufw '[[ "${1:-}" == "status" ]] && printf "Status: inactive\n"'
make_mock_bin fail2ban-client 'exit 1'

UI_TEST_TTY=1; NO_COLOR=""; TERM="xterm-256color"; ui_init_caps
out_todo_tty="$(COLUMNS=80 draw_main_menu)"
assert_contains "${out_todo_tty}" "[0]${ESC}[0m ${ESC}[1m标准初始化（5 项安全基线待完成）" "5 项未达标时主菜单彩色显示 5 项待完成"
assert_contains "${out_todo_tty}" "${ESC}[90m[自动更新未启]${ESC}[0m" "未达标态 [2] 含淡色提示"
assert_contains "${out_todo_tty}" "${ESC}[90m[待配置]${ESC}[0m" "未达标态 [4] 含淡色提示"
assert_contains "${out_todo_tty}" "${ESC}[90m[待加固/UFW未启]${ESC}[0m" "未达标态 [5] 含淡色提示"
assert_contains "${out_todo_tty}" "${ESC}[90m[未就绪]${ESC}[0m" "未达标态 [6] 含淡色提示"

UI_TEST_TTY=0; NO_COLOR=""; TERM="xterm-256color"; ui_init_caps
out_todo_plain="$(COLUMNS=80 draw_main_menu)"
lines_todo="$(printf '%s\n' "${out_todo_plain}" | wc -l | tr -d '[:space:]')"
assert_true "未达标态 80 列主菜单行数 <= 23 (${lines_todo})" test "${lines_todo}" -le 23
assert_contains_all "${out_todo_plain}" "未达标态主菜单" "标准初始化（5 项安全基线待完成）" "[自动更新未启]" "[待配置]" "[待加固/UFW未启]" "[未就绪]"

# 恢复达标 mock
ADMIN_USER="${SAVED_ADMIN}"
mv "${UA_FILE}.bak" "${UA_FILE}"
make_mock_bin sshd '[[ "${1:-}" == "-T" ]] && printf "port 22222\npermitrootlogin no\npasswordauthentication no\nkbdinteractiveauthentication no\npubkeyauthentication yes\nallowusers alice\nmaxauthtries 3\n"'
make_mock_bin ufw '[[ "${1:-}" == "status" ]] && printf "Status: active\nDefault: deny (incoming), allow (outgoing), disabled (routed)\n[ 1] 22222/tcp                  ALLOW IN    Anywhere\n"'
make_mock_bin fail2ban-client 'printf "Status for the jail: sshd\nCurrently banned: 0\n"'

# ============ 9. 全量残余 Unicode 扫描（主菜单 / 子菜单 / Swap / 终检） ============
# shellcheck disable=SC2034
UI_TEST_TTY=0
# shellcheck disable=SC2034
NO_COLOR=""
TERM="xterm-256color"
ui_init_caps
make_mock_bin needrestart 'exit 0'
make_mock_bin df 'printf "Filesystem Size Used Avail Use%% Mounted on\n/dev/sda1 40G 8G 32G 20%% /\n"'
scan_outputs=(
  "main_menu:$(COLUMNS=80 draw_main_menu)"
  "swap_menu:${swap_out}"
  "run_verify:$(COLUMNS=80 run_verify 2>&1 || true)"
)
for m in base_menu user_menu user_do_password_menu user_do_sudo_menu fw_menu f2b_menu bbr_menu verify_menu timezone_menu; do
  scan_outputs+=("${m}:$(COLUMNS=80 act "${m}" <<< $'0\n')")
done
for entry in "${scan_outputs[@]}"; do
  tag="${entry%%:*}"
  body="${entry#*:}"
  for bad_u8 in "✓" "✗" "⚠" "─"; do
    assert_not_contains "${body}" "${bad_u8}" "${tag} 输出不应含残余 Unicode 符号 ${bad_u8}"
  done
done
assert_contains "$(COLUMNS=80 run_verify 2>&1 || true)" "[OK]" "run_verify 使用纯 ASCII [OK] 标记"

finish_test_file "test_ui_render"
