# ============ 备份 ============
_bk_dirs() {
  [[ -d "${BK_ROOT}" ]] || return 0
  local sort_opt=""
  [[ "${1:-}" == "-r" ]] && sort_opt="-r"
  find "${BK_ROOT}" -mindepth 1 -maxdepth 1 -type d \
    -regextype posix-extended -regex '.*/[0-9]{8}-[0-9]{6}' 2>/dev/null | LC_ALL=C sort ${sort_opt} || true
}

backup_file() {
  local path="$1" stamp dir newest base
  [[ -e "${path}" ]] || { printf ''; return 0; }
  base="$(basename "${path}")"
  # 最新一份内容相同则不新建目录，只把它的时间戳刷新为当前时刻
  newest="$(_bk_dirs | tail -n 1)" || true
  stamp="$(date +%Y%m%d-%H%M%S)"
  dir="${BK_ROOT}/${stamp}"
  if [[ -n "${newest}" && -f "${newest}/${base}" ]] && cmp -s "${path}" "${newest}/${base}"; then
    if [[ "${dir}" != "${newest}" ]]; then
      mkdir -p "${dir}" || return 1
      mv "${newest}/${base}" "${dir}/${base}" || return 1
      rmdir -- "${newest}" 2>/dev/null || true
    fi
    printf '%s%s 内容未变，复用备份 %s/%s%s\n' "${C_G}" "${path}" "${BK_ROOT}" "${stamp}" "${C_0}" >&2
  else
    mkdir -p "${dir}" || return 1
    cp -a "${path}" "${dir}/" || return 1
    printf '%s已备份 %s -> %s/%s\n' "${C_G}" "${path}" "${dir}" "${C_0}" >&2
  fi
  bk_prune
  printf '%s' "${dir}"
}

# bk_prune：只保留最近 BK_KEEP 份时间戳备份目录
bk_prune() {
  local -a dirs=()
  local i
  mapfile -t dirs < <(_bk_dirs)
  (( ${#dirs[@]} > BK_KEEP )) || return 0
  for (( i = 0; i < ${#dirs[@]} - BK_KEEP; i++ )); do
    rm -rf -- "${dirs[$i]}"
  done
}

# atomic_write_file <目标路径> [权限=644]：从 stdin 原子写入（自动 mkdir/备份/chmod）
atomic_write_file() {
  local path="$1" mode="${2:-644}" dir tmp=""
  dir="$(dirname "${path}")"
  mkdir -p "${dir}" || { die_action "创建目录 ${dir} 失败"; return 1; }
  if [[ -e "${path}" ]]; then
    backup_file "${path}" >/dev/null || { die_action "备份 ${path} 失败，已中止写入"; return 1; }
  fi
  tmp="$(mktemp "${path}.tmp.XXXXXX")" || { die_action "创建临时文件失败"; return 1; }
  if ! cat > "${tmp}" || ! chmod "${mode}" "${tmp}" || ! mv -f -- "${tmp}" "${path}"; then
    rm -f -- "${tmp}"
    die_action "写入 ${path} 失败"
    return 1
  fi
  return 0
}

