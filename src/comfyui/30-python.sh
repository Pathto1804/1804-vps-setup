# ============ Miniforge / Python ============
_set_conda_env() {
  ENV_DIR="${MINIFORGE_DIR}/envs/${CONDA_ENV_NAME}"
  ENV_PY="${ENV_DIR}/bin/python"
  sync_env_bin
}

condarc_write() {
  local f="${ROOT_HOME}/.condarc" cur
  cur="$(cat "${f}" 2>/dev/null || true)"
  [[ "${cur}" == *"${CONDA_MIRROR}"* ]] && { log ".condarc 已指向清华镜像（已满足）"; return 0; }
  if [[ -e "${f}" ]]; then
    backup_file "${f}" >/dev/null || { die_action "备份 ${f} 失败"; return 1; }
    ask_yesno "覆盖现有 .condarc（将备份）？" y || { warn "保留现有 .condarc；mamba 可能仍走旧源"; return 0; }
  fi
  cat > "${f}" <<EOF
channels:
  - conda-forge
show_channel_urls: true
custom_channels:
  conda-forge: ${CONDA_MIRROR}
EOF
  log "已写入 ${f}（清华 conda-forge 镜像）"
}

conda_init_bash() {
  backup_file "${ROOT_HOME}/.bashrc" >/dev/null || { die_action "备份 ${ROOT_HOME}/.bashrc 失败"; return 1; }
  HOME="${ROOT_HOME}" "${CONDA_BIN}" init bash || warn "conda init bash 失败；脚本仍用绝对路径调用 conda"
}

miniforge_install() {
  local installer="${TMPD}/miniforge.sh" target_dir="${MINIFORGE_DIR}" want_new_miniforge=0
  if conda_ok; then
    if [[ "${MINIFORGE_DIR}" == "${ROOT_HOME}/miniforge3" ]]; then
      log "Miniforge 已安装（已满足）：$("${CONDA_BIN}" --version 2>/dev/null || true)"
      conda_init_bash || return 1
      condarc_write; return $?
    fi
    warn "检测到系统已有其他 conda：${CONDA_BIN}（$("${CONDA_BIN}" --version 2>/dev/null || true)）"
    if ask_yesno "直接复用已有 conda（选 n 则另行安装 Miniforge 到 ${ROOT_HOME}/miniforge3）？" y; then
      conda_init_bash || return 1
      condarc_write; return $?
    fi
    target_dir="${ROOT_HOME}/miniforge3"; want_new_miniforge=1
  fi
  log "下载 Miniforge（清华镜像）"
  if ! fetch_file "${MINIFORGE_URL}" "${installer}"; then
    warn "清华 Miniforge 下载失败"
    ask_yesno "改用 GitHub 官方地址重试？" y || { die_action "已取消 Miniforge 安装"; return 1; }
    fetch_file "${MINIFORGE_FALLBACK}" "${installer}" || { die_action "Miniforge 下载失败"; return 1; }
  fi
  bash "${installer}" -b -u -p "${target_dir}" || { die_action "Miniforge 安装失败"; return 1; }
  rm -f "${installer}"
  [[ -x "${target_dir}/bin/conda" ]] && "${target_dir}/bin/conda" --version >/dev/null 2>&1 || { die_action "Miniforge 安装后不可用"; return 1; }
  MINIFORGE_DIR="${target_dir}"; CONDA_BIN="${MINIFORGE_DIR}/bin/conda"; MAMBA_BIN="${MINIFORGE_DIR}/bin/mamba"
  _set_conda_env
  (( want_new_miniforge )) && CUSTOM_TARGET_SET=1
  conda_init_bash || return 1
  condarc_write || return 1
  log "Miniforge 安装完成：$("${CONDA_BIN}" --version 2>/dev/null || true)"
}

conda_update_action() {
  conda_ok || { die_action "未检测到可用的 conda/Miniforge"; return 1; }
  log "当前：$("${CONDA_BIN}" --version 2>/dev/null || true)"
  ask_yesno "更新 base 环境中的 conda / mamba 到最新稳定版？" y || { log "已取消更新"; return 0; }
  HOME="${ROOT_HOME}" "${CONDA_BIN}" update -n base conda -y || { die_action "conda 更新失败"; return 1; }
  [[ -x "${MAMBA_BIN}" ]] && { HOME="${ROOT_HOME}" "${CONDA_BIN}" update -n base mamba -y || warn "mamba 更新未完成，不影响使用"; }
  log "更新后：$("${CONDA_BIN}" --version 2>/dev/null || true)"
}

env_py_minor_ok() {
  env_ok && env_py -c 'import sys; raise SystemExit(0 if sys.version_info >= (3, 12) else 1)' >/dev/null 2>&1
}

env_create() {
  local ver="${1:-${PY_VER}}" runner="${MAMBA_BIN}"
  if ! conda_ok; then
    env_py_minor_ok && { log "Python 环境已存在（已满足）：$(env_python_version)"; return 0; }
    die_action "未检测到 conda/Miniforge，请先安装或切换 Python 环境"; return 1
  fi
  if env_ok; then
    env_py_minor_ok && { log "Python 环境已存在（已满足）：$(env_python_version)"; return 0; }
    warn "当前探测到的 Python 版本较低：$(env_python_version)（${ENV_PY}），推荐使用 Python 3.12+"
    ask_yesno "仍保留当前 Python 环境继续？（选 n 则新建 conda 环境 comfyui Python ${ver}）" n && return 0
    CONDA_ENV_NAME="comfyui"; _set_conda_env; CUSTOM_TARGET_SET=1
    env_py_minor_ok && { log "已切换到现有 conda 环境：$(env_python_version)"; return 0; }
    if [[ -d "${ENV_DIR}" ]]; then
      HOME="${ROOT_HOME}" "${CONDA_BIN}" env remove -n "${CONDA_ENV_NAME}" -y || { die_action "清理旧 ${CONDA_ENV_NAME} 环境失败"; return 1; }
    fi
  fi
  [[ -x "${runner}" ]] || runner="${CONDA_BIN}"
  log "创建 conda 环境 ${CONDA_ENV_NAME}（Python ${ver}）"
  HOME="${ROOT_HOME}" "${runner}" create -n "${CONDA_ENV_NAME}" "python=${ver}" -y \
    || { die_action "创建 ${CONDA_ENV_NAME} 环境失败（检查 condarc 镜像与网络）"; return 1; }
  _set_conda_env
  env_ok || { die_action "环境创建后 ${ENV_PY} 不可用"; return 1; }
}

env_recreate() {
  local ver target_dir="${MINIFORGE_DIR}/envs/${CONDA_ENV_NAME}"
  conda_ok || { die_action "未检测到 conda/Miniforge，无法重建 conda 环境"; return 1; }
  warn "重建会删除 conda 环境 ${CONDA_ENV_NAME}（${target_dir}，模型与 ComfyUI 代码不受影响）"
  ask_yesno "确认重建 ${CONDA_ENV_NAME} 环境？" n || { log "已取消重建"; return 0; }
  ver="$(ask_input_def "Python 版本" v_pyver "${PY_VER}")" || return 1
  if [[ -d "${target_dir}" ]]; then
    HOME="${ROOT_HOME}" "${CONDA_BIN}" env remove -n "${CONDA_ENV_NAME}" -y || { die_action "删除环境失败"; return 1; }
  fi
  _set_conda_env; CUSTOM_TARGET_SET=1
  env_create "${ver}"
}

_pick_candidate() {   # _pick_candidate <清单标题> <提示> <校验器> <失败提示> <"path|display"...> -> 写入 PICKED_VAL
  local header="$1" prompt="$2" validator="$3" errmsg="$4" entry idx=1 custom
  shift 4
  local -a paths=()
  if (( $# > 0 )); then
    printf '\n%s\n' "${header}"
    for entry in "$@"; do
      paths+=("${entry%%|*}")
      printf '  %d) %s\n' "${idx}" "${entry#*|}"
      idx=$((idx+1))
    done
  fi
  custom="$(ask_input "${prompt}" v_nonempty)" || return 1
  if [[ "${custom}" =~ ^[0-9]+$ ]] && (( 10#${custom} >= 1 && 10#${custom} <= ${#paths[@]} )); then
    custom="${paths[$((10#${custom}-1))]}"
  fi
  "${validator}" "${custom}" || { die_action "${errmsg}：${custom}"; return 1; }
  PICKED_VAL="${custom}"
}

select_python_target() {
  local line PICKED_VAL=""
  local -a cands=()
  if conda_ok && [[ -f "${ROOT_HOME}/.conda/environments.txt" ]]; then
    while IFS= read -r line; do
      [[ -n "${line}" && -x "${line}/bin/python" ]] && cands+=("${line}/bin/python|${line}/bin/python ($("${line}/bin/python" --version 2>&1 || true))")
    done < "${ROOT_HOME}/.conda/environments.txt"
  fi
  for line in "${COMFY_DIR}/venv/bin/python" "${COMFY_DIR}/.venv/bin/python" "$(command -v python3 2>/dev/null || true)"; do
    [[ -n "${line}" && -x "${line}" ]] && cands+=("${line}|${line} ($("${line}" --version 2>&1 || true))")
  done
  printf '当前 Python：%s (%s)\n' "${ENV_PY}" "$(env_python_version)"
  printf '  可直接输入候选编号，或输入任意 python 可执行文件完整路径\n'
  _pick_candidate "已探测到的候选 Python：" "选择编号或输入 Python 路径" v_pybin "Python 路径无效" "${cands[@]}" || return 1
  ENV_PY="${PICKED_VAL}"; sync_env_bin; CUSTOM_TARGET_SET=1
  log "本次会话已切换 Python：${ENV_PY}（$(env_python_version)）"
}

select_comfy_target() {
  local d PICKED_VAL=""
  local -a cands=()
  for d in "${ROOT_HOME}/ComfyUI" "${ROOT_HOME}/autodl-tmp/ComfyUI" "/workspace/ComfyUI" "/data/ComfyUI" "/opt/ComfyUI"; do
    [[ -f "${d}/main.py" ]] && cands+=("${d}|${d}")
  done
  printf '当前 ComfyUI 目录：%s（%s）\n' "${COMFY_DIR}" "$(comfy_summary)"
  printf '  可输入候选编号，或输入任意包含 main.py 的 ComfyUI 目录路径\n'
  _pick_candidate "已探测到的 ComfyUI 目录：" "选择编号或输入 ComfyUI 目录" v_comfy_dir "目录无效（缺少 main.py）" "${cands[@]}" || return 1
  COMFY_DIR="${PICKED_VAL%/}"; CUSTOM_TARGET_SET=1
  log "本次会话已切换 ComfyUI 目录：${COMFY_DIR}（$(comfy_summary)）"
}

