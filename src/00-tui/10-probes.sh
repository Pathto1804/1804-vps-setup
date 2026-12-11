# ============ 环境前置检查 ============
require_root()   { [[ "${EUID}" -eq 0 ]] || die "需要 root 运行，请用：sudo bash ${SCRIPT_NAME}"; }
require_tty()    { [[ -t 0 ]] || die "需要交互终端运行，不支持无人值守（防锁死设计）"; }
require_distro() {
  local id
  id="$(. /etc/os-release 2>/dev/null && printf '%s' "${ID:-}")"
  [[ "${id}" == "debian" || "${id}" == "ubuntu" ]] || die "仅支持 Debian/Ubuntu，当前发行版：${id:-未知}"
}

# ============ 公共校验器：合法返回 0，非法打印原因返回 1 ============
v_ssh_port() {
  local p="$1"
  [[ "${p}" =~ ^[1-9][0-9]*$ ]]           || { printf '端口须为正整数且不含前导零\n' >&2; return 1; }
  (( 10#${p} >= 1024 && 10#${p} <= 65535 )) || { printf '端口需在 1024-65535\n' >&2; return 1; }
  [[ "$((10#${p}))" != "22" && "$((10#${p}))" != "2222" ]] || { printf '避开常用端口 22/2222\n' >&2; return 1; }
  return 0
}
v_user() {
  [[ "$1" =~ ^[a-z_][a-z0-9_-]{0,31}$ ]] || { printf '用户名不合法（小写字母开头，允许 a-z 0-9 _ -）\n' >&2; return 1; }
  return 0
}
v_ports_list() {
  local s="$1" p
  local -a _ps=()
  [[ -z "${s}" ]] && return 0
  IFS=', ' read -ra _ps <<< "${s}"
  for p in "${_ps[@]}"; do
    [[ -n "${p}" ]] || continue
    [[ "${p}" =~ ^[1-9][0-9]*$ ]] && (( 10#${p} >= 1 && 10#${p} <= 65535 )) || { printf '端口列表含非法项：%s\n' "${p}" >&2; return 1; }
  done
  return 0
}
v_posint() { [[ "$1" =~ ^[1-9][0-9]*$ ]] || { printf '须为正整数\n' >&2; return 1; }; }
v_ipv4() {
  local ip="$1" IFS=. parts p
  [[ "${ip}" =~ ^([0-9]{1,3}\.){3}[0-9]{1,3}$ ]] || return 1
  IFS=. read -r -a parts <<< "${ip}"
  for p in "${parts[@]}"; do
    [[ "${p}" =~ ^(0|[1-9][0-9]{0,2})$ ]] && (( 10#${p} <= 255 )) || return 1
  done
  return 0
}
v_ipv6() {
  local ip="$1" left right rest g count=0 has_v4=0
  local -a lparts=() rparts=() all_parts=()
  [[ -n "${ip}" && "${ip}" == *:* ]] || return 1
  [[ "${ip}" =~ ^[0-9A-Fa-f:.]+$ ]] || return 1
  [[ "${ip}" != *:::* ]] || return 1
  if [[ "${ip}" == :* && "${ip}" != ::* ]]; then return 1; fi
  if [[ "${ip}" == *: && "${ip}" != *:: ]]; then return 1; fi

  if [[ "${ip}" == *::* ]]; then
    left="${ip%%::*}"
    rest="${ip#*::}"
    [[ "${rest}" != *::* ]] || return 1
    right="${rest}"
    [[ "${left}" != *.* ]] || return 1
    if [[ -n "${left}" ]]; then
      IFS=: read -r -a lparts <<< "${left}"
    fi
    if [[ -n "${right}" ]]; then
      IFS=: read -r -a rparts <<< "${right}"
    fi
    if (( ${#rparts[@]} > 0 )) && [[ "${rparts[$(( ${#rparts[@]} - 1 ))]}" == *.* ]]; then
      v_ipv4 "${rparts[$(( ${#rparts[@]} - 1 ))]}" || return 1
      unset 'rparts[$(( ${#rparts[@]} - 1 ))]'
      has_v4=1
    fi
    all_parts=("${lparts[@]}" "${rparts[@]}")
    for g in "${all_parts[@]}"; do
      [[ "${g}" =~ ^[0-9A-Fa-f]{1,4}$ ]] || return 1
    done
    count=$(( ${#all_parts[@]} + (has_v4 ? 2 : 0) ))
    (( count <= 7 )) || return 1
    return 0
  fi

  IFS=: read -r -a all_parts <<< "${ip}"
  if (( ${#all_parts[@]} > 0 )) && [[ "${all_parts[$(( ${#all_parts[@]} - 1 ))]}" == *.* ]]; then
    v_ipv4 "${all_parts[$(( ${#all_parts[@]} - 1 ))]}" || return 1
    unset 'all_parts[$(( ${#all_parts[@]} - 1 ))]'
    has_v4=1
  fi
  for g in "${all_parts[@]}"; do
    [[ "${g}" =~ ^[0-9A-Fa-f]{1,4}$ ]] || return 1
  done
  count=$(( ${#all_parts[@]} + (has_v4 ? 2 : 0) ))
  (( count == 8 )) || return 1
  return 0
}
v_ip() {
  local ip="$1"
  if v_ipv4 "${ip}" || v_ipv6 "${ip}"; then
    return 0
  fi
  printf 'IP 格式不合法（须为有效 IPv4 如 1.2.3.4 或 IPv6 如 2001:db8::1）\n' >&2
  return 1
}
v_ip_or_cidr() {
  local entry="$1" addr mask
  [[ -n "${entry}" ]] || { printf '地址不能为空\n' >&2; return 1; }
  if [[ "${entry}" == */* ]]; then
    addr="${entry%%/*}"
    mask="${entry#*/}"
    [[ "${mask}" != */* ]] || { printf 'CIDR 格式非法（仅允许一个 /）：%s\n' "${entry}" >&2; return 1; }
    [[ "${mask}" =~ ^(0|[1-9][0-9]*)$ ]] || { printf 'CIDR 掩码须为非负整数：%s\n' "${mask}" >&2; return 1; }
    if v_ipv4 "${addr}"; then
      (( 10#${mask} >= 0 && 10#${mask} <= 32 )) && return 0
      printf 'IPv4 CIDR 掩码须在 0-32：%s\n' "${entry}" >&2
      return 1
    elif v_ipv6 "${addr}"; then
      (( 10#${mask} >= 0 && 10#${mask} <= 128 )) && return 0
      printf 'IPv6 CIDR 掩码须在 0-128：%s\n' "${entry}" >&2
      return 1
    fi
    printf 'CIDR 地址部分不合法：%s\n' "${entry}" >&2
    return 1
  fi
  if v_ipv4 "${entry}" || v_ipv6 "${entry}"; then
    return 0
  fi
  printf '地址格式不合法（须为有效 IPv4/IPv6 或 CIDR，如 1.2.3.4、10.0.0.0/8、2001:db8::/32）\n' >&2
  return 1
}
v_ip_or_cidr_opt() { [[ -z "$1" ]] && return 0; v_ip_or_cidr "$1"; }
v_pubkey() {
  local line
  while IFS= read -r line; do
    [[ -n "${line}" ]] || continue
    [[ "${line}" =~ ^(ssh|ecdsa)- ]] || { printf '公钥应以 ssh- 或 ecdsa- 开头：%s\n' "${line:0:40}" >&2; return 1; }
  done <<< "$1"
  return 0
}
v_unit_name() {
  [[ -z "$1" ]] && return 0
  [[ "$1" =~ ^[A-Za-z0-9][A-Za-z0-9_.@:-]{0,127}$ ]] || {
    printf '服务单元名不合法（仅允许字母、数字、._@:-，且须以字母或数字开头）\n' >&2
    return 1
  }
  return 0
}
v_scan_path() {
  local p="$1"
  [[ -n "${p}" && "${p}" == /* ]] || { printf '请输入以 / 开头的绝对目录路径\n' >&2; return 1; }
  [[ -d "${p}" ]] || { printf '目录不存在：%s\n' "${p}" >&2; return 1; }
  return 0
}
v_hostname() {
  local h="$1"
  [[ -n "${h}" ]] || { printf '主机名不能为空\n' >&2; return 1; }
  (( ${#h} <= 64 )) || { printf '主机名总长度不能超过 64 个字符\n' >&2; return 1; }
  [[ "${h}" =~ ^([A-Za-z0-9]([A-Za-z0-9-]{0,61}[A-Za-z0-9])?)(\.([A-Za-z0-9]([A-Za-z0-9-]{0,61}[A-Za-z0-9])?))*$ ]] || {
    printf '主机名不合法（遵循 RFC 1123：仅允许字母、数字、连字符和点分标签，禁止首尾连字符、下划线与空格）\n' >&2
    return 1
  }
  return 0
}
v_hostname_opt() { [[ -z "$1" ]] && return 0; v_hostname "$1"; }
v_journal_size() {
  local s="$1" unit num
  [[ "${s}" =~ ^[1-9][0-9]*[MGmg]$ ]] || {
    printf '容量格式须为正整数加 M 或 G（如 100M、200M、1G）\n' >&2
    return 1
  }
  unit="${s: -1}"
  num="${s%?}"
  case "${unit}" in
    M|m)
      (( 10#${num} >= 16 )) || { printf '容量不能低于 16M（避免 journal 无法轮转）\n' >&2; return 1; }
      ;;
    G|g)
      (( 10#${num} >= 1 && 10#${num} <= 1024 )) || { printf 'G 单位容量需在 1G-1024G 之间\n' >&2; return 1; }
      ;;
  esac
  return 0
}
v_journal_size_opt() { [[ -z "$1" ]] && return 0; v_journal_size "$1"; }

# ============ 状态探测：sshd ============
ssh_eff() {   # sshd -T 全量输出；失败输出空串
  local out
  out="$(sshd -T 2>/dev/null)" || true
  printf '%s' "${out}"
}

eff_val() {   # eff_val <ssh_eff 输出> <键名>：取该键生效值，缺失显示「未知」
  local out="$1" key="$2" v
  v="$(printf '%s\n' "${out}" | awk -v k="${key}" 'tolower($1)==k{v=$2} END{print v}')" || true
  printf '%s' "${v:-未知}"
}

sshd_port() {   # sshd_port [ssh_eff输出]：sshd 实际生效端口；读不到输出空串
  # 不用 `awk '/^port /{print $2; exit}'`：awk 提前退出会让 sshd 收到 SIGPIPE（141），
  # 在 set -o pipefail 下整条管道非零 → 赋值失败 → ERR trap 裸奔退出。
  local eff p
  if (( $# > 0 )); then eff="$1"; else eff="$(ssh_eff)"; fi
  [[ -n "${eff}" ]] || { printf ''; return 0; }
  p="$(awk '/^port /{p=$2} END{print p}' <<<"${eff}" | tr -d '\r')" || true
  [[ "${p}" =~ ^[0-9]+$ ]] || { printf ''; return 0; }
  printf '%s' "${p}"
}

rand_port() { shuf -i 10000-65535 -n 1 2>/dev/null || printf '%s' 54321; }

ss_listen_ports() {   # 监听端口的本地地址列（如 0.0.0.0:2222）
  local out
  out="$(ss -tln 2>/dev/null | awk '{print $4}')" || true
  printf '%s' "${out}"
}

# ============ 状态探测：ufw ============
fw_status_numbered() {   # `ufw status numbered` 原始输出（含 Status 与带编号的规则；注意它不含 Default 行）
  # 不写成 `ufw status | grep -q`：grep 匹配即退出会让 ufw 收 SIGPIPE（141），
  # 在 set -o pipefail 下把「有规则」误判成「无规则」
  local out
  out="$(LC_ALL=C ufw status numbered 2>/dev/null)" || true
  printf '%s' "${out}"
}
fw_status_verbose() {   # `ufw status verbose` 原始输出（含 Default/Logging 行与规则表）
  local out
  out="$(LC_ALL=C ufw status verbose 2>/dev/null)" || true
  printf '%s' "${out}"
}
fw_added() {   # `ufw show added` 原始输出（规则行形如 "ufw allow 22/tcp"）
  # 唯一在 ufw 未启用时也列规则的来源：未启用时 `ufw status` 只回 "Status: inactive"、
  # 一条规则都不列，但规则实际已写入 /etc/ufw/user.rules。首次初始化的自检必须靠它。
  local out
  out="$(LC_ALL=C ufw show added 2>/dev/null)" || true
  printf '%s' "${out}"
}
FW_RAW=""    # 带编号规则快照（删除要按 ufw 自己的编号；仅 ufw 启用时有意义）
FW_VERB=""   # 默认策略/日志与规则快照
FW_ADDED=""  # `ufw show added` 快照（未启用时的规则来源）
fw_refresh() {
  if ! command -v ufw >/dev/null 2>&1; then
    FW_RAW=""; FW_VERB=""; FW_ADDED=""
    return 0
  fi
  FW_RAW="$(fw_status_numbered)"; FW_VERB="$(fw_status_verbose)"
  if [[ "$(fw_state)" == "active" ]]; then FW_ADDED=""; else FW_ADDED="$(fw_added)"; fi
  return 0
}
fw_first_line() { printf '%s' "${1%%$'\n'*}"; }   # 取首行：代替 `| head -n 1`（head 早退会 SIGPIPE 上游）
fw_state_quick() {   # 轻量只读状态（主菜单重绘用：只调用一次 ufw status）
  if ! command -v ufw >/dev/null 2>&1; then printf '未安装'; return 0; fi
  local out s
  out="$(LC_ALL=C ufw status 2>/dev/null)" || true
  s="$(sed -n 's/^Status: \(.*\)$/\1/p' <<<"${out}")"
  printf '%s' "$(fw_first_line "${s:-未知}")"
}
fw_state() {   # active / inactive / 未安装 / 未知
  if ! command -v ufw >/dev/null 2>&1; then printf '未安装'; return 0; fi
  local s
  s="$(sed -n 's/^Status: \(.*\)$/\1/p' <<<"${FW_RAW}")"
  printf '%s' "$(fw_first_line "${s:-未知}")"
}
fw_default_in() {
  local s
  s="$(sed -n 's/^Default: \([a-z]*\) (incoming).*/\1/p' <<<"${FW_VERB}")"
  printf '%s' "$(fw_first_line "${s:-未知}")"
}
fw_default_out() {
  local s
  s="$(sed -n 's/^Default: [a-z]* (incoming), \([a-z]*\) (outgoing).*/\1/p' <<<"${FW_VERB}")"
  printf '%s' "$(fw_first_line "${s:-未知}")"
}
fw_rule_count() {
  local n
  n="$(grep -cE '^\[[[:space:]]*[0-9]+\]' <<<"${FW_RAW}" || true)"
  printf '%s' "${n:-0}"
}
fw_has_rule() {   # fw_has_rule <端口/协议>：ufw 启用时读 verbose，未启用时读 show added（调用前需 fw_refresh）
  # 用「首字段全等 + ALLOW/LIMIT 且非 OUT/FWD」：避免端口范围 1000:2000/tcp 与 DENY/REJECT/ALLOW OUT/(v6) 误判
  [[ -n "$1" ]] || return 1
  if [[ "$(fw_state)" == "active" ]]; then
    awk -v s="$1" '
      $1 == s && ($2 == "ALLOW" || $2 == "LIMIT") && $3 != "OUT" && $3 != "FWD" { f=1 }
      END { exit !f }
    ' <<<"${FW_VERB}"
  else
    # 未启用时 status 不列规则，改查 show added：同时匹配 `ufw allow 22/tcp`
    # 与 `ufw allow from <来源> to any port 22 proto tcp` 两种形态
    local port proto
    port="${1%%/*}"; proto="${1##*/}"
    grep -qE "^ufw (allow|limit) (${1}|from .* to any port ${port} proto ${proto})\$" <<<"${FW_ADDED}"
  fi
}
fw_rule_line() {   # fw_rule_line <编号>：输出该编号规则的文本（去掉 "[ n] " 前缀），无则空
  local n="$1" s
  s="$(sed -n "s/^\[[[:space:]]*${n}\][[:space:]]*//p" <<<"${FW_RAW}")"
  fw_first_line "${s}"
}

# ============ 状态探测：用户 / sudo / 公钥 ============
user_home() { getent passwd "$1" | cut -d: -f6; }
user_gid()  { id -g "$1"; }
user_exists() { id -u "$1" >/dev/null 2>&1; }   # 不打印 id 的报错；账号不存在返回 1
user_is_nonroot() {   # user_is_nonroot <用户>：管理员账号不得是 UID 0
  local uid
  uid="$(id -u "$1" 2>/dev/null)" || return 1
  [[ "${uid}" =~ ^[0-9]+$ ]] && (( uid > 0 ))
}
add_nonroot_user() {   # 兼容 Debian 13 (trixie) 移除 --gecos 改用 --comment
  local help_out
  help_out="$(adduser --help 2>&1)" || true
  if grep -q -- '--comment' <<<"${help_out}"; then
    adduser --comment "" "$1"
  else
    adduser --gecos "" "$1"
  fi
}


human_users() {   # 可登录普通用户（UID 1000..59999 且 shell 可用）
  local u uid shell
  while IFS=: read -r u _ uid _ _ _ shell; do
    shell="${shell%$'\r'}"
    [[ "${uid}" =~ ^[0-9]+$ ]] || continue
    (( uid >= 1000 && uid < 60000 )) || continue
    [[ "${shell}" == */nologin || "${shell}" == */false ]] && continue
    printf '%s\n' "${u}"
  done < <(getent passwd 2>/dev/null || true)
}

admin_from_allowusers() {   # 有效 AllowUsers 中「唯一且存在的非 root 用户」；否则输出空
  local eff raw tok
  local -a users=()
  if (( $# > 0 )); then eff="$1"; else eff="$(ssh_eff)"; fi
  [[ -n "${eff}" ]] || return 0
  raw="$(awk 'tolower($1)=="allowusers"{for(i=2;i<=NF;i++) print $i}' <<<"${eff}")"
  while IFS= read -r tok; do
    [[ -n "${tok}" ]] || continue
    tok="${tok%%@*}"          # AllowUsers 允许 user@host 形式
    [[ -n "${tok}" ]] || continue
    users+=("${tok}")
  done <<< "${raw}"
  (( ${#users[@]} == 1 )) || return 0
  user_is_nonroot "${users[0]}" || return 0
  printf '%s' "${users[0]}"
}

auto_detect_admin() {   # 仅只读探测：未指定或账号失效时尝试从 AllowUsers 回填 ADMIN_USER
  local auto_u
  if [[ -n "${ADMIN_USER}" ]] && user_exists "${ADMIN_USER}" && user_is_nonroot "${ADMIN_USER}"; then
    return 0
  fi
  if (( $# > 0 )); then
    auto_u="$(admin_from_allowusers "$1")"
  else
    auto_u="$(admin_from_allowusers)"
  fi
  [[ -n "${auto_u}" ]] && ADMIN_USER="${auto_u}"
  return 0
}

ssh_root_only_allowusers() {   # 当前有效 AllowUsers 只列 root（可带 @host）
  local eff
  eff="$(ssh_eff)"
  [[ -n "${eff}" ]] || return 1
  awk '
    tolower($1)=="allowusers" {
      found=1
      for (i=2; i<=NF; i++) {
        users++
        user=$i
        sub(/@.*/, "", user)
        if (user != "root") other=1
      }
    }
    END { exit !(found && users > 0 && !other) }
  ' <<<"${eff}"
}


select_admin_user() {
  local allow_new=0 u new_u
  [[ "${1-}" == "--allow-new" ]] && allow_new=1
  local -a cands=()
  mapfile -t cands < <(human_users | LC_ALL=C sort)
  printf '系统现有可登录用户：\n'
  printf '  0) 创建新用户\n'
  if (( ${#cands[@]} > 0 )); then
    local i=1 c
    for c in "${cands[@]}"; do
      printf '  %d) %s\n' "${i}" "${c}"
      i=$((i + 1))
    done
  else
    printf '  （无）\n'
  fi
  while :; do
    read -rp "管理员用户（输入编号）（回车=取消）: " u || die "输入中断"
    [[ -n "${u}" ]] || return 1
    if [[ "${u}" =~ ^[0-9]+$ ]]; then
      if (( 10#${u} == 0 )); then
        if (( ! allow_new )); then
          warn "当前场景不允许创建新用户"
          continue
        fi
        while :; do
          read -rp "新用户名（必填）: " new_u || die "输入中断"
          if ! v_user "${new_u}" >/dev/null 2>&1; then
            warn "用户名不合法，请重新输入"
            continue
          fi
          if user_exists "${new_u}"; then
            warn "用户 ${new_u} 已存在，请从上面的已有用户列表选择"
            break
          fi
          ADMIN_USER="${new_u}"
          log "账号 ${new_u} 尚不存在：稍后按提示创建"
          return 0
        done
        continue
      fi
      if (( ${#cands[@]} > 0 )) && (( 10#${u} >= 1 && 10#${u} <= ${#cands[@]} )); then
        ADMIN_USER="${cands[10#${u} - 1]}"
        return 0
      fi
      warn "无效编号：请输入 0-${#cands[@]}"
      continue
    fi
    warn "无效输入：请输入用户编号"
  done
}

resolve_admin_user() {
  # 无参数：只解析「已存在」的账号；空回车=暂不指定，返回 1
  # --allow-new：菜单 4 与标准初始化第 4 步允许选择一个尚不存在的合法用户名
  local allow_new=0
  [[ "${1-}" == "--allow-new" ]] && allow_new=1
  local u
  local -a cands=()
  if [[ -n "${ADMIN_USER}" ]] && user_exists "${ADMIN_USER}"; then
    if user_is_nonroot "${ADMIN_USER}"; then return 0; fi
    warn "root（UID 0）不能作为管理员账号；请选择或创建非 root 用户"
    ADMIN_USER=""
  fi
  if (( allow_new )); then
    select_admin_user --allow-new
    return $?
  fi

  u="$(admin_from_allowusers)"
  if [[ -n "${u}" ]]; then
    ADMIN_USER="${u}"
    log "从 sshd 有效 AllowUsers 取到管理员账号：${ADMIN_USER}"
    return 0
  fi
  mapfile -t cands < <(human_users | LC_ALL=C sort)
  printf '系统现有可登录用户：\n'
  if (( ${#cands[@]} > 0 )); then
    local i=1 c
    for c in "${cands[@]}"; do
      printf '  %d) %s\n' "${i}" "${c}"
      i=$((i + 1))
    done
  else
    printf '  （无）\n'
  fi
  while :; do
    read -rp "管理员用户名（输入编号或用户名）（回车=暂不指定）: " u || die "输入中断"
    if [[ -z "${u}" ]]; then
      warn "未指定管理员账号：本页面的写操作都会被拒绝"
      return 1
    fi
    if [[ "${u}" =~ ^[0-9]+$ ]]; then
      if (( ${#cands[@]} > 0 )) && (( 10#${u} >= 1 && 10#${u} <= ${#cands[@]} )); then
        ADMIN_USER="${cands[10#${u} - 1]}"
        return 0
      fi
      warn "无效编号：请输入 1-${#cands[@]}，或用户名"
      continue
    fi
    if v_user "${u}" >/dev/null 2>&1; then
      if user_exists "${u}"; then
        if ! user_is_nonroot "${u}"; then
          warn "root（UID 0）不能作为管理员账号，请选择或创建非 root 用户"
          continue
        fi
        ADMIN_USER="${u}"
        return 0
      fi
      warn "用户 ${u} 不存在：请在本菜单选 1 创建，或重新输入已有用户名"
      continue
    fi
    warn "无效输入：请输入 1-${#cands[@]} 的编号，或合法用户名（小写字母开头）"
  done
}

need_admin() {   # 写操作前置：管理员账号必须已确定且存在
  if [[ -z "${ADMIN_USER}" ]]; then
    die_action "未确定管理员账号：请先在本菜单选 1 指定用户"
    return 1
  fi
  if ! user_exists "${ADMIN_USER}"; then
    die_action "用户 ${ADMIN_USER} 不存在：请先在本菜单选 1 创建（或改用已有账号）"
    return 1
  fi
  return 0
}

SUDOERS_D_DIR="${SUDOERS_D_DIR:-/etc/sudoers.d}"

user_in_sudo_group() {   # user_in_sudo_group <用户>：是否在 sudo 组中
  local g groups_str
  local -a groups=()
  groups_str="$(id -nG "$1" 2>/dev/null | tr -d '\r')" || return 1
  read -ra groups <<< "${groups_str}"
  for g in "${groups[@]}"; do
    [[ "${g}" == "sudo" ]] && return 0
  done
  return 1
}

ssh_allowusers_entries() {   # 从 ssh_eff 输出提取 allowusers 条目（每行一个，含 @host）
  local eff="${1-}"
  [[ -n "${eff}" ]] || eff="$(ssh_eff)"
  [[ -n "${eff}" ]] || return 0
  awk 'tolower($1)=="allowusers"{for(i=2;i<=NF;i++) print $i}' <<<"${eff}" | tr -d '\r'
}

ssh_allowusers_has_directive() {   # ssh_eff 中是否配置了 allowusers 指令
  local eff="${1-}"
  [[ -n "${eff}" ]] || return 1
  awk 'tolower($1)=="allowusers"{found=1} END{exit !found}' <<<"${eff}"
}

user_allowusers_matched_tokens() {   # user_allowusers_matched_tokens <用户> [ssh_eff输出]
  local target="$1" eff="${2-}" entries tok u
  local -a matched_tokens=()
  [[ -n "${eff}" ]] || eff="$(ssh_eff)"
  [[ -n "${eff}" ]] || return 0
  entries="$(ssh_allowusers_entries "${eff}")"
  [[ -n "${entries}" ]] || return 0
  while IFS= read -r tok; do
    [[ -n "${tok}" ]] || continue
    u="${tok%%@*}"
    [[ "${u}" == "${target}" ]] && matched_tokens+=("${tok}")
  done <<< "${entries}"
  (( ${#matched_tokens[@]} > 0 )) && printf '%s' "${matched_tokens[*]}"
  return 0
}

user_in_allowusers() {   # user_in_allowusers <用户> [ssh_eff输出]
  local m
  m="$(user_allowusers_matched_tokens "$1" "${2-}")"
  [[ -n "${m}" ]]
}

is_sole_allowusers_nonroot() {   # 目标用户是否为 sshd AllowUsers 中唯一存在的非 root 用户
  local target="$1" eff="${2-}" entries tok u seen=""
  local -a uniq=()
  [[ -n "${eff}" ]] || eff="$(ssh_eff)"
  [[ -n "${eff}" ]] || return 1
  entries="$(ssh_allowusers_entries "${eff}")"
  [[ -n "${entries}" ]] || return 1
  while IFS= read -r tok; do
    [[ -n "${tok}" ]] || continue
    u="${tok%%@*}"
    [[ -n "${u}" && "${u}" != "root" ]] || continue
    user_is_nonroot "${u}" || continue
    if [[ " ${seen} " != *" ${u} "* ]]; then
      seen+=" ${u}"
      uniq+=("${u}")
    fi
  done <<< "${entries}"
  (( ${#uniq[@]} == 1 )) && [[ "${uniq[0]}" == "${target}" ]]
}

is_current_operator_user() {   # 综合检查 SUDO_USER / logname / who 判断是否为当前登录操作用户
  local target="$1" ln="" wm="" who_all=""
  [[ -n "${target}" ]] || return 1
  if [[ -n "${SUDO_USER:-}" && "${SUDO_USER}" == "${target}" ]]; then
    return 0
  fi
  ln="$(logname 2>/dev/null | tr -d '\r')" || true
  if [[ -n "${ln}" && "${ln}" == "${target}" ]]; then
    return 0
  fi
  wm="$(who -m 2>/dev/null | awk 'NR==1{print $1}' | tr -d '\r')" || true
  if [[ -n "${wm}" && "${wm}" == "${target}" ]]; then
    return 0
  fi
  who_all="$(who 2>/dev/null | awk '{print $1}' | tr -d '\r')" || true
  if [[ -n "${who_all}" ]] && grep -Fxq -- "${target}" <<<"${who_all}"; then
    return 0
  fi
  return 1
}

pw_state() {   # P / L / NP / 未知
  local s
  s="$(passwd -S "$1" 2>/dev/null | awk '{print $2}')" || true
  printf '%s' "${s:-未知}"
}

sudo_state() {   # yes / no / unknown —— 用有效权限查询，不用文件存在性推断
  local u="$1" out rc=0
  command -v sudo >/dev/null 2>&1 || { printf 'unknown'; return 0; }
  out="$(LC_ALL=C sudo -l -U "${u}" 2>&1)" || rc=$?
  if [[ "${rc}" -ne 0 ]]; then
    if grep -q 'may not run sudo' <<<"${out}"; then printf 'no'; return 0; fi
    printf 'unknown'; return 0
  fi
  if grep -qE '^[[:space:]]+\(.*\)[[:space:]]+.*NOPASSWD:' <<<"${out}"; then
    printf 'yes'
  else
    printf 'no'
  fi
}

user_ak_path() {   # user_ak_path <用户>：authorized_keys 路径；账号不存在或无主目录时输出空
  local u="$1" h
  [[ -n "${u}" ]] || { printf ''; return 0; }
  user_exists "${u}" || { printf ''; return 0; }
  h="$(user_home "${u}")" || true
  [[ -n "${h}" && -d "${h}" ]] || { printf ''; return 0; }
  printf '%s/.ssh/authorized_keys' "${h}"
}

user_ak_count() {   # user_ak_count <用户>：authorized_keys 中的有效公钥行数
  local ak n
  ak="$(user_ak_path "$1")"
  [[ -n "${ak}" && -f "${ak}" ]] || { printf '0'; return 0; }
  n="$(grep -cE '^(ssh|ecdsa)-' "${ak}" || true)"
  printf '%s' "${n:-0}"
}

ak_path()  { user_ak_path "${ADMIN_USER}"; }
ak_count() { user_ak_count "${ADMIN_USER}"; }

ak_write_lines() {   # 用 AK_LINES 原子替换 authorized_keys（保留属主与 700/600 权限）
  local u="${ADMIN_USER}" h gid ak tmp
  user_exists "${u}" || { die_action "用户 ${u} 不存在，无法写 authorized_keys"; return 1; }
  h="$(user_home "${u}")" || true
  [[ -n "${h}" && -d "${h}" ]] || { die_action "无法解析 ${u} 的主目录"; return 1; }
  gid="$(user_gid "${u}")"
  ak="${h}/.ssh/authorized_keys"
  if ! { mkdir -p "${h}/.ssh" && chmod 700 "${h}/.ssh"; }; then
    die_action "无法准备 ${h}/.ssh（检查目录属主与权限）"
    return 1
  fi
  tmp="${ak}.tmp.$$"
  AK_TMP="${tmp}"
  if ! install -m 600 -o "${u}" -g "${gid}" /dev/null "${tmp}"; then
    rm -f -- "${tmp}"
    AK_TMP=""
    die_action "无法在 ${h}/.ssh 创建临时文件（检查属主与权限）"
    return 1
  fi
  if (( ${#AK_LINES[@]} > 0 )); then
    if ! printf '%s\n' "${AK_LINES[@]}" > "${tmp}"; then
      rm -f -- "${tmp}"
      AK_TMP=""
      die_action "写入临时公钥文件失败"
      return 1
    fi
  fi
  if ! { chown "${u}:${gid}" "${tmp}" && chmod 600 "${tmp}" && mv -f "${tmp}" "${ak}"; }; then
    rm -f -- "${tmp}"
    AK_TMP=""
    die_action "替换 ${ak} 失败（临时文件已清理）"
    return 1
  fi
  AK_TMP=""        # 已落位，EXIT trap 不再清理
  chown "${u}:${gid}" "${h}/.ssh" "${ak}" 2>/dev/null || true
  chmod 700 "${h}/.ssh"
  chmod 600 "${ak}"
  return 0
}

# ============ 状态探测：fail2ban ============
f2b_installed() { command -v fail2ban-client >/dev/null 2>&1; }

jail_val() {   # 从 jail.local 的 [sshd] 段读键值；文件或键缺失输出空串
  # 不用 `awk ... exit` / `| head -1`：上游收 SIGPIPE（141）在 pipefail 下会让赋值失败
  local v=""
  if [[ -f "${JAIL}" ]]; then
    v="$(awk -v k="${1}" '
      /^[[:space:]]*\[/ {
        sec = $0
        gsub(/^[[:space:]]+|[[:space:]]+$/, "", sec)
        in_sec = (sec == "[sshd]")
        next
      }
      in_sec && $0 ~ /^[[:space:]]*[^#;[:space:]]+[[:space:]]*=/ {
        pos = index($0, "=")
        key = substr($0, 1, pos - 1)
        val = substr($0, pos + 1)
        gsub(/^[[:space:]]+|[[:space:]]+$/, "", key)
        gsub(/^[[:space:]]+|[[:space:]]+$/, "", val)
        if (key == k) v = val
      }
      END { print v }
    ' "${JAIL}" | tr -d '\r')" || true
  fi
  printf '%s' "${v}"
}

f2b_status_raw() {   # `fail2ban-client status sshd` 原始输出；未就绪输出空串
  local out
  out="$(fail2ban-client status sshd 2>/dev/null)" || true
  printf '%s' "${out}"
}

f2b_param() {   # f2b_param <键> <默认值>：jail.local 有值优先，否则用默认
  local v
  v="$(jail_val "$1")"
  if [[ -n "${v}" ]]; then printf '%s' "${v}"; else printf '%s' "$2"; fi
}

f2b_ignoreip_tokens() {   # 从 jail.local [sshd] 提取 ignoreip 条目（每行一个）
  local raw tok
  raw="$(jail_val ignoreip)"
  raw="${raw//,/ }"
  for tok in ${raw}; do
    [[ -n "${tok}" ]] && printf '%s\n' "${tok}"
  done
}

# ============ 状态探测：其他 ============
swap_active() { [[ -n "$(swapon --show 2>/dev/null)" ]]; }
swap_summary() {
  local s
  s="$(LC_ALL=C free -h 2>/dev/null | awk '/^Swap:/{print $2}')" || true
  if [[ -z "${s}" || "${s}" == "0B" || "${s}" == "0" ]]; then printf '未启用'; else printf '%s' "${s}"; fi
}
swappiness_now() {
  local v
  v="$(sysctl -n vm.swappiness 2>/dev/null | tr -d '\r')" || true
  printf '%s' "${v:-未知}"
}
bbr_cc() {
  local v
  v="$(sysctl -n net.ipv4.tcp_congestion_control 2>/dev/null | tr -d '\r')" || true
  printf '%s' "${v:-未知}"
}
bbr_qdisc() {
  local v
  v="$(sysctl -n net.core.default_qdisc 2>/dev/null | tr -d '\r')" || true
  printf '%s' "${v:-未知}"
}
gai_ipv4_preferred() {
  [[ -f "${GAI_CONF}" ]] || return 1
  awk '
    {
      line = $0
      sub(/#.*/, "", line)
      n = split(line, f, /[[:space:]]+/)
      idx = 1
      while (idx <= n && f[idx] == "") idx++
      if (n - idx + 1 >= 3 && f[idx] == "precedence" && f[idx+1] == "::ffff:0:0/96" && f[idx+2] == "100") {
        found = 1
      }
    }
    END { exit !found }
  ' "${GAI_CONF}" 2>/dev/null
}
gai_state() {
  if gai_ipv4_preferred; then
    printf 'IPv4 优先'
  else
    printf 'IPv6 优先（系统默认）'
  fi
}
systemd_present() {
  [[ -d /run/systemd/system ]] && return 0
  [[ "$(ps -p 1 -o comm= 2>/dev/null || true)" == "systemd" ]]
}
ua_enabled() {
  [[ -f "${UA_FILE}" ]] || return 1
  grep -qE '^[[:space:]]*APT::Periodic::Update-Package-Lists "[1-9]' "${UA_FILE}" || return 1
  grep -qE '^[[:space:]]*APT::Periodic::Unattended-Upgrade "[1-9]' "${UA_FILE}" || return 1
  return 0
}
ua_state() { if ua_enabled; then printf '已启用'; else printf '未启用'; fi; }
ntp_active() {
  local out
  out="$(LC_ALL=C timedatectl 2>/dev/null)" || true
  grep -q 'NTP service: active' <<<"${out}"
}
ntp_detect_service() {
  local svc
  command -v systemctl >/dev/null 2>&1 || return 0
  for svc in chrony chronyd ntpsec ntp systemd-timesyncd; do
    if systemctl is-active --quiet "${svc}" 2>/dev/null \
       || systemctl is-enabled "${svc}" >/dev/null 2>&1 \
       || systemctl cat "${svc}" >/dev/null 2>&1; then
      printf '%s' "${svc}"
      return 0
    fi
  done
  return 0
}
journald_limit_val() {
  local v=""
  [[ -f "${JOURNALD_LIMIT_CONF}" ]] || { printf ''; return 0; }
  v="$(awk '
    /^[[:space:]]*\[/ {
      sec = $0
      gsub(/^[[:space:]]+|[[:space:]]+$/, "", sec)
      in_sec = (sec == "[Journal]")
      next
    }
    in_sec && $0 ~ /^[[:space:]]*[^#;[:space:]]+[[:space:]]*=/ {
      pos = index($0, "=")
      key = substr($0, 1, pos - 1)
      val = substr($0, pos + 1)
      gsub(/^[[:space:]]+|[[:space:]]+$/, "", key)
      gsub(/^[[:space:]]+|[[:space:]]+$/, "", val)
      if (key == "SystemMaxUse") v = val
    }
    END { print v }
  ' "${JOURNALD_LIMIT_CONF}" 2>/dev/null | tr -d '\r')" || true
  printf '%s' "${v}"
}
journald_disk_usage() {
  local out="" u=""
  if ! command -v journalctl >/dev/null 2>&1 || ! systemd_present; then
    printf '不可用'
    return 0
  fi
  out="$(LC_ALL=C journalctl --disk-usage 2>/dev/null)" || true
  out="${out//$'\r'/}"
  [[ -n "${out}" ]] || { printf '不可用'; return 0; }
  u="$(awk '{for(i=1;i<=NF;i++) if($i=="up" && i<NF && u=="") u=$(i+1)} END{print u}' <<<"${out}")" || true
  printf '%s' "${u:-${out%%$'\n'*}}"
}
cur_tz() {
  local out
  out="$(timedatectl show -p Timezone --value 2>/dev/null)" || true
  printf '%s' "${out:-未知}"
}
timezone_valid() {   # timezone_valid <时区>：只接受 timedatectl 声明的时区
  local zones
  [[ -n "$1" ]] || return 1
  zones="$(timedatectl list-timezones 2>/dev/null)" || return 1
  grep -Fxq -- "$1" <<<"${zones}"
}

pkg_installed() {
  local st
  st="$(dpkg-query -W -f='${Status}' "$1" 2>/dev/null)" || true
  [[ "${st}" == *"install ok installed"* ]]
}
missing_pkgs() {   # 输出未安装的包名（空格分隔，单次 dpkg-query 批量查询）
  local out pkg st p
  local -A installed=()
  (( $# > 0 )) || return 0
  out="$(dpkg-query -W -f='${Package}\t${Status}\n' "$@" 2>/dev/null || true)"
  while IFS=$'\t' read -r pkg st; do
    [[ -n "${pkg}" ]] || continue
    [[ "${st}" == *"install ok installed"* ]] && installed["${pkg}"]=1
  done <<< "${out}"
  for p in "$@"; do
    [[ -n "${installed[${p}]:-}" ]] || printf '%s ' "${p}"
  done
}
apt_pending_count() {
  local out n
  out="$(DEBIAN_FRONTEND=noninteractive apt-get -s full-upgrade 2>/dev/null)" || true
  n="$(grep -cE '^(Inst|Remv) ' <<<"${out}" || true)"
  printf '%s' "${n:-0}"
}

# ============ 状态探测：Docker ============
docker_state() {
  local ver="" svc=""
  if ! command -v docker >/dev/null 2>&1; then
    printf '未安装'
    return 0
  fi
  ver="$(docker --version 2>/dev/null | tr -d '\r')" || true
  ver="$(sed -n 's/^Docker version \([^,]*\).*/\1/p' <<<"${ver}" || true)"
  ver="${ver%%$'\n'*}"
  if command -v systemctl >/dev/null 2>&1 && systemd_present; then
    svc="$(systemctl is-active docker 2>/dev/null | tr -d '\r')" || true
    svc="${svc%%$'\n'*}"
    if [[ "${svc}" == "active" ]]; then
      printf '已安装（%s，运行中）' "${ver:-版本未知}"
    elif [[ -n "${svc}" ]]; then
      printf '已安装（%s，%s）' "${ver:-版本未知}" "${svc}"
    else
      printf '已安装（%s，状态未知）' "${ver:-版本未知}"
    fi
  else
    if docker info >/dev/null 2>&1; then
      printf '已安装（%s，运行中）' "${ver:-版本未知}"
    else
      printf '已安装（%s，非 systemd/未运行）' "${ver:-版本未知}"
    fi
  fi
}

# ============ 状态探测：本机只读概览 ============
OS_RELEASE_FILE="${OS_RELEASE_FILE:-/etc/os-release}"
PROC_CPUINFO="${PROC_CPUINFO:-/proc/cpuinfo}"
PROC_LOADAVG="${PROC_LOADAVG:-/proc/loadavg}"
PROC_UPTIME="${PROC_UPTIME:-/proc/uptime}"
PROC_NET_DEV="${PROC_NET_DEV:-/proc/net/dev}"

sys_hostname() {
  local h=""
  if command -v hostname >/dev/null 2>&1; then
    h="$(hostname 2>/dev/null | tr -d '\r')" || true
  elif [[ -r /proc/sys/kernel/hostname ]]; then
    read -r h < /proc/sys/kernel/hostname 2>/dev/null || true
    h="${h%$'\r'}"
  fi
  printf '%s' "${h:-不可用}"
}

sys_os_pretty() {
  local v=""
  if [[ -r "${OS_RELEASE_FILE}" ]]; then
    v="$(awk '/^PRETTY_NAME=/{sub(/^PRETTY_NAME=/,""); gsub(/^"|"$/,""); v=$0} END{print v}' "${OS_RELEASE_FILE}" 2>/dev/null | tr -d '\r')" || true
  fi
  printf '%s' "${v:-不可用}"
}

sys_kernel() {
  local v=""
  if command -v uname >/dev/null 2>&1; then
    v="$(uname -r 2>/dev/null | tr -d '\r')" || true
  fi
  printf '%s' "${v:-不可用}"
}

sys_arch() {
  local v=""
  if command -v uname >/dev/null 2>&1; then
    v="$(uname -m 2>/dev/null | tr -d '\r')" || true
  fi
  printf '%s' "${v:-不可用}"
}

sys_cpu_model() {
  local m=""
  if [[ -r "${PROC_CPUINFO}" ]]; then
    m="$(awk -F':[[:space:]]*' '/^(model name|Model|Processor)[[:space:]]*:/{if(!m) m=$2} END{print m}' "${PROC_CPUINFO}" 2>/dev/null | tr -d '\r')" || true
  fi
  printf '%s' "${m:-不可用}"
}

sys_cpu_cores() {
  local c=""
  if command -v nproc >/dev/null 2>&1; then
    c="$(nproc 2>/dev/null | tr -d '\r')" || true
  fi
  if [[ -z "${c}" && -r "${PROC_CPUINFO}" ]]; then
    c="$(grep -cE '^processor[[:space:]]*:' "${PROC_CPUINFO}" 2>/dev/null || true)"
    [[ "${c}" == "0" ]] && c=""
  fi
  printf '%s' "${c:-不可用}"
}

sys_loadavg() {
  local l=""
  if [[ -r "${PROC_LOADAVG}" ]]; then
    l="$(awk 'NF>=3 && !done {printf "%s, %s, %s (1/5/15m)", $1, $2, $3; done=1}' "${PROC_LOADAVG}" 2>/dev/null | tr -d '\r')" || true
  fi
  printf '%s' "${l:-不可用}"
}

sys_uptime() {
  local raw="" sec d h m
  [[ -r "${PROC_UPTIME}" ]] || { printf '不可用'; return 0; }
  read -r raw _ < "${PROC_UPTIME}" 2>/dev/null || true
  raw="${raw%$'\r'}"
  sec="${raw%%.*}"
  [[ "${sec}" =~ ^[0-9]+$ ]] || { printf '不可用'; return 0; }
  d=$(( sec / 86400 ))
  h=$(( (sec % 86400) / 3600 ))
  m=$(( (sec % 3600) / 60 ))
  if (( d > 0 )); then
    printf '%d 天 %d 小时 %d 分钟' "${d}" "${h}" "${m}"
  elif (( h > 0 )); then
    printf '%d 小时 %d 分钟' "${h}" "${m}"
  else
    printf '%d 分钟' "${m}"
  fi
}

sys_mem_summary() {
  local out line=""
  command -v free >/dev/null 2>&1 || { printf '不可用'; return 0; }
  out="$(LC_ALL=C free -m 2>/dev/null)" || true
  line="$(awk '/^Mem:/{
    if (NF >= 7) printf "总计 %s MiB / 已用 %s MiB / 可用 %s MiB", $2, $3, $7;
    else if (NF >= 4) printf "总计 %s MiB / 已用 %s MiB / 空闲 %s MiB", $2, $3, $4;
  }' <<<"${out}" | tr -d '\r')" || true
  printf '%s' "${line:-不可用}"
}

sys_swap_mem_summary() {
  local out line=""
  command -v free >/dev/null 2>&1 || { printf '不可用'; return 0; }
  out="$(LC_ALL=C free -m 2>/dev/null)" || true
  line="$(awk '/^Swap:/{
    if ($2+0 == 0) printf "未启用 (0 MiB)";
    else printf "总计 %s MiB / 已用 %s MiB / 空闲 %s MiB", $2, $3, $4;
  }' <<<"${out}" | tr -d '\r')" || true
  printf '%s' "${line:-不可用}"
}

sys_disk_usage() {
  local out lines=""
  command -v df >/dev/null 2>&1 || { printf '不可用'; return 0; }
  out="$(LC_ALL=C df -h 2>/dev/null)" || true
  lines="$(awk '
    NR == 1 { next }
    NF == 1 { prev = $1; next }
    {
      if (prev != "") {
        fs = prev; sz = $1; used = $2; pct = $4; mnt = $5; prev = ""
      } else {
        fs = $1; sz = $2; used = $3; pct = $5; mnt = $6
      }
      if (mnt == "/" || (fs !~ /^(tmpfs|devtmpfs|udev|efivarfs|squashfs|cgmfs|cgroup)/ && mnt !~ /^\/(dev|proc|sys|run)(\/|$)/)) {
        if (sz != "" && pct != "" && mnt != "") {
          printf "%-20s %s / %s (%s) -> %s\n", fs, used, sz, pct, mnt
        }
      }
    }
  ' <<<"${out}" | tr -d '\r')" || true
  printf '%s' "${lines:-不可用}"
}

sys_net_addrs() {
  local out lines=""
  command -v ip >/dev/null 2>&1 || { printf '不可用'; return 0; }
  out="$(LC_ALL=C ip -br addr 2>/dev/null)" || true
  lines="$(awk '$1 != "lo" && NF >= 2 {print}' <<<"${out}" | tr -d '\r')" || true
  if [[ -n "${lines}" ]]; then
    printf '%s' "${lines}"
  elif [[ -n "${out}" ]]; then
    printf '%s' "${out}"
  else
    printf '不可用'
  fi
}

sys_net_traffic() {
  local lines=""
  [[ -r "${PROC_NET_DEV}" ]] || { printf '不可用'; return 0; }
  lines="$(awk '
    function human(b,   u, i) {
      split("B KiB MiB GiB TiB", u, " ")
      i = 1
      while (b >= 1024 && i < 5) { b /= 1024; i++ }
      if (i == 1) return sprintf("%d %s", b, u[i])
      return sprintf("%.2f %s", b, u[i])
    }
    NR > 2 {
      sub(/:/, " ", $0)
      if ($1 == "" || $1 == "lo" || NF < 10) next
      printf "%-12s 收 %s / 发 %s\n", $1, human($2+0), human($10+0)
    }
  ' "${PROC_NET_DEV}" 2>/dev/null | tr -d '\r')" || true
  printf '%s' "${lines:-不可用}"
}

sys_listen_ports() {
  local out=""
  command -v ss >/dev/null 2>&1 || { printf '不可用'; return 0; }
  out="$(LC_ALL=C ss -tulnp 2>/dev/null | tr -d '\r')" || true
  printf '%s' "${out:-不可用}"
}

# ============ 状态探测：只读排障（菜单 9） ============
CRON_D_DIR="${CRON_D_DIR:-/etc/cron.d}"

diag_failed_units() {
  local out="" rc=0
  if ! command -v systemctl >/dev/null 2>&1 || ! systemd_present; then
    printf '不可用（未检测到运行中的 systemd）'
    return 0
  fi
  out="$(LC_ALL=C systemctl --failed --no-pager 2>/dev/null)" || rc=$?
  out="${out//$'\r'/}"
  if (( rc != 0 )) && [[ -z "${out}" ]]; then
    printf '不可用（systemctl --failed 查询失败）'
    return 0
  fi
  if [[ -z "${out}" || "${out}" == *"0 loaded units listed"* ]]; then
    printf '无失败单元'
    return 0
  fi
  printf '%s' "${out}"
}

diag_key_services() {
  local svc st en line lines="" sock_st
  if ! command -v systemctl >/dev/null 2>&1 || ! systemd_present; then
    printf '不可用（未检测到运行中的 systemd）'
    return 0
  fi
  local -a svcs=(ssh ufw fail2ban unattended-upgrades cron)
  sock_st="$(LC_ALL=C systemctl is-active ssh.socket 2>/dev/null)" || true
  sock_st="${sock_st//$'\r'/}"
  if [[ "${sock_st%%$'\n'*}" == "active" ]]; then
    svcs=(ssh ssh.socket ufw fail2ban unattended-upgrades cron)
  fi
  for svc in "${svcs[@]}"; do
    st="$(LC_ALL=C systemctl is-active "${svc}" 2>/dev/null)" || true
    en="$(LC_ALL=C systemctl is-enabled "${svc}" 2>/dev/null)" || true
    st="${st//$'\r'/}"; st="${st%%$'\n'*}"
    en="${en//$'\r'/}"; en="${en%%$'\n'*}"
    printf -v line '%-20s active=%-10s enabled=%s' "${svc}" "${st:-未知}" "${en:-未知}"
    lines+="${line}"$'\n'
  done
  printf '%s' "${lines%$'\n'}"
}

diag_last_logins() {
  local out="" lines=""
  if ! command -v last >/dev/null 2>&1; then
    printf '不可用（缺少 last 命令）'
    return 0
  fi
  out="$(LC_ALL=C last -n 10 2>/dev/null)" || true
  out="${out//$'\r'/}"
  lines="$(grep -vE '^(wtmp begins|[[:space:]]*$)' <<<"${out}" || true)"
  if [[ -z "${lines}" ]]; then
    printf '无近期登录记录'
    return 0
  fi
  printf '%s' "${lines}"
}

diag_lastb_failures() {
  local out="" lines=""
  if ! command -v lastb >/dev/null 2>&1; then
    printf '不可用（缺少 lastb 命令）'
    return 0
  fi
  out="$(LC_ALL=C lastb -n 10 2>/dev/null)" || true
  out="${out//$'\r'/}"
  lines="$(grep -vE '^(btmp begins|[[:space:]]*$)' <<<"${out}" || true)"
  if [[ -z "${lines}" ]]; then
    printf '无失败登录记录（或 /var/log/btmp 不可用）'
    return 0
  fi
  printf '%s' "${lines}"
}

diag_ssh_auth_journal() {
  local raw="" matched=""
  if ! command -v journalctl >/dev/null 2>&1 || ! systemd_present; then
    printf '不可用（未检测到运行中的 systemd 或 journalctl）'
    return 0
  fi
  raw="$(LC_ALL=C journalctl -u ssh -u sshd -n 200 --no-pager 2>/dev/null)" || true
  raw="${raw//$'\r'/}"
  if [[ -z "${raw}" ]]; then
    printf '无 SSH 服务日志记录'
    return 0
  fi
  matched="$(grep -iE 'Failed password|Invalid user|Connection closed by authenticating user|Disconnected from authenticating user|maximum authentication attempts|authentication failure' <<<"${raw}" | tail -n 15 || true)"
  if [[ -z "${matched}" ]]; then
    printf '近期无 SSH 认证失败日志'
    return 0
  fi
  printf '%s' "${matched}"
}

diag_du_top() {
  local target="$1" raw="" sorted="" top=""
  if ! command -v du >/dev/null 2>&1; then
    printf '不可用（缺少 du 命令）'
    return 0
  fi
  raw="$(LC_ALL=C du -x -h -d 1 "${target}" 2>/dev/null)" || true
  raw="${raw//$'\r'/}"
  if [[ -z "${raw}" ]]; then
    printf '无统计结果（%s）' "${target}"
    return 0
  fi
  sorted="$(LC_ALL=C sort -hr <<<"${raw}" 2>/dev/null)" || sorted="${raw}"
  top="$(awk 'NR <= 20 { print }' <<<"${sorted}")" || true
  printf '%s' "${top:-无统计结果}"
}

diag_timers() {
  local out=""
  if ! command -v systemctl >/dev/null 2>&1 || ! systemd_present; then
    printf '不可用（未检测到运行中的 systemd）'
    return 0
  fi
  out="$(LC_ALL=C systemctl list-timers --all --no-pager 2>/dev/null)" || true
  out="${out//$'\r'/}"
  if [[ -z "${out}" ]]; then
    printf '无 systemd timer 记录'
    return 0
  fi
  printf '%s' "${out}"
}

diag_user_crontab() {
  local u="$1" out="" rc=0 active=""
  if ! command -v crontab >/dev/null 2>&1; then
    printf '不可用（缺少 crontab 命令）'
    return 0
  fi
  out="$(LC_ALL=C crontab -u "${u}" -l 2>&1)" || rc=$?
  out="${out//$'\r'/}"
  if (( rc != 0 )); then
    if [[ "${out}" == *"no crontab for"* ]]; then
      printf '无 crontab 条目'
    else
      printf '不可用或无权限（%s）' "${out:-exit ${rc}}"
    fi
    return 0
  fi
  active="$(grep -vE '^[[:space:]]*(#|$)' <<<"${out}" || true)"
  if [[ -z "${active}" ]]; then
    printf '无有效任务条目（仅注释或空行）'
    return 0
  fi
  printf '%s' "${active}"
}

diag_cron_d() {
  local files="" f active out=""
  if [[ ! -d "${CRON_D_DIR}" ]]; then
    printf '目录不存在（%s）' "${CRON_D_DIR}"
    return 0
  fi
  files="$(find "${CRON_D_DIR}" -maxdepth 1 -type f ! -name '.*' 2>/dev/null | LC_ALL=C sort)" || true
  if [[ -z "${files}" ]]; then
    printf '无定时任务文件'
    return 0
  fi
  while IFS= read -r f; do
    [[ -n "${f}" ]] || continue
    active="$(grep -vE '^[[:space:]]*(#|$)' "${f}" 2>/dev/null || true)"
    active="${active//$'\r'/}"
    if [[ -n "${active}" ]]; then
      out+="[$(basename "${f}")]"$'\n'"${active}"$'\n'
    else
      out+="[$(basename "${f}")] （无有效任务行）"$'\n'
    fi
  done <<< "${files}"
  printf '%s' "${out%$'\n'}"
}

diag_top_mem() {
  local out=""
  command -v ps >/dev/null 2>&1 || { printf '不可用（缺少 ps 命令）'; return 0; }
  out="$(LC_ALL=C ps -eo pid,user,%mem,%cpu,rss,comm --sort=-%mem 2>/dev/null)" || true
  out="${out//$'\r'/}"
  if [[ -z "${out}" ]]; then
    out="$(LC_ALL=C ps -eo pid,user,%mem,%cpu,comm 2>/dev/null)" || true
    out="${out//$'\r'/}"
  fi
  if [[ -z "${out}" ]]; then
    out="$(LC_ALL=C ps aux 2>/dev/null)" || true
    out="${out//$'\r'/}"
  fi
  if [[ -z "${out}" ]]; then
    printf '不可用（ps 查询失败或无输出）'
    return 0
  fi
  awk 'NR <= 11 { print }' <<<"${out}"
}

diag_top_cpu() {
  local out=""
  command -v ps >/dev/null 2>&1 || { printf '不可用（缺少 ps 命令）'; return 0; }
  out="$(LC_ALL=C ps -eo pid,user,%cpu,%mem,time,comm --sort=-%cpu 2>/dev/null)" || true
  out="${out//$'\r'/}"
  if [[ -z "${out}" ]]; then
    out="$(LC_ALL=C ps -eo pid,user,%cpu,%mem,comm 2>/dev/null)" || true
    out="${out//$'\r'/}"
  fi
  if [[ -z "${out}" ]]; then
    out="$(LC_ALL=C ps aux 2>/dev/null)" || true
    out="${out//$'\r'/}"
  fi
  if [[ -z "${out}" ]]; then
    printf '不可用（ps 查询失败或无输出）'
    return 0
  fi
  awk 'NR <= 11 { print }' <<<"${out}"
}

diag_oom_events() {
  local raw="" matched="" rc=0
  if command -v journalctl >/dev/null 2>&1 && systemd_present; then
    raw="$(LC_ALL=C journalctl -k -n 500 --no-pager 2>/dev/null)" || rc=$?
    raw="${raw//$'\r'/}"
    if (( rc == 0 )) && [[ -n "${raw}" ]]; then
      matched="$(grep -iE 'Out of memory|Killed process|oom-killer|invoked oom-killer|oom_reaper' <<<"${raw}" || true)"
      if [[ -n "${matched}" ]]; then
        awk '{a[NR]=$0} END{s=NR-19; if(s<1) s=1; for(i=s;i<=NR;i++) print a[i]}' <<<"${matched}"
      else
        printf '近期无 OOM Killer 记录（来源：journalctl -k）'
      fi
      return 0
    fi
  fi
  if command -v dmesg >/dev/null 2>&1; then
    rc=0
    raw="$(LC_ALL=C dmesg -T 2>/dev/null)" || rc=$?
    if (( rc != 0 )) || [[ -z "${raw}" ]]; then
      rc=0
      raw="$(LC_ALL=C dmesg 2>/dev/null)" || rc=$?
    fi
    raw="${raw//$'\r'/}"
    if (( rc != 0 )) && [[ -z "${raw}" ]]; then
      printf '不可用（dmesg 无权限或查询失败）'
      return 0
    fi
    if [[ -z "${raw}" ]]; then
      printf '无内核环形缓冲区记录（来源：dmesg）'
      return 0
    fi
    matched="$(grep -iE 'Out of memory|Killed process|oom-killer|invoked oom-killer|oom_reaper' <<<"${raw}" || true)"
    if [[ -n "${matched}" ]]; then
      awk '{a[NR]=$0} END{s=NR-19; if(s<1) s=1; for(i=s;i<=NR;i++) print a[i]}' <<<"${matched}"
    else
      printf '近期无 OOM Killer 记录（来源：dmesg）'
    fi
    return 0
  fi
  printf '不可用（缺少 journalctl 与 dmesg）'
  return 0
}

# ============ 状态探测：只读备份中心（菜单 9） ============
HOSTS_FILE="${HOSTS_FILE:-/etc/hosts}"
HOSTNAME_FILE="${HOSTNAME_FILE:-/etc/hostname}"
LOCALTIME_FILE="${LOCALTIME_FILE:-/etc/localtime}"
JOURNALD_LIMIT_CONF="${JOURNALD_LIMIT_CONF:-/etc/systemd/journald.conf.d/99-limit.conf}"

hosts_has_hostname() {
  local h="${1:-}"
  [[ -n "${h}" && "${h}" != "不可用" && -r "${HOSTS_FILE}" ]] || return 1
  awk -v target="${h}" '
    {
      sub(/\r$/, "")
      sub(/#.*$/, "")
      if ($0 ~ /^[[:space:]]*$/) next
      if ($1 !~ /^(127\.[0-9]+\.[0-9]+\.[0-9]+|::1)$/) next
      for (i = 2; i <= NF; i++) {
        if ($i == target) { found = 1; exit 0 }
      }
    }
    END { exit (found ? 0 : 1) }
  ' "${HOSTS_FILE}" 2>/dev/null
}

bk_list_dirs() {
  local d name
  local -a valid=()
  [[ -d "${BK_ROOT}" ]] || return 0
  while IFS= read -r d; do
    [[ -n "${d}" ]] || continue
    name="$(basename "${d}")"
    [[ "${name}" =~ ^[0-9]{8}-[0-9]{6}$ ]] || continue
    valid+=("${d}")
  done < <(find "${BK_ROOT}" -mindepth 1 -maxdepth 1 -type d 2>/dev/null || true)
  (( ${#valid[@]} > 0 )) || return 0
  printf '%s\n' "${valid[@]}" | LC_ALL=C sort -r
}

bk_list_files() {
  local dir="$1"
  [[ -d "${dir}" ]] || return 0
  find "${dir}" -mindepth 1 -maxdepth 1 \( -type f -o -type l \) 2>/dev/null | LC_ALL=C sort || true
}

bk_target_path() {
  local bak_file="$1" base
  base="$(basename "${bak_file}")"
  case "${base}" in
    01-hardening.conf) printf '%s' "${HARD}" ;;
    sshd_config)       printf '%s' "${SSHD_CFG}" ;;
    jail.local)        printf '%s' "${JAIL}" ;;
    20auto-upgrades)   printf '%s' "${UA_FILE}" ;;
    fstab|fstab.[0-9]*) printf '%s' "${SWAP_FSTAB:-/etc/fstab}" ;;
    99-swappiness.conf) printf '%s' "${SWAP_SYSCTL_CONF:-/etc/sysctl.d/99-swappiness.conf}" ;;
    gai.conf)          printf '%s' "${GAI_CONF:-/etc/gai.conf}" ;;
    localtime)         printf '%s' "${LOCALTIME_FILE:-/etc/localtime}" ;;
    hosts)             printf '%s' "${HOSTS_FILE:-/etc/hosts}" ;;
    99-limit.conf)     printf '%s' "${JOURNALD_LIMIT_CONF:-/etc/systemd/journald.conf.d/99-limit.conf}" ;;
    authorized_keys)   printf '' ;;
    *)
      if [[ -e "${SUDOERS_D_DIR}/${base}" ]] || { v_user "${base}" >/dev/null 2>&1 && grep -qE 'NOPASSWD:|ALL=\(ALL\)' "${bak_file}" 2>/dev/null; }; then
        printf '%s/%s' "${SUDOERS_D_DIR}" "${base}"
      else
        printf ''
      fi
      ;;
  esac
}

# ============ 交互原语（显示层） ============
# 显示宽度写入全局 DW：CJK/全角按 2 列，不依赖 wc 或 locale 子进程
_disp_w() {
  local s="$1" i=0 w=0 c n
  while (( i < ${#s} )); do
    c="${s:i:1}"
    printf -v n '%d' "'${c}"
    (( n < 0 )) && n=$(( n + 256 ))
    if (( n < 128 )); then
      w=$((w+1)); i=$((i+1))
    elif (( n <= 255 )); then
      # C locale：按 UTF-8 字节序列长度推进，宽字符仍按 2 列
      if (( n >= 240 )); then w=$((w+2)); i=$((i+4))
      elif (( n >= 224 )); then w=$((w+2)); i=$((i+3))
      elif (( n >= 192 )); then w=$((w+1)); i=$((i+2))
      else w=$((w+1)); i=$((i+1)); fi
    else
      if (( (n>=0x1100&&n<=0x115F) || (n>=0x2E80&&n<=0xA4CF) || (n>=0xAC00&&n<=0xD7A3) \
             || (n>=0xF900&&n<=0xFAFF) || (n>=0xFE30&&n<=0xFE6F) || (n>=0xFF00&&n<=0xFF60) \
             || (n>=0xFFE0&&n<=0xFFE6) )); then w=$((w+2)); else w=$((w+1)); fi
      i=$((i+1))
    fi
  done
  DW="${w}"
}

