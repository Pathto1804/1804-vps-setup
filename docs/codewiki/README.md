# CodeWiki

本仓库的长期知识库。`README.md` 回答“怎么快速使用”，`docs/tutorial.md` 回答“手动怎么做”；这里为基础脚本 `00-tui.sh` 回答“为什么这样做、怎么改”。ComfyUI 入口 `comfyui-tui.sh` 的知识在 [`comfyui-docs/codewiki/`](../../comfyui-docs/codewiki/README.md)。

| 文档 | 负责的问题 | 什么时候必须改 |
|---|---|---|
| [business.md](business.md) | 给谁用、解决什么、边界在哪、什么不做 | 目标用户、支持矩阵、交付形态、非目标变化 |
| [architecture.md](architecture.md) | 代码怎么组织、状态从哪来、失败语义 | 状态来源、菜单结构、备份/报告路径、动作隔离变化 |
| [features.md](features.md) | 主菜单每项做什么、写哪些文件、验证口径 | 任何菜单行为、前置自检、闸门、步骤顺序变化 |
| [development.md](development.md) | 改代码的流程、命令、检查项、已知教训 | 工具链、检查项、工作区规范、踩坑记录 |
| [terms.md](terms.md) | 术语的唯一定义 | 出现新概念或既有概念改义 |

## 维护规则

遵循仓库根目录 `AGENTS.md`「CodeWiki 维护原则」：行为变更须同批更新 `features.md` 与 `README.md`；术语仅在 [`terms.md`](terms.md)（共享）或 `comfyui-docs/codewiki/terms.md`（ComfyUI 专属）定义；新架构取舍先写 `docs/adr/` 再回填 `architecture.md`；不复制 `BASE`/`TOOLS_EXTRA_DEFAULT`/`COMFY_BASE` 等易漂移清单，不写会话过程或待办。

## 快照

| 项 | 值 |
|---|---|
| 脚本数 | 3（`00-tui.sh` 基础服务端；`comfyui-tui.sh` ComfyUI 服务端；`tunnel-tui.sh` 本地 SSH 隧道） |
| 源码组织 | `src/lib/` + `src/00-tui/` + `src/comfyui/` 经 `tools/build.sh` 生成单文件；`tunnel-tui.sh` 独立维护（Bash 3.2+） |
| 平台 | 基础：Debian 12/13 一等；ComfyUI：Ubuntu 22.04/24.04 一等，Debian 12/13 兼容；隧道：Linux / macOS / WSL / Git Bash |
| 决策记录 | [ADR-0003](../adr/0003-single-tui-native-state.md)、[ADR-0004](../adr/0004-comfyui-entry.md)、[ADR-0005](../adr/0005-modular-source-build.md)、[ADR-0006](../adr/0006-local-tunnel-entry.md)、[ADR-0007](../adr/0007-native-bbr-and-docker-official.md)（0001/0002 已退役） |
| 自动检查 | `tools/build.sh --check`、`tools/sync_check.sh`、`tests/run.sh`、GitHub Actions（`.github/workflows/ci.yml` 与 `release.yml`） |
