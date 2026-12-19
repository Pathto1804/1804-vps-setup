#!/usr/bin/env bash
# 1804 VPS Setup · 00 单入口 TUI
# 自包含 + 原生状态 + 交互闸门。用法：sudo -i 后 bash <(curl -fsSL .../00-tui.sh)
# 启动即进入主菜单：只做环境前置检查与状态探测，不安装软件、不初始化系统、不写文件。
# 状态一律读系统原生来源（sshd -T / ss -tlnp / ufw / authorized_keys / fail2ban-client /
# /proc/swaps / sysctl / 20auto-upgrades），不保存项目私有运行态。
# 项目：https://raw.githubusercontent.com/Pathto1804/1804-vps-setup/main/00-tui.sh

set -euo pipefail
# 命令替换默认不继承 errexit：不开这个，$(ask_input ...) 里的 die 只终止子 shell，
# 空值会被照常写进系统配置。开启后交互读取遇 EOF/Ctrl-D 即中止脚本。（bash >= 4.4）
shopt -s inherit_errexit

case "${BASH_SOURCE[0]:-}" in
  ""|/dev/fd/*|/proc/self/fd/*|/proc/[0-9]*/fd/*)
    SCRIPT_NAME="00-tui.sh"
    SCRIPT_RUN_MODE="raw"
    SCRIPT_RUN_PATH=""
    ;;
  *)
    SCRIPT_NAME="$(basename "${BASH_SOURCE[0]}")"
    if [[ -f "${BASH_SOURCE[0]}" && -r "${BASH_SOURCE[0]}" ]]; then
      SCRIPT_RUN_MODE="local"
      _src_dir="$(cd "$(dirname -- "${BASH_SOURCE[0]}")" 2>/dev/null && pwd -P)" || _src_dir=""
      if [[ -n "${_src_dir}" ]]; then
        SCRIPT_RUN_PATH="${_src_dir}/${SCRIPT_NAME}"
      else
        SCRIPT_RUN_PATH="${BASH_SOURCE[0]}"
      fi
      unset _src_dir
    else
      SCRIPT_RUN_MODE="raw"
      SCRIPT_RUN_PATH=""
    fi
    ;;
esac
BK_ROOT="/root/vps-init-backups"
# 备份按目标文件维度保留份数（超出删最旧；bk_prune 只匹配 YYYYmmdd-HHMMSS 目录）
BK_KEEP_PER_FILE="${BK_KEEP_PER_FILE:-10}"
# 运行时并发互斥锁路径（仅存易失运行时目录，不引入项目私有配置）
LOCK_FILE="${LOCK_FILE:-/run/1804-vps-tui.lock}"
LOCK_FD=""
LOCK_MODE=""
LOCK_DIR_HELD=""
REPORT="/root/vps-init-report.md"
UA_FILE="/etc/apt/apt.conf.d/20auto-upgrades"
SSHD_CFG="/etc/ssh/sshd_config"
SSHD_D="/etc/ssh/sshd_config.d"
HARD="${SSHD_D}/01-hardening.conf"
JAIL="/etc/fail2ban/jail.local"
BBR_CONF="/etc/sysctl.d/99-bbr.conf"
GAI_CONF="/etc/gai.conf"
APT_CACHE_DIR="/var/cache/apt/archives"

BASE="sudo ca-certificates curl gnupg ufw fail2ban unattended-upgrades needrestart iproute2 procps iputils-ping cron tzdata nano"
TOOLS_EXTRA_DEFAULT="git wget vim tmux htop ncdu rsync lsof unzip zip xz-utils less jq"
SCRIPT_RAW_URL="https://raw.githubusercontent.com/Pathto1804/1804-vps-setup/main/00-tui.sh"
LINUXMIRRORS_URL="https://linuxmirrors.cn/main.sh"
LINUXMIRRORS_DOCKER_URL="https://linuxmirrors.cn/docker.sh"
GITHUB_KEYS_BASE_URL="${GITHUB_KEYS_BASE_URL:-https://github.com}"

# 本次进程内的管理员用户（不落盘；来源见 resolve_admin_user）
ADMIN_USER=""
# 纯本地探测到的 SSH 连接展示地址与提示（不调用外网 API）
CONNECT_HOST_DISPLAY="<host>"
CONNECT_HOST_NOTE=""
# authorized_keys 原子替换的临时文件；异常退出时清掉半成品
AK_TMP=""
declare -a AK_LINES=()

_on_exit_cleanup() {
  local rc=$?
  if [[ -n "${AK_TMP:-}" ]]; then rm -f -- "${AK_TMP}"; fi
  if declare -F release_runtime_lock >/dev/null 2>&1; then
    release_runtime_lock
  fi
  return "${rc}"
}
trap '_on_exit_cleanup' EXIT
