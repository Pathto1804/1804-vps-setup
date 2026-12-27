# 0007 — 原生两行 BBR 开关与 Docker 官方 APT 仓库

- 状态：已接受（2026-12-19）
- 关联：[docs/codewiki/business.md](../codewiki/business.md)、[docs/codewiki/architecture.md](../codewiki/architecture.md)、[docs/codewiki/features.md](../codewiki/features.md)、[AGENTS.md](../../AGENTS.md)

## 背景

在 [ADR-0003](0003-single-tui-native-state.md) 与此前演进中，本仓库对模块 `8`（网络与 BBR）和模块 `2` 项 `7`（Docker）设置了两条保守边界，但在实际运维与安全审计中暴露出明显问题：

1. **BBR 只读 + 第三方站点引流的信任面倒置**：脚本为避免内置复杂网络调优参数集，改为将 `/etc/sysctl.d/99-bbr.conf` 设成严格只读，同时在界面和文档中引导用户前往未审计的第三方站点（`omnitt.com`）获取参数或脚本。这导致用户反而面临更高的外部供应链风险，而原生 Linux 内核自 4.9 起已自带 BBR，只需标准两行 sysctl 配置即可开启，无需依赖任何第三方。
2. **Docker 仅提供国内第三方脚本路径且缺少默认日志轮转**：海外 VPS 用户使用 Docker 时若只有 `linuxmirrors.cn/docker.sh` 一条入口，需要承受以 root 执行第三方在线脚本的额外风险；同时 Docker 默认 `json-file` 日志不设上限，在小盘个人 VPS 上容易在长期运行后撑爆根分区。

## 决策

1. **模块 `8` 移除未审计第三方站点引流，改为受控的原生两行 BBR 开关**。删除 `BBR_SITE` 与 `bbr_external_notes()`，仓库与运行时入口不再指向任何未审计第三方 BBR 调优站点。当内核支持 `bbr`（`net.ipv4.tcp_available_congestion_control` 含 `bbr` 或可加载 `tcp_bbr`）时，允许经二次确认向 `/etc/sysctl.d/99-bbr.conf` 原子写入/移除以下严格两行标准 Linux 内核参数：

   ```text
   net.core.default_qdisc = fq
   net.ipv4.tcp_congestion_control = bbr
   ```

   绝不内置任何非标 TCP 缓冲区、窗口缩放或拥塞调优参数集。写入前备份并保存临时快照，执行 `sysctl -p` 并复查 `tcp_congestion_control` 与 `default_qdisc`，失败即自动回滚并写审计日志；同时补充只读的 DNS 解析配置与纯本地出站优先级验证（零外网探测）。
2. **模块 `2` 项 `7` 新增 Docker 官方 APT 仓库标准安装路径与容器默认日志轮转配置**。保留现有 LinuxMirrors 选项 `1`、`2` 编号与行为不变，并列新增：
   - 选项 `3`：通过 Docker 官方 APT 仓库（`https://download.docker.com/linux`）下载 GPG 公钥至 `/etc/apt/keyrings/docker.asc`、原子写入 `/etc/apt/sources.list.d/docker.list` 并经 `apt_run` 安装官方套件（`docker-ce`、`docker-ce-cli`、`containerd.io`、`docker-buildx-plugin`、`docker-compose-plugin`），执行后复查 UFW 与 SSH 端口规则并写入审计日志。
   - 选项 `4`：受控配置 `/etc/docker/daemon.json` 的 `log-driver` 与 `log-opts`（`max-size` / `max-file`）日志轮转上限。使用 `jq` 或 `python3` 安全合并并校验已有 JSON（如保留 `registry-mirrors`），拒绝盲覆盖非法或含未知字段但无解析器的配置文件；若 Docker 运行中执行 `reload`（失败回退 `restart`），重载/重启或校验失败即从临时快照自动回滚并写审计日志。

## 被否的替代方案

1. **继续维持 BBR 只读并保留第三方站点引流**：安全信任面本末倒置——拒写两条内核原生标准参数，却把用户推向未审计的外部网站。否决。
2. **在脚本中内置大量非标 TCP/内核调优参数集**：不同线路、RTT、带宽与内存规格的最佳值差异极大，错配反而降低稳定性或造成 OOM，且增加维护面。否决。
3. **Docker 官方路径改用 `curl -fsSL https://get.docker.com | sh`**：虽官方维护，但仍属远程脚本直执模式，可审计性与可重复性不如显式 GPG keyring + 标准 APT 仓库 + `apt_run` 事务。否决。

## 后果

- **安全与体验收益**：彻底消除 `00-tui.sh` 对第三方 BBR 调优站点的引流依赖；海外 VPS 获得零第三方脚本的 Docker 官方安装路径；小盘 VPS 可通过受控合并安全启用 Docker 日志轮转上限，避免根分区被日志打满。
- **边界保持**：仍不保存任何项目私有状态文件；仍不内置非标 TCP 调优参数集；仍不默认自动加入 `docker` 组；仍保持单文件交付与 `act`/`die_action` 动作隔离；所有系统配置写/删/回滚统一经 `atomic_write_file` / `backup_file` / `audit_log`。
- **新增回滚例外**：`99-bbr.conf`（`sysctl -p` 或复查失败时）与 `/etc/docker/daemon.json`（写入校验或 `reload`/`restart` 失败时）纳入受控自动回滚例外，已回填至 [architecture.md](../codewiki/architecture.md#失败与恢复语义)。
- **触发重评条件**：若 Docker 官方改变 APT 仓库 GPG 路径/签名规范，或 Debian/Ubuntu 后续版本更改默认 `nftables`/`sysctl` 语义导致两行标准配置不再适用，或用户明确要求引入多档网络调优参数集时，需另立 ADR 重新评估。

## 增补修订（2026-12-27）

为避免硬编码第三方脚本参数（`--close-firewall false`、`--only-registry`）在 LinuxMirrors 上游更新时失配，并降低菜单阅读负担，模块 `2` 项 `7` 由 4 项精简为 3 项且场景标签前置：

1. `【国内推荐】` 无参原生执行 LinuxMirrors 脚本（二次确认前强提示交互中务必保留防火墙，执行后保留 `docker_ufw_postcheck` 自动复查）；原 `--only-registry` 退为顶部手动参考命令。
2. `【海外推荐】` Docker 官方 APT 仓库安装 / 升级（原项 `3` 前移）。
3. `【运维可选】` 配置容器默认日志轮转上限 `/etc/docker/daemon.json`（原项 `4` 前移）。
