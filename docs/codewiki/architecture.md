# 架构

## 仓库布局

```
/                     三个入口：00-tui.sh + comfyui-tui.sh + tunnel-tui.sh；README.md；AGENTS.md；LICENSE；仓库配置
src/                  模块化源码（src/lib/ 共享原语 + src/00-tui/ + src/comfyui/）
tests/                隔离打桩与 CLI 回归测试（tests/run.sh + tests/lib/ + tests/test_*.sh）
docs/adr/             决策记录（0006 本地隧道；0005 源码模块化与构建；0004 ComfyUI 入口；0003 单入口与原生状态）
docs/codewiki/        基础脚本知识（本目录）
docs/tutorial.md      基础脚本手动等价教程
comfyui-docs/         ComfyUI 脚本知识（README + 两份指南 + codewiki/）
tools/build.sh        从 src/ 拼装生成根目录单文件入口（支持 --check 一致性校验）
tools/sync_check.sh   三入口、版本号与构建产物一致性自检
tools/install_hooks.sh 安装本地 Git hooks（pre-push）
tools/hooks/pre-push  推送前拦截直推 main 并运行校验门禁
.github/workflows/    CI 多环境门禁（ci.yml）与 Tag Release 流水线（release.yml）
```

根目录允许放入口脚本 `00-tui.sh`、`comfyui-tui.sh`、`tunnel-tui.sh`、`README.md`、`AGENTS.md`、`LICENSE` 和仓库配置；其余进 `src/`、`tests/`、`docs/`、`comfyui-docs/`、`tools/`、`.github/`、`.omp/`。

## 核心机制：单文件交付 + 源码模块化 + 原生状态

`00-tui.sh` 与 `comfyui-tui.sh` 是**两个服务端构建入口**（与本地客户端入口 `tunnel-tui.sh` 并列），交付侧各自单文件 raw 拉取即可运行：不 `source` 仓库内任何文件，所需函数全部内联。源码层按 [ADR-0005](../adr/0005-modular-source-build.md) 拆分为 `src/lib/` 与各自模块目录，由 [`tools/build.sh`](../../tools/build.sh) 拼装生成；`tunnel-tui.sh` 按 [ADR-0006](../adr/0006-local-tunnel-entry.md) 为兼容 macOS Bash 3.2+ 独立直接维护。启动只做环境前置检查、状态探测与绘制主菜单；**不装软件、不初始化系统、不写文件**。`comfyui-tui.sh` 的机制见 [`comfyui-docs/codewiki/architecture.md`](../../comfyui-docs/codewiki/architecture.md)。

```mermaid
graph TD
  M[主菜单<br/>实时状态] -->|0| SI[标准初始化<br/>9 步固定顺序]
  M -->|1| MI[第三方换源说明]
  M -->|2| B[系统更新与基础工具]
  M -->|3| TZ[主机名、时区与时间同步]
  M -->|4| U[用户、密码、sudo、密钥]
  M -->|5| F[UFW 与 SSH]
  M -->|6| J[fail2ban]
  M -->|7| S[Swap 子 shell]
  M -->|8| R[网络与 BBR]
  M -->|9| V[终检与报告 / 排障]
  TZ --> NAT
  SI --> NAT[(系统原生状态)]
  B --> NAT
  U --> NAT
  F --> NAT
  J --> NAT
  S --> NAT
  R --> NAT
  V --> NAT
```

## 状态来源：原生系统，不落盘

**本项目没有自己的状态文件。** 旧版用来保存参数的 `/root/.vps-init.conf` 已从代码中彻底移除；新入口不读、不写、不迁移、也不自动删除旧 VPS 上可能残留的那份文件。

| 关心的东西 | 权威来源 |
|---|---|
| SSH 有效配置 | `sshd -T`（端口、认证策略、AllowUsers、MaxAuthTries） |
| SSH 实际监听 | `ss -tln`（`sshd -T` 只读配置，不保证端口已绑定） |
| ufw 状态与规则 | `ufw status numbered` / `ufw status verbose`；未启用时 `ufw show added` |
| 管理员用户 | sshd 有效 `AllowUsers` 中唯一且存在的用户；否则 `getent passwd` 列候选 |
| 公钥 | `~/.ssh/authorized_keys`（逐行读取与改写） |
| 密码状态 | `passwd -S <用户>`（含 `P`/`L`/`NP`；`/etc/shadow` 不可反查明文） |
| sudo 组与免密 | `id -nG <用户>`（`sudo` 组归属）+ `LC_ALL=C sudo -l -U <用户>`（有效 NOPASSWD，不靠文件存在性推断） |
| 系统用户总览与在线会话（菜单 4 项 7/8） | `getent passwd`、`id`、`sshd -T`（`AllowUsers`）、`who`、`logname`、`SUDO_USER`、`pgrep -u` / `ps -u` |
| fail2ban | `systemctl is-active fail2ban` + `fail2ban-client status sshd` + `/etc/fail2ban/jail.local`（含 `[sshd]` 参数与 `ignoreip` 白名单） |
| Swap | `/proc/swaps`、`/etc/fstab`、`sysctl vm.swappiness` |
| BBR | `sysctl net.ipv4.tcp_congestion_control`、`net.core.default_qdisc` |
| 出站优先级 | `/etc/gai.conf`（是否存在未注释 `precedence ::ffff:0:0/96 100`） |
| 本机只读概览（菜单 9 项 3） | `/etc/os-release`、`/proc/{cpuinfo,loadavg,uptime,net/dev}`、`free`、`df`、`ip`、`ss`（缺失降级显示“不可用”，不外连） |
| 服务与登录审计、日志、磁盘、定时任务、进程与 OOM、备份浏览（菜单 9 项 4–9） | `systemctl --failed` / `is-active` / `is-enabled` / `list-timers --all`、`last`、`lastb`、`journalctl`、`dmesg`、`ps`、`ncdu` / `du`、`crontab -u <user> -l`、`/etc/cron.d/`、`/root/vps-init-backups/<时间戳>/` + `diff -u`（缺失或无记录降级返回 0，只读不外连） |
| 主机名、时区与 NTP | `hostname` / `/proc/sys/kernel/hostname`、`/etc/hosts`、`timedatectl show -p Timezone --value`、`timedatectl list-timezones`、`timedatectl`、`systemctl`（探测 `chrony`/`systemd-timesyncd` 等） |
| 自动更新与 journald 上限 | `/etc/apt/apt.conf.d/20auto-upgrades` + `apt-daily*.timer`、`/etc/systemd/journald.conf.d/99-limit.conf` + `journalctl --disk-usage` |
| 已装包 | `dpkg-query -W -f='${Status}'` |
| 待升级事务 | `apt-get -s full-upgrade` 的 `Inst`/`Remv` 行 |
| Docker 状态（菜单 2） | `docker --version` + `systemctl is-active docker`（非 systemd 降级 `docker info`） |

用户输入的偏好（可选工具清单、jail 参数、目标端口）**只存在于本次 Bash 进程**，不跨进程保存。服务所需的原生配置文件仍照旧创建与修改——它们是服务的持久状态，不是本项目的缓存。

## 运行时数据落点

| 路径 | 写入者 | 删除后 |
|---|---|---|
| `/root/vps-init-backups/<时间戳>/` | 所有写配置的动作（`backup_file`） | 失去人工回滚副本 |
| `/root/vps-init-report.md` | 菜单 9（终检） | 重跑生成 |
| `/etc/ssh/sshd_config.d/01-hardening.conf` | 菜单 5 / 标准初始化第 5 步 | sshd 回到未加固状态 |
| `/etc/fail2ban/jail.local` | 菜单 6 / 标准初始化第 6 步 | 回到 fail2ban 默认（盯 22，等于失效） |
| `/etc/apt/apt.conf.d/20auto-upgrades` | 菜单 2 / 标准初始化第 2 步 | 自动安全更新关闭，终检判红 |
| `/etc/systemd/journald.conf.d/99-limit.conf` | 菜单 2 项 6（写/删前先 `backup_file` 备份，原子替换） | 恢复 systemd-journald 默认容量上限 |
| `/etc/sysctl.d/99-bbr.conf` | 无（菜单 8 项 1/2 只读，文件由用户按外部说明自建） | 与 `sysctl` 当前值一起显示；缺失不影响终检，只按 `tcp_congestion_control` 判黄 |
| `/etc/gai.conf` | 菜单 8 项 3（存在时先 `backup_file` 备份，临时文件原子替换） | 恢复 glibc 默认（IPv6 优先） |
| `/etc/sysctl.d/99-swappiness.conf`、`/etc/fstab` | 菜单 7（Swap） | swap 持久化丢失 |
| `/etc/sudoers.d/<用户>` | 菜单 4（开启写文件 + `visudo -c`；关闭或删户前 `backup_file` 并删除后 `visudo -c`） | sudo 免密关闭 |
| `~/.ssh/authorized_keys` | 菜单 4 | 公钥丢失 |
| `/etc/localtime`、`/etc/hosts`、`/etc/hostname` | 菜单 3（修改前 `backup_file` 备份到 `/root/vps-init-backups/<时间戳>/`） | 可从备份人工恢复原时区或 hosts 映射 |

备份目录只保留最近 `BK_KEEP`=20 份，超出由 `bk_prune` 删最旧；内容与最新一份相同则复用该目录并刷新时间戳。裁剪只匹配 `YYYYmmdd-HHMMSS` 目录名。

## 执行顺序与前置自检

顺序由「标准初始化」固定，菜单里的单项动作只拦住"已知会出事"的状态：

| 位置 | 前置断言 | 违反时 |
|---|---|---|
| 进程启动 | root + TTY + Debian/Ubuntu | `die`，退出码 1 |
| 菜单 4 移出 sudo 组 | 目标用户不得是 `AllowUsers` 中唯一的非 root 管理员 | 硬拦截拒绝移出 |
| 菜单 4 删除普通用户 | 仅限 UID 1000–59999；非当前操作用户（`SUDO_USER`/`logname`/`who`）；非 `AllowUsers` 唯一非 root；`sshd -T` 失败时全机可登录普通用户 > 1 | 三道 fail-closed 硬拦截拒绝删除 |
| 菜单 5 加固 | `sshd_config` 已启用 `Include` drop-in；有效多用户 `AllowUsers`（>=2）可确认沿用，否则 `ADMIN_USER` 存在且 UID 非 0 | 拒绝写 `AllowUsers` |
| 菜单 5 加固 | UFW `active` 时强制目标端口与迁移期旧端口已放行；UFW 未安装/`inactive` 时警告并要求显式确认外部防火墙 | 拒绝改 sshd |
| 菜单 5 / 标准初始化第 5 步 | 启用 ufw 前必须能在规则里看到目标端口 | 拒绝 enable |
| 菜单 6 应用 / 修改参数 / 白名单 | `sshd -T` 可读且 jail 端口与之一致 | **拒绝写 jail.local**（fail closed） |
| 菜单 3 设置时区 | 输入值必须在 `timedatectl list-timezones` 中；`/etc/localtime` 备份可确认 | 拒绝修改 |
| 标准初始化第 3 步 | 当前时区是系统列出的有效值且 NTP active | 中止剩余步骤 |
| 标准初始化第 4 步 | 管理员 UID 非 0；`authorized_keys` 非空且用户确认公钥登录与 `sudo -v` 可用 | 中止剩余步骤；有效 `AllowUsers` 仅允许 root 或未包含当前管理员时不改 SSH |
| 标准初始化第 5 步 | 两道闸门 | 中止，不继续 fail2ban |
| 标准初始化第 6 步 | jail 就绪且端口一致 | 中止剩余步骤 |

## 失败与恢复语义

- **动作级**：菜单动作统一经 `act` 调用（临时关掉 `-e` 与 ERR trap），动作内每个危险步骤显式 `|| die_action` / `if !` 判错，失败只中止该动作并打印原因，TUI 继续可用。
- **进程级**：启动前置检查与输入中断（EOF/Ctrl-D）用 `die`，退出码 1。`set -euo pipefail` + `shopt -s inherit_errexit` + ERR trap 在动作之外保持生效。
- **`08` 的交互风格**：Swap 段保留 `set -uo pipefail`（不开 `-e`）、自有 helper、`trap cleanup EXIT`，由 `run_swap_menu()` 在子 shell 中运行，选项与 trap 不外泄。
- **默认不自动回滚**。两处刻意例外：
  1. 菜单 5 → 从备份恢复 `01-hardening.conf`：先 `sshd -t`，失败则退回恢复前版本。
  2. 菜单 7：fstab 修改后 `findmnt --verify` 失败且修改前基线正常时，从备份自动恢复。
- **锁死预案**：云控制台/VNC → 还原备份 → `systemctl reload ssh`；最终防线是上机前的 Snapshot。

## 基础脚本的交互形态：单入口 TUI

- 主菜单顶部是实时状态，每次绘制前重新读取；宽屏（`>= 78` 列且左列不挤占右列）排成 4 行 × 2 列紧凑双栏仪表盘，否则自动回退单列；操作菜单顶部突出 `[0]`，下方平铺 `1`–`9` 连续排列（无分组标题行，保证 80×24 一屏完整显示）。
- `00-tui.sh` 专属现代 TUI 渲染原语放在 `src/00-tui/05-ui.sh`（独立于共享 `src/lib/ui_screen.sh`，保持 `comfyui-tui.sh` 零受影响），遵循[渲染降级契约](terms.md)（标准 16 色与 `NO_COLOR`/`TERM` 剥离、纯 7-bit ASCII 框线/徽章/进度条、开放式无右边框区块、`[56, 88]` 宽度钳位）。
- 主菜单：`0`–`9` 选功能、`q` 退出；空输入原地重问（**不会**映射成 `0`）；非法输入原地重问。
- 子菜单：`0` 或空回车返回主菜单。
- **进入任何编号都只是打开状态页/子菜单，不自动执行写操作**，必须再显式选动作。
- 清屏只在 stdout 是 TTY 且 `TERM` 可用、非 `dumb` 时发生；动作输出、错误诊断、闸门提示在用户确认前不清屏。

## 自动化检查的边界

`tools/sync_check.sh` 检查以下结构项：

1. 三个入口 `00-tui.sh`、`comfyui-tui.sh`、`tunnel-tui.sh` 存在；已退役的步骤脚本与根目录其他 `NN-*.sh` 不得复活
2. 关键行与版本号：`00-tui.sh`、`comfyui-tui.sh` 含 `shopt -s inherit_errexit`；三个入口均定义合法且相同的 `APP_VERSION`
3. 包清单：`00-tui.sh` 的 `BASE` / `TOOLS_EXTRA_DEFAULT` 与 README、`docs/tutorial.md` 逐项相同；`comfyui-tui.sh` 的 `COMFY_BASE` 与根 README 及 `comfyui-docs/README.md` 的 ComfyUI 包清单相同
4. 三个脚本都不得引用 `.vps-init.conf`、`.comfyui-tui.conf` 或 `.tunnel-tui.conf`（防止私有状态被重新引入）
5. 两套文档树存在，且 `tools/build.sh --check` 确认根目录产物与 `src/` 字节一致

语法、ShellCheck、隔离打桩测试与 Debian 12 包名冒烟由 `tests/run.sh` 与 `.github/workflows/ci.yml`（Ubuntu + Debian 12）覆盖；真机双闸门与驱动链路仍需人工真机验收（见 [development.md](development.md)）。
