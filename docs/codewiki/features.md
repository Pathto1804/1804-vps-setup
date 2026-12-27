# 功能清单

基础入口 `00-tui.sh`。本节按**主菜单编号**排列：每项写清状态来源、动作、写哪些文件、失败语义与对应源码模块。菜单编号与脚本实际输出一致，改菜单必须同批更新本节与根 [`README.md`](../../README.md#主菜单)。

启动不写业务文件：`--version`/`-v` 与 `--help`/`-h` 在 root/TTY 校验与运行时互斥锁之前直接退出（`rc=0`，未知参数 `rc=2`）。`bash <(...)` 运行时脚本名兜底为 `00-tui.sh`，非 root 提示 `sudo -i`；前置检查通过后获取易失 `/run/1804-vps-tui.lock`（优先 `flock -n`，缺失降级原子 `mkdir` 锁目录）。所有写操作须在子菜单显式选择，关键配置变更经 `audit_log` 写入 `logger -t 1804-vps-tui`（缺失静默降级）。ComfyUI 入口见 [`comfyui-docs/codewiki/features.md`](../../comfyui-docs/codewiki/features.md)。

## 主菜单

顶部渲染 4 行纯 ASCII `1804 VPS` Banner + 实时状态面板（`>=78` 列且左列不挤占时 4×2 双栏，否则单列）+ `[0]`、`1`–`9` 与 `q` 退出（`src/00-tui/90-main.sh`）。复用已探测原生状态动态统计安全基线待办（自动更新、管理员与公钥、SSH 加固含键盘交互、UFW、fail2ban）。视觉层遵循[渲染降级契约](terms.md)（纯 ASCII、开放式区块、`[OK]`/`[!]`/`[-]`/`[X]` 徽章）。空回车主菜单重问，子菜单 `0`/空回车返回。

## `0` 标准初始化

只由主菜单 `0` 调用（`src/00-tui/85-standard_init.sh`）。开始前先调只读 `standard_init_preview()` 展示第 1–9 步当前状态徽章（零写盘、零外网）。按固定顺序 `[1/9]`–`[9/9]` 执行，**只修改未达标项**，无私有进度文件，失败重跑由系统状态续接。

| 步 | 动作 | 停点 |
|---|---|---|
| 1 | 显示环境概览与当前 SSH 端口，确认初始 Snapshot 后再询问是否换源（默认否） | 须确认初始 Snapshot、安全组端口、密钥；拒绝 Snapshot 即中止。换源在 Snapshot 后以独立框展示免责声明并询问是否执行（默认否） |
| 2 | `apt-get update`；按需 `full-upgrade -y`；补齐 `BASE`（确认后装）；默认额外工具全装时跳过（支持 `+包名`/`-包名`）；`ua_enable`；可选 `journald` `100M`；`maybe_reboot` | 需重启且选是时打印 `raw`/`local` 续跑命令并退出；拒绝安装必要包中止 |
| 3 | 时区、NTP 与主机名：检查时区、NTP 与 `hosts` 映射；可选重选时区、调用 `ntp_do_repair` 与 `hostname_do_set` | 时区须在 `timedatectl list-timezones` 中；NTP 仍未 active 中止（硬门槛）；缺 `127.0.1.1` 映射时确认补写 |
| 4 | `select_admin_user --allow-new`（`0` 新建，其余按字典序从 `1` 开始）→ 强加 `sudo` 组 → 默认生成 22 位随机强密码 → 公钥（手动或 GitHub，含 `sk-`） | 高危闸门框 + 本地 IP 预填，须新终端公钥登录并 `sudo -v`；答 `y` 断言 `ak_count > 0`，答 `n` 进原地修复菜单；`AllowUsers` 仅含 root 或不含管理员则停止 |
| 5 | 22/2222 给随机建议端口，自定义端口沿用 → `fw_prepare_for_ssh` → `ssh_harden --key-verified` | 单用户沿用第 4 步验证（多用户仍过闸门一）；闸门二拒绝保留旧端口并中止；通过后输出 `~/.ssh/config` 片段 |
| 6 | jail 未就绪或端口不一致才 `f2b_apply --quick` | 读不到 sshd 端口或 jail 未就绪即中止 |
| 7 | swap 未启用时按内存定档（≤2048MB→2048，否则 4096）调 `run_swap_auto` 并设 `vm.swappiness=10` | 一次确认；btrfs/ZFS、容器、`/swapfile` 无 fstab 条目、空间不足时跳过继续 |
| 8 | 显示拥塞控制与 qdisc；未启用 `bbr` 时探测 `bbr_kernel_supported --load` | 支持则问是否写标准两行原生 BBR（默认 `n`，失败 warn 继续） |
| 9 | 复核自动更新 → 可选 Docker（`base_do_docker`，默认跳过）→ 三档终检 | 无红灯打印完成回执与 Snapshot 提醒；有红灯仅告警 |

`fw_prepare_for_ssh`：ufw 未启用时设默认 deny incoming / allow outgoing，临时放行旧端口并放行目标端口；**仅首次启用**问 80/443（默认否）及额外 `tcp` 端口。业务端口统一经 `fw_allow_business_port` 每次 `fw_refresh` 后去重放行。启用前自检目标端口在规则里。

## `1` 系统换源

展示当前生效 APT 源（`sources.list`、`*.list`、DEB822 `*.sources`）与首条 `http(s)` 轻量连通性探测（失败不中断），显示 [LinuxMirrors](https://linuxmirrors.cn/main.sh) 免责声明、Snapshot 提醒与命令（`src/00-tui/20-base.sh`）。确认后（默认否）先 `backup_file` 备份源配置再安装 `curl` 并拉取执行；本项目未审计该在线脚本。

## `2` 系统更新与基础工具

源码：`src/00-tui/20-base.sh`。

| 项 | 行为 |
|---|---|
| `1` 刷新索引并升级 | `apt_update_index` → `apt_pending_count` 为 0 跳过，否则 `full-upgrade -y` → `maybe_reboot` |
| `2` 补齐必要包 | `missing_pkgs ${BASE}`，确认后只装缺的 |
| `3` 可选工具 | 回车取 `TOOLS_EXTRA_DEFAULT`（权威清单见 `00-tui.sh` 与根 `README.md`），支持 `+包名`/`-包名`、`none` |
| `4` 自动安全更新 | 写 `20auto-upgrades`（已为 `"1"` 跳过），启用 `apt-daily*.timer`，引导写 `51unattended-upgrades-1804` 开启旧内核/无用依赖清理 |
| `5` 系统安全清理 | 预览 `autoremove`（默认 `n`）→ 清理 apt 缓存（默认 `y`）→ 可选 `journalctl --vacuum-time=7d --vacuum-size=100M`（默认 `n`） |
| `6` journald 上限 | 预设 `100M`/`200M`/`500M`、自定义（`>=16M`）或移除；备份并原子写 `/etc/systemd/journald.conf.d/99-limit.conf` 后重启复查（非 systemd 跳过） |
| `7` Docker | 展示 `docker_state`、`docker_log_rotation_state`、UFW 状态及 `docker` 组/`-p` 绕过 UFW 警示。3 项（标签前置）：`1` `【国内推荐】`无参原生执行 LinuxMirrors（执行前提醒保留防火墙，原 `--only-registry` 退为顶部参考命令）；`2` `【海外推荐】`官方 APT 仓库（Debian/Ubuntu，写 `/etc/apt/keyrings/docker.asc` 与 `/etc/apt/sources.list.d/docker.list`）；`3` `【运维可选】`受控合并校验 `/etc/docker/daemon.json` 日志轮转（`10m×3`/`50m×3`/`100m×5` 或自定义，`reload`/`restart` 失败自动回滚）。`1`–`2` 前后比对 UFW 与 SSH 端口 |
| `8` 刷新待升级计数 | 进程内缓存 `APT_PENDING_CACHE`（不落盘），包变更自动失效；本项即时重测 |

**写**：`20auto-upgrades`、`51unattended-upgrades-1804`、`99-limit.conf`、apt 包（统一经 `DPkg::Lock::Timeout=60` 的 `apt_run`）、Docker 官方源与 `daemon.json`。**不写**：tcpdump/strace/sysstat、`/etc/systemd/journald.conf`、`get.docker.com`、用户 `docker` 组。

## `3` 主机名、时区与时间同步

源码：`src/00-tui/30-users.sh` / `src/00-tui/20-base.sh`。顶部展示主机名（缺 `/etc/hosts` 映射标黄）、时区、时间与 NTP 三态（已同步 / 未同步 / 未 active）。标准初始化第 3 步仅在确认后复用下列函数：

| 项 | 行为 | 写什么 |
|---|---|---|
| `1` 修改时区 | 6 个预设或自定义 IANA 时区（`v_timezone_opt` 校验）；先 `backup_file` 再 `timedatectl set-timezone` 复查 | `/etc/localtime` |
| `2` 修改主机名 | 校验 RFC 1123；检测 `cloud.cfg` `preserve_hostname` 风险；`hostnamectl`（非 systemd 原子写 `/etc/hostname`）并备份更新 `/etc/hosts` `127.0.1.1` 行 | 主机名、`/etc/hosts` |
| `3` 启用 / 修复 NTP | 已同步跳过；active 未同步给排查建议；优先启用已装 `chrony`/`ntpsec`/`ntp`/`systemd-timesyncd`，否则确认安装 `systemd-timesyncd` 后复检 | 时间同步服务 |

## `4` 用户、密码、sudo 和密钥

源码：`src/00-tui/30-users.sh`。仅管理 UID 1000–59999 且 shell 非 nologin/false 的可登录普通用户（项 `2`/`7` 含 `root`）；`0` 固定创建新用户，菜单 `4` 绝不自动改 `sshd` 配置。顶部实时展示密码、`sudo` 组、免密、公钥数与 `AllowUsers` 命中。

| 项 | 行为 | 写什么 |
|---|---|---|
| `1` 切换 / 新建 | `select_admin_user --allow-new`；新建先 `adduser --disabled-password` 并复查 `user_exists`，询问 `sudo` 组与 22 位随机强密码（默认 `y`） | 系统账户、`sudo` 组、密码 |
| `2` 密码（含 root/锁定） | 注明 `/etc/shadow` 不可反查；支持手动 `passwd`、22 位随机密码（生效后独立 ASCII 框展示并 `unset`）、`passwd -l/-u` 并复查 `passwd -S` | `/etc/shadow` |
| `3` sudo 权限与免密 | ① 增删 `sudo` 组（**硬拦截**移出 `AllowUsers` 唯一非 root 管理员）；② `NOPASSWD` 开关（写临时文件经 `visudo -cf` 预检、备份原子 `mv`、`visudo -c` 与 `sudo_state` 复核，失败回滚并记 `audit_log`） | `sudo` 组、`/etc/sudoers.d/<用户>` |
| `4` 追加公钥 | ① 手动粘贴（`v_pubkey` 含 `sk-` 硬件密钥，去重）；② GitHub 拉取（核对 `ssh-keygen -lf` 指纹后去重追加） | `authorized_keys` |
| `5` 删除公钥 | 展示 SHA256 指纹；**硬拦截**：禁密且为 `AllowUsers` 唯一非 root 时禁止删至零把有效公钥 | `authorized_keys` |
| `6` 查看 authorized_keys | 只读，优先 `ssh-keygen -lf` 展示指纹与注释 | — |
| `7` 系统用户总览 | 只读列 `root` 与可登录普通用户的 UID、`sudo`、密码、免密、公钥、`AllowUsers`、在线会话 | — |
| `8` 删除普通用户（高危） | **三道 fail-closed 硬拦截**：非当前操作用户（`SUDO_USER`/`logname`/`who`）、非 `AllowUsers` 唯一非 root、`sshd -T` 失败时全机可登录用户 > 1；提示活跃进程/`crontab`/`cron.d`/systemd `User=`，高危闸门框输入用户名全拼，确认是否删主目录（默认 `n`）；先备份删 sudoers 并 `visudo -c` 再 `deluser`/`userdel`，命中 `AllowUsers` 问是否重跑 `ssh_harden` | `/etc/sudoers.d/<用户>`、系统账户 |

`authorized_keys` 一律先 `backup_file`，再 `install -m 600` 临时文件原子替换并恢复属主/权限。

## `5` UFW 与 SSH

唯一能锁死登录的菜单（`src/00-tui/40-ssh_ufw.sh`），改动须真机全链路验收。

| 项 | 行为 |
|---|---|
| `1` 查看状态与规则 | `ufw status verbose` + 编号规则；未启用改列 `ufw show added` |
| `2` 添加规则 | 动作（`allow`/`limit`/`deny`）、协议、多端口、可选来源 CIDR 及备注（`v_ufw_comment_opt`），参数数组执行并记 `audit_log` |
| `3` 删除规则（按编号） | 未启用拒绝；命中当前 SSH 端口时高危闸门框警告并默认 `n` 二次确认 |
| `4` 启用 / 禁用 | 禁用走高危闸门框；启用前补放行 SSH 端口 |
| `5` 默认策略 | 入站/出站 × allow/deny；入站 allow 须二次确认 |
| `6` 应用 SSH 加固 | 沿用当前端口；已达标短路跳过 |
| `7` 改端口并加固 | 新端口确认 UFW 放行后走同一加固；闸门二通过且 fail2ban 端口不一致时联动问是否同步 `99-1804-sshd.local` |
| `8` 查看生效值 | `sshd -T` 关键项 + 加固文件 + 全量核心指令 drop-in 覆盖检查 |
| `9` 从备份恢复 | 统一委托菜单 `9` 项 `9` 的 `bk_restore_file` 受控恢复 `01-hardening.conf`（含 `.N` 后缀） |

**`ssh_harden` 不可调顺序**：① 断言 `Include` drop-in，解析 `HARDEN_ALLOWUSERS`（支持沿用多用户白名单）；② 读迁移前端口；③ `ufw_precheck`（active 强检目标与旧端口，inactive/未装要求确认外部防火墙）；④ **已达标短路**；⑤ 备份并写 `01-hardening.conf`（禁密码/禁键盘交互自适应 `KbdInteractiveAuthentication` 或 `ChallengeResponseAuthentication`/禁 root/禁空密/禁 X11/保活/`AllowUsers`/`MaxAuthTries 3`）；⑥ `sshd -t` + `sshd -T` 复核 → **闸门一** → 必要时 `ssh.socket` 切回 `ssh.service` → `systemctl restart ssh`；⑦ 轮询 `ss -tln`；⑧ **闸门二**（本地 IP 预填）：答 `n` 保留旧规则并问是否就地回滚（默认 `y`，返回 1），答 `y` 删旧端口规则并输出 `~/.ssh/config` 片段。

## `6` fail2ban

源码：`src/00-tui/50-fail2ban.sh`。写独立 `/etc/fail2ban/jail.d/99-1804-sshd.local`，不覆盖老机器 `jail.local`（读参数优先独立片段回退 `jail.local`）。表头六行：服务状态、jail 与封禁数、后端、参数（含累进封禁）、`ignoreip`、jail 端口 vs sshd 实际端口。

| 项 | 行为 |
|---|---|
| `1` 应用 / 重新应用 | 未装先装 → **端口闸门**（`sshd -T` 读不到端口拒写，fail closed）→ 参数（`--quick` 一键确认，默认 86400/600/3，可选累进封禁）→ 备份原子写 `99-1804-sshd.local`（透传 `ignoreip`）→ enable+restart 轮询 10s |
| `2` 状态详情 | 独立片段、只读 `jail.local`、后端、封禁列表、日志末 20 行 |
| `3` 修改参数 | 调封禁时长/窗口/重试与累进封禁，未变不改，端口先校验 |
| `4` 封禁 / 解封 IP | 解封列当前封禁 IP 供选号，`v_ip` 校验 IPv4/IPv6 |
| `5` 管理 `ignoreip` | 增删白名单（移回环前警告），经端口 fail-closed 闸门与备份原子写后重启验证 |

## `7` Swap

源码：`src/00-tui/60-swap.sh`。子 shell 隔离运行（`set -uo pipefail` 无 `-e`、`trap swap_cleanup EXIT`），只管理 swap 文件，纯 ASCII 盒框，y/n 复用 `ask_yesno`。`run_swap_auto <MB>` 供标准初始化第 7 步无交互调用（遇 btrfs/ZFS、容器、空间不足、冲突文件跳过返回 0；已有 fstab 条目则 `swapon` 复活）。

| 项 | 行为 |
|---|---|
| `1` 查看状态 | 内存/swap/swappiness、zram 探测与叠加提示、`/proc/swaps`、fstab 条目 |
| `2` 创建 / 替换 | 两阶段：先校验路径/文件系统/有效空间/swappiness 并确认；再过 `_swap_check_oom_risk` 防 OOM 闸门后替换并写 fstab |
| `3` 调 swappiness | 0–100，经 `atomic_write_file` 写 `/etc/sysctl.d/99-swappiness.conf` 并 `sysctl -p` |
| `4` 关闭并删除 | 停用前过防 OOM 闸门，逐个确认，删完可选移除 swappiness 配置 |

**fstab 安全链**：备份 `${BK_ROOT}/<时间戳>/fstab[.N]` → 记录 `findmnt --verify` 基线 → 修改 → 复查，失败且基线正常则自动恢复。

## `8` 网络与 BBR

源码：`src/00-tui/70-bbr.sh`。

- **原生两行 BBR（已移除第三方站点引流，见 [ADR-0007](../adr/0007-native-bbr-and-docker-official.md)）**：`1`（`bbr_do_toggle`）已启用时确认备份移除并尝试切回 `cubic`；未启用时校验 `bbr_kernel_supported --load`，二次确认（默认 `y`）后原子写严格两行 `/etc/sysctl.d/99-bbr.conf`（`net.core.default_qdisc = fq`、`net.ipv4.tcp_congestion_control = bbr`）并 `sysctl -p` 复查，失败自动回滚并记审计日志。`2` 只读查看 sysctl 与配置。
- **出站优先级与 DNS 验证**：`3` 切换 `/etc/gai.conf` 的 `precedence ::ffff:0:0/96 100`（IPv4 优先 / 系统默认，不禁用 IPv6；先备份再原子替换复查）。`4`（`net_do_dns_check`，纯本地零外网）展示 `resolv.conf`、`resolvectl dns`、`gai.conf` 与 `getent ahosts localhost` 及手动验证命令。

## `9` 终检与报告 / 排障

源码：`src/00-tui/15-probes_audit.sh`（只读审计探针）、`src/00-tui/80-verify.sh`（终检/排障/报告）、`src/00-tui/82-backup_ops.sh`（备份浏览与受控恢复）。探针严禁外连公网 API，缺失优雅降级返回 0；长输出默认直出，设 `UI_PAGER=1` 时启用 `less -FRX`。

- `1` 运行终检并生成报告（`verify_do_run_and_remediate` 包装只读 `run_verify`，红/黄项支持快捷跳转与 `r` 复检）；`2` 查看 `/root/vps-init-report.md`；
- `3` 本机硬件（ARM64 回退 `lscpu`/`CPU part`）、流量与监听端口概览；
- `4` 服务异常与登录审计（`--failed`、动态核心服务、公网非 SSH/Docker 端口、特权账号与 sudo、自动更新近期状态、`last`/`lastb`）；
- `5` 按服务名看日志（5 模式：50 条 / 200 条 / 错误 / `--since` / `-f` 子 shell 隔离 Ctrl-C）；
- `6` 磁盘大目录（`ncdu -r -x` 降级 `du` Top 20）；`7` 定时任务总览；`8` 进程资源 Top 10 与 OOM 排查；
- `9` 备份浏览与受控恢复中心：按时间倒序列 `${BK_ROOT}` 合法快照（排除隐藏 `.*.path`，优先读元数据），支持 Unified Diff 着色对比、查看与人工命令；白名单覆盖 `01-hardening.conf`、`jail.local`、`99-1804-sshd.local`、`99-limit.conf`、`99-swappiness.conf`、`gai.conf`、`hosts`、`20auto-upgrades`、`51unattended-upgrades-1804`、`99-bbr.conf`、`daemon.json`（兼容 `.N` 顺延后缀，前置校验 + 临时快照 + `BK_ROOT` 备份 + 原子写 + 复查失败自动回滚 + 审计日志）。

**终检三档**：红灯 `[X]`（`rc=1`：SSH 认证/root/键盘交互不合规、端口不可读、UFW 未装/未开/未放行、fail2ban 异常或端口不一致、`20auto-upgrades` 未开、needrestart 未装）；黄灯 `[!]`（NTP 未激活或未同步、根分区 ≥90%、`reboot-required`、非 root UID 0、Docker 映射公网端口）；参考 `[-]`（Swap/BBR 未开、非 Docker 公网端口、自动更新状态、历史端口核对）。报告覆写前内存提取旧基线做漂移对比，以 `chmod 600` 同目录原子写入 `/root/vps-init-report.md`。

## 手动步骤（无脚本）

| 步骤 | 内容 |
|---|---|
| 上机前 | 查系统、记 SSH 端口、建 Snapshot、生成密钥、国内换源、可选 bench.sh |
| 时区/NTP | `timedatectl list-timezones` 有效时区 + 确认 NTP active（标准初始化可选复用修复） |
| Docker | 可通过主菜单 `2` 项 `7` 选官方 APT 仓库或 LinuxMirrors（保留防火墙）并配置日志轮转 |
| 收尾 | 核对报告 + 创建最终 Snapshot |
