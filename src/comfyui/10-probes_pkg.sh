# ============ 环境前置检查 ============
require_x86_64() { [[ "$(uname -m)" == "x86_64" ]] || die "仅支持 x86_64，当前：$(uname -m)"; }
distro_pretty()  { awk -F= '/^PRETTY_NAME=/{gsub(/"/,"",$2); print $2; exit}' /etc/os-release 2>/dev/null || true; }
is_ubuntu()      { [[ "$(distro_id)" == "ubuntu" ]]; }

# 校验器
v_nonempty()  { [[ -n "$1" ]] || { printf '不能为空\n' >&2; return 1; }; }
v_pyver()     { [[ "$1" =~ ^3\.(12|13)$ ]] || { printf '仅支持 3.12 / 3.13\n' >&2; return 1; }; }
v_action()    { [[ "$1" =~ ^(start|stop|restart|status)$ ]] || { printf '仅支持 start/stop/restart/status\n' >&2; return 1; }; }
v_dir()       { [[ -d "$1" ]] || { printf '目录不存在：%s\n' "$1" >&2; return 1; }; }
v_pybin()     { [[ -x "$1" ]] && "$1" --version >/dev/null 2>&1 || { printf '可执行 Python 无效：%s\n' "$1" >&2; return 1; }; }
v_comfy_dir() { [[ -f "$1/main.py" ]] || { printf '未在该目录找到 main.py：%s\n' "$1" >&2; return 1; }; }

ui_sep()  { printf '%s\n' "${C_D}───────────────────────────────────${C_0}"; }
ui_rule() { printf '%s\n' "${C_D}━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━${C_0}"; }

# ============ 包管理 ============
run_with_timeout() {
  local secs="$1"; shift
  command -v timeout >/dev/null 2>&1 && timeout "${secs}" "$@" || "$@"
}

apt_clean_archives() { apt-get clean >/dev/null 2>&1 || true; }

ensure_cmd() {
  local cmd="$1" pkg="${2:-$1}"
  command -v "${cmd}" >/dev/null 2>&1 && return 0
  warn "缺少命令 ${cmd}（安装包：${pkg}）"
  ask_yesno "现在单独安装 ${pkg}？" y || { die_action "缺少 ${cmd}，已取消（也可在菜单 2 安装基础包）"; return 1; }
  apt_update_index || return 1
  apt_run install -y "${pkg}" || { die_action "安装 ${pkg} 失败"; return 1; }
  apt_clean_archives
}

fetch_file() {
  local url="$1" out="$2" part="${2}.part"
  rm -f -- "${part}"
  if ! command -v curl >/dev/null 2>&1 && command -v wget >/dev/null 2>&1; then
    wget --timeout=20 --tries=3 -O "${part}" "${url}" && [[ -s "${part}" ]] && { mv -f -- "${part}" "${out}"; return 0; }
    rm -f -- "${part}"; return 1
  fi
  command -v curl >/dev/null 2>&1 || ensure_cmd curl curl || return 1
  if curl -fSL --connect-timeout 15 --speed-limit 1024 --speed-time 30 -o "${part}" "${url}" && [[ -s "${part}" ]]; then
    mv -f -- "${part}" "${out}"; return 0
  fi
  rm -f -- "${part}"; return 1
}

install_base_packages() {
  local miss
  local -a miss_arr=() pkgs=()
  read -r -a pkgs <<< "${COMFY_BASE}"
  miss="$(missing_pkgs "${pkgs[@]}")"
  [[ -n "${miss}" ]] || { log "ComfyUI 基础包已全部安装（已满足）"; return 0; }
  printf '缺少基础包：%s\n' "${miss}"
  ask_yesno "确认安装以上基础包？" y || { die_action "已取消安装基础包"; return 1; }
  apt_update_index || return 1
  read -r -a miss_arr <<< "${miss}"
  log "安装：${miss}"
  apt_run install -y "${miss_arr[@]}" || { die_action "安装失败：${miss}（检查网络/源后重试）"; return 1; }
  apt_clean_archives
}

base_missing_summary() {
  local miss
  local -a pkgs=() miss_arr=()
  read -r -a pkgs <<< "${COMFY_BASE}"
  miss="$(missing_pkgs "${pkgs[@]}")"
  [[ -n "${miss}" ]] || { printf '已满足'; return 0; }
  read -r -a miss_arr <<< "${miss}"
  printf '缺 %s 项' "${#miss_arr[@]}"
}

# ============ 状态探测 ============
gpu_hardware_present() {
  local out
  if command -v lspci >/dev/null 2>&1; then
    out="$(lspci 2>/dev/null || true)"
    [[ "${out}" == *NVIDIA* ]] && return 0
  fi
  [[ -e /dev/nvidiactl || -e /dev/nvidia0 ]]
}
gpu_driver_ready() {
  command -v nvidia-smi >/dev/null 2>&1 && run_with_timeout 5 nvidia-smi -L >/dev/null 2>&1
}
gpu_name_and_driver() {
  local out line
  out="$(run_with_timeout 5 nvidia-smi --query-gpu=name,driver_version --format=csv,noheader 2>/dev/null || true)"
  line="${out%%$'\n'*}"; line="${line//$'\r'/}"
  if [[ "${line}" == *", "* ]]; then printf '%s|%s' "${line%, *}" "${line##*, }"
  elif [[ -n "${line}" ]]; then printf '%s|' "${line}"
  else printf '|'; fi
}
gpu_cuda_version() {
  local out
  out="$(run_with_timeout 5 nvidia-smi 2>/dev/null || true)"
  awk '/CUDA Version/ {for (i=1;i<=NF;i++) if ($i=="CUDA" && $(i+1)=="Version:") {print $(i+2); exit}}' <<< "${out}"
}
cuda_major() { printf '%s' "${1%%.*}"; }

disk_target_dir() { [[ -d "${COMFY_DIR}" ]] && printf '%s' "${COMFY_DIR}" || printf '%s' "${ROOT_HOME}"; }
disk_avail_gb() {
  local out; out="$(df -Pk "$(disk_target_dir)" 2>/dev/null || true)"
  awk 'NR==2 {printf "%d", $4/1024/1024}' <<< "${out}"
}

port_listening() {
  local out hex_port
  local -a tcp_files=()
  if command -v ss >/dev/null 2>&1; then
    out="$(ss -tln 2>/dev/null || true)"
    [[ -n "${out}" ]] && { grep -Eq ":${PORT}([[:space:]]|$)" <<< "${out}"; return $?; }
  fi
  [[ -r /proc/net/tcp ]]  && tcp_files+=(/proc/net/tcp)
  [[ -r /proc/net/tcp6 ]] && tcp_files+=(/proc/net/tcp6)
  (( ${#tcp_files[@]} > 0 )) || return 1
  printf -v hex_port '%04X' "${PORT}"
  awk -v p=":${hex_port}" 'FNR>1 && $4=="0A" && toupper($2) ~ (p "$") {found=1; exit} END{exit !found}' "${tcp_files[@]}" 2>/dev/null
}

fw_installed() { command -v ufw >/dev/null 2>&1; }
fw_raw()       { LC_ALL=C ufw status 2>/dev/null || true; }
fw_added()     { LC_ALL=C ufw show added 2>/dev/null || true; }
fw_active()    { [[ "$(fw_raw)" == Status:\ active* ]]; }
fw_has_port_from_raw() {
  local out="$1"
  if [[ "${out}" == Status:\ active* ]]; then
    awk -v p="${PORT}" '($1==p"/tcp"||$1==p) && ($2=="ALLOW"||$2=="LIMIT") && $3!="OUT" && $3!="FWD" {f=1; exit} END{exit !f}' <<< "${out}"
  else
    grep -qE "^ufw (allow|limit) (${PORT}(/tcp)?|from .* to any port ${PORT}( proto tcp)?)\$" <<< "$(fw_added)"
  fi
}
fw_has_port() { fw_installed && fw_has_port_from_raw "$(fw_raw)"; }

unit_exists()       { [[ -f "${UNIT_FILE}" ]]; }
startd_exists()     { [[ -d "${STARTD_DIR}" ]]; }
startd_configured() { startd_exists && [[ -x "${STARTD_FILE}" ]]; }
_svc_state()        { unit_exists && systemd_present && [[ "$(systemctl "$1" "${SERVICE_NAME}" 2>/dev/null || true)" == "$2" ]]; }
service_active()    { _svc_state is-active active; }
service_enabled()   { _svc_state is-enabled enabled; }

tokenize_cmdline() {
  local s="$1" i=0 len="${#1}" ch tok="" in_sq=0 in_dq=0 has_tok=0
  CMD_WORDS=()
  while (( i < len )); do
    ch="${s:i:1}"
    if (( in_sq )); then
      if [[ "${ch}" == "'" ]]; then in_sq=0; else tok+="${ch}"; fi
    elif (( in_dq )); then
      if [[ "${ch}" == '"' ]]; then
        in_dq=0
      elif [[ "${ch}" == '\' ]] && (( i + 1 < len )); then
        i=$((i+1)); tok+="${s:i:1}"
      else
        tok+="${ch}"
      fi
    else
      case "${ch}" in
        [[:space:]])
          if (( has_tok )); then CMD_WORDS+=("${tok}"); tok=""; has_tok=0; fi
          ;;
        "'") in_sq=1; has_tok=1 ;;
        '"') in_dq=1; has_tok=1 ;;
        '\')
          has_tok=1
          if (( i + 1 < len )); then i=$((i+1)); tok+="${s:i:1}"; fi
          ;;
        *) tok+="${ch}"; has_tok=1 ;;
      esac
    fi
    i=$((i+1))
  done
  if (( has_tok )); then CMD_WORDS+=("${tok}"); fi
}

config_file() {
  if systemd_present && [[ -f "${UNIT_FILE}" ]]; then printf '%s' "${UNIT_FILE}"
  elif [[ -f "${STARTD_FILE}" ]]; then printf '%s' "${STARTD_FILE}"
  elif [[ -f "${UNIT_FILE}" ]]; then printf '%s' "${UNIT_FILE}"
  fi
}

config_exec_line() {
  local f="${1:-$(config_file)}"
  [[ -n "${f}" && -f "${f}" ]] || return 0
  if [[ "${f}" == "${UNIT_FILE}" ]]; then
    awk '/^[[:space:]]*ExecStart=/{sub(/^[[:space:]]*ExecStart=[[:space:]]*/, ""); print; exit}' "${f}" 2>/dev/null || true
  else
    awk '
      /^[[:space:]]*#/ || /^[[:space:]]*$/ { next }
      /^[[:space:]]*exec[[:space:]]+/ { sub(/^[[:space:]]*exec[[:space:]]+/, ""); print; exit }
      /main\.py([[:space:]]|$)/ { sub(/^[[:space:]]+/, ""); print; exit }
    ' "${f}" 2>/dev/null || true
  fi
}

is_loopback_addr() {
  case "$1" in
    127.0.0.1|::1|localhost|127.0.0.1,::1|::1,127.0.0.1) return 0 ;;
    *) return 1 ;;
  esac
}

_load_config_words() {
  local f line
  f="$(config_file)"; [[ -n "${f}" ]] || return 1
  line="$(config_exec_line "${f}")"; [[ -n "${line}" ]] || return 1
  tokenize_cmdline "${line}"
}

current_access_mode() {
  local f idx=1 n tok next_tok
  f="$(config_file)"
  [[ -n "${f}" ]] || { printf 'listen'; return 0; }
  _load_config_words || { printf 'tunnel'; return 0; }
  n="${#CMD_WORDS[@]}"
  while (( idx < n )); do
    tok="${CMD_WORDS[$idx]}"
    case "${tok}" in
      --listen=*) is_loopback_addr "${tok#--listen=}" && printf 'tunnel' || printf 'listen'; return 0 ;;
      --listen)
        if (( idx + 1 < n )) && [[ "${CMD_WORDS[$((idx+1))]}" != -* ]]; then
          next_tok="${CMD_WORDS[$((idx+1))]}"
          is_loopback_addr "${next_tok}" && printf 'tunnel' || printf 'listen'
        else
          printf 'listen'
        fi
        return 0
        ;;
    esac
    idx=$((idx+1))
  done
  printf 'tunnel'
}

config_has_cpu() {
  local idx=1
  _load_config_words || return 1
  while (( idx < ${#CMD_WORDS[@]} )); do
    [[ "${CMD_WORDS[$idx]}" == "--cpu" ]] && return 0
    idx=$((idx+1))
  done
  return 1
}

parse_config_port() {
  local idx=1 n tok val=""
  _load_config_words || return 0
  n="${#CMD_WORDS[@]}"
  while (( idx < n )); do
    tok="${CMD_WORDS[$idx]}"
    case "${tok}" in
      --port=*) val="${tok#--port=}"; break ;;
      --port)
        (( idx + 1 < n )) && [[ "${CMD_WORDS[$((idx+1))]}" != -* ]] && val="${CMD_WORDS[$((idx+1))]}"
        break
        ;;
    esac
    idx=$((idx+1))
  done
  [[ "${val}" =~ ^[0-9]+$ ]] && (( 10#${val} >= 1 && 10#${val} <= 65535 )) && printf '%s' "$((10#${val}))"
  return 0
}

sync_env_bin() {
  ENV_BIN="$(dirname "${ENV_PY}")"
  if [[ "${ENV_PY}" == */envs/*/bin/python ]]; then
    ENV_DIR="${ENV_PY%/bin/python}"
    CONDA_ENV_NAME="$(basename "${ENV_DIR}")"
  fi
}

parse_unit_workdir() {
  local line
  [[ -f "${UNIT_FILE}" ]] || return 0
  line="$(awk '/^[[:space:]]*WorkingDirectory=/{sub(/^[[:space:]]*WorkingDirectory=[[:space:]]*/, ""); print; exit}' "${UNIT_FILE}" 2>/dev/null || true)"
  line="${line#\"}"
  line="${line%\"}"
  printf '%s' "${line}"
}

parse_startd_workdir() {
  local line
  [[ -f "${STARTD_FILE}" ]] || return 0
  line="$(awk '
    /^[[:space:]]*cd[[:space:]]+/ {
      sub(/^[[:space:]]*cd[[:space:]]+/, "")
      sub(/[[:space:]]*(\|\||&&|;).*$/, "")
      sub(/[[:space:]]+$/, "")
      if ( (substr($0,1,1)=="\"" && substr($0,length($0),1)=="\"") ||
           (substr($0,1,1)=="\x27" && substr($0,length($0),1)=="\x27") ) {
        $0 = substr($0, 2, length($0)-2)
      }
      print
      exit
    }
  ' "${STARTD_FILE}" 2>/dev/null || true)"
  printf '%s' "${line}"
}

parse_config_python() {
  _load_config_words || return 0
  (( ${#CMD_WORDS[@]} > 0 )) && [[ -x "${CMD_WORDS[0]}" ]] && printf '%s' "${CMD_WORDS[0]}"
  return 0
}

discover_conda_bin() {
  local cand
  for cand in "${CONDA_BIN}" "${ROOT_HOME}/miniforge3/bin/conda" "${ROOT_HOME}/miniconda3/bin/conda" "${ROOT_HOME}/anaconda3/bin/conda" "/opt/conda/bin/conda" "$(command -v conda 2>/dev/null || true)"; do
    [[ -n "${cand}" && -x "${cand}" ]] && { printf '%s' "${cand}"; return 0; }
  done
  return 1
}

discover_native_context() {
  local d="" py="" cbin envline cfg_port
  cfg_port="$(parse_config_port || true)"
  PORT="${cfg_port:-8188}"
  (( CUSTOM_TARGET_SET )) && return 0

  local -a wd_probes=(parse_startd_workdir parse_unit_workdir)
  systemd_present && wd_probes=(parse_unit_workdir parse_startd_workdir)
  for fn in "${wd_probes[@]}"; do
    d="$("${fn}")"; [[ -n "${d}" && -d "${d}" ]] && break || d=""
  done
  if [[ -n "${d}" ]]; then
    COMFY_DIR="${d}"
  elif [[ -f "${ROOT_HOME}/ComfyUI/main.py" || -d "${ROOT_HOME}/ComfyUI/.git" ]]; then
    COMFY_DIR="${ROOT_HOME}/ComfyUI"
  else
    for d in "${ROOT_HOME}/autodl-tmp/ComfyUI" "/workspace/ComfyUI" "/data/ComfyUI" "/opt/ComfyUI"; do
      [[ -f "${d}/main.py" ]] && { COMFY_DIR="${d}"; break; }
    done
  fi

  cbin="$(discover_conda_bin || true)"
  if [[ -n "${cbin}" ]]; then
    CONDA_BIN="${cbin}"; MINIFORGE_DIR="$(dirname "$(dirname "${CONDA_BIN}")")"; MAMBA_BIN="${MINIFORGE_DIR}/bin/mamba"
  fi

  py="$(parse_config_python || true)"
  if [[ -z "${py}" ]]; then
    for d in "${MINIFORGE_DIR}/envs/comfyui/bin/python" "${ROOT_HOME}/miniforge3/envs/comfyui/bin/python" \
             "${COMFY_DIR}/venv/bin/python" "${COMFY_DIR}/.venv/bin/python" "${MINIFORGE_DIR}/envs/comfy/bin/python"; do
      [[ -x "${d}" ]] && { py="${d}"; break; }
    done
  fi
  if [[ -z "${py}" && -f "${ROOT_HOME}/.conda/environments.txt" ]]; then
    while IFS= read -r envline; do
      [[ "${envline}" == */comfyui || "${envline}" == */comfy ]] && [[ -x "${envline}/bin/python" ]] && { py="${envline}/bin/python"; break; }
    done < "${ROOT_HOME}/.conda/environments.txt"
  fi
  [[ -n "${py}" && -x "${py}" ]] && { ENV_PY="${py}"; sync_env_bin; }
  return 0
}

env_py() { HOME="${ROOT_HOME}" "${ENV_PY}" "$@"; }
conda_ok() { [[ -x "${CONDA_BIN}" ]] && "${CONDA_BIN}" --version >/dev/null 2>&1; }
env_ok()   { [[ -x "${ENV_PY}" ]] && env_py --version >/dev/null 2>&1; }
env_python_version() { local out; [[ -x "${ENV_PY}" ]] && out="$(env_py --version 2>&1)" && printf '%s' "${out}" || printf '未创建/未选择'; }
comfy_present() { [[ -f "${COMFY_DIR}/main.py" ]]; }
comfy_git_ok()  { [[ -d "${COMFY_DIR}/.git" ]]; }
comfy_commit()  { comfy_git_ok && git -C "${COMFY_DIR}" rev-parse --short HEAD 2>/dev/null || true; }
comfy_summary() {
  local c
  if comfy_git_ok; then c="$(comfy_commit)"; printf '%s (%s)' "${c:-git}" "${COMFY_DIR}"
  elif comfy_present; then printf '非Git (%s)' "${COMFY_DIR}"
  else printf '未安装'; fi
}
pip_versions() {
  local i
  if [[ ! -x "${ENV_PY}" ]]; then
    for (( i=1; i<$#; i++ )); do printf '|'; done
    return 0
  fi
  HOME="${ROOT_HOME}" run_with_timeout 20 "${ENV_PY}" -c '
import importlib.metadata as m, sys
out = []
for p in sys.argv[1:]:
    try: out.append(m.version(p))
    except Exception: out.append("")
print("|".join(out))
' "$@" 2>/dev/null || { for (( i=1; i<$#; i++ )); do printf '|'; done; }
}
pip_version()       { pip_versions "$1"; }
manager_installed() { [[ -n "$(pip_version comfyui_manager)" ]]; }

public_ip() {
  local url out
  for url in https://api.ipify.org https://ifconfig.me https://ipinfo.io/ip; do
    out="$(curl -4 -fsS --max-time 5 "${url}" 2>/dev/null || true)"
    out="${out//[$'\r\n']/}"
    [[ "${out}" =~ ^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$ ]] && { printf '%s' "${out}"; return 0; }
  done
  return 1
}

mirror_check() {
  curl -fsI --max-time 12 -o /dev/null "$2" 2>/dev/null && { log "镜像可达：$1"; return 0; }
  warn "镜像不可达：$1（$2）"; return 1
}

