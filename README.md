# 1804 VPS Setup

Debian/Ubuntu 个人 VPS 的交互式 TUI 工具集，包含三个独立、单文件自包含的入口：[`00-tui.sh`](00-tui.sh)（基础安全初始化与运维）、[`comfyui-tui.sh`](comfyui-tui.sh)（ComfyUI 部署）和 [`tunnel-tui.sh`](tunnel-tui.sh)（本地电脑运行的 SSH 隧道 TUI）。启动只探测原生状态，不写私有配置，也不会自动修改系统。

## 快速开始

服务器脚本（`00-tui.sh`、`comfyui-tui.sh`）均要求 `root`（`sudo -i`，勿套用 `sudo bash <(...)` 以免 `/dev/fd/63` 失效）和交互终端，运行前先在云平台创建 Snapshot；本地隧道脚本（`tunnel-tui.sh`）直接在**本地电脑**（Linux / macOS / WSL / Windows Git Bash，无需 root）执行：

```bash
sudo -i
bash <(curl -fsSL https://raw.githubusercontent.com/Pathto1804/1804-vps-setup/main/00-tui.sh)        # 基础初始化与运维
bash <(curl -fsSL https://raw.githubusercontent.com/Pathto1804/1804-vps-setup/main/comfyui-tui.sh)   # ComfyUI 部署
```

本地电脑创建 SSH 隧道（无需 `sudo`）：

```bash
bash <(curl -fsSL https://raw.githubusercontent.com/Pathto1804/1804-vps-setup/main/tunnel-tui.sh)
```

国内拉取失败可换用代理前缀（`ghproxy.net/`、`ghfast.top/`、`gh-proxy.com/`、`gh.llkk.cc/`、`gh.ddlc.top/`）或 jsDelivr（`https://cdn.jsdelivr.net/gh/Pathto1804/1804-vps-setup@main/<脚本名>`），也可本地下载后 `scp` 上传执行；代理节点由第三方托管，重要环境请用下方 Tag/SHA256 校验：

```bash
bash <(curl -fsSL https://ghproxy.net/https://raw.githubusercontent.com/Pathto1804/1804-vps-setup/main/00-tui.sh)
bash <(curl -fsSL https://ghproxy.net/https://raw.githubusercontent.com/Pathto1804/1804-vps-setup/main/comfyui-tui.sh)
bash <(curl -fsSL https://ghproxy.net/https://raw.githubusercontent.com/Pathto1804/1804-vps-setup/main/tunnel-tui.sh)
```

---

## 一、基础运维脚本（`00-tui.sh`）

> 文档与日常交流中提到「本项目的运维脚本」或简写 `tui.sh` 时，均指 [`00-tui.sh`](00-tui.sh)（仓库无独立 `tui.sh` 文件）。

- **适用平台**：Debian 12/13 一等支持；Debian 11 与 Ubuntu 20.04+ 兼容（未逐版本验证）；兼容 `x86_64` 与 `ARM64 (aarch64)` 架构。
- **建议流程**：首次使用选 `0`（启动先展示第 1–9 步只读状态预览表与「达标 / 待变更 / 可选」徽章）按顺序完成更新、可选工具（支持 `+包名`/`-包名` 基于默认增减）与 `journald` 100M 日志上限（需重启时按 `raw`/本地运行形态动态打印续跑命令）、时区（默认保持，可选常用预设或自定义 IANA 时区）及确认后复用内置 NTP 修复与主机名修改、管理员（新建用户默认生成 22 位随机强密码）、公钥、UFW、SSH（含键盘交互认证关闭）、fail2ban（一键确认默认参数）、Swap、终检；SSH 变更期间保留当前 root 会话，验证新用户和新端口可登录后再关旧会话。

### 主菜单

主菜单根据实时原生状态动态统计安全基线待办项数并给出淡色模块提示。

| 编号 | 功能 |
|---|---|
| `0` | 标准初始化（动态显示安全基线待办项数或已就绪） |
| `1` | 系统换源（LinuxMirrors 第三方脚本；换源前展示生效源与连通性并自动备份源配置） |
| `2` | 系统更新与基础工具（待升级计数会话内轻量缓存与项 `8` 手动刷新、自动更新旧内核清理独立片段、统一 APT 锁超时） |
| `3` | 主机名、时区与时间同步（含 `cloud-init` 主机名覆盖预警与 NTP 三态校验） |
| `4` | 用户、密码、sudo 和密钥（含 root/锁定改密、sudo 组与 `visudo -cf` 原子免密、公钥指纹查看/去重/末把防锁死、GitHub 拉取、`sk-` 硬件密钥、用户总览与含定时任务/服务提示的安全删户） |
| `5` | UFW 与 SSH（UFW 支持 `allow`/`limit`/`deny` 与备注、删 SSH 规则高危闸门、SSH 禁空密/禁 X11/保活与全量 drop-in 扫描、闸门二一键就地回滚、改端口联动同步 fail2ban、纯本地 IP 预填与 `~/.ssh/config` 片段生成） |
| `6` | fail2ban（写入独立 `jail.d/99-1804-sshd.local` 兼容老机器 `jail.local`；标准初始化一键默认参数；含封禁后端展示、可选累进封禁、`ignoreip` 白名单管理与选号/手输解封 IPv4/IPv6） |
| `7` | Swap（两阶段无损替换、低内存防 OOM 预警、原子写 swappiness 与 zram 探测提示） |
| `8` | 网络与 BBR（原生两行 BBR 开关、`/etc/gai.conf` IPv4/IPv6 优先级切换、只读 DNS 与出站优先级验证） |
| `9` | 终检与报告 / 排障（三档分层终检、`0600` 报告与覆写前基线漂移对比、红/黄项快捷跳转修复与一键复检、本机概览、动态服务与登录审计、5 模式服务日志含 `-f` 实时追踪、磁盘、定时任务、进程与 OOM、备份浏览与 11 类核心配置白名单受控恢复中心） |
| `q` | 退出 |

进入编号只打开状态页或子菜单，不自动写入；主菜单空回车重问，子菜单 `0` 或空回车返回主菜单。

### 菜单 `2` 包清单

必要项：`sudo ca-certificates curl gnupg ufw fail2ban unattended-upgrades needrestart iproute2 procps iputils-ping cron tzdata nano`；可选工具默认 `git wget vim tmux htop ncdu rsync lsof unzip zip xz-utils less jq`（支持 `+包名`/`-包名` 基于默认增减，不可与普通包名混用）。缺包时先列出清单并确认后再安装；菜单 `2` 项 `4` 开启自动安全更新并引导写入独立片段 `/etc/apt/apt.conf.d/51unattended-upgrades-1804`（旧内核与无用依赖自动清理），项 `5` 提供系统安全清理（`autoremove` 预览确认、`apt-get clean` 及可选 `journalctl` 日志裁剪），项 `6` 可配置 `systemd-journald` 持久化容量上限（`/etc/systemd/journald.conf.d/99-limit.conf`；标准初始化第 2 步可选一键设为 `100M`），项 `7` 提供 3 项标签前置的 Docker 配置入口：`【国内推荐】` 无参原生执行 [LinuxMirrors Docker 脚本](https://linuxmirrors.cn/docker.sh)（避免上游参数变更失配，交互中务必保留防火墙，执行后自动复查 UFW；`--only-registry` 仅作顶部手动参考命令）、`【海外推荐】` **Docker 官方 APT 仓库标准安装路径**（零第三方脚本，显式 GPG keyring + 标准源 + `apt-get`）以及 `【运维可选】` 受控 `/etc/docker/daemon.json` **容器默认日志轮转上限**配置（防止日志撑爆根分区；注意容器 `-p` 默认绕过 UFW 暴露公网，仅本机访问请绑 `127.0.0.1`）。

### 三条铁律

1. UFW 先于 sshd，目标 SSH 端口必须先放行。
2. 密钥登录和 `sudo -v` 先于关闭密码认证。
3. 新端口验证成功、云平台安全组修改完成后，才删除旧端口规则。

写配置前均备份至 `/root/vps-init-backups/<时间戳>/`（同目录保存隐藏 `.<文件名>.path` 原路径元数据，按目标文件维度默认各保留最新 10 份，避免高频修改挤掉早期关键配置备份）。`00-tui.sh` 通过易失运行时锁（`/run/1804-vps-tui.lock`，优先 `flock -n`、缺失时降级 `mkdir` 锁目录）防止并发运行冲突（`--version`/`--help` 不受影响），进程替换运行时脚本名自动回退为 `00-tui.sh` 且非 root 提示引导 `sudo -i`，关键配置变更同时经 `logger -t 1804-vps-tui` 写入原生系统日志（缺失 `logger` 时静默降级）。详见[手动教程与排障](docs/tutorial.md)。

---

## 二、ComfyUI 部署脚本（`comfyui-tui.sh`）

- **适用平台**：Ubuntu 22.04/24.04 一等支持（Debian 12/13 仅 NVIDIA 官方源路径，兼容未逐版本验证）。
- **前置条件**：`x86_64`、`root`、交互终端、家目录可用空间建议 >=30GB（<10GB 中止）；GPU 模式要求 `nvidia-smi` CUDA Version >=13.0（驱动 >=580，不提供 `cu126` 回退），无 GPU 可选 CPU 测试模式。已配置过部分环境的机器会自动探测已有 ComfyUI 目录与 Python 环境（conda/venv），各子菜单可单独执行并按需升级驱动/PyTorch。
- **访问与安全**：**默认 `--listen 0.0.0.0:8188`**，ComfyUI 无鉴权。需在云安全组放行 `8188/tcp`（建议限制来源为本人 IP/32）；UFW active 时标准部署会询问放行；菜单 `7` 可切换为仅回环 + SSH 隧道，或调整 ComfyUI-Manager 安全等级（`normal` / `weak` / `strong`）。

### 主菜单

| 编号 | 功能 |
|---|---|
| `0` | ComfyUI 标准部署 |
| `1` | 环境与依赖检查 |
| `2` | 基础工具与镜像 |
| `3` | GPU 驱动与 CUDA |
| `4` | Miniforge 与 Python 环境 |
| `5` | ComfyUI 与 PyTorch |
| `6` | 模型目录与下载 |
| `7` | 远程访问与防火墙 |
| `8` | 开机自启 |
| `9` | 终检与维护 |
| `q` | 退出 |

<!-- 与 comfyui-tui.sh 的 COMFY_BASE 保持一致；tools/sync_check.sh 会比对 -->
ComfyUI 基础包：`git curl wget vim build-essential tmux htop ca-certificates ffmpeg libgl1 libglib2.0-0 aria2 nvtop ncdu pciutils iproute2`

详细说明见 [ComfyUI 文档](comfyui-docs/README.md) 与 [部署指南（含 CPU 测试模式）](comfyui-docs/deployment-guide.md)。

---

## 三、本地 SSH 隧道脚本（`tunnel-tui.sh`）

- **运行位置**：**本地电脑**（Linux / macOS / WSL / Windows Git Bash，不要求 root）。Windows 用户请使用 **Git Bash** 或 **WSL** 运行（PowerShell 原生不支持 `bash <(...)` 语法，也可先下载 `tunnel-tui.sh` 再在 Git Bash 中执行 `bash tunnel-tui.sh`）。
- **核心功能**：直接粘贴你平时用来 SSH 登录服务器的命令（如 `ssh -p 23456 -i ~/.ssh/key ubuntu@1.2.3.4` 或 `~/.ssh/config` 别名），自动注入 `-N`、`-L`（默认 `8188 -> 127.0.0.1:8188`，菜单 `3` 可修改或追加多条端口转发）、`-o ExitOnForwardFailure=yes` 与保活参数；启动前自动检测本地端口占用，按 `Ctrl+C` 优雅关闭隧道并返回菜单。

### 主菜单

| 编号 | 功能 |
|---|---|
| `1` | 启动 SSH 隧道 |
| `2` | 输入 / 更换 SSH 登录命令（支持从 `~/.ssh/config` 快捷选择） |
| `3` | 设置转发端口（默认 `8188 -> 8188`，可改本地/远端端口或追加转发） |
| `4` | 预检本地端口与 SSH 配置解析（`ssh -G`） |
| `5` | 使用说明与常见问题 |
| `q` | 退出 |

---

## 本地克隆、固定版本与完整性校验

三个脚本均支持 `--version` 与 `--help`（无需 `root` 或交互终端即可查看版本号与用法）。

生产或高安全要求场景（尤其是通过第三方加速站中转下载时），建议将链接中的 `main` 替换为具体 Release Tag（如 `v0.2.0`），或先下载脚本与对应 Release 的 `SHA256SUMS` 校验无误后再执行：

```bash
curl -fsSLO https://github.com/Pathto1804/1804-vps-setup/releases/download/v0.2.0/00-tui.sh
curl -fsSLO https://github.com/Pathto1804/1804-vps-setup/releases/download/v0.2.0/SHA256SUMS
sha256sum --ignore-missing -c SHA256SUMS && bash 00-tui.sh
```

也可以直接克隆仓库运行：

```bash
apt update && apt install -y git
git clone https://github.com/Pathto1804/1804-vps-setup.git /root/1804-vps-setup
sudo -i && cd /root/1804-vps-setup
bash 00-tui.sh      # 或 bash comfyui-tui.sh
```

- 维护者知识库：[基础脚本 CodeWiki](docs/codewiki/README.md) · [ComfyUI CodeWiki](comfyui-docs/codewiki/README.md)
- 架构决策：[ADR-0003 单入口与原生状态](docs/adr/0003-single-tui-native-state.md) · [ADR-0004 ComfyUI 第二入口](docs/adr/0004-comfyui-entry.md) · [ADR-0005 源码模块化构建](docs/adr/0005-modular-source-build.md) · [ADR-0006 本地隧道入口](docs/adr/0006-local-tunnel-entry.md) · [ADR-0007 原生两行 BBR 与 Docker 官方源](docs/adr/0007-native-bbr-and-docker-official.md)
- 开源协议：[MIT License](LICENSE)

> 个人 VPS 工具集，按“原样（AS IS）”提供，不保证适用于所有环境。涉及防火墙、SSH、用户权限或公网暴露 `8188` 端口前，请务必阅读对应指南并保留云平台 Snapshot。
