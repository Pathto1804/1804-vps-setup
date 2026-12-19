# 业务与边界

## 这是什么

给一台刚买来的 Debian（兼容 Ubuntu）VPS 做一次性安全初始化的脚本。目标状态一句话：**只认你的密钥、该关的门都关着、补丁会自己打上**。

使用者的真实场景：拿到 root 提示符，不知道该先开防火墙还是先改 SSH 端口；怕改错把自己锁在门外；希望每一步都有检查点、有退路。基础入口只有一个：拉下来跑，进菜单，按 `0` 走完全流程，或者按需只做某一项。ComfyUI 入口是并列的第二个脚本，边界见 [`comfyui-docs/codewiki/business.md`](../../comfyui-docs/codewiki/business.md)。

## 用户与定位

- **个人自用**，不是通用产品。取舍（端口、工具集、swap 档位）基于作者自己的机器和线路；不内置任何非标 TCP 调优参数集，仅提供标准两行原生内核 BBR 开关（见 [ADR-0007](../adr/0007-native-bbr-and-docker-official.md)）。
- 不承诺向后兼容、不提供支持 SLA、不面向自动化批量部署。
- 直接使用者的技能假设：会用 SSH、能读懂 shell 脚本、知道 Snapshot 是什么。

## 交付形态

| 形态 | 命令 | 说明 |
|---|---|---|
| raw 执行（默认） | `sudo -i` 后 `bash <(curl -fsSL <raw URL>/00-tui.sh)` | 内存单文件执行，行为见 [README](../../README.md) |
| 固定版本 / 本地副本 | URL 换 tag 或 `git clone` 后 `bash 00-tui.sh` | 自包含不读仓库文件，行为完全一致 |
| 弱网兜底 | 第三方加速前缀或 `scp` 上传后 `bash 00-tui.sh` | 代理内容经过中转，高安全场景须核对 `SHA256SUMS` |

## 支持矩阵与产品边界

- **平台**：一等 Debian 12（验收基线）/ 13；兼容 Debian 11、Ubuntu 20.04+（硬依赖 `sshd_config.d`；Ubuntu 22.10+ 自动切出 `ssh.socket`）；兼容 `x86_64` 与 `ARM64 (aarch64)` 架构。
- **明确不做**：不含 ComfyUI 部署（由 `comfyui-tui.sh` 负责，无共享私有状态）；**不保存私有状态文件**（不读写 `/root/.vps-init.conf`）；**不支持无人值守**（强制 TTY）；**不内置非标 TCP 调优参数集，也不引流未审计第三方 BBR 站点**（仅菜单 `8` 在内核支持时开关标准两行原生 BBR）；**不使用 `get.docker.com` 便利脚本**（菜单 `2` 项 `7` 并列提供 LinuxMirrors 国内脚本与 Docker 官方 APT 仓库标准安装路径，及受控 `/etc/docker/daemon.json` 日志轮转配置，见 [ADR-0007](../adr/0007-native-bbr-and-docker-official.md)）；**不装诊断提权工具**（`tcpdump`/`strace`/`sysstat`）；**不静默改 NTP/主机名**（仅经用户显式确认后可选复用内置能力；时区仅菜单 `3` 或标准初始化确认修改，`/etc/hosts` `127.0.1.1` 仅确认同步）；**默认不自动回滚**（受控校验回滚例外见 [architecture.md](architecture.md#失败与恢复语义)）；**不自动推断历史旧端口或收敛业务端口**。

## 成功标准

1. 菜单 `9` 终检无红灯；`/root/vps-init-report.md` 已归档且含完整 UFW 规则。
2. 新端口 + 密钥登录可用，root 被拒，旧端口与云安全组已人工核对清理，fail2ban jail 端口等于 sshd 实际端口。
3. 重跑不重写已达标原生配置，也不生成任何项目私有状态文件。
