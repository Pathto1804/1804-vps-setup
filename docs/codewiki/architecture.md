# 架构

## 仓库布局

详见根目录 `AGENTS.md`「工作区规范」与「文档结构」；三个入口 `00-tui.sh`、`comfyui-tui.sh`、`tunnel-tui.sh` 位于根目录，模块化源码位于 `src/`（`src/lib/` + `src/00-tui/` + `src/comfyui/`），测试位于 `tests/`，构建与自检脚本位于 `tools/{build.sh,sync_check.sh,install_hooks.sh}`，CI/Release 流水线位于 `.github/workflows/`。

## 核心机制：单文件交付 + 源码模块化 + 原生状态

`00-tui.sh` 与 `comfyui-tui.sh` 是**两个服务端构建入口**（与本地客户端入口 `tunnel-tui.sh` 并列），交付侧各自单文件 raw 拉取即可运行：不 `source` 仓库内任何文件，所需函数全部内联。源码层按 [ADR-0005](../adr/0005-modular-source-build.md) 拆分为 `src/lib/` 与各自模块目录，由 [`tools/build.sh`](../../tools/build.sh) 拼装生成；`tunnel-tui.sh` 按 [ADR-0006](../adr/0006-local-tunnel-entry.md) 为兼容 macOS Bash 3.2+ 独立直接维护。启动只做环境前置检查、状态探测与绘制主菜单；**不装软件、不初始化系统、不写文件**。`comfyui-tui.sh` 的机制见 [`comfyui-docs/codewiki/architecture.md`](../../comfyui-docs/codewiki/architecture.md)。

```mermaid
graph TD
  M[主菜单: 实时状态] -->|0| SI[标准初始化: 9 步顺序]
  M -->|1-6,8,9| OP[单项子菜单/状态页]
  M -->|7| S[Swap 子 shell]
  SI --> NAT[(系统原生状态)]
  OP --> NAT
  S --> NAT
```

## 状态来源：原生系统，不落盘

**本项目没有自己的状态文件。** 旧版用来保存参数的 `/root/.vps-init.conf` 已从代码中彻底移除；新入口不读、不写、不迁移、也不自动删除旧 VPS 上可能残留的那份文件。

| 关心的东西 | 权威来源 |
|---|---|
| SSH 有效配置 | `sshd -T`（端口、认证策略含自适应 `kbdinteractiveauthentication`/`challengeresponseauthentication`、AllowUsers、MaxAuthTries） |
| 纯本地连接地址探测 | `SSH_CONNECTION` / `ip route get` / `ip addr`（严禁调用外网 API；私网/回环/CGNAT/ULA 地址保留 `<host>` 并提示） |
| SSH 实际监听 | `ss -tln`（`sshd -T` 只读配置，不保证端口已绑定） |
| ufw 状态与规则 | `ufw status numbered` / `ufw status verbose`；未启用时 `ufw show added` |
| 管理员用户 | sshd 有效 `AllowUsers` 中唯一且存在的用户；否则 `getent passwd` 列候选 |
| 公钥 | `~/.ssh/authorized_keys`（逐行读取与改写） |
| 密码状态 | `passwd -S <用户>`（含 `P`/`L`/`NP`；`/etc/shadow` 不可反查明文） |
| sudo 组与免密 | `id -nG <用户>`（`sudo` 组归属）+ `LC_ALL=C sudo -l -U <用户>`（有效 NOPASSWD，不靠文件存在性推断） |
| 系统用户总览与在线会话（菜单 4 项 7/8） | `getent passwd`、`id`、`sshd -T`（`AllowUsers`）、`who`、`logname`、`SUDO_USER`、`pgrep -u` / `ps -u` |
| fail2ban | `systemctl is-active fail2ban` + `fail2ban-client status sshd` / `get sshd actions` + `/etc/fail2ban/jail.d/99-1804-sshd.local`（优先）回退 `/etc/fail2ban/jail.local`（含 `[sshd]` 参数、`ignoreip` 与累进封禁配置） |
| Swap | `/proc/swaps`（含 `/dev/zram*`）、`/proc/meminfo`（`MemAvailable` 防 OOM 预警）、`/etc/fstab`、`sysctl vm.swappiness` |
| BBR | `sysctl net.ipv4.tcp_congestion_control`、`net.core.default_qdisc`、`net.ipv4.tcp_available_congestion_control`、`modprobe -n tcp_bbr`（只读探测） |
| 出站优先级与 DNS（菜单 8） | `/etc/gai.conf`（是否存在未注释 `precedence ::ffff:0:0/96 100`）、`/etc/resolv.conf`、`resolvectl dns`（可选）、`getent ahosts localhost`（纯本地零外网） |
| 本机只读概览（菜单 9 项 3） | `/etc/os-release`、`/proc/{cpuinfo,loadavg,uptime,net/dev}`（ARM64 CPU 型号回退 `lscpu` 与 `CPU part`）、`free`、`df`、`ip`、`ss`（缺失降级显示“不可用”，不外连） |
| 公网非 SSH 端口与 Docker 穿透 | `ss -tulnp`（过滤回环与 SSH 端口，标注 `docker-proxy`/`dockerd` 绕过 UFW 风险） |
| 特权账号审计 | `getent passwd`（UID 0）、`getent group sudo`（回退 `human_users` + `id -nG`）、`sudo -l -U`（`NOPASSWD`） |
| 自动安全更新近期状态 | `systemctl show`（`apt-daily-upgrade.{timer,service}`）、`/var/lib/apt/periodic/upgrade-stamp`、`/var/log/unattended-upgrades/unattended-upgrades.log` |
| 服务与登录审计、日志、磁盘、定时任务、进程与 OOM、备份浏览与受控恢复（菜单 9 项 4–9） | `systemctl --failed` / `is-active` / `is-enabled` / `list-timers --all`、`last`、`lastb`、`journalctl`、`dmesg`、`ps`、`ncdu` / `du`、`crontab -u <user> -l`、`/etc/cron.d/`、`/root/vps-init-backups/<时间戳>/` + `diff -u`（缺失或无记录降级返回 0，只读探针不外连） |
| 主机名、时区与 NTP | `hostname` / `/proc/sys/kernel/hostname`、`/etc/hosts`、`/etc/cloud/cloud.cfg` 及 `cloud.cfg.d/*.cfg`（`preserve_hostname` 预警）、`timedatectl show -p Timezone --value`、`timedatectl list-timezones`、`timedatectl`（`NTP service` 与 `System clock synchronized` 三态）、`systemctl`（探测 `chrony`/`systemd-timesyncd` 等） |
| 自动更新与 journald 上限 | `/etc/apt/apt.conf.d/20auto-upgrades` + `/etc/apt/apt.conf.d/51unattended-upgrades-1804`（旧内核与无用依赖清理，回退读 `50unattended-upgrades`）+ `apt-daily*.timer`、`/etc/systemd/journald.conf.d/99-limit.conf` + `journalctl --disk-usage` |
| 已装包 | `dpkg-query -W -f='${Status}'` |
| 待升级事务 | `apt-get -s full-upgrade` 的 `Inst`/`Remv` 行（`base_menu` 仅在进程内存变量 `APT_PENDING_CACHE` 中轻量缓存，包状态变更或项 `8` 手动刷新后失效，不落盘） |
| Docker 状态（菜单 2） | `docker --version` + `systemctl is-active docker`（非 systemd 降级 `docker info`）+ `/etc/docker/daemon.json`（只读解析日志轮转配置） |

用户输入的偏好（可选工具清单、jail 参数、目标端口）**只存在于本次 Bash 进程**，不跨进程保存。服务所需的原生配置文件仍照旧创建与修改——它们是服务的持久状态，不是本项目的缓存。

> **运行时豁免边界**：两类辅助文件**均非项目私有状态文件**，不违背 [ADR-0003](../adr/0003-single-tui-native-state.md) 与「启动不写项目私有状态」约束：
> - `/run/1804-vps-tui.lock`（无 `flock` 时降级为 `${LOCK_FILE}.d/pid`）：位于易失 `/run/` 目录，属单机并发运行时互斥锁，不持久化业务状态；
> - 备份目录内的隐藏 `.<saved_name>.path`：仅记录对应备份文件的原路径，随备份同生命周期创建与裁剪。

## 运行时数据落点

| 路径 | 写入者 | 删除后 |
|---|---|---|
| `/run/1804-vps-tui.lock`（无 `flock` 时降级 `.d/pid`） | `00-tui.sh` 运行时互斥锁（易失 `/run/` 路径，非私有状态；`--version`/`--help` 与前置检查失败不触碰） | 退出自动释放（`flock` 模式仅关 FD 不删文件；`mkdir` 降级模式清理锁目录） |
| 原生系统日志（`logger -t 1804-vps-tui`） | `audit_log`（关键配置写/删/恢复/回滚） | 不新增私有状态文件；缺失 `logger` 静默降级 |
| `/root/vps-init-backups/<时间戳>/` | 所有写配置的动作（`backup_file` / `swap_fstab_backup`，含隐藏 `.<saved_name>.path` 原路径元文件） | 失去人工回滚副本 |
| `/root/vps-init-report.md` | 菜单 9（终检；同目录临时文件 `chmod 600` 原子替换，覆写前仅在内存提取旧基线做漂移对比） | 重跑生成 |
| `/etc/ssh/sshd_config.d/01-hardening.conf` | 菜单 5 / 标准初始化第 5 步 | sshd 回到未加固状态 |
| `/etc/fail2ban/jail.d/99-1804-sshd.local` | 菜单 6 / 标准初始化第 6 步 / 菜单 5 改端口联动 | 回到 fail2ban 默认或老机器 `jail.local`（不覆盖后者其他规则） |
| `/etc/apt/apt.conf.d/20auto-upgrades`、`/etc/apt/apt.conf.d/51unattended-upgrades-1804` | 菜单 2 / 标准初始化第 2 步 | 自动安全更新或旧内核/无用依赖清理关闭（`20auto-upgrades` 缺失终检判红） |
| `/etc/systemd/journald.conf.d/99-limit.conf` | 菜单 2 项 6（写/删前先 `backup_file` 备份，原子替换） | 恢复 systemd-journald 默认容量上限 |
| `/etc/sysctl.d/99-bbr.conf` | 菜单 8 项 1 / 标准初始化第 8 步（仅严格两行标准内核参数，写/删前先 `backup_file` 备份，失败自动回滚；不内置非标参数集） | 与 `sysctl` 当前值一起显示；缺失不影响安全基线，终检归为 `[-]` 可选优化参考 |
| `/etc/apt/keyrings/docker.asc`、`/etc/apt/sources.list.d/docker.list` | 菜单 2 项 7 选项 3（Docker 官方 APT 仓库路径，先备份后原子写入） | 失去官方 Docker APT 仓库源定义 |
| `/etc/docker/daemon.json` | 菜单 2 项 7 选项 4（受控合并日志轮转上限，写前校验并备份，重载/重启失败自动回滚） | 恢复 Docker 默认无上限容器日志 |
| `/etc/gai.conf` | 菜单 8 项 3（存在时先 `backup_file` 备份，临时文件原子替换） | 恢复 glibc 默认（IPv6 优先） |
| `/etc/sysctl.d/99-swappiness.conf`、`/etc/fstab` | 菜单 7（Swap） | swap 持久化丢失 |
| `/etc/sudoers.d/<用户>` | 菜单 4（开启先写同目录隐藏临时文件 `.tmp.*`、`visudo -cf` 预检通过后备份原子替换，再 `visudo -c` 与 `sudo_state` 复核，失败回滚；关闭或删户前 `backup_file` 并删除后 `visudo -c`） | sudo 免密关闭 |
| `~/.ssh/authorized_keys` | 菜单 4 | 公钥丢失 |
| `/etc/localtime`、`/etc/hosts`、`/etc/hostname` | 菜单 3（修改前 `backup_file` 备份到 `/root/vps-init-backups/<时间戳>/`） | 可从备份人工恢复原时区或 hosts 映射 |

备份按目标文件维度裁剪，每个分组键（优先读隐藏元文件 `.<saved_name>.path`，兼容无元文件的历史备份且归并 `fstab.[0-9]*`）各自保留最新 `BK_KEEP_PER_FILE`=10 份（共享 `src/lib/backup.sh` 兜底 `${BK_KEEP_PER_FILE:-10}`），超出由 `bk_prune` 删除对应备份与元文件并清理孤立 `.*.path` 及空时间戳目录。同秒同目录已有同名备份均顺延 `<base>.2`/`.3` 避免覆盖；最新目录内同路径最新一份内容未变则复用该备份并刷新时间戳及元数据。裁剪只匹配 `YYYYmmdd-HHMMSS` 目录名。

## 执行顺序与前置自检

顺序由「标准初始化」固定，菜单里的单项动作只拦住"已知会出事"的状态：

| 位置 | 前置断言 | 违反时 |
|---|---|---|
| 进程启动 | root（引导 `sudo -i`） + TTY + Debian/Ubuntu + 运行时互斥锁（`acquire_runtime_lock`） | `die`，退出码 1（锁冲突报告持锁 PID；`--version`/`--help` 不碰锁） |
| 菜单 4 移出 sudo 组 | 目标用户不得是 `AllowUsers` 中唯一的非 root 管理员 | 硬拦截拒绝移出 |
| 菜单 4 删除公钥 | 已禁密码且为 `AllowUsers` 唯一非 root 管理员时，禁止删除最后一把有效公钥 | 硬拦截拒绝删除（`return 1`） |
| 菜单 4 删除普通用户 | 仅限 UID 1000–59999；非当前操作用户（`SUDO_USER`/`logname`/`who`）；非 `AllowUsers` 唯一非 root；`sshd -T` 失败时全机可登录普通用户 > 1 | 三道 fail-closed 硬拦截拒绝删除（另有活跃进程/crontab/`cron.d`/systemd `User=` 警告） |
| 菜单 5 加固 | `sshd_config` 已启用 `Include` drop-in；有效多用户 `AllowUsers`（>=2）可确认沿用，否则 `ADMIN_USER` 存在且 UID 非 0；写入后 `sshd -T` 校验端口及禁密码/禁键盘交互（自适应 OpenSSH 版本）/禁 root/禁空密/禁 X11/保活生效 | 拒绝写 `AllowUsers` 或还原 `01-hardening.conf` |
| 菜单 5 加固 | UFW `active` 时强制目标端口与迁移期旧端口已放行；UFW 未安装/`inactive` 时警告并要求显式确认外部防火墙 | 拒绝改 sshd |
| 菜单 5 / 标准初始化第 5 步 | 启用 ufw 前必须能在规则里看到目标端口 | 拒绝 enable |
| 菜单 6 应用 / 修改参数 / 白名单 | `sshd -T` 可读且 jail 端口与之一致 | **拒绝写 `99-1804-sshd.local`**（fail closed） |
| 菜单 3 设置时区 | 预设或自定义输入值必须在 `timedatectl list-timezones` 中；`/etc/localtime` 备份可确认 | 拒绝修改，非法自定义输入原地重问 |
| 标准初始化第 3 步 | 当前时区是系统列出的有效值；选修改后须重新校验新时区有效；NTP 未 active 时可确认调用 `ntp_do_repair`（仍以 active 为硬门槛）；主机名可确认调用 `hostname_do_set` | 中止剩余步骤 |
| 标准初始化第 4 步 | 管理员 UID 非 0；新建用户默认生成强随机密码（拒绝则留待项 2）；`authorized_keys` 非空且用户确认公钥登录与 `sudo -v` 可用 | 中止剩余步骤；有效 `AllowUsers` 仅允许 root 或未包含当前管理员时不改 SSH |
| 标准初始化第 5 步 | 两道闸门 | 中止，不继续 fail2ban |
| 标准初始化第 6 步 | jail 就绪且端口一致 | 中止剩余步骤 |

## 失败与恢复语义

- **动作级**：菜单动作统一经 `act` 调用（临时关掉 `-e` 与 ERR trap），动作内每个危险步骤显式 `|| die_action` / `if !` 判错，失败只中止该动作并打印原因，TUI 继续可用。
- **进程级**：启动前置检查与输入中断（EOF/Ctrl-D）用 `die`，退出码 1。`set -euo pipefail` + `shopt -s inherit_errexit` + ERR trap 在动作之外保持生效。
- **`08` 的交互风格**：Swap 段保留 `set -uo pipefail`（不开 `-e`）、自有 helper、`trap cleanup EXIT`，由 `run_swap_menu()` 在子 shell 中运行，选项与 trap 不外泄。
- **默认不自动回滚**。六类刻意例外：
  1. 菜单 5 项 9（`fw_do_restore`）已统一委托菜单 9 项 9 受控恢复中心处理 `01-hardening.conf`（含 `.N` 同秒顺延后缀），保留 `sshd -t` 失败自动回滚、UFW 放行预检与重启确认。
  2. 菜单 5 → `ssh_harden` 闸门二未确认时用户确认就地回滚：还原 `01-hardening.conf`、`sshd -t` 并重启 `ssh` 恢复原端口，保留旧端口放行规则且仍返回 1。
  3. 菜单 7：fstab 修改后 `findmnt --verify` 失败且修改前基线正常时，从备份自动恢复（另有停用前低内存防 OOM 闸门）。
  4. 菜单 9 项 9 → 备份中心白名单受控恢复（兼容同秒 `.[0-9]+` 顺延后缀：`01-hardening.conf`、`jail.local`、`99-1804-sshd.local`、`99-limit.conf`、`99-swappiness.conf`、`gai.conf`、`hosts`、`20auto-upgrades`、`51unattended-upgrades-1804`、`99-bbr.conf`、`daemon.json`）：写前做前置校验、临时快照与 `BK_ROOT` 归档备份，原子写盘后做服务/语法/值复查，失败即用临时快照即时回滚。
  5. 菜单 8 项 1 / 标准初始化第 8 步 → 写入 `/etc/sysctl.d/99-bbr.conf` 后 `sysctl -p` 或复查（`bbr` / `fq`）失败时，从临时快照自动回滚文件并尝试恢复原 sysctl 值。
  6. 菜单 2 项 7 选项 4 → 写入 `/etc/docker/daemon.json` 后 JSON 语法校验或 `systemctl reload/restart docker` 失败时，从临时快照自动回滚并记审计日志。
- **锁死预案**：云控制台/VNC → 还原备份 → `systemctl reload ssh`；最终防线是上机前的 Snapshot。

## 基础脚本的交互形态：单入口 TUI

- 主菜单顶部是实时状态，每次绘制前重新读取；宽屏（`>= 78` 列且左列不挤占右列）排成 4 行 × 2 列紧凑双栏仪表盘，否则自动回退单列；操作菜单顶部突出 `[0]` 并联动展示安全基线待办计数（复用已探测状态，模块右侧附加淡色待办提示），下方平铺 `1`–`9` 连续排列（无分组标题行，80 列下仍 `<=23` 行一屏完整显示）。
- `00-tui.sh` 专属现代 TUI 渲染原语放在 `src/00-tui/05-ui.sh`（独立于共享 `src/lib/ui_screen.sh`，保持 `comfyui-tui.sh` 零受影响），遵循[渲染降级契约](terms.md)（标准 16 色与 `NO_COLOR`/`TERM` 剥离、纯 7-bit ASCII 框线/徽章/进度条/高危闸门视觉框、Unified Diff 着色、默认直接输出且支持 `UI_PAGER=1` 可选 `less -FRX` 分页、开放式无右边框区块、`[56, 88]` 宽度钳位；清除残余 Unicode 符号）。Swap 与全部二级菜单统一采用纯 ASCII 盒框（Swap 仍保留子 shell/非 `-e`/trap 隔离）。
- 主菜单：`0`–`9` 选功能、`q` 退出；空输入原地重问（**不会**映射成 `0`）；非法输入原地重问。
- 子菜单：`0` 或空回车返回主菜单。
- **进入任何编号都只是打开状态页/子菜单，不自动执行写操作**，必须再显式选动作。
- 清屏只在 stdout 是 TTY 且 `TERM` 可用、非 `dumb` 时发生；动作输出、错误诊断、闸门提示在用户确认前不清屏。

## 自动化检查的边界

结构性门禁（入口存在与退役步骤脚本检查、`inherit_errexit` 与三端 `APP_VERSION` 一致性、`BASE`/`TOOLS_EXTRA_DEFAULT`/`COMFY_BASE` 与文档包清单比对、私有状态文件禁止、`docs/codewiki` 与 `comfyui-docs/codewiki` 存在及 `tools/build.sh --check`）统一由 [`tools/sync_check.sh`](../../tools/sync_check.sh) 执行（`--full` 追加 `bash -n`、`shellcheck` 与 `tests/run.sh`）；CI 与真机验收规则见 [development.md](development.md)。
