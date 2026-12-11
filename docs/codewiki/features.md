# 功能清单

基础入口 `00-tui.sh`。本节按**主菜单编号**排列：每项写清状态来源、动作、写哪些文件、失败语义与验证口径。菜单编号与脚本实际输出一致，改菜单必须同批更新本节与 README。

启动本身不写任何文件；传入 `--version`/`-v` 或 `--help`/`-h` 时在前置 root/TTY 校验前直接输出版本或帮助并退出（`rc=0`，未知参数返回 `rc=2`）。所有写操作都必须由用户在子菜单里显式选择。ComfyUI 入口 `comfyui-tui.sh` 的菜单见 [`comfyui-docs/codewiki/features.md`](../../comfyui-docs/codewiki/features.md)。

---

## 主菜单（`q` 退出，空输入重问）

顶部渲染静态内置的 4 行高纯 ASCII `1804 VPS` 大字 Banner（每行 `<= 52` 列）及版本号/定位简介；系统状态面板全部实时读取：SSH 端口（`sshd -T`）、UFW（`ufw status`）、管理员（有效 `AllowUsers` 唯一用户）、公钥数（`authorized_keys`）、fail2ban（服务 + jail）、Swap（`free`/`swapon`）、BBR（`sysctl`）、自动更新（`20auto-upgrades`）。视觉层遵循[渲染降级契约](terms.md)：全站采用纯 7-bit ASCII 开放式无右边框区块（`+--[ 标题 ]---` / `|--[ 标签 ]---` / `|` / `+---`）与硬朗前置徽章（`[OK]` / `[!]` / `[-]` / `[X]`），终端宽度 `>= 78` 列且左列不挤占右列时排成 4 行 × 2 列紧凑双栏，窄屏或左列过长时自动回退单列；操作菜单顶部突出 `[0]`，下方连续排列 `1`–`9` 功能项（移除独立分组标题行以保证 80×24 一屏完整显示），底部独立 `q) 退出`。8 个常规子菜单采用统一纯 ASCII 开放式区块与徽章风格（`0` 为标准初始化流程，`7` Swap 保留独立子 shell 原风格）。

| 编号 | 功能 |
|---|---|
| `0` | 标准初始化 |
| `1` | 系统换源（LinuxMirrors 第三方脚本；展示免责声明与命令，确认后可执行） |
| `2` | 系统更新与基础工具 |
| `3` | 主机名、时区与时间同步 |
| `4` | 用户、密码、sudo 和密钥 |
| `5` | UFW 与 SSH |
| `6` | fail2ban |
| `7` | Swap |
| `8` | 网络与 BBR |
| `9` | 终检与报告 / 排障 |
| `q` | 退出 |

---

## `0` 标准初始化

无参数、只由主菜单 `0` 调用。按固定顺序执行（每步渲染 `[1/9]`–`[9/9]` 字符进度条区块头），逐项读原生状态，**只修改未达标项**；已有状态满足要求时打印"已满足"并跳过写入。没有任何进度标记或私有状态文件，失败后重跑由当前系统状态续接。

| 步 | 动作 | 停点 |
|---|---|---|
| 1 | 一开始询问是否换源；显示环境与当前 SSH 端口 | 必须确认初始 Snapshot、安全组端口、密钥；换源选择在 Snapshot 确认后展示免责声明与命令并询问是否直接执行（默认否，也可手动完成），拒绝 Snapshot 即中止且不改系统 |
| 2 | `apt-get update`；`apt-get -s full-upgrade` 有事务才 `full-upgrade -y`；补齐 `BASE`（安装前确认）；选装可选工具；`ua_enable`；`maybe_reboot` | 需要重启时询问，选重启即结束；拒绝安装必要包则中止后续步骤 |
| 3 | 检查当前时区、NTP 与主机名 `hosts` 映射 | 时区须是 `timedatectl list-timezones` 返回的有效值；菜单 `3` 修改时只提供固定常用选项并将 `Asia/Shanghai` 标为推荐；NTP 未 active 时暂停复检，仍未 active 即中止；不自动改 NTP 或主机名；当前 RFC 1123 主机名未在 `/etc/hosts` 映射回环地址时提示确认（默认 `y`）后同步写入 `127.0.1.1` |
| 4 | 固定选择器列出可登录用户（`0` 创建新用户，已有用户按字典序从 `1` 开始）→ `adduser` + 复查存在性 + 加入 sudo 组 → 密码 / sudo 免密 → 公钥 | 必须在新终端强制公钥登录并通过 `sudo -v`；有效 `AllowUsers` 仅允许 root 或未包含当前管理员用户时停止，不写 SSH 加固配置 |
| 5 | 读 sshd 实际端口；22/2222 时给随机建议并要求确认/输入目标端口，已是自定义端口则沿用 → `fw_prepare_for_ssh` → `ssh_harden` | 双闸门；闸门一/二任一拒绝即中止且不进入第 6 步；闸门二拒绝时旧端口规则保留 |
| 6 | jail 未就绪或端口不一致才 `f2b_apply` | 读不到 sshd 端口或 jail 未就绪即中止 |
| 7 | swap 未启用时按内存定档（≤2048MB → 2048，否则 4096）自动创建 `/swapfile` 并设 `vm.swappiness=10`（`run_swap_auto`） | 一次确认；btrfs/ZFS、OpenVZ/LXC、`/swapfile` 已存在但 fstab 无条目、空间不足等情况说明原因后跳过并继续 |
| 8 | 显示拥塞控制与 qdisc，打印外部来源与风险说明（不写任何 sysctl） | 答"已自行应用"则重读一次并记录，未变成 bbr 只 warn；答否则继续 |
| 9 | 复核自动更新 → Docker 提示（引导至菜单 `2` 项 `7` 或手动命令，必须选"不关闭防火墙"）→ 终检 → 提示创建最终 Snapshot | — |

`fw_prepare_for_ssh` 的细节：ufw 未启用时写默认策略（deny incoming / allow outgoing）；迁移期临时放行当前端口；放行目标端口；**仅首次初始化（ufw 未启用）时**先问是否放行 80/443（默认否），再问额外端口列表（可留空=不放行，仅 `tcp`）。业务端口统一经 `fw_allow_business_port`：**每次放行前重新取一次规则快照**（`fw_refresh`），已存在就跳过——跨步骤沿用旧快照会重复执行 `ufw allow` 并谎报"已放行"。启用前自检目标端口在规则里，否则拒绝 `enable`。

---

## `1` 系统换源

显示 [LinuxMirrors](https://linuxmirrors.cn/main.sh) 来源、完整免责声明、Snapshot 提醒和命令 `bash <(curl -fsSL https://linuxmirrors.cn/main.sh)`，随后询问是否立即执行（默认否）：确认风险后检查/安装 `curl` 并拉取执行，取消则由用户自行决定是否手动运行。脚本不是本项目提供或维护的工具；本项目未完成其当前在线版本的全量安全审计。标准初始化开始时同样询问是否换源，Snapshot 确认后走相同确认/执行或手动兜底流程；若继续标准流程，应在第三方脚本里跳过软件包升级。

## `2` 系统更新与基础工具

| 项 | 行为 |
|---|---|
| `1` 刷新索引并升级系统 | `apt-get update`（失败即中止动作）→ `apt_pending_count` 为 0 则只提示"已是最新"→ 否则 `full-upgrade -y` → `maybe_reboot` |
| `2` 补齐必要包 | `missing_pkgs ${BASE}`，为空则"已满足"；有缺失时先显示缺失列表并确认，回答否不安装；确认后只装缺的 |
| `3` 选择并安装可选工具 | 回车取 `TOOLS_EXTRA_DEFAULT`（`jq tmux lsof rsync zip`），`none` 不装；只装缺的 |
| `4` 启用自动安全更新 | `20auto-upgrades` 两行已为 `"1"` 则跳过写入；否则先备份再写；`systemctl enable --now apt-daily.timer apt-daily-upgrade.timer` |
| `5` 系统安全清理 | `apt-get -s autoremove` 预览孤立包（无孤立包跳过，有则二次确认默认 `n` 后执行 `autoremove -y`）→ 显示 `/var/cache/apt/archives` 占用并确认（默认 `y`）执行 `apt-get clean` → 检测到运行中 `systemd` 与 `journalctl` 时显示占用并可选裁剪（默认 `n`，`journalctl --vacuum-time=7d --vacuum-size=100M`） |
| `6` | 配置 systemd-journald 日志上限 | 非 systemd 或缺 `journalctl` 时降级跳过返回 0；否则提供预设（`100M` 推荐 / `200M` / `500M`）、自定义 `SystemMaxUse`（`M`/`G` 正整数且 `>= 16M`）或移除 drop-in；写/删 `/etc/systemd/journald.conf.d/99-limit.conf` 前先 `backup_file` 并原子替换（`chmod 644`），随后 `systemctl restart systemd-journald` 并复查生效值 |
| `7` 安装 / 配置 Docker | 只读展示 `docker_state` 与 `UFW` 状态、LinuxMirrors 来源（`https://linuxmirrors.cn/docker.sh`）、免责声明、Snapshot 提醒与 `docker` 组等价 root 警告；可选 `1` 安装/升级（自动附加 `--close-firewall false`）或 `2` 仅配置镜像加速（`--only-registry`），二次确认（默认 `n`）后复用 `exec_linuxmirrors_script` 拉取执行；执行前后比对 `fw_state_quick` 与 `sshd_port`，若执行前 `active` 执行后被关闭或 SSH 端口规则丢失则高亮告警恢复命令并返回 1 |

**写**：`/etc/apt/apt.conf.d/20auto-upgrades`、`/etc/systemd/journald.conf.d/99-limit.conf`、apt 包集合与缓存、可选 systemd journal；项 `7` 确认执行第三方脚本后由上游写入 Docker 套件及 `/etc/docker/daemon.json`。
**不写**：不装 git、tcpdump/strace/sysstat，不直接修改 `/etc/systemd/journald.conf`，不自维护 Docker apt 源或自动将用户加入 `docker` 组。

---

## `3` 主机名、时区与时间同步

顶部状态栏实时展示主机名（`hostname` / `/proc/sys/kernel/hostname`，若 `/etc/hosts` 未映射回环地址则标黄提示 `hosts 未映射`）、当前时区（`timedatectl`）与 NTP 同步状态。标准初始化第 3 步仍不自动修改主机名或 NTP（仅在当前主机名缺少 `/etc/hosts` 回环映射时提示用户确认同步 `127.0.1.1`）；其余修改均仅在用户于本菜单显式选择对应操作时才执行写入：

| 项 | 行为 | 写什么 |
|---|---|---|
| `1` 修改时区 | 只提供 `Asia/Shanghai（推荐）`、`UTC`、`Asia/Tokyo`、`Asia/Singapore`、`Europe/London`、`America/New_York` 六个选项；先 `backup_file /etc/localtime`，再 `timedatectl set-timezone` 并复查，失败时不自动回滚 | `/etc/localtime` |
| `2` 修改主机名 | 校验 RFC 1123 主机名（1–64 字符，点分标签 1–63 字符，禁止首尾连字符/下划线/空格）；输入相同主机名但 `/etc/hosts` 缺少映射时可确认补齐 `127.0.1.1`；确认修改时调用 `hostnamectl set-hostname`（非 systemd 降级原子写 `/etc/hostname` + `hostname`），先 `backup_file` 再原子更新 `/etc/hosts` 的 `127.0.1.1` 行（保留其余条目与注释）并复查 | 主机名、`/etc/hosts` |
| `3` 启用 / 修复 NTP | 已为 `active` 则跳过；非 systemd 或缺 `timedatectl` 降级返回 0；优先探测已安装的 `chrony`/`chronyd`/`ntpsec`/`ntp`/`systemd-timesyncd` 并确认启用（无现成服务时需用户显式确认才安装 `systemd-timesyncd`），开启后复检 `ntp_active`；仍未激活时输出 `timedatectl status` 与容器/UDP 123 排查建议并返回 1 | 时间同步服务状态 |

## `4` 用户、密码、sudo 和密钥

管理员选择器只接受已存在的非 root 可登录用户，或固定的创建新用户入口。可登录普通用户来源为 UID 1000–59999 且 shell 非 nologin/false；显示时按字典序排列。

进入菜单 `4` 时，顶部状态区实时展示当前目标用户的登录密码、`sudo` 组归属（`id -nG`）、`sudo` 免密（`sudo -l -U`）、公钥数与 SSH `AllowUsers` 命中状态（`sshd -T`）。进入菜单 `4` 项 `1` 和标准初始化第 4 步时，`0` 永远表示创建新用户，已有用户从 `1` 开始编号；选择 `0` 后输入用户名并确认，再执行 `adduser`、复查 `user_exists`。菜单 `4` 项 `1` 新建时询问是否加入 `sudo` 组（默认 `y`）；**标准初始化第 4 步仍强制加入 `sudo` 组**，且有效 `AllowUsers` 只列 root 时流程停止，不自动改 SSH 配置。菜单 `4` 本身绝不自动改写 `sshd` 配置，也不管理 `UID < 1000` 系统账号（仅项 `2` 与项 `7` 涉及 `root`）。

> 历史缺陷：早期版本用 `v_user` 格式校验就接受用户名，导致“幽灵账号”——此后 `chpasswd`、`sudo -l`、`authorized_keys` 全部对着不存在的账号执行，`chpasswd` 报 PAM `Authentication token manipulation error`。

| 项 | 行为 | 写什么 |
|---|---|---|
| `1` 切换 / 新建用户 | 复用 `select_admin_user --allow-new`；已有用户直接切换；新建时 `adduser` + 复查 `user_exists`，随后询问是否加入 `sudo` 组（默认 `y`），失败则 `die_action` 并恢复原目标 | 系统账户 / `sudo` 组 |
| `2` 设置或修改密码（含 root / 锁定） | 提示 `/etc/shadow` 仅存单向哈希、无法反查明文；可选目标为当前管理用户或 `root`；支持手动 `passwd`、22 位随机密码（仅显示一次，`unset` 不留存）、`passwd -l` 锁定与 `passwd -u` 解锁，写后均复查 `passwd -S`（标准初始化第 4 步仍沿用直接对 `ADMIN_USER` 设密的 `user_do_password`） | 系统密码（`/etc/shadow`） |
| `3` sudo 权限与免密管理 | 子菜单支持两项：① 加入 / 移出 `sudo` 组（**硬拦截**：禁止将 `AllowUsers` 中唯一的非 root 管理员移出 `sudo` 组）；② `NOPASSWD` 免密开关（用 `sudo -l -U` 判断有效权限，`unknown` 拒绝；开启写 `/etc/sudoers.d/<用户>` 并 `visudo -c`，失败即删；关闭只删本项目管理的文件并重查） | `sudo` 组 / `/etc/sudoers.d/<用户>` |
| `4` 追加公钥 | 逐行粘贴，空行结束；逐行过 `v_pubkey`，非法行跳过；读现有文件后追加 | `authorized_keys` |
| `5` 删除公钥 | 按行号删除用户选中的**原始行**，其余行原样保留 | `authorized_keys` |
| `6` 查看 authorized_keys | 只读 | — |
| `7` 查看系统用户总览（只读） | 列出 `root` 与全部可登录普通用户（UID 1000–59999，shell 非 nologin/false）的用户名、UID、`sudo` 组、密码状态（`passwd -S`）、`sudo` 免密、公钥数、`SSH AllowUsers` 标记、在线会话/进程；底部注明 `/etc/shadow` 不可反查明文 | — |
| `8` 删除普通用户（高危） | 仅列可登录普通用户（禁选 `root` 与 UID < 1000）。**三道 fail-closed 硬拦截**：① 禁止删除当前登录操作用户（综合检查 `SUDO_USER` / `logname` / `who`）；② 禁止删除 `AllowUsers` 中唯一的非 root 用户；③ `sshd -T` 失败且全机仅剩该 1 个可登录普通用户时拒绝删除。随后检查 `pgrep -u` 活跃进程（有则列出并二次确认）、要求手动输入用户名全拼确认、询问是否删主目录（默认 `n` 保留）。删除前先 `backup_file` 并删除 `/etc/sudoers.d/<用户>`（删后 `visudo -c`），再执行 `deluser`（缺时退化 `userdel`）；若删的是 `ADMIN_USER` 则清空并重跑 `auto_detect_admin`，若目标在 `AllowUsers` 中则提示去菜单 `5` 重跑加固清理白名单 | `/etc/sudoers.d/<用户>` / 系统账户 |

**authorized_keys 写法**：先 `backup_file`，再 `install -m 600` 建 `<file>.tmp.$$` → 写入 → `mv -f` 原子替换 → 恢复属主与 700/600。异常退出由 EXIT trap 清理临时文件。**不重建为"缓存里的密钥列表"**。

---

## `5` UFW 与 SSH

仓库里**唯一能锁死登录**的菜单。改动必须真机全链路验收：两次闸门 + 新终端登录 + 终检全绿。

| 项 | 行为 |
|---|---|
| `1` 查看 UFW 状态与规则 | `ufw status verbose` + 带编号规则；未启用时改列 `ufw show added` |
| `2` 添加放行规则 | tcp/udp/两者，逗号多端口，可限来源 IP |
| `3` 删除规则（按编号） | 未启用时拒绝（拿不到编号）；删到当前 SSH 端口时先警告断连 |
| `4` 启用 / 禁用 | 禁用二次确认；启用前若 SSH 端口未放行先补上 |
| `5` 修改默认策略 | 入站/出站 × allow/deny；入站 allow 需二次确认 |
| `6` 应用 SSH 加固 | 沿用当前生效端口；已达标则提示"已满足"，不重写、不重启 |
| `7` 修改 SSH 端口并加固 | 新端口先确认 ufw 已放行（未放行可先放行），再走同一加固流程 |
| `8` 查看生效值与加固文件 | `sshd -T` 关键项 + 加固文件 + drop-in 覆盖检查 |
| `9` 从备份恢复 | 按时间倒序列备份；恢复前再备份；`sshd -t` 失败自动回滚；端口变化时先确认放行再问是否重启 |

**`ssh_harden` 顺序**（不可调整）：
1. 断言 `Include` drop-in 已启用；解析 `HARDEN_ALLOWUSERS`（若有效 `AllowUsers` 已存在 >=2 个合法非 root 用户且用户选择沿用则保留多用户白名单，否则断言 `ADMIN_USER` 真实存在且非 root）。
2. 读迁移前实际端口，只保存在本次流程变量里。
3. `ufw_precheck`：UFW `active` 时强制校验目标端口与迁移期旧端口已放行；UFW 未安装或 `inactive` 时警告并要求显式确认外部防火墙已放行。
4. **已达标短路**：加固文件内容与 `sshd -T` 生效值全部匹配则直接返回，不重写不过闸门。
5. 备份后写 `01-hardening.conf`（`Port` / `PermitRootLogin no` / `PasswordAuthentication no` / `PubkeyAuthentication yes` / `AllowUsers` / `MaxAuthTries 3`）。
6. `sshd -t` → `sshd -T` 实际端口及禁密码/禁 root 策略比对（不达标还原并中止）→ **闸门一** → 若有 `ssh.socket` 则切回 `ssh.service` → `systemctl restart ssh`。
7. 轮询 `ss -tln` 确认监听（3 秒未监听只警告）。
8. **闸门二**：答 n 保留旧端口规则并给恢复指引，返回 1；答 y 才删旧端口临时规则。

---

## `6` fail2ban

| 项 | 行为 |
|---|---|
| `1` 应用 / 重新应用 | 未装则 `apt-get install -y fail2ban` → **端口闸门**（`sshd -T` 读不到端口即拒绝写 jail）→ 逐项询问参数（默认取 `jail.local` 现值，缺失用 86400/600/3）→ 备份并原子写 jail（自动透传保留既有 `ignoreip`）→ enable + restart → 轮询 `fail2ban-client status sshd`（最多 10 秒） |
| `2` 查看状态详情 | `jail.local` + 封禁列表 + 服务日志末 20 行 |
| `3` 修改参数 | 当前值来自 `jail.local`；未变化则不改；确认后备份并原子写 jail（自动透传保留既有 `ignoreip`）并重启，端口同样先校验 |
| `4` 封禁 / 解封 IP | `fail2ban-client set sshd banip\|unbanip`，经 `v_ip` 校验支持 IPv4 与 IPv6（非法输入拒绝且不调用 `fail2ban-client`） |
| `5` 管理白名单（ignoreip） | 查看与增删 `jail.local` `[sshd]` 的 `ignoreip`（支持 IPv4/IPv6/CIDR，首次追加默认保留 `127.0.0.1/8 ::1`，移除回环前强制警告确认）；写入前同样过 `sshd` 端口 fail-closed 闸门、`backup_file` 并保留 `bantime`/`findtime`/`maxretry`，原子写后重启并验证 jail 就绪 |

**表头五行**：服务状态、jail 状态与封禁数、`jail.local` 生效参数、白名单（`ignoreip`）、jail 端口 vs sshd 实际端口（读不到显示"未知"）。

**为什么 fail closed**：让 fail2ban 盯一个 sshd 没在监听的端口是静默失效，比拒绝写入更危险。

---

## `7` Swap

独立风格模块：`set -uo pipefail`（无 `-e`）、自有 helper（`swap_ask_option` / `swap_ask_value`，结果写入 `SWAP_ANSWER`）、`trap swap_cleanup EXIT`；在子 shell 中运行，选项与 trap 不外泄。y/n 一律走公共 `ask_yesno`（swap 段不再有独立实现）。只管理 swap **文件**，不碰分区；不支持 btrfs/ZFS 上的 swap 文件；容器内无法启用 swap。

`run_swap_auto <大小MB>` 是标准初始化第 7 步用的无交互路径：同样的子 shell 契约 + `swap_auto_create`，跳过 btrfs/ZFS、容器（OpenVZ/LXC/docker/podman/nspawn）、空间不足、`/swapfile` 已存在但 fstab 无条目这几种情况（返回 0，由调用方继续后续步骤）；`/swapfile` 已存在且 fstab 有条目时只做 `swapon` 复活，不重建。两条成功路径都会调用 `swap_auto_swappiness` 把 `vm.swappiness` 设为 10。

| 项 | 行为 |
|---|---|
| `1` 查看状态 | 内存 / swap / swappiness / `/proc/swaps` / fstab 条目 |
| `2` 创建 / 替换 | 已有 swap 则先确认替换并删除；大小选项（1/2/4/8G + 自定义，按内存推荐）；路径校验 + btrfs/ZFS 拒绝 + 空间检查；可选同时调 swappiness；确认后 `fallocate`（退化 `dd`）→ `chmod 600` → `mkswap` → `swapon` → 写 fstab |
| `3` 调整 swappiness | 0–100，写 `/etc/sysctl.d/99-swappiness.conf` 并 `sysctl -p` |
| `4` 关闭并删除 | 候选 = 已启用 + fstab 残留条目；逐个确认；全部删完后可选移除 swappiness 配置（运行时回 60） |

**fstab 安全链**：备份到 `${BK_ROOT}/<时间戳>/fstab[.N]` → 记录 `findmnt --verify` 基线 → 修改 → 再校验 → 失败且基线正常则自动恢复。同秒同目录已有同名备份时顺延序号，绝不覆盖旧备份。

---

## `8` 网络与 BBR

- **BBR（绝对只读）**：显示当前 `tcp_congestion_control` / `default_qdisc`，以及 `/etc/sysctl.d/99-bbr.conf` 是否存在（该文件由用户按外部说明自行写入，本程序不创建）。`1` 打印外部来源与风险说明（`bbr_external_notes`，站点常量 `BBR_SITE`）；`2` 只读查看当前 sysctl 值与文件内容。不内置参数集、不写 sysctl；终检仍把 `tcp_congestion_control` 不是 `bbr` 标黄。
- **出站优先级（`/etc/gai.conf`）**：顶部状态栏显示 `出站优先`（`gai_state`，只读检测 `${GAI_CONF}` 中是否存在未注释的 `precedence ::ffff:0:0/96 100`）。`3` 交互确认后切换 IPv4 优先 / 系统默认（IPv6 优先）：仅维护 glibc 的 `precedence ::ffff:0:0/96 100` 行，**绝不通过 sysctl 禁用 IPv6**；文件存在时先 `backup_file` 备份，再通过同目录临时文件 + 原子 `mv` 替换并保留其余规则（新建时权限 `644`），写完后重读 `${GAI_CONF}` 复查。

---

## `9` 终检与报告 / 排障

只读，严禁外连公网 API；所有探针在命令缺失、非 systemd 环境或无记录时均优雅降级并返回 0。子菜单顶部额外显示当前有效备份快照份数，并提供九项：
- `1` 运行终检并生成报告（只读检查）；
- `2` 查看当前 `/root/vps-init-report.md`；
- `3` 本机硬件、流量与监听端口概览（只读）：纯本地采集主机名、发行版（`/etc/os-release`）、内核/架构（`uname`）、CPU 型号与核数（`/proc/cpuinfo` / `nproc`）、负载（`/proc/loadavg`）、运行时长（`/proc/uptime`）、内存与 Swap（`free -m`）、挂载点使用率（`df -h`）、网卡地址（`ip -br addr`）、网卡累计收发流量（`/proc/net/dev`）与监听端口进程（`ss -tulnp`）；缺工具或文件时降级显示“不可用”；
- `4` 服务异常与登录审计排障（只读）：展示 `systemctl --failed --no-pager` 失败单元、关键服务（`ssh`、如启用则含 `ssh.socket`、`ufw`、`fail2ban`、`unattended-upgrades`、`cron`）的 `is-active`/`is-enabled` 状态、`last -n 10` 近期登录、`lastb -n 10` 失败登录以及 `journalctl -u ssh -u sshd -n 200 --no-pager` 中的认证失败摘要；
- `5` 按服务名查看近期日志（只读）：`v_unit_name` 校验服务单元名（空回车取消），调用 `journalctl -u <unit> -n 50 --no-pager` 输出最近 50 行；
- `6` 磁盘大目录定位（只读）：`v_scan_path` 校验绝对目录路径（默认 `/`），优先调用 `BASE` 预装的 `ncdu -r -x <path>` 只读交互扫描；缺 `ncdu` 或退出异常时降级运行 `du -x -h -d 1 <path> | sort -hr` 取 Top 20；
- `7` 定时任务总览（只读）：展示 `systemctl list-timers --all --no-pager`、root 与当前管理员（由 `auto_detect_admin` 探测且非 root）的 `crontab -u <user> -l` 有效任务行，以及 `/etc/cron.d/` 下非隐藏文件的有效任务概览；
- `8` 进程资源 Top 与 OOM 排查（只读）：展示 `ps` 内存 Top 10（`--sort=-%mem`）与 CPU Top 10（`--sort=-%cpu`，不支持 `--sort` 时回退），并从 `journalctl -k -n 500` 检索大小写无关的 OOM Killer 关键字（`Out of memory` / `Killed process` / `oom-killer` / `invoked oom-killer` / `oom_reaper`，限最近 20 条）；非 systemd、`journalctl` 缺失或失败时降级到 `dmesg -T` / `dmesg`，均缺失或无权限时优雅提示返回 0；
- `9` 备份浏览与差异对比中心（只读）：按时间倒序列出 `${BK_ROOT}` 下合法 `YYYYmmdd-HHMMSS` 备份快照及内部文件（忽略非时间戳目录/文件，空目录优雅提示），通过静态路径映射表（覆盖 `01-hardening.conf`、`sshd_config`、`jail.local`、`20auto-upgrades`、`fstab`/`fstab.*`、`99-swappiness.conf`、`gai.conf`、`localtime`、`hosts`、`99-limit.conf` 与 `sudoers.d/<用户>`；`authorized_keys` 提示按所属用户手工处理）支持查看 `diff -u` 差异或备份完整内容并展示可复制的人工恢复命令，**不执行自动回滚**；当前文件或 `diff` 缺失时自动降级展示备份内容。

**红灯**：`passwordauthentication` / `permitrootlogin` 不为 `no`；sshd 端口不可读；ufw 未安装/未启用/未放行当前 SSH 端口；fail2ban 未安装/未运行/jail 端口未写或与 sshd 不一致；`20auto-upgrades` 未启用；needrestart 未安装。

**黄灯**：swap 未启用、BBR 未启用、NTP 未激活、根分区 ≥90%、存在 `reboot-required`、**历史端口无法自动判定**（提示人工核对规则列表）。

**输出**：屏幕绿/红/黄逐项 + `/root/vps-init-report.md`（脚本版本 `v${APP_VERSION}`、主机、时间、发行版、当前系统状态、完整 ufw 规则、检查结果）。写入失败时明确报告路径不可写。有红灯返回 1。

---


## 手动步骤（无脚本）

| 步骤 | 内容 |
|---|---|
| 上机前 | 查系统、记 SSH 端口、建 Snapshot、生成密钥、国内换源、可选 bench.sh |
| 时区/NTP | `timedatectl list-timezones` 中任一有效时区 + 确认 NTP active（标准初始化只检查，不自动修改 NTP） |
| Docker | 可选通过主菜单 `2` 项 `7` 受控拉起或手动执行 `linuxmirrors.cn/docker.sh`，**必须选不关闭防火墙** |
| 收尾 | 核对报告 + 创建最终 Snapshot |
