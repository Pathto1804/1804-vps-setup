# 功能清单

基础入口 `00-tui.sh`。本节按**主菜单编号**排列：每项写清状态来源、动作、写哪些文件、失败语义与验证口径。菜单编号与脚本实际输出一致，改菜单必须同批更新本节与 README。

启动本身不写任何文件；传入 `--version`/`-v` 或 `--help`/`-h` 时在前置 root/TTY 校验与运行时互斥锁之前直接输出版本或帮助并退出（`rc=0`，未知参数返回 `rc=2`）。`00-tui.sh` 通过进程替换 `bash <(...)` 运行时脚本名兜底回退为 `00-tui.sh`，非 root 提权提示统一引导 `sudo -i`；通过前置检查后获取 `/run/1804-vps-tui.lock` 并发互斥锁（优先 `flock -n`，缺失时降级原子 `mkdir` 锁目录）。所有写操作都必须由用户在子菜单里显式选择，关键配置变更通过 `audit_log` 写入原生系统日志（`logger -t 1804-vps-tui`，缺失时静默降级）。ComfyUI 入口 `comfyui-tui.sh` 的菜单见 [`comfyui-docs/codewiki/features.md`](../../comfyui-docs/codewiki/features.md)。

---

## 主菜单

顶部渲染 4 行纯 ASCII `1804 VPS` Banner（`<=52` 列）+ 实时状态面板（`>=78` 列且左列不挤占时 4×2 双栏，否则单列）+ `[0]` 与 `1`–`9`（菜单一览见根 [`README.md`](../../README.md#主菜单)）+ `q) 退出`。主菜单复用已探测原生状态动态统计安全基线待办项数（自动更新、管理员与公钥、SSH 加固含键盘交互、UFW、fail2ban），并在 `[0]` 与对应模块行尾显示淡色提示。视觉层遵循[渲染降级契约](terms.md)（纯 ASCII 渲染无残余 Unicode，开放式区块与 `[OK]`/`[!]`/`[-]`/`[X]` 徽章；`0` 带进度条，`7` Swap 统一纯 ASCII 盒框并保留子 shell 隔离）。空回车主菜单重问，子菜单 `0`/空回车返回。

---

## `0` 标准初始化

无参数、只由主菜单 `0` 调用。开始前（询问换源与 Snapshot 确认之前）先调用纯只读 `standard_init_preview()` 以紧凑纯 ASCII 盒框展示第 1–9 步当前原生状态与「达标 / 待变更 / 可选」徽章（零写盘、零外网、不增加阻塞确认）。按固定顺序执行（每步渲染 `[1/9]`–`[9/9]` 字符进度条区块头，完成时输出紧凑状态回执），逐项读原生状态，**只修改未达标项**；已有状态满足要求时打印"已满足"并跳过写入。没有任何进度标记或私有状态文件，失败后重跑由当前系统状态续接。

| 步 | 动作 | 停点 |
|---|---|---|
| 1 | 一开始询问是否换源；显示环境与当前 SSH 端口 | 必须确认初始 Snapshot、安全组端口、密钥；换源选择在 Snapshot 确认后展示免责声明与命令并询问是否直接执行（默认否，也可手动完成），拒绝 Snapshot 即中止且不改系统 |
| 2 | `apt-get update`；`apt-get -s full-upgrade` 有事务才 `full-upgrade -y`；补齐 `BASE`（安装前确认）；默认额外工具全装时自动跳过提问（`base_do_extra --skip-if-default-installed`，仍有缺失时提示待补齐后支持 `+包名`/`-包名` 选装）；`ua_enable`；可选配置 `journald` `100M` 上限（`base_do_journald_init`）；`maybe_reboot`（按 `SCRIPT_RUN_MODE` 动态打印 `raw` 或本地脚本续跑命令） | 需要重启时询问，选重启即结束并给出续跑命令；拒绝安装必要包则中止后续步骤 |
| 3 | 检查当前时区、NTP 与主机名 `hosts` 映射；默认保持当前时区，选否则在同一流程中重选（常用预设或自定义 IANA 时区）；NTP 未 active 时询问是否调用 `ntp_do_repair`；询问是否保持当前主机名（选否复用 `hostname_do_set`） | 时区须是 `timedatectl list-timezones` 返回的有效值；修改后重新校验时区；NTP 仍未 active 即中止（硬门槛）；当前 RFC 1123 主机名缺 `/etc/hosts` 映射时提示确认（默认 `y`）补写 `127.0.1.1` |
| 4 | 固定选择器列出可登录用户（`0` 创建新用户，已有用户按字典序从 `1` 开始）→ `adduser --disabled-password` + 复查存在性 + 加入 sudo 组 → 新建用户默认询问并生成 22 位随机强密码 → 既有密码用户复查 / sudo 免密 → 公钥（手动粘贴或 GitHub 拉取，含 `sk-` 硬件密钥）；已有公钥时在闸门前只读展示编号与 SHA256 指纹/注释摘要（复用 `_ak_format_line`） | 使用高危闸门框并纯本地预填连接地址，必须在新终端强制公钥登录并通过 `sudo -v`；答 `y` 时二次断言 `ak_count > 0`；答 `n` 进入原地修复菜单（`1` 追加 / `2` 删除 / `3` 查看 / `4` 回闸门且拦截空公钥 / `0` 或空回车提示后中止）；有效 `AllowUsers` 仅允许 root 或未包含当前管理员用户时停止，不写 SSH 加固配置 |
| 5 | 读 sshd 实际端口；22/2222 时给随机建议并要求确认/输入目标端口，已是自定义端口则沿用 → `fw_prepare_for_ssh` → `ssh_harden --key-verified` | 单用户沿用第 4 步密钥验证（跳过重复闸门一），多用户白名单仍过闸门一；闸门二使用高危闸门框与纯本地 IP 预填，拒绝时旧端口规则保留且中止；通过后输出 `~/.ssh/config` 片段 |
| 6 | jail 未就绪或端口不一致才 `f2b_apply --quick`（展示默认参数并支持一键确认，选否转逐项输入） | 读不到 sshd 端口或 jail 未就绪即中止 |
| 7 | swap 未启用时按内存定档（≤2048MB → 2048，否则 4096）自动创建 `/swapfile` 并设 `vm.swappiness=10`（`run_swap_auto`） | 一次确认；btrfs/ZFS、OpenVZ/LXC、`/swapfile` 已存在但 fstab 无条目、空间不足等情况说明原因后跳过并继续 |
| 8 | 显示拥塞控制与 qdisc；已为 `bbr` 打印已满足并跳过；否则探测内核支持（`bbr_kernel_supported --load`） | 支持时询问是否启用标准两行原生 BBR（默认 `n`，失败只 warn 继续）；不支持时说明原因并跳过 |
| 9 | 复核自动更新 → Docker 询问（说明支持 LinuxMirrors 与官方 APT 仓库及 `-p` 绕过 UFW 警示，确认后调用 `base_do_docker`，默认跳过）→ 三档分层终检 → 无红灯输出完成回执并提示创建最终 Snapshot | 有红灯仅告警不打完成回执 |

`fw_prepare_for_ssh` 的细节：ufw 未启用时写默认策略（deny incoming / allow outgoing）；迁移期临时放行当前端口；放行目标端口；**仅首次初始化（ufw 未启用）时**先问是否放行 80/443（默认否），再问额外端口列表（可留空=不放行，仅 `tcp`）。业务端口统一经 `fw_allow_business_port`：**每次放行前重新取一次规则快照**（`fw_refresh`），已存在就跳过——跨步骤沿用旧快照会重复执行 `ufw allow` 并谎报"已放行"。启用前自检目标端口在规则里，否则拒绝 `enable`。

---

## `1` 系统换源

展示当前生效 APT 源地址（解析 `sources.list`、`sources.list.d/*.list` 与 DEB822 `*.sources`）及首条 `http(s)` 源轻量连通性探测结果（超时/缺 `curl` 不报错中断），随后显示 [LinuxMirrors](https://linuxmirrors.cn/main.sh) 来源、完整免责声明、Snapshot 提醒和命令 `bash <(curl -fsSL https://linuxmirrors.cn/main.sh)`，询问是否立即执行（默认否）：确认风险后先自动通过 `backup_file` 备份上述 APT 源配置，再检查/安装 `curl` 并拉取执行；取消则由用户自行决定是否手动运行。脚本不是本项目提供或维护的工具；本项目未完成其当前在线版本的全量安全审计。标准初始化开始时同样询问是否换源，Snapshot 确认后走相同确认/执行或手动兜底流程；若继续标准流程，应在第三方脚本里跳过软件包升级。

## `2` 系统更新与基础工具

| 项 | 行为 |
|---|---|
| `1` 刷新索引并升级系统 | `apt_update_index`（失败即中止动作）→ `apt_pending_count` 为 0 则只提示"已是最新"→ 否则 `full-upgrade -y` → `maybe_reboot`（需重启且选是时打印重连续跑命令） |
| `2` 补齐必要包 | `missing_pkgs ${BASE}`，为空则"已满足"；有缺失时先显示缺失列表并确认，回答否不安装；确认后只装缺的 |
| `3` 选择并安装可选工具 | 回车取 `TOOLS_EXTRA_DEFAULT`（权威清单见 `00-tui.sh` 与根 `README.md`），支持 `+包名`/`-包名` 基于默认增减（不可与普通包名混用），`none` 不装；只装缺的 |
| `4` 启用自动安全更新 | `20auto-upgrades` 两行已为 `"1"` 则跳过写入，否则先备份再写；`systemctl enable --now apt-daily.timer apt-daily-upgrade.timer`；随后检查并引导写入独立片段 `/etc/apt/apt.conf.d/51unattended-upgrades-1804` 开启旧内核与无用依赖自动清理（已满足或 `50unattended-upgrades` 已开启时跳过，菜单状态栏同步展示） |
| `5` 系统安全清理 | `apt-get -s autoremove` 预览孤立包（有则二次确认默认 `n` 后经 `apt_run autoremove -y` 执行）→ 确认经 `apt_run clean` 清理 `/var/cache/apt/archives`（默认 `y`）→ running systemd 且有 `journalctl` 时可选 `--vacuum-time=7d --vacuum-size=100M`（默认 `n`） |
| `6` journald 日志上限 | 非 systemd 或缺 `journalctl` 降级跳过返回 0；否则提供预设（`100M`/`200M`/`500M`）、自定义（`>=16M` 的 `M`/`G`）或移除 drop-in；先 `backup_file` 并原子替换 `/etc/systemd/journald.conf.d/99-limit.conf`（`644`），重启 `systemd-journald` 并复查（标准初始化第 2 步复用 `base_do_journald_init` 可选一键设 `100M`） |
| `7` 安装 / 配置 Docker | 只读展示 `docker_state`、`docker_log_rotation_state` 与 `UFW` 状态、免责声明与安全提醒（`docker` 组等价 root 及 `-p` 默认绕过 UFW 暴露公网警示）。提供 4 项：`1` LinuxMirrors 安装/升级（`--close-firewall false`）；`2` LinuxMirrors 仅换加速（`--only-registry`）；`3` Docker 官方 APT 仓库安装/升级（仅限 Debian/Ubuntu，下载 `${DOCKER_DOWNLOAD_BASE}/<id>/gpg` 至 `${DOCKER_KEYRING}`、原子写 `${DOCKER_APT_LIST}`、`apt_run` 安装官方套件并启服务）；`4` 配置容器默认日志轮转上限（预设 `10m×3` / `50m×3` / `100m×5` 或自定义，`jq`/`python3` 安全合并校验 `${DOCKER_DAEMON_JSON}`，拒绝盲覆盖非法旧 JSON；运行中 `reload` 失败回退 `restart`，校验或重载失败自动回滚）。选项 `1`–`3` 执行前后均比对 `fw_state_quick` 与 `sshd_port` |
| `8` 刷新待升级包计数 | 菜单状态栏通过进程内缓存（`APT_PENDING_CACHE`/`APT_PENDING_CACHED`，不落盘）复用 `apt_pending_count`；`apt_update_index`/`apt_full_upgrade`/`install_missing_base`/`base_do_extra`/`base_do_clean`/`docker_install_official` 成功后自动失效；本项触发即时失效并重新模拟检测 |

**写**：`/etc/apt/apt.conf.d/20auto-upgrades`、`/etc/apt/apt.conf.d/51unattended-upgrades-1804`、`/etc/systemd/journald.conf.d/99-limit.conf`、apt 包集合与缓存（所有实际 APT 写操作统一经带 `DPkg::Lock::Timeout=60` 的 `apt_run`）、可选 systemd journal；项 `7` 选项 `1`/`2` 由 LinuxMirrors 写入 Docker 套件与加速配置，选项 `3` 写入 `/etc/apt/keyrings/docker.asc` 与 `/etc/apt/sources.list.d/docker.list` 并安装官方套件，选项 `4` 受控合并写入 `/etc/docker/daemon.json`。
**不写**：不装 tcpdump/strace/sysstat，不直接修改 `/etc/systemd/journald.conf`，不使用 `get.docker.com` 便利脚本，不自动将用户加入 `docker` 组。

---

## `3` 主机名、时区与时间同步

顶部状态栏实时展示主机名（`hostname` / `/proc/sys/kernel/hostname`，若 `/etc/hosts` 未映射回环地址则标黄提示 `hosts 未映射`）、当前时区（`timedatectl`）、当前系统时间与 NTP 三态（`active（时钟已同步）` / `active（时钟尚未同步）` / `未 active`）。标准初始化第 3 步不静默修改主机名或 NTP，仅在用户显式确认后可选复用本菜单内置的 `ntp_do_repair` 与 `hostname_do_set`（以及缺失 `/etc/hosts` 回环映射时确认同步 `127.0.1.1`）：

| 项 | 行为 | 写什么 |
|---|---|---|
| `1` 修改时区 | 提供 `Asia/Shanghai（推荐）`、`UTC`、`Asia/Tokyo`、`Asia/Singapore`、`Europe/London`、`America/New_York` 六个预设及第 `7` 项自定义 IANA 时区名称（`v_timezone_opt` 校验，非法原地重问，空回车取消）；先 `backup_file ${LOCALTIME_FILE:-/etc/localtime}`，再 `timedatectl set-timezone` 并复查，失败时不自动回滚 | `/etc/localtime` |
| `2` 修改主机名 | 校验 RFC 1123 主机名（1–64 字符，点分标签 1–63 字符，禁止首尾连字符/下划线/空格）；输入相同主机名但 `/etc/hosts` 缺少映射时可确认补齐 `127.0.1.1`；若检测到 `/etc/cloud/cloud.cfg` 存在且最终 `preserve_hostname` 非 `true`，在改名前后警告重启可能被 `cloud-init` 重置并给出 `99-preserve-hostname.cfg` 命令；确认修改时调用 `hostnamectl set-hostname`（非 systemd 降级原子写 `/etc/hostname` + `hostname`），先 `backup_file` 再原子更新 `/etc/hosts` 的 `127.0.1.1` 行（保留其余条目与注释）并复查 | 主机名、`/etc/hosts` |
| `3` 启用 / 修复 NTP | 已为 `active` 且时钟已同步则跳过；已为 `active` 但未同步则展示 `timedatectl status` 与 UDP 123 / 容器排查建议（返回 0）；非 systemd 或缺 `timedatectl` 降级返回 0；优先探测已安装的 `chrony`/`chronyd`/`ntpsec`/`ntp`/`systemd-timesyncd` 并确认启用（无现成服务时需用户显式确认才安装 `systemd-timesyncd`），开启后复检 `ntp_active` 与 `ntp_synced`（仍未激活时输出 `timedatectl status` 与排查建议并返回 1） | 时间同步服务状态 |

## `4` 用户、密码、sudo 和密钥

管理员选择器只接受已存在的非 root 可登录用户，或固定的创建新用户入口。可登录普通用户来源为 UID 1000–59999 且 shell 非 nologin/false；显示时按字典序排列。

进入菜单 `4` 时，顶部状态区实时展示当前目标用户的登录密码、`sudo` 组归属（`id -nG`）、`sudo` 免密（`sudo -l -U`）、公钥数与 SSH `AllowUsers` 命中状态（`sshd -T`）。进入菜单 `4` 项 `1` 和标准初始化第 4 步时，`0` 永远表示创建新用户，已有用户从 `1` 开始编号；选择 `0` 后输入用户名并确认，再执行 `adduser`、复查 `user_exists`。菜单 `4` 项 `1` 新建时询问是否加入 `sudo` 组（默认 `y`）；**标准初始化第 4 步仍强制加入 `sudo` 组**，且有效 `AllowUsers` 只列 root 时流程停止，不自动改 SSH 配置。菜单 `4` 本身绝不自动改写 `sshd` 配置，也不管理 `UID < 1000` 系统账号（仅项 `2` 与项 `7` 涉及 `root`）。

> 历史缺陷：早期版本用 `v_user` 格式校验就接受用户名，导致“幽灵账号”——此后 `chpasswd`、`sudo -l`、`authorized_keys` 全部对着不存在的账号执行，`chpasswd` 报 PAM `Authentication token manipulation error`。

| 项 | 行为 | 写什么 |
|---|---|---|
| `1` 切换 / 新建用户 | 复用 `select_admin_user --allow-new`；已有用户直接切换；新建时 `adduser --disabled-password` + 复查 `user_exists`，随后询问是否加入 `sudo` 组（默认 `y`），再询问是否生成并设置 22 位随机强密码（默认 `y`，`chpasswd` 后复查 `passwd -S = P`，拒绝则不设密并提示可去项 2），失败则 `die_action` 并恢复原目标 | 系统账户、`sudo` 组、系统密码 |
| `2` 设置或修改密码（含 root / 锁定） | 提示 `/etc/shadow` 仅存单向哈希、无法反查明文；可选目标为当前管理用户或 `root`；支持手动 `passwd`、22 位随机密码（先 `chpasswd` 并复查 `passwd -S = P` 生效后再以独立纯 ASCII 盒框突出展示密码并 `unset` 不留存，交互终端暂停等待确认保存）、`passwd -l` 锁定与 `passwd -u` 解锁，写后均复查 `passwd -S`（标准初始化第 4 步仍沿用直接对 `ADMIN_USER` 设密的 `user_do_password`） | 系统密码（`/etc/shadow`） |
| `3` sudo 权限与免密管理 | 子菜单支持两项：① 加入 / 移出 `sudo` 组（**硬拦截**：禁止将 `AllowUsers` 中唯一的非 root 管理员移出 `sudo` 组）；② `NOPASSWD` 免密开关（用 `sudo -l -U` 判断有效权限，`unknown` 拒绝；开启时先在 `${SUDOERS_D_DIR}/.<用户>.tmp.*` 写临时文件并 `chmod 0440`/`chown root:root`（仅 `EUID==0` 强制 `chown`），经 `visudo -cf` 预检通过后备份并原子 `mv`，再经 `visudo -c` 与 `sudo_state` 复核，失败回滚/删除并记 `audit_log`；关闭只删本项目管理的文件并重查） | `sudo` 组 / `/etc/sudoers.d/<用户>` |
| `4` 追加公钥 | 子菜单支持 ① 手动粘贴（逐行过 `v_pubkey`，支持 `ssh-`/`ecdsa-` 及 `sk-ssh-`/`sk-ecdsa-` 硬件密钥，非法行跳过，自动与已有公钥及批内重复去重，全重复不改文件）或 ② 从 GitHub 拉取（`v_github_user` 校验后请求 `${GITHUB_KEYS_BASE_URL}/<user>.keys`，优先 `ssh-keygen -lf` 展示指纹，核对确认后去重追加） | `authorized_keys` |
| `5` 删除公钥 | 列表与删除前确认均优先通过 `ssh-keygen -lf` 展示 SHA256 指纹、类型与注释（失败降级截断文本）；**防锁死硬拦截**：当已禁密码且当前管理员为 `AllowUsers` 唯一非 root 管理员、选中有效公钥且删除后有效公钥归零时拒绝删除；按行号删除原始行，其余行原样保留 | `authorized_keys` |
| `6` 查看 authorized_keys | 只读（优先 `ssh-keygen -lf` 展示 SHA256 指纹、类型与注释，缺失或注释行优雅降级） | — |
| `7` 查看系统用户总览（只读） | 列出 `root` 与全部可登录普通用户（UID 1000–59999，shell 非 nologin/false）的用户名、UID、`sudo` 组、密码状态（`passwd -S`）、`sudo` 免密、公钥数、`SSH AllowUsers` 标记、在线会话/进程；底部注明 `/etc/shadow` 不可反查明文 | — |
| `8` 删除普通用户（高危） | 仅列可登录普通用户（禁选 `root` 与 UID < 1000）。**三道 fail-closed 硬拦截**：① 禁止删除当前登录操作用户（综合检查 `SUDO_USER` / `logname` / `who`）；② 禁止删除 `AllowUsers` 中唯一的非 root 用户；③ `sshd -T` 失败且全机仅剩该 1 个可登录普通用户时拒绝删除。随后只读检查 `pgrep -u` 活跃进程（有则二次确认）、个人 `crontab`、`${CRON_D_DIR}` 引用与 `${SYSTEMD_UNIT_DIR}` `User=` 服务单元（命中均明确警告）、渲染高危闸门视觉框、要求手动输入用户名全拼确认、询问是否删主目录（默认 `n` 保留）。删除前先 `backup_file` 并删除 `/etc/sudoers.d/<用户>`（删后 `visudo -c`），再执行 `deluser`（缺时退化 `userdel`）；若删的是 `ADMIN_USER` 则清空并重跑 `auto_detect_admin`，若目标在 `AllowUsers` 中则询问是否立即重跑 `ssh_harden` 清理白名单（默认 `n`） | `/etc/sudoers.d/<用户>` / 系统账户 |

**authorized_keys 写法**：先 `backup_file`，再 `install -m 600` 建 `<file>.tmp.$$` → 写入 → `mv -f` 原子替换 → 恢复属主与 700/600。异常退出由 EXIT trap 清理临时文件。**不重建为"缓存里的密钥列表"**。

---

## `5` UFW 与 SSH

仓库里**唯一能锁死登录**的菜单。改动必须真机全链路验收：两次闸门 + 新终端登录 + 终检全绿。

| 项 | 行为 |
|---|---|
| `1` 查看 UFW 状态与规则 | `ufw status verbose` + 带编号规则；未启用时改列 `ufw show added` |
| `2` 添加防火墙规则（放行 / 限速 / 拒绝，支持备注） | 先选动作（`allow` / `limit` / `deny`），再选协议（tcp/udp/两者）、逗号多端口、可选来源 IP/CIDR 及可选备注（`v_ufw_comment_opt`，<=64 字符且禁引号/反斜杠/控制字符），参数数组执行并写 `audit_log`；`fw_has_rule` 在 `ufw show added` 分支兼容 `comment` 后缀 |
| `3` 删除规则（按编号） | 未启用时拒绝（拿不到编号）；`_ufw_rule_matches_ssh_port` 识别 `${sshp}/tcp` 与裸端口等 `ALLOW`/`LIMIT` 入站变体，命中当前 SSH 端口时以高危闸门框警告断连锁死风险并默认 `n` 二次确认 |
| `4` 启用 / 禁用 | 禁用走高危闸门视觉框并二次确认；启用前若 SSH 端口未放行先补上 |
| `5` 修改默认策略 | 入站/出站 × allow/deny；入站 allow 需二次确认 |
| `6` 应用 SSH 加固 | 沿用当前生效端口；已达标则提示"已满足"，不重写、不重启 |
| `7` 修改 SSH 端口并加固 | 新端口先确认 ufw 已放行（未放行可先放行），再走同一加固流程；成功通过闸门二后若检测到 fail2ban 已安装且端口不一致，联动询问是否立即同步更新 `99-1804-sshd.local`（保留 `ignoreip` 与累进封禁配置）并重启验证 |
| `8` 查看生效值与加固文件 | `sshd -T` 关键项（含禁空密、禁 X11 与保活）+ 加固文件 + 全量核心指令 drop-in 覆盖检查（忽略注释行） |
| `9` 从备份恢复 | 列出 `01-hardening.conf`（含同秒 `.[0-9]+` 顺延后缀）备份并预览内容，统一委托菜单 `9` 项 `9` 的 `bk_restore_file` 执行受控恢复（前置 `sshd` 与非空校验、`sshd -t` 失败自动回滚、端口变化 UFW 放行预检与重启确认） |

**`ssh_harden` 顺序**（不可调整）：
1. 断言 `Include` drop-in 已启用；解析 `HARDEN_ALLOWUSERS`（若有效 `AllowUsers` 已存在 >=2 个合法非 root 用户且用户选择沿用则保留多用户白名单，否则断言 `ADMIN_USER` 真实存在且非 root）。
2. 读迁移前实际端口，只保存在本次流程变量里。
3. `ufw_precheck`：UFW `active` 时强制校验目标端口与迁移期旧端口已放行；UFW 未安装或 `inactive` 时警告并要求显式确认外部防火墙已放行。
4. **已达标短路**：加固文件内容与 `sshd -T` 生效值（含 `PermitEmptyPasswords`/`X11Forwarding`/`ClientAliveInterval`/`ClientAliveCountMax`）全部匹配则直接返回，不重写不过闸门。
5. 备份后写 `01-hardening.conf`（`Port` / `PermitRootLogin no` / `PasswordAuthentication no` / `KbdInteractiveAuthentication no`（OpenSSH < 8.7 降级 `ChallengeResponseAuthentication no`）/ `PubkeyAuthentication yes` / `PermitEmptyPasswords no` / `X11Forwarding no` / `ClientAliveInterval 300` / `ClientAliveCountMax 2` / `AllowUsers` / `MaxAuthTries 3`）。
6. `sshd -t` → `sshd -T` 实际端口及禁密码/禁键盘交互/禁 root/禁空密/禁 X11/保活策略比对（不达标还原并中止）→ **闸门一**（高危闸门框）→ 若有 `ssh.socket` 则切回 `ssh.service` → `systemctl restart ssh`。
7. 轮询 `ss -tln` 确认监听（3 秒未监听只警告）。
8. **闸门二**（高危闸门框 + 纯本地 IP 预填，私网地址保留 `<host>` 并提示）：答 `n` 时保留旧端口规则并询问是否立即就地回滚 `01-hardening.conf` 且重启 `ssh` 恢复原端口（默认 `y`，仍返回 1；选 `n` 或回滚校验/重启失败则输出 `${BK_ROOT}/` 人工恢复指引）；答 `y` 才删旧端口临时规则，收口输出可复制的 `~/.ssh/config` 片段。

---

## `6` fail2ban

写入独立 drop-in `/etc/fail2ban/jail.d/99-1804-sshd.local`（`.local` 优先级高于 `jail.local`），绝不覆盖老机器 `/etc/fail2ban/jail.local` 中其他 jail 或全局配置；读取参数时优先读 `99-1804-sshd.local` `[sshd]` 段并回退老机器 `jail.local` `[sshd]` 段，若存在老机器 `[sshd]` 段且尚无独立片段则自动提示并继承参数。

| 项 | 行为 |
|---|---|
| `1` 应用 / 重新应用 | 未装则经 `apt_install_pkgs fail2ban` 安装 → **端口闸门**（`sshd -T` 读不到端口即拒绝写配置）→ 询问参数（标准初始化传入 `--quick` 先展示默认值并支持一键确认；单菜单与自定义路径含可选累进封禁 `bantime.increment`/`factor`/`maxtime`，默认取现值，缺失用 86400/600/3）→ 备份并原子写 `99-1804-sshd.local`（自动透传保留既有 `ignoreip` 与累进封禁）→ enable + restart → 轮询 `fail2ban-client status sshd`（最多 10 秒） |
| `2` 查看状态详情 | 独立片段 `99-1804-sshd.local`、老机器 `jail.local`（若存在，只读）、封禁后端（`fail2ban-client get sshd actions`/`banaction` 回退配置）、封禁列表 + 服务日志末 20 行 |
| `3` 修改参数 | 当前值优先来自 `99-1804-sshd.local` 回退 `jail.local`；支持调整封禁时长/窗口/重试及可选累进封禁开关/系数/上限；未变化则不改；确认后备份并原子写 `99-1804-sshd.local`（自动透传保留既有 `ignoreip`）并重启，端口同样先校验 |
| `4` 封禁 / 解封 IP | 解封时先从 `fail2ban-client status sshd` 提取当前封禁列表供选号或手输（无封禁 IP 时提示并允许手输返回）；`fail2ban-client set sshd banip\|unbanip`，经 `v_ip` 校验支持 IPv4 与 IPv6（非法输入拒绝且不调用 `fail2ban-client`） |
| `5` 管理白名单（ignoreip） | 查看与增删 `[sshd]` 的 `ignoreip`（支持 IPv4/IPv6/CIDR，首次追加默认保留 `127.0.0.1/8 ::1`，移除回环前强制警告确认）；写入前同样过 `sshd` 端口 fail-closed 闸门、`backup_file` 并保留 `bantime`/`findtime`/`maxretry` 与累进封禁配置，原子写 `99-1804-sshd.local` 后重启并验证 jail 就绪 |

**表头六行**：服务状态、jail 状态与封禁数、封禁后端、生效参数（含累进封禁状态）、白名单（`ignoreip`）、jail 端口 vs sshd 实际端口（读不到显示"未知"）。

**为什么 fail closed**：让 fail2ban 盯一个 sshd 没在监听的端口是静默失效，比拒绝写入更危险。

---

## `7` Swap

独立风格模块：`set -uo pipefail`（无 `-e`）、自有 helper（`swap_ask_option` / `swap_ask_value`，结果写入 `SWAP_ANSWER`）、`trap swap_cleanup EXIT`；在子 shell 中运行，选项与 trap 不外泄。视觉层已统一为纯 ASCII 盒框；y/n 一律走公共 `ask_yesno`（swap 段不再有独立实现）。只管理 swap **文件**，不碰分区；不支持 btrfs/ZFS 上的 swap 文件；容器内无法启用 swap。

`run_swap_auto <大小MB>` 是标准初始化第 7 步用的无交互路径：同样的子 shell 契约 + `swap_auto_create`，跳过 btrfs/ZFS、容器（OpenVZ/LXC/docker/podman/nspawn）、空间不足、`/swapfile` 已存在但 fstab 无条目这几种情况（返回 0，由调用方继续后续步骤）；`/swapfile` 已存在且 fstab 有条目时只做 `swapon` 复活，不重建。两条成功路径都会调用 `swap_auto_swappiness` 把 `vm.swappiness` 设为 10。

| 项 | 行为 |
|---|---|
| `1` 查看状态 | 内存 / swap / swappiness / zram 压缩内存设备探测与叠加提示 / `/proc/swaps` / fstab 条目 |
| `2` 创建 / 替换 | **两阶段替换**：第一阶段仅探测现有 swap 并完成容量、路径（允许同路径替换，仍拒绝非 active 冲突文件）、btrfs/ZFS 拦截、有效空间（加回同分区待释放旧文件体积）、swappiness 校验与最终摘要确认；第二阶段确认后先过 `_swap_check_oom_risk` 防 OOM 闸门，再停用删旧并 `fallocate`（退化 `dd`）→ `chmod 600` → `mkswap` → `swapon` → 写 fstab |
| `3` 调整 swappiness | 0–100，经 `atomic_write_file`（自动备份与审计）保留同文件其他项写 `/etc/sysctl.d/99-swappiness.conf` 并 `sysctl -p` |
| `4` 关闭并删除 | 候选 = 已启用 + fstab 残留条目；停用前过 `_swap_check_oom_risk` 低内存防 OOM 闸门；逐个确认；全部删完后可选移除 swappiness 配置（运行时回 60） |

**fstab 安全链**：备份到 `${BK_ROOT}/<时间戳>/fstab[.N]` → 记录 `findmnt --verify` 基线 → 修改 → 再校验 → 失败且基线正常则自动恢复。同秒同目录已有同名备份时顺延序号，绝不覆盖旧备份。

---

## `8` 网络与 BBR

- **原生两行 BBR 开关（已移除第三方站点引流，见 [ADR-0007](../adr/0007-native-bbr-and-docker-official.md)）**：显示当前 `tcp_congestion_control` / `default_qdisc` 及 `/etc/sysctl.d/99-bbr.conf` 是否存在。`1`（`bbr_do_toggle`）：已启用且配置文件存在时经二次确认备份移除并尝试切回 `cubic`（或提示重启恢复默认）；未启用时先经 `bbr_kernel_supported --load` 校验内核支持（不支持拒绝写入），展示严格两行内容（`net.core.default_qdisc = fq`、`net.ipv4.tcp_congestion_control = bbr`），二次确认（默认 `y`）后经 `atomic_write_file` 原子写入并 `sysctl -p` 复查（`bbr` 与 `fq`），失败自动回滚并记审计日志；`2` 只读查看当前 sysctl 值、内核支持情况与配置文件内容。绝不内置任何非标 TCP 调优参数集；终检将 `tcp_congestion_control` 非 `bbr` 归为 `[-]` 可选优化参考（不判黄）。
- **出站优先级与 DNS 验证**：顶部状态栏显示 `出站优先`（`gai_state`，只读检测 `${GAI_CONF}` 中是否存在未注释的 `precedence ::ffff:0:0/96 100`）。`3` 交互确认后切换 IPv4 优先 / 系统默认（IPv6 优先）：仅维护 glibc 的 `precedence ::ffff:0:0/96 100` 行，**绝不通过 sysctl 禁用 IPv6**；文件存在时先 `backup_file` 备份，再通过同目录临时文件 + 原子 `mv` 替换并保留其余规则（新建时权限 `644`），写完后重读 `${GAI_CONF}` 复查。`4`（`net_do_dns_check`，纯本地零外网只读）展示 `${RESOLV_CONF}` 有效行（含符号链接目标）、`resolvectl dns` 摘要（可选降级）、`${GAI_CONF}` 当前状态与生效规则行，以及 `getent ahosts localhost` 本地解析顺序和供用户手动验证双栈域名的参考命令。

---

## `9` 终检与报告 / 排障

只读探针严禁外连公网 API，命令缺失、非 systemd 或无记录时优雅降级返回 0；长只读输出（项 `1`–`5` 与项 `9` 查看/对比）默认直接输出以兼容终端原生滚屏，仅显式设置 `UI_PAGER=1` 时启用 `less -FRX` 分页。子菜单顶部展示有效备份快照份数，提供九项：
- `1` 运行终检并生成报告（经 `verify_do_run_and_remediate` 包装：保持 `run_verify` 本身严格只读非交互并填充 `V_FIX_MODULES`；终检发现红/黄项时提供模块快捷跳转修复与按 `r` 一键复检闭环）；`2` 查看 `/root/vps-init-report.md`；
- `3` 本机硬件、流量与监听端口概览（`/etc/os-release`、`/proc/{cpuinfo,loadavg,uptime,net/dev}`、ARM64 回退 `lscpu`/`CPU part`、`free`、`df`、`ip -br addr`、`ss -tulnp`）；
- `4` 服务异常与登录审计排障（`systemctl --failed`、动态关键服务状态含基础服务 + `apt-daily-upgrade.timer`/NTP + 已安装的 `docker`/`containerd`/`nginx`/`caddy`/`postgresql`/`mariadb`/`mysql`/`redis-server`、**公网非 SSH/Docker 端口**、**特权账号与 sudo**、**自动安全更新近期状态**、`last`/`lastb` 与 SSH 认证失败日志）；
- `5` 按服务名查看日志（`v_unit_name` + 5 种筛选模式：最近 50 条默认 / 最近 200 条 / 仅错误 `-p err -n 100` / 时间范围 `--since` 含安全校验自定义输入 / `-f` 实时追踪在子 shell 重置 `trap - INT`，Ctrl-C 仅退出追踪不杀主 TUI）；
- `6` 磁盘大目录定位（`v_scan_path` + `ncdu -r -x`，缺失降级 `du -x -h -d 1` Top 20）；
- `7` 定时任务总览（`systemctl list-timers --all`、root 与当前管理员 `crontab`、`/etc/cron.d/`）；
- `8` 进程资源 Top 与 OOM 排查（`ps` 内存/CPU Top 10，`journalctl -k -n 500` 检索 OOM 关键字限 20 条，降级 `dmesg`）；
- `9` 备份浏览与受控恢复中心：按时间倒序列出 `${BK_ROOT}` 下合法 `YYYYmmdd-HHMMSS` 快照及实际备份文件（自动排除隐藏 `.*.path` 元文件）；目标路径优先读取同目录 `.<saved_name>.path` 元数据，缺失时回退静态映射（`authorized_keys` 有元数据时展示精确目标路径与 `chmod 600` 恢复命令，无元数据时提示手工确认所属账号）。支持 Unified Diff 着色对比、完整内容查看及人工恢复命令；白名单扩展至 **`01-hardening.conf`、`jail.local`、`99-1804-sshd.local`、`99-limit.conf`、`99-swappiness.conf`、`gai.conf`、`hosts`、`20auto-upgrades`、`51unattended-upgrades-1804`、`99-bbr.conf`、`daemon.json`**（兼容同秒 `.[0-9]+` 顺延后缀，前置静态校验 + 临时快照 + `BK_ROOT` 备份 + 原子写盘 + 复查/重载失败自动回滚，并写入系统审计日志）。

**终检三档分层**：
- **安全基线（红灯 `[X]`，有则 `rc=1`）**：`passwordauthentication` / `permitrootlogin` / 自适应键盘交互认证（`kbdinteractiveauthentication` 或 `challengeresponseauthentication`）不为 `no`；sshd 端口不可读；ufw 未安装/未启用/未放行当前 SSH 端口；fail2ban 未安装/未运行/活跃配置（`99-1804-sshd.local` 优先回退 `jail.local`）端口未写或与 sshd 不一致；`20auto-upgrades` 未启用；needrestart 未安装。
- **运维告警与安全审计（黄灯 `[!]`）**：NTP 未激活或已激活但时钟未同步、根分区 ≥90%、存在 `reboot-required`、除 root 外其他 UID 0 账号、发现 Docker 映射公网监听端口（绕过 UFW 风险）。另以 `[-]` 记录非 Docker 公网监听端口与自动更新近期状态。
- **可选优化与人工复核参考（`[-]`）**：Swap 未启用、BBR 未启用、历史端口需人工核对。

**输出**：三档分层屏幕输出 + 纯本地 `~/.ssh/config` 片段 + 覆写前内存对比旧报告输出「较上次终检变化」（基线漂移摘要，无私有状态文件）+ 同目录临时文件 `chmod 600` 原子写入 `/root/vps-init-report.md`（版本、主机、时间、发行版、系统状态、特权账号与公网端口审计明细、完整 UFW 规则、检查结果、`~/.ssh/config` 片段）。写入失败明确提示。

---


## 手动步骤（无脚本）

| 步骤 | 内容 |
|---|---|
| 上机前 | 查系统、记 SSH 端口、建 Snapshot、生成密钥、国内换源、可选 bench.sh |
| 时区/NTP | `timedatectl list-timezones` 中任一有效时区 + 确认 NTP active（标准初始化仅在用户确认后可选复用内置修复） |
| Docker | 可选通过主菜单 `2` 项 `7` 使用官方 APT 仓库（推荐海外）、LinuxMirrors 脚本（推荐国内，选不关闭防火墙）安装，并可受控配置 `/etc/docker/daemon.json` 日志轮转上限 |
| 收尾 | 核对报告 + 创建最终 Snapshot |
