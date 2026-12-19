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
_ipv6_groups_ok() {
  local has_v4=0 g
  local -a parts=("$@")
  if (( ${#parts[@]} > 0 )) && [[ "${parts[-1]}" == *.* ]]; then
    v_ipv4 "${parts[-1]}" || return 1
    unset 'parts[-1]'
    has_v4=1
  fi
  for g in "${parts[@]}"; do
    [[ "${g}" =~ ^[0-9A-Fa-f]{1,4}$ ]] || return 1
  done
  _IPV6_CNT=$(( ${#parts[@]} + (has_v4 ? 2 : 0) ))
}
v_ipv6() {
  local ip="$1" left right _IPV6_CNT=0
  local -a lparts=() rparts=() all_parts=()
  [[ -n "${ip}" && "${ip}" == *:* && "${ip}" =~ ^[0-9A-Fa-f:.]+$ && "${ip}" != *:::* ]] || return 1
  [[ "${ip}" == :* && "${ip}" != ::* ]] && return 1
  [[ "${ip}" == *: && "${ip}" != *:: ]] && return 1
  if [[ "${ip}" == *::* ]]; then
    left="${ip%%::*}"; right="${ip#*::}"
    [[ "${right}" != *::* && "${left}" != *.* ]] || return 1
    [[ -n "${left}" ]]  && IFS=: read -r -a lparts <<< "${left}"
    [[ -n "${right}" ]] && IFS=: read -r -a rparts <<< "${right}"
    _ipv6_groups_ok "${lparts[@]}" "${rparts[@]}" || return 1
    (( _IPV6_CNT <= 7 ))
  else
    IFS=: read -r -a all_parts <<< "${ip}"
    _ipv6_groups_ok "${all_parts[@]}" || return 1
    (( _IPV6_CNT == 8 ))
  fi
}
v_ip() {
  local ip="$1"
  if v_ipv4 "${ip}" || v_ipv6 "${ip}"; then
    return 0
  fi
  printf 'IP 格式不合法（须为有效 IPv4 如 1.2.3.4 或 IPv6 如 2001:db8::1）\n' >&2
  return 1
}
v_ip_opt() { [[ -z "$1" ]] && return 0; v_ip "$1"; }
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
v_ufw_comment_opt() {
  local c="$1"
  [[ -z "${c}" ]] && return 0
  (( ${#c} <= 64 )) || { printf '备注长度不能超过 64 个字符\n' >&2; return 1; }
  if [[ "${c}" == *"'"* || "${c}" == *'"'* || "${c}" == *'\'* || "${c}" == *[[:cntrl:]]* ]]; then
    printf '备注禁止包含引号、反斜杠或控制字符\n' >&2
    return 1
  fi
  return 0
}
v_pubkey() {
  local line
  while IFS= read -r line; do
    [[ -n "${line}" ]] || continue
    [[ "${line}" =~ ^(sk-)?(ssh|ecdsa)- ]] || { printf '公钥应以 ssh-、ecdsa-、sk-ssh- 或 sk-ecdsa- 开头：%s\n' "${line:0:40}" >&2; return 1; }
  done <<< "$1"
  return 0
}
v_github_user() {
  local u="$1"
  [[ "${u}" =~ ^[A-Za-z0-9]([A-Za-z0-9-]{0,37}[A-Za-z0-9])?$ && "${u}" != *--* ]] || {
    printf 'GitHub 用户名不合法（1-39 位字母/数字/连字符，首尾为字母或数字，禁止连续 --）\n' >&2
    return 1
  }
  return 0
}
v_github_user_opt() { [[ -z "$1" ]] && return 0; v_github_user "$1"; }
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

sshd_kbd_key() {   # sshd_kbd_key [ssh_eff输出]：按 OpenSSH 版本返回键盘交互认证键名（小写）
  local eff="${1-}"
  if printf '%s\n' "${eff}" | tr -d '\r' | grep -qiE '^kbdinteractiveauthentication[[:space:]]'; then
    printf 'kbdinteractiveauthentication'
  elif printf '%s\n' "${eff}" | tr -d '\r' | grep -qiE '^challengeresponseauthentication[[:space:]]'; then
    printf 'challengeresponseauthentication'
  else
    printf 'kbdinteractiveauthentication'
  fi
}

sshd_kbd_directive() {   # sshd_kbd_directive [ssh_eff输出]：返回 sshd 配置指令名（CamelCase）
  if [[ "$(sshd_kbd_key "${1-}")" == "challengeresponseauthentication" ]]; then
    printf 'ChallengeResponseAuthentication'
  else
    printf 'KbdInteractiveAuthentication'
  fi
}

ip_is_private() {   # ip_is_private <ip>：判断是否为私网/回环/链路本地/CGNAT/ULA 地址（非公网返回 0）
  local ip="${1:-}" low first a b
  [[ -n "${ip}" ]] || return 1
  if v_ipv4 "${ip}" >/dev/null 2>&1; then
    IFS=. read -r a b _ _ <<< "${ip}"
    a=$((10#${a})); b=$((10#${b}))
    (( a == 0 || a == 10 || a == 127 )) && return 0
    (( a == 169 && b == 254 )) && return 0
    (( a == 172 && b >= 16 && b <= 31 )) && return 0
    (( a == 192 && b == 168 )) && return 0
    (( a == 100 && b >= 64 && b <= 127 )) && return 0
    return 1
  fi
  if v_ipv6 "${ip}" >/dev/null 2>&1; then
    low="${ip,,}"
    [[ "${low}" == "::1" || "${low}" == "::" ]] && return 0
    first="${low%%:*}"
    [[ "${first}" =~ ^fe[89ab][0-9a-f]$ ]] && return 0
    [[ "${first}" =~ ^f[cd][0-9a-f]{2}$ ]] && return 0
    return 1
  fi
  return 1
}

detect_connect_host() {   # 纯本地探测 SSH 连接地址（严禁调用外网 API），写入 CONNECT_HOST_DISPLAY / CONNECT_HOST_NOTE
  local ip="" cand="" out=""
  CONNECT_HOST_DISPLAY="<host>"
  CONNECT_HOST_NOTE=""

  if [[ -n "${SSH_CONNECTION:-}" ]]; then
    read -r _ _ cand _ <<< "${SSH_CONNECTION}"
    if v_ip "${cand}" >/dev/null 2>&1; then
      ip="${cand}"
    fi
  fi

  if [[ -z "${ip}" ]] && command -v ip >/dev/null 2>&1; then
    out="$(LC_ALL=C ip -4 route get 1.1.1.1 2>/dev/null | tr -d '\r')" || true
    cand="$(awk '{for(i=1;i<NF;i++) if($i=="src" && !s) s=$(i+1)} END{print s}' <<<"${out}")" || true
    if [[ -n "${cand}" ]] && v_ip "${cand}" >/dev/null 2>&1; then
      ip="${cand}"
    fi
  fi

  if [[ -z "${ip}" ]] && command -v ip >/dev/null 2>&1; then
    out="$(LC_ALL=C ip -o -4 addr show scope global 2>/dev/null | tr -d '\r')" || true
    cand="$(awk '{for(i=1;i<NF;i++) if($i=="inet"){a=$(i+1); sub(/\/.*/,"",a); if(!s) s=a}} END{print s}' <<<"${out}")" || true
    if [[ -n "${cand}" ]] && v_ip "${cand}" >/dev/null 2>&1; then
      ip="${cand}"
    fi
  fi

  if [[ -z "${ip}" ]] && command -v ip >/dev/null 2>&1; then
    out="$(LC_ALL=C ip -6 route get 2606:4700:4700::1111 2>/dev/null | tr -d '\r')" || true
    cand="$(awk '{for(i=1;i<NF;i++) if($i=="src" && !s) s=$(i+1)} END{print s}' <<<"${out}")" || true
    if [[ -n "${cand}" ]] && v_ip "${cand}" >/dev/null 2>&1; then
      ip="${cand}"
    fi
  fi

  if [[ -z "${ip}" ]] && command -v ip >/dev/null 2>&1; then
    out="$(LC_ALL=C ip -o -6 addr show scope global 2>/dev/null | tr -d '\r')" || true
    cand="$(awk '{for(i=1;i<NF;i++) if($i=="inet6"){a=$(i+1); sub(/\/.*/,"",a); if(!s) s=a}} END{print s}' <<<"${out}")" || true
    if [[ -n "${cand}" ]] && v_ip "${cand}" >/dev/null 2>&1; then
      ip="${cand}"
    fi
  fi

  if [[ -z "${ip}" ]]; then
    return 0
  fi
  if ip_is_private "${ip}"; then
    CONNECT_HOST_DISPLAY="<host>"
    CONNECT_HOST_NOTE="检测到本机内网地址 ${ip}，NAT/VPC 机型请将 <host> 替换为云平台公网 IP"
  else
    CONNECT_HOST_DISPLAY="${ip}"
    CONNECT_HOST_NOTE=""
  fi
}

ssh_client_config_snippet() {   # ssh_client_config_snippet <port> <user>：纯本地生成 ~/.ssh/config 片段
  local port="$1" user="${2:-}" alias=""
  [[ -n "${user}" ]] || user="<admin_user>"
  detect_connect_host
  alias="$(sys_hostname)"
  if [[ -z "${alias}" || "${alias}" == "不可用" ]]; then
    alias="my-vps"
  else
    alias="${alias//[^A-Za-z0-9._-]/}"
    [[ -n "${alias}" ]] || alias="my-vps"
  fi
  [[ -n "${CONNECT_HOST_NOTE}" ]] && printf '# 提示：%s\n' "${CONNECT_HOST_NOTE}"
  cat <<EOF
Host ${alias}
  HostName ${CONNECT_HOST_DISPLAY}
  Port ${port}
  User ${user}
  ServerAliveInterval 60
  ServerAliveCountMax 3
  IdentitiesOnly yes
EOF
}

rand_port() { shuf -i 10000-65535 -n 1 2>/dev/null || printf '%s' 54321; }

ss_listen_ports() {   # 监听端口的本地地址列（如 0.0.0.0:2222）
  local out
  out="$(ss -tln 2>/dev/null | awk '{print $4}')" || true
  printf '%s' "${out}"
}

# ============ 状态探测：ufw ============
_ufw_out()           { local out; out="$(LC_ALL=C ufw "$@" 2>/dev/null)" || true; printf '%s' "${out}"; }
fw_status_numbered() { _ufw_out status numbered; }
fw_status_verbose()  { _ufw_out status verbose; }
fw_added()           { _ufw_out show added; }
FW_RAW="" FW_VERB="" FW_ADDED=""
fw_refresh() {
  if ! command -v ufw >/dev/null 2>&1; then FW_RAW=""; FW_VERB=""; FW_ADDED=""; return 0; fi
  FW_RAW="$(fw_status_numbered)"; FW_VERB="$(fw_status_verbose)"
  if [[ "$(fw_state)" == "active" ]]; then FW_ADDED=""; else FW_ADDED="$(fw_added)"; fi
}
fw_first_line() { printf '%s' "${1%%$'\n'*}"; }   # 取首行：代替 `| head -n 1`（head 早退会 SIGPIPE 上游）
_fw_parse_state() {
  command -v ufw >/dev/null 2>&1 || { printf '未安装'; return 0; }
  local s; s="$(sed -n 's/^Status: \(.*\)$/\1/p' <<<"$1")"
  fw_first_line "${s:-未知}"
}
fw_state_quick() { _fw_parse_state "$(_ufw_out status)"; }
fw_state()       { _fw_parse_state "${FW_RAW}"; }
_fw_default_dir() {
  local s; s="$(sed -n "s/^$1/\\1/p" <<<"${FW_VERB}")"
  fw_first_line "${s:-未知}"
}
fw_default_in()  { _fw_default_dir 'Default: \([a-z]*\) (incoming).*'; }
fw_default_out() { _fw_default_dir 'Default: [a-z]* (incoming), \([a-z]*\) (outgoing).*'; }
fw_rule_count()  { local n; n="$(grep -cE '^\[[[:space:]]*[0-9]+\]' <<<"${FW_RAW}" || true)"; printf '%s' "${n:-0}"; }
fw_has_rule() {   # fw_has_rule <端口/协议>：ufw 启用时读 verbose，未启用时读 show added（调用前需 fw_refresh）
  [[ -n "$1" ]] || return 1
  if [[ "$(fw_state)" == "active" ]]; then
    awk -v s="$1" '$1 == s && ($2 == "ALLOW" || $2 == "LIMIT") && $3 != "OUT" && $3 != "FWD" { f=1 } END { exit !f }' <<<"${FW_VERB}"
  else
    local port="${1%%/*}" proto="${1##*/}"
    grep -qE "^ufw (allow|limit) (${1}|from .* to any port ${port} proto ${proto})([[:space:]]+comment[[:space:]]+.*)?\$" <<<"${FW_ADDED}"
  fi
}
_ufw_rule_matches_ssh_port() {   # _ufw_rule_matches_ssh_port <rule_line> <sshp>
  local rule="$1" sshp="$2"
  [[ -n "${rule}" && "${sshp}" =~ ^[0-9]+$ ]] || return 1
  [[ "${rule}" =~ ^${sshp}(/tcp)?([[:space:]]|\(v6\)|$) ]] || return 1
  [[ "${rule}" =~ [[:space:]](ALLOW|LIMIT)[[:space:]] ]] || return 1
  ! [[ "${rule}" =~ [[:space:]](ALLOW|LIMIT)[[:space:]]+(OUT|FWD)([[:space:]]|$) ]]
}
fw_rule_line() {
  local s; s="$(sed -n "s/^\[[[:space:]]*$1\][[:space:]]*//p" <<<"${FW_RAW}")"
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
add_nonroot_user() {   # 兼容 Debian 13 (trixie) 移除 --gecos 改用 --comment；禁用交互式 passwd，由调用方统一设密
  local help_out
  help_out="$(adduser --help 2>&1)" || true
  if grep -q -- '--comment' <<<"${help_out}"; then
    adduser --disabled-password --comment "" "$1"
  else
    adduser --disabled-password --gecos "" "$1"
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

_human_cands_print() {
  local i=1 c
  ui_box_top "系统现有可登录用户"
  if (( ${#@} > 0 )); then
    for c in "$@"; do ui_box_item "${i}" "${c}"; i=$((i + 1)); done
  else
    ui_box_line "${C_D}（无）${C_0}"
  fi
  ui_box_end
}

admin_from_allowusers() {   # 有效 AllowUsers 中「唯一且存在的非 root 用户」；否则输出空
  local entries tok u
  local -a users=()
  entries="$(ssh_allowusers_entries "${1-}")"
  [[ -n "${entries}" ]] || return 0
  while IFS= read -r tok; do
    [[ -n "${tok}" ]] || continue
    u="${tok%%@*}"
    [[ -n "${u}" ]] && users+=("${u}")
  done <<< "${entries}"
  (( ${#users[@]} == 1 )) && user_is_nonroot "${users[0]}" && printf '%s' "${users[0]}"
  return 0
}

auto_detect_admin() {   # 仅只读探测：未指定或账号失效时尝试从 AllowUsers 回填 ADMIN_USER
  local auto_u
  if [[ -n "${ADMIN_USER}" ]] && user_exists "${ADMIN_USER}" && user_is_nonroot "${ADMIN_USER}"; then return 0; fi
  auto_u="$(admin_from_allowusers "${1-}")"
  [[ -n "${auto_u}" ]] && ADMIN_USER="${auto_u}"
  return 0
}

ssh_root_only_allowusers() {   # 当前有效 AllowUsers 只列 root（可带 @host）
  local entries tok u has_u=0
  entries="$(ssh_allowusers_entries)"
  [[ -n "${entries}" ]] || return 1
  while IFS= read -r tok; do
    [[ -n "${tok}" ]] || continue
    has_u=1; u="${tok%%@*}"
    [[ "${u}" == "root" ]] || return 1
  done <<< "${entries}"
  (( has_u ))
}

select_admin_user() {
  local u new_u
  local -a cands=()
  mapfile -t cands < <(human_users | LC_ALL=C sort)
  ui_box_top "选择管理员用户"
  ui_box_line "${C_D}系统现有可登录用户${C_0}"
  ui_box_item 0 "创建新用户"
  if (( ${#cands[@]} > 0 )); then
    local i=1 c; for c in "${cands[@]}"; do ui_box_item "${i}" "${c}"; i=$((i + 1)); done
  else
    ui_box_line "${C_D}（无）${C_0}"
  fi
  ui_box_end
  while :; do
    read -rp "管理员用户（输入编号）（回车=取消）: " u || die "输入中断"
    [[ -n "${u}" ]] || return 1
    if [[ "${u}" =~ ^[0-9]+$ ]]; then
      if (( 10#${u} == 0 )); then
        while :; do
          read -rp "新用户名（必填）: " new_u || die "输入中断"
          v_user "${new_u}" >/dev/null 2>&1 || { warn "用户名不合法，请重新输入"; continue; }
          if user_exists "${new_u}"; then warn "用户 ${new_u} 已存在，请从上面的已有用户列表选择"; break; fi
          ADMIN_USER="${new_u}"; log "账号 ${new_u} 尚不存在：稍后按提示创建"; return 0
        done
        continue
      fi
      if (( ${#cands[@]} > 0 )) && (( 10#${u} >= 1 && 10#${u} <= ${#cands[@]} )); then
        ADMIN_USER="${cands[10#${u} - 1]}"; return 0
      fi
      warn "无效编号：请输入 0-${#cands[@]}"; continue
    fi
    warn "无效输入：请输入用户编号"
  done
}

resolve_admin_user() {
  local u
  local -a cands=()
  if [[ -n "${ADMIN_USER}" ]] && user_exists "${ADMIN_USER}"; then
    user_is_nonroot "${ADMIN_USER}" && return 0
    warn "root（UID 0）不能作为管理员账号；请选择或创建非 root 用户"
    ADMIN_USER=""
  fi
  [[ "${1-}" == "--allow-new" ]] && { select_admin_user --allow-new; return $?; }

  u="$(admin_from_allowusers)"
  if [[ -n "${u}" ]]; then
    ADMIN_USER="${u}"; log "从 sshd 有效 AllowUsers 取到管理员账号：${ADMIN_USER}"; return 0
  fi
  mapfile -t cands < <(human_users | LC_ALL=C sort)
  _human_cands_print "${cands[@]}"
  while :; do
    read -rp "管理员用户名（输入编号或用户名）（回车=暂不指定）: " u || die "输入中断"
    [[ -n "${u}" ]] || { warn "未指定管理员账号：本页面的写操作都会被拒绝"; return 1; }
    if [[ "${u}" =~ ^[0-9]+$ ]]; then
      if (( ${#cands[@]} > 0 )) && (( 10#${u} >= 1 && 10#${u} <= ${#cands[@]} )); then
        ADMIN_USER="${cands[10#${u} - 1]}"; return 0
      fi
      warn "无效编号：请输入 1-${#cands[@]}，或用户名"
    elif v_user "${u}" >/dev/null 2>&1; then
      if user_exists "${u}"; then
        user_is_nonroot "${u}" || { warn "root（UID 0）不能作为管理员账号，请选择或创建非 root 用户"; continue; }
        ADMIN_USER="${u}"; return 0
      fi
      warn "用户 ${u} 不存在：请在本菜单选 1 创建，或重新输入已有用户名"
    else
      warn "无效输入：请输入 1-${#cands[@]} 的编号，或合法用户名（小写字母开头）"
    fi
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
  n="$(grep -cE '^(sk-)?(ssh|ecdsa)-' "${ak}" || true)"
  printf '%s' "${n:-0}"
}

ak_path()  { user_ak_path "${ADMIN_USER}"; }
ak_count() { user_ak_count "${ADMIN_USER}"; }

_ak_abort() {
  local ak_target="${2:-${AK_TMP%.*}}"
  rm -f -- "${AK_TMP}"
  AK_TMP=""
  audit_log "authorized_keys_write" "${ak_target}" "fail" "reason=$1"
  die_action "$1"
  return 1
}

ak_write_lines() {   # 用 AK_LINES 原子替换 authorized_keys（保留属主与 700/600 权限）
  local u="${ADMIN_USER}" h gid ak tmp
  user_exists "${u}" || { audit_log "authorized_keys_write" "${u}" "fail" "user_missing"; die_action "用户 ${u} 不存在，无法写 authorized_keys"; return 1; }
  h="$(user_home "${u}")" || true
  [[ -n "${h}" && -d "${h}" ]] || { audit_log "authorized_keys_write" "${u}" "fail" "home_missing"; die_action "无法解析 ${u} 的主目录"; return 1; }
  gid="$(user_gid "${u}")"
  ak="${h}/.ssh/authorized_keys"
  { mkdir -p "${h}/.ssh" && chmod 700 "${h}/.ssh"; } || { audit_log "authorized_keys_write" "${ak}" "fail" "ssh_dir_failed"; die_action "无法准备 ${h}/.ssh（检查目录属主与权限）"; return 1; }
  tmp="${ak}.tmp.$$"; AK_TMP="${tmp}"
  install -m 600 -o "${u}" -g "${gid}" /dev/null "${tmp}" || { _ak_abort "无法在 ${h}/.ssh 创建临时文件（检查属主与权限）" "${ak}"; return 1; }
  if (( ${#AK_LINES[@]} > 0 )); then
    printf '%s\n' "${AK_LINES[@]}" > "${tmp}" || { _ak_abort "写入临时公钥文件失败" "${ak}"; return 1; }
  fi
  { chown "${u}:${gid}" "${tmp}" && chmod 600 "${tmp}" && mv -f "${tmp}" "${ak}"; } || { _ak_abort "替换 ${ak} 失败（临时文件已清理）" "${ak}"; return 1; }
  AK_TMP=""
  chown "${u}:${gid}" "${h}/.ssh" "${ak}" 2>/dev/null || true
  chmod 700 "${h}/.ssh"
  chmod 600 "${ak}"
  audit_log "authorized_keys_write" "${ak}" "ok" "user=${u}"
}

# ============ 状态探测：fail2ban ============
f2b_installed() { command -v fail2ban-client >/dev/null 2>&1; }

_ini_val() {   # _ini_val <文件> <[节]> <键>：不用 exit 以防 SIGPIPE
  local f="$1" sec="$2" k="$3" v=""
  [[ -f "${f}" ]] || { printf ''; return 0; }
  v="$(awk -v s="${sec}" -v k="${k}" '
    /^[[:space:]]*\[/ { t=$0; gsub(/^[[:space:]]+|[[:space:]]+$/,"",t); in_s=(t==s); next }
    in_s && $0 ~ /^[[:space:]]*[^#;[:space:]]+[[:space:]]*=/ {
      p=index($0,"="); key=substr($0,1,p-1); val=substr($0,p+1)
      gsub(/^[[:space:]]+|[[:space:]]+$/,"",key); gsub(/^[[:space:]]+|[[:space:]]+$/,"",val)
      if (key==k) v=val
    }
    END { print v }
  ' "${f}" 2>/dev/null | tr -d '\r')" || true
  printf '%s' "${v}"
}

_ini_has_section() {   # _ini_has_section <文件> <[节]>
  local f="$1" sec="$2"
  [[ -f "${f}" ]] || return 1
  awk -v s="${sec}" '
    /^[[:space:]]*\[/ { t=$0; gsub(/^[[:space:]]+|[[:space:]]+$/,"",t); if (t==s) { found=1; exit 0 } }
    END { exit (found ? 0 : 1) }
  ' "${f}" 2>/dev/null
}

f2b_dropin_path() {
  if [[ -n "${JAIL_DROPIN:-}" ]]; then
    printf '%s' "${JAIL_DROPIN}"
  else
    printf '%s/jail.d/99-1804-sshd.local' "$(dirname -- "${JAIL}")"
  fi
}

f2b_active_conf_file() {   # 优先返回 drop-in，其次回退老机器 jail.local
  local dp
  dp="$(f2b_dropin_path)"
  if [[ -f "${dp}" ]]; then
    printf '%s' "${dp}"
  elif [[ -f "${JAIL}" ]]; then
    printf '%s' "${JAIL}"
  fi
}

f2b_has_legacy_sshd() {   # drop-in 尚不存在且老机器 jail.local 含 [sshd] 段时返回 0
  local dp
  dp="$(f2b_dropin_path)"
  [[ ! -f "${dp}" ]] && _ini_has_section "${JAIL}" "[sshd]"
}

jail_val() {   # 优先读取 drop-in [sshd]，缺失时回退老机器 jail.local [sshd]
  local dp v=""
  dp="$(f2b_dropin_path)"
  if [[ -f "${dp}" ]]; then
    v="$(_ini_val "${dp}" "[sshd]" "$1")"
  fi
  if [[ -z "${v}" && -f "${JAIL}" ]]; then
    v="$(_ini_val "${JAIL}" "[sshd]" "$1")"
  fi
  printf '%s' "${v}"
}

f2b_status_raw() {   # `fail2ban-client status sshd` 原始输出；未就绪输出空串
  local out
  out="$(fail2ban-client status sshd 2>/dev/null)" || true
  printf '%s' "${out}"
}

f2b_banned_ips() {   # 从 f2b_status_raw 提取 Banned IP list 全部 IP（每行一个）
  local raw list tok
  raw="$(f2b_status_raw)"
  [[ -n "${raw}" ]] || return 0
  list="$(awk -F'Banned IP list:' 'NF>=2{sub(/\r$/,"",$2); print $2}' <<<"${raw}" | tr '\r' ' ')" || true
  for tok in ${list}; do
    [[ -n "${tok}" ]] && printf '%s\n' "${tok}"
  done
}

f2b_banaction() {   # 优先查询 fail2ban 运行态 actions/banaction，回退配置，最后兜底
  local out="" val=""
  if f2b_installed; then
    out="$(fail2ban-client get sshd actions 2>/dev/null | tr -d '\r')" || true
    if [[ -n "${out}" && "${out}" != *"Status for the jail:"* && "${out}" != *"ERROR"* && "${out}" != *"Sorry"* && "${out}" != *"Total banned:"* && "${out}" != *"Currently failed:"* ]]; then
      val="$(awk '
        /following actions:/ { sub(/.*following actions:[[:space:]]*/, ""); if ($0 != "") out = (out == "" ? $0 : out ", " $0); next }
        /^[[:space:]]*$/ { next }
        { gsub(/^[[:space:]]+|[[:space:]]+$/, ""); out = (out == "" ? $0 : out ", " $0) }
        END { print out }
      ' <<<"${out}")" || true
      if [[ -n "${val}" ]]; then printf '%s' "${val}"; return 0; fi
    fi
    out="$(fail2ban-client get sshd banaction 2>/dev/null | tr -d '\r')" || true
    if [[ -n "${out}" && "${out}" != *"Status for the jail:"* && "${out}" != *"ERROR"* && "${out}" != *"Sorry"* && "${out}" != *"Total banned:"* && "${out}" != *"Currently failed:"* ]]; then
      val="$(awk 'NF{line=$0} END{gsub(/^[[:space:]]+|[[:space:]]+$/,"",line); print line}' <<<"${out}")" || true
      if [[ -n "${val}" ]]; then printf '%s' "${val}"; return 0; fi
    fi
  fi
  val="$(jail_val banaction)"
  if [[ -n "${val}" ]]; then printf '%s' "${val}"; else printf '默认（未显式指定）'; fi
}

f2b_param() {   # f2b_param <键> <默认值>：优先 drop-in/jail.local，否则用默认
  local v
  v="$(jail_val "$1")"
  if [[ -n "${v}" ]]; then printf '%s' "${v}"; else printf '%s' "$2"; fi
}

f2b_ignoreip_tokens() {   # 从 [sshd] 提取 ignoreip 条目（每行一个）
  local raw tok
  raw="$(jail_val ignoreip)"
  raw="${raw//,/ }"
  for tok in ${raw}; do
    [[ -n "${tok}" ]] && printf '%s\n' "${tok}"
  done
}

# ============ 状态探测：其他 ============
_sysctl_val() { local v; v="$(sysctl -n "$1" 2>/dev/null | tr -d '\r')" || true; printf '%s' "${v:-未知}"; }
swap_active()    { [[ -n "$(swapon --show 2>/dev/null)" ]]; }
swap_summary()   { local s; s="$(LC_ALL=C free -h 2>/dev/null | awk '/^Swap:/{print $2}')" || true; [[ -z "${s}" || "${s}" == "0B" || "${s}" == "0" ]] && printf '未启用' || printf '%s' "${s}"; }
swappiness_now() { _sysctl_val vm.swappiness; }
RESOLV_CONF="${RESOLV_CONF:-/etc/resolv.conf}"
bbr_cc()         { _sysctl_val net.ipv4.tcp_congestion_control; }
bbr_qdisc()      { _sysctl_val net.core.default_qdisc; }
bbr_kernel_supported() {   # bbr_kernel_supported [--load]：只读探测；传 --load 时尝试 modprobe tcp_bbr 并复查
  local load_mod=0 avail=""
  [[ "${1:-}" == "--load" ]] && load_mod=1
  avail="$(sysctl -n net.ipv4.tcp_available_congestion_control 2>/dev/null | tr -d '\r')" || true
  [[ " ${avail} " == *" bbr "* ]] && return 0
  if command -v modprobe >/dev/null 2>&1; then
    if (( load_mod )); then
      if modprobe tcp_bbr >/dev/null 2>&1 || modprobe -n tcp_bbr >/dev/null 2>&1; then
        avail="$(sysctl -n net.ipv4.tcp_available_congestion_control 2>/dev/null | tr -d '\r')" || true
        [[ " ${avail} " == *" bbr "* ]] && return 0
      fi
    else
      modprobe -n tcp_bbr >/dev/null 2>&1 && return 0
    fi
  fi
  return 1
}
gai_ipv4_preferred() {
  [[ -f "${GAI_CONF}" ]] || return 1
  awk '{ sub(/#.*/,""); if ($1=="precedence" && $2=="::ffff:0:0/96" && $3=="100") f=1 } END { exit !f }' "${GAI_CONF}" 2>/dev/null
}
gai_state() { gai_ipv4_preferred && printf 'IPv4 优先' || printf 'IPv6 优先（系统默认）'; }
ua_enabled() {
  [[ -f "${UA_FILE}" ]] || return 1
  grep -qE '^[[:space:]]*APT::Periodic::Update-Package-Lists "[1-9]' "${UA_FILE}" || return 1
  grep -qE '^[[:space:]]*APT::Periodic::Unattended-Upgrade "[1-9]' "${UA_FILE}" || return 1
  return 0
}
ua_state() { if ua_enabled; then printf '已启用'; else printf '未启用'; fi; }
ua_clean_file_path() {
  if [[ -n "${UA_CLEAN_FILE:-}" ]]; then
    printf '%s' "${UA_CLEAN_FILE}"
  else
    printf '%s/51unattended-upgrades-1804' "$(dirname -- "${UA_FILE}")"
  fi
}
_ua_file_has_cleanup() {
  local f="$1"
  [[ -f "${f}" ]] || return 1
  grep -qE '^[[:space:]]*Unattended-Upgrade::Remove-Unused-Kernel-Packages[[:space:]]+"true";' "${f}" || return 1
  grep -qE '^[[:space:]]*Unattended-Upgrade::Remove-Unused-Dependencies[[:space:]]+"true";' "${f}" || return 1
  return 0
}
ua_cleanup_enabled() {
  local cf base50
  cf="$(ua_clean_file_path)"
  _ua_file_has_cleanup "${cf}" && return 0
  base50="$(dirname -- "${UA_FILE}")/50unattended-upgrades"
  _ua_file_has_cleanup "${base50}" && return 0
  return 1
}
APT_SOURCES_DIR="${APT_SOURCES_DIR:-/etc/apt}"
apt_source_files() {
  local f
  [[ -f "${APT_SOURCES_DIR}/sources.list" ]] && printf '%s\n' "${APT_SOURCES_DIR}/sources.list"
  if [[ -d "${APT_SOURCES_DIR}/sources.list.d" ]]; then
    for f in "${APT_SOURCES_DIR}/sources.list.d"/*.list "${APT_SOURCES_DIR}/sources.list.d"/*.sources; do
      [[ -f "${f}" ]] && printf '%s\n' "${f}"
    done
  fi
}
apt_active_sources_summary() {
  local f url seen=""
  local -a urls=()
  while IFS= read -r f; do
    [[ -n "${f}" && -r "${f}" ]] || continue
    if [[ "${f}" == *.sources ]]; then
      while IFS= read -r url; do
        [[ -n "${url}" ]] || continue
        if [[ "${seen}" != *"|${url}|"* ]]; then seen+="|${url}|"; urls+=("${url}"); fi
      done < <(awk '
        BEGIN { RS = "" }
        {
          n = split($0, lines, /\n/)
          enabled = 1
          delete stanza_urls
          uc = 0
          for (li = 1; li <= n; li++) {
            line = lines[li]
            sub(/\r$/, "", line)
            sub(/#.*$/, "", line)
            if (tolower(line) ~ /^[[:space:]]*enabled[[:space:]]*:[[:space:]]*no[[:space:]]*$/) {
              enabled = 0
            } else if (tolower(line) ~ /^[[:space:]]*uris[[:space:]]*:/) {
              sub(/^[[:space:]]*[^:]+:[[:space:]]*/, "", line)
              m = split(line, parts, /[[:space:]]+/)
              for (pi = 1; pi <= m; pi++) if (parts[pi] != "") stanza_urls[++uc] = parts[pi]
            }
          }
          if (enabled) for (pi = 1; pi <= uc; pi++) print stanza_urls[pi]
        }
      ' "${f}" 2>/dev/null || true)
    else
      while IFS= read -r url; do
        [[ -n "${url}" ]] || continue
        if [[ "${seen}" != *"|${url}|"* ]]; then seen+="|${url}|"; urls+=("${url}"); fi
      done < <(awk '
        { sub(/\r$/, ""); sub(/#.*$/, "") }
        $1 == "deb" || $1 == "deb-src" {
          for (i = 2; i <= NF; i++) {
            if ($i ~ /^\[/) {
              while (i <= NF && $i !~ /\]$/) i++
              continue
            }
            if ($i != "") { print $i; break }
          }
        }
      ' "${f}" 2>/dev/null || true)
    fi
  done < <(apt_source_files)
  (( ${#urls[@]} > 0 )) && printf '%s\n' "${urls[@]}"
  return 0
}
apt_sources_connectivity_summary() {
  local first_url="" u=""
  while IFS= read -r u; do
    if [[ "${u}" == http://* || "${u}" == https://* ]]; then
      first_url="${u}"
      break
    fi
  done < <(apt_active_sources_summary)
  if [[ -z "${first_url}" ]]; then
    printf '不可用（未检测到 http/https 源）'
    return 0
  fi
  if ! command -v curl >/dev/null 2>&1; then
    printf '不可用（缺少 curl）'
    return 0
  fi
  if curl -fsSI --connect-timeout 2 --max-time 3 "${first_url}" >/dev/null 2>&1; then
    printf '可访问（%s）' "${first_url}"
  else
    printf '超时或不可达（%s）' "${first_url}"
  fi
  return 0
}
CLOUD_CFG_DIR="${CLOUD_CFG_DIR:-/etc/cloud}"
cloud_init_overwrites_hostname() {
  local main_cfg="${CLOUD_CFG_DIR}/cloud.cfg" f val="" last_val=""
  local -a cfg_files=() dropins=()
  [[ -f "${main_cfg}" ]] || return 1
  cfg_files+=("${main_cfg}")
  if [[ -d "${CLOUD_CFG_DIR}/cloud.cfg.d" ]]; then
    mapfile -t dropins < <(find "${CLOUD_CFG_DIR}/cloud.cfg.d" -maxdepth 1 -type f -name '*.cfg' 2>/dev/null | LC_ALL=C sort || true)
    (( ${#dropins[@]} > 0 )) && cfg_files+=("${dropins[@]}")
  fi
  for f in "${cfg_files[@]}"; do
    [[ -r "${f}" ]] || continue
    val="$(awk '
      { sub(/\r$/, ""); sub(/#.*$/, "") }
      /^[[:space:]]*preserve_hostname[[:space:]]*:/ {
        sub(/^[[:space:]]*preserve_hostname[[:space:]]*:[[:space:]]*/, "")
        gsub(/^["'\'']|["'\'']$/, "")
        gsub(/^[[:space:]]+|[[:space:]]+$/, "")
        v = tolower($0)
      }
      END { print v }
    ' "${f}" 2>/dev/null)" || true
    [[ -n "${val}" ]] && last_val="${val}"
  done
  [[ "${last_val}" == "true" ]] && return 1
  return 0
}
ntp_active() {
  local out
  out="$(LC_ALL=C timedatectl 2>/dev/null)" || true
  grep -q 'NTP service: active' <<<"${out}"
}
ntp_synced() {
  local out
  out="$(LC_ALL=C timedatectl 2>/dev/null)" || true
  grep -qE '(System clock|NTP) synchronized: yes' <<<"${out}"
}
sys_clock_now() {
  date '+%Y-%m-%d %H:%M:%S %Z' 2>/dev/null || printf '不可用'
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
journald_limit_val() { _ini_val "${JOURNALD_LIMIT_CONF}" "[Journal]" "SystemMaxUse"; }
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
v_timezone() {
  [[ -n "$1" ]] || { printf '时区不能为空\n' >&2; return 1; }
  timezone_valid "$1" || { printf '系统不支持该时区（不在 timedatectl list-timezones 中）：%s\n' "$1" >&2; return 1; }
  return 0
}
v_timezone_opt() { [[ -z "$1" ]] && return 0; v_timezone "$1"; }

apt_pending_count() {
  local out n
  out="$(DEBIAN_FRONTEND=noninteractive apt-get -s full-upgrade 2>/dev/null)" || true
  n="$(grep -cE '^(Inst|Remv) ' <<<"${out}" || true)"
  printf '%s' "${n:-0}"
}

# ============ 状态探测：Docker ============
DOCKER_KEYRING="${DOCKER_KEYRING:-/etc/apt/keyrings/docker.asc}"
DOCKER_APT_LIST="${DOCKER_APT_LIST:-/etc/apt/sources.list.d/docker.list}"
DOCKER_DAEMON_JSON="${DOCKER_DAEMON_JSON:-/etc/docker/daemon.json}"
DOCKER_DOWNLOAD_BASE="${DOCKER_DOWNLOAD_BASE:-https://download.docker.com/linux}"

_os_release_val() {   # _os_release_val <KEY>：从 OS_RELEASE_FILE 读取键值（兼容打桩测试）
  local key="$1" f="${OS_RELEASE_FILE:-/etc/os-release}" v=""
  [[ -r "${f}" ]] || { printf ''; return 0; }
  v="$(awk -F= -v k="${key}" '$1==k{val=substr($0,length(k)+2)} END{print val}' "${f}" 2>/dev/null | tr -d '\r')" || true
  v="${v#\"}"; v="${v%\"}"
  v="${v#\'}"; v="${v%\'}"
  printf '%s' "${v}"
}

docker_log_rotation_state() {   # 只读解析 ${DOCKER_DAEMON_JSON} 中的 log-driver / max-size / max-file
  local parsed="" drv="" ms="" mf="" trimmed=""
  local -a parts=()
  [[ -f "${DOCKER_DAEMON_JSON}" ]] || { printf '未配置（默认不限制）'; return 0; }
  if command -v jq >/dev/null 2>&1; then
    if ! jq -e 'type == "object"' "${DOCKER_DAEMON_JSON}" >/dev/null 2>&1; then
      printf '配置文件 JSON 语法非法'
      return 0
    fi
    parsed="$(jq -r '(.["log-driver"] // ""), (if (.["log-opts"] | type) == "object" then (.["log-opts"]["max-size"] // "") else "" end), (if (.["log-opts"] | type) == "object" then (.["log-opts"]["max-file"] // "") else "" end)' "${DOCKER_DAEMON_JSON}" 2>/dev/null | tr -d '\r')" || true
    mapfile -t parts <<< "${parsed}"
    drv="${parts[0]:-}"; ms="${parts[1]:-}"; mf="${parts[2]:-}"
  elif command -v python3 >/dev/null 2>&1; then
    if ! parsed="$(python3 -c '
import json, sys
try:
    with open(sys.argv[1], "r", encoding="utf-8") as fh:
        data = json.load(fh)
    if not isinstance(data, dict):
        sys.exit(2)
except Exception:
    sys.exit(1)
opts = data.get("log-opts")
if not isinstance(opts, dict):
    opts = {}
drv = "" if data.get("log-driver") is None else str(data.get("log-driver"))
ms = "" if opts.get("max-size") is None else str(opts.get("max-size"))
mf = "" if opts.get("max-file") is None else str(opts.get("max-file"))
print(drv)
print(ms)
print(mf)
' "${DOCKER_DAEMON_JSON}" 2>/dev/null | tr -d '\r')"; then
      printf '配置文件 JSON 语法非法'
      return 0
    fi
    mapfile -t parts <<< "${parsed}"
    drv="${parts[0]:-}"; ms="${parts[1]:-}"; mf="${parts[2]:-}"
  else
    trimmed="$(tr -d '[:space:]' < "${DOCKER_DAEMON_JSON}" 2>/dev/null || true)"
    if [[ -z "${trimmed}" || "${trimmed}" == "{}" ]]; then
      printf '未配置（默认不限制）'
    else
      printf '已存在（需 jq/python3 解析）'
    fi
    return 0
  fi

  if [[ -n "${ms}" || -n "${mf}" ]]; then
    printf '%s（max-size=%s, max-file=%s）' "${drv:-json-file}" "${ms:-未设}" "${mf:-未设}"
  elif [[ -n "${drv}" ]]; then
    printf '%s（未限制大小/份数）' "${drv}"
  else
    printf '未配置（默认不限制）'
  fi
}

docker_state() {
  local ver="" svc="" st_txt
  command -v docker >/dev/null 2>&1 || { printf '未安装'; return 0; }
  ver="$(docker --version 2>/dev/null | tr -d '\r' | sed -n 's/^Docker version \([^,]*\).*/\1/p')" || true
  ver="${ver%%$'\n'*}"
  if command -v systemctl >/dev/null 2>&1 && systemd_present; then
    svc="$(systemctl is-active docker 2>/dev/null | tr -d '\r')" || true
    svc="${svc%%$'\n'*}"
    case "${svc}" in
      active) st_txt="运行中" ;;
      "")     st_txt="状态未知" ;;
      *)      st_txt="${svc}" ;;
    esac
  else
    docker info >/dev/null 2>&1 && st_txt="运行中" || st_txt="非 systemd/未运行"
  fi
  printf '已安装（%s，%s）' "${ver:-版本未知}" "${st_txt}"
}

# ============ 状态探测：本机只读概览 ============
OS_RELEASE_FILE="${OS_RELEASE_FILE:-/etc/os-release}"
PROC_CPUINFO="${PROC_CPUINFO:-/proc/cpuinfo}"
PROC_LOADAVG="${PROC_LOADAVG:-/proc/loadavg}"
PROC_UPTIME="${PROC_UPTIME:-/proc/uptime}"
PROC_NET_DEV="${PROC_NET_DEV:-/proc/net/dev}"

sys_hostname() {
  local h=""
  if command -v hostname >/dev/null 2>&1; then h="$(hostname 2>/dev/null | tr -d '\r')" || true
  elif [[ -r /proc/sys/kernel/hostname ]]; then read -r h < /proc/sys/kernel/hostname 2>/dev/null || true; h="${h%$'\r'}"; fi
  printf '%s' "${h:-不可用}"
}
sys_os_pretty() {
  local v=""
  [[ -r "${OS_RELEASE_FILE}" ]] && v="$(awk '/^PRETTY_NAME=/{sub(/^PRETTY_NAME=/,""); gsub(/^"|"$/,""); v=$0} END{print v}' "${OS_RELEASE_FILE}" 2>/dev/null | tr -d '\r')" || true
  printf '%s' "${v:-不可用}"
}
_sys_uname() { local v=""; command -v uname >/dev/null 2>&1 && v="$(uname "$1" 2>/dev/null | tr -d '\r')" || true; printf '%s' "${v:-不可用}"; }
sys_kernel() { _sys_uname -r; }
sys_arch()   { _sys_uname -m; }
sys_cpu_model() {
  local m="" lscpu_out="" part=""
  [[ -r "${PROC_CPUINFO}" ]] && m="$(awk -F':[[:space:]]*' '/^(model name|Model|Processor)[[:space:]]*:/{if(!m) m=$2} END{print m}' "${PROC_CPUINFO}" 2>/dev/null | tr -d '\r')" || true
  if [[ -z "${m}" ]] && command -v lscpu >/dev/null 2>&1; then
    lscpu_out="$(LC_ALL=C lscpu 2>/dev/null | tr -d '\r')" || true
    m="$(awk -F':[[:space:]]*' '/^Model name[[:space:]]*:/{sub(/^[[:space:]]+/,"",$2); sub(/[[:space:]]+$/,"",$2); if($2!="" && $2!="-" && !m) m=$2} END{print m}' <<<"${lscpu_out}")" || true
  fi
  if [[ -z "${m}" && -r "${PROC_CPUINFO}" ]]; then
    part="$(awk -F':[[:space:]]*' '/^CPU part[[:space:]]*:/{sub(/^[[:space:]]+/,"",$2); sub(/[[:space:]]+$/,"",$2); if($2!="" && !p) p=$2} END{print p}' "${PROC_CPUINFO}" 2>/dev/null | tr -d '\r')" || true
    [[ -n "${part}" ]] && m="ARM (part ${part})"
  fi
  printf '%s' "${m:-不可用}"
}
sys_cpu_cores() {
  local c=""
  command -v nproc >/dev/null 2>&1 && c="$(nproc 2>/dev/null | tr -d '\r')" || true
  if [[ -z "${c}" && -r "${PROC_CPUINFO}" ]]; then
    c="$(grep -cE '^processor[[:space:]]*:' "${PROC_CPUINFO}" 2>/dev/null || true)"
    [[ "${c}" == "0" ]] && c=""
  fi
  printf '%s' "${c:-不可用}"
}
sys_loadavg() {
  local l=""
  [[ -r "${PROC_LOADAVG}" ]] && l="$(awk 'NF>=3 && !done {printf "%s, %s, %s (1/5/15m)", $1, $2, $3; done=1}' "${PROC_LOADAVG}" 2>/dev/null | tr -d '\r')" || true
  printf '%s' "${l:-不可用}"
}
sys_uptime() {
  local raw="" sec d h m
  [[ -r "${PROC_UPTIME}" ]] || { printf '不可用'; return 0; }
  read -r raw _ < "${PROC_UPTIME}" 2>/dev/null || true
  sec="${raw%%.*}"; sec="${sec%$'\r'}"
  [[ "${sec}" =~ ^[0-9]+$ ]] || { printf '不可用'; return 0; }
  d=$(( sec / 86400 )); h=$(( (sec % 86400) / 3600 )); m=$(( (sec % 3600) / 60 ))
  if (( d > 0 )); then printf '%d 天 %d 小时 %d 分钟' "${d}" "${h}" "${m}"
  elif (( h > 0 )); then printf '%d 小时 %d 分钟' "${h}" "${m}"
  else printf '%d 分钟' "${m}"; fi
}
_sys_free_line() {
  local out line=""
  command -v free >/dev/null 2>&1 || { printf '不可用'; return 0; }
  out="$(LC_ALL=C free -m 2>/dev/null)" || true
  line="$(awk "$1" <<<"${out}" | tr -d '\r')" || true
  printf '%s' "${line:-不可用}"
}
sys_mem_summary() {
  _sys_free_line '/^Mem:/{ if (NF >= 7) printf "总计 %s MiB / 已用 %s MiB / 可用 %s MiB", $2, $3, $7; else if (NF >= 4) printf "总计 %s MiB / 已用 %s MiB / 空闲 %s MiB", $2, $3, $4; }'
}
sys_swap_mem_summary() {
  _sys_free_line '/^Swap:/{ if ($2+0 == 0) printf "未启用 (0 MiB)"; else printf "总计 %s MiB / 已用 %s MiB / 空闲 %s MiB", $2, $3, $4; }'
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
SYSTEMD_UNIT_DIR="${SYSTEMD_UNIT_DIR:-/etc/systemd/system}"

_need_systemd_msg() {
  command -v systemctl >/dev/null 2>&1 && systemd_present && return 0
  printf '不可用（未检测到运行中的 systemd）'
  return 1
}

diag_failed_units() {
  local out="" rc=0
  _need_systemd_msg || return 0
  out="$(LC_ALL=C systemctl --failed --no-pager 2>/dev/null)" || rc=$?
  out="${out//$'\r'/}"
  if (( rc != 0 )) && [[ -z "${out}" ]]; then printf '不可用（systemctl --failed 查询失败）'; return 0; fi
  if [[ -z "${out}" || "${out}" == *"0 loaded units listed"* ]]; then printf '无失败单元'; return 0; fi
  printf '%s' "${out}"
}

diag_key_services() {
  local svc st en line lines="" sock_st ntp_svc="" seen="" spec opt_svc opt_bin unit_out=""
  _need_systemd_msg || return 0
  local -a svcs=(ssh)
  sock_st="$(LC_ALL=C systemctl is-active ssh.socket 2>/dev/null | tr -d '\r')" || true
  [[ "${sock_st%%$'\n'*}" == "active" ]] && svcs+=(ssh.socket)
  unit_out="$(LC_ALL=C systemctl cat sshd 2>/dev/null | tr -d '\r')" || true
  if [[ -n "${unit_out}" ]]; then
    st="$(LC_ALL=C systemctl is-active sshd 2>/dev/null | tr -d '\r')" || true
    [[ "${st%%$'\n'*}" == "active" ]] && svcs+=(sshd)
  fi
  svcs+=(ufw fail2ban unattended-upgrades cron)
  unit_out="$(LC_ALL=C systemctl cat apt-daily-upgrade.timer 2>/dev/null | tr -d '\r')" || true
  [[ -n "${unit_out}" ]] && svcs+=(apt-daily-upgrade.timer)
  ntp_svc="$(ntp_detect_service)"
  if [[ -n "${ntp_svc}" ]]; then
    unit_out="$(LC_ALL=C systemctl cat "${ntp_svc}" 2>/dev/null | tr -d '\r')" || true
    if [[ -n "${unit_out}" ]] || systemctl is-active --quiet "${ntp_svc}" 2>/dev/null; then
      svcs+=("${ntp_svc}")
    fi
  fi
  for spec in \
    "docker:docker" \
    "containerd:containerd" \
    "nginx:nginx" \
    "caddy:caddy" \
    "postgresql:psql" \
    "mariadb:mariadbd" \
    "mysql:mysqld" \
    "redis-server:redis-server"; do
    opt_svc="${spec%%:*}"
    opt_bin="${spec#*:}"
    unit_out="$(LC_ALL=C systemctl cat "${opt_svc}" 2>/dev/null | tr -d '\r')" || true
    if [[ -n "${unit_out}" ]] || command -v "${opt_bin}" >/dev/null 2>&1; then
      svcs+=("${opt_svc}")
    fi
  done
  for svc in "${svcs[@]}"; do
    [[ " ${seen} " == *" ${svc} "* ]] && continue
    seen+=" ${svc}"
    st="$(LC_ALL=C systemctl is-active "${svc}" 2>/dev/null | tr -d '\r')" || true
    en="$(LC_ALL=C systemctl is-enabled "${svc}" 2>/dev/null | tr -d '\r')" || true
    printf -v line '%-24s active=%-10s enabled=%s' "${svc}" "${st%%$'\n'*}" "${en%%$'\n'*}"
    lines+="${line}"$'\n'
  done
  printf '%s' "${lines%$'\n'}"
}

_diag_last_cmd() {
  local cmd="$1" re="$2" empty_msg="$3" out="" lines=""
  command -v "${cmd}" >/dev/null 2>&1 || { printf '不可用（缺少 %s 命令）' "${cmd}"; return 0; }
  out="$(LC_ALL=C "${cmd}" -n 10 2>/dev/null | tr -d '\r')" || true
  lines="$(grep -vE "${re}" <<<"${out}" || true)"
  [[ -n "${lines}" ]] && printf '%s' "${lines}" || printf '%s' "${empty_msg}"
}
diag_last_logins()    { _diag_last_cmd last  '^(wtmp begins|[[:space:]]*$)' '无近期登录记录'; }
diag_lastb_failures() { _diag_last_cmd lastb '^(btmp begins|[[:space:]]*$)' '无失败登录记录（或 /var/log/btmp 不可用）'; }

diag_ssh_auth_journal() {
  local raw="" matched=""
  if ! command -v journalctl >/dev/null 2>&1 || ! systemd_present; then
    printf '不可用（未检测到运行中的 systemd 或 journalctl）'; return 0
  fi
  raw="$(LC_ALL=C journalctl -u ssh -u sshd -n 200 --no-pager 2>/dev/null | tr -d '\r')" || true
  [[ -n "${raw}" ]] || { printf '无 SSH 服务日志记录'; return 0; }
  matched="$(grep -iE 'Failed password|Invalid user|Connection closed by authenticating user|Disconnected from authenticating user|maximum authentication attempts|authentication failure' <<<"${raw}" | tail -n 15 || true)"
  [[ -n "${matched}" ]] && printf '%s' "${matched}" || printf '近期无 SSH 认证失败日志'
}

diag_du_top() {
  local target="$1" raw="" sorted="" top=""
  command -v du >/dev/null 2>&1 || { printf '不可用（缺少 du 命令）'; return 0; }
  raw="$(LC_ALL=C du -x -h -d 1 "${target}" 2>/dev/null | tr -d '\r')" || true
  [[ -n "${raw}" ]] || { printf '无统计结果（%s）' "${target}"; return 0; }
  sorted="$(LC_ALL=C sort -hr <<<"${raw}" 2>/dev/null)" || sorted="${raw}"
  top="$(awk 'NR <= 20 { print }' <<<"${sorted}")" || true
  printf '%s' "${top:-无统计结果}"
}

diag_timers() {
  local out=""
  _need_systemd_msg || return 0
  out="$(LC_ALL=C systemctl list-timers --all --no-pager 2>/dev/null | tr -d '\r')" || true
  [[ -n "${out}" ]] && printf '%s' "${out}" || printf '无 systemd timer 记录'
}

diag_user_crontab() {
  local u="$1" out="" rc=0 active=""
  command -v crontab >/dev/null 2>&1 || { printf '不可用（缺少 crontab 命令）'; return 0; }
  out="$(LC_ALL=C crontab -u "${u}" -l 2>&1)" || rc=$?
  out="${out//$'\r'/}"
  if (( rc != 0 )); then
    [[ "${out}" == *"no crontab for"* ]] && printf '无 crontab 条目' || printf '不可用或无权限（%s）' "${out:-exit ${rc}}"
    return 0
  fi
  active="$(grep -vE '^[[:space:]]*(#|$)' <<<"${out}" || true)"
  [[ -n "${active}" ]] && printf '%s' "${active}" || printf '无有效任务条目（仅注释或空行）'
}

diag_cron_d() {
  local files="" f active out=""
  [[ -d "${CRON_D_DIR}" ]] || { printf '目录不存在（%s）' "${CRON_D_DIR}"; return 0; }
  files="$(find "${CRON_D_DIR}" -maxdepth 1 -type f ! -name '.*' 2>/dev/null | LC_ALL=C sort)" || true
  [[ -n "${files}" ]] || { printf '无定时任务文件'; return 0; }
  while IFS= read -r f; do
    [[ -n "${f}" ]] || continue
    active="$(grep -vE '^[[:space:]]*(#|$)' "${f}" 2>/dev/null | tr -d '\r' || true)"
    out+="[$(basename "${f}")]${active:+$'\n'}${active:- （无有效任务行）}"$'\n'
  done <<< "${files}"
  printf '%s' "${out%$'\n'}"
}

_diag_top_ps() {
  local sort_key="$1" full_cols="$2" short_cols="$3" out=""
  command -v ps >/dev/null 2>&1 || { printf '不可用（缺少 ps 命令）'; return 0; }
  out="$(LC_ALL=C ps -eo "${full_cols}" --sort="${sort_key}" 2>/dev/null | tr -d '\r')" || true
  [[ -n "${out}" ]] || out="$(LC_ALL=C ps -eo "${short_cols}" 2>/dev/null | tr -d '\r')" || true
  [[ -n "${out}" ]] || out="$(LC_ALL=C ps aux 2>/dev/null | tr -d '\r')" || true
  [[ -n "${out}" ]] || { printf '不可用（ps 查询失败或无输出）'; return 0; }
  awk 'NR <= 11 { print }' <<<"${out}"
}
diag_top_mem() { _diag_top_ps "-%mem" "pid,user,%mem,%cpu,rss,comm" "pid,user,%mem,%cpu,comm"; }
diag_top_cpu() { _diag_top_ps "-%cpu" "pid,user,%cpu,%mem,time,comm" "pid,user,%cpu,%mem,comm"; }

_diag_oom_filter() {
  local raw="$1" src="$2" matched
  matched="$(grep -iE 'Out of memory|Killed process|oom-killer|invoked oom-killer|oom_reaper' <<<"${raw}" || true)"
  if [[ -n "${matched}" ]]; then
    awk '{a[NR]=$0} END{s=NR-19; if(s<1) s=1; for(i=s;i<=NR;i++) print a[i]}' <<<"${matched}"
  else
    printf '近期无 OOM Killer 记录（来源：%s）' "${src}"
  fi
}

diag_oom_events() {
  local raw="" rc=0
  if command -v journalctl >/dev/null 2>&1 && systemd_present; then
    raw="$(LC_ALL=C journalctl -k -n 500 --no-pager 2>/dev/null | tr -d '\r')" || rc=$?
    if (( rc == 0 )) && [[ -n "${raw}" ]]; then _diag_oom_filter "${raw}" "journalctl -k"; return 0; fi
  fi
  if command -v dmesg >/dev/null 2>&1; then
    rc=0; raw="$(LC_ALL=C dmesg -T 2>/dev/null)" || rc=$?
    if (( rc != 0 )) || [[ -z "${raw}" ]]; then rc=0; raw="$(LC_ALL=C dmesg 2>/dev/null)" || rc=$?; fi
    raw="${raw//$'\r'/}"
    if (( rc != 0 )) && [[ -z "${raw}" ]]; then printf '不可用（dmesg 无权限或查询失败）'; return 0; fi
    [[ -n "${raw}" ]] || { printf '无内核环形缓冲区记录（来源：dmesg）'; return 0; }
    _diag_oom_filter "${raw}" "dmesg"
    return 0
  fi
  printf '不可用（缺少 journalctl 与 dmesg）'
}

# ============ 状态探测：公网端口、特权账号与自动更新审计（纯本地只读） ============
UA_STAMP_FILE="${UA_STAMP_FILE:-/var/lib/apt/periodic/upgrade-stamp}"
UA_LOG_FILE="${UA_LOG_FILE:-/var/log/unattended-upgrades/unattended-upgrades.log}"

diag_public_ports() {   # diag_public_ports [ssh_port]：解析 ss -tulnp 非回环监听端口，标注 Docker 绕过风险
  local ssh_port="${1:-}" out="" lines=""
  command -v ss >/dev/null 2>&1 || { printf '不可用（缺少 ss 命令）'; return 0; }
  out="$(LC_ALL=C ss -tulnp 2>/dev/null | tr -d '\r')" || true
  [[ -n "${out}" ]] || { printf '无'; return 0; }
  lines="$(awk -v sp="${ssh_port}" '
    ($1 == "tcp" && $2 == "LISTEN") || ($1 == "udp" && $2 == "UNCONN") {
      loc = $5
      idx = 0
      for (i = length(loc); i >= 1; i--) {
        if (substr(loc, i, 1) == ":") { idx = i; break }
      }
      if (idx == 0) next
      host = substr(loc, 1, idx - 1)
      port = substr(loc, idx + 1)
      if (host ~ /^127\./ || host == "::1" || host == "[::1]" || host ~ /%lo$/) next
      if (sp != "" && $1 == "tcp" && port == sp) next
      proc = ""
      for (i = 7; i <= NF; i++) proc = (proc == "" ? $i : proc " " $i)
      tag = ""
      if (proc ~ /docker-proxy|dockerd/) tag = " [!] Docker 映射端口可能绕过 UFW"
      if (proc != "") printf "%s %s %s%s\n", $1, loc, proc, tag
      else printf "%s %s%s\n", $1, loc, tag
    }
  ' <<<"${out}")" || true
  [[ -n "${lines}" ]] && printf '%s' "${lines}" || printf '无'
}

diag_extra_uid0_users() {   # 从 getent passwd 返回除 root 外 UID 为 0 的账号列表（每行一个）
  local raw=""
  command -v getent >/dev/null 2>&1 || return 0
  raw="$(getent passwd 2>/dev/null | tr -d '\r')" || true
  [[ -n "${raw}" ]] || return 0
  awk -F: '$3 == 0 && $1 != "root" && $1 != "" { print $1 }' <<<"${raw}" || true
}

diag_privileged_accounts() {   # 汇总 UID 0、sudo 组成员与 NOPASSWD 有效账号
  local pw_raw="" grp_raw="" grp_rc=0 grp_members="" u f base seen=""
  local -a uid0_list=() sudo_list=() cands=() nopw_list=()
  if command -v getent >/dev/null 2>&1; then
    pw_raw="$(getent passwd 2>/dev/null | tr -d '\r')" || true
    if [[ -n "${pw_raw}" ]]; then
      while IFS= read -r u; do
        [[ -n "${u}" ]] && uid0_list+=("${u}")
      done < <(awk -F: '$3 == 0 && $1 != "" { print $1 }' <<<"${pw_raw}" || true)
    fi
    grp_raw="$(getent group sudo 2>/dev/null | tr -d '\r')" || grp_rc=$?
  else
    grp_rc=1
  fi
  if (( grp_rc == 0 )) && [[ -n "${grp_raw}" ]]; then
    grp_members="$(cut -d: -f4 <<<"${grp_raw}")"
    grp_members="${grp_members//,/ }"
    for u in ${grp_members}; do
      [[ -n "${u}" ]] && sudo_list+=("${u}")
    done
  else
    while IFS= read -r u; do
      [[ -n "${u}" ]] && user_in_sudo_group "${u}" && sudo_list+=("${u}")
    done < <(human_users)
  fi

  for u in "${sudo_list[@]}"; do
    [[ -n "${u}" && "${u}" != "root" ]] || continue
    if [[ " ${seen} " != *" ${u} "* ]]; then
      seen+=" ${u}"; cands+=("${u}")
    fi
  done
  if [[ -d "${SUDOERS_D_DIR}" ]]; then
    for f in "${SUDOERS_D_DIR}"/*; do
      [[ -f "${f}" ]] || continue
      base="$(basename "${f}")"
      [[ "${base}" != "README" && "${base}" != "root" ]] || continue
      v_user "${base}" >/dev/null 2>&1 || continue
      user_exists "${base}" || continue
      if [[ " ${seen} " != *" ${base} "* ]]; then
        seen+=" ${base}"; cands+=("${base}")
      fi
    done
  fi
  for u in "${cands[@]}"; do
    [[ "$(sudo_state "${u}")" == "yes" ]] && nopw_list+=("${u}")
  done

  printf 'UID 0 账号：%s\n' "${uid0_list[*]:-未知}"
  printf 'sudo 组成员：%s\n' "${sudo_list[*]:-无}"
  printf 'NOPASSWD 有效账号：%s' "${nopw_list[*]:-无}"
}

diag_ua_recent_status() {   # 只读检查自动安全更新近期执行状态（零外网调用）
  local show_out="" unit_summary="" stamp_mtime="" last_log=""
  local -a parts=()
  if command -v systemctl >/dev/null 2>&1 && systemd_present; then
    show_out="$(LC_ALL=C systemctl show -p LastTriggerUSec -p Result apt-daily-upgrade.timer apt-daily-upgrade.service 2>/dev/null | tr -d '\r')" || true
    if [[ -n "${show_out}" ]]; then
      unit_summary="$(awk '
        BEGIN { idx=1; names[1]="apt-daily-upgrade.timer"; names[2]="apt-daily-upgrade.service"; trig=""; res="" }
        function flush() {
          if (trig == "n/a" || trig == "0") trig = ""
          if (trig != "" || res != "") {
            s = names[idx] ":"
            if (trig != "") s = s " LastTrigger=" trig
            if (res != "")  s = s " Result=" res
            out = (out == "" ? s : out "; " s)
          }
          idx++; trig=""; res=""
        }
        /^$/ { flush(); next }
        /^LastTriggerUSec=/ { trig = substr($0, 17); next }
        /^Result=/ { res = substr($0, 8); next }
        END { flush(); print out }
      ' <<<"${show_out}")" || true
      [[ -n "${unit_summary}" ]] && parts+=("${unit_summary}")
    fi
  fi
  if [[ -e "${UA_STAMP_FILE}" ]]; then
    stamp_mtime="$(date -r "${UA_STAMP_FILE}" '+%Y-%m-%d %H:%M:%S' 2>/dev/null | tr -d '\r')" || true
    [[ -n "${stamp_mtime}" ]] && parts+=("upgrade-stamp: ${stamp_mtime}")
  fi
  if [[ -r "${UA_LOG_FILE}" ]]; then
    last_log="$(awk '
      { sub(/\r$/, "") }
      /^[0-9]{4}-[0-9]{2}-[0-9]{2}/ { d = $0 }
      NF { last = $0 }
      END { print (d != "" ? d : last) }
    ' "${UA_LOG_FILE}" 2>/dev/null)" || true
    [[ -n "${last_log}" ]] && parts+=("日志末条: ${last_log}")
  fi
  if (( ${#parts[@]} == 0 )); then
    printf '无近期执行记录'
  else
    local i out=""
    for i in "${!parts[@]}"; do
      out+="${out:+；}${parts[i]}"
    done
    printf '%s' "${out}"
  fi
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

bk_list_dirs() { _bk_dirs -r; }

bk_list_files() {
  local dir="$1"
  [[ -d "${dir}" ]] || return 0
  find "${dir}" -mindepth 1 -maxdepth 1 \( -type f -o -type l \) ! -name '.*.path' 2>/dev/null | LC_ALL=C sort || true
}

_bk_base_name() {   # _bk_base_name <bak_file>：去掉路径及末尾同秒顺延编号 .[0-9]+
  local b
  b="$(basename -- "$1")"
  if [[ "${b}" =~ ^(.+)\.[0-9]+$ ]]; then
    printf '%s' "${BASH_REMATCH[1]}"
  else
    printf '%s' "${b}"
  fi
}

bk_target_path() {
  local bak_file="$1" base canon meta_path
  meta_path="$(_bk_read_meta_path "${bak_file}")"
  if [[ -n "${meta_path}" ]]; then
    printf '%s' "${meta_path}"
    return 0
  fi
  base="$(basename "${bak_file}")"
  canon="$(_bk_base_name "${bak_file}")"
  case "${canon}" in
    01-hardening.conf) printf '%s' "${HARD}" ;;
    sshd_config)       printf '%s' "${SSHD_CFG}" ;;
    jail.local)        printf '%s' "${JAIL}" ;;
    99-1804-sshd.local) printf '%s' "$(f2b_dropin_path)" ;;
    20auto-upgrades)   printf '%s' "${UA_FILE}" ;;
    51unattended-upgrades-1804) printf '%s' "$(ua_clean_file_path)" ;;
    fstab)             printf '%s' "${SWAP_FSTAB:-/etc/fstab}" ;;
    99-swappiness.conf) printf '%s' "${SWAP_SYSCTL_CONF:-/etc/sysctl.d/99-swappiness.conf}" ;;
    99-bbr.conf)       printf '%s' "${BBR_CONF:-/etc/sysctl.d/99-bbr.conf}" ;;
    daemon.json)       printf '%s' "${DOCKER_DAEMON_JSON:-/etc/docker/daemon.json}" ;;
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

bk_is_restorable() {   # bk_is_restorable <bak_file>：仅白名单常规文件且目标路径可解析时返回 0
  local bak_file="$1" canon live_file
  [[ -f "${bak_file}" && ! -L "${bak_file}" ]] || return 1
  canon="$(_bk_base_name "${bak_file}")"
  case "${canon}" in
    01-hardening.conf|jail.local|99-1804-sshd.local|99-limit.conf|99-swappiness.conf|gai.conf|hosts|20auto-upgrades|51unattended-upgrades-1804|99-bbr.conf|daemon.json) ;;
    *) return 1 ;;
  esac
  live_file="$(bk_target_path "${bak_file}")"
  [[ -n "${live_file}" ]]
}



