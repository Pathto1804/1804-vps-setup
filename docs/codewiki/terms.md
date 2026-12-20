# 术语表

本仓库的领域语言。措辞以本页为准；其他文档与 `AGENTS.md` 使用时不再另行定义。

- **ComfyUI 部署脚本**（`comfyui-tui.sh`，_Avoid_: 原脚本/新脚本/增强版）：与 `00-tui.sh` 并列的第二单文件入口，负责 GPU/CPU 环境、Miniforge、ComfyUI、PyTorch、模型目录、访问方式与自启（专属术语见 [`comfyui-docs/codewiki/terms.md`](../../comfyui-docs/codewiki/terms.md)）。
- **单入口脚本**（`00-tui.sh`，别名：「本项目的运维脚本」/ `tui.sh` 均指此脚本，仓库无独立 `tui.sh` 文件；_Avoid_: 编排器/主控脚本/模块化脚本）：单文件 raw 执行，内联全部基础安全初始化与运维功能（不 `source` 仓库内文件）。
- **TUI（主菜单）**（_Avoid_: 向导/配置中心/UI 框架）：启动只做环境检查、状态探测与绘图（不装包、不改系统、不写文件）。
- **原生状态**（_Avoid_: 缓存状态/配置快照/进度文件）：判断系统现状的唯一依据（`sshd -T`、`ss -tln`、`ufw status`/`ufw show added`、`authorized_keys`、`passwd -S`、`sudo -l -U`、`fail2ban-client`、`jail.d/99-1804-sshd.local`（兼容探测旧 `jail.local`）、`/proc/swaps`、`fstab`、`sysctl`、`20auto-upgrades`、`dpkg-query`）；项目不保存私有状态文件。
- **标准初始化**（菜单 `0`，_Avoid_: 一键脚本/全自动安装）：9 步固定顺序（Snapshot 确认 → 更新与基础包 → 时区/NTP 检查 → 管理员与密钥 → UFW/SSH → fail2ban → Swap → BBR → 终检），仅改未达标项，失败或拒绝即中止。
- **闸门**（_Avoid_: 确认弹窗/跳过选项）：强制 `[y/n]` 人工确认关口；答 N 即中止流程。
- **前置自检**（_Avoid_: 状态检查文件/进度记录）：动作前对真实系统状态的校验，不满足即拒绝执行。
- **动作隔离**（`act`，_Avoid_: 错误吞掉/静默失败）：动作内暂关 `errexit`/ERR trap，显式判错后仅中止当前动作（`die_action`），`die` 仅用于启动检查与 EOF 中断。
- **交互契约**（_Avoid_: 菜单框架/UI 库）：主菜单 `0`–`9`/`q`/空回车原地重问；子菜单 `0` 或空回车返回；`Ctrl-C` 提示后 `rc=130` 退出。
- **清屏契约**（_Avoid_: 全屏刷新/界面重绘）：仅 TTY 且 `TERM` 可用（非 `dumb`）时清屏；动作输出、错误诊断与闸门提示在用户确认前不清屏。
- **渲染降级契约**（_Avoid_: 主题引擎/256 色依赖/封闭右边框）：实现于 `src/00-tui/05-ui.sh`，① 标准 16 色 ANSI（含 `C_C`），非 TTY/`NO_COLOR`/`dumb`/`unknown` 剥离全部颜色；② 框架框线（`+--[ 标题 ]---`、`|--[ 标签 ]---`、`|`、`+---`）、高危闸门警示框（`+=!=[ 高危闸门 · ... ]=!`）、徽章（`[OK]`/`[!]`/`[-]`/`[X]`）、进度条（`#`/`>`/`-`）、标准初始化步骤完成回执（`ui_step_done`）与 `1804 VPS` Banner 统一输出纯 7-bit ASCII 开放式区块（彻底去除 `✓`/`✗`/`⚠`/`──` 等符号）；③ 支持 Unified Diff 着色（`ui_color_diff`，无色环境原样输出）与可选分页（默认直接输出以兼容终端原生滚屏，仅显式设置 `UI_PAGER=1` 且为交互终端并存在 `less` 时启用 `less -FRX`）；④ 读 `$COLUMNS` 兜底 `stty size`→`80` 并钳位到 `[56, 88]`（Banner `<=52` 列）。
- **输入中断**（_Avoid_: 输入错误/参数非法）：交互输入读到 EOF（`Ctrl-D`）时依托 `shopt -s inherit_errexit` 立即以 `rc=1` 退出，绝不写空值。
- **备份目录**（`/root/vps-init-backups/<时间戳>/`，_Avoid_: 快照/版本库）：写配置前留存副本并同目录写入隐藏 `.<saved_name>.path` 原路径元文件，按目标文件维度保留最新 `BK_KEEP_PER_FILE`=10 份（仅匹配 `YYYYmmdd-HHMMSS`，兼容无元数据历史备份），同路径内容相同复用最新一份并刷新目录，同秒同目录已有同名备份均顺延 `<base>.2`/`.3` 避免覆盖，默认人工恢复（6 类受控自动回滚例外：菜单 5 项 9 委托恢复 `01-hardening.conf`、菜单 5 `ssh_harden` 闸门二就地回滚、菜单 7 `findmnt` 回滚、菜单 9 项 9 白名单 11 类文件受控恢复回滚、菜单 8 项 1 / 标准初始化第 8 步 `99-bbr.conf` 回滚、菜单 2 项 7 选项 4 `daemon.json` 回滚；详见 [`architecture.md`](architecture.md)）。
- **终检报告**（`/root/vps-init-report.md`，_Avoid_: 审计日志/状态缓存）：菜单 `9` 生成的三档分层检查报告（安全基线红灯 / 运维告警与安全审计黄灯 / 可选优化与人工复核参考 `[-]`），含特权账号与公网非 SSH 端口审计明细、完整 UFW 规则及纯本地 `~/.ssh/config` 片段；有安全基线红项返回 1。
- **fail closed**（_Avoid_: 兜底/降级放行）：无法确认校验条件时拒绝写入/执行（如 `jail.d/99-1804-sshd.local`（兼容旧 `jail.local`）端口不可读/不一致、UFW 未放行端口拒启）；只读检查不确定判黄不判红。
- **原始执行 / 本地副本执行**（_Avoid_: 在线版/Git 版/离线版）：分别指 `bash <(curl -fsSL <raw URL>)` 与 `git clone` 后本地运行，行为完全一致。
- **CodeWiki**（_Avoid_: 文档站/知识库）：`docs/codewiki/`（与 `comfyui-docs/codewiki/`）下的长期维护知识库。
