# ============ 备份 ============
_bk_dirs() {
  [[ -d "${BK_ROOT}" ]] || return 0
  local sort_opt=""
  [[ "${1:-}" == "-r" ]] && sort_opt="-r"
  find "${BK_ROOT}" -mindepth 1 -maxdepth 1 -type d \
    -regextype posix-extended -regex '.*/[0-9]{8}-[0-9]{6}' 2>/dev/null | LC_ALL=C sort ${sort_opt} || true
}

_bk_meta_file() {   # _bk_meta_file <dir> <saved_name> -> <dir>/.<saved_name>.path
  printf '%s/.%s.path' "$1" "$2"
}

_bk_read_meta_path() {   # _bk_read_meta_path <bak_file> -> 原路径（无有效元文件输出空）
  local bak_file="$1" dir name meta p=""
  if [[ "${bak_file}" == */* ]]; then
    dir="${bak_file%/*}"
    name="${bak_file##*/}"
    [[ -n "${dir}" ]] || dir="/"
  else
    dir="."
    name="${bak_file}"
  fi
  meta="$(_bk_meta_file "${dir}" "${name}")"
  if [[ -f "${meta}" && -r "${meta}" ]]; then
    IFS= read -r p < "${meta}" || true
    p="${p%$'\r'}"
    [[ -n "${p}" ]] && printf '%s' "${p}"
  fi
  return 0
}

_bk_write_meta_path() {   # _bk_write_meta_path <dir> <saved_name> <orig_path>
  local meta
  meta="$(_bk_meta_file "$1" "$2")"
  printf '%s\n' "$3" > "${meta}"
}

_bk_alloc_name() {   # _bk_alloc_name <dir> <base>：同秒同目录已有同名备份顺延 <base>.2/.3，绝不覆盖
  local dir="$1" base="$2"
  local cand="${base}" n=1
  while [[ -e "${dir}/${cand}" || -L "${dir}/${cand}" ]]; do
    n=$((n + 1))
    cand="${base}.${n}"
  done
  printf '%s' "${cand}"
}

_bk_find_reusable() {   # _bk_find_reusable <dir> <base> <orig_path>：选同路径中编号最大（最新）的备份名
  local dir="$1" base="$2" orig_path="$3" cand cname meta_p best="" best_num=-1 suf num
  [[ -d "${dir}" ]] || return 0
  for cand in "${dir}/${base}" "${dir}/${base}".[0-9]*; do
    [[ -f "${cand}" ]] || continue
    cname="${cand##*/}"
    if [[ "${cname}" == "${base}" ]]; then
      num=0
    else
      suf="${cname#"${base}".}"
      [[ "${suf}" =~ ^[0-9]+$ ]] || continue
      num=$((10#${suf}))
    fi
    meta_p="$(_bk_read_meta_path "${cand}")"
    if [[ "${meta_p}" == "${orig_path}" ]] || [[ -z "${meta_p}" && "${cname}" == "${base}" ]]; then
      if (( num > best_num )); then
        best_num="${num}"
        best="${cname}"
      fi
    fi
  done
  [[ -n "${best}" ]] && printf '%s' "${best}"
  return 0
}

backup_file() {
  local path="$1" stamp dir newest base reuse_name="" dest_name="" saved_name=""
  [[ -e "${path}" ]] || { printf ''; return 0; }
  base="$(basename -- "${path}")"
  # 最新目录内同目标路径且内容未变则不新建备份，只刷新时间戳并迁移/补写元数据
  newest="$(_bk_dirs | tail -n 1)" || true
  stamp="$(date +%Y%m%d-%H%M%S)"
  dir="${BK_ROOT}/${stamp}"
  if [[ -n "${newest}" ]]; then
    reuse_name="$(_bk_find_reusable "${newest}" "${base}" "${path}")"
  fi
  if [[ -n "${reuse_name}" ]] && cmp -s "${path}" "${newest}/${reuse_name}"; then
    if [[ "${dir}" != "${newest}" ]]; then
      mkdir -p -- "${dir}" || return 1
      dest_name="$(_bk_alloc_name "${dir}" "${base}")"
      mv -- "${newest}/${reuse_name}" "${dir}/${dest_name}" || return 1
      rm -f -- "$(_bk_meta_file "${newest}" "${reuse_name}")"
      _bk_write_meta_path "${dir}" "${dest_name}" "${path}" || return 1
      rmdir -- "${newest}" 2>/dev/null || true
    else
      dest_name="${reuse_name}"
      _bk_write_meta_path "${dir}" "${dest_name}" "${path}" || return 1
    fi
    printf '%s%s 内容未变，复用备份 %s/%s%s\n' "${C_G}" "${path}" "${dir}" "${dest_name}" "${C_0}" >&2
  else
    mkdir -p -- "${dir}" || return 1
    saved_name="$(_bk_alloc_name "${dir}" "${base}")"
    cp -a -- "${path}" "${dir}/${saved_name}" || return 1
    _bk_write_meta_path "${dir}" "${saved_name}" "${path}" || return 1
    printf '%s已备份 %s -> %s/%s%s\n' "${C_G}" "${path}" "${dir}" "${saved_name}" "${C_0}" >&2
  fi
  bk_prune
  printf '%s' "${dir}"
}

# bk_prune：按目标文件维度裁剪，每个分组各自保留最新 BK_KEEP_PER_FILE 份
bk_prune() {
  local keep="${BK_KEEP_PER_FILE:-10}" d f name meta_p gkey cnt mbase orig_name
  local -a dirs=() files=() metas=()
  local -A seen_counts=()
  [[ "${keep}" =~ ^[0-9]+$ ]] && (( keep >= 1 )) || keep=10
  mapfile -t dirs < <(_bk_dirs -r)
  (( ${#dirs[@]} > 0 )) || return 0
  for d in "${dirs[@]}"; do
    [[ -d "${d}" ]] || continue
    mapfile -t files < <(
      find "${d}" -mindepth 1 -maxdepth 1 \( -type f -o -type l \) ! -name '.*.path' 2>/dev/null \
        | awk -F/ '{
            n = $NF
            if (match(n, /\.[0-9]+$/)) { b = substr(n, 1, RSTART - 1); num = substr(n, RSTART + 1) + 0 }
            else { b = n; num = 0 }
            printf "%s\t%010d\t%s\n", b, num, $0
          }' \
        | LC_ALL=C sort -t$'\t' -k1,1 -k2,2nr \
        | cut -f3- || true
    )
    for f in "${files[@]}"; do
      [[ -n "${f}" ]] || continue
      name="$(basename -- "${f}")"
      meta_p="$(_bk_read_meta_path "${f}")"
      if [[ -n "${meta_p}" ]]; then
        gkey="${meta_p}"
      elif [[ "${name}" =~ ^fstab\.[0-9]+$ ]]; then
        gkey="fstab"
      else
        gkey="${name}"
      fi
      cnt="${seen_counts["${gkey}"]:-0}"
      cnt=$((cnt + 1))
      seen_counts["${gkey}"]="${cnt}"
      if (( cnt > keep )); then
        rm -f -- "${f}" "$(_bk_meta_file "${d}" "${name}")"
      fi
    done
    mapfile -t metas < <(find "${d}" -mindepth 1 -maxdepth 1 \( -type f -o -type l \) -name '.*.path' 2>/dev/null || true)
    for meta_p in "${metas[@]}"; do
      [[ -n "${meta_p}" ]] || continue
      mbase="$(basename -- "${meta_p}")"
      orig_name="${mbase#.}"
      orig_name="${orig_name%.path}"
      if [[ ! -e "${d}/${orig_name}" && ! -L "${d}/${orig_name}" ]]; then
        rm -f -- "${meta_p}"
      fi
    done
    rmdir -- "${d}" 2>/dev/null || true
  done
}

# atomic_write_file <目标路径> [权限=644]：从 stdin 原子写入（自动 mkdir/备份/chmod/审计）
atomic_write_file() {
  local path="$1" mode="${2:-644}" dir tmp=""
  dir="$(dirname "${path}")"
  mkdir -p "${dir}" || { audit_log "write_file" "${path}" "fail" "mkdir_failed"; die_action "创建目录 ${dir} 失败"; return 1; }
  if [[ -e "${path}" ]]; then
    backup_file "${path}" >/dev/null || { audit_log "write_file" "${path}" "fail" "backup_failed"; die_action "备份 ${path} 失败，已中止写入"; return 1; }
  fi
  tmp="$(mktemp "${path}.tmp.XXXXXX")" || { audit_log "write_file" "${path}" "fail" "mktemp_failed"; die_action "创建临时文件失败"; return 1; }
  if ! cat > "${tmp}" || ! chmod "${mode}" "${tmp}" || ! mv -f -- "${tmp}" "${path}"; then
    rm -f -- "${tmp}"
    audit_log "write_file" "${path}" "fail" "write_failed"
    die_action "写入 ${path} 失败"
    return 1
  fi
  audit_log "write_file" "${path}" "ok" "mode=${mode}"
  return 0
}

