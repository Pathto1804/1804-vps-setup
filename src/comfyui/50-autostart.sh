# ============ 开机自启 ============
systemd_quote_arg() {
  local s="$1"
  [[ "${s}" =~ ^[A-Za-z0-9_./:=+@-]+$ ]] && { printf '%s' "${s}"; return 0; }
  s="${s//\\/\\\\}"; s="${s//\"/\\\"}"
  printf '"%s"' "${s}"
}

shell_quote_arg() {
  local s="$1"
  [[ "${s}" =~ ^[A-Za-z0-9_./:=+@-]+$ ]] && printf '%s' "${s}" || printf '%q' "${s}"
}

_format_args() {
  local fn="$1" out="" arg first=1; shift
  for arg in "$@"; do
    (( first )) && { out="$("${fn}" "${arg}")"; first=0; } || out+=" $("${fn}" "${arg}")"
  done
  printf '%s' "${out}"
}
format_systemd_cmd() { _format_args systemd_quote_arg "$@"; }
format_shell_args()  { _format_args shell_quote_arg "$@"; }

extract_existing_extra_args() {
  local idx=1 n tok
  COMFY_EXTRA_ARGS=()
  _load_config_words || return 0
  n="${#CMD_WORDS[@]}"
  while (( idx < n )); do
    tok="${CMD_WORDS[$idx]}"
    case "${tok}" in
      main.py|*/main.py|--enable-manager|--cpu|--listen=*|--port=*) ;;
      --listen|--port) (( idx + 1 < n )) && [[ "${CMD_WORDS[$((idx+1))]}" != -* ]] && idx=$((idx+1)) ;;
      *) COMFY_EXTRA_ARGS+=("${tok}") ;;
    esac
    idx=$((idx+1))
  done
}

build_comfy_args() {
  extract_existing_extra_args
  COMFY_ARGS=(main.py)
  manager_installed && COMFY_ARGS+=(--enable-manager) || warn "未检测到 comfyui_manager，自启参数暂不带 --enable-manager"
  if [[ "${ACCESS_MODE}" == "listen" ]]; then COMFY_ARGS+=(--listen 0.0.0.0 --port "${PORT}")
  elif (( PORT != 8188 )); then COMFY_ARGS+=(--port "${PORT}"); fi
  (( CPU_MODE )) && COMFY_ARGS+=(--cpu)
  (( ${#COMFY_EXTRA_ARGS[@]} > 0 )) && COMFY_ARGS+=("${COMFY_EXTRA_ARGS[@]}")
  return 0
}

sync_runtime_mode() {
  if ! gpu_hardware_present; then CPU_MODE=1
  elif (( CPU_MODE_DECIDED == 0 )) && config_has_cpu; then CPU_MODE=1; fi
}

ensure_comfy_args() {
  [[ -n "${ACCESS_MODE}" ]] || ACCESS_MODE="$(current_access_mode)"
  sync_runtime_mode
  build_comfy_args
}

write_systemd_unit() {
  local tmp_unit="${TMPD}/comfyui.service.new" exec_cmd workdir_q env_path_q
  AUTOSTART_CHANGED=0
  systemd_present || { die_action "当前 PID 1 不是 systemd，不能写 systemd 服务"; return 1; }
  env_ok && comfy_present || { die_action "Python 环境或 ComfyUI（main.py）未就绪，不能写自启配置"; return 1; }
  ensure_comfy_args
  exec_cmd="$(format_systemd_cmd "${ENV_PY}" "${COMFY_ARGS[@]}")"
  workdir_q="$(systemd_quote_arg "${COMFY_DIR}")"
  env_path_q="$(systemd_quote_arg "PATH=${ENV_BIN}:/usr/local/cuda/bin:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin")"
  cat > "${tmp_unit}" <<EOF
[Unit]
Description=ComfyUI Service
After=network-online.target
Wants=network-online.target

[Service]
Type=simple
User=root
WorkingDirectory=${workdir_q}
ExecStart=${exec_cmd}
Restart=always
RestartSec=10
Environment=${env_path_q}
Environment=PYTHONUNBUFFERED=1

[Install]
WantedBy=multi-user.target
EOF
  if [[ -f "${UNIT_FILE}" ]] && cmp -s "${tmp_unit}" "${UNIT_FILE}"; then
    rm -f -- "${tmp_unit}"
    service_enabled || systemctl enable "${SERVICE_NAME}" || { die_action "systemctl enable ${SERVICE_NAME} 失败"; return 1; }
    service_active  && { log "systemd 服务配置未变化且已在运行（已满足）"; return 0; }
    systemctl start "${SERVICE_NAME}" || { die_action "systemctl start ${SERVICE_NAME} 失败"; return 1; }
    return 0
  fi
  backup_file "${UNIT_FILE}" >/dev/null || { rm -f -- "${tmp_unit}"; die_action "备份 ${UNIT_FILE} 失败"; return 1; }
  mv -f -- "${tmp_unit}" "${UNIT_FILE}" || { die_action "写入 ${UNIT_FILE} 失败"; return 1; }
  AUTOSTART_CHANGED=1
  systemctl daemon-reload               || { die_action "systemctl daemon-reload 失败"; return 1; }
  systemctl enable "${SERVICE_NAME}"    || { die_action "systemctl enable ${SERVICE_NAME} 失败"; return 1; }
  systemctl restart "${SERVICE_NAME}"   || { die_action "systemctl restart ${SERVICE_NAME} 失败"; return 1; }
}

write_startd_script() {
  local tmp_script="${TMPD}/comfyui.sh.new" args_str
  AUTOSTART_CHANGED=0
  startd_exists || { die_action "未检测到 ${STARTD_DIR}，不能写容器自启脚本"; return 1; }
  env_ok && comfy_present || { die_action "Python 环境或 ComfyUI（main.py）未就绪，不能写自启配置"; return 1; }
  ensure_comfy_args
  args_str="$(format_shell_args "${COMFY_ARGS[@]}")"
  cat > "${tmp_script}" <<EOF
#!/bin/bash
export PATH="${ENV_BIN}:/usr/local/cuda/bin:\$PATH"
cd "${COMFY_DIR}" || exit 1
exec "${ENV_PY}" ${args_str}
EOF
  if [[ -f "${STARTD_FILE}" && -x "${STARTD_FILE}" ]] && cmp -s "${tmp_script}" "${STARTD_FILE}"; then
    rm -f -- "${tmp_script}"; log "${STARTD_FILE} 配置未变化（已满足）"; return 0
  fi
  backup_file "${STARTD_FILE}" >/dev/null || { rm -f -- "${tmp_script}"; die_action "备份 ${STARTD_FILE} 失败"; return 1; }
  mv -f -- "${tmp_script}" "${STARTD_FILE}" || { die_action "写入 ${STARTD_FILE} 失败"; return 1; }
  chmod +x "${STARTD_FILE}" || { die_action "chmod +x ${STARTD_FILE} 失败"; return 1; }
  AUTOSTART_CHANGED=1
  log "已写入 ${STARTD_FILE}；容器平台重启实例后生效"
}

comfy_running_pids() {
  local p cwd comfy_real exe_base arg matched
  local -a argv=()
  comfy_real="$(readlink -f "${COMFY_DIR}" 2>/dev/null || printf '%s' "${COMFY_DIR}")"
  for p in /proc/[0-9]*; do
    [[ "${p##*/}" != "$$" && -r "${p}/cmdline" ]] || continue
    argv=()
    mapfile -d '' -t argv 2>/dev/null < "${p}/cmdline" || continue
    (( ${#argv[@]} >= 2 )) || continue
    exe_base="${argv[0]##*/}"
    [[ "${exe_base}" == "python" || "${exe_base}" == "python3" || "${exe_base}" =~ ^python3\.[0-9]+$ ]] || continue
    cwd="$(readlink -f "${p}/cwd" 2>/dev/null || true)"
    matched=0
    for arg in "${argv[@]:1}"; do
      if [[ "${arg}" == "${COMFY_DIR}/main.py" || "${arg}" == "${comfy_real}/main.py" ]] \
         || { [[ "${arg}" == "main.py" || "${arg}" == "./main.py" ]] && [[ "${cwd}" == "${COMFY_DIR}" || "${cwd}" == "${comfy_real}" ]]; }; then
        matched=1; break
      fi
    done
    (( matched )) && printf '%s\n' "${p##*/}"
  done
}

startd_stop() {
  local -a pids=()
  local i alive p
  mapfile -t pids < <(comfy_running_pids)
  (( ${#pids[@]} > 0 )) || return 0
  kill "${pids[@]}" 2>/dev/null || true
  for (( i = 0; i < 10; i++ )); do
    alive=0
    for p in "${pids[@]}"; do kill -0 "${p}" 2>/dev/null && { alive=1; break; }; done
    (( alive == 0 )) && return 0
    sleep 1
  done
  kill -9 "${pids[@]}" 2>/dev/null || true
}

startd_launch_bg() {
  local logf="${STARTD_LOG_FILE}" bg_pid
  local -a pids=()
  startd_configured || { die_action "${STARTD_FILE} 尚未配置或缺少可执行权限"; return 1; }
  mapfile -t pids < <(comfy_running_pids)
  (( ${#pids[@]} > 0 )) && { log "ComfyUI 已在运行（PID ${pids[*]}），跳过重复拉起"; return 0; }
  ! port_listening || { die_action "端口 ${PORT} 已被其他进程占用，无法拉起 ComfyUI（请检查 ss -tlnp | grep :${PORT}）"; return 1; }
  mkdir -p "${STARTD_LOG_DIR}" 2>/dev/null || logf="/tmp/comfyui-startd.log"
  nohup "${STARTD_FILE}" </dev/null >>"${logf}" 2>&1 &
  bg_pid=$!
  sleep 1
  kill -0 "${bg_pid}" 2>/dev/null || { die_action "后台启动 ComfyUI 失败；查看日志：${logf}"; return 1; }
  log "已在后台启动 ComfyUI（PID ${bg_pid}，日志：${logf}）"
}

autostart_write() {
  [[ -n "${ACCESS_MODE}" ]] || ACCESS_MODE="$(current_access_mode)"
  if (( CPU_MODE == 0 )) && gpu_hardware_present && ! gpu_driver_ready; then
    if ask_yesno "GPU 驱动未就绪，按 CPU 模式写入启动参数？" n; then
      CPU_MODE=1; CPU_MODE_DECIDED=1
    else
      warn "将写入 GPU 启动参数；服务可能无法启动"
    fi
  fi
  if systemd_present; then write_systemd_unit
  elif startd_exists; then write_startd_script
  else warn "未检测到 systemd 或 /start.d；跳过开机自启配置"; fi
}

autostart_remove() {
  ask_yesno "删除 ComfyUI 开机自启配置？" n || { log "已取消"; return 0; }
  if unit_exists; then
    backup_file "${UNIT_FILE}" >/dev/null || { die_action "备份 ${UNIT_FILE} 失败"; return 1; }
    systemctl disable --now "${SERVICE_NAME}" >/dev/null 2>&1 || true
    rm -f "${UNIT_FILE}" || { die_action "删除 ${UNIT_FILE} 失败"; return 1; }
    systemctl daemon-reload >/dev/null 2>&1 || true
    log "已删除 systemd 服务"
  fi
  if startd_exists && [[ -f "${STARTD_FILE}" ]]; then
    backup_file "${STARTD_FILE}" >/dev/null || { die_action "备份 ${STARTD_FILE} 失败"; return 1; }
    rm -f "${STARTD_FILE}" || { die_action "删除 ${STARTD_FILE} 失败"; return 1; }
    log "已删除 /start.d 自启脚本"
  fi
}

wait_http_report() {
  local ok_msg="${1:-服务已在 127.0.0.1:${PORT} 响应}" warn_msg="${2:-服务 60 秒内未响应；查看 ${STARTD_LOG_FILE}}"
  wait_http_up && log "${ok_msg}" || warn "${warn_msg}"
}

service_restart() {
  if unit_exists && systemd_present; then
    systemctl restart "${SERVICE_NAME}" || { die_action "重启 ${SERVICE_NAME} 失败；查看 journalctl -u ${SERVICE_NAME}"; return 1; }
    log "服务已重启"; return 0
  fi
  if startd_configured; then
    startd_stop; startd_launch_bg || return 1
    wait_http_report
    return 0
  fi
  warn "服务尚未配置"
}

service_action() {
  local action
  action="$(ask_input_def "动作" v_action "status")" || return 1
  if unit_exists && systemd_present; then
    if [[ "${action}" == "status" ]]; then
      systemctl status "${SERVICE_NAME}" --no-pager || true
    else
      systemctl "${action}" "${SERVICE_NAME}" || { die_action "systemctl ${action} ${SERVICE_NAME} 失败"; return 1; }
    fi
    return 0
  fi
  startd_configured || { warn "服务尚未配置"; return 0; }
  case "${action}" in
    start)   startd_launch_bg || return 1; wait_http_report ;;
    stop)    startd_stop; log "已停止 ComfyUI 后台进程" ;;
    restart) service_restart || return 1 ;;
    status)
      local -a pids=()
      mapfile -t pids < <(comfy_running_pids)
      (( ${#pids[@]} > 0 )) && log "运行中 PID：${pids[*]}" || warn "当前未检测到运行中的 ComfyUI 进程"
      [[ -f "${STARTD_LOG_FILE}" ]] && tail -n 20 "${STARTD_LOG_FILE}" 2>&1 || true
      ;;
  esac
}

comfy_http_ok() {
  local body
  body="$(curl -fsS --max-time 4 "http://127.0.0.1:${PORT}/system_stats" 2>/dev/null || true)"
  [[ "${body}" == *'"system"'* && "${body}" == *'"devices"'* ]]
}

wait_http_up() {
  local i
  for (( i = 0; i < 60; i++ )); do
    port_listening && comfy_http_ok && return 0
    sleep 1
  done
  return 1
}

show_access_info() {
  local mode ip
  mode="$(current_access_mode)"; ip="$(public_ip || true)"
  printf '\n'
  ui_sep
  printf '%s访问指引%s\n  访问方式：%s\n' "${C_B}" "${C_0}" "${mode}"
  if [[ "${mode}" == "listen" ]]; then
    printf '  公网地址：%shttp://%s:%s%s\n  备用隧道：ssh -N -L %s:127.0.0.1:%s root@%s\n' \
      "${C_G}" "${ip:-<公网IP>}" "${PORT}" "${C_0}" "${PORT}" "${PORT}" "${ip:-<公网IP>}"
  else
    printf '  本地隧道：%sssh -N -L %s:127.0.0.1:%s root@%s%s\n  本地打开：http://127.0.0.1:%s\n' \
      "${C_G}" "${PORT}" "${PORT}" "${ip:-<公网IP>}" "${C_0}" "${PORT}"
  fi
  cat <<EOF

  ${C_D}注意事项：${C_0}
    - 上方 IP 为本机出口 IP；若使用独立 EIP，请以云控制台为准。
    - 云安全组需放行 ${PORT}/tcp，来源建议限制为你自己的 IP/32。
    - Manager 插件安装受限于安全策略，listen 模式下可到菜单 7 切换隧道模式或调整 Manager 安全等级。
EOF
  ui_sep
}

