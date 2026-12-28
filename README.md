# 1804 VPS Setup

面向 Debian / Ubuntu 个人 VPS 的交互式单文件 TUI 运维工具集。启动只探测系统原生状态，**不保存项目私有配置文件**，也不会自动修改系统。

[![CI](https://github.com/Pathto1804/1804-vps-setup/actions/workflows/ci.yml/badge.svg)](https://github.com/Pathto1804/1804-vps-setup/actions/workflows/ci.yml)
[![License: MIT](https://img.shields.io/badge/License-MIT-blue.svg)](LICENSE)

## 入口总览

| 脚本 | 运行位置 | 平台支持 | 权限 | 用途 |
|---|---|---|---|---|
| [`00-tui.sh`](00-tui.sh) | VPS 服务端 | Debian 12/13（一等）；Debian 11 / Ubuntu 20.04+ 兼容；`x86_64` / `ARM64` | `root` + TTY | 基础安全初始化与日常运维 |
| [`comfyui-tui.sh`](comfyui-tui.sh) | VPS 服务端 | Ubuntu 22.04/24.04（一等）；Debian 12/13 兼容；`x86_64` | `root` + TTY | ComfyUI 部署与维护 |
| [`tunnel-tui.sh`](tunnel-tui.sh) | 本地电脑 | Linux / macOS（Bash 3.2+）/ WSL / Git Bash | 普通用户 | SSH 端口转发隧道 |

> **约定**：文档与日常交流中的「本项目的运维脚本」或简写 `tui.sh` 均指 [`00-tui.sh`](00-tui.sh)。三个脚本均支持免 `root` / 免 TTY 的 `--version` 与 `--help`。

## 快速开始

> 运行服务端脚本前请先在云平台创建 **Snapshot**，并使用 `sudo -i` 登录（勿用 `sudo bash <(...)`，以免 `/dev/fd/63` 失效）。

**服务端（VPS）：**

```bash
sudo -i
bash <(curl -fsSL https://raw.githubusercontent.com/Pathto1804/1804-vps-setup/main/00-tui.sh)        # 基础初始化与运维
bash <(curl -fsSL https://raw.githubusercontent.com/Pathto1804/1804-vps-setup/main/comfyui-tui.sh)   # ComfyUI 部署
```

**本地电脑（无需 `sudo`）：**

```bash
bash <(curl -fsSL https://raw.githubusercontent.com/Pathto1804/1804-vps-setup/main/tunnel-tui.sh)
```

<details>
<summary>国内网络拉取（代理镜像）</summary>

可替换为代理前缀（`ghproxy.net/`、`ghfast.top/`、`gh-proxy.com/`、`gh.llkk.cc/`、`gh.ddlc.top/`）或 jsDelivr（`https://cdn.jsdelivr.net/gh/Pathto1804/1804-vps-setup@main/<脚本名>`）。代理节点由第三方托管，生产或高安全场景请配合下方 SHA256 校验：

```bash
bash <(curl -fsSL https://ghproxy.net/https://raw.githubusercontent.com/Pathto1804/1804-vps-setup/main/00-tui.sh)
bash <(curl -fsSL https://ghproxy.net/https://raw.githubusercontent.com/Pathto1804/1804-vps-setup/main/comfyui-tui.sh)
bash <(curl -fsSL https://ghproxy.net/https://raw.githubusercontent.com/Pathto1804/1804-vps-setup/main/tunnel-tui.sh)
```

</details>

<details>
<summary>固定版本、SHA256 校验与本地克隆</summary>

```bash
curl -fsSLO https://github.com/Pathto1804/1804-vps-setup/releases/download/v0.2.0/00-tui.sh
curl -fsSLO https://github.com/Pathto1804/1804-vps-setup/releases/download/v0.2.0/SHA256SUMS
sha256sum --ignore-missing -c SHA256SUMS && bash 00-tui.sh
```

```bash
apt update && apt install -y git
git clone https://github.com/Pathto1804/1804-vps-setup.git /root/1804-vps-setup
sudo -i && cd /root/1804-vps-setup && bash 00-tui.sh
```

</details>

## 一、基础运维（`00-tui.sh`）

新机建议选 `0` 按顺序走完 9 步标准初始化（启动前先展示只读状态预览）；已配置部分功能的机器可直接进入 `1`–`9` 任意模块独立执行。进入编号只打开状态页或子菜单，不自动写入；主菜单空回车重问，子菜单 `0` 或空回车返回。

### 主菜单

| 编号 | 模块 | 说明 |
|---|---|---|
| `0` | 标准初始化 | 9 步顺序初始化（动态显示安全基线待办数），仅改未达标项 |
| `1` | 系统换源 | LinuxMirrors 第三方脚本；换源前展示生效源并备份 |
| `2` | 系统更新与基础工具 | 升级、包管理、自动更新、清理、`journald` 上限、Docker |
| `3` | 主机名、时区与时间同步 | 时区预设/自定义、RFC 1123 主机名（含 `cloud-init` 预警）、NTP 校验 |
| `4` | 用户、密码、sudo 和密钥 | 随机密码、`visudo` 原子免密、公钥指纹/GitHub/`sk-`、安全删户 |
| `5` | UFW 与 SSH | 防火墙规则、SSH 加固与改端口（联动 fail2ban、双闸门与就地回滚） |
| `6` | fail2ban | 独立 `jail.d/99-1804-sshd.local`、累进封禁、`ignoreip` 与解封 |
| `7` | Swap | 两阶段无损替换、低内存防 OOM 预警、`swappiness` 与 `zram` 提示 |
| `8` | 网络与 BBR | 原生两行 BBR 开关、`/etc/gai.conf` 出站优先级、只读 DNS 验证 |
| `9` | 终检与报告 / 排障 | 三档终检、`0600` 报告与漂移对比、日志/审计/进程、备份受控恢复 |
| `q` | 退出 | — |

**菜单 `2` 默认包清单与关键选项：**

- 必要项：`sudo ca-certificates curl gnupg ufw fail2ban unattended-upgrades needrestart iproute2 procps iputils-ping cron tzdata nano`
- 可选工具默认 `git wget vim tmux htop ncdu rsync lsof unzip zip xz-utils less jq`（支持 `+包名` / `-包名` 基于默认增减，或输入 `none` 跳过）
- Docker（项 `7`）提供 3 项标签前置入口：`【国内推荐】` 无参原生执行 [LinuxMirrors](https://linuxmirrors.cn/docker.sh)（务必保留防火墙，执行后复查 UFW）、`【海外推荐】` Docker 官方 APT 仓库、`【运维可选】` `/etc/docker/daemon.json` 日志轮转上限

**三条防锁死铁律：**

1. **UFW 先于 sshd**：目标 SSH 端口必须先放行。
2. **密钥与 sudo 先于禁密码**：新终端完成公钥登录和 `sudo -v` 后再关闭密码认证。
3. **验证后再删旧端口**：新端口确认可用且云安全组已放行后，再删除旧规则。

所有配置修改前自动备份至 `/root/vps-init-backups/<时间戳>/`（按目标文件维度默认保留最新 10 份）；运行时通过 `/run/1804-vps-tui.lock` 防止并发冲突，关键变更写入 `logger -t 1804-vps-tui`。详细行为与手动等价命令见 [手动教程](docs/tutorial.md) 与 [功能清单](docs/codewiki/features.md)。

## 二、ComfyUI 部署（`comfyui-tui.sh`）

- **前置要求**：`x86_64`、`root`、TTY，家目录建议 `>=30GB`（`<10GB` 中止）；GPU 模式要求 `nvidia-smi` CUDA `>=13.0`（驱动 `>=580`，无 `cu126` 回退），无 GPU 可选 CPU 测试模式。
- **访问与安全**：默认 `--listen 0.0.0.0:8188`（**无鉴权**），须在云安全组放行 `8188/tcp`（建议限制来源为本人 IP/32）；菜单 `7` 可切换为仅回环 + SSH 隧道或调整 Manager 安全等级。
- **主菜单**：`0` 标准部署 · `1` 环境与依赖检查 · `2` 基础工具与镜像 · `3` GPU 驱动与 CUDA · `4` Miniforge 与 Python · `5` ComfyUI 与 PyTorch · `6` 模型目录与下载 · `7` 远程访问与防火墙 · `8` 开机自启 · `9` 终检与维护 · `q` 退出。

<!-- 与 comfyui-tui.sh 的 COMFY_BASE 保持一致；tools/sync_check.sh 会比对 -->
ComfyUI 基础包：`git curl wget vim build-essential tmux htop ca-certificates ffmpeg libgl1 libglib2.0-0 aria2 nvtop ncdu pciutils iproute2`

详见 [ComfyUI 文档](comfyui-docs/README.md) 与 [部署指南](comfyui-docs/deployment-guide.md)。

## 三、本地 SSH 隧道（`tunnel-tui.sh`）

在**本地电脑**运行（Windows 请使用 Git Bash 或 WSL）。粘贴日常 SSH 登录命令（或从 `~/.ssh/config` 选择），自动注入 `-N`、`-L`（默认 `8188 -> 127.0.0.1:8188`）、`ExitOnForwardFailure=yes` 与保活参数；启动前检测本地端口占用，按 `Ctrl+C` 关闭隧道并返回菜单。

- **主菜单**：`1` 启动 SSH 隧道 · `2` 输入/更换 SSH 命令 · `3` 设置转发端口 · `4` 预检端口与 `ssh -G` · `5` 说明与常见问题 · `q` 退出。

## 文档索引

| 面向 | 文档 |
|---|---|
| 使用者 | [基础手动教程](docs/tutorial.md) · [ComfyUI 文档](comfyui-docs/README.md) · [ComfyUI 部署指南](comfyui-docs/deployment-guide.md) |
| 维护者 | [基础脚本 CodeWiki](docs/codewiki/README.md) · [ComfyUI CodeWiki](comfyui-docs/codewiki/README.md) |
| 架构决策 | [ADR-0003 单入口与原生状态](docs/adr/0003-single-tui-native-state.md) · [ADR-0004 ComfyUI](docs/adr/0004-comfyui-entry.md) · [ADR-0005 模块化构建](docs/adr/0005-modular-source-build.md) · [ADR-0006 本地隧道](docs/adr/0006-local-tunnel-entry.md) · [ADR-0007 原生 BBR 与 Docker 官方源](docs/adr/0007-native-bbr-and-docker-official.md) |

## 许可与免责声明

基于 [MIT License](LICENSE) 开源，按「原样（AS IS）」提供。涉及 SSH、防火墙、用户权限或公网暴露 `8188` 端口前，请先阅读对应指南并保留云平台 Snapshot。
